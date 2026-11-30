#Requires -Version 5.1
<#
.SYNOPSIS
  Removes ChatGPT Proxy Fix for the current user: shortcuts, background updater, patched copy
  and tool files. The normal ChatGPT app, your chats and your proxy settings are not touched.
#>
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'src\Common.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'src\ProxyFix.psm1') -Force
$DataRoot = Get-DataRoot
Set-Location -LiteralPath $env:TEMP

$running = @(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$DataRoot\*" })
if ($running.Count -gt 0) { throw 'ChatGPT (Proxy) is running. Quit it from the system tray first.' }

Unregister-UpdateTask
Write-Host 'Removed the background updater task.'

# Shortcuts that start the launcher (ours and the ones it redirected).
$shell = New-Object -ComObject WScript.Shell
$folders = @([Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Startup'),
    (Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar')) | Where-Object { Test-Path $_ }
foreach ($folder in $folders) {
    foreach ($file in Get-ChildItem -LiteralPath $folder -Filter '*.lnk' -Recurse -Depth 1 -ErrorAction SilentlyContinue) {
        $link = $shell.CreateShortcut($file.FullName)
        if ("$($link.TargetPath) $($link.Arguments)" -match '\\ChatGPTProxyFix\\') {
            Remove-Item -LiteralPath $file.FullName -Force
            Write-Host "Removed $($file.FullName)"
        }
    }
}

if (Test-Path $DataRoot) {
    Get-ChildItem -LiteralPath $DataRoot -Directory -Filter 'runtime-*' | ForEach-Object { Remove-Runtime $_.FullName }
    # Keep the backup of v1.x shortcuts that Install.ps1 moved aside.
    Get-ChildItem -LiteralPath $DataRoot -Force | Where-Object { $_.Name -ne 'legacy-shortcuts' } |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force }
    if (-not (Get-ChildItem -LiteralPath $DataRoot -Force)) { Remove-Item -LiteralPath $DataRoot -Force }
    Write-Host "Removed $DataRoot"
}
Write-Host 'ChatGPT Proxy Fix is uninstalled.'
