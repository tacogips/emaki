#!/bin/sh
set -eu
d=$1
base=6937479572a8e8fa83aecd514469fa73a44d409d
root=crates/emaki-core/src
view=crates/emaki-gpui/src/kit/carousel_strip
git -C "$(git rev-parse --show-toplevel)" archive "$base" "$root/strip.rs" "$root/strip" >"$d/core.tar"
tar xf "$d/core.tar" -C "$d" --strip-components=3
for name in spring stack tiers overview; do
  git show "$base:$view/$name.rs" >"$d/$name.rs"
done
cp tests/strip_layout_oracle/reference.rs "$d"
mise x rust@1.100.1 -- rustc --edition=2024 -A dead_code "$d/reference.rs" -o "$d/reference"
"$d/reference" >"$d/expected"
test "$(wc -l <"$d/expected")" -eq 4096
