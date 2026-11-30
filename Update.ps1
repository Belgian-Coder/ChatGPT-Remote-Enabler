#Requires -Version 5.1
<#
.SYNOPSIS
  Background updater. Runs hidden every hour and at sign-in (scheduled task), never needs admin.
.DESCRIPTION
  1. Tool: one small GitHub check; new code (including quick fixes in src\patch-rules.json)
     is installed within the hour.
  2. Shortcuts: points ChatGPT shortcuts at the launcher again (the app recreates its own).
  3. Patched copy: built ahead of time for a new ChatGPT version or a new patch, so the next
     start is instant.
  4. ChatGPT app (optional, once a day): downloads OpenAI's official MSIX and installs it when
     ChatGPT is closed.
.PARAMETER Force
  Check everything now, ignoring the hourly/daily timers.
#>
param(
    [switch]$Force,
    [switch]$NoToolUpdate
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'src\Common.psm1') -Force
$DataRoot = Get-DataRoot
Set-Location -LiteralPath $DataRoot

# One updater at a time.
$lockPath = Join-Path $DataRoot 'update.lock'
try { $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None') } catch { return }
try {
    $settings = Get-Settings

    if (-not $NoToolUpdate) {
        $updated = $false
        try { $updated = Update-Tool -Settings $settings -Force:$Force } catch { Write-Log "Tool update failed: $($_.Exception.Message)" }
        Save-Settings $settings
        if ($updated) {
            # Continue with the new code.
            $lock.Dispose(); $lock = $null
            $next = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path (Get-ToolDir) 'Update.ps1'), '-NoToolUpdate')
            if ($Force) { $next += '-Force' }
            & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') @next
            return
        }
    }

    Import-Module (Join-Path $PSScriptRoot 'src\ProxyFix.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot 'src\DesktopUpdate.psm1') -Force

    if ($settings.updateApp) {
        $closed = @(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue).Count -eq 0
        if ($closed) {
            try { $message = Install-ChatGPTUpdate -StateDirectory $DataRoot; if ($message) { Write-Log $message } }
            catch { Write-Log "App update install failed: $($_.Exception.Message)" }
        }
        if ($Force -or (Test-Due $settings.lastAppCheck 20)) {
            $settings.lastAppCheck = (Get-Date).ToString('o')
            Save-Settings $settings
            try { Write-Log (Save-ChatGPTUpdate -StateDirectory $DataRoot) } catch { Write-Log "App update download failed: $($_.Exception.Message)" }
            if ($closed -and @(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue).Count -eq 0) {
                try { $message = Install-ChatGPTUpdate -StateDirectory $DataRoot; if ($message) { Write-Log $message } }
                catch { Write-Log "App update install failed: $($_.Exception.Message)" }
            }
        }
    }

    $package = $null
    try {
        $before = Get-RuntimeState -AppPath $settings.appPath
        $package = $before.Package
        if ($before.Current -or -not (Test-RuntimeInUse $before.Runtime)) {
            # Builds when needed and removes copies that are no longer open.
            $state = Update-ProxyRuntime -AppPath $settings.appPath
            if (-not $before.Current) { Write-Log "Patched copy ready for ChatGPT $($state.Package.Version) ($($state.Package.Kind))." }
        }
    } catch { Write-Log "Patched copy not built: $($_.Exception.Message)" }

    $appExes = @()
    if ($package -and $package.Kind -eq 'Folder') { $appExes += Join-Path $package.AppPath 'ChatGPT.exe' }
    try { [void](Repair-Shortcuts -AppExePaths $appExes) } catch { Write-Log "Shortcut repair failed: $($_.Exception.Message)" }
} finally {
    if ($lock) { $lock.Dispose() }
}
