#Requires -Version 5.1
# ChatGPT Proxy Fix: builds a private, patched copy of the installed ChatGPT desktop app
# whose remote-control WebSocket honors HTTPS_PROXY. Windows PowerShell 5.1 compatible.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:PatchSchema = 1
$script:Latin1 = [Text.Encoding]::GetEncoding(28591)
$script:FuseSentinel = 'dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX'
$script:AsarIntegrityFuseIndex = 4
$script:AgentFile = Join-Path $PSScriptRoot 'proxy-agent.js'
$script:Marker = 'chatgpt-proxy-fix'

function Get-ProxyFixRoot {
    Join-Path $env:LOCALAPPDATA 'ChatGPTProxyFix'
}

function Get-ChatGPTPackage {
    $package = Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction SilentlyContinue |
        Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1
    if (-not $package) { throw 'The ChatGPT desktop app (package OpenAI.Codex) is not installed for this user.' }
    $app = Join-Path $package.InstallLocation 'app'
    if (-not (Test-Path (Join-Path $app 'ChatGPT.exe'))) { throw "ChatGPT.exe was not found in $app." }
    [pscustomobject]@{ Version = [string]$package.Version; AppPath = $app }
}

function Get-FileSha256Hex([byte[]]$Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { ([BitConverter]::ToString($sha.ComputeHash($Bytes)) -replace '-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Get-AsarIntegrityJson([byte[]]$Bytes, [int]$BlockSize) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $blocks = New-Object System.Collections.Generic.List[string]
        for ($offset = 0; $offset -lt $Bytes.Length; $offset += $BlockSize) {
            $count = [Math]::Min($BlockSize, $Bytes.Length - $offset)
            $blocks.Add('"' + ([BitConverter]::ToString($sha.ComputeHash($Bytes, $offset, $count)) -replace '-', '').ToLowerInvariant() + '"')
        }
        if ($Bytes.Length -eq 0) { $blocks.Add('"' + (Get-FileSha256Hex $Bytes) + '"') }
        '"integrity":{"algorithm":"SHA256","hash":"' + (Get-FileSha256Hex $Bytes) + '","blockSize":' + $BlockSize + ',"blocks":[' + ($blocks -join ',') + ']}'
    } finally { $sha.Dispose() }
}

# Adds an explicit proxy agent to the remote-control WebSocket constructor.
# Anchors: the client protocol header literal and the ws options object that follows it.
function Add-ProxyAgentToScript([string]$Text) {
    $anchor = '"x-codex-protocol-version"'
    if ($Text.IndexOf($anchor) -lt 0) { return $null }
    $pattern = 'new ([A-Za-z_$][\w$]*(?:\.[A-Za-z_$][\w$]*)*)\(([A-Za-z_$][\w$]*),\{headers:([A-Za-z_$][\w$]*),handshakeTimeout:'
    $builder = New-Object Text.StringBuilder
    $cursor = 0
    $count = 0
    foreach ($match in [regex]::Matches($Text, $pattern)) {
        $windowStart = [Math]::Max(0, $match.Index - 4000)
        if ($Text.IndexOf($anchor, $windowStart, $match.Index - $windowStart) -lt 0) { continue }
        $url = $match.Groups[2].Value
        [void]$builder.Append($Text, $cursor, $match.Index - $cursor)
        [void]$builder.Append('new ' + $match.Groups[1].Value + '(' + $url + ',{agent:globalThis.__cgptRemoteProxyAgent?.(' + $url + '),headers:' + $match.Groups[3].Value + ',handshakeTimeout:')
        $cursor = $match.Index + $match.Length
        $count++
    }
    if ($count -eq 0) { return $null }
    [void]$builder.Append($Text, $cursor, $Text.Length - $cursor)
    [void]$builder.Append("`n").Append([IO.File]::ReadAllText($script:AgentFile))
    [pscustomobject]@{ Text = $builder.ToString(); Sites = $count }
}

function Invoke-AsarPatch([string]$Source, [string]$Destination) {
    $asarIn = [IO.File]::OpenRead($Source)
    try {
        $reader = New-Object IO.BinaryReader($asarIn)
        if ($reader.ReadUInt32() -ne 4) { throw 'Unsupported app.asar layout.' }
        $headerPickleSize = $reader.ReadUInt32()
        [void]$reader.ReadUInt32()
        $headerLength = $reader.ReadUInt32()
        $header = [Text.Encoding]::UTF8.GetString($reader.ReadBytes($headerLength))
        $dataStart = 8 + $headerPickleSize
        $dataLength = $asarIn.Length - $dataStart

        $entryPattern = '"[^"\\]+\.js":\{"size":(\d+),"offset":"(\d+)"(,"integrity":\{"algorithm":"SHA256","hash":"[0-9a-f]+","blockSize":(\d+),"blocks":\[[^\]]*\]\})?'
        $replacements = New-Object System.Collections.Generic.List[object]
        $appended = New-Object System.Collections.Generic.List[byte[]]
        $nextOffset = [long]$dataLength
        $sites = 0
        foreach ($entry in [regex]::Matches($header, $entryPattern)) {
            $size = [long]$entry.Groups[1].Value
            if ($size -lt 64) { continue }
            $asarIn.Position = $dataStart + [long]$entry.Groups[2].Value
            $bytes = $reader.ReadBytes([int]$size)
            $text = $script:Latin1.GetString($bytes)
            $patched = Add-ProxyAgentToScript $text
            if (-not $patched) { continue }
            $newBytes = $script:Latin1.GetBytes($patched.Text)
            $blockSize = 4194304
            if ($entry.Groups[4].Success) { $blockSize = [int]$entry.Groups[4].Value }
            $nameEnd = $entry.Value.IndexOf(':{') + 2
            $newEntry = $entry.Value.Substring(0, $nameEnd) + '"size":' + $newBytes.Length + ',"offset":"' + $nextOffset + '"'
            if ($entry.Groups[3].Success) { $newEntry += ',' + (Get-AsarIntegrityJson $newBytes $blockSize) }
            $replacements.Add([pscustomobject]@{ Index = $entry.Index; Length = $entry.Length; Text = $newEntry })
            $appended.Add($newBytes)
            $nextOffset += $newBytes.Length
            $sites += $patched.Sites
        }
        if ($sites -eq 0) { throw 'The remote-control WebSocket call was not found in this ChatGPT version. The fix needs an update.' }

        $builder = New-Object Text.StringBuilder($header)
        for ($i = $replacements.Count - 1; $i -ge 0; $i--) {
            $r = $replacements[$i]
            [void]$builder.Remove($r.Index, $r.Length).Insert($r.Index, $r.Text)
        }
        $newHeader = [Text.Encoding]::UTF8.GetBytes($builder.ToString())
        $payload = 4 + $newHeader.Length
        $padding = (4 - ($payload % 4)) % 4
        $payload += $padding

        $output = [IO.File]::Create($Destination)
        try {
            $writer = New-Object IO.BinaryWriter($output)
            $writer.Write([uint32]4)
            $writer.Write([uint32]($payload + 4))
            $writer.Write([uint32]$payload)
            $writer.Write([uint32]$newHeader.Length)
            $writer.Write($newHeader)
            if ($padding) { $writer.Write((New-Object byte[] $padding)) }
            $writer.Flush()
            $asarIn.Position = $dataStart
            $asarIn.CopyTo($output, 4MB)
            foreach ($bytes in $appended) { $output.Write($bytes, 0, $bytes.Length) }
        } finally { $output.Dispose() }
        [pscustomobject]@{ Files = $appended.Count; Sites = $sites }
    } finally { $asarIn.Dispose() }
}

function Disable-AsarIntegrityFuse([string]$File) {
    $bytes = [IO.File]::ReadAllBytes($File)
    $index = $script:Latin1.GetString($bytes).IndexOf($script:FuseSentinel)
    if ($index -lt 0) { throw "No Electron fuse marker in $File." }
    $base = $index + $script:FuseSentinel.Length
    if ($bytes[$base] -ne 1 -or $bytes[$base + 1] -le $script:AsarIntegrityFuseIndex) { throw 'Unsupported Electron fuse layout.' }
    $at = $base + 2 + $script:AsarIntegrityFuseIndex
    if ($bytes[$at] -eq 0x30) { return }
    if ($bytes[$at] -ne 0x31) { throw 'Unexpected ASAR integrity fuse value.' }
    $bytes[$at] = 0x30
    [IO.File]::WriteAllBytes($File, $bytes)
}

function Find-FuseFile([string]$AppPath) {
    foreach ($name in @('chrome.dll', 'ChatGPT.exe')) {
        $candidate = Join-Path $AppPath $name
        if ((Test-Path $candidate) -and ($script:Latin1.GetString([IO.File]::ReadAllBytes($candidate)).IndexOf($script:FuseSentinel) -ge 0)) { return $name }
    }
    throw 'No Electron fuse marker found in chrome.dll or ChatGPT.exe.'
}

# Mirrors a folder: files are copied, subfolders become junctions (no admin rights needed).
function Copy-Shallow([string]$Source, [string]$Destination, [string[]]$Skip) {
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    foreach ($item in Get-ChildItem -LiteralPath $Source -Force) {
        if ($Skip -contains $item.Name) { continue }
        $target = Join-Path $Destination $item.Name
        if ($item.PSIsContainer) { New-Item -ItemType Junction -Path $target -Target $item.FullName | Out-Null }
        else { Copy-Item -LiteralPath $item.FullName -Destination $target }
    }
}

function Remove-Runtime([string]$Path) {
    if (-not (Test-Path $Path)) { return }
    # Unlink junctions first (only these two levels have them) so their targets are never touched.
    foreach ($level in @($Path, (Join-Path $Path 'resources'))) {
        if (-not (Test-Path -LiteralPath $level)) { continue }
        Get-ChildItem -LiteralPath $level -Force -Directory |
            Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint } |
            ForEach-Object { [IO.Directory]::Delete($_.FullName) }
    }
    Remove-Item -LiteralPath $Path -Recurse -Force
}

