#Requires -Version 5.1
<#
.SYNOPSIS
  Starts ChatGPT with remote control working behind an HTTP proxy.
.DESCRIPTION
  Starts the patched private copy of the installed ChatGPT app (Store, MSIX or folder install).
  Normal starts use no network: the hourly background updater (Update.ps1) keeps the tool
  and the copy current. When the patch fails, it fetches a quick fix once and retries; if
  that fails too, it starts the normal ChatGPT app and says why.
#>
param([switch]$Rebuild)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'src\Common.psm1') -Force
$DataRoot = Get-DataRoot
Set-Location -LiteralPath $DataRoot

function Show-Message([string]$Text) {
    Add-Type -AssemblyName System.Windows.Forms
    [void][Windows.Forms.MessageBox]::Show($Text, 'ChatGPT Proxy Fix', 'OK', 'Warning')
}

function Start-Hidden([string]$Script, [string]$Extra = '') {
    $command = Get-HiddenCommand $Script $Extra
    Start-Process -FilePath $command.Target -ArgumentList $command.Arguments -WindowStyle Hidden
}

function Start-NormalChatGPT($Package) {
    if ($Package -and $Package.Kind -eq 'Folder') { Start-Process -FilePath (Join-Path $Package.AppPath 'ChatGPT.exe'); return }
    $appx = Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($appx) { Start-Process "shell:AppsFolder\$($appx.PackageFamilyName)!App" }
}

$package = $null
try {
    $settings = Get-Settings
    $all = @(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue | Where-Object { $_.Path })
    $private = @($all | Where-Object { $_.Path -like "$DataRoot\*" })
    if ($private.Count -gt 0) {
        # Already open: the running copy brings its window to the front.
        Start-Process -FilePath $private[0].Path
        return
    }
    if ($all.Count -gt 0) {
        Show-Message "The normal ChatGPT app is open. Quit it from the system tray (right-click the icon, Quit), then start ChatGPT again."
        return
    }

    Import-Module (Join-Path $PSScriptRoot 'src\ProxyFix.psm1') -Force
    if ($settings.updateApp) {
        # Installs an app update the background updater downloaded earlier (ChatGPT is closed now).
        try {
            Import-Module (Join-Path $PSScriptRoot 'src\DesktopUpdate.psm1') -Force
            $message = Install-ChatGPTUpdate -StateDirectory $DataRoot
            if ($message) { Write-Log $message }
        } catch { Write-Log "App update install failed: $($_.Exception.Message)" }
    }

    try {
        $state = Update-ProxyRuntime -Force:$Rebuild -AppPath $settings.appPath
    } catch {
        # A new ChatGPT version may need a quick fix: fetch the latest tool once, then retry with it.
        Write-Log "Patch failed ($($_.Exception.Message)); checking for a quick fix."
        $updated = $false
        try { $updated = Update-Tool -Settings $settings -Force; Save-Settings $settings } catch { Write-Log "Quick-fix check failed: $($_.Exception.Message)" }
        if (-not $updated) { throw }
        & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -ExecutionPolicy Bypass -File (Join-Path (Get-ToolDir) 'Start-ChatGPT.ps1')
        return
    }
    $package = $state.Package

    # The patched app finds the proxy in HTTPS_PROXY; fill it in from settings or Windows when it is not set.
    $proxy = Get-EffectiveProxy $settings
    if ($proxy -and -not (@($env:HTTPS_PROXY, $env:https_proxy, $env:ALL_PROXY, $env:all_proxy) | Where-Object { $_ })) {
        $env:HTTPS_PROXY = $proxy
    }
    Write-Log "Starting patched ChatGPT $($package.Version) ($($package.Kind)), proxy: $(if ($proxy) { $proxy } else { 'none' })."
    Start-Process -FilePath (Join-Path $state.Runtime 'ChatGPT.exe') -WorkingDirectory $state.Runtime

    # Background updater as a safety net when the scheduled task is missing or has not run lately.
    if ((Test-Due $settings.lastToolCheck 6) -or -not (Test-UpdateTask)) { Start-Hidden 'Update.ps1' }
} catch {
    Write-Log "Patched start failed: $($_.Exception.Message)"
    Start-NormalChatGPT $package
    Show-Message ("ChatGPT started without the proxy fix, so remote control may not connect.`n`n" +
        "Reason: $($_.Exception.Message)`n`nLog: $(Join-Path $DataRoot 'launcher.log')")
}
