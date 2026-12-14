#!/bin/zsh
# heavy_jobs harness: stubbed ps and running_apps, nothing is signalled or quit.
# Expects app-bundle processes (and their helpers) skipped, plain script jobs listed.
set -u
script=${0:A:h:h}/bin/serve-mode
# Load only the functions and settings (everything before the command dispatch).
source <(sed '/^case \${1:-} in/,$d' "$script")

running_apps() {
	print -r -- $'com.brave.Browser\tForeground\t/Applications/Brave Browser.app'
	print -r -- $'org.blenderfoundation.blender\tForeground\t/Applications/Blender.app'
	print -r -- $'com.blackmagic-design.DaVinciResolve\tForeground\t/Applications/DaVinci Resolve/DaVinci Resolve.app'
	print -r -- $'app.openbot.desktop\tForeground\t/Applications/OpenBot.app'
}
ps() {
	# pid rss(KiB) args; every row is above HEAVY_GIB (4 GiB = 4194304 KiB) except pid 6.
	print -r -- ' 1 9000000 /Applications/Brave Browser.app/Contents/MacOS/Brave Browser'
	print -r -- ' 2 5000000 /Applications/Brave Browser.app/Contents/Frameworks/Brave Browser Framework.framework/Versions/1/Helpers/Brave Browser Helper (Renderer).app/Contents/MacOS/Brave Browser Helper (Renderer) --type=renderer'
	print -r -- ' 3 8000000 /Applications/Blender.app/Contents/MacOS/Blender'
	print -r -- ' 4 7000000 /Applications/DaVinci Resolve/DaVinci Resolve.app/Contents/MacOS/Resolve'
	print -r -- ' 5 6000000 .venv/bin/python ergo/quantize.py --rows x'
	print -r -- ' 6 1000000 python small.py'
	print -r -- ' 7 6000000 /bin/zsh ./train.sh'
	print -r -- ' 8 6000000 /Applications/Brave Browser Nightly.app/Contents/MacOS/Brave Browser Nightly'
	print -r -- ' 9 190000000 /Users/veedy/.local/tensorfold/current/bin/tensorfold-native serve /Users/veedy/models/Inkling-2-Small'
	print -r -- ' 10 197000000 /opt/homebrew/Cellar/sushi/1.9.0/libexec/sushi serve'
	print -r -- ' 11 25000000 /opt/homebrew/Cellar/splash/1.8.0/libexec/engine/splash serve-native /Users/veedy/Library/Application Support/Splash/models/.resolved/abc auto 146028888064 0'
	print -r -- ' 12 24000000 /Applications/Splash.app/Contents/MacOS/Splash'
	print -r -- ' 13 6000000 /Applications/OpenBot.app/Contents/MacOS/OpenBot'
	print -r -- ' 14 6000000 /Users/veedy/Library/Application Support/OpenBot/provider-runtimes/opencode/darwin-arm64/2.5.1/bin/opencode serve --stdio --port 0'
}

got=$(heavy_jobs | cut -f1 | tr '\n' ' ')
want='5 7 8 '
print -r -- "heavy_jobs pids: $got"
heavy_jobs | sed 's/^/  /'
[[ $got == $want ]] || { print "FAIL: heavy_jobs want $want"; exit 1; }

# Verify KEEP_APPS protects OpenBot from apps_to_quit while still quitting unprotected apps.
got_quit=$(apps_to_quit | cut -f1 | sort | tr '\n' ' ')
want_quit='com.blackmagic-design.DaVinciResolve com.brave.Browser org.blenderfoundation.blender '
[[ $got_quit == $want_quit ]] || { print "FAIL: apps_to_quit want '$want_quit', got '$got_quit'"; exit 1; }
# Verify oMLX-spawned Splash children vs standalone Splash ownership & memory attribution.
ps() {
	if [[ $* == *rss=* ]]; then
		print -r -- ' 100 1 300000 omlx-server'
		print -r -- ' 101 100 3000 /bin/sh -c ... splash-watchdog 100 /Users/veedy/.local/bin/splash-omlx serve --model omlx/Qwen4 --port 62328'
		print -r -- ' 102 101 100000 /opt/homebrew/Cellar/splash/1.8.0/libexec/python/bin/python3 -u -P -m server.server /tmp/sel --model omlx/Qwen4 --port 62328'
		print -r -- ' 103 102 25165824 /opt/homebrew/Cellar/splash/1.8.0/libexec/engine/splash serve-native /tmp/res auto 146028888064 0'
		print -r -- ' 200 1 1048576 /Applications/Splash.app/Contents/MacOS/Splash'
		print -r -- ' 201 200 10485760 /opt/homebrew/Cellar/splash/1.8.0/libexec/engine/splash serve-native /tmp/standalone auto 146028888064 0'
	else
		print -r -- ' 100 1 omlx-server'
		print -r -- ' 101 100 /bin/sh -c ... splash-watchdog 100 /Users/veedy/.local/bin/splash-omlx serve --model omlx/Qwen4 --port 62328'
		print -r -- ' 102 101 /opt/homebrew/Cellar/splash/1.8.0/libexec/python/bin/python3 -u -P -m server.server /tmp/sel --model omlx/Qwen4 --port 62328'
		print -r -- ' 103 102 /opt/homebrew/Cellar/splash/1.8.0/libexec/engine/splash serve-native /tmp/res auto 146028888064 0'
		print -r -- ' 200 1 /Applications/Splash.app/Contents/MacOS/Splash'
		print -r -- ' 201 200 /opt/homebrew/Cellar/splash/1.8.0/libexec/engine/splash serve-native /tmp/standalone auto 146028888064 0'
	fi
}

