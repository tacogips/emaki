#!/bin/sh
set -eu
lean_bin=$(mise which lean)
out=.raven/history-oracle
mkdir -p "$out/Emaki"
odin build tests/history_oracle -out:"$out/rows"
"$out/rows" > "$out/actual"
test "$(wc -l < "$out/actual")" -eq 220
cut -d' ' -f1-13 "$out/actual" > "$out/inputs"
cut -d' ' -f14- "$out/actual" > "$out/outputs"
"$lean_bin" --root=odin/document/proofs -o "$out/Emaki/Doc.olean" odin/document/proofs/Emaki/Doc.lean
LEAN_PATH="$out" "$lean_bin" --root=odin/document/proofs -o "$out/Emaki/History.olean" odin/document/proofs/Emaki/History.lean
LEAN_PATH="$out" "$lean_bin" --run tests/history_oracle/Oracle.lean < "$out/inputs" > "$out/expected"
diff -u "$out/expected" "$out/outputs"
echo "All 220 history rows agree with Lean"
