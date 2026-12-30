#!/bin/sh
set -eu
raven_output=$(bin/raven home --create)
lean_bin=$(mise which lean)
out="$raven_output/document-oracle"
mkdir -p "$out/Emaki"
odin build tests/document_oracle -out:"$out/rows"
"$out/rows" > "$out/actual"
test "$(wc -l < "$out/actual")" -eq 300
cut -d' ' -f1-4 "$out/actual" > "$out/inputs"
cut -d' ' -f5- "$out/actual" > "$out/outputs"
"$lean_bin" --root=odin/document/proofs -o "$out/Emaki/Doc.olean" odin/document/proofs/Emaki/Doc.lean
LEAN_PATH="$out" "$lean_bin" --run tests/document_oracle/Oracle.lean < "$out/inputs" > "$out/expected"
diff -u "$out/expected" "$out/outputs"
echo "All 300 document rows agree with Lean"
