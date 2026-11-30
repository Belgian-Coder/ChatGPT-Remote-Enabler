#Requires -Version 5.1
# Optional updater for the ChatGPT desktop app on machines where the Microsoft Store
# does not update it. Two steps, so ChatGPT never waits for a download:
#   Save-ChatGPTUpdate    runs in the background while ChatGPT is open. It downloads OpenAI's
#                         official MSIX only when the server copy changed, verifies it, and
#                         keeps it only when it is newer than the installed app.
#   Install-ChatGPTUpdate runs at the next start, while ChatGPT is closed, and installs it.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:MsixUrl = 'https://persistent.oaistatic.com/codex-app-prod/ChatGPT-x64.msix'
$script:PackageName = 'OpenAI.Codex'
$script:Publisher = 'CN=50BDFD77-8903-4850-9FFE-6E8522F64D5B'

function Get-UpdatePaths([string]$StateDirectory) {
    $folder = Join-Path $StateDirectory 'update'
    [pscustomobject]@{
        Folder = $folder
        State = Join-Path $folder 'state.json'
        Staged = Join-Path $folder 'ChatGPT-x64.msix'
        # Must end in .msix: Windows picks the signature verifier by file extension.
        Partial = Join-Path $folder 'ChatGPT-x64.download.msix'
    }
}

function Read-UpdateState($Paths) {
    if (-not (Test-Path $Paths.State)) { return $null }
    try { Get-Content $Paths.State -Raw | ConvertFrom-Json } catch { $null }
}

function New-UpdateHttpClient {
    Add-Type -AssemblyName System.Net.Http
    $handler = New-Object Net.Http.HttpClientHandler
    $proxyText = @($env:HTTPS_PROXY, $env:https_proxy, $env:ALL_PROXY, $env:all_proxy) | Where-Object { $_ } | Select-Object -First 1
    if ($proxyText) {
        if ($proxyText -notmatch '://') { $proxyText = 'http://' + $proxyText }
        $proxy = New-Object Net.WebProxy($proxyText)
        $proxy.UseDefaultCredentials = $true
        $handler.Proxy = $proxy
        $handler.UseProxy = $true
    }
    $client = New-Object Net.Http.HttpClient($handler)
    $client.Timeout = [TimeSpan]::FromMinutes(60)
    $client.DefaultRequestHeaders.UserAgent.ParseAdd('ChatGPTProxyFix-Updater/2')
    $client
}

function Get-InstalledChatGPT {
    Get-AppxPackage -Name $script:PackageName -ErrorAction SilentlyContinue |
        Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1
}

function Read-MsixIdentity([string]$Path) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $entry = $zip.Entries | Where-Object { $_.FullName -ieq 'AppxManifest.xml' } | Select-Object -First 1
        if (-not $entry) { throw 'The MSIX has no AppxManifest.xml.' }
        $reader = New-Object IO.StreamReader($entry.Open())
        try { [xml]$xml = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $identity = $xml.SelectSingleNode("/*[local-name()='Package']/*[local-name()='Identity']")
        [pscustomobject]@{
            Name = $identity.GetAttribute('Name')
            Publisher = $identity.GetAttribute('Publisher')
            Version = [version]$identity.GetAttribute('Version')
            Architecture = $identity.GetAttribute('ProcessorArchitecture')
        }
    } finally { $zip.Dispose() }
}

function Test-OfficialMsix([string]$Path) {
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid') { throw "MSIX signature is not valid ($($signature.Status))." }
    $identity = Read-MsixIdentity $Path
    if ($identity.Name -ne $script:PackageName -or $identity.Publisher -cne $script:Publisher -or $identity.Architecture -ne 'x64') {
        throw 'The MSIX is not the official x64 ChatGPT package.'
    }
    $identity
}

# Background step. Returns a status line for the log.
function Save-ChatGPTUpdate {
    param([Parameter(Mandatory)][string]$StateDirectory)
    $installed = Get-InstalledChatGPT
    if (-not $installed -or $installed.Publisher -cne $script:Publisher) { return 'App update: official ChatGPT package not installed; skipped.' }
    $paths = Get-UpdatePaths $StateDirectory
    New-Item -ItemType Directory -Force -Path $paths.Folder | Out-Null
    $state = Read-UpdateState $paths
    if ((Test-Path $paths.Staged) -and $state -and [version]$state.serverVersion -gt [version]$installed.Version) {
        return "App update: $($state.serverVersion) is downloaded and installs at the next start."
    }

    $client = New-UpdateHttpClient
    try {
        $head = $client.SendAsync((New-Object Net.Http.HttpRequestMessage([Net.Http.HttpMethod]::Head, $script:MsixUrl))).GetAwaiter().GetResult()
        if (-not $head.IsSuccessStatusCode) { return "App update: check failed (HTTP $([int]$head.StatusCode))." }
        $etag = [string]$head.Headers.ETag
        if ($state -and $state.etag -eq $etag -and [version]$state.serverVersion -le [version]$installed.Version) {
            return "App update: ChatGPT $($installed.Version) is current."
        }
        $response = $client.GetAsync($script:MsixUrl, [Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        if (-not $response.IsSuccessStatusCode) { return "App update: download failed (HTTP $([int]$response.StatusCode))." }
        $source = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        $target = [IO.File]::Create($paths.Partial)
        try { $source.CopyTo($target, 4MB) } finally { $target.Dispose(); $source.Dispose() }
    } finally { $client.Dispose() }

    try {
        $identity = Test-OfficialMsix $paths.Partial
    } catch {
        Remove-Item -LiteralPath $paths.Partial -Force -ErrorAction SilentlyContinue
        return "App update: downloaded file rejected: $($_.Exception.Message)"
    }
    @{ etag = $etag; serverVersion = [string]$identity.Version; checked = (Get-Date).ToString('o') } |
        ConvertTo-Json | Set-Content -Path $paths.State -Encoding UTF8
    if ($identity.Version -le [version]$installed.Version) {
        Remove-Item -LiteralPath $paths.Partial -Force
        return "App update: ChatGPT $($installed.Version) is current."
    }
    Move-Item -LiteralPath $paths.Partial -Destination $paths.Staged -Force
    "App update: $($identity.Version) downloaded; it installs at the next start."
}

# Start step, while ChatGPT is closed. Returns a status line, or $null when nothing is staged.
function Install-ChatGPTUpdate {
    param([Parameter(Mandatory)][string]$StateDirectory)
    $paths = Get-UpdatePaths $StateDirectory
    if (-not (Test-Path $paths.Staged)) { return $null }
    $installed = Get-InstalledChatGPT
    try { $identity = Test-OfficialMsix $paths.Staged } catch {
        Remove-Item -LiteralPath $paths.Staged -Force -ErrorAction SilentlyContinue
        return "App update: staged package rejected and removed: $($_.Exception.Message)"
    }
    try {
        if ($installed -and $identity.Version -le [version]$installed.Version) {
            Remove-Item -LiteralPath $paths.Staged -Force
            return "App update: $($identity.Version) is already installed."
        }
        Add-AppxPackage -Path $paths.Staged -ErrorAction Stop
        Remove-Item -LiteralPath $paths.Staged -Force
        "App update: installed ChatGPT $($identity.Version)."
    } catch {
        # Keep the staged file; the next start tries again.
        "App update: install of the staged package failed: $($_.Exception.Message)"
    }
}

Export-ModuleMember -Function Save-ChatGPTUpdate, Install-ChatGPTUpdate, Read-MsixIdentity
