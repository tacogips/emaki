#!/bin/sh
set -eu
mkdir -p .raven
d=$(mktemp -d "$PWD/.raven/gesture-parity.XXXXXXXX")
sh tests/gesture_oracle/reference.sh "$d"
for mode in none speed; do
  odin build tests/gesture_oracle -vet -o:"$mode" -out:"$d/check"
  "$d/check" "$d/cases" "$d/placement"
done
# Only change a predicted camera coordinate. Preserve the input sequence.
awk '$10 == "visual" && !changed { $11 += 1; changed=1 } {print} END {if (!changed) exit 1}' "$d/cases" >"$d/changed"
if "$d/check" "$d/changed" "$d/placement" >"$d/rejection" 2>&1; then
  echo "Gesture comparison accepted a wrong camera coordinate" >&2
  exit 1
fi
grep -Fq 'Odin phase' "$d/rejection"
