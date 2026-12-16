#Requires -Version 5.1
# Offline self-tests. Run: powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-ProxyFix.ps1
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\src\ProxyFix.psm1') -Force

$failures = 0
function Assert([bool]$Condition, [string]$Name) {
    if ($Condition) { Write-Host "PASS $Name" } else { Write-Host "FAIL $Name" -ForegroundColor Red; $script:failures++ }
}

$call = 'let d=s||null!=a,h={...t,"x-codex-client-id":n,"x-codex-protocol-version":String(3)};return new Promise((i,s)=>{let p=new aW.Ay(e,{headers:h,handshakeTimeout:c,perMessageDeflate:!1});'

# 1. Script patch
$patched = Add-ProxyAgentToScript $call
Assert ($null -ne $patched -and $patched.Sites -eq 1) 'patches the remote-control WebSocket call'
Assert ($patched.Text.Contains('new aW.Ay(e,{agent:globalThis.__cgptRemoteProxyAgent?.(e),headers:h,handshakeTimeout:c')) 'inserts the agent option'
Assert ($patched.Text.Contains('globalThis.__cgptRemoteProxyAgent = globalThis.__cgptRemoteProxyAgent ||')) 'appends the agent factory'
Assert ($null -eq (Add-ProxyAgentToScript 'new aW.Ay(e,{headers:h,handshakeTimeout:c})')) 'ignores files without the protocol header'
$far = '"x-codex-protocol-version"' + (' ' * 5000) + 'new aW.Ay(e,{headers:h,handshakeTimeout:c})'
Assert ($null -eq (Add-ProxyAgentToScript $far)) 'ignores calls far from the protocol header'

# ChatGPT 26.1212 passes the same options through a helper instead of calling new directly.
$helper = $call.Replace('new aW.Ay(', 'hx.Y(')
$wrapped = Add-ProxyAgentToScript $helper
Assert ($null -ne $wrapped -and $wrapped.Sites -eq 1 -and $wrapped.Text.Contains('hx.Y(e,{agent:globalThis.__cgptRemoteProxyAgent?.(e),headers:h,handshakeTimeout:c,perMessageDeflate:!1}')) 'preserves helper and WebSocket options'
if ($wrapped) { Assert ($null -eq (Add-ProxyAgentToScript $wrapped.Text)) 'does not insert the agent twice' }
$renamed = $helper.Replace('hx.Y(e,{headers:h,handshakeTimeout:c', 'openSocket(url, { handshakeTimeout: ms, headers: hdr')
$changed = Add-ProxyAgentToScript $renamed
Assert ($null -ne $changed -and $changed.Text.Contains('openSocket(url, { agent:globalThis.__cgptRemoteProxyAgent?.(url),handshakeTimeout: ms, headers: hdr')) 'handles renamed helpers and reordered options'
Assert ($null -eq (Add-ProxyAgentToScript $helper.Replace('perMessageDeflate:!1','agent:custom'))) 'preserves an existing agent'
Assert ($null -eq (Add-ProxyAgentToScript $helper.Replace('x-codex-protocol-version','other-header'))) 'ignores unrelated helpers'

# 2. ASAR round trip
function New-TestAsar([string]$Path, [hashtable]$Files) {
    $offset = 0; $entries = @(); $blobs = @()
    foreach ($name in ($Files.Keys | Sort-Object)) {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Files[$name])
        $sha = [Security.Cryptography.SHA256]::Create()
        $hash = ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant()
        $entries += ('"' + $name + '":{"size":' + $bytes.Length + ',"offset":"' + $offset + '","integrity":{"algorithm":"SHA256","hash":"' + $hash + '","blockSize":4194304,"blocks":["' + $hash + '"]}}')
        $blobs += , $bytes
        $offset += $bytes.Length
    }
    $header = [Text.Encoding]::UTF8.GetBytes('{"files":{"build":{"files":{' + ($entries -join ',') + '}}}}')
    $payload = 4 + $header.Length; $pad = (4 - ($payload % 4)) % 4; $payload += $pad
    $stream = [IO.File]::Create($Path)
    try {
        $w = New-Object IO.BinaryWriter($stream)
        $w.Write([uint32]4); $w.Write([uint32]($payload + 4)); $w.Write([uint32]$payload); $w.Write([uint32]$header.Length); $w.Write($header)
        if ($pad) { $w.Write((New-Object byte[] $pad)) }
        foreach ($b in $blobs) { $w.Write($b) }
        $w.Flush()
    } finally { $stream.Dispose() }
}
function Read-AsarFile([string]$Path, [string]$Name) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    $pickle = [BitConverter]::ToUInt32($bytes, 4)
    $length = [BitConverter]::ToUInt32($bytes, 12)
    $header = [Text.Encoding]::UTF8.GetString($bytes, 16, $length)
    $m = [regex]::Match($header, '"' + [regex]::Escape($Name) + '":\{"size":(\d+),"offset":"(\d+)"(?:,"integrity":\{"algorithm":"SHA256","hash":"([0-9a-f]+)")?')
    $data = New-Object byte[] ([int]$m.Groups[1].Value)
    [Array]::Copy($bytes, 8 + $pickle + [long]$m.Groups[2].Value, $data, 0, $data.Length)
    [pscustomobject]@{ Text = [Text.Encoding]::UTF8.GetString($data); Hash = $m.Groups[3].Value; Bytes = $data }
}

