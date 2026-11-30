#Requires -Version 5.1
<#
.SYNOPSIS
  Removes the 'ChatGPT (Proxy)' shortcuts and the patched ChatGPT copy for the current user.
  The normal ChatGPT app, your chats and your HTTPS_PROXY variable are not touched.
#>
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$DataRoot = Join-Path $env:LOCALAPPDATA 'ChatGPTProxyFix'
Import-Module (Join-Path $PSScriptRoot 'src\ProxyFix.psm1') -Force

$running = @(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$DataRoot\*" })
if ($running.Count -gt 0) { throw 'ChatGPT (Proxy) is running. Quit it from the system tray first.' }

foreach ($folder in [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Startup')) {
    $link = Join-Path $folder 'ChatGPT (Proxy).lnk'
    if (Test-Path $link) { Remove-Item -LiteralPath $link -Force; Write-Host "Removed $link" }
}
if (Test-Path $DataRoot) {
    Get-ChildItem -LiteralPath $DataRoot -Directory -Filter 'runtime-*' | ForEach-Object { Remove-Runtime $_.FullName }
    # Keep the backup of v1.x shortcuts that Install.ps1 moved aside.
    Get-ChildItem -LiteralPath $DataRoot -Force | Where-Object { $_.Name -ne 'legacy-shortcuts' } |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force }
    if (-not (Get-ChildItem -LiteralPath $DataRoot -Force)) { Remove-Item -LiteralPath $DataRoot -Force }
    Write-Host "Removed the patched ChatGPT copy and settings from $DataRoot"
}
Write-Host 'ChatGPT Proxy Fix is uninstalled. You can delete this folder too.'
