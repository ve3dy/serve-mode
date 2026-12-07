<p align="center">
  <img src="docs/hero.png" alt="Serve Mode: hand your Mac's memory to a local model server, and take it back when you're done" width="100%">
</p>

<p align="center">
  <b>One click turns a Mac into a dedicated local-model server, and one click turns it back.</b><br>
  A menu-bar app and a zsh script for <a href="https://darkbloom.dev">Darkbloom</a>, MLX-Serve, TensorFold, Sushi and oMLX on Apple silicon.
</p>

---

## Why

Large local models want nearly all of a Mac's unified memory. Anything else running next to them
(a browser, a training job, a second model server, a file copy filling the page cache) can push the
machine past the edge. On a 256 GB Mac Studio that meant **watchdog kernel panics**: a 68 GB server
beside 195 GB of Python jobs left 14 MB free and froze the kernel.

Serve Mode makes the hand-over explicit. It clears the room first, refuses to start when something
big is still holding memory, runs exactly one engine at a time, and confirms it answers.

## What it does

| Feature | Details |
|---|---|
| **Five engines, one at a time** | Darkbloom, MLX-Serve, TensorFold, Sushi and oMLX. Picking one stops every other engine first: its app, tray, runner processes and whatever still listens on its port. |
| **Serve** | Quits your apps (politely, then force-quits after 30 s), clears leftovers and the file cache, then starts the engine and waits until it answers. |
| **Guards against memory fights** | Any background job holding 4 GB or more blocks serving. You see the list and choose to stop them; their commands are saved for resuming. |
| **Stop Servers (Free GPU)** | Stops every engine and purges the file cache without quitting any app, so ComfyUI or another GPU job gets the whole machine. |
| **Restore after reboot** | When the app starts, the last engine you picked comes back once per boot, in the background, without quitting your apps. |
| **Reopen Apps** | Brings back everything serve mode closed, except model servers, which never restart behind your back. |
| **Clean RAM** | Frees memory without quitting anything: stops idle Apple media and Siri daemons and purges the file cache, then shows how much it freed. |
| **Live status** | Each engine's state and loaded model, the optional router on `:11230`, memory used of total and the jobs competing for it, refreshed every 10 s. |
| **Log window** | Follows the log as it grows, with Clear Log. The log trims itself past 1 MB. |

Terminals stay open (Orca, Ghostty), so agent sessions and long jobs inside them survive a mode switch.

## The panel

<table>
  <tr>
    <td width="40%" valign="top" align="center">
      <img src="docs/panel.png" alt="Serve Mode panel: Darkbloom, MLX-Serve, TensorFold, Sushi and oMLX rows with oMLX checked and answering, router status, memory bar, Clean RAM, Stop Servers, Reopen Apps, View Log, Quit" width="314">
    </td>
    <td width="60%" valign="top" align="center">
      <img src="docs/log.png" alt="Serve Mode Log window showing a Clean RAM run and an oMLX restore, with Show in Finder and Clear Log buttons" width="100%">
    </td>
  </tr>
  <tr>
    <td align="center"><sub>Click the menu-bar icon. The active engine is checked and shows its model.</sub></td>
    <td align="center"><sub>View Log: follows new lines, Clear Log empties it.</sub></td>
  </tr>
</table>

- **Header**: `Not optimized` when no mode is set, `Optimized · oMLX` while serving, and
  `Optimized · oMLX stopped` when the mode is set but its engine is down.
- **Router :11230**: shown when an OpenAI-compatible router answers on `127.0.0.1:11230/router/status`:
  auto-swap ready, requests in flight, or the engine it is swapping to. The router is a separate
  service; without it the row reads Stopped.
- **Stop Servers (Free GPU)** appears only while an engine runs; **Reopen Apps** only while a mode is set.

The menu-bar icon is a server unit with a signal above it: faint while nothing is serving, full
strength while serving. It hangs its panel from the icon like a system menu, so an auto-hiding menu
bar stays put while you use it.

## How a switch works

```mermaid
flowchart TD
  A[Serve an engine] --> B{"Jobs ≥ 4 GB?"}
  B -- yes --> C{"Stop them?"}
  C -- no --> X[Nothing changes]
  C -- yes --> D[Stop jobs, save their commands]
  D --> E
  B -- no --> E[Stop every other engine]
  E --> F[Quit apps, kill leftovers and idle daemons, purge file cache]
  F --> G[Start the engine]
  G --> H{"Answers on its port?"}
  H -- yes --> I[Serving]
  H -- "no, after the wait" --> J[Logged as a failure]
```

## Engines

| Engine | Started as | Port | Wait |
|---|---|---|---|
| Darkbloom | `~/.darkbloom/bin/darkbloom start --model …` with every `enabled_models` entry in `~/.config/darkbloom/provider.toml`; restarted when one isn't loaded | 8001 | Darkbloom's own start |
| MLX-Serve | The MLX-Serve app, opened hidden with its windows closed and App Nap off | 11234 | 60 s |
| TensorFold | `$TENSORFOLD_SERVE` when it is executable, else TensorFold Studio | 11235 | 120 s |
| Sushi | `sushi serve` plus the `sushibar` tray | 12345 | 30 s |
| oMLX | `omlx-cli serve --headless` from `/Applications/oMLX.app` | 11236 | 60 s |