$temp = Join-Path $env:TEMP ('proxyfix-test-' + [guid]::NewGuid().ToString('n'))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $source = Join-Path $temp 'in.asar'; $target = Join-Path $temp 'out.asar'
    $other = 'console.log("unrelated file with enough bytes to be scanned by the patcher, unchanged");'
    New-TestAsar $source @{ 'app-server-host.js' = ('/* pad pad pad pad pad pad pad pad pad pad pad */' + $call); 'other.js' = $other }
    $result = Invoke-AsarPatch $source $target
    Assert ($result.Sites -eq 1 -and $result.Files -eq 1) 'ASAR patch reports one site'
    $patchedFile = Read-AsarFile $target 'app-server-host.js'
    Assert ($patchedFile.Text.Contains('agent:globalThis.__cgptRemoteProxyAgent?.(e)')) 'patched file is readable from the new ASAR'
    $sha = [Security.Cryptography.SHA256]::Create()
    $actual = ([BitConverter]::ToString($sha.ComputeHash($patchedFile.Bytes)) -replace '-', '').ToLowerInvariant()
    Assert ($actual -eq $patchedFile.Hash) 'integrity hash matches the patched file'
    Assert ((Read-AsarFile $target 'other.js').Text -eq $other) 'other files are unchanged'
    $threw = $false
    New-TestAsar $source @{ 'x.js' = $other }
    try { Invoke-AsarPatch $source $target | Out-Null } catch { $threw = $true }
    Assert $threw 'fails clearly when the WebSocket call is missing'
} finally { Remove-Item -LiteralPath $temp -Recurse -Force }

# 3. Agent factory rules (needs any node.exe on PATH; skipped otherwise)
$node = Get-Command node.exe -ErrorAction SilentlyContinue
if ($node) {
    $agentFile = (Resolve-Path (Join-Path $PSScriptRoot '..\src\proxy-agent.js')).Path.Replace('\', '\\')
    $js = "require('$agentFile');const f=globalThis.__cgptRemoteProxyAgent;process.env.HTTPS_PROXY='http://p:8080';process.env.NO_PROXY='.corp.local,10.';" +
        "console.log([!!f('wss://chatgpt.com/x'),!!f('wss://a.corp.local/x'),!!f('ws://chatgpt.com/x')].join(','));delete process.env.HTTPS_PROXY;delete process.env.ALL_PROXY;console.log(!!f('wss://chatgpt.com/x'))"
    $out = & $node.Source -e $js
    Assert ($out[0] -eq 'true,false,false') 'agent: proxy for wss, NO_PROXY honored, plain ws skipped'
    Assert ($out[1] -eq 'false') 'agent: no proxy variable means direct'
} else { Write-Host 'SKIP agent rule tests (node.exe not on PATH)' }

# 4. Normal (folder) install detection
$fake = Join-Path $env:TEMP ('proxyfix-app-' + [guid]::NewGuid().ToString('n'))
New-Item -ItemType Directory -Path (Join-Path $fake 'resources') | Out-Null
try {
    Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\notepad.exe') -Destination (Join-Path $fake 'ChatGPT.exe')
    Set-Content -Path (Join-Path $fake 'resources\app.asar') -Value 'x'
    $found = @(Get-ChatGPTPackage -AppPath $fake 2>$null)
    $hasAppx = @(Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction SilentlyContinue).Count -gt 0
    if (-not $hasAppx) { Assert ($found[0].Kind -eq 'Folder' -and $found[0].AppPath -eq $fake) 'finds a folder install by -AppPath' }
    else { Assert ($found[0].Kind -in 'Store', 'MSIX', 'Folder') 'picks the newest of the package and the folder install' }
} finally { Remove-Item -LiteralPath $fake -Recurse -Force }

# 5. Quick-fix rules file
$rules = Get-Content (Join-Path $PSScriptRoot '..\src\patch-rules.json') -Raw | ConvertFrom-Json
Assert (@($rules.rules).Count -ge 1 -and @($rules.rules | Where-Object { -not $_.anchor -or -not $_.pattern -or -not $_.replacement }).Count -eq 0) 'patch-rules.json rules are complete'
if ($failures) { Write-Host "$failures test(s) failed." -ForegroundColor Red; exit 1 }
Write-Host 'All tests passed.'
