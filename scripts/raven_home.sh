#!/bin/sh
# Resolve from the checkout root, including before the first Raven build.
set -eu
if [ -x .raven/raven ]; then
    output=$(.raven/raven home)
else
    python3 -B cli/build_paths.py
    output=$(python3 -B cli/build_paths.py --print-home)
fi
case "$output" in
    /*) test -d "$output" ;;
    *) echo 'Raven did not return an absolute build directory' >&2; exit 1 ;;
esac
printf '%s\n' "$output"
