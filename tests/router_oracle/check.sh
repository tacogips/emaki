#!/bin/sh
# Compare Odin with the actual Rust port source, kept off the application build path.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
base=6937479572a8e8fa83aecd514469fa73a44d409d
raven_home=$(sh scripts/raven_home.sh)
out=$(mktemp -d "$raven_home/route-parity.XXXXXX")
git -C "$root" archive "$base" crates/emaki-diagram-core/src >"$out/base.tar"
tar -xf "$out/base.tar" -C "$out"
cp "$root/tests/router_oracle/reference.rs" "$out/main.rs"
cat >"$out/Cargo.toml" <<'TOML'
[package]
name = "emaki-diagram-core"
version = "0.0.0"
edition = "2024"
[workspace]
[dependencies]
serde = { version = "=1.0.230", features = ["derive"] }
serde_json = "=1.0.157"
[lib]
path = "crates/emaki-diagram-core/src/lib.rs"
[[bin]]
name = "reference"
path = "main.rs"
TOML
export CARGO_TARGET_DIR="$raven_home/router-target"
mise x rust@1.100.1 -- cargo build --manifest-path "$out/Cargo.toml" --offline --quiet
if [ "${1:-}" = --points-only ]; then
    exec "$CARGO_TARGET_DIR/debug/reference" --points-only
fi
odin build "$root/tests/router_oracle" -vet -out:"$out/actual"
"$out/actual" >"$out/rows"
"$CARGO_TARGET_DIR/debug/reference" <"$out/rows"
