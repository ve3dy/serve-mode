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
}

got=$(heavy_jobs | cut -f1 | tr '\n' ' ')
want='5 7 8 '
print -r -- "heavy_jobs pids: $got"
heavy_jobs | sed 's/^/  /'
[[ $got == $want ]] && { print "PASS: app-bundle processes skipped, script jobs listed"; exit 0; }
print "FAIL: want $want"; exit 1
