#!/bin/zsh
# heavy_jobs harness: stubbed ps and running_apps, nothing is signalled or quit.
# Expects app-bundle processes (and their helpers) skipped, plain script jobs listed.
set -u
script=${0:A:h:h}/bin/serve-mode
export SERVE_MODE_CORE_PY="${script:h}/serve_mode_core.py"
# Load only the functions and settings (everything before the command dispatch).
source <(sed '/^case \${1:-} in/,$d' "$script")

running_apps() {
	print -r -- $'com.brave.Browser\tForeground\t/Applications/Brave Browser.app'
	print -r -- $'org.blenderfoundation.blender\tForeground\t/Applications/Blender.app'
	print -r -- $'com.blackmagic-design.DaVinciResolve\tForeground\t/Applications/DaVinci Resolve/DaVinci Resolve.app'
	print -r -- $'app.openbot.desktop\tForeground\t/Applications/OpenBot.app'
	print -r -- $'com.abueammar.tinycast\tForeground\t/Applications/Tinycast.app'
	print -r -- $'com.vorssaint.utils\tForeground\t/Applications/Vorssaint.app'
	print -r -- $'com.reddawn.tailremote\tForeground\t/Applications/TailRemote.app'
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

# Verify KEEP_APPS protects OpenBot, Tinycast, Vorssaint and TailRemote from apps_to_quit while still quitting unprotected apps.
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
(
	darkbloom_running() { return 0; }
	darkbloom_models_match() { return 0; }
	engine_ready() { [[ $1 == darkbloom || $1 == sushi ]]; }
	actions=()
	apply_engines "darkbloom,sushi" 0 "sushi"
	[[ "${(j: :)actions}" == "stop_omlx stop_splash stop_tensorfold stop_mlx stop_sushi free_memory start_darkbloom start_sushi" ]] \
		|| { print "FAIL: apply_engines reload sushi actions='${actions[*]}'"; exit 1; }
) || exit 1

# 7. darkbloom_models_match sorts multi-model sets independent of order & rejects stale/pending preloads
orig_home="$HOME"
HOME="$tmpdir/home"
mkdir -p "$HOME/.darkbloom"
configured_models() { print -l -- gpt-oss-20b qwen4-35b-a3b gemma-4-26b-qat-4bit; }
darkbloom_pid() { print 99999; }
# 7a. Same 3 models in different order + fresh updated_at + empty pending -> MATCH
print -r -- '{"models":["gemma-4-26b-qat-4bit","gpt-oss-20b","qwen4-35b-a3b"],"updated_at":2000.0}' > "$HOME/.darkbloom/loaded-models.json"
print -r -- '{"process_start_micros":1950000000}' > "$HOME/.darkbloom/provider-run.json"
print -r -- '{"pid":99999,"startup_preload_pending_models":[]}' > "$HOME/.darkbloom/daemon-state.json"
darkbloom_models_match || { print "FAIL: darkbloom_models_match should match out-of-order multi-model set"; exit 1; }

# 7b. Stale loaded-models.json from before daemon process_start_micros -> NO MATCH
print -r -- '{"models":["gemma-4-26b-qat-4bit","gpt-oss-20b","qwen4-35b-a3b"],"updated_at":1900.0}' > "$HOME/.darkbloom/loaded-models.json"
! darkbloom_models_match || { print "FAIL: darkbloom_models_match should reject stale pre-boot loaded-models.json"; exit 1; }

# 7c. Fresh updated_at but startup_preload_pending_models non-empty -> NO MATCH
print -r -- '{"models":["gemma-4-26b-qat-4bit","gpt-oss-20b","qwen4-35b-a3b"],"updated_at":2000.0}' > "$HOME/.darkbloom/loaded-models.json"
print -r -- '{"pid":99999,"startup_preload_pending_models":["qwen4-35b-a3b"]}' > "$HOME/.darkbloom/daemon-state.json"
! darkbloom_models_match || { print "FAIL: darkbloom_models_match should wait while startup_preload_pending_models non-empty"; exit 1; }

# 8. darkbloom_starting_models_match detects cold-starting Darkbloom LaunchAgent with matching --model args
ps() {
	if [[ $* == *etime=* ]]; then
		print "00:12"
	else
		print "/Users/veedy/.darkbloom/Darkbloom.app/Contents/MacOS/darkbloom start --foreground --model gemma-4-26b-qat-4bit --model gpt-oss-20b --model qwen4-35b-a3b"
	fi
}
darkbloom_starting_models_match || { print "FAIL: darkbloom_starting_models_match should detect booting daemon with matching models"; exit 1; }

# 8b. Different configured models -> must NOT skip switch
configured_models() { print -l -- gemma-4-26b-qat-4bit; }
! darkbloom_starting_models_match || { print "FAIL: darkbloom_starting_models_match must reject mismatched models"; exit 1; }

# 8c. Boot restore: when Darkbloom LaunchAgent is already preloading matching models, start_darkbloom_loaded waits cleanly without switch/restart
(
	source <(sed '/^case \${1:-} in/,$d' "$script")
	HOME="$tmpdir/home"
	LOG="$tmpdir/serve-mode.log"
	DARKBLOOM="$tmpdir/fake-darkbloom"
	print -r -- '#!/bin/zsh\nprint "CALLED_DARKBLOOM $*" >> "'"$tmpdir"'/db-calls"' > "$DARKBLOOM"
	chmod +x "$DARKBLOOM"
	log() { :; }
	configured_models() { print -l -- gpt-oss-20b qwen4-35b-a3b gemma-4-26b-qat-4bit; }
	darkbloom_running() { return 0; }
	darkbloom_starting_models_match() { return 0; }
	local match_calls=0
	darkbloom_models_match() { (( ++match_calls >= 2 )); }
	sleep() { :; }
	start_darkbloom_loaded 1
	[[ ! -e "$tmpdir/db-calls" ]] || { print "FAIL: start_darkbloom_loaded invoked darkbloom during boot preload: $(<"$tmpdir/db-calls")"; exit 1; }
	(( match_calls == 2 )) || { print "FAIL: expected wait_loaded to break immediately on match (calls=$match_calls)"; exit 1; }
) || exit 1
HOME="$orig_home"
# 8d. start_tensorfold_tray quits the idle TensorFold Studio app (it is not the CLI server)
(
	source <(sed '/^case \${1:-} in/,$d' "$script")
	TENSORFOLD_SERVE="$tmpdir/fake-tf-serve"
	print -r -- '#!/bin/zsh\nexit 0' > "$TENSORFOLD_SERVE"
	chmod +x "$TENSORFOLD_SERVE"
	TENSORFOLD_LOG="$tmpdir/tf.log"
	TENSORFOLD_URL="http://127.0.0.1:11235/v1/models"
	TENSORFOLD_APP="dev.tensorfold.studio"
	actions=()
	log() { :; }
	is_running() { return 0; }
	quit_single_app() { actions+=(quit:$1); }
	pgrep() { return 0; }
	selected_model_path_for() { print "$tmpdir/model"; }
	mkdir -p "$tmpdir/model"
	sleep() { :; }
	tensorfold_answering() { actions+=(probe); (( ${#actions} > 1 )); }
	start_tensorfold_tray || { print "FAIL: start_tensorfold_tray returned nonzero"; exit 1; }
	[[ " ${actions[*]} " == *" quit:dev.tensorfold.studio "* ]] \
		|| { print "FAIL: idle TensorFold Studio app not quit: ${actions[*]}"; exit 1; }
) || exit 1

# 8e. start_splash passes Splash 1.9.0 Muse-Glimmer flags + local assistant draft and exits fast on failure
(
	source <(sed '/^case \${1:-} in/,$d' "$script")
	HOME="$tmpdir/splash-home"
	mkdir -p "$HOME/.splash/models/Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16" \
		"$HOME/.omlx/drafts/Muse-Glimmer-1.5-30B-assistant" \
		"$HOME/Library/Logs"
	print -r -- '{"model_type":"muse_glimmer","text_config":{"model_type":"muse_glimmer_text"}}' \
		> "$HOME/.splash/models/Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16/config.json"
	SPLASH_BIN="$tmpdir/fake-splash"
	SPLASH_LOG="$tmpdir/splash.log"
	SPLASH_PORT=8000
	OMLX_PORT=11236
	SPLASH_URL="http://127.0.0.1:8000/v1/models"
	cat > "$SPLASH_BIN" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$FAKE_SPLASH_ARGS"
sleep 5
EOF
	chmod +x "$SPLASH_BIN"
	export FAKE_SPLASH_ARGS="$tmpdir/splash-args.txt"
	log() { :; }
	is_running() { return 1; }
	selected_models_for() { print "Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16"; }
	selected_model_path_for() { print "$HOME/.splash/models/Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16"; }
	splash_answering() { [[ -s "$FAKE_SPLASH_ARGS" ]]; }
	sleep() { command sleep 0.05; }
	start_splash solo || { print "FAIL: start_splash solo returned nonzero"; exit 1; }
	args_dump=$(<"$FAKE_SPLASH_ARGS")
	for expected in \
		"--port" "8000" \
		"--kv-format" "bf16" \
		"--activations" "bf16" \
		"--model" "local/Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16" \
		"--model-dir" "$HOME/.splash/models/Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16" \
		"--served-model-name" "Muse-Glimmer-1.5-30B-QAD-NVFP4-Vision-BF16" \
		"--announce-served-name" \
		"--offline" \
		"--draft-model" "$HOME/.omlx/drafts/Muse-Glimmer-1.5-30B-assistant" \
		"--default-reasoning-effort" "medium"; do
		grep -Fqx -- "$expected" "$FAKE_SPLASH_ARGS" \
			|| { print "FAIL: start_splash missing arg '$expected': $args_dump"; exit 1; }
	done
	if grep -Fq -- "--ple-memory" "$FAKE_SPLASH_ARGS" || grep -Fq -- "--cached-states" "$FAKE_SPLASH_ARGS"; then
		print "FAIL: start_splash passed Qwen-only flags for Muse-Glimmer: $args_dump"
		exit 1
	fi
	pkill -f "$SPLASH_BIN" 2>/dev/null || true

	# Fast failure when Splash exits immediately
	cat > "$SPLASH_BIN" <<'EOF'
#!/bin/sh
echo "fatal: simulated splash error" >&2
exit 1
EOF
	chmod +x "$SPLASH_BIN"
	splash_answering() { return 1; }
	if start_splash solo; then
		print "FAIL: start_splash should fail fast when splash exits nonzero"
		exit 1
	fi
) || exit 1

# 8f. engines_catalog_json marks Splash installed when CLI binary is present (even when oMLX also uses splash_path)
(
	source <(sed '/^case \${1:-} in/,$d' "$script")
	HOME="$tmpdir/catalog-home"
	STATE_DIR="$HOME/.local/state/serve-mode"
	ENGINE_UPDATES_CACHE_FILE="$STATE_DIR/engine-updates.json"
	ENGINE_VERSIONS_CACHE_FILE="$STATE_DIR/engine-versions-cache.json"
	mkdir -p "$HOME/.omlx" "$STATE_DIR" "$tmpdir/cat-bin"
	print -r -- '{"integrations":{"splash_path":"/Users/veedy/.local/bin/splash-omlx"}}' > "$HOME/.omlx/settings.json"
	cat > "$tmpdir/cat-bin/splash" <<'EOF'
#!/bin/sh
echo "Splash 1.9.0"
EOF
	chmod +x "$tmpdir/cat-bin/splash"
	SPLASH_BIN="$tmpdir/cat-bin/splash"
	SPLASH_SHOW_CLI=0
	out=$(engines_catalog_json 0 0)
	python3 - "$out" <<'PY' || exit 1
import json, sys
data = json.loads(sys.argv[1])
splash = [e for e in data["engines"] if e["id"] == "splash"][0]
assert splash["installed"] is True, f"expected splash installed=True, got {splash}"
assert splash["cli_installed"] is True, f"expected cli_installed=True, got {splash}"
if not splash["app_installed"]:
    assert splash["version"] == "1.9.0", f"expected version 1.9.0, got {splash}"
    assert splash["note"] == "Headless CLI · also used by oMLX", f"unexpected note: {splash['note']}"
PY
) || exit 1

# 9. acquire_engine_lock persists after function returns and cleans up on real shell exit
lock_check=$(zsh -c '
	set -u
	source <(sed "/^case \${1:-} in/,\$d" "$1")
	STATE_DIR="$2"
	LOCK_DIR="$2/test-engine.lock"
	LOCK_HELD=0
	acquire_engine_lock
	[[ -d "$LOCK_DIR" && "$(<"$LOCK_DIR/pid")" == "$$" ]] && print "HELD" || print "DROPPED"
' _ "$script" "$tmpdir/state")
[[ $lock_check == HELD ]] || { print "FAIL: acquire_engine_lock dropped lock on function return ($lock_check)"; exit 1; }
[[ ! -d "$tmpdir/state/test-engine.lock" ]] || { print "FAIL: zshexit did not release engine lock on exit"; exit 1; }

# 10. Safety: empty bundle path never passes apps_to_quit, kill_matching refuses "/",
# stop_all_servers clears MODE_FILE, and kill_pids_graceful waits on all multi-PID targets.
(
	running_apps() {
		print -r -- $'com.broken.empty\tForeground\t'
		print -r -- $'com.real.app\tForeground\t/Applications/RealApp.app'
	}
	got_apps=$(apps_to_quit | cut -f1 | tr '\n' ' ')
	[[ $got_apps == 'com.real.app ' ]] || { print "FAIL: apps_to_quit leaked empty bundle path: '$got_apps'"; exit 1; }
	# kill_matching must refuse empty and "/" prefixes without signalling anything.
	kill_matching KILL "/" || exit 1
	kill_matching KILL "" || exit 1

	# stop_all_servers clears MODE_FILE
	print -r -- "darkbloom,omlx" > "$MODE_FILE"
	stop_all_servers
	[[ ! -f $MODE_FILE ]] || { print "FAIL: stop_all_servers left MODE_FILE behind"; exit 1; }

	# kill_pids_graceful must still wait for and SIGKILL a stubborn PID even when a sibling exits immediately
	sleep 0.1 &
	p_fast=$!
	(trap '' TERM; sleep 10) &
	p_stubborn=$!
	kill_pids_graceful "multi-pid test" --timeout 1 "$p_fast" "$p_stubborn"
	sleep 0.2
	if kill -0 "$p_stubborn" 2>/dev/null; then
		kill -KILL "$p_stubborn" 2>/dev/null || true
		print "FAIL: kill_pids_graceful failed to SIGKILL stubborn sibling PID"
		exit 1
	fi
) || exit 1

print "PASS: heavy_jobs, Splash ownership, selective stop-engine, no-restart apply, selective reload, darkbloom match/preload, engine lock, and safety checks"
exit 0
