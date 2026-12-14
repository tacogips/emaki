# metalview implementation

Package `metalview` (macOS, Odin dev-2026-12). Sources are written in full against `design.md` and review findings 3–10.

See [test results](tests.md).

## Files

| File | Contents |
| --- | --- |
| `display.odin` | `Display_Map`: ordered (source, display) boundary pairs. Tab expansion, zero-width CR of CRLF, one U+FFFD per other hard break. `display_of_source` (floor), `source_of_display` (floor, then the **earliest** source boundary sharing that display byte), `is_scalar_boundary`. |
| `rows.odin` | `Window{first,to}`, `window_make`, `window_from_range`, `window_lookup`, `window_reuse_slot`, `hit_source_offset`: the executable form of `proofs/Verified.lean` (`mk`, `lookup`, `reuse_iff`, `hit_offset`). |
| `cache.odin` | `Row_Entry` (heap record: source key, `Display_Map`, `text.Line`, sprite, raster key, staged sprite, gutter label), `Usage` accounting, `entry_create`, `entry_stage_raster`, `entry_promote`, `entry_reusable`, `entry_destroy`, `row_band`. |
| `view.odin` | `View`, `Error`, `Limits`, `Style`, `Prepare_Params`, `init`, `destroy`, `set_font`, `set_style`, `invalidate`, accessors. |
| `frame.odin` | `prepare` (stage, build scene, commit, publish), `build_draws`, `needs_redraw`, `geometry_fresh`, `encode` (single Metal pass), `frame_complete`, and the two shaper callbacks. |
| `input.odin` | `pointer_down/move/up/cancel`, `deactivate/activate`, `wheel`, engine commands (`move_*`, `select_all`, `set_selection`, `insert_text`, `delete_*`, `undo`, `redo`, `load`). |
| `*_test.odin` | See `tests.md`. |
| `proofs/Verified.lean` | Reviewed with Raven Lean. |

## Imports

`../editor`, `../document`, `../heightmap` and `../../vendor/gekko/{ui,bridge,metal,text}` as separate relative imports. The coordinator has since placed `vendor/gekko/text`; I diffed it against the read-only reference `.raven/gekko-reference/text`. The only differences are nil guards in `index.odin` and `raster.odin` (`bitmap_empty` uses `<= 0`). The API is identical. No vendor file was edited.

## How the design is met

- **One source of row geometry.** Each `Row_Entry` owns the `text.Line` used for the caret/selection `measure` callback, the `hit` callback and `text.rasterize`/`upload`. `ctx_entry` rejects a row that is outside the table the context is bound to, whose `generation` differs from the live engine revision, or whose source bytes differ from the callback's text.
- **Candidate rows.** `prepare` takes `clamp_scroll`, `visible_range` and `line_count` from the heightmap, validates `F <= T <= N` through `window_from_range`, and checks `count <= max_rows` before iterating or allocating. Bands use `row_band` (`C.top + (line_top - S)`), never a local index times a height. Text origin is `C.left`; the visible part of `C` is only a clip.
- **Cache.** Dense `[dynamic]^Row_Entry` indexed by `row - F`. Reuse needs the same row, engine revision, exact source bytes, line-feed policy, font generation/size and display policy. A pure scroll reuses the intersection (`window_lookup` on the previous window) and shapes only entering rows. The raster key (color, both scale axes, device) is separate: a scale or color change restages only sprites. `Usage` bounds source, display, stop, sprite and label bytes together for retained and staged entries. A raster whose bytes exceed the remaining sprite budget is freed before upload and reported as `.Line_Too_Large`.
- **Transaction.** New entries go on `v.fresh`, replacement sprites in `next_sprite`. A failure at any step runs `rollback_stage` (destroy only fresh entries, drop staged sprites), `ui.abort_frame` and `editor_scene.adapter_discard`, and restores scale/extent. After `adapter_commit` succeeds nothing can fail: sprites are promoted, the draw list is cleared before eviction, unclaimed entries are destroyed, tables are swapped, the draw list is rebuilt into capacity reserved earlier.
- **Encode.** Validate the drawable and pending bound. Project commands into reusable storage. Gekko preflights the sprites and descriptor before opening a single Metal encoder for quads followed by text.

- **Presentation.** `Frame_Token{serial, damage}`; `frame_complete` clears damage only for the latest, undamaged frame. A failed frame invalidates.

## Review findings 3–10

