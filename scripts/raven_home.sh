#!/bin/sh
# Resolve from the checkout root, including before the first Raven build.
set -eu
if [ -x .raven/raven ]; then
    output=$(.raven/raven home)
else
    # macOS may resolve python3 to Apple's older interpreter even when
    # mise has installed the project Python. Reading Raven TOML needs 3.11+.
    if [ -f mise.toml ] && command -v mise >/dev/null 2>&1; then
        set -- mise exec -- python
    else
        set -- python3
    fi
    "$@" -B vendor/raven/cli/build_paths.py --project .
    output=$("$@" -B vendor/raven/cli/build_paths.py --project . --print-home)
fi
case "$output" in
    /*) test -d "$output" ;;
    *) echo 'Raven did not return an absolute build directory' >&2; exit 1 ;;
esac
printf '%s\n' "$output"