Stopping Darkbloom also disables its provider and watchdog LaunchAgents, so it can't revive itself
or start at the next login; serving Darkbloom enables them again.

## Install

Requirements: Apple silicon, macOS 15 or later, Xcode command-line tools (`swiftc`), `jq`, and
whichever engines you use.

```sh
git clone https://github.com/ve3dy/serve-mode.git ~/Projects/serve-mode
cd ~/Projects/serve-mode
ln -sf "$PWD/bin/serve-mode" ~/.local/bin/serve-mode
make install   # builds ServeMode.app into ~/Applications and starts it at login
```

- `purge` needs admin rights: the script runs it through `sudo -A` with `~/.local/bin/sudo-askpass`.
- Closing the window MLX-Serve opens on launch uses System Events: allow Serve Mode under
  System Settings › Privacy & Security › Accessibility. Without it the window stays open and the log says so.

## Command line

Everything the panel does is a plain command, so you can script it or run it over SSH.

| Command | What it does |
|---|---|
| `serve-mode darkbloom [--stop-jobs]` | Free memory, stop other engines, make sure Darkbloom runs with every configured model loaded |
| `serve-mode mlx [--stop-jobs]` | Free memory, stop other engines, make sure MLX-Serve answers |
| `serve-mode tensorfold [--stop-jobs]` | Free memory, stop other engines, start TensorFold |
| `serve-mode sushi [--stop-jobs]` | Free memory, stop other engines, start Sushi |
| `serve-mode omlx [--stop-jobs]` | Free memory, stop other engines, start oMLX |
| `serve-mode stop` | Stop every engine and purge the file cache; apps keep running |
| `serve-mode off` | Reopen the apps serve mode closed (not model servers) and clear the mode; serving continues |
| `serve-mode restore [--force]` | Start the last selected engine in the background, once per boot (`--force`: again) |
| `serve-mode clean` | Clean RAM without quitting anything |
| `serve-mode status [--json]` | Mode, engines, router, memory, competing jobs |

Mode commands detach from the terminal, so closing the window you typed them in doesn't stop them.
Progress goes to `~/Library/Logs/serve-mode.log`.

`restore` is what the app runs at launch. It skips the restore when a job of 4 GB or more is already
running, and does nothing after `serve-mode off`, which clears the saved mode.

> [!WARNING]
> Serving quits every app except Finder, BetterDisplay, Cua Driver, Orca, Ghostty and Serve Mode.
> Apps still open after 30 seconds are force-quit, and unsaved work in them is lost. The panel asks
> first; tick "Don't ask again" only if you're sure.

## Tuning

Settings live at the top of [`bin/serve-mode`](bin/serve-mode):

| Setting | Default | Meaning |
|---|---|---|
| `KEEP_APPS` | Finder, BetterDisplay, Cua Driver, Orca, Ghostty, Serve Mode | Apps never quit |
| `HEAVY_GIB` | `4` | A background job at or above this blocks serving |
| `QUIT_WAIT_SECS` | `30` | Grace period before force-quitting |
| `KILL_DAEMONS` | media and Siri daemons | Stopped by Clean RAM and before serving |
| `LOG_MAX_BYTES` | 1 MB | Past this, the log keeps its newest half |

Engine locations can be overridden from the environment:

| Variable | Default |
|---|---|
| `TENSORFOLD_SERVE` | `~/Projects/Mac Studio Local LLM/llms/inkling/serve.sh` |
| `SUSHI_BIN` | `~/.local/bin/sushi`, else `sushi` on `PATH` |
| `SUSHIBAR_BIN` | `~/.local/bin/sushibar`, else `sushibar` on `PATH` |
| `OMLX_BIN` | `/Applications/oMLX.app/Contents/MacOS/omlx-cli` |

Engine logs go next to the main one: `tensorfold-inkling.log`, `sushi.log` and `omlx.log` in `~/Library/Logs`.

## Project layout

```
bin/serve-mode              the script: every action lives here
Sources/ServeMode/
  main.swift                app entry: status refresh timer, restore at launch
  StatusPanel.swift         menu-bar icon, popover and its SwiftUI rows
  Controller.swift          state and actions (runs the script off the main thread)
  Status.swift              the `status --json` model and GB formatting
  ServeModeScript.swift     process runner and `status --json` decoding
  Alerts.swift              confirmations and error dialogs
  LogWindow.swift           the log window
  Mark.swift                the menu-bar icon, drawn in Core Graphics
Resources/
  AppIcon.icns              app icon (gen_icon.swift writes the iconset, iconutil packs it)
  Info.plist                app bundle metadata
  com.veedy.serve-mode-tray.plist   login item (LaunchAgent template)
tests/heavy-jobs.zsh        job-detection test (stubs `ps`, signals nothing)
```

## Develop

```sh
make test        # zsh syntax check + job-detection test
make install     # rebuild, reinstall, restart the app
make restart     # restart the installed app
make uninstall   # remove the app and its login item
```

`pkill -USR1 ServeMode` opens the panel, which helps with scripted screenshots.
