<p align="center">
  <img src="docs/hero.png" alt="Serve Mode: hand your Mac's memory to a local model server, and take it back when you're done" width="100%">
</p>

<p align="center">
  <b>One click turns a Mac into a dedicated local-model server, and one click turns it back.</b><br>
  A menu-bar app and a zsh script for <a href="https://darkbloom.dev">Darkbloom</a> and MLX-Serve on Apple silicon.
</p>

---

## Why

Large local models want nearly all of a Mac's unified memory. Anything else running next to them
(a browser, a training job, a file copy filling the page cache) can push the machine past the edge.
On a 256 GB Mac Studio that meant **watchdog kernel panics**: a 68 GB server beside 195 GB of Python
jobs left 14 MB free and froze the kernel.

Serve Mode makes the hand-over explicit. It clears the room first, refuses to start when something
big is still holding memory, then starts the server and confirms it answers.

## What it does

| Feature | Details |
|---|---|
| **Serve Darkbloom / Serve MLX** | Quits your apps (politely, then force-quits after 30 s), clears leftovers and the file cache, then starts the server and checks it is up. Switching to MLX drains Darkbloom's in-flight requests first. |
| **Guards against memory fights** | Any background job holding 4 GB or more blocks serving. You see the list and choose to stop them; their commands are saved for resuming. |
| **Reopen Apps** | Brings back everything serve mode closed, except model servers, which never restart behind your back. |
| **Clean RAM** | Frees memory without quitting anything: stops idle Apple media and Siri daemons and purges the file cache, then shows how much it freed. |
| **Live memory view** | Used of total, plus the jobs competing for it, refreshed every 10 s. |
| **Log window** | Follows the log as it grows, with Clear Log. The log trims itself past 1 MB. |

Terminals stay open (Orca, Ghostty), so agent sessions and long jobs inside them survive a mode switch.

## The panel

<table>
  <tr>
    <td width="40%" valign="top" align="center">
      <img src="docs/panel.png" alt="Serve Mode panel: Darkbloom and MLX-Serve rows, memory bar with competing jobs, Clean RAM, View Log, Quit" width="314">
    </td>
    <td width="60%" valign="top" align="center">
      <img src="docs/log.png" alt="Serve Mode Log window showing recent entries with Show in Finder and Clear Log buttons" width="100%">
    </td>
  </tr>
  <tr>
    <td align="center"><sub>Click the menu-bar icon. The active server is checked.</sub></td>
    <td align="center"><sub>View Log: follows new lines, Clear Log empties it.</sub></td>
  </tr>
</table>

The menu-bar icon is a server unit with a signal above it: faint while nothing is serving, full
strength while serving. It hangs its panel from the icon like a system menu, so an auto-hiding menu
bar stays put while you use it.

## How a switch works

```mermaid
flowchart LR
  A[Serve MLX] --> B{"Jobs ≥ 4 GB?"}
  B -- yes --> C[Ask: stop them?]
  C -- no --> X[Nothing changes]
  C -- yes --> D[Stop jobs, save their commands]
  B -- no --> E
  D --> E[Drain and stop Darkbloom]
  E --> F[Quit apps, purge file cache]
  F --> G[Open MLX-Serve]
  G --> H{"Answers on :11234?"}
  H -- yes --> I[Serving]
  H -- no, 60 s --> J[Logged as a failure]
```

## Install

Requirements: Apple silicon, macOS 15 or later, Xcode command-line tools (`swiftc`).

```sh
git clone https://github.com/ve3dy/serve-mode.git ~/Projects/serve-mode
cd ~/Projects/serve-mode
ln -sf "$PWD/bin/serve-mode" ~/.local/bin/serve-mode
make install   # builds ServeMode.app into ~/Applications and starts it at login
```

`purge` needs admin rights: the script runs it through `sudo -A` with `~/.local/bin/sudo-askpass`.

## Command line

Everything the panel does is a plain command, so you can script it or run it over SSH.

| Command | What it does |
|---|---|
| `serve-mode darkbloom [--stop-jobs]` | Free memory, make sure Darkbloom runs with every configured model loaded |
| `serve-mode mlx [--stop-jobs]` | Free memory, drain and stop Darkbloom, make sure MLX-Serve answers |
| `serve-mode off` | Reopen the apps serve mode closed (not model servers); serving continues |
| `serve-mode clean` | Clean RAM without quitting anything |
| `serve-mode status [--json]` | Mode, servers, memory, competing jobs |

Mode commands detach from the terminal, so closing the window you typed them in doesn't stop them.
Progress goes to `~/Library/Logs/serve-mode.log`.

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

## Project layout

```
bin/serve-mode              the script: every action lives here
Sources/ServeMode/
  StatusPanel.swift         menu-bar icon, popover and its SwiftUI rows
  Controller.swift          state and actions (runs the script off the main thread)
  ServeModeScript.swift     process runner and `status --json` decoding
  Alerts.swift              confirmations and error dialogs
  LogWindow.swift           the log window
  Mark.swift                the menu-bar icon, drawn in Core Graphics
tests/heavy-jobs.zsh        job-detection test (stubs `ps`, signals nothing)
```

## Develop

```sh
make test        # zsh syntax check + job-detection test
make install     # rebuild, reinstall, restart the app
make restart     # restart the installed app
make uninstall   # remove the app and its login item
```

`pkill -USR1 ServeMode` opens the panel while the menu bar is showing, which helps with scripted
screenshots.
