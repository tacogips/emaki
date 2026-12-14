#!/bin/sh
set -eu
work=$1
base=6937479572a8e8fa83aecd514469fa73a44d409d
git show "$base:crates/emaki-core/src/lasso.rs" > "$work/lasso.rs"
cp tests/lasso_oracle/reference.rs "$work/"
mise x rust@1.100.1 -- rustc --edition=2024 -Adead_code "$work/reference.rs" -o "$work/reference"
(cd "$work" && ./reference)
