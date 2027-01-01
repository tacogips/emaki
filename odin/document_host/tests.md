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

No completed verification is claimed for this visit. The earlier
103-command run (`.raven/document-host-7x74pjer/commands.log`) is
superseded: its transcript started before the `5c36cea` edits landed, so
`HEAD`'s `check.py`, `example` and `deps` never executed against that
tree (split-brain log, review.md finding 1). This visit used file
reading/editing tools only; no verification command was executed here.
Results are pending the separate Riela verify step, whose fresh manifest
and commands.log are authoritative. An incomplete manifest
(`status: "incomplete"`) is not a pass; report the fresh
`.raven/document-host-*/commands.log` path and final exit code from the
verify run.

Repairs and regressions added in this visit (all inside existing test
procedures; native count stays 16):

- Fractional scroll with visible media (`native/surface_test.odin`):
  scroll 0.5 with two fitted slots keeps raw/clip agreement at the
  snapped base `ceil(top - scroll)`, the DV media box equals the snapped
  box, and GPU readback shows both provider bands. The following
  scroll-only prepare (scroll 1) must take the warm fast path:
  `fast_reuses` grows while `shaped_lines`/`lines_compared` stay put.
- Bidi selection intervals (`native/surface_test.odin`): glyphs spaced
  apart yield separate selection rects; touching glyphs merge into one.
- Overlay preflight (`native/render_test.odin`): Hop activation uploads
  label sprites during preflight and renders; an active lasso stroke
  paints its polyline on the published path and Escape clears it.
- Streaming dot (`native/render_test.odin`): preflight produces one
  draw while the entry streams (GPU ink at the right edge), and zero
  draws after `stream_finish_by_id` + refresh.
- Panel limit (`native/render_test.odin`): 4097 visible bands refuse
  pre-encode with `.Limit` and retire the publication (no stamp, no
  frame).
- `check.py` deps: `vendor/gekko/gputest` and `native/smoke` forbids are
  retained for native/example, example requires rich_layout/rich_paint/
  pasteboard, headless closures are checked against exact directory
  sets, native/example closures against allowlists with exact required
  directories, and direct imports are scanned recursively in replay/,
  native/, example/ and native/smoke/ (test files excluded).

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

This visit used file reading/editing tools only, in the test step. No production `.odin` file was modified and no command was executed here; the separate Riela verify step's fresh manifest and `.raven/document-host-*/commands.log` are authoritative, and an incomplete manifest is not a pass. The earlier exit-0, 103-command run is superseded (split-brain transcript, see the section above).

Added coverage, each inside existing procedures except the one new headless test (headless total +1, counted dynamically by check.py; native total stays 16):

- `counterexample_test.odin` (`geometry_box_and_range_flooring_counterexamples`): exact `visible_intersection` box coordinates, containment and idempotence (vectors previously pinned only the ok flag); `choose_stop` byte tie in reversed order; `lattice_key` at the largest in-limit coordinates in both signs (`2^42-1` and `2^42-0.5`, keys `2^52-1024` / `2^52-512`); `normalize16` collapsing a range wholly inside a surrogate pair to empty at its start and clamping a range past the terminal unit; `units_at` at/after EOF and inside a three-byte scalar (€).
- `native/surface_test.odin` (inside the existing typed-provider test): `overlay_evict` skips a pinned entry in the middle (byte accounting pinned), refuses an entry larger than the whole cache without mutating the cache; `clip_segment` exact cut points on all four edges, a diagonal entering at the corner region, wholly-outside and point segments; `hop_label_text` multibyte suffix, zero-depth and zero-terminator cases.
- `native/client_test.odin`: `redo:` is sent through the adapter alongside `undo:` and leaves text and selection unchanged.
- `proofs/Verified.lean`: `floorPos_nil`, `chooseStop_nil` and `filter_eq_nil_of_all_gt` pin the empty-list and head-fails boundaries that correspond to `floor_prefix`/`choose_stop` in production (axiom audit covers the new names automatically).
- `check.py`: three new single-change native mutants, each with a clean baseline and the predicted vector diagnostic — `fit_no_min_one` (`fh = max(1, i64(q))` → `i64(q)`, "fit mismatch:"), `window_touching_bottom_included` (`y >= clip_bottom` → `y > clip_bottom`, "window mismatch:"), `inter_touching_visible` (`x0 < x1` → `x0 <= x1`, "inter mismatch:"). Each oracle family emits a killing case (fit w=1000,h=1,a=1 gives fh 1; window clips at b=10/25/40 touch band tops; the inter vectors include the edge-touching pair), and each mutant anchor occurs exactly once in geometry.odin (verified by inspection).

