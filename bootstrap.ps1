# One-line installer. Run in Windows PowerShell (no admin):
#   irm https://raw.githubusercontent.com/Belgian-Coder/ChatGPT-Remote-Enabler/main/bootstrap.ps1 | iex
# Downloads the latest tool (no Git needed) and runs Install.ps1 with default options.
# To pass options, set $ProxyFixArgs first, for example:  $ProxyFixArgs = @{ Proxy = 'http://proxy:8080' }
& {
    $ErrorActionPreference = 'Stop'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $repository = 'Belgian-Coder/ChatGPT-Remote-Enabler'
    $work = Join-Path $env:TEMP ('chatgpt-proxy-fix-' + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
        $client = New-Object Net.WebClient
        $client.Headers['User-Agent'] = 'ChatGPTProxyFix/2'
        $proxyText = @($env:HTTPS_PROXY, $env:https_proxy) | Where-Object { $_ } | Select-Object -First 1
        if ($proxyText) { $client.Proxy = New-Object Net.WebProxy($proxyText) } else { $client.Proxy = [Net.WebRequest]::GetSystemWebProxy() }
        $client.Proxy.Credentials = [Net.CredentialCache]::DefaultCredentials
        $refs = $client.DownloadString("https://github.com/$repository.git/info/refs?service=git-upload-pack")
        $commit = [regex]::Match($refs, '([0-9a-f]{40}) refs/heads/main(?:\x00|\n)').Groups[1].Value
        if (-not $commit) { throw 'Could not read the latest version from GitHub.' }
        Write-Host "Downloading ChatGPT Proxy Fix ($($commit.Substring(0, 7)))..."
        $zip = Join-Path $work 'tool.zip'
        $client.DownloadFile("https://codeload.github.com/$repository/zip/$commit", $zip)
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($zip, (Join-Path $work 'x'))
        $root = Get-ChildItem -LiteralPath (Join-Path $work 'x') -Directory | Select-Object -First 1
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root.FullName 'Install.ps1'), '-SourceCommit', $commit)
        $extra = Get-Variable -Name ProxyFixArgs -Scope Global -ValueOnly -ErrorAction SilentlyContinue
        if ($extra) {
            foreach ($key in $extra.Keys) {
                if ($extra[$key] -is [bool] -or $extra[$key] -is [switch]) { if ($extra[$key]) { $arguments += "-$key" } }
                else { $arguments += "-$key"; $arguments += [string]$extra[$key] }
            }
        }
        & powershell.exe @arguments
        if ($LASTEXITCODE) { Write-Warning "Install.ps1 failed (exit code $LASTEXITCODE)." }
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}
