#!/bin/sh
set -eu
lean_bin=$(mise which lean)
out=.raven/heightmap-oracle
mkdir -p "$out/odin/heightmap/proofs"
odin build tests/heightmap_oracle -out:"$out/rows"
"$out/rows" > "$out/actual"
test "$(wc -l < "$out/actual")" -eq 220
cut -d' ' -f1-10 "$out/actual" > "$out/inputs"
cut -d' ' -f11- "$out/actual" > "$out/outputs"
"$lean_bin" -o "$out/odin/heightmap/proofs/Heightmap.olean" odin/heightmap/proofs/Heightmap.lean
LEAN_PATH="$out" "$lean_bin" --run tests/heightmap_oracle/Oracle.lean < "$out/inputs" > "$out/expected"
diff -u "$out/expected" "$out/outputs"
echo "All 220 heightmap rows agree with Lean"
