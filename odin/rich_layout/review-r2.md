# rich_layout round 2: disposition of the Neon review

`review.md` is kept unchanged. This file records each of its ten findings, what
was done, and the check that pins it. **Nothing here was compiled or run in the
implementing session** (every `odin`, `mise`, `python` and Lean invocation
needed an approval that was unavailable); "Test" names the test that should
fail before and pass after, and "Unverified" what could still break. New
findings of a later review round are appended below the table.

Findings 1 and 6 were re-checked against the current tree first: forced
embedding direction was already gone from `native_segment_begin` and
`CF_Range :: CF.Range` was already in place, so neither is part of this change.

| # | Finding | Status | Change | Test |
|---|---|---|---|---|
| 1 | Bidi boxes, backgrounds, IME glyphs, RTL alignment, RTL justification | Fixed; justification by **contract amendment** | Per-CTRun extents: `Row_Run`, `run_extent`, `emit_bidi_runs`, `bidi_glyph_extent`, `push_run_rects`, `range_rects`, `trimmed_row_width`; selection background = `row.selection` rects. design.md: rows with RTL runs are not justified | `bidi_runs_are_positive_and_disjoint`, `bidi_selection_backgrounds_match_row_selection`, `bidi_highlight_stays_on_its_own_run`, `bidi_ime_glyph_never_spans_unrelated_runs`, `rtl_sized_row_aligns_by_its_logical_width`; integration `bidi_boxes_and_selection_are_positive_and_disjoint` |
| 2 | Combining/ZWJ interior IME zero width | Fixed for measured rows | `x_for_stops_ceil` for the glyph end when `Geometry_Out.native` is set; pure procedure unchanged | `combining_and_zwj_interior_ime_queries_span_the_cluster`; integration `combining_cluster_bounds_cover_the_whole_cluster` |
| 3 | Block/marker hit testing | Fixed | Block rows list both edges sorted by x; text rows keep marker-edge positions; IME stops unchanged | `adjacent_block_edges_are_hit_positions`, `narrow_block_positions_stay_sorted`, `single_scalar_between_markers_is_hit_testable`; integration `block_edges_and_lone_scalars_are_clickable` |
| 4 | Empty/reversed range parity | Fixed | `push_interval_events` with `SPLIT_ONLY`; reversed `size_fragments` input stays `Invalid_Data` (Rust `None`). Differential note: Rust falls back to `palette.text`, Odin to `Styles.base.color`; pass `base.color = palette.text` | `empty_size_range_splits_fragments`, `empty_and_reversed_style_ranges_still_cut_runs` (coordinator extends `tests/rich_layout_oracle`) |
| 5 | Quadratic anchor scan | Fixed | `Builder.window_cursor` advances once per paragraph | `many_blocks_keep_one_row_each` (correctness; cost is by construction) |
| 6 | Non-monotone CTRuns, underflow guard, OOM class | Fixed | Cluster ends from sorted distinct starts per CTRun; empty display cluster is `Native`; `cf_to_owned` returns `Error`; lattice check separated from its allocation; OOM test tightened | `build_failures_are_only_out_of_memory`, `failed_build_preserves_previous_plan` (now exact) |
| 7 | Test gaps and stale status docs | Partly fixed | New pure, native and integration tests (see `tests.md` coverage map); `implementation.md` and `tests.md` rewritten | `regression_test.odin`, `regression_native_test.odin`, `tests/rich_layout_integration/regression_test.odin` |
| 8 | Lean correspondence gaps | Added, unproven here | `dd_strict`, `dd_mem`, `edge_owner_unique`, `non_edge_no_marker_stop`, `half_chain`, `caret_unique_owner`, `caret_no_owner_outside`, `isect_contained`, `isect_idem_x`, `isect_idem_w` | `.raven/raven lean prove odin/rich_layout/proofs/Layout.lean` |
| 9 | Duplicate foreign declarations | Fixed where a binding was verifiable | Gekko-proven `CF.*`/`CT.*` forms; remaining declarations typed with `CF.Index`, `CG.Float`, `CG.Point`, `CF.Range` | compile `-o:speed` |
| 10 | Nil guards, family fallback, visibility | Fixed | Guards in `build`, `build_commands`, `content`, `workspace_*`, `plan_destroy`, `view`; `pick_family`; `util.odin` and `native.odin` private | `nil_arguments_are_rejected_not_dereferenced`, `family_fallback_picks_the_first_resolvable_name` |

