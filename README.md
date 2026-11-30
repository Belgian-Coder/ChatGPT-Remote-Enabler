# ChatGPT Remote Enabler

Lets the ChatGPT desktop app control your other computers when your network
uses a proxy. For Windows. No admin rights needed.

## Why

In ChatGPT, **Settings → Connections → Control other devices** keeps
switching between "Initializing" and "Disconnected" on networks with a proxy.
The app ignores the proxy for that one connection. This tool fixes just that.

## Install

Open **Windows PowerShell** and paste:

```powershell
irm https://raw.githubusercontent.com/Belgian-Coder/ChatGPT-Remote-Enabler/main/bootstrap.ps1 | iex
```

Or download this project as a zip, unpack it and double-click `Install.cmd`.

Then quit the normal ChatGPT app (right-click its tray icon, **Quit**) and open
**ChatGPT (Proxy)** from the Start menu or desktop. You may need to sign in once.

## What it does

- Makes a private copy of your installed ChatGPT app with the fix and starts
  that copy. Your installed app stays untouched.
- Works with ChatGPT from the Microsoft Store and from OpenAI's website.
- Finds your proxy by itself.
- Adds a **ChatGPT (Proxy)** shortcut and points your other ChatGPT shortcuts
  to it. The Store's own ChatGPT tile can't be changed, so use the new shortcut.
- Keeps itself and ChatGPT up to date in the background. After a ChatGPT update,
  the fixed copy is ready within seconds.
- If the fix ever fails, the normal ChatGPT opens and a message tells you why.

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\ChatGPTProxyFix\tool\Uninstall.ps1"
```

## Help

- **Proxy not found:** reinstall with your proxy address, for example
  `Install.cmd -Proxy http://proxy.example.com:8080`.
- **ChatGPT installed in an unusual folder:** add `-AppPath "C:\path\to\ChatGPT"`.
- **Log:** `%LOCALAPPDATA%\ChatGPTProxyFix\launcher.log`.

Unofficial. Not affiliated with OpenAI. MIT license.
