#Requires -Version 5.1
# ChatGPT Proxy Fix: builds a private, patched copy of the installed ChatGPT desktop app
# whose remote-control WebSocket honors HTTPS_PROXY. Windows PowerShell 5.1 compatible.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:PatchSchema = 2
$script:Latin1 = [Text.Encoding]::GetEncoding(28591)
$script:FuseSentinel = 'dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX'
$script:AsarIntegrityFuseIndex = 4
$script:AgentFile = Join-Path $PSScriptRoot 'proxy-agent.js'
$script:RulesFile = Join-Path $PSScriptRoot 'patch-rules.json'
$script:Marker = 'chatgpt-proxy-fix'
$script:RulesCache = $null
$script:RulesStamp = 0

function Get-ProxyFixRoot {
    Join-Path $env:LOCALAPPDATA 'ChatGPTProxyFix'
}

# Finds the installed ChatGPT desktop app: the Microsoft Store or sideloaded MSIX package
# (OpenAI.Codex), or a normal folder install. Returns the newest one found.
function Get-ChatGPTPackage {
    param([string]$AppPath)
    $found = New-Object System.Collections.Generic.List[object]
    foreach ($package in @(Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction SilentlyContinue)) {
        $app = Join-Path $package.InstallLocation 'app'
        if (Test-Path (Join-Path $app 'resources\app.asar')) {
            $kind = if ([string]$package.SignatureKind -eq 'Store') { 'Store' } else { 'MSIX' }
            $found.Add([pscustomobject]@{ Version = [string]$package.Version; AppPath = $app; Kind = $kind })
        }
    }
    $folders = @($AppPath, (Join-Path $env:LOCALAPPDATA 'Programs\ChatGPT'), (Join-Path $env:LOCALAPPDATA 'Programs\OpenAI\ChatGPT'),
        (Join-Path $env:LOCALAPPDATA 'ChatGPT'), (Join-Path $env:ProgramFiles 'ChatGPT'), (Join-Path $env:ProgramFiles 'OpenAI\ChatGPT'))
    foreach ($folder in $folders | Where-Object { $_ }) {
        $exe = Join-Path $folder 'ChatGPT.exe'
        if (-not (Test-Path (Join-Path $folder 'resources\app.asar')) -or -not (Test-Path $exe)) { continue }
        $version = (Get-Item -LiteralPath $exe).VersionInfo.ProductVersion
        if (-not ($version -as [version])) { $version = (Get-Item -LiteralPath $exe).VersionInfo.FileVersion }
        if (-not ($version -as [version])) { $version = '0.0' }
        $found.Add([pscustomobject]@{ Version = [string]([version]$version); AppPath = $folder; Kind = 'Folder' })
    }
    if ($found.Count -eq 0) { throw 'The ChatGPT desktop app is not installed for this user (no Store/MSIX package OpenAI.Codex and no ChatGPT folder install).' }
    $found | Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1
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

function Get-PatchRules {
    $stamp = (Get-Item -LiteralPath $script:RulesFile).LastWriteTimeUtc.Ticks
    if (-not $script:RulesCache -or $script:RulesStamp -ne $stamp) {
        $script:RulesCache = @((Get-Content -LiteralPath $script:RulesFile -Raw | ConvertFrom-Json).rules)
        $script:RulesStamp = $stamp
    }
    $script:RulesCache
}

# Adds an explicit proxy agent to the remote-control WebSocket constructor, using the rules in
# patch-rules.json: a literal anchor near a regex match, replaced by the rule's replacement.
function Add-ProxyAgentToScript([string]$Text) {
    foreach ($rule in Get-PatchRules) {
        if ($Text.IndexOf([string]$rule.anchor, [StringComparison]::Ordinal) -lt 0) { continue }
        $builder = New-Object Text.StringBuilder
        $cursor = 0
        $count = 0
        foreach ($match in [regex]::Matches($Text, $rule.pattern)) {
            $windowStart = [Math]::Max(0, $match.Index - [int]$rule.window)
            if ($Text.IndexOf([string]$rule.anchor, $windowStart, $match.Index - $windowStart, [StringComparison]::Ordinal) -lt 0) { continue }
            [void]$builder.Append($Text, $cursor, $match.Index - $cursor)
            [void]$builder.Append($match.Result($rule.replacement))
            $cursor = $match.Index + $match.Length
            $count++
        }
        if ($count -eq 0) { continue }
        [void]$builder.Append($Text, $cursor, $Text.Length - $cursor)
        [void]$builder.Append("`n").Append([IO.File]::ReadAllText($script:AgentFile))
        return [pscustomobject]@{ Text = $builder.ToString(); Sites = $count; Rule = $rule.name }
    }
    $null
}

# Hint: name of the file patched last time. It is tried first; all files are searched only when
# it no longer contains the code.
function Invoke-AsarPatch([string]$Source, [string]$Destination, [string]$Hint) {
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
        $anchors = @(Get-PatchRules | ForEach-Object { [string]$_.anchor })
        $names = New-Object System.Collections.Generic.List[string]
        $allEntries = [regex]::Matches($header, $entryPattern)
        $passes = @()
        if ($Hint) { $passes += , @($allEntries | Where-Object { $_.Value.StartsWith('"' + $Hint + '":') }) }
        $passes += , $allEntries
        foreach ($pass in $passes) {
        if ($sites -gt 0) { break }
        foreach ($entry in $pass) {
            $size = [long]$entry.Groups[1].Value
            if ($size -lt 64) { continue }
            $asarIn.Position = $dataStart + [long]$entry.Groups[2].Value
            $bytes = $reader.ReadBytes([int]$size)
            $text = $script:Latin1.GetString($bytes)
            $hasAnchor = $false
            foreach ($anchor in $anchors) { if ($text.IndexOf($anchor, [StringComparison]::Ordinal) -ge 0) { $hasAnchor = $true; break } }
            if (-not $hasAnchor) { continue }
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
            $names.Add($entry.Value.Substring(1, $entry.Value.IndexOf('":') - 1))
        }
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
        [pscustomobject]@{ Files = $appended.Count; Sites = $sites; Names = @($names) }
    } finally { $asarIn.Dispose() }
}

# Returns the file offset just after the fuse sentinel, or -1. Reads in chunks (no full-file string).
function Find-FuseOffset([IO.FileStream]$Stream) {
    $needle = $script:Latin1.GetBytes($script:FuseSentinel)
    $chunk = 8MB
    $buffer = New-Object byte[] ($chunk + $needle.Length)
    $position = 0L
    $carry = 0
    while ($true) {
        $Stream.Position = $position
        $read = $Stream.Read($buffer, $carry, $chunk)
        if ($read -le 0) { return -1 }
        $length = $carry + $read
        $i = $script:Latin1.GetString($buffer, 0, $length).IndexOf($script:FuseSentinel, [StringComparison]::Ordinal)
        if ($i -ge 0) { return $position - $carry + $i + $needle.Length }
        $carry = [Math]::Min($needle.Length - 1, $length)
        [Array]::Copy($buffer, $length - $carry, $buffer, 0, $carry)
        $position += $read
    }
}

# Turns off the ASAR integrity fuse in place by changing one byte.
function Disable-AsarIntegrityFuse([string]$File) {
    $stream = [IO.File]::Open($File, 'Open', 'ReadWrite', 'None')
    try {
        $base = Find-FuseOffset $stream
        if ($base -lt 0) { throw "No Electron fuse marker in $File." }
        $stream.Position = $base
        $header = New-Object byte[] (2 + $script:AsarIntegrityFuseIndex + 1)
        [void]$stream.Read($header, 0, $header.Length)
        if ($header[0] -ne 1 -or $header[1] -le $script:AsarIntegrityFuseIndex) { throw 'Unsupported Electron fuse layout.' }
        $value = $header[2 + $script:AsarIntegrityFuseIndex]
        if ($value -eq 0x30) { return }
        if ($value -ne 0x31) { throw 'Unexpected ASAR integrity fuse value.' }
        $stream.Position = $base + 2 + $script:AsarIntegrityFuseIndex
        $stream.WriteByte(0x30)
    } finally { $stream.Dispose() }
}

function Find-FuseFile([string]$AppPath) {
    foreach ($name in @('chrome.dll', 'ChatGPT.exe')) {
        $candidate = Join-Path $AppPath $name
        if (-not (Test-Path $candidate)) { continue }
        $stream = [IO.File]::OpenRead($candidate)
        try { if ((Find-FuseOffset $stream) -ge 0) { return $name } } finally { $stream.Dispose() }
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

function Get-PatchHash {
    Get-FileSha256Hex ([IO.File]::ReadAllBytes($script:AgentFile) + [IO.File]::ReadAllBytes($script:RulesFile))
}

function Test-RuntimeInUse([string]$Path) {
    @(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$Path\*" }).Count -gt 0
}

function Get-RuntimeState {
    param([string]$AppPath)
    $package = Get-ChatGPTPackage -AppPath $AppPath
    $root = Get-ProxyFixRoot
    $hash = Get-PatchHash
    # The folder name includes the patch hash, so a quick fix builds next to a running copy.
    $runtime = Join-Path $root ('runtime-' + $package.Version + '-' + $hash.Substring(0, 8))
    $markerFile = Join-Path $runtime "$($script:Marker).json"
    $current = $false
    if (Test-Path $markerFile) {
        $marker = Get-Content $markerFile -Raw | ConvertFrom-Json
        $current = ($marker.schema -eq $script:PatchSchema -and $marker.version -eq $package.Version -and $marker.patch -eq $hash -and
            $marker.source -eq $package.AppPath -and (Test-Path (Join-Path $runtime 'ChatGPT.exe')) -and (Test-Path (Join-Path $package.AppPath 'ChatGPT.exe')))
    }
    [pscustomobject]@{ Package = $package; Root = $root; Runtime = $runtime; Current = $current; PatchHash = $hash }
}

# Builds the patched copy for the installed app version when it is missing or outdated.
# Safe to run while an older copy is open: that copy stays until it is closed.
function Update-ProxyRuntime {
    param([switch]$Force, [string]$AppPath)
    $state = Get-RuntimeState -AppPath $AppPath
    if (-not ($state.Current -and -not $Force)) {
        if (Test-RuntimeInUse $state.Runtime) { throw 'ChatGPT (Proxy) is running. Quit it from the system tray first.' }
        $source = $state.Package.AppPath
        $staging = $state.Runtime + '.staging'
        Remove-Runtime $staging
        Copy-Shallow $source $staging @('resources')
        Copy-Shallow (Join-Path $source 'resources') (Join-Path $staging 'resources') @('app.asar')
        $hintFile = Join-Path $state.Root 'patch-hint.txt'
        $hint = if (Test-Path $hintFile) { (Get-Content -LiteralPath $hintFile -Raw).Trim() } else { '' }
        $result = Invoke-AsarPatch (Join-Path $source 'resources\app.asar') (Join-Path $staging 'resources\app.asar') $hint
        if (@($result.Names).Count -eq 1) { Set-Content -LiteralPath $hintFile -Value $result.Names[0] -Encoding UTF8 }
        $fuseFile = Find-FuseFile $staging
        Disable-AsarIntegrityFuse (Join-Path $staging $fuseFile)
        @{ schema = $script:PatchSchema; version = $state.Package.Version; source = $source; kind = $state.Package.Kind
            patch = $state.PatchHash; sites = $result.Sites; built = (Get-Date).ToString('o') } |
            ConvertTo-Json | Set-Content -Path (Join-Path $staging "$($script:Marker).json") -Encoding UTF8
        Remove-Runtime $state.Runtime
        Rename-Item -LiteralPath $staging -NewName (Split-Path $state.Runtime -Leaf)
        $state = Get-RuntimeState -AppPath $AppPath
    }
    # Drop other copies that are not open.
    Get-ChildItem -LiteralPath $state.Root -Directory -Filter 'runtime-*' |
        Where-Object { $_.FullName -ne $state.Runtime -and -not (Test-RuntimeInUse $_.FullName) } |
        ForEach-Object { try { Remove-Runtime $_.FullName } catch { } }
    $state
}

Export-ModuleMember -Function Get-ChatGPTPackage, Get-RuntimeState, Update-ProxyRuntime, Invoke-AsarPatch, Add-ProxyAgentToScript, Get-ProxyFixRoot, Remove-Runtime, Test-RuntimeInUse
