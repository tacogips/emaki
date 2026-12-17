# Document host verification

The Riela command node runs verification in the active checkout. Implementation and test authors edit files only. A sandbox that cannot write build outputs should leave verification to the command node. Keep one current summary here. Historical retry logs are available in Git at 3b12fd0.

## Reproduce locally

Run from the Emaki root in a macOS login session with Metal and AppKit access.

```sh
set -eu
root=$(python3 -B scripts/odin_paths.py)
run=$(mktemp -d "$root/run.XXXXXXXX")
trap 'rm -rf -- "$run"' EXIT
export TMPDIR="$run" TMP="$run" TEMP="$run"
mise run build:port-raven
output=$(.raven/raven home)
mise exec -- python -B odin/document_host/test_gate.py
mise exec -- python -B -m unittest discover -s .riela/workflows/document-host -p test_evidence.py
mise exec -- python -B odin/document_host/check.py
mise run test
```

Each gate invocation prints its own output directory under the active Raven home. Inspect its final manifest and the corresponding commands.log. The repository suite runs separately.

## Expected observations

- Vim reducer traces include capped counts, argument rejection and pending operator witnesses.
- Publication traces distinguish source replacement from refresh and reject stale versions, resize cycles and obsolete tickets. A lasso with only two vertices cancels.
- Interaction traces compare every Host dispatch against selection, preferred x, capture, copy bytes, denial and redraw. Both builds must reject corrupted initial state, intermediate state, payload and unknown action.
- Native tests compare Gekko and rich layout caret positions and read back provider paint, clipped slots and fallback geometry at both scales. The finite window smoke must drain submitted frames.

A passing unit test or a historical manifest alone cannot establish the current gate result.
