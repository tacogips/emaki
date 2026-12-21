#!/bin/sh
set -eu
work=$1
base=6937479572a8e8fa83aecd514469fa73a44d409d
for file in doc hop; do
  git show "$base:crates/emaki-core/src/$file.rs" >"$work/$file.rs"
done
cp tests/hop_oracle/reference.rs "$work/"
mise x rust@1.100.1 -- rustc --edition=2024 -Adead_code "$work/reference.rs" -o "$work/reference"
(cd "$work" && ./reference >targets && test "$(wc -l <targets)" -eq 4099 && grep -q '^END [0-9]*$' sessions)