| # | Resolution | Where |
| --- | --- | --- |
| 3 | `source_of_display` takes the earliest boundary at a coincident display byte. Cache comparison always uses the exact source (`entry_source`: `line.text` only if the map is identity); `has_lf` is in the key. | `display.odin`, `cache.odin`; tests `test_crlf_cr_is_zero_width_and_earliest`, callbacks test |
| 4 | `encode` delegates full preflight to `text.encode_composite` before encoding anything. | `frame.odin`; `test_encode_validation_and_frame_tokens` |
| 5 | Font size/family validated in `init` and `set_font` (finite, `0 < size <= 4096`, strict UTF-8, `<= 1024`, line height finite and positive); scale `<= 64` in `prepare`; `set_font` reclamps scroll and invalidates input geometry. | `view.odin`, `frame.odin`; `test_font_change_without_edit`, `test_invalid_and_suspended_targets` |
| 6 | `begin_frame`, gutter decoration, `adapter_add`, latched-error check, `adapter_commit`; one rollback path. | `frame.odin`; `test_callback_error_aborts_build_and_closed_scene` |
| 7 | `was_dragging`/`old_anchor` recorded before Down; the anchor is restored only when `!was_dragging && dragging`. | `input.odin`; `test_drag_select_shift_cancel_blur` |
| 8 | Contract chosen: the gutter is not a target, so a gutter press misses and blurs (documented in `pointer_down`). | `input.odin`; same test, `test_offset_bounds_...` |
| 9 | `destroy` cancels capture, commits an empty command buffer and waits on the renderer queue before releasing sprites and the painter. | `view.odin` |
| 10 | Raster key always includes scale and device, so empty sprites re-key too. Whitespace-only lines count their bitmap against the sprite budget and fail with `.Line_Too_Large`, releasing the bitmap. | `cache.odin`; `test_budgets_reject_before_work` |

## Contract choices to review

- A revision change rebuilds the whole candidate slice (design: conservative), even when a row's bytes are unchanged.
- A hit inside a tab expansion floors to the start of the tab, as in the Rust `ExpandedTabs::source`.
- `Test_Hooks.fail_measure_at` is a fault-injection field used only by tests.
- `wheel` takes GPUI-convention `delta_y` (positive moves content down), negates it once, and scales `.Lines` by the heightmap line height once. It does not refresh geometry; the next `prepare`/pointer call does.
- The first pass clears the entire target. The host must dedicate the target or fold other background work into `Style.clear`.
- Not covered: wrapped fragments, syntax runs, block widgets, bidi affinity or disjoint visual selection (outside the design's contract).

## Corrective pass (review findings 1–7)

| # | Resolution | Where | Regression test (`regression_test.odin` unless noted) |
| --- | --- | --- | --- |
| 1 | Candidate rows and scroll clamp are gated on `c.height > 0` only, matching `editor_scene.adapter_add`. `hit_enabled` still needs `c.width > 0 && c.height > 0`, so text hits stay suppressed. | `frame.odin` (`prepare`) | `test_gutter_only_pane_prepares_with_caret_selection_scroll` (caret, selection, scroll, width 40 and 25, zero height) |
| 2 | `usable(v)` (`v != nil && ready && eng != nil && eng.ready`) guards all engine commands, `apply_edit`, `pointer_*`, `wheel`, `deactivate`, `pointer_cancel`. Nil guards added to `invalidate`, `geometry_fresh`, `pending_frames`, `view_font_size`, `view_family`, `row_entry`/`row_line`, `resident_rows`, `committed_content`, `display_of_source`, `source_of_display`. | `input.odin`, `view.odin`, `frame.odin`, `display.odin` | `test_nil_zero_and_destroyed_views_report_not_ready` |
| 3 | `handled` requires `scene.active` and no held capture. `v.ctx.err` is reset before and checked after each delivery. On a failed `shaper_hit` the capture is cancelled and the error returned; a capture without a drag is released; a failing Up ends the drag. | `input.odin` | `test_pointer_down_handled_only_when_the_scene_accepts_it`, `test_failed_hit_releases_capture_and_recovers` |
| 4 | After shaping the label line, `usage_fits` is re-checked with the real label bytes (`len + line_bytes`) before they are added, so `label_budget` cannot go negative and the failure is `.Over_Budget`. | `cache.odin` (`entry_create`) | `test_label_budget_counts_the_shaped_line` |
| 5 | `frame_complete` requires `tok.serial > 0`. `rollback_stage` clears `v.build_ctx`. | `frame.odin` | `test_zero_token_and_rollback_context` |
| 6 | `apply_edit` wrapper over `editor.engine_apply_edit` via `engine_failed` (cancels capture on a revision change). `Frame_Stamp.line_numbers` added and filled by `current_stamp`. | `input.odin`, `view.odin`, `frame.odin` | `test_apply_edit_cancels_drag_and_line_numbers_stamp` |
| 7 | Docs updated (this section, `tests.md`). GPU readback with offset bounds, an opaque `editor.surface` and gutter label ink at 1x and 2x. | `gpu_offset_test.odin` | `test_gpu_offset_bounds_surface_and_gutter_label_1x_2x` |
