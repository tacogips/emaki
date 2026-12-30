#!/bin/sh
set -eu
raven_output=$(bin/raven home --create)
out="$raven_output/mac-offset-oracle"
mkdir -p "$out"
lean_bin=$(mise which lean)
odin build tests/mac_offsets_oracle -vet -out:"$out/rows"
"$out/rows" > "$out/actual"
test "$(wc -l < "$out/actual")" -eq 4732
cut -d' ' -f5- "$out/actual" > "$out/offsets"
"$lean_bin" --root=odin/mac/proofs -o "$out/Offsets.olean" odin/mac/proofs/Offsets.lean
LEAN_PATH="$out" "$lean_bin" --run tests/mac_offsets_oracle/Oracle.lean > "$out/expected"
diff -u "$out/expected" "$out/offsets"
echo "All 4732 native UTF-16 ranges agree with Lean"
