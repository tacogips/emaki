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

## Test visit: review-finding repairs (pending verify)

Last completed verify run: exit 0, 103 commands, `status: "complete"`, log `.raven/document-host-7x74pjer/commands.log` (see review.md). It was rejected on review findings; this visit repairs them. This visit used file reading/editing tools only; no verification command was executed here. Results are pending the separate Riela verify step, whose fresh manifest and commands.log are authoritative. An incomplete manifest (`status: "incomplete"`) is not a pass; report the fresh `.raven/document-host-*/commands.log` path and final exit code from the verify run.

Repairs in this visit (inside existing test procedures; native count stays 16):

- Warm-frame reuse now also keys on source version and model generation, so search/replacement changes that leave epoch/selection untouched cannot reuse a stale stamp.
- `native/client_test.odin`: exact live character index (screen point must invert to the published panel hit), flipped-view rect/point round trip, Shift+Cmd+Left selection extension, Ctrl+R denied redo, and unknown Cmd+Q forwarded to a counting next responder exactly once via `keyDown:`.
- `alloc_test.odin`: the every-ordinal sweep now also faults lasso start/move/release with the same retry-and-preserve contract.
- `native/surface_test.odin`: every recoverable `rich_layout` build allocation ordinal is faulted in turn; each must be requested and the same workspace/plan must rebuild cleanly afterwards.
- `proofs/Verified.lean`: `floorPos_take_eq_filter`/`floorPos_take_spec`/`floorPos_roundtrip_take` prove the greatest-prefix characterization and boundary round-trips.

New headless probes (`counterexample_test.odin`, 6 tests; `check.py` counts top-level tests dynamically, so the headless total rises by 6):

- Lattice/stops: NaN, +/-Inf and the exact lattice limit `2^42` are rejected by `lattice_key`; `-0.0` keys to 0. `choose_stop` rejects an empty list, non-finite probes, and a non-finite stop in last position; distance/byte/secondary/ordinal tie-breaking is checked in both orders.
- Fit/stack saturation: every zero/negative `fit_slot` argument is rejected; `fit_slot(max, max, 1, true) = (1, 1)` and `fit_slot(3, max, 1, true)` height `max/3` hold through the i128 intermediate; no-fit ignores available width. `stack_step` accepts exactly up to `max(i32)` and rejects one past it, a negative total, and non-positive steps.
- Admission/checked ends: a zero serial never admits even when candidate, current and latest serials all agree; flipping any single `Identity` field rejects; `checked_end` holds at `max(u64)` with length 0, rejects wrap and start-past-limit.
- Windows/intersections: `row_window` returns nothing for empty bands, NaN/inverted clips, and clips wholly above/below; touching band edges are excluded on both sides. Inverted and point boxes never intersect visibly.
- UTF-16 index: invalid UTF-8 is rejected; the empty index floors every request to 0; a surrogate-pair interior (unit 1 of "😀x") floors to the scalar start and normalizes to the whole pair; a combining acute is its own scalar boundary; `NS_NOT_FOUND` is `Invalid_Data` and an overflowing range is `Overflow`.
- Index allocation leak: failing the first and then the second `index16_build` allocation each surface `Out_Of_Memory` with the ordinal hit, a zero index, and `allocation_map`/`bad_free_array` both empty under a tracking allocator; the unfaulted build/destroy pair is leak-clean. This reuses the alloc sweep's `Faulty` allocator.

Strengthened native probes (`native/surface_test.odin`, inside the existing typed-provider test; the native test count stays 16):

- `provider_action_for` now covers all four concrete kinds: each proc dispatches only its own kind, a different kind's proc does not cover it, nil procs fall back to `Placeholder`, and an element with no media is `Failed` even with every proc set.
- Emit guards fail closed before any GPU call: nil request/renderer/encoder returns false from `emit_block_quad`; zero-width/zero-height bounds are no-op successes; `emit_placeholder` without an encoder fails; an unselected outline is a no-op while a selected outline without an encoder fails.
- Direct `surface_media_draw` video dispatch (extending the `rp.Media_Draw` regression probes for the fixed `deps` blocker): the selected video element (id 4, marker bytes 5..8) calls the typed video proc exactly once with the embedded `Media_Request` copied and selection reported, then fails closed at the selected outline with no encoder; with no video proc it takes the placeholder fallback (fallback counter +1, video proc not called) and also fails closed.

