#!/bin/sh
# Run from the Emaki checkout. An optional path selects the candidate Gekko.
set -eu
candidate=${1:-vendor/gekko}
mkdir -p .raven
work=$(mktemp -d "$PWD/.raven/sprite-compare.XXXXXX")
mkdir -p "$work/odin" "$work/vendor/gekko/original"
cp -R odin/editor odin/document odin/heightmap odin/metalview "$work/odin/"
cp -R "$candidate"/metal "$candidate"/ui "$candidate"/bridge "$candidate"/text "$work/vendor/gekko/"
base=1aec62e6dd0bd95700ab3f0faa18fe5d4097d5c9
for src in index.odin line.odin raster.odin painter.odin composite.odin sprite.metal
do
    git -C vendor/gekko show "$base:text/$src" > "$work/input"
    sed 's/^package gekko_text$/package baseline_text/' "$work/input" > "$work/vendor/gekko/original/$src"
done
cp tests/metal_bench/paired.odin.in "$work/odin/metalview/paired_test.odin"
cd "$work"
odin test odin/metalview -vet -o:speed -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=metalview.paired_editor_bench -out:compare
