<p align="center">
  <img src="docs/hero.png" alt="Serve Mode: hand your Mac's memory to local model servers, and manage RAM, Metal limits, and processes in one place" width="100%">
</p>

<p align="center">
  <b>One click hands your Mac's unified memory to local model servers — solo or co-served — with built-in process and Metal memory controls.</b><br>
  A native menu-bar app and zsh CLI for <a href="https://darkbloom.dev">Darkbloom</a>, oMLX, Sushi, TensorFold, and MLX-Serve on Apple silicon.
</p>

---

## Why

Large local models want nearly all of a Mac's unified memory. Anything else running next to them
(a browser, a training job, a second heavy model server, a file copy filling the page cache) can push
the machine past the edge. On a 256 GB Mac Studio that meant **watchdog kernel panics**: a 68 GB server
beside 195 GB of Python jobs left 14 MB free and froze the kernel.

Serve Mode makes memory hand-over explicit and flexible. It clears the room when needed, lets lighter
engines co-serve safely (Darkbloom earning + local oMLX Qwen4 together), refuses to start when heavy
jobs compete for RAM, gives you a live Metal working-set limit slider, and includes a built-in
**Memory & Processes** manager to trim RAM selectively without quitting everything.

## What it does

| Feature | Details |
|---|---|
| **Multi-Select Co-Serve** | Check any combination of engines in the menu bar (`serve-mode serve darkbloom,omlx`) and click **Start / Co-serve**. Shows a live combined RAM estimate against your Metal limit (turns red and disables starting if over budget), keeps the popover open with per-engine loading spinners until ready, starts Darkbloom first so its preload check sees full headroom, and runs oMLX in safe co-serve profile (`16 GB` hot cache + `--memory-guard safe`). |
| **Per-Runner Model Picker** | Expand any runner row (`⌄`) to choose which model(s) it loads — multi-select for Darkbloom (applied live via `darkbloom switch` / `start`) and single-model picker for Sushi (`--model`), TensorFold (`INKLING_MODEL`), oMLX, and MLX-Serve, with resident weight sizes shown. |
| **Keep Apps or Quit Apps (`--keep-apps`)** | Toggle **Keep apps** directly in the Apply bar (defaults ON for lighter selections, OFF for ~200 GB models) — no surprise quit-app popups. |
| **Memory & Processes manager** | Native task-manager window grouping GUI apps by bundle (summing all renderer/helper processes), LLM servers with real icons, and background jobs. Filter by category or search, quit individual apps, stop/force-kill PIDs, stop a single LLM engine, or run **Deep Clean**. |
| **Metal Working Set Limit slider** | Lag-free native AppKit slider for `sysctl iogpu.wired_limit_mb` with explicit **Apply** and always-visible **Auto** buttons (closing the popover or window automatically resets unsaved drags), vertical cap tick on the memory bar, quick presets (`192G`, `224G`, `244G`, `Auto`), OS reserve readout, safe bounds, and reboot persistence via `restore`. |
| **Guards against memory fights** | Any background job holding 4 GB or more flags a warning and prompts before serving (saving commands for resuming), while over-budget engine selections are blocked in red before launch. |
| **Stop Servers** | Stops every engine and purges the file cache without quitting any app, so ComfyUI or another GPU job gets the whole machine. |
| **Restore after reboot** | At launch, re-applies any saved Metal wired limit and brings back the last selected engine(s) once per boot in the background without quitting your apps. |
| **Effective, Honest Clean RAM (`--deep`)** | Kills idle Apple background bloat daemons (Spotlight, Siri/Apple Intelligence, media analysis, telemetry), runs a non-allocating `memory_pressure -S -l warn` volatile cache trim (when safe, or always with **Deep Clean** / `--deep`), and purges file cache — reporting **active RAM freed** and **file cache purged** separately (e.g. `1.9 GB RAM · 16.1 GB cache`). |
| **Live status & Log window** | Per-engine loaded models, live RAM usage, and startup/stop spinners, segmented memory bar (Wired / Apps / Compressed / Cache) with Memory Pressure pill, optional router status on `:11230`, and a self-trimming log viewer. |

Terminals stay open (Orca, Ghostty), so agent sessions and long jobs inside them survive a mode switch.

## The panel & windows