## Not done, and why

* Finding 7, the remaining acceptance rows: UTF-16 4..5 to bytes 8..11 with
  clipped `(0,20,250,60)`, JSON save/load clamping, explicit-false tab override,
  full precedence and opacity, ligatures, CRLF/zero viewport, Gekko-vs-CoreText
  1/64 pt comparison, edit/undo lifetime beyond the integration test, and
  doubling-size cost counters. They need fixtures whose expected values cannot
  be derived without running the code; they are owned by the coordinator's
  differential and the next round.
* Finding 1.5 is an amendment, not an implementation (design.md, line "Amended
  in round 2").
* Non-monotone CTRun indices cannot be produced by a fixture.

## Unverified (run first)

```sh
.raven/raven lean prove odin/rich_layout/proofs/Layout.lean
mise exec -- odin test odin/rich_layout -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-default
mise exec -- odin test odin/rich_layout -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-speed
mise exec -- odin test tests/rich_layout_integration -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-integration
```

Most likely compile fixes: attributed-string ref names and `CG.Size` in
`native.odin`; `cases ... with | cons` argument naming and `ite_eq_left/right`
use in the new Lean theorems (same forms as the existing proofs).

## Findings of the next review round

### Verdict

**APPROVED** — ready for coordinator integration.

All 6 blocking functional/correctness/performance findings from `review.md` (Findings 1–6), the Lean proof correspondence gaps (Finding 8), and the defensive API hygiene items (Finding 10) are fixed and independently verified on live macOS CoreText/Odin/Rust/Raven. All 8 previously untested public API procedures now have dedicated regression tests, and every automated gate passes with zero memory leaks under `-vet` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` in both default and `-o:speed` builds, including the coordinator's extended Rust differential oracle (`tests/rich_layout_oracle`) and `odin/rich_paint` compatibility check.

Only minor non-blocking follow-ups remain (status doc refresh in `tests.md`/`implementation.md`, remaining deferred acceptance-matrix rows, and migrating the remaining `core:sys/darwin` foreign bindings in `native.odin`).

### Independent verification evidence (Round 2)

All commands were run in the foreground from the repository root against the Round 2 tree:

| Check | Command | Exit | Log | Result |
|---|---|---:|---|---|
| Lean proof + axiom audit | `.raven/raven lean prove odin/rich_layout/proofs/Layout.lean` | `0` | `.raven/rich-layout-r2-review-lean.log` | `axiom audit ok` (249 declarations, 154 theorems, only `propext`/`Classical.choice`/`Quot.sound`) |
| Default `-vet` + memory tracking | `mise exec -- odin test odin/rich_layout -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-r2-review-default` | `0` | `.raven/rich-layout-r2-review-default.log` | 67/67 tests passed, 0 bad frees/leaks |
| Speed `-vet` + memory tracking | `mise exec -- odin test odin/rich_layout -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-r2-review-speed` | `0` | `.raven/rich-layout-r2-review-speed.log` | 67/67 tests passed, 0 bad frees/leaks |
| Focused integration (`-vet` + mem) | `mise exec -- odin test tests/rich_layout_integration -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-r2-review-integration` | `0` | `.raven/rich-layout-r2-review-integration.log` | 6/6 tests passed, 0 bad frees/leaks |
| Rust differential oracle (`none` & `speed`) | `mise exec -- python3 tests/rich_layout_oracle/check.py` | `0` | `.raven/rich-layout-r2-review-oracle.log` | Matched 1024 Rust rich rows + exhaustive empty/reversed span cases in both `none` and `speed` builds |
| Downstream `rich_paint` API check | `mise exec -- odin check odin/rich_paint -no-entry-point -vet` | `0` | `.raven/rich-layout-r2-review-paint-check.log` | Clean compile against Round 2 public API |

### Per-finding audit (Round 1 findings 1–10)

1. **Finding 1 (Bidi / RTL geometry, backgrounds, IME glyphs, alignment, justification) — VERIFIED FIXED (+ contract amendment):**
   - `native_row` builds per-CTRun `Row_Run` metadata and logically ordered `row.order`; `run_extent` uses verified binary-search partitions (`glyph_partition`) for monotone LTR/RTL runs and falls back to linear scan on non-monotone runs.
   - `emit_bidi_runs`, `bidi_glyph_extent`, and `push_run_rects`/`range_rects` keep `Geom_Run`, `Ime_Glyph`, `row.selection`, `row.marked`, and highlight backgrounds strictly per-CTRun without subtracting carets across bidi boundaries. `stage.backgrounds` reuses `row.selection` rects verbatim (`build.odin:957-961`).
   - `trimmed_row_width` (`build.odin:1154-1165`) sums logical glyph advances for RTL rows so sized alignment is accurate.
   - RTL justification is explicitly amended out in `design.md:316-322`, and `layout_row` (`build.odin:879-886`) bypasses both greedy and total-fit spacing whenever `native.has_rtl` is true.
2. **Finding 2 (Combining/ZWJ interior IME zero width) — VERIFIED FIXED:**
   - `geometry_emit` (`geometry.odin:358-367`) uses `x_for_stops_ceil` for `x1` only when `out.native != nil`, keeping pure `build_row_geometry` bit-for-bit identical to Rust while making interior scalar queries in `"e\u0301x"` and `"a👨‍👩‍👧b"` return the full cluster width and keeping empty-range stops zero-width.
3. **Finding 3 (Block and marker-adjacent hit testing) — VERIFIED FIXED:**
   - `layout_block` (`build.odin:451-459`) emits both block edges (`marker.from` at `rect.x`, `marker.to` at `add_i32(rect.x, rect.w)`) ordered by `position_less`, while `ime.stops` continues to follow `marker_ime_row` caret ownership.
   - `emit_pieces` (`build.odin:1066-1090`) retains marker-edge positions on text rows while `geometry_emit` suppresses them from `ime.stops`, making single scalars between markers hit-testable.
4. **Finding 4 (Empty/reversed range parity in `colored_runs` & `size_fragments`) — VERIFIED FIXED:**
   - `push_interval_events` (`runs.odin:126-134`) emits `SPLIT_ONLY` events for empty, reversed, or zero-extent clamped intervals without activating them; preallocated capacities remain exact (2 events per input).
   - Verified against the original Rust `text_rows.rs` and `sized_shape.rs` by both `regression_test.odin` and `tests/rich_layout_oracle` across all `(lo, hi)` pairs on multi-byte/tab/combining inputs.
5. **Finding 5 (Quadratic anchor scan in `layout_block`) — VERIFIED FIXED:**
   - `Builder.window_cursor` (`build.odin:320, 416-423`) advances monotonically once per paragraph (`O(markers + anchors)` per line) and preserves first-wins selection on duplicate positions.
6. **Finding 6 (Non-monotone CTRuns, underflow guard, OOM classification) — VERIFIED FIXED:**
   - `native_row` (`native.odin:815-879`) computes cluster ends from sorted distinct UTF-16 starts (`ns.starts_buf` + `count_le`), emits glyphs directly in visual order, and rejects `display_to <= display_from` with `.Native` (preventing `item.to - 1` underflow in `build.odin:1036`).
   - `cf_to_owned` returns `(string, Error)` and `native_segment_begin` separates lattice consistency (`.Native`) from lattice `push` OOM (`.Out_Of_Memory`). Both OOM injection suites (`failed_build_preserves_previous_plan`, `build_failures_are_only_out_of_memory`) pass expecting `.Out_Of_Memory` exclusively with 0 leaks.
7. **Finding 7 (Test gaps and stale status docs) — SUBSTANTIALLY FIXED (non-blocking follow-ups below):**
   - All 8 previously untested public APIs (`build_row_geometry`, `clip_rows`, `snapshot_to_targets`, `size_ranges_for_segment`, `size_fragments`, `justify_row_with_spacing`, `display_range_for_row`, and `content`/`build_commands` with real `../rich_commands`) are now covered and passing.
8. **Finding 8 (`proofs/Layout.lean` correspondence gaps) — VERIFIED FIXED:**
   - Round 2 theorems (`dd_ge`, `dd_strict`, `dd_mem`, `cntStart_le_one`, `cntEnd_le_one`, `edge_owner_unique`, `non_edge_no_marker_stop`, `half_chain`, `caret_unique_owner`, `caret_no_owner_outside`, `isect_contained`, `isect_idem_x`, `isect_idem_w`) cleanly model Obligations 1, 4, and 5 and pass Raven's Lean proof + axiom audit with 0 `sorry` and standard axioms only.
9. **Finding 9 (Duplicate foreign declarations in `native.odin`) — VERIFIED SAFE (non-blocking cleanup below):**
   - Gekko-shared symbols now call `CF.*`/`CT.*` directly and the remaining foreign declarations use `CF.Index`/`CG.Float`/`CG.Point`/`CF.Range`, eliminating `-o:speed` ABI collisions.
10. **Finding 10 (Defensive API hygiene) — VERIFIED FIXED:**
    - Nil guards added and tested on all public entry points; `pick_family` implements case-insensitive multi-family fallback without leaks; `util.odin` and `native.odin` internals are marked `@(private)` without breaking `odin/rich_paint`.

### Non-blocking follow-up items

1. **Refresh Round 2 status docs (`odin/rich_layout/tests.md`, `odin/rich_layout/implementation.md`):** Both still state Round 2 was *"NOT RUN"* / *"made without a compiler"* from the earlier sandbox-blocked sessions; update them to record the verified exit-0 results and `.raven/rich-layout-r2-review-*.log` paths above.
2. **Remaining foreign bindings and minor visibility (`odin/rich_layout/native.odin:33-34, 52-94`):** All remaining foreign declarations in `native.odin` (`CFRetain`, `CFEqual`, `CFDictionaryGetValue`, `CFNumberCreate`, `CTFontCreateCopyWith*`, `CTFontCopyPostScriptName`, `CTFontGetSize`, `CTTypesetter*`, `CTRunGet*`, `kCTKernAttributeName`) exist in Odin `dev-2026-12`'s `core:sys/darwin/CoreFoundation` and `core:sys/darwin/CoreText` packages and can replace the local foreign blocks in a future cleanup. Also mark the `CF_Range` and `CG_Point` aliases (`native.odin:33-34`) `@(private)` so they do not leak into the package export surface.
3. **Remaining acceptance-matrix cases (`design.md:473-484`):** The items explicitly deferred in "Not done, and why" above (real `rich_commands` JSON save/load clamping, explicit `bold=false`/`underline=false` tab override, full mark/span precedence + opacity unit test, `"😀😀\u{fffc}B"` UTF-16 `4..5` clipped rect, ligatures, CRLF/zero-viewport native fixture, Gekko vs CoreText `1/64 pt` metric assertion, and doubling-size native cost counters) can be added as follow-up coverage without blocking integration.
4. **Edge note on zero-glyph controls in bidi rows (`odin/rich_layout/geometry.odin:362-366`):** If a hard-control replacement (`U+200B`) inside a bidi row ever produces zero CTRun glyphs, `bidi_glyph_extent` returns `found = false` and falls back to `x_for_stops`/`x_for_stops_ceil`. In practice CoreText emits a zero-advance glyph; if a font omits it, `x1 = x0` fallback on bidi rows would avoid any chance of spanning a bidi boundary.

### layout.rs mapping added after round 2

This section records a mapping and adds no reviewer verdict. The tests in `odin/rich_layout/layout_contract_test.odin` use hand derived expectations from `crates/emaki-gpui/src/kit/layout.rs` at 6937479.

- `split_runs` maps to `split_runs`. The tests cover a partial start offset with absolute boundaries, unsorted and duplicate boundaries, empty and blank input, multibyte scalars with cuts only on scalar starts, Unicode spaces, invalid UTF-8 and offset overflow.
- `clip_rows` maps to `clip_rows`. The tests cover rows that stay visible with every run clipped away, rows that only touch a viewport edge, saturating arithmetic near the largest coordinate, empty viewports and unchanged inputs. `clipped_media` covers the 30 by 20 block at y 40 that clips to height 10 and the block at y 50 that disappears.
- `snapshot_to_targets` maps to `snapshot_to_targets`. The tests cover block relative byte ranges, skipped composing runs, unclipped media targets in order, media only lists, a missing block for a run free row and clipping followed by target extraction.
- `LayoutInputs` and `SurfaceState::is_current` map to `Inputs` and `is_current`. The tests change each compared field in turn, including the selection, and require that hit tests, IME bounds and character lookup refuse stale inputs. `wrap_metrics_changed` compares only wrap width and font key.
- Gap. Odin has no `SurfaceState` with a monotone `publish` revision and `frame` result. A rebuild replaces the whole plan and the editor revision is `doc_version`. No test shows that a republish with equal inputs is distinguishable from the old frame, and no lasso frame for editable Rich or Code reads a plan revision. The `invalidate` call has no Odin equivalent either.
