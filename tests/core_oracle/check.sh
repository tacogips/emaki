#!/bin/sh
# Compare the seeded format, vim, diff, rich, canvas, hop and decor rows of the
# Rust lean_oracle.rs and its hop_decor module with the Lean interpreter. The
# Odin driver runs in a debug build, plus a speed build in the release check,
# and every output must equal the Lean answers row for row.
set -eu
raven_output=$(bin/raven home --create)
lean_bin=$(mise which lean)
out="$raven_output/core-oracle"
modes=$(python3 -B scripts/check_modes.py debug speed)
rm -rf "$out"
mkdir -p "$out"

# The reviewed proofs are compiled as they are. Oracle.lean imports them.
for proof in format/proofs/Format vim/proofs/Vim diff/proofs/Diff rich/proofs/Rich drawing/proofs/Canvas decor/proofs/Decor; do
  dir=odin/${proof%/*/*}/proofs
  name=${proof##*/}
  "$lean_bin" --root="$dir" -o "$out/$name.olean" "$dir/$name.lean"
done

odin build tests/core_oracle -vet -debug -o:none -out:"$out/rows-debug"
python3 -B scripts/check_modes.py --release-only odin build tests/core_oracle -vet -o:speed -out:"$out/rows-speed"

# Cardinalities of the Rust loops: 2 fixed plus 200 generated texts, then the
# four fixed counts of the other generators.
total=0
for spec in format:202 vim:206 diff:204 rich:204 canvas:240; do
  family=${spec%:*}
  want=${spec#*:}
  for mode in $modes; do
    "$out/rows-$mode" "$family" > "$out/$family-$mode.actual"
    test "$(wc -l < "$out/$family-$mode.actual")" -eq "$want"
  done
  python3 -B scripts/check_modes.py --release-only cmp "$out/$family-debug.actual" "$out/$family-speed.actual"
  cut -f1 "$out/$family-debug.actual" > "$out/$family.inputs"
  LEAN_PATH="$out" "$lean_bin" --run tests/core_oracle/Oracle.lean "$family" \
    < "$out/$family.inputs" > "$out/$family.expected"
  test "$(wc -l < "$out/$family.expected")" -eq "$want"
  for mode in $modes; do
    cut -f2 "$out/$family-$mode.actual" > "$out/$family-$mode.outputs"
    diff -u "$out/$family.expected" "$out/$family-$mode.outputs"
  done
  total=$((total + want))
  echo "$family: $want rows agree with Lean in: $(echo $modes)"
done

# The fixed first rows of the Rust generators pin the order of the stream.
test "$(sed -n 1,2p "$out/format.inputs" | tr '\n' '|')" = "0|5 28450 128512 65532 32 9|"
test "$(sed -n 1p "$out/diff.inputs")" = "0 0 0 0"
test "$(sed -n 1p "$out/rich.inputs")" = "0 0 0 0 0 0 0"
test "$(sed -n 1p "$out/canvas.inputs")" = "0 0 10 10 12 5 0"
test "$(sed -n 1,6p "$out/vim.inputs" | awk '{printf "%s,%s|", $1, $3}')" = "0,0|1,0|2,0|3,0|4,0|5,0|"

# Hop and decor: Lean builds the whole row, input included, without Odin data.
compare() {
  awk -v family="$1" -f tests/core_oracle/compare.awk "$2" "$3"
}
for family in hop decor; do
  LEAN_PATH="$out" "$lean_bin" --run tests/core_oracle/HopDecorOracle.lean "$family" \
    > "$out/$family.expected"
  for mode in $modes; do
    "$out/rows-$mode" "$family" > "$out/$family-$mode.actual"
    compare "$family" "$out/$family.expected" "$out/$family-$mode.actual"
  done
  python3 -B scripts/check_modes.py --release-only cmp "$out/$family-debug.actual" "$out/$family-speed.actual"
  total=$((total + 240))
  echo "$family: 240 rows agree with Lean in: $(echo $modes)"
done

# Negative controls: each fault changes a passing stream and the same
# comparator must reject it for the intended reason.
reject() {
  family=$1
  mutation=$2
  reason=$3
  mutant="$out/$family-$mutation.mutant"
  awk -v mutation="$mutation" -f tests/core_oracle/mutate.awk \
    "$out/$family-debug.actual" > "$mutant"
  if cmp -s "$out/$family-debug.actual" "$mutant"; then
    echo "$family $mutation did not change the fixture" >&2
    exit 1
  fi
  if compare "$family" "$out/$family.expected" "$mutant" > "$mutant.log"; then
    echo "$family $mutation was accepted" >&2
    exit 1
  fi
  grep -Eq "$reason" "$mutant.log"
  echo "$family: $mutation rejected"
}
reject hop swap-as '^family=hop case=0 .*mismatch=input$'
reject hop byte-position '^family=hop case=0 .*mismatch=input$'
reject hop omit '^family=hop rows=239 want=240$'
reject decor byte-endpoint '^family=decor case=.*mismatch=answer$'
reject decor opacity-ceil '^family=decor case=.*mismatch=answer$'
reject decor omit '^family=decor rows=239 want=240$'
echo "All $total seeded rows agree with Lean"
