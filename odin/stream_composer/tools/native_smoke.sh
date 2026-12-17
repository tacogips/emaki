#!/bin/sh
# Run from a logged-in macOS desktop. Launch Services grants the application
# a real key window. The probe only delivers events to its own editor view.
set -eu
cd "$(dirname "$0")/../../.."
root=$(python3 -B scripts/odin_paths.py)
scratch=$(mktemp -d "$root/run.XXXXXXXX" 2>/dev/null || mktemp -d ".raven/run.XXXXXXXX")
export TMPDIR="$scratch" TMP="$scratch" TEMP="$scratch"
trap 'rm -rf "$scratch"' EXIT
if [ "$#" -ne 1 ] || [ ! -d "$1" ] || [ -n "$(ls -A "$1")" ]; then
    echo 'expected a fresh empty stage directory' >&2
    exit 1
fi
d=$1
mise exec -- odin build odin/stream_composer/example -vet -collection:emaki=odin -debug -out:"$d/app"
for mode in vim code rich;do
bundle="$d/Stream Composer $mode.app"
mkdir -p "$bundle/Contents/MacOS"
cp "$d/app" "$bundle/Contents/MacOS/Composer"
cat > "$bundle/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Composer</string>
<key>CFBundleName</key><string>Stream Composer</string>
<key>CFBundleIdentifier</key><string>dev.emaki.composer.smoke.$mode</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
EOF
open -n -W --stdout "$d/$mode.out" --stderr "$d/$mode.err" --env MTL_DEBUG_LAYER=1 "$bundle" --args "$mode"
cat "$d/$mode.out"
cat "$d/$mode.err" >&2
awk -f odin/stream_composer/tools/native_stderr.awk "$d/$mode.err" || exit 1
[ "$(grep -Fxc "NATIVE_OK $mode" "$d/$mode.out" || true)" -eq 1 ] || exit 1
done