Expected observations for this visit: `lean` audits the three new theorems; `mutations` adds 6 commands (clean+mutant per new mutant, 109 total expected if nothing else changes); `odin test` headless runs one more test in both modes; `native_render` still runs 16 tests including the extended provider test. All of these remain pending the verify step.

## Test visit: reducer/Lean/mutant strengthening (pending verify)

This visit used file reading/editing tools only, in the test step. No production `.odin` file was modified and no command was executed here; the separate Riela verify step's fresh manifest and `.raven/document-host-*/commands.log` are authoritative, and an incomplete manifest is not a pass. The earlier exit-0, 103-command run remains superseded (split-brain transcript, see the sections above).

Added coverage, each inside existing test procedures (headless and native totals unchanged, counted dynamically by check.py):

- `vectors_test.odin` (`vim_count_zero_boundary_and_consumption`): the count cap absorbs further `9`/`0` digits; Ctrl clears any pending state and only Ctrl-R is denied (mid-operator included); Pending_G keeps its count, `gg` moves once to Doc_Start, and a Pending_G miss (even an edit key) is Consumed with cleared state; entering Reject_Motion drops the count, digits keep it pending, `0` after digits preserves the whole state, `f` enters Reject_Argument and `g` enters Reject_G with the following motion/digit denied rather than performed; finishing motions (`$`, `G`) ignore a pending count, and unbound vs edit keys consume vs deny with cleared state.
- `counterexample_test.odin`: `fit_slot` at avail == natural width, truncation `fit_slot(3,2,2) = (2,1)` and the zero-quotient clamp `fit_slot(3,1,2) = (2,1)`; `stack_step` landing exactly on `max(i32)` from `max(i32)-5` and one past it; `checked_end(5,0,5) = 5`; fractional single-band `row_window` touching-edge exclusions on both sides; a zero-value and a length-mismatched `Index16` are `Unavailable` from `normalize16` and floor to 0 in `units_at`/`floor_prefix`; double `index16_destroy` and destroying a zero index are no-ops under the tracking allocator (`allocation_map`/`bad_free_array` empty).
- `hop_test.odin` (`hop_labels_rank_and_jump`): pure `hop_depth` boundaries at 26/27 and 676/677 plus `HOP_MAX_TARGETS`, and `hop_label_for` counting at ranks 0, 25, 26, 27 and 675.
- `native/surface_test.odin` (inside the existing typed-provider test): `clip_segment` bottom-edge cut, both-end horizontal and vertical cuts, a reversed segment clipped at its far end, a segment on the pane boundary, and a zero-size pane; `hop_label_text` truncation by a short buffer at ASCII and multibyte boundaries and with an empty buffer.
- `proofs/Verified.lean`: `floorPos_singleton_zero`, `floorPos_pair_middle`, `chooseStop_singleton`, `fitW_no_fit`, `checkedEnd_zero_length` and `capCount_absorbs_at_cap` (the axiom audit in check.py covers the new names automatically).
- `check.py`: four new single-change native mutants, each with a clean baseline and the predicted vector diagnostic — `checked_end_boundary_strict` (`length > limit - start` → `>=`, "checked mismatch:"), `fit_upscale_allowed` (`min(w, avail)` → `avail`, "fit mismatch:"), `window_touching_top_included` (`bottom > clip_top` → `>=`, "window mismatch:"), `stop_byte_tie_inverted` (`s.byte < b.byte` → `>`, "stop mismatch:"). Each anchor occurs exactly once in its production file (verified by inspection: `ranges.odin` checked_end, `geometry.odin` `fit_slot` `fw` line, row_window first search, and `stop_less` byte comparison), and each oracle family emits a killing case (checked `(0,0,0)`; fit `w=1,h=1,avail=20,fit` upscales; window clip top 10 touches the first band bottom; stop case 0 ties on distance between bytes 20 and 15).

Expected observations for this visit: `lean` audits the six new theorems; `mutations` adds 8 commands (clean+mutant per new mutant, `-o:none` only, total as reported by the fresh manifest); `odin test` headless runs the same test count with the extended procedures in both modes; `native_render` still runs 16 tests including the extended provider test. All of these remain pending the verify step.

