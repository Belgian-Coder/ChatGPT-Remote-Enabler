#Requires -Version 5.1
# Shared helpers: settings, log, proxy, shortcuts, tool self-update and the update task.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:DataRoot = Join-Path $env:LOCALAPPDATA 'ChatGPTProxyFix'
$script:ToolDir = Join-Path $script:DataRoot 'tool'
$script:LogFile = Join-Path $script:DataRoot 'launcher.log'
$script:SettingsFile = Join-Path $script:DataRoot 'settings.json'
$script:TaskName = 'ChatGPT Proxy Fix updater'
$script:ShortcutName = 'ChatGPT (Proxy).lnk'
$script:Defaults = [ordered]@{
    repository = 'Belgian-Coder/ChatGPT-Remote-Enabler'; branch = 'main'
    updateTool = $true; updateApp = $true; proxy = ''; appPath = ''
    lastToolCheck = ''; lastAppCheck = ''; toolCommit = ''
}

function Get-DataRoot { $script:DataRoot }
function Get-ToolDir { $script:ToolDir }

function Write-Log([string]$Message) {
    New-Item -ItemType Directory -Force -Path $script:DataRoot | Out-Null
    $line = '{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date), $PID, $Message
    try {
        Add-Content -Path $script:LogFile -Value $line -Encoding UTF8
        if ((Get-Item $script:LogFile).Length -gt 1MB) {
            Get-Content $script:LogFile -Tail 500 | Set-Content $script:LogFile -Encoding UTF8
        }
    } catch { }
}

function Get-Settings {
    $settings = [pscustomobject]$script:Defaults
    if (Test-Path $script:SettingsFile) {
        try {
            $saved = Get-Content $script:SettingsFile -Raw | ConvertFrom-Json
            foreach ($name in @($script:Defaults.Keys)) {
                if ($saved.PSObject.Properties[$name] -and $null -ne $saved.$name) { $settings.$name = $saved.$name }
            }
        } catch { Write-Log 'settings.json unreadable; using defaults.' }
    }
    $settings
}

function Save-Settings($Settings) {
    New-Item -ItemType Directory -Force -Path $script:DataRoot | Out-Null
    $temp = $script:SettingsFile + '.tmp'
    $Settings | ConvertTo-Json | Set-Content -Path $temp -Encoding UTF8
    Move-Item -LiteralPath $temp -Destination $script:SettingsFile -Force
}

function Test-Due([string]$Last, [double]$Hours) {
    if (-not $Last) { return $true }
    try { ((Get-Date) - [datetime]$Last).TotalHours -ge $Hours } catch { $true }
}

# Proxy for chatgpt.com: HTTPS_PROXY, then the saved setting, then the Windows proxy (incl. PAC).
function Get-EffectiveProxy($Settings) {
    $text = @($env:HTTPS_PROXY, $env:https_proxy, $env:ALL_PROXY, $env:all_proxy) | Where-Object { $_ } | Select-Object -First 1
    if ($text) { return $text }
    if ($Settings -and $Settings.proxy) { return $Settings.proxy }
    try {
        $target = New-Object Uri 'https://chatgpt.com/'
        $system = [Net.WebRequest]::GetSystemWebProxy().GetProxy($target)
        if ($system -and $system.Host -ne $target.Host) { return $system.GetLeftPart([UriPartial]::Authority) }
    } catch { }
    $null
}

function New-HttpClient($Settings, [int]$TimeoutSeconds = 30) {
    Add-Type -AssemblyName System.Net.Http
    $handler = New-Object Net.Http.HttpClientHandler
    $proxyText = Get-EffectiveProxy $Settings
    if ($proxyText) {
        if ($proxyText -notmatch '://') { $proxyText = 'http://' + $proxyText }
        $proxy = New-Object Net.WebProxy($proxyText)
        $proxy.UseDefaultCredentials = $true
        $handler.Proxy = $proxy
        $handler.UseProxy = $true
    }
    $client = New-Object Net.Http.HttpClient($handler)
    $client.Timeout = [TimeSpan]::FromSeconds($TimeoutSeconds)
    $client.DefaultRequestHeaders.UserAgent.ParseAdd('ChatGPTProxyFix/2')
    $client
}

