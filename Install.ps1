#Requires -Version 5.1
<#
.SYNOPSIS
  Installs the 'ChatGPT (Proxy)' shortcuts for the current user. No admin rights needed.
.PARAMETER Proxy
  Optional proxy URL, for example http://proxy.example.com:8080. Saved as the user's
  HTTPS_PROXY variable. Leave it out when HTTPS_PROXY is already set.
.PARAMETER NoAppUpdate
  Do not update the ChatGPT app from OpenAI's download server (use when the Store updates it).
.PARAMETER NoToolUpdate
  Do not update this tool automatically.
.PARAMETER StartAtSignIn
  Also start ChatGPT (Proxy) when you sign in to Windows.
#>
param(
    [string]$Proxy,
    [switch]$NoAppUpdate,
    [switch]$NoToolUpdate,
    [switch]$StartAtSignIn,
    [switch]$NoDesktopShortcut
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$ToolRoot = $PSScriptRoot
$DataRoot = Join-Path $env:LOCALAPPDATA 'ChatGPTProxyFix'
New-Item -ItemType Directory -Force -Path $DataRoot | Out-Null
Import-Module (Join-Path $ToolRoot 'src\ProxyFix.psm1') -Force

if ($Proxy) {
    if ($Proxy -notmatch '^https?://[^/\s]+/?$') { throw "Proxy must look like http://host:port, got '$Proxy'." }
    [Environment]::SetEnvironmentVariable('HTTPS_PROXY', $Proxy.TrimEnd('/'), 'User')
    $env:HTTPS_PROXY = $Proxy.TrimEnd('/')
    Write-Host "HTTPS_PROXY set to $($env:HTTPS_PROXY) for your user."
}
$effectiveProxy = @($env:HTTPS_PROXY, $env:https_proxy, $env:ALL_PROXY, $env:all_proxy) | Where-Object { $_ } | Select-Object -First 1
if (-not $effectiveProxy) { Write-Warning 'HTTPS_PROXY is not set. Without it, the patched app connects directly, like the normal app.' }

Write-Host 'Building the patched ChatGPT copy (about 20 seconds)...'
$state = Update-ProxyRuntime
Write-Host "Patched ChatGPT $($state.Package.Version) is ready in $($state.Runtime)."

$icon = Join-Path $DataRoot 'chatgpt.ico'
Copy-Item -LiteralPath (Join-Path $state.Package.AppPath 'resources\icon-chatgpt.ico') -Destination $icon -Force

@{ updateTool = -not $NoToolUpdate; updateApp = -not $NoAppUpdate; lastUpdateCheck = (Get-Date).ToString('o') } |
    ConvertTo-Json | Set-Content -Path (Join-Path $DataRoot 'settings.json') -Encoding UTF8

$shell = New-Object -ComObject WScript.Shell
function New-Shortcut([string]$Path) {
    $link = $shell.CreateShortcut($Path)
    $link.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $link.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $ToolRoot 'Start-ChatGPT.ps1')`""
    $link.WorkingDirectory = $ToolRoot
    $link.IconLocation = $icon
    $link.WindowStyle = 7
    $link.Description = 'ChatGPT with remote control through the HTTP proxy'
    $link.Save()
    Write-Host "Shortcut: $Path"
}
# Move shortcuts of older Remote Enabler versions (v1.x) aside so they do not start a second ChatGPT.
$legacyRoots = @('\CodexRemoteFeatures\', '\ChatGPTRemoteEnabler\', '\ChatGPTUpdater\')
$backup = Join-Path $DataRoot 'legacy-shortcuts'
foreach ($folder in [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Startup')) {
    foreach ($file in Get-ChildItem -LiteralPath $folder -Filter '*.lnk' -ErrorAction SilentlyContinue) {
        $link = $shell.CreateShortcut($file.FullName)
        $text = "$($link.TargetPath) $($link.Arguments)"
        if (-not ($legacyRoots | Where-Object { $text.IndexOf($_, [StringComparison]::OrdinalIgnoreCase) -ge 0 })) { continue }
        New-Item -ItemType Directory -Force -Path $backup | Out-Null
        $where = Split-Path $folder -Leaf
        Move-Item -LiteralPath $file.FullName -Destination (Join-Path $backup "$where - $($file.Name)") -Force
        Write-Host "Moved old shortcut $($file.FullName) to $backup"
    }
}

$programs = [Environment]::GetFolderPath('Programs')
New-Shortcut (Join-Path $programs 'ChatGPT (Proxy).lnk')
if (-not $NoDesktopShortcut) { New-Shortcut (Join-Path ([Environment]::GetFolderPath('Desktop')) 'ChatGPT (Proxy).lnk') }
$startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'ChatGPT (Proxy).lnk'
if ($StartAtSignIn) { New-Shortcut $startup } elseif (Test-Path $startup) { Remove-Item -LiteralPath $startup -Force }

Write-Host ''
Write-Host "Done. Quit the normal ChatGPT app from the tray, then open 'ChatGPT (Proxy)' from the Start menu."
