#!/bin/sh
set -eu
raven_output=$(bin/raven home --create)
lean_bin=$(mise which lean)
out="$raven_output/heightmap-oracle"
mkdir -p "$out/odin/heightmap/proofs"
odin build tests/heightmap_oracle -out:"$out/rows"
"$out/rows" > "$out/actual"
# A list longer than the runner's storage is refused by name, before anything is indexed or printed.
if "$out/rows" oversized > "$out/oversized" 2> "$out/oversized.err"; then
    echo "an oversized override list was accepted" >&2
    exit 1
fi
grep -q '^list of 6 overrides exceeds the storage of 5$' "$out/oversized.err"
test ! -s "$out/oversized"
# 220 generated single-override rows, then four lists of overrides (tab-separated).
test "$(wc -l < "$out/actual")" -eq 224
test "$(grep -c '^list ' "$out/actual")" -eq 4
head -n 220 "$out/actual" | cut -d' ' -f1-10 > "$out/inputs"
head -n 220 "$out/actual" | cut -d' ' -f11- > "$out/outputs"
tail -n 4 "$out/actual" | cut -f1 >> "$out/inputs"
tail -n 4 "$out/actual" | cut -f2 >> "$out/outputs"
"$lean_bin" -o "$out/odin/heightmap/proofs/Heightmap.olean" odin/heightmap/proofs/Heightmap.lean
LEAN_PATH="$out" "$lean_bin" --run tests/heightmap_oracle/Oracle.lean < "$out/inputs" > "$out/expected"
diff -u "$out/expected" "$out/outputs"
# The reviewed witness in the open: starts 0 14 24 31 and total 41.
grep -q "$(printf '^list 10 4 12 0 0 0 14 2 0 0 7\t0 14 24 31 41 ')" "$out/actual"
echo "All 220 heightmap rows and 4 override lists agree with Lean"