# ---------------------------------------------------------------- tool self-update
# Checks the latest commit of the branch with one small request. When it changed, downloads the branch zip (tens of KB) and swaps it in.
# Returns $true when new code was installed.
function Update-Tool {
    param($Settings, [switch]$Force)
    if (-not $Settings.updateTool) { return $false }
    if (-not (Test-Path (Join-Path $script:ToolDir 'Start-ChatGPT.ps1'))) { return $false }
    if (Test-Path (Join-Path $script:ToolDir '.git')) { return $false }
    if (-not $Force -and -not (Test-Due $Settings.lastToolCheck 0.9)) { return $false }
    $Settings.lastToolCheck = (Get-Date).ToString('o')
    $client = New-HttpClient $Settings 60
    try {
        # Git's public ref list: no API rate limit and allowed by most proxies that allow GitHub.
        $response = $client.GetAsync("https://github.com/$($Settings.repository).git/info/refs?service=git-upload-pack").GetAwaiter().GetResult()
        if (-not $response.IsSuccessStatusCode) { Write-Log "Tool update: check failed (HTTP $([int]$response.StatusCode))."; return $false }
        $refs = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        $match = [regex]::Match($refs, '([0-9a-f]{40}) refs/heads/' + [regex]::Escape($Settings.branch) + '(?:\x00|\n)')
        if (-not $match.Success) { Write-Log "Tool update: branch $($Settings.branch) not found."; return $false }
        $commit = $match.Groups[1].Value
        if ($commit -eq $Settings.toolCommit) { return $false }

        $zipBytes = $client.GetByteArrayAsync("https://codeload.github.com/$($Settings.repository)/zip/$commit").GetAwaiter().GetResult()
        $work = Join-Path $script:DataRoot 'tool-update'
        if (Test-Path $work) { Remove-Item -LiteralPath $work -Recurse -Force }
        New-Item -ItemType Directory -Path $work | Out-Null
        $zip = Join-Path $work 'tool.zip'
        [IO.File]::WriteAllBytes($zip, $zipBytes)
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($zip, (Join-Path $work 'x'))
        $root = Get-ChildItem -LiteralPath (Join-Path $work 'x') -Directory | Select-Object -First 1
        foreach ($required in 'Start-ChatGPT.ps1', 'Update.ps1', 'src\ProxyFix.psm1', 'src\Common.psm1', 'src\patch-rules.json') {
            if (-not (Test-Path (Join-Path $root.FullName $required))) { throw "Downloaded tool is incomplete ($required missing)." }
        }
        Install-ToolFiles -Source $root.FullName
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        Write-Log "Tool updated to $($commit.Substring(0, 7))."
        $Settings.toolCommit = $commit
        $true
    } finally { $client.Dispose() }
}