<table>
  <tr>
    <td width="38%" valign="top" align="center" rowspan="2">
      <img src="docs/panel.png" alt="Serve Mode popover showing multi-select Darkbloom and oMLX co-serving, per-runner model pickers, Router :11230, segmented Memory bar, Metal Limit slider with Auto and Apply buttons, and honest Clean RAM readout" width="318">
      <br><sub>Click the menu-bar icon. Multi-select any runners, expand <code>⌄</code> to pick models, adjust Metal Limit with <b>Auto</b> / <b>Apply</b>, or open Memory &amp; Processes.</sub>
    </td>
    <td width="62%" valign="top" align="center">
      <img src="docs/procs.png" alt="Memory & Processes task-manager window showing Unified Memory segmented bar, Metal Working Set Limit slider and Apply/Auto presets, Clean RAM, Deep Clean, and grouped apps/servers" width="100%">
      <br><sub><b>Memory &amp; Processes:</b> grouped apps, heavy jobs, LLM engines, Deep Clean, Metal limit presets, and one-click Quit / Stop.</sub>
    </td>
  </tr>
  <tr>
    <td width="62%" valign="top" align="center">
      <img src="docs/log.png" alt="Serve Mode Log window showing a Clean RAM run and an oMLX restore, with Show in Finder and Clear Log buttons" width="100%">
      <br><sub><b>View Log:</b> follows new lines live, Clear Log empties it, auto-trims past 1 MB.</sub>
    </td>
  </tr>
</table>

- **Header**: `Idle` when nothing is serving, the active engine name when serving solo, `Co-serving · N`
  when multiple engines run together, and a live spinner (`Starting…` / `Stopping…`) while transitioning.
- **Router :11230**: shown when an OpenAI-compatible router answers on `127.0.0.1:11230/router/status`
  (`Co-serving · 2 active`, `Auto-swap ready`, active requests, or swap target).
- **Segmented Memory Bar**: shows **Wired (GPU/Kernel)** in blue, **Apps** in orange, **Compressed** in
  purple, **File Cache** in gray, and a vertical tick mark at the active **Metal Working Set Limit**.

The menu-bar icon is a server unit with a signal above it: faint while nothing is serving, full
strength while serving. It hangs its panel from the icon like a system menu, so an auto-hiding menu
bar stays put while you use it.

## How a switch works

```mermaid
flowchart TD
  A[Serve a mode] --> B{"Jobs ≥ 4 GB?"}
  B -- yes --> C{"Stop them?"}
  C -- no --> X[Nothing changes]
  C -- yes --> D[Stop jobs, save their commands]
  D --> E
  B -- no --> E[Stop incompatible engines]
  E --> F{"--keep-apps?"}
  F -- yes --> G[Kill idle daemons, purge file cache]
  F -- no --> H[Quit other apps, kill leftovers & daemons, purge cache]
  G --> I[Start target engine / Dual pair]
  H --> I
  I --> J{"Answers on port(s)?"}
  J -- yes --> K[Serving]
  J -- "no, after the wait" --> L[Logged as a failure]
```

## Engines & modes

| Mode / Engine | Started as | Port | Wait |
|---|---|---|---|
| **Co-serve (`serve e1,e2`)** | Starts Darkbloom first (if selected) so preload checks see full RAM, then remaining selected engines (`omlx` uses safe co-serve profile: `16 GB` hot cache, `--memory-guard safe`) | Selected ports | 90 s + 60 s |
| **Darkbloom** | `~/.darkbloom/bin/darkbloom start --model …` (or live `darkbloom switch --model …` when running) for your selected models | 8001 | Darkbloom's start |
| **oMLX** | `omlx-cli serve --headless` from `/Applications/oMLX.app` (`32 GB` hot cache solo / `16 GB` co-served) | 11236 | 60 s |
| **Sushi** | `sushi serve --model <selected>` plus the `sushibar` tray | 12345 | 30 s |
| **TensorFold** | `INKLING_MODEL=<selected> $TENSORFOLD_SERVE` when executable, else TensorFold Studio | 11235 | 120 s |
| **MLX-Serve** | The MLX-Serve app, opened hidden with its windows closed and App Nap off | 11234 | 60 s |

Stopping Darkbloom also disables its provider and watchdog LaunchAgents, so it can't revive itself
or start at the next login; serving Darkbloom (or `dual`) enables them again.

## Install

Requirements: Apple silicon, macOS 15 or later, Xcode command-line tools (`swiftc`), `jq`, `python3`, and
whichever engines you use.

```sh
git clone https://github.com/ve3dy/serve-mode.git ~/Projects/serve-mode
cd ~/Projects/serve-mode
ln -sf "$PWD/bin/serve-mode" ~/.local/bin/serve-mode
make install   # builds ServeMode.app into ~/Applications and starts it at login
```

