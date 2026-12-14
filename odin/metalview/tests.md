# Metal viewport verification

All 41 tests passed on Apple M4 with real Metal readback. Reproduce with
`mise run test:metalview` to run the tests and Raven Lean audit. The suite
also verifies that a zero completion token leaves the pending count intact
and that expanded tabs respect the caret-stop budget.

## Test files

| File | Tests | Needs GPU |
| --- | --- | --- |
| `display_test.odin` | Tab example `猫😀\t犬\tX` (source 8 -> display 9, display 8 -> source 7, interior bytes floor); identity and empty rows; CRLF `ab\r`, `\r`, `\t\r` (zero-width CR, earliest source at the coincident end); isolated CR, mid-row CR, VT, FF, NEL, LS, PS, LF replacement; tab stops by column; invalid UTF-8; scalar boundaries. | no |
| `rows_test.odin` | Exhaustive N<=6 windows against an enumerated oracle (bounds, ordered `T = b+1`, lookup both directions, empty windows); every old/new transition including disjoint jumps and the empty window; `window_from_range` rejects bad ranges; near-`max(uint)` arithmetic; `hit_source_offset` incl. `p = q`; production window equals the model under fractional scroll, variable heights and above/below spacing; band tops use `line_top`. | no |
| `view_test.odin` | Rows match `heightmap.visible_range`, empty rows are real entries; both callbacks equal direct queries on the retained line for ASCII with trailing spaces, CJK, emoji, combining, ZWJ, tabs, CRLF, blank and EOF rows, with visual equality at stops; mismatched row/bytes refused and latched; cache reuse on scroll (counters against the window oracle), disjoint jump, selection-only change, scale change, color change, edit; bounded residency and no leaks on 5000 lines; over-budget before work, sprite budget, display budget; failed prepare keeps the committed frame and rejects stale input; invalid and suspended targets; drag backward, outside clamp, release, Shift-extend, duplicate Down, cancel, gutter press, deactivate, revision-change cancel, read-only selection; multiline insert, delete through newline, undo, redo, equal-length load, read-only rejection; shrink near max scroll refreshes before the hit; font change without an edit; empty/trailing/EOF documents; offset bounds, partial first row, clip, label alignment, wheel conversions; callback error aborts the builder; closed scene; allocation-failure sweep with leak tracking. | yes (upload) |
| `gpu_test.odin` | Offscreen at 1x and 2x with a 256-byte aligned blit and `Completed` status: gutter and clear colors, repeated-frame determinism, `needs_redraw` false after completion, ink against an independent CPU raster at the snapped baseline, blended LF-marker selection pixel, caret column; clip sentinels (outside viewport, below viewport, partial first row); scroll band identity, drag selection, edit, undo repaint equality; 1x -> 2x -> 1x scale switch equals a fresh view; encode validation (wrong extent, format, usage, attachment, nil buffer), token semantics (late completion cannot clear newer damage, failure requests redraw), pending bound, suspended encode. | yes |
| `harness_test.odin` | Fixtures: `Harness`, `params_for`, a failing allocator. | n/a |

## Coverage of the acceptance table

- Row mapping: `rows_test.odin`, plus `test_cache_reuse_*` and `test_residency_*`.
- Native shaping and input: `test_callbacks_equal_direct_line_queries`, `test_drag_select_shift_cancel_blur`.
- Mutations: `test_mutations_history_and_scroll_shrink`, `test_shrink_near_max_scroll_*`, `test_font_change_without_edit`.
- Offscreen Metal: `gpu_test.odin` (all repeats listed above).
- Failure paths: `test_budgets_*`, `test_failed_prepare_*`, `test_invalid_*`, `test_callback_error_*`, `test_allocation_failures_*`, `test_encode_validation_*`.

## Corrective tests

| File | Test | Covers |
| --- | --- | --- |
| `regression_test.odin` | `test_gutter_only_pane_prepares_with_caret_selection_scroll` | F1: content width 0 / height > 0 with caret, selection, scroll; width 25; suppressed hit; zero height |
| `regression_test.odin` | `test_nil_zero_and_destroyed_views_report_not_ready` | F2: nil, zero and destroyed `View`; empty `Display_Map` |
| `regression_test.odin` | `test_pointer_down_handled_only_when_the_scene_accepts_it` | F3: deactivated press, duplicate press |
| `regression_test.odin` | `test_failed_hit_releases_capture_and_recovers` | F3: failed `shaper_hit` on Down, Move and Up; capture released; recovery |
| `regression_test.odin` | `test_label_budget_counts_the_shaped_line` | F4: `max_label_bytes = 4` is `.Over_Budget`, atomic |
| `regression_test.odin` | `test_zero_token_and_rollback_context` | F5: zero token keeps damage; `build_ctx` cleared on rollback |
| `regression_test.odin` | `test_apply_edit_cancels_drag_and_line_numbers_stamp` | F6: raw edit cancels drag, engine error, rejection; `line_numbers` stales geometry |
| `gpu_offset_test.odin` | `test_gpu_offset_bounds_surface_and_gutter_label_1x_2x` | F7: offset bounds, opaque `editor.surface`, gutter label ink at 1x/2x |
