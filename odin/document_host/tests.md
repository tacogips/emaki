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

## Test visit: review-blocker repairs (pending verify)

This visit used file tools only; no command was executed here. Results are
pending the separate Riela verify step, whose fresh manifest and
commands.log are authoritative.

Regression probes added/strengthened this visit:

- Published path (`native/render_test.odin`): selection highlights are
  painted through `surface_prepare_published`/`surface_encode_published`
  (owned per-line backgrounds), a warm second prepare returns the same
  stamp with `shaped_lines` unchanged and `warm_reuses >= 1`, and a
  collapsed selection removes the highlight on the published path.
- Pointer (`native/surface_test.odin`): text Shift-click extends from the
  drag anchor; media Shift-click extends to the far marker edge.
- Client (`native/client_test.odin`): `performKeyEquivalent:` consumes
  focused Cmd+C and Cmd+Left, refuses plain keys and unfocused Escape;
  unflipped view-to-screen rect/point conversion round-trips; live
  published `firstRectForCharacterRange:` / `characterIndexForPoint:`
  agree; character index without a stamp is exactly the missing sentinel.
  The Gekko IME mutate-before-notify reproduction is executable here.
- RL width reproduction (`native/surface_test.odin`): a 20pt block in a
  200pt viewport produces a 200pt raw media rect through `RL.layout_block`.
- Rich validation (`host_test.odin`): non-increasing/out-of-range spans,
  non-positive or NaN font sizes, NaN block indent, unordered and
  out-of-range block lines are rejected on bind with the prior source
  intact; valid spans/blocks bind and are exposed.
- Vectors (`vectors_test.odin`): new `window`, `inter` and `stop` oracle
  families (156/8/4) compared against `row_window`,
  `visible_intersection` and `choose_stop` in both modes.
- Allocation (`alloc_test.odin`): the sweep scenario now also faults the
  rich clone and configure/sample/stage/measure/publish ordinals, each
  counted, surfaced as Out_Of_Memory and retried to the same final state.
- Smoke (`native/smoke/main.odin`): published prepare/encode, copy and
  edit rejection through installed Darwin selectors (native callback,
  direct dispatch and synthetic stimulus counts printed separately),
  live first-rect/character-index round trip, and a tracking allocator
  requiring `leaks=0 bad_frees=0`.

Reproduce with the commands under "Reproduce locally" above. Expected
observations for this visit: `deps` compiles the native and example
closures with `odin/document_host/native` required in both;
`native_render` runs all native tests in both modes (including the
published highlight/warm probes and both upstream reproductions) with the
tracked 1x/2x readbacks, settlement replay marker, and ordered
window-smoke evidence; `mutations` includes publication, interaction and
native single-change controls with clean baselines. Any incomplete
manifest (`status: "incomplete"`) is not a pass; report the fresh
`.raven/document-host-*/commands.log` path and exit code from the verify
run.

## Expected observations

- Vim reducer traces include capped counts, argument rejection and pending operator witnesses.
- Publication traces distinguish source replacement from refresh and reject stale versions, resize cycles and obsolete tickets. A lasso with only two vertices cancels.
- Interaction traces compare every Host dispatch against selection, preferred x, capture, copy bytes, denial and redraw. Both builds must reject corrupted initial state, intermediate state, payload and unknown action.
- Native tests compare Gekko and rich layout caret positions and read back provider paint, clipped slots and fallback geometry at both scales. The finite window smoke must drain submitted frames.

A passing unit test or a historical manifest alone cannot establish the current gate result.
