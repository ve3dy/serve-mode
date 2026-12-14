#!/bin/zsh
# tensorfold serve.sh harness: a fake tensorfold-native, no model is loaded.
# Verifies the script passes only flags the installed binary accepts, so a
# tensorfold-native upgrade that drops --load-limit-gb cannot make every start
# exit with "unrecognized arguments" while serve-mode waits for a dead server.
set -u
serve=${TENSORFOLD_SERVE_TEST:-$HOME/Projects/Mac Studio Local LLM/llms/inkling/serve.sh}
if [[ ! -x $serve ]]; then
  # serve.sh is a per-Mac launch script, not part of this repo; other checkouts skip this harness.
  print "SKIP: TensorFold serve.sh not found at $serve (set TENSORFOLD_SERVE_TEST to test one)"
  exit 0
fi
bash -n "$serve" || { print "FAIL: $serve has a syntax error"; exit 1; }

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
home="$tmpdir/home"
engine="$home/.local/tensorfold/current/bin/tensorfold-native"
model="$tmpdir/models/Inkling-Test"
mkdir -p "${engine:h}" "$model"
print -r -- '{"model_type":"inkling2"}' > "$model/config.json"

# Fake engine: `serve --help` advertises --load-limit-gb only when $tmpdir/legacy exists;
# a real serve records its arguments and exits 0.
print -r -- '#!/bin/bash
if [[ "$1" == "serve" && "$2" == "--help" ]]; then
  echo "usage: tensorfold serve [--context CONTEXT] [--parallel PARALLEL]"
  [[ -f "'"$tmpdir"'/legacy" ]] && echo "  [--load-limit-gb LOAD_LIMIT_GB]"
  exit 0
fi
printf "%s\n" "$@" > "'"$tmpdir"'/args"
exit 0' > "$engine"
chmod +x "$engine"

run_case() {
  local label=$1 expect_flag=$2
  rm -f "$tmpdir/args" "$tmpdir/legacy"
  [[ $expect_flag == 1 ]] && : > "$tmpdir/legacy"
  HOME="$home" INKLING_MODEL="$model" "$serve" >/dev/null 2>&1 || { print "FAIL: $label: serve.sh exited nonzero"; return 1; }
  [[ -f "$tmpdir/args" ]] || { print "FAIL: $label: engine never ran"; return 1; }
  local args=$(<"$tmpdir/args")
  [[ $args == *"--context"*"589824"* && $args == *"--parallel"*"1"* && $args == *"--prompt-cache-gib"*"18"* ]] \
    || { print "FAIL: $label: missing inkling2 tuning flags (context headroom): $args"; return 1; }
  if [[ $expect_flag == 1 ]]; then
    [[ $args == *"--load-limit-gb"*"236"* ]] || { print "FAIL: $label: legacy engine should get --load-limit-gb"; return 1; }
  else
    [[ $args != *"--load-limit-gb"* ]] || { print "FAIL: $label: modern engine must not get --load-limit-gb: $args"; return 1; }
  fi
  [[ $args == *"serve"$'\n'"$model"* ]] || { print "FAIL: $label: model path not passed: $args"; return 1; }
  [[ $args == *"--name"*"inkling-test"* ]] || { print "FAIL: $label: lowercase served name missing: $args"; return 1; }
  [[ $args == *"--alias"*"Inkling-Test"* ]] || { print "FAIL: $label: catalog-id alias missing: $args"; return 1; }
}

run_case "tensorfold-native 1.4+ (no --load-limit-gb)" 0 || exit 1
run_case "legacy tensorfold-native (--load-limit-gb)" 1 || exit 1

# INKLING2_LOAD_LIMIT_GB is the supported 1.4+ replacement and must be exported.
rm -f "$tmpdir/args" "$tmpdir/legacy"
print -r -- '#!/bin/bash
if [[ "$1" == "serve" && "$2" == "--help" ]]; then exit 0; fi
echo "INKLING2_LOAD_LIMIT_GB=${INKLING2_LOAD_LIMIT_GB:-unset}" > "'"$tmpdir"'/args"
exit 0' > "$engine"
chmod +x "$engine"
HOME="$home" INKLING_MODEL="$model" "$serve" >/dev/null 2>&1
[[ "$(<"$tmpdir/args")" == "INKLING2_LOAD_LIMIT_GB=236" ]] \
  || { print "FAIL: INKLING2_LOAD_LIMIT_GB not exported: $(<"$tmpdir/args")"; exit 1; }

# The local Inkling-2 fork must win over ~/.local/tensorfold/current (upstream), or Inkling decodes
# at ~9 tok/s with "drafts: copies only".
forkdir="$home/.local/tensorfold/tensorfold-trozzelle-inkling2-macos-arm64/bin"
mkdir -p "$forkdir"
print -r -- '#!/bin/bash
if [[ "$1" == "serve" && "$2" == "--help" ]]; then echo "[--load-limit-gb GB]"; exit 0; fi
printf "FORK\n%s\n" "$*" > "'"$tmpdir"'/args"
exit 0' > "$forkdir/tensorfold-native"
chmod +x "$forkdir/tensorfold-native"
HOME="$home" INKLING_MODEL="$model" "$serve" >/dev/null 2>&1
[[ "$(<"$tmpdir/args")" == FORK* ]] || { print "FAIL: serve.sh did not prefer the trozzelle fork: $(<"$tmpdir/args")"; exit 1; }

print "PASS: TensorFold serve.sh passes only supported flags, exports INKLING2_LOAD_LIMIT_GB, and prefers the Inkling-2 fork"
exit 0
