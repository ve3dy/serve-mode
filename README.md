# serve-mode

Hands this Mac's memory to a local model server (Darkbloom or MLX-Serve) and takes it back after.
`bin/serve-mode` is a zsh script; Serve Mode (`ServeMode.app`) is a menu-bar app that runs it.

**Safety:** serving a mode quits every other app (Finder, BetterDisplay, Cua Driver, Orca, Ghostty and
Serve Mode stay). Apps still open after 30 s are force-quit, so unsaved work in them is lost.
`serve-mode off` reopens them, but never a model server: starting a server stays the job of
`darkbloom`/`mlx`. Background jobs holding ≥ 4 GiB make a mode refuse to start; `--stop-jobs` stops them.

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
| `serve-mode off` | reopen the apps serve mode closed (not model servers); serving continues |
| `serve-mode status [--json]` | mode, servers, memory, competing jobs |
| `serve-mode clean` | clean RAM without quitting anything: kill idle Apple daemons, `purge` the file cache |

Log: `~/Library/Logs/serve-mode.log`. Commands that write to it trim it to the newest 512 KB once it
passes 1 MB.

## Panel

Click the menu-bar icon to open the panel (`pkill -USR1 ServeMode` also opens it while the menu bar is showing). Escape or a click elsewhere
closes it.

- **Darkbloom / MLX-Serve**: click one to serve with it; the active one is checked. Before switching it
  asks (other apps get quit; "Don't ask again" is available), and if jobs hold RAM it asks to stop them.
- **Memory**: used of total, with jobs using 4 GB or more listed under the bar.
- **Clean RAM** (shows the amount freed next to the icon), **Reopen Apps** (while serving; the server keeps
  serving), **View Log** (a window that follows the log, with Clear Log and Show in Finder),
  **Quit Serve Mode**.

The icon is a plain template image: a server unit with a signal above it, faint when nothing is serving
and full strength while serving.
