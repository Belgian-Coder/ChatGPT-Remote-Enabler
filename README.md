# ChatGPT Remote Enabler

Makes **Settings → Connections → Control other devices** in the ChatGPT desktop app
work behind a corporate HTTP proxy on Windows. Nothing else.

## The problem

The ChatGPT desktop app (Windows, package `OpenAI.Codex`) sends normal traffic
through the proxy, but opens the remote-control WebSocket without a proxy agent.
That connection goes straight to `chatgpt.com:443`, the firewall drops it, and
the device keeps switching between "Initializing secure connection" and
"Disconnected". The app log shows `Opening handshake has timed out`.
`HTTPS_PROXY`, `NODE_USE_ENV_PROXY` and `--proxy-server` do not help, because the
code passes no agent at all. This is tracked upstream in
[openai/codex#38768](https://github.com/openai/codex/issues/38768) and
[openai/codex#22851](https://github.com/openai/codex/issues/22851).

## What this tool does

It starts a private, patched copy of the installed ChatGPT app in
`%LOCALAPPDATA%\ChatGPTProxyFix\runtime-<version>-<patch>`:

- **Any install:** works with the Microsoft Store app, the MSIX from OpenAI's
  site, and a normal folder install of ChatGPT. The installed app is never changed.
- **One code change:** the remote-control WebSocket gets a proxy agent that
  tunnels through the proxy with `CONNECT`. It honors `NO_PROXY` and trusts the
  Windows certificate store, so TLS-inspecting proxies work.
- **Proxy found automatically:** `HTTPS_PROXY`, else the `-Proxy` you gave at
  install, else the Windows proxy settings (including PAC scripts).
- **Small copy:** subfolders are junctions to the installed app; only the
  top-level files and `app.asar` are copied (built in about 20 seconds).
- **Safe fallback:** if the patch cannot be applied, the launcher first fetches
  the latest quick fix. If that does not help, the normal app starts and a
  message explains why.

The private copy keeps its own profile in `%APPDATA%\Codex`, so you may need to
sign in once. Your chats live in your account and appear in both.

## Install

No admin rights and no Git needed. Windows 10/11 x64. In Windows PowerShell:

```powershell
irm https://raw.githubusercontent.com/Belgian-Coder/ChatGPT-Remote-Enabler/main/bootstrap.ps1 | iex
```

Or download the repository zip, unpack it and double-click `Install.cmd`.

Options (pass them to `Install.cmd` / `Install.ps1`, or set
`$ProxyFixArgs = @{ Proxy = 'http://proxy:8080' }` before the one-liner):

| Option | Effect |
| --- | --- |
| `-Proxy http://host:port` | Proxy to use when neither `HTTPS_PROXY` nor Windows settings name it. |
| `-AppPath <folder>` | Folder of a normal ChatGPT install that is not found automatically. |
| `-NoAppUpdate` | Do not update the ChatGPT app from OpenAI's server (use when the Store updates it). |
| `-NoToolUpdate` | Do not update this tool automatically. |
| `-StartAtSignIn` | Start ChatGPT (Proxy) when you sign in to Windows. |
| `-NoDesktopShortcut` | Create only the Start menu shortcut. |

The installer:

1. Copies the tool to `%LOCALAPPDATA%\ChatGPTProxyFix\tool`.
2. Builds the patched copy.
3. Creates **ChatGPT (Proxy)** in the Start menu and on the desktop.
4. Points existing ChatGPT shortcuts at the launcher: the `ChatGPT` shortcut
   the patched app creates for itself, and shortcuts of a normal folder install
   (Start menu, desktop, taskbar pins). Microsoft Store tiles cannot be changed;
   use **ChatGPT (Proxy)** instead of the Store tile.
5. Moves Remote Enabler v1.x shortcuts to
   `%LOCALAPPDATA%\ChatGPTProxyFix\legacy-shortcuts`.
6. Registers the background updater.

Run the installer again at any time to repair the install.

## Updates

A scheduled task (**ChatGPT Proxy Fix updater**) runs hidden at sign-in and every
hour, without admin rights:

- **Tool and quick fixes:** one small request to GitHub checks the `main`
  branch. New code is downloaded (tens of KB) and installed in place. The patch
  itself is data in `src/patch-rules.json` (anchor, regex, replacement), so when
  a ChatGPT update moves the code, a one-line change there reaches every device
  within an hour.
- **Patched copy:** built ahead of time for a new ChatGPT version or a new
  patch, so the next start is instant. A copy that is open stays until closed.
- **Shortcuts:** redirected again if the app recreated its own.
- **ChatGPT app** (once a day, optional): downloads OpenAI's official MSIX
  (`persistent.oaistatic.com/codex-app-prod/ChatGPT-x64.msix`) only when it
  changed, keeps it only when the signature is valid, the identity is
  `OpenAI.Codex` x64 from OpenAI's publisher and the version is newer, and
  installs it with `Add-AppxPackage` while ChatGPT is closed.

Normal starts use no network. If the scheduled task is not allowed on a device,
the launcher runs the updater in the background instead.

Settings: `%LOCALAPPDATA%\ChatGPTProxyFix\settings.json`. Log:
`%LOCALAPPDATA%\ChatGPTProxyFix\launcher.log`. Update now:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\ChatGPTProxyFix\tool\Update.ps1" -Force
```

## Uninstall

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\ChatGPTProxyFix\tool\Uninstall.ps1"
```

This removes the shortcuts, the updater task, the private copy and the tool.
The normal app, your chats and your proxy settings stay.

## Test

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<repository folder>\tests\Test-ProxyFix.ps1"
```

## Files

| File | Purpose |
| --- | --- |
| `bootstrap.ps1` | One-line installer: downloads the tool and runs `Install.ps1`. |
| `Install.cmd` / `Install.ps1` | Install or repair for the current user. |
| `Start-ChatGPT.ps1` | Launcher: starts the patched copy, falls back to the normal app. |
| `Update.ps1` | Background updater (scheduled task). |
| `Uninstall.ps1` | Removes everything this tool added. |
| `src/patch-rules.json` | The patch as data: the quick-fix point. |
| `src/proxy-agent.js` | The proxy agent added to the app. |
| `src/ProxyFix.psm1` | Finds the app, builds the copy, patches `app.asar` and the fuse. |
| `src/Common.psm1` | Settings, proxy detection, shortcuts, tool update, scheduled task. |
| `src/DesktopUpdate.psm1` | Optional ChatGPT app updater. |
| `tests/Test-ProxyFix.ps1` | Offline self-tests. |
Unofficial. Not affiliated with OpenAI. MIT license.
