<p align="center">
  <img src="docs/hero.png" alt="Serve Mode" width="100%">
</p>

<p align="center">
  <b>macOS menu-bar app &amp; CLI for local LLM servers, unified memory, and Metal limits on Apple silicon.</b><br>
  Supports <a href="https://darkbloom.dev">Darkbloom</a>, oMLX, <a href="https://github.com/incoai/splash">Splash</a>, Sushi, TensorFold, and MLX-Serve.
</p>

---

## Screenshots

<table>
  <tr>
    <td width="38%" valign="top" align="center">
      <img src="docs/panel.png" alt="Serve Mode menu-bar popover" width="318">
    </td>
    <td width="62%" valign="top" align="center">
      <img src="docs/engines.png" alt="Local LLM Engines installer window" width="100%">
    </td>
  </tr>
  <tr>
    <td colspan="2" align="center">
      <img src="docs/models.png" alt="Local Models window" width="76%">
    </td>
  </tr>
  <tr>
    <td colspan="2" align="center">
      <img src="docs/procs.png" alt="Memory & Processes window" width="76%">
    </td>
  </tr>
</table>

## Features

- **Engine installer & update checker:** Install, update, or remove official releases (oMLX, Darkbloom, Splash, Sushi, TensorFold, MLX-Serve) directly from the **Engines** window or `serve-mode install <engine>`, even on a fresh Mac without Homebrew. Checks upstream releases with **Check for Updates** and badges only real available updates.
- **Auto-detection:** Automatically detects installed engines (hiding uninstalled apps until you install them), reads their configured ports, and scales cache/memory limits to your Mac's RAM.
- **Built-in OpenAI router:** Zero-dependency local router on `http://127.0.0.1:11230/v1` with dynamic co-serve and auto-swap. Start it in one click from the menu bar or via `serve-mode router start`.
- **Multi-select co-serve:** Run one engine or co-serve multiple together with live RAM estimates, red over-budget blocking, and per-engine startup spinners.
- **Models browser & multi-model picker:** Search (`⌘F`), filter by engine, sort by status/name/size, inspect disk footprint, copy model IDs, or reveal weights in Finder from the **Models** window—or pick models inline from the popover's searchable drawer. Enable per-engine **Multi-model** mode on Darkbloom, oMLX, and Sushi with live Metal-limit budget checks.
- **Metal memory limit:** Live slider for `sysctl iogpu.wired_limit_mb` with **Apply** / **Auto** presets and reboot persistence.
- **Memory & Processes:** Grouped view of GUI apps, LLM servers, and heavy jobs (`≥ 4 GB`) with one-click Quit/Stop, **Clean RAM**, and **Deep Clean**.

## Install

Requires Apple silicon (arm64), macOS 15+, and `jq` (installed automatically via Homebrew if missing).

**Quick install (prebuilt release, no Xcode needed):**

```sh
curl -fsSL https://raw.githubusercontent.com/ve3dy/serve-mode/main/install.sh | bash
```

**Or build from source:**

```sh
git clone https://github.com/ve3dy/serve-mode.git ~/Projects/serve-mode
cd ~/Projects/serve-mode
make install
```

Admin actions (`purge`, `memory_pressure -S`, `metal-limit`) use passwordless `sudo`, `~/.local/bin/sudo-askpass`, or macOS's native administrator prompt automatically.

## CLI

```sh
serve-mode serve darkbloom,omlx --keep-apps   # co-serve engines (omit --keep-apps to quit other apps)
serve-mode omlx | splash | darkbloom | sushi | tensorfold | mlx
serve-mode router start | stop | status       # unified OpenAI router on :11230/v1
serve-mode engines [--json] [--check-updates] # list engines, versions & check upstream updates
serve-mode install | uninstall <engine>       # download/install or remove an engine (keeps models)
serve-mode models [--json]                    # list local models & selections
serve-mode set-models <engine> <m1,m2>        # set models for a runner
serve-mode metal-limit [GB | auto]            # show or set Metal wired limit
serve-mode clean [--deep]                     # free idle daemons, volatile caches & file cache
serve-mode procs                              # list apps, servers & jobs by RAM
serve-mode stop | stop-engine <engine>        # stop all or one engine
serve-mode status [--json]                    # live status & memory breakdown
serve-mode check-update | update              # check or install verified GitHub releases
serve-mode auto-update [on | off | status]    # toggle automatic background updates
```

## Develop

```sh
make test        # syntax checks + job-detection test
make install     # build and install ~/Applications/ServeMode.app
make release     # build dist/ServeMode-v<VERSION>-arm64.tar.gz + SHA256SUMS.txt
make uninstall   # remove app and login agent
```

Protected apps (`KEEP_APPS`), heavy-job threshold (`HEAVY_GIB`), and engine binary overrides (`OMLX_BIN`, `SPLASH_BIN`, `SUSHI_BIN`, `TENSORFOLD_SERVE`) live at the top of [`bin/serve-mode`](bin/serve-mode).
