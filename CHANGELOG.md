# Changelog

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
