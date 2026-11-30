#Requires -Version 5.1
<#
.SYNOPSIS
  Starts ChatGPT with remote control working behind an HTTP proxy.
.DESCRIPTION
  1. Once a day: updates this tool (git fast-forward) and, unless disabled, the ChatGPT app.
  2. Builds a patched private copy of the installed ChatGPT app when the app version changed.
  3. Starts that copy. If anything fails, starts the normal ChatGPT app instead.
#>
param(
    [switch]$NoUpdate,
    [switch]$Rebuild,
    [switch]$BackgroundAppUpdate
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$ToolRoot = $PSScriptRoot
$DataRoot = Join-Path $env:LOCALAPPDATA 'ChatGPTProxyFix'
$LogFile = Join-Path $DataRoot 'launcher.log'
$SettingsFile = Join-Path $DataRoot 'settings.json'
New-Item -ItemType Directory -Force -Path $DataRoot | Out-Null

function Write-Log([string]$Message) {
    $line = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $Message
    Add-Content -Path $LogFile -Value $line -Encoding UTF8
    if ((Get-Item $LogFile).Length -gt 1MB) {
        Get-Content $LogFile -Tail 500 | Set-Content $LogFile -Encoding UTF8
    }
}

function Show-Message([string]$Text) {
    Add-Type -AssemblyName System.Windows.Forms
    [void][Windows.Forms.MessageBox]::Show($Text, 'ChatGPT Proxy Fix', 'OK', 'Warning')
}

function Get-Settings {
    $settings = [pscustomobject]@{ updateTool = $true; updateApp = $true; lastUpdateCheck = '' }
    if (Test-Path $SettingsFile) {
        try {
            $saved = Get-Content $SettingsFile -Raw | ConvertFrom-Json
            foreach ($name in 'updateTool', 'updateApp', 'lastUpdateCheck') {
                if ($saved.PSObject.Properties[$name]) { $settings.$name = $saved.$name }
            }
        } catch { Write-Log "settings.json unreadable; using defaults." }
    }
    $settings
}

function Invoke-Git([string[]]$Arguments, [int]$TimeoutSeconds = 60) {
    $git = Get-Command git.exe -ErrorAction SilentlyContinue
    if (-not $git) { return $null }
    $info = New-Object Diagnostics.ProcessStartInfo($git.Source, ((@('-C', "`"$ToolRoot`"") + $Arguments) -join ' '))
    $info.UseShellExecute = $false; $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true
    $info.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    $process = [Diagnostics.Process]::Start($info)
    $output = $process.StandardOutput.ReadToEndAsync()
    [void]$process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) { $process.Kill(); return $null }
    if ($process.ExitCode -ne 0) { return $null }
    $output.Result.Trim()
}

# Fast-forwards a clean checkout of the main branch. Returns $true when the code changed.
function Update-Tool {
    if (-not (Test-Path (Join-Path $ToolRoot '.git'))) { return $false }
    if ((Invoke-Git @('rev-parse', '--abbrev-ref', 'HEAD')) -ne 'main') { return $false }
    $dirty = Invoke-Git @('status', '--porcelain', '--untracked-files=no')
    if ($null -eq $dirty -or $dirty) { Write-Log 'Tool update skipped: checkout has local changes.'; return $false }
    $before = Invoke-Git @('rev-parse', 'HEAD')
    if ($null -eq (Invoke-Git @('fetch', '--quiet', 'origin', 'main') 120)) { Write-Log 'Tool update: fetch failed.'; return $false }
    if ($null -eq (Invoke-Git @('merge', '--ff-only', '--quiet', 'origin/main'))) { Write-Log 'Tool update: fast-forward not possible.'; return $false }
    $after = Invoke-Git @('rev-parse', 'HEAD')
    if ($before -ne $after) { Write-Log "Tool updated $before -> $after."; return $true }
    $false
}

function Start-StockChatGPT {
    $package = Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($package) { Start-Process "shell:AppsFolder\$($package.PackageFamilyName)!App" }
}

if ($BackgroundAppUpdate) {
    # Runs hidden while ChatGPT is open; the next start installs what it downloads.
    try {
        Import-Module (Join-Path $ToolRoot 'src\DesktopUpdate.psm1') -Force
        Write-Log (Save-ChatGPTUpdate -StateDirectory $DataRoot)
    } catch { Write-Log "App update download failed: $($_.Exception.Message)" }
    return
}

try {
    $settings = Get-Settings
    $privateRunning = @(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$DataRoot\*" })
    $stockRunning = @(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue | Where-Object { $_.Path -like '*\WindowsApps\*' })

    if ($privateRunning.Count -gt 0) {
        # Already running: hand over to the running instance (it focuses its window).
        Start-Process -FilePath $privateRunning[0].Path
        return
    }
    if ($stockRunning.Count -gt 0) {
        Show-Message "The normal ChatGPT app is running. Quit it from the system tray, then start 'ChatGPT (Proxy)' again."
        return
    }

    $dueForUpdate = $true
    if ($settings.lastUpdateCheck) {
        try { $dueForUpdate = ((Get-Date) - [datetime]$settings.lastUpdateCheck).TotalHours -ge 20 } catch { $dueForUpdate = $true }
    }
    $dueForUpdate = $dueForUpdate -and -not $NoUpdate
    if ($dueForUpdate) {
        $settings.lastUpdateCheck = (Get-Date).ToString('o')
        $settings | ConvertTo-Json | Set-Content -Path $SettingsFile -Encoding UTF8
        if ($settings.updateTool) {
            try {
                if (Update-Tool) {
                    # Run the new launcher code once, without another update round.
                    & powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File (Join-Path $ToolRoot 'Start-ChatGPT.ps1') -NoUpdate
                    return
                }
            } catch { Write-Log "Tool update failed: $($_.Exception.Message)" }
        }
    }
    if ($settings.updateApp) {
        # Installs an app update downloaded during an earlier session (ChatGPT is closed now).
        try {
            Import-Module (Join-Path $ToolRoot 'src\DesktopUpdate.psm1') -Force
            $message = Install-ChatGPTUpdate -StateDirectory $DataRoot
            if ($message) { Write-Log $message }
        } catch { Write-Log "App update install failed: $($_.Exception.Message)" }
    }

    Import-Module (Join-Path $ToolRoot 'src\ProxyFix.psm1') -Force
    $state = Update-ProxyRuntime -Force:$Rebuild
    Write-Log "Starting patched ChatGPT $($state.Package.Version)."
    $exe = Join-Path $state.Runtime 'ChatGPT.exe'
    Start-Process -FilePath $exe -WorkingDirectory $state.Runtime

    if ($dueForUpdate -and $settings.updateApp) {
        Start-Process -FilePath powershell.exe -WindowStyle Hidden -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
            '-File', "`"$(Join-Path $ToolRoot 'Start-ChatGPT.ps1')`"", '-BackgroundAppUpdate')
    }
} catch {
    Write-Log "Patched start failed: $($_.Exception.Message)"
    Start-StockChatGPT
    Show-Message ("ChatGPT started without the proxy fix, so remote control may not connect.`n`n" +
        "Reason: $($_.Exception.Message)`n`nLog: $LogFile")
}