function Get-RuntimeState {
    $package = Get-ChatGPTPackage
    $root = Get-ProxyFixRoot
    $runtime = Join-Path $root ('runtime-' + $package.Version)
    $markerFile = Join-Path $runtime "$($script:Marker).json"
    $agentHash = Get-FileSha256Hex ([IO.File]::ReadAllBytes($script:AgentFile))
    $current = $false
    if (Test-Path $markerFile) {
        $marker = Get-Content $markerFile -Raw | ConvertFrom-Json
        $current = ($marker.schema -eq $script:PatchSchema -and $marker.version -eq $package.Version -and $marker.agent -eq $agentHash -and
            (Test-Path (Join-Path $runtime 'ChatGPT.exe')) -and (Test-Path (Join-Path $package.AppPath 'ChatGPT.exe')))
    }
    [pscustomobject]@{ Package = $package; Root = $root; Runtime = $runtime; Current = $current; AgentHash = $agentHash }
}

function Update-ProxyRuntime {
    param([switch]$Force)
    $state = Get-RuntimeState
    if ($state.Current -and -not $Force) { return $state }
    $busy = @(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$($state.Root)\*" })
    if ($busy.Count -gt 0) { throw 'ChatGPT (Proxy) is running. Quit it from the system tray first.' }
    $source = $state.Package.AppPath
    $staging = $state.Runtime + '.staging'
    Remove-Runtime $staging
    Copy-Shallow $source $staging @('resources')
    Copy-Shallow (Join-Path $source 'resources') (Join-Path $staging 'resources') @('app.asar')
    $result = Invoke-AsarPatch (Join-Path $source 'resources\app.asar') (Join-Path $staging 'resources\app.asar')
    $fuseFile = Find-FuseFile $staging
    Disable-AsarIntegrityFuse (Join-Path $staging $fuseFile)
    @{ schema = $script:PatchSchema; version = $state.Package.Version; agent = $state.AgentHash; sites = $result.Sites; built = (Get-Date).ToString('o') } |
        ConvertTo-Json | Set-Content -Path (Join-Path $staging "$($script:Marker).json") -Encoding UTF8
    Remove-Runtime $state.Runtime
    Rename-Item -LiteralPath $staging -NewName (Split-Path $state.Runtime -Leaf)
    # Drop runtimes for older app versions.
    Get-ChildItem -LiteralPath $state.Root -Directory -Filter 'runtime-*' |
        Where-Object { $_.FullName -ne $state.Runtime } | ForEach-Object { try { Remove-Runtime $_.FullName } catch { } }
    Get-RuntimeState
}

Export-ModuleMember -Function Get-ChatGPTPackage, Get-RuntimeState, Update-ProxyRuntime, Invoke-AsarPatch, Add-ProxyAgentToScript, Get-ProxyFixRoot, Remove-Runtime