Previously added probes remain in tree and are re-run by the same verify step: published-path highlight/warm-frame and collapsed-selection checks (`native/render_test.odin`), text/media Shift-click extension (`native/surface_test.odin`), client key/coordinate/IME checks (`native/client_test.odin`), the RL width reproduction, rich span/block validation (`host_test.odin`), the `window`/`inter`/`stop` oracle families (`vectors_test.odin`), rich/publication ordinals in the allocation sweep, and the smoke's published path, selector routing and `leaks=0 bad_frees=0` tracking.

Expected observations for this visit: `odin test` headless runs the previous tests plus the 6 new counterexamples in both modes with `-vet` and tracked memory and the unchanged vector counts; `allocation` still sweeps every ordinal of its scenario; `native_render` runs all 16 native tests in both modes including the extended provider test, with the tracked 1x/2x readbacks, settlement replay marker, and ordered window-smoke evidence; `deps` compiles the native closure containing the fixed `surface_media_draw` signature.

## Expected observations

- Vim reducer traces include capped counts, argument rejection and pending operator witnesses.
- Publication traces distinguish source replacement from refresh and reject stale versions, resize cycles and obsolete tickets. A lasso with only two vertices cancels.
- Interaction traces compare every Host dispatch against selection, preferred x, capture, copy bytes, denial and redraw. Both builds must reject corrupted initial state, intermediate state, payload and unknown action.
- Native tests compare Gekko and rich layout caret positions and read back provider paint, clipped slots and fallback geometry at both scales. The finite window smoke must drain submitted frames.

A passing unit test or a historical manifest alone cannot establish the current gate result.

## Test visit: gate/proof/counterexample strengthening (pending verify)

This visit used file reading/editing tools only, in the test step. No production `.odin` file was modified and no command was executed here; the separate Riela verify step's fresh manifest and `.raven/document-host-*/commands.log` are authoritative, and an incomplete manifest is not a pass. Last completed verify run remains the exit-0, 103-command run recorded in review.md above.

Added coverage, each inside existing procedures except the one new headless test (headless total +1, counted dynamically by check.py; native total stays 16):

- `counterexample_test.odin` (`geometry_box_and_range_flooring_counterexamples`): exact `visible_intersection` box coordinates, containment and idempotence (vectors previously pinned only the ok flag); `choose_stop` byte tie in reversed order; `lattice_key` at the largest in-limit coordinates in both signs (`2^42-1` and `2^42-0.5`, keys `2^52-1024` / `2^52-512`); `normalize16` collapsing a range wholly inside a surrogate pair to empty at its start and clamping a range past the terminal unit; `units_at` at/after EOF and inside a three-byte scalar (€).
- `native/surface_test.odin` (inside the existing typed-provider test): `overlay_evict` skips a pinned entry in the middle (byte accounting pinned), refuses an entry larger than the whole cache without mutating the cache; `clip_segment` exact cut points on all four edges, a diagonal entering at the corner region, wholly-outside and point segments; `hop_label_text` multibyte suffix, zero-depth and zero-terminator cases.
- `native/client_test.odin`: `redo:` is sent through the adapter alongside `undo:` and leaves text and selection unchanged.
- `proofs/Verified.lean`: `floorPos_nil`, `chooseStop_nil` and `filter_eq_nil_of_all_gt` pin the empty-list and head-fails boundaries that correspond to `floor_prefix`/`choose_stop` in production (axiom audit covers the new names automatically).
- `check.py`: three new single-change native mutants, each with a clean baseline and the predicted vector diagnostic — `fit_no_min_one` (`fh = max(1, i64(q))` → `i64(q)`, "fit mismatch:"), `window_touching_bottom_included` (`y >= clip_bottom` → `y > clip_bottom`, "window mismatch:"), `inter_touching_visible` (`x0 < x1` → `x0 <= x1`, "inter mismatch:"). Each oracle family emits a killing case (fit w=1000,h=1,a=1 gives fh 1; window clips at b=10/25/40 touch band tops; the inter vectors include the edge-touching pair), and each mutant anchor occurs exactly once in geometry.odin (verified by inspection).

Expected observations for this visit: `lean` audits the three new theorems; `mutations` adds 6 commands (clean+mutant per new mutant, 109 total expected if nothing else changes); `odin test` headless runs one more test in both modes; `native_render` still runs 16 tests including the extended provider test. All of these remain pending the verify step.
