#!/bin/sh
set -eu
base=6937479572a8e8fa83aecd514469fa73a44d409d
raven_home=$(sh scripts/raven_home.sh)
work=$(mktemp -d "$raven_home/strip-oracle.XXXXXXXX")
src=crates/emaki-core/src
git -C "$(git rev-parse --show-toplevel)" archive "$base" "$src/strip.rs" "$src/strip" >"$work/baseline.tar"
tar xf "$work/baseline.tar" -C "$work"
cp tests/strip_oracle/reference.rs "$work/$src/reference.rs"
mise x rust@1.100.1 -- rustc --edition=2024 "$work/$src/reference.rs" -o "$work/reference"
"$work/reference" >"$work/expected"
test "$(wc -l <"$work/expected")" -eq 4480
modes=$(python3 -B scripts/check_modes.py)
for mode in $modes; do
  odin build tests/strip_oracle -vet -o:"$mode" -out:"$work/strip"
  "$work/strip" >"$work/actual"
  diff -u "$work/expected" "$work/actual"
  echo "Matched 4480 Rust carousel transitions ($mode)"
done
