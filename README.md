<p align="center">
  <img src="docs/hero.png" alt="Serve Mode" width="100%">
</p>

<p align="center">
  <b>macOS menu-bar app &amp; CLI for local LLM servers, unified memory, and Metal limits on Apple silicon.</b><br>
  Supports <a href="https://darkbloom.dev">Darkbloom</a>, oMLX, Sushi, TensorFold, and MLX-Serve.
</p>

---

## Screenshots

<table>
  <tr>
    <td width="38%" valign="top" align="center">
      <img src="docs/panel.png" alt="Serve Mode menu-bar popover" width="318">
    </td>
    <td width="62%" valign="top" align="center">
      <img src="docs/procs.png" alt="Memory & Processes window" width="100%">
    </td>
  </tr>
</table>

## Features

- **Multi-select co-serve** — Run one engine or co-serve multiple together (e.g. Darkbloom + oMLX) with live RAM estimates, over-budget blocking, and per-engine startup spinners.
- **Model picker** — Choose which local model(s) each runner loads directly from the popover.
- **Metal memory limit** — Live slider for `sysctl iogpu.wired_limit_mb` with **Apply** / **Auto** presets and reboot persistence.
- **Memory & Processes** — Grouped view of GUI apps, LLM servers, and heavy jobs (`≥ 4 GB`) with one-click Quit/Stop and **Deep Clean**.
- **Clean RAM** — Stops idle Apple background daemons, trims volatile app caches (`memory_pressure -S`), and purges file cache — reporting active RAM freed and cache purged separately.

## Install

Requires Apple silicon, macOS 15+, Xcode Command Line Tools (`swiftc`), `jq`, and `python3`.

```sh
git clone https://github.com/ve3dy/serve-mode.git ~/Projects/serve-mode
cd ~/Projects/serve-mode
ln -sf "$PWD/bin/serve-mode" ~/.local/bin/serve-mode
make install
```

> `purge`, `memory_pressure -S`, and `metal-limit` run via `sudo -A` using `~/.local/bin/sudo-askpass`.

## CLI

```sh
serve-mode serve darkbloom,omlx --keep-apps   # co-serve engines (omit --keep-apps to quit other apps)
serve-mode omlx | darkbloom | sushi | tensorfold | mlx
serve-mode models                             # list local models & selections
serve-mode set-models <engine> <m1,m2>        # set models for a runner
serve-mode metal-limit [GB | auto]            # show or set Metal wired limit
serve-mode clean [--deep]                     # free idle daemons, volatile caches & file cache
serve-mode procs                              # list apps, servers & jobs by RAM
serve-mode stop | stop-engine <engine>        # stop all or one engine
serve-mode status [--json]                    # live status & memory breakdown
```

## Develop

```sh
make test        # syntax check + job-detection test
make install     # build and install ~/Applications/ServeMode.app
make uninstall   # remove app and login agent
```

Protected apps (`KEEP_APPS`), heavy-job threshold (`HEAVY_GIB`), and engine binary overrides (`OMLX_BIN`, `SUSHI_BIN`, `TENSORFOLD_SERVE`) live at the top of [`bin/serve-mode`](bin/serve-mode).