got_omlx=$(splash_pids_by_owner omlx-child | tr '\n' ' ')
got_standalone=$(splash_pids_by_owner standalone | tr '\n' ' ')
got_mem=$(engine_mem_json)
print -r -- "omlx-child splash pids: $got_omlx"
print -r -- "standalone splash pids: $got_standalone"
print -r -- "engine_mem_json: $got_mem"
[[ $got_omlx == '101 102 103 ' ]] || { print "FAIL: omlx-child want '101 102 103 '"; exit 1; }
[[ $got_standalone == '200 201 ' ]] || { print "FAIL: standalone want '200 201 '"; exit 1; }
[[ $(jq -r '.omlx' <<< "$got_mem") == '24.4' && $(jq -r '.splash' <<< "$got_mem") == '11.0' ]] || { print "FAIL: engine_mem_json mismatch: $got_mem"; exit 1; }

# Verify selective stop-engine stops only requested engine(s), updates MODE_FILE, and leaves others untouched.
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
STATE_DIR="$tmpdir/state"
MODE_FILE="$STATE_DIR/mode"
LOG="$tmpdir/serve-mode.log"
mkdir -p "$STATE_DIR"

actions=()
log() { :; }
mem_in_use() { print "0.0 GiB in use"; }
reclaim_for_restore() { actions+=(reclaim); }
free_memory() { actions+=(free_memory); }
stop_darkbloom() { actions+=(stop_darkbloom); }
stop_omlx() { actions+=(stop_omlx); }
stop_splash() { actions+=(stop_splash); }
stop_sushi() { actions+=(stop_sushi); }
stop_tensorfold() { actions+=(stop_tensorfold); }
stop_mlx() { actions+=(stop_mlx); }
start_darkbloom_loaded() { actions+=(start_darkbloom); }
start_omlx() { actions+=(start_omlx); }
start_splash() { actions+=(start_splash); }
start_sushi() { actions+=(start_sushi); }
start_tensorfold_tray() { actions+=(start_tensorfold); }
start_mlx_tray() { actions+=(start_mlx); }

# 1. Stop single engine while co-serving darkbloom,omlx -> only omlx stops, MODE_FILE becomes darkbloom
print -r -- "darkbloom,omlx" > "$MODE_FILE"
actions=()
stop_single_engine "omlx"
[[ "${(j: :)actions}" == "stop_omlx reclaim" ]] || { print "FAIL: stop_single_engine omlx actions='${actions[*]}'"; exit 1; }
[[ "$(<"$MODE_FILE")" == "darkbloom" ]] || { print "FAIL: MODE_FILE want darkbloom, got '$(<"$MODE_FILE")'"; exit 1; }

# 2. Legacy "dual" alias in MODE_FILE normalizes cleanly when stopping omlx
print -r -- "dual" > "$MODE_FILE"
actions=()
stop_single_engine "omlx"
[[ "$(<"$MODE_FILE")" == "darkbloom" ]] || { print "FAIL: dual MODE_FILE want darkbloom, got '$(<"$MODE_FILE")'"; exit 1; }

# 3. Multi-engine stop-engine (omlx,sushi) leaves darkbloom untouched
print -r -- "darkbloom,omlx,sushi" > "$MODE_FILE"
actions=()
stop_single_engine "omlx,sushi"
[[ "${(j: :)actions}" == "stop_omlx stop_sushi reclaim" ]] || { print "FAIL: multi stop actions='${actions[*]}'"; exit 1; }
[[ "$(<"$MODE_FILE")" == "darkbloom" ]] || { print "FAIL: multi stop MODE_FILE want darkbloom, got '$(<"$MODE_FILE")'"; exit 1; }

# 4. Stopping the last active engine clears MODE_FILE
actions=()
stop_single_engine "darkbloom"
[[ ! -e "$MODE_FILE" ]] || { print "FAIL: MODE_FILE should be removed when last engine stops"; exit 1; }

# 5. apply_engines skips free_memory and start_* when every kept engine is already ready
engine_ready() { [[ $1 == darkbloom ]]; }
actions=()
apply_engines "darkbloom" 0
[[ "${(j: :)actions}" == "stop_omlx stop_splash stop_sushi stop_tensorfold stop_mlx reclaim" ]] \
	|| { print "FAIL: apply_engines already-ready actions='${actions[*]}'"; exit 1; }

# 6. apply_engines with reload_csv restarts only the reloaded engine without stopping kept peers
darkbloom_running() { return 0; }
darkbloom_models_match() { return 0; }
engine_ready() { [[ $1 == darkbloom || $1 == sushi ]]; }
actions=()
apply_engines "darkbloom,sushi" 0 "sushi"
[[ "${(j: :)actions}" == "stop_omlx stop_splash stop_tensorfold stop_mlx stop_sushi free_memory start_darkbloom start_sushi" ]] \
	|| { print "FAIL: apply_engines reload sushi actions='${actions[*]}'"; exit 1; }

print "PASS: heavy_jobs, Splash ownership, selective stop-engine, no-restart apply, and selective reload"
exit 0
