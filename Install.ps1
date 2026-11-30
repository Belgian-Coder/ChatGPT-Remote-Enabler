#Requires -Version 5.1
<#
.SYNOPSIS
  Installs ChatGPT Proxy Fix for the current user. No admin rights needed.
.DESCRIPTION
  Copies the tool to %LOCALAPPDATA%\ChatGPTProxyFix\tool, builds the patched ChatGPT copy,
  creates the 'ChatGPT (Proxy)' shortcut, points existing ChatGPT shortcuts at it, and
  registers the hourly background updater. Running it again repairs or updates the install.
.PARAMETER Proxy
  Proxy URL such as http://proxy.example.com:8080. Only needed when neither HTTPS_PROXY nor
  the Windows proxy settings point to the proxy.
.PARAMETER AppPath
  Folder of a normal (non-Store) ChatGPT install, when it is not found automatically.
#>
param(
    [string]$Proxy,
    [string]$AppPath,
    [switch]$NoAppUpdate,
    [switch]$NoToolUpdate,
    [switch]$StartAtSignIn,
    [switch]$NoDesktopShortcut,
    [string]$SourceCommit
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'src\Common.psm1') -Force
$DataRoot = Get-DataRoot
$ToolDir = Get-ToolDir
New-Item -ItemType Directory -Force -Path $DataRoot | Out-Null

# 1. Tool files in a fixed place, independent of where this copy came from.
Install-ToolFiles -Source $PSScriptRoot
Import-Module (Join-Path $ToolDir 'src\Common.psm1') -Force
Import-Module (Join-Path $ToolDir 'src\ProxyFix.psm1') -Force
Write-Host "Tool installed in $ToolDir"

# 2. Settings.
$settings = Get-Settings
if ($Proxy) {
    if ($Proxy -notmatch '^https?://[^/\s]+/?$') { throw "Proxy must look like http://host:port, got '$Proxy'." }
    $settings.proxy = $Proxy.TrimEnd('/')
}
if ($PSBoundParameters.ContainsKey('AppPath')) { $settings.appPath = $AppPath }
$settings.updateApp = -not $NoAppUpdate
$settings.updateTool = -not $NoToolUpdate
if ($SourceCommit) { $settings.toolCommit = $SourceCommit }
elseif (Test-Path (Join-Path $PSScriptRoot '.git')) {
    $head = & git -C $PSScriptRoot rev-parse HEAD 2>$null
    if ($LASTEXITCODE -eq 0 -and $head) { $settings.toolCommit = "$head".Trim() }
}
$settings.lastToolCheck = (Get-Date).ToString('o')
Save-Settings $settings

$effective = Get-EffectiveProxy $settings
if ($effective) { Write-Host "Proxy: $effective" }
else { Write-Warning 'No proxy found (HTTPS_PROXY, -Proxy or Windows settings). Without one, remote control connects directly, like the normal app.' }

# 3. Patched copy.
Write-Host 'Building the patched ChatGPT copy (a few seconds)...'
$state = Get-RuntimeState -AppPath $settings.appPath
if ($state.Current -or -not (Test-RuntimeInUse $state.Runtime)) { $state = Update-ProxyRuntime -AppPath $settings.appPath }
else { Write-Host 'ChatGPT (Proxy) is open; the copy is rebuilt after you close it.' }
Write-Host "ChatGPT $($state.Package.Version) ($($state.Package.Kind) install) found in $($state.Package.AppPath)"
Copy-Item -LiteralPath (Join-Path $state.Package.AppPath 'resources\icon-chatgpt.ico') -Destination (Join-Path $DataRoot 'chatgpt.ico') -Force -ErrorAction SilentlyContinue


# 4. Shortcuts: our own, plus existing ChatGPT shortcuts that can be redirected.
$programs = [Environment]::GetFolderPath('Programs')
Set-LauncherShortcut (Join-Path $programs 'ChatGPT (Proxy).lnk')
Write-Host "Shortcut: $(Join-Path $programs 'ChatGPT (Proxy).lnk')"
$desktop = Join-Path ([Environment]::GetFolderPath('Desktop')) 'ChatGPT (Proxy).lnk'
if (-not $NoDesktopShortcut) { Set-LauncherShortcut $desktop; Write-Host "Shortcut: $desktop" }
$startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'ChatGPT (Proxy).lnk'
if ($StartAtSignIn) { Set-LauncherShortcut $startup; Write-Host "Shortcut: $startup" }
elseif (Test-Path $startup) { Remove-Item -LiteralPath $startup -Force }
# Move shortcuts of Remote Enabler v1.x aside so they do not start a second ChatGPT.
$shell = New-Object -ComObject WScript.Shell
$backup = Join-Path $DataRoot 'legacy-shortcuts'
foreach ($folder in [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Startup')) {
    foreach ($file in Get-ChildItem -LiteralPath $folder -Filter '*.lnk' -ErrorAction SilentlyContinue) {
        $link = $shell.CreateShortcut($file.FullName)
        if ("$($link.TargetPath) $($link.Arguments)" -notmatch '\\(CodexRemoteFeatures|ChatGPTRemoteEnabler|ChatGPTUpdater)\\') { continue }
        New-Item -ItemType Directory -Force -Path $backup | Out-Null
        Move-Item -LiteralPath $file.FullName -Destination (Join-Path $backup "$(Split-Path $folder -Leaf) - $($file.Name)") -Force
        Write-Host "Moved old v1.x shortcut $($file.FullName) to $backup"
    }
}
$appExes = @()
if ($state.Package.Kind -eq 'Folder') { $appExes += Join-Path $state.Package.AppPath 'ChatGPT.exe' }
$redirected = Repair-Shortcuts -AppExePaths $appExes
if ($redirected) { Write-Host "Redirected $redirected existing ChatGPT shortcut(s) to the proxy launcher." }

# 5. Background updater.
try {
    Register-UpdateTask
    Write-Host 'Background updater: scheduled task, at sign-in, every hour and right after ChatGPT updates.'
} catch {
    Write-Warning "Scheduled task not allowed here ($($_.Exception.Message)). Updates run when you start ChatGPT instead."
}


Write-Host ''
Write-Host "Done. Quit the normal ChatGPT app from the tray, then open 'ChatGPT (Proxy)' from the Start menu."
