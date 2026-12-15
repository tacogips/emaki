#!/bin/sh
set -eu
mkdir -p .raven
d=$(mktemp -d "$PWD/.raven/layout-parity.XXXXXXXX")
sh tests/strip_layout_oracle/reference.sh "$d"
for mode in none speed; do
  odin build tests/strip_layout_oracle -vet -o:"$mode" -out:"$d/check"
  "$d/check" "$d/expected"
done
for kind in view stack spring; do
  awk -v kind="$kind" '$1 == kind && !changed {$NF+=1; changed=1} {print} END {if (!changed) exit 1}' "$d/expected" >"$d/changed"
  if "$d/check" "$d/changed" >"$d/rejection" 2>&1; then
    echo "Accepted a corrupted $kind result" >&2
    exit 1
  fi
  grep -Fq "row $kind " "$d/rejection"
done
