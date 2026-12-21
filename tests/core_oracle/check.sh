#!/bin/sh
# Compare the seeded format, vim, diff, rich and canvas rows of the Rust
# lean_oracle.rs with the Lean interpreter. The Odin driver runs in a debug and
# a speed build and both outputs must equal the Lean answers row for row.
set -eu
lean_bin=$(mise which lean)
out=.raven/core-oracle
rm -rf "$out"
mkdir -p "$out"

# The reviewed proofs are compiled as they are. Oracle.lean imports them.
for proof in format/proofs/Format vim/proofs/Vim diff/proofs/Diff rich/proofs/Rich drawing/proofs/Canvas; do
  dir=odin/${proof%/*/*}/proofs
  name=${proof##*/}
  "$lean_bin" --root="$dir" -o "$out/$name.olean" "$dir/$name.lean"
done

odin build tests/core_oracle -vet -debug -o:none -out:"$out/rows-debug"
odin build tests/core_oracle -vet -o:speed -out:"$out/rows-speed"

# Cardinalities of the Rust loops: 2 fixed plus 200 generated texts, then the
# four fixed counts of the other generators.
total=0
for spec in format:202 vim:206 diff:204 rich:204 canvas:240; do
  family=${spec%:*}
  want=${spec#*:}
  for mode in debug speed; do
    "$out/rows-$mode" "$family" > "$out/$family-$mode.actual"
    test "$(wc -l < "$out/$family-$mode.actual")" -eq "$want"
  done
  cmp "$out/$family-debug.actual" "$out/$family-speed.actual"
  cut -f1 "$out/$family-debug.actual" > "$out/$family.inputs"
  LEAN_PATH="$out" "$lean_bin" --run tests/core_oracle/Oracle.lean "$family" \
    < "$out/$family.inputs" > "$out/$family.expected"
  test "$(wc -l < "$out/$family.expected")" -eq "$want"
  for mode in debug speed; do
    cut -f2 "$out/$family-$mode.actual" > "$out/$family-$mode.outputs"
    diff -u "$out/$family.expected" "$out/$family-$mode.outputs"
  done
  total=$((total + want))
  echo "$family: $want rows agree with Lean in debug and speed"
done

# The fixed first rows of the Rust generators pin the order of the stream.
test "$(sed -n 1,2p "$out/format.inputs" | tr '\n' '|')" = "0|5 28450 128512 65532 32 9|"
test "$(sed -n 1p "$out/diff.inputs")" = "0 0 0 0"
test "$(sed -n 1p "$out/rich.inputs")" = "0 0 0 0 0 0 0"
test "$(sed -n 1p "$out/canvas.inputs")" = "0 0 10 10 12 5 0"
test "$(sed -n 1,6p "$out/vim.inputs" | awk '{printf "%s,%s|", $1, $3}')" = "0,0|1,0|2,0|3,0|4,0|5,0|"
echo "All $total seeded rows agree with Lean"