## Repair visit: warm-path ticket/scale/selection and O(N) publish scans (pending verify)

This visit used file reading/editing tools only; no command was executed here. The separate Riela verify step's fresh `.raven/document-host-*/commands.log` and final exit code are authoritative; nothing below is claimed as run.

- `native/surface_test.odin` (inside the existing typed-provider test): after `host.search`, `host.invalidate` and `host.invalidate_rows` each retire the Host index, `surface_prepare_published` returns `Error.None` via the cold fallback (previously `.Layout` from the warm fast path). A scale-only 1x->2x resize retires the old stamp immediately (`host.frame(old) == false`), the new stamp's revision advances, `shaped_lines` is unchanged, and the 2x readback shows the media band. Glyphless whitespace selection (glyphs forced nil, selecting space+tab) emits positive-width selection rects. A real shaped mixed RTL/LTR row (`"abc אבג def"`, selecting bytes 0..8) emits at least two disjoint selection rects.
- `native/surface_test.odin`: new test `warm_prepare_large_tail_zero_work` (native total 16 -> 17, counted dynamically by check.py): a 600-line document shapes cold, then scroll-only and selection-only republishes take the warm fast path with `lines_compared`/`shaped_lines` deltas of exactly zero, independent of the offscreen tail.
- Production repairs behind those probes: warm prepare is gated on `host.row_ticket == layout.ticket` (and declines with `handled=false` when `media_slots` reports no active layout), owned media lists swap in only after publish succeeds, `surface_resize` calls `host.configure` on a scale change, whitespace selection uses bracketing-stop intervals, and `publish`/`surface_prepare_warm` binary-search visible rows/slots with elements cached sorted once per (epoch, version) instead of O(N)/O(M) copies and scans.

Expected observations: `native_render` runs 17 native tests in both modes (the new large-tail test needs no GPU); headless totals unchanged; all results pending the verify step.

## Test visit: independent strengthening of the four review repairs (pending verify)

This visit used file reading/editing tools only, in the test step. No production `.odin` file was modified and no command was executed here; the separate Riela verify step's fresh `.raven/document-host-*/commands.log` and final exit code are authoritative, and an incomplete manifest is not a pass. The earlier exit-0, 103-command run remains superseded (split-brain transcript, see the sections above).

Coverage added or strengthened, each inside existing test procedures except the one new headless test (headless total +1, counted dynamically by check.py; native total stays 17):

- `counterexample_test.odin` (new `publication_window_rows_counterexamples`): the `row_window_rows`/`slot_window_rows` binary searches that replaced the O(N) Band copies are compared against a brute-force linear window over a touching-edge clip grid (600 stored rows; slot clips at four scrolls including fractional 0.5/9.5, recomputing `ceil(y-scroll)+scroll` snapped bands independently), plus exact empty/NaN/inverted-clip and both-edges-touching cases. `check.py` gains two single-change mutants killed by its diagnostics — `row_window_rows_touching_top` (`rows[mid].y + rows[mid].h > clip_top` → `>=`, "row window mismatch:") and `slot_window_rows_touching_bottom` (`snapped_slot_doc(...) >= clip_bottom` → `>`, "slot window mismatch:") — each anchor verified to occur exactly once in `publication.odin` by inspection, each with a clean baseline.
- `proofs/Verified.lean`: `windowSpec_no_bands` (empty stack admits no window), `windowSpec_length_le` (admitted window never exceeds the installed band count), and `window_clamp_bounds` (the `max(lo, first)` clamp arithmetic behind the production cut indices); the axiom audit in check.py covers the new names automatically.
- `native/surface_test.odin` (inside the existing typed-provider test):
  - Search/invalidate: each of `host.search`, `host.invalidate` and `host.invalidate_rows` followed by `surface_prepare_published` now also asserts the returned stamp is live (`host.frame`) and `fast_reuses` is unchanged (cold fallback, never the warm `.Layout` failure); an identical `search` (no redraw) leaves `shaped_lines` unchanged with a live stamp.
  - Scale: after the 1x->2x retirement pins, a same-scale resize must not retire the live Host stamp, and scaling back 2x->1x retires immediately, advances the revision again, reshapes nothing, and reads back green at 1x. A width-only resize retires the live stamp immediately via the same configure path and republishes live.
  - Whitespace: the unforced shaped row must paint positive-width rects for bytes 1..3; with glyphs forced nil, space+tab merges to exactly one rect strictly wider than space-only, the whole row is one wider rect, and an empty selection emits none.
  - Bidi: selected rects for bytes 0..8 are asserted positive-width, visual-x ordered, and pairwise disjoint with a real gap; the contiguous "abc" prefix is exactly one merged rect.
