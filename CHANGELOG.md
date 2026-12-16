# Changelog

## v2.1.3

- Restore proxy support for ChatGPT 26.1212.4238.0. The launcher now recognizes both the WebSocket constructor and the helper function that replaced it.
- Match the connection arguments even when ChatGPT renames the helper or swaps the first two options.

## v2.1.2

- The fixed copy is rebuilt within seconds after Windows installs a ChatGPT update, instead of within the hour.
- Building the fixed copy takes about 2 seconds: the file patched last time is checked first.

## v2.1.1

- Building the fixed copy takes about 3 seconds instead of about 25, so a first start after a ChatGPT update is quick.

## v2.1.0

- Works with the Microsoft Store app, the MSIX from OpenAI's site and a normal folder install.
- One-line installer (`bootstrap.ps1`) and double-click `Install.cmd`; no Git needed.
  The tool now lives in `%LOCALAPPDATA%\ChatGPTProxyFix\tool`.
- Existing ChatGPT shortcuts (including the one the patched app creates) start the launcher.
- Hourly background updater (scheduled task, no admin): tool updates and quick fixes
  within an hour, patched copy prebuilt for new ChatGPT versions, daily app update.
- The patch is data (`src/patch-rules.json`), so a ChatGPT code move is a one-line fix.
- Proxy is taken from `HTTPS_PROXY`, the install option, or the Windows proxy settings.
- On a failed patch the launcher fetches the latest quick fix before falling back.
## v2.0.0 — 2026-11-30

Rewritten as a single-purpose, low-maintenance tool.

- **Kept:** remote control through a corporate HTTP proxy on Windows. The app's
  remote-control WebSocket now gets an explicit `CONNECT` proxy agent; nothing
  else in the app changes.
- **Simpler patch:** one change anchored on the `"x-codex-protocol-version"`
  header and the WebSocket options. No local bridge, no URL rewriting, no
  device-key or challenge changes, no renderer injection or debugger session.
- **Smaller private copy:** junctions to the installed app instead of a full copy.
- **Updates:** daily Git fast-forward of the tool; optional ChatGPT MSIX update
  that downloads in the background and installs at the next start.
- **Removed:** Device projects, the sidebar, Control-other-devices unhiding,
  live renderer updates, the macOS helper, release archives, and the older
  launchers and setup programs. Versions up to v1.5.98 remain available as Git tags.
