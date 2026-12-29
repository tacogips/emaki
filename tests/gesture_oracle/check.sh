#!/bin/sh
set -eu
raven_home=$(sh scripts/raven_home.sh)
d=$(mktemp -d "$raven_home/gesture-parity.XXXXXXXX")
trap 'rm -rf -- "$d"' EXIT
python3 -B tests/recorded.py tests/gesture_oracle/recorded "$d"
modes=$(python3 -B scripts/check_modes.py)
for mode in $modes; do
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
python3 -B tests/recorded.py --reject "$d/placement" '\A(?:-?\d+ ){6}(\d)' 'Unexpected movement or click validity' -- "$d/check" "$d/cases" "$d/placement"
