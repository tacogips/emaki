#!/bin/sh
set -eu
base=6937479572a8e8fa83aecd514469fa73a44d409d
raven_home=$(sh scripts/raven_home.sh)
out=$(mktemp -d "$raven_home/highlight-oracle.XXXXXX")
src=crates/emaki-core/src
git -C "$(git rev-parse --show-toplevel)" archive "$base" "$src/doc.rs" "$src/highlight.rs" "$src/highlight" test/fixtures/languages/rust.rs >"$out/baseline.tar"
tar -xf "$out/baseline.tar" -C "$out"
cp tests/highlight_oracle/reference.rs "$out/$src/reference.rs"
mise x rust@1.100.1 -- rustc --edition=2024 "$out/$src/reference.rs" -o "$out/reference"
for ext in json JSONC rs md markdown mdown ts tsx js jsx mjs cjs txt; do
    cp tests/highlight_oracle/mixed.txt "$out/sample.$ext"
done
# Distinct basename for mixed-case extension on case-insensitive APFS.
awk '{printf "%s\r\n", $0}' tests/highlight_oracle/mixed.txt >"$out/crlf.Rs"
set -- "$out/crlf.Rs" "$out"/sample.* "$out/$src/highlight.rs" "$out/$src"/highlight/*.rs "$out/test/fixtures/languages/rust.rs"
"$out/reference" "$@" >"$out/expected"
test "$#" -eq 20
test "$(wc -l < "$out/expected")" -gt 1500
odin build tests/highlight_oracle -vet -out:"$out/actual"
"$out/actual" "$@" >"$out/observed"
diff -u "$out/expected" "$out/observed"
echo "Matched $(awk 'END {print NR}' "$out/expected") Rust token rows from $# files and offscreen edits."