- `native/surface_test.odin` (`warm_prepare_large_tail_zero_work`): exact `visible_slot_window` cut indices at integral/fractional scroll, touching snapped edges, and empty/zero-height/above/below windows; eight alternating scroll/selection warm republishes over the 600-line tail must each advance `fast_reuses` with `shaped_lines`/`lines_compared` pinned at the cold baseline (leaks in the retired per-republish lists surface under the tracked allocator).

Expected observations for this visit: `lean` audits the three new theorems; `mutations` adds 4 commands (clean+mutant per new publication-window mutant); `odin test` headless runs one more test in both modes; `native_render` still runs 17 tests in both modes including the strengthened provider and large-tail tests. All of these remain pending the verify step.

## Test visit: Lean lint repair, boundary theorems, leak/corner probes and window/count mutants (pending verify)

This visit used file reading/editing tools only, in the test step. No production `.odin` file was modified and no command was executed here; the separate Riela verify step's fresh `.raven/document-host-*/commands.log` and final exit code are authoritative, and an incomplete manifest is not a pass. The earlier exit-0 runs remain superseded (split-brain transcript, see the sections above).

The one failure already visible before this visit is repaired: `.raven/document-host-workflow.log` shows `raven lean prove` exiting 1 on an unused-variable lint at `proofs/Verified.lean:187` (`window_clamp_bounds` hypothesis `hlo`, never referenced). The binder is renamed `_hlo`; the statement is unchanged and the axiom audit still covers the name automatically.

Added coverage, each inside existing test procedures (headless and native totals unchanged, counted dynamically by check.py):

- `proofs/Verified.lean`: six boundary theorems beside their production twins — `capCount_below_cap` (plain shift-and-add below the cap), `checkedOk_zero_length`, `fitW_fit_self`, `floorPos_pair_last`, `admission_zero_serial_rejected` (the zero-serial exclusion in `admission_sound`), and `stackOk_zero_height_rejected`.
- `counterexample_test.odin`: `checked_end(0,0,0)=0`, `checked_end(5,5,10)=10`, and `checked_end(5,6,10)` rejected (limit ends from inside the range); the exact negative-coordinate intersection `Box{-5,-10,0,0}`; primary-before-secondary stop tie in forward order; `lattice_key(±1)=±1024`; and both allocation ordinals of the empty `index16_build("")` faulted under the tracking allocator (zero index, ordinal hit, `allocation_map`/`bad_free_array` empty — the empty index allocates the same two sentinel arrays).
- `check.py`: three new single-change mutants, each with a clean baseline and the predicted diagnostic — `row_window_rows_touching_bottom` (`rows[mid].y >= clip_bottom` → `>` at `publication.odin:272`, "row window mismatch:"), `slot_window_rows_touching_top` (`snapped_slot_doc(...) + slots[mid].h > clip_top` → `>=` at `publication.odin:300`, "slot window mismatch:"), and `count_plus_one` (`min(st.count * 10 + u32(key - '0'), COUNT_MAX)` → `+ 1` at `vim.odin:95`, "count mismatch:"). Each anchor occurs exactly once in its production file; the killing cases are the grid clip (0,10) for rows, the scroll-0 clip top 10 for slots, and the count vector c=0,d=1 from the existing counterexample/grid/oracle inventories.

Expected observations for this visit: `lean` proves and audits six more theorems (the exact audited count is the fresh log's `lean: <n> theorems audited` line); `mutations` adds 6 commands (clean+mutant per new mutant); `odin test` headless runs the same test count with the extended procedures in both modes; `native_render` still runs 17 tests in both modes. All of these remain pending the verify step.


## Pipe tables and editor geometry

`cells_test.odin` checks a short cell beside a tall one, navigation, home and end, and atomic rejection of invalid cells. `native/grid_test.odin` covers pipe and Djot publication, Japanese wrapping, selection and Find.
