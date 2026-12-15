#!/bin/sh
set -eu
work=$1
base=6937479572a8e8fa83aecd514469fa73a44d409d
src=crates/emaki-gpui/src/kit/carousel_strip
mkdir -p "$work/gesture"
git show "$base:$src.rs" >"$work/strip.rs"
sed -n '50,73p' "$work/strip.rs" >"$work/types.rs"
git show "$base:$src/gesture/machine.rs" >"$work/gesture/machine.rs"
git show "$base:$src/gesture/placement.rs" >"$work/gesture/placement.rs"
git show "$base:$src/stack.rs" >"$work/stack.rs"
cp tests/gesture_oracle/reference.rs "$work/"
mise x rust@1.100.1 -- rustc --edition=2024 -A dead_code "$work/reference.rs" -o "$work/reference"
"$work/reference" >"$work/cases"
"$work/reference" placement >"$work/placement"