# Copies the tool files into %LOCALAPPDATA%\ChatGPTProxyFix\tool, replacing files in place.
function Install-ToolFiles([string]$Source) {
    $Source = (Resolve-Path -LiteralPath $Source).Path.TrimEnd('\')
    if ($Source -ieq $script:ToolDir.TrimEnd('\')) { return }
    New-Item -ItemType Directory -Force -Path (Join-Path $script:ToolDir 'src') | Out-Null
    $files = @(Get-ChildItem -LiteralPath $Source -File | Where-Object { $_.Extension -in '.ps1', '.cmd', '.md' -or $_.Name -in 'VERSION', 'LICENSE' }) +
        @(Get-ChildItem -LiteralPath (Join-Path $Source 'src') -File)
    foreach ($file in $files) {
        $relative = $file.FullName.Substring($Source.Length + 1)
        $target = Join-Path $script:ToolDir $relative
        $temp = $target + '.new'
        Copy-Item -LiteralPath $file.FullName -Destination $temp -Force
        Move-Item -LiteralPath $temp -Destination $target -Force
    }
}

# ---------------------------------------------------------------- shortcuts
# Runs a tool script without a console window: through headless conhost on Windows 11,
# otherwise through a hidden PowerShell window (may flash briefly).
function Get-HiddenCommand([string]$Script, [string]$Extra = '') {
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $script:ToolDir $Script)`" $Extra".TrimEnd()
    $conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
    if ([Environment]::OSVersion.Version.Build -ge 22000 -and (Test-Path $conhost)) {
        return [pscustomobject]@{ Target = $conhost; Arguments = "--headless `"$powershell`" $arguments" }
    }
    [pscustomobject]@{ Target = $powershell; Arguments = $arguments }
}

function Get-LauncherCommand { Get-HiddenCommand 'Start-ChatGPT.ps1' }

function Set-LauncherShortcut([string]$Path, [switch]$Quiet) {
    $shell = New-Object -ComObject WScript.Shell
    $command = Get-LauncherCommand
    $link = $shell.CreateShortcut($Path)   # Loads an existing shortcut, so its other properties stay.
    $link.TargetPath = $command.Target
    $link.Arguments = $command.Arguments
    $link.WorkingDirectory = $script:DataRoot
    $icon = Join-Path $script:DataRoot 'chatgpt.ico'
    if (Test-Path $icon) { $link.IconLocation = $icon }
    $link.WindowStyle = 7
    $link.Description = 'ChatGPT with remote control through the HTTP proxy'
    $link.Save()
    if (-not $Quiet) { Write-Log "Shortcut set: $Path" }
}

function Get-ShortcutFolders {
    @([Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Startup'),
        (Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'),
        (Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\StartMenu')) |
        Where-Object { $_ -and (Test-Path $_) }
}

# Points existing ChatGPT shortcuts at the launcher: the ones the patched copy creates itself
# (they name a versioned folder that disappears on update), shortcuts of a normal folder install,
# and shortcuts of Remote Enabler v1.x. Store tiles cannot be changed and are left alone.
function Repair-Shortcuts {
    param([string[]]$AppExePaths = @())
    $shell = New-Object -ComObject WScript.Shell
    $patterns = @('\\ChatGPTProxyFix\\runtime-[^\\]+\\ChatGPT\.exe$')
    $patterns += $AppExePaths | Where-Object { $_ } | ForEach-Object { '^' + [regex]::Escape($_) + '$' }
    $command = Get-LauncherCommand
    $changed = 0
    foreach ($folder in Get-ShortcutFolders) {
        foreach ($file in Get-ChildItem -LiteralPath $folder -Filter '*.lnk' -Recurse -Depth 1 -ErrorAction SilentlyContinue) {
            try {
                $link = $shell.CreateShortcut($file.FullName)
                if ($link.TargetPath -ieq $command.Target -and $link.Arguments -eq $command.Arguments) { continue }
                $text = "$($link.TargetPath) $($link.Arguments)".Trim()
                if (-not ($patterns | Where-Object { $text -match $_ })) { continue }
                Set-LauncherShortcut $file.FullName
                $changed++
            } catch { Write-Log "Shortcut $($file.FullName) not changed: $($_.Exception.Message)" }
        }
    }
    $changed
}

# ---------------------------------------------------------------- update task
function Register-UpdateTask {
    $command = Get-HiddenCommand 'Update.ps1'
    $action = New-ScheduledTaskAction -Execute $command.Target -Argument $command.Arguments -WorkingDirectory $script:DataRoot
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $logon = New-ScheduledTaskTrigger -AtLogOn -User $user
    $hourly = New-ScheduledTaskTrigger -Once -At ((Get-Date).Date.AddMinutes(5)) -RepetitionInterval (New-TimeSpan -Hours 1)
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
        -ExecutionTimeLimit (New-TimeSpan -Hours 2) -MultipleInstances IgnoreNew
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    # Also right after Windows installs or updates ChatGPT (event 400: app deployment finished).
    $triggers = @($logon, $hourly)
    try {
        $eventClass = Get-CimClass -Namespace 'ROOT\Microsoft\Windows\TaskScheduler' -ClassName 'MSFT_TaskEventTrigger'
        $installed = New-CimInstance -CimClass $eventClass -ClientOnly
        $installed.Enabled = $true
        $installed.Delay = 'PT15S'
        $installed.Subscription = '<QueryList><Query Id="0" Path="Microsoft-Windows-AppXDeploymentServer/Operational"><Select Path="Microsoft-Windows-AppXDeploymentServer/Operational">*[System[EventID=400]] and *[EventData[Data[@Name=''PackageDisplayName'']=''ChatGPT'']]</Select></Query></QueryList>'
        $triggers += $installed
    } catch { Write-Log "App-install trigger not available: $($_.Exception.Message)" }
    Register-ScheduledTask -TaskName $script:TaskName -Action $action -Trigger $triggers -Settings $settings `
        -Principal $principal -Description 'Keeps ChatGPT Proxy Fix and its patched ChatGPT copy up to date.' -Force | Out-Null
}

function Unregister-UpdateTask {
    if (Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false
    }
}

function Test-UpdateTask {
    $null -ne (Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue)
}

Export-ModuleMember -Function Get-DataRoot, Get-ToolDir, Write-Log, Get-Settings, Save-Settings, Test-Due, Get-EffectiveProxy,
    New-HttpClient, Update-Tool, Install-ToolFiles, Set-LauncherShortcut, Repair-Shortcuts, Register-UpdateTask,
    Unregister-UpdateTask, Test-UpdateTask, Get-HiddenCommand
