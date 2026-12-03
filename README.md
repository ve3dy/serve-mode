# serve-mode

Hands this Mac's memory to a local model server (Darkbloom or MLX-Serve) and takes it back after.
`bin/serve-mode` is a zsh script; `ServeMode.app` is a menu-bar app that runs it.

**Safety:** serving a mode quits every other app (Finder, BetterDisplay, Cua Driver, Orca and
ServeMode stay). Apps still open after 30 s are force-quit, so unsaved work in them is lost.
`serve-mode off` reopens them. Background jobs holding ≥ 4 GiB make a mode refuse to start;
`--stop-jobs` stops them.

## Install

```sh
ln -sf ~/Projects/serve-mode/bin/serve-mode ~/.local/bin/serve-mode
make install   # builds ServeMode.app → ~/Applications, loads LaunchAgent com.veedy.serve-mode-tray (starts at login)
make test      # zsh -n + heavy_jobs harness (stubs ps; signals nothing)
make uninstall
```

## Commands

| Command | What it does |
|---|---|
| `serve-mode darkbloom [--stop-jobs]` | free memory, make sure Darkbloom runs with every configured model loaded |
| `serve-mode mlx [--stop-jobs]` | free memory, stop Darkbloom, make sure MLX-Serve answers |
| `serve-mode off` | reopen the apps serve mode closed; serving continues |
| `serve-mode status [--json]` | mode, servers, memory, competing jobs |
| `serve-mode clean` | clean RAM without quitting anything: kill idle Apple daemons, `purge` the file cache |

Log: `~/Library/Logs/serve-mode.log`.

## Menu

- Status: mode, Darkbloom (running + model count), MLX-Serve, RAM used/free, jobs using RAM.
- **Serve Darkbloom / Serve MLX**: asks first (quits apps; "Don't ask again" available), and asks
  to stop jobs if any hold RAM.
- **Serve Mode Off (reopen apps)**, **Clean RAM** (shows GiB freed next to the icon), **Open Log**, **Quit**.

The icon turns green while a serve mode is on.
