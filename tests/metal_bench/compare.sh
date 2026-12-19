#!/bin/sh
# Run from the Emaki checkout. An optional path selects the candidate Gekko.
set -eu
candidate=$(cd "${1:-vendor/gekko}" && pwd -P)
raven_home=$(sh scripts/raven_home.sh)
work=$(mktemp -d "$raven_home/sprite-compare.XXXXXX")
mkdir -p "$work/odin" "$work/vendor/gekko/original" "$work/tests"
# Stage only the package receiving the extra test. Keep sibling imports
# pointed at the candidate checkout, including transitive dependencies.
cp -R odin/metalview "$work/odin/"
for dir in "$PWD"/odin/* "$candidate"/*; do
    [ -d "$dir" ] || continue
    [ "$dir" != "$candidate/original" ] || continue
    case "$dir" in
        "$PWD"/odin/metalview|"$PWD"/odin/gekko) continue ;;
        "$PWD"/odin/*) parent="$work/odin" ;;
        *) parent="$work/vendor/gekko" ;;
    esac
    ln -s "$dir" "$parent/${dir##*/}"
done
ln -s ../vendor/gekko "$work/odin/gekko"
ln -s "$PWD/tests/render_frame" "$work/tests/render_frame"
base=1aec62e6dd0bd95700ab3f0faa18fe5d4097d5c9
for src in index.odin line.odin raster.odin painter.odin composite.odin sprite.metal
do
    git -C vendor/gekko show "$base:text/$src" > "$work/input"
    sed 's/^package gekko_text$/package baseline_text/' "$work/input" > "$work/vendor/gekko/original/$src"
done
cp tests/metal_bench/paired.odin.in "$work/odin/metalview/paired_test.odin"
cd "$work"
odin test odin/metalview -vet -o:speed -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=metalview.paired_editor_bench -out:compare > paired.log 2>&1 || {
    cat paired.log >&2
    exit 1
}
cat paired.log
# An empty Odin test filter can exit successfully without running the benchmark.
for scale in 1 2; do
    for side in baseline candidate; do
        for count in 60 64 66 126 128 130 260; do
            test "$(grep -c "^${scale}x $side sprites=$count CPU us " paired.log)" -eq 1
        done
    done
done
