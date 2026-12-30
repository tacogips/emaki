#!/bin/sh
set -eu
raven_output=$(bin/raven home --create)
lean_bin=$(mise which lean)
out="$raven_output/history-oracle"
mkdir -p "$out/Emaki"
odin build tests/history_oracle -out:"$out/rows"
"$out/rows" > "$out/actual"
# 220 generated rows, then the nine saturation rows (tab-separated inputs and outputs).
test "$(wc -l < "$out/actual")" -eq 229
test "$(grep -c '^cached ' "$out/actual")" -eq 9
head -n 220 "$out/actual" | cut -d' ' -f1-13 > "$out/inputs"
head -n 220 "$out/actual" | cut -d' ' -f14- > "$out/outputs"
tail -n 9 "$out/actual" | cut -f1 >> "$out/inputs"
tail -n 9 "$out/actual" | cut -f2 >> "$out/outputs"
"$lean_bin" --root=odin/document/proofs -o "$out/Emaki/Doc.olean" odin/document/proofs/Emaki/Doc.lean
LEAN_PATH="$out" "$lean_bin" --root=odin/document/proofs -o "$out/Emaki/History.olean" odin/document/proofs/Emaki/History.lean
LEAN_PATH="$out" "$lean_bin" --run tests/history_oracle/Oracle.lean < "$out/inputs" > "$out/expected"
diff -u "$out/expected" "$out/outputs"
echo "All 220 history rows and 9 saturation rows agree with Lean"