- `purge` and `metal-limit` (`sysctl iogpu.wired_limit_mb`) need admin rights: the script runs them through `sudo -A` with `~/.local/bin/sudo-askpass`.
- Closing the window MLX-Serve opens on launch uses System Events: allow Serve Mode under
  System Settings › Privacy & Security › Accessibility. Without it the window stays open and the log says so.

## Command line

Everything the panel and Memory & Processes window do is a plain command, so you can script it or run it over SSH.

| Command | What it does |
|---|---|
| `serve-mode serve <e1,e2,...> [--stop-jobs] [--keep-apps]` | Co-serve any combination of engines (e.g. `darkbloom,omlx`); stops unselected engines |
| `serve-mode darkbloom \| omlx \| sushi \| tensorfold \| mlx \| dual [--stop-jobs] [--keep-apps]` | Start one engine (or `dual` = `darkbloom,omlx`), optionally keeping desktop apps open |
| `serve-mode models [--json]` | Discover local models and current selections per runner (with resident weight sizes) |
| `serve-mode set-models <engine> <m1,m2,...>` | Save model selection for a runner (syncs Darkbloom's `enabled_models` in `provider.toml`) |
| `serve-mode stop` | Stop every engine and purge the file cache; apps keep running |
| `serve-mode stop-engine <engine>` | Stop a single engine (`darkbloom`, `omlx`, `sushi`, `tensorfold`, `mlx`) without touching others |
| `serve-mode off` | Reopen the apps Serve Mode closed (not model servers) and clear the mode; serving continues |
| `serve-mode restore [--force]` | Re-apply saved Metal limit and start the last selected engine(s) in the background, once per boot (`--force`: again) |
| `serve-mode clean [--deep]` | Clean RAM (idle Apple daemons + volatile app cache trim + file cache purge), reporting RAM freed & cache purged separately |
| `serve-mode procs [--json]` | List grouped GUI apps, LLM engines, heavy jobs, and processes sorted by RAM |
| `serve-mode quit-apps` | Quit non-essential GUI apps and purge cache without stopping running servers |
| `serve-mode quit-app <bundle-id> [--force]` | Quit one GUI app by bundle ID (recorded for `serve-mode off`) |
| `serve-mode kill-pid <pid> [--force]` | Stop one user process (`SIGTERM`, escalating to `SIGKILL` or immediate with `--force`) |
| `serve-mode metal-limit [GB \| auto]` | Show or set `iogpu.wired_limit_mb` (validated against safe bounds and persisted across reboots) |
| `serve-mode status [--json]` | Mode, engines, per-engine models & RAM, router, memory breakdown, Metal limit, and competing jobs |

Mode commands detach from the terminal, so closing the window you typed them in doesn't stop them.
Progress goes to `~/Library/Logs/serve-mode.log`.

> [!WARNING]
> Without `--keep-apps`, serving quits every app except Finder, BetterDisplay, Cua Driver, Orca, Ghostty, and Serve Mode.
> Apps still open after 30 seconds are force-quit, and unsaved work in them is lost. For light modes (`dual`, `darkbloom`, `omlx`),
> the panel defaults to **Keep Apps & Serve**; hold **`⌥ Option`** while clicking any engine row to always keep apps open.

## Tuning

Settings live at the top of [`bin/serve-mode`](bin/serve-mode):

| Setting | Default | Meaning |
|---|---|---|
| `KEEP_APPS` | Finder, BetterDisplay, Cua Driver, Orca, Ghostty, Serve Mode | Protected apps never quit |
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

Engine logs go next to the main one: `tensorfold-inkling.log`, `sushi.log`, and `omlx.log` in `~/Library/Logs`.

## Project layout

```
bin/serve-mode              the script: every CLI, dual co-serve, process & Metal limit action
Sources/ServeMode/
  main.swift                app entry: status refresh timer, restore at launch
  Theme.swift               shared Operate-mode tokens, icons, segmented memory bar, SmoothSlider
  StatusPanel.swift         menu-bar icon, popover, multi-select runners, model drawers, Metal slider
  ProcessManagerWindow.swift  Memory & Processes task-manager window and Metal limit presets
  Controller.swift          state and actions (runs the script off the main thread)
  Status.swift              `status --json` & `procs --json` models, MetalLimit helpers, GB formatting
  ServeModeScript.swift     process runner and JSON decoding
  Alerts.swift              confirmations (Keep Apps / Quit Apps) and error dialogs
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
