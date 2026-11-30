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

`Start-ChatGPT.ps1` builds a private copy of the installed app in
`%LOCALAPPDATA%\ChatGPTProxyFix\runtime-<version>` and starts it:

- **One code change:** the remote-control WebSocket gets a proxy agent that
  tunnels through `HTTPS_PROXY` with `CONNECT`. It honors `NO_PROXY` and trusts
  the Windows certificate store, so TLS-inspecting proxies work.
- **Fuse:** the copy's ASAR integrity fuse is turned off so the edited
  `app.asar` loads. The installed Store app is never changed.
- **Small copy:** subfolders are junctions to the installed app; only the
  top-level files and `app.asar` are copied (about 1 GB, built in about 20 seconds).
- **Version-proof:** the change is found by two stable anchors, the
  `"x-codex-protocol-version"` header and the WebSocket options object, not by
  minified names. A new app version rebuilds the copy automatically.
- **Safe fallback:** if the patch cannot be applied, the normal ChatGPT app
  starts and a message explains why.

The private copy runs outside the Store package, so it keeps its own app profile in
`%APPDATA%\Codex` and logs in `%LOCALAPPDATA%\Codex\Logs`. You may need to sign in
once. Your ChatGPT chats live in your account and appear in both.

## Install

No admin rights needed. Windows 10/11 x64, Windows PowerShell 5.1, Git.

```powershell
git clone https://github.com/Belgian-Coder/ChatGPT-Remote-Enabler.git "$env:USERPROFILE\ChatGPT-Remote-Enabler"
```

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\ChatGPT-Remote-Enabler\Install.ps1" -Proxy http://proxy.example.com:8080
```

Leave out `-Proxy` when `HTTPS_PROXY` is already set. Options:

| Option | Effect |
| --- | --- |
| `-NoAppUpdate` | Do not update the ChatGPT app from OpenAI's server (use when the Store updates it). |
| `-NoToolUpdate` | Do not update this tool automatically. |
| `-StartAtSignIn` | Start ChatGPT (Proxy) when you sign in to Windows. |
| `-NoDesktopShortcut` | Create only the Start menu shortcut. |

Then quit the normal ChatGPT app from the tray and open **ChatGPT (Proxy)**.

**Upgrading from v1.x:** the installer moves the old Remote Enabler shortcuts
(Start menu, desktop, Startup) to `%LOCALAPPDATA%\ChatGPTProxyFix\legacy-shortcuts`,
so only one ChatGPT starts. The old program folders stay; delete
`%LOCALAPPDATA%\CodexRemoteFeatures`, `%LOCALAPPDATA%\ChatGPTRemoteEnabler` and
`%LOCALAPPDATA%\ChatGPTUpdater` when you no longer need them.

## Updates

Both run at most once a day when you start **ChatGPT (Proxy)**.

- **This tool:** a clean checkout of `main` is fast-forwarded with Git. Local
  changes or another branch stop the update.
- **ChatGPT app:** for machines where the Store does not update it. A hidden
  background job checks OpenAI's official MSIX
  (`persistent.oaistatic.com/codex-app-prod/ChatGPT-x64.msix`). It downloads it
  only when the server copy changed, and keeps it only when the signature is
  valid, the identity is `OpenAI.Codex` x64 from OpenAI's publisher, and the
  version is newer. The next start installs it with `Add-AppxPackage` for the
  current user. No elevation, no policy bypass.

Settings live in `%LOCALAPPDATA%\ChatGPTProxyFix\settings.json`
(`updateTool`, `updateApp`). The log is `%LOCALAPPDATA%\ChatGPTProxyFix\launcher.log`.

## Uninstall

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\ChatGPT-Remote-Enabler\Uninstall.ps1"
```

This removes the shortcuts and the private copy. The normal app, your chats and
`HTTPS_PROXY` stay.

## Test

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\ChatGPT-Remote-Enabler\tests\Test-ProxyFix.ps1"
```

## Files

| File | Purpose |
| --- | --- |
| `Start-ChatGPT.ps1` | Launcher: updates, builds the copy when needed, starts it. |
| `Install.ps1` / `Uninstall.ps1` | Shortcuts and settings for the current user. |
| `src/ProxyFix.psm1` | Private copy, `app.asar` patch, fuse change. |
| `src/proxy-agent.js` | The proxy agent added to the app. |
| `src/DesktopUpdate.psm1` | Optional ChatGPT app updater. |
| `tests/Test-ProxyFix.ps1` | Offline self-tests. |

Unofficial. Not affiliated with OpenAI. MIT license.
