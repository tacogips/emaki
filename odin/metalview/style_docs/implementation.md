# Metal viewport styles: implementation report

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

Scope: `odin/metalview` only. **Nothing in this report was compiled, run or proved.** The shell refused every `odin`, `mise` and `raven` invocation in this session (each required interactive approval), so all code below was written and reviewed by reading only. See `tests.md` for the exact commands the coordinator must run and `review.md` for the known gaps.

## What changed

| File | Change |
| --- | --- |
| `syntax.odin` | Rewritten around the engine API. The view lexer (`Syntax.engine`), `syntax_sync`, `synced`, `active`, `lang`, `config_gen` and the `invalidations`/`resets` counters are gone. The Metal token color table is deleted. `palette_color` stays as a thin wrapper over `decor.default_token_color`. |
| `frame.odin` | The prepare syntax block now calls `syntax_begin` once, resolves rows with `syntax_row_runs`, and publishes with `syntax_publish`. `Frame_Stamp` gained store UID and revision plus the composition presence and range. `suspend` also resets the phase. The shape, Vim stamp and projected caret work is untouched. |
| `view.odin` | `Frame_Stamp` fields and view-allocator initialization of the new scratch arrays. |
| `input.odin` | `load_path` reserves two revision increments before any mutation and installs through the checked path. |
| `paint.odin` | New (round 2): overlay geometry, marker labels, splice and interleaved encode. |
| `proofs/Styles.lean`, `styles.qnt`, `style_replay/main.odin` | New. Round 2 rewrote the model (two owners, window, failure, pending tokens, non-vacuous hold) and the replay. Lean was not touched. |
| `styles_test.odin`, `syntax_test.odin`, `syntax_regress_test.odin` | New and migrated tests. |

`caret_shape.odin`, `viewport_caret_test.odin`, `odin/mac`, `mise.toml` and other workflows' documents are not touched. The mac callers `syntax_bind`, `syntax_hold_progress` and `refinement_pending` keep their signatures.

## Binding and load (invariant 1)

* `syntax_stage` needs `r ≤ max(u64) − 1`, otherwise `.Engine` with `last_engine = .Overflow`. It records the detected language, the engine pointer and the revision. It allocates nothing and changes nothing.
* `load_path` stages, requires `r ≤ max(u64) − 2`, marks the stage `after_load`, calls the existing `load` once, discards on error or no publication, and installs only if the engine is at exactly `r + 1`.
* `syntax_install` and `syntax_bind` go through `syntax_install_checked`, which calls `editor.engine_set_language` exactly once. A stale, reused or foreign stage is rejected before any mutation. On success: hold, refinement, phase and reusable colors are cleared, `binding_gen` increments without wrapping, and presentation is invalidated.
* `syntax_language` reads `editor.engine_language`, so it is correct before a bind and after external engine changes.

Behavior change for hosts: `syntax_bind` now bumps the engine revision (the language is an engine revision). Rows are keyed by revision, so a language change reshapes the window once.

## One advance per scheduled pass (invariant 2)

`syntax_begin` decides the pass. `Syntax_Commit` records revision, language, window, font, size, base ink, store UID/revision and the committed `Syntax_Phase` (`Exact`, `Catching_Up`, `Requery`).

| Condition | Work |
| --- | --- |
| Plaintext, empty window | No highlight call. Decorations still resolve. |
| No usable stored colors | One `engine_tokens_for_lines`. Validates first, offsets (monotone, from zero, count + 1, token count) and `batch.approximate == engine_highlight_is_approximate`. Pending phase is `Catching_Up` or `Exact`. |
| Stored colors, `Catching_Up` | One `engine_catch_up_highlight`. Rows reuse the displayed colors. Done moves to `Requery`. |
| Stored colors, `Requery` | One fetch. Only an exact result ends refinement. |
| Stored colors, `Exact` or hold | Zero advances. Hold is consumed once and keeps the phase. |

An error returns before staging. Engine progress from a catch-up is kept, and the committed phase is unchanged for the retry. `needs_redraw` still sees `refine` through `Requery`.

## Decorations (invariants 3 and 4, partial)

Implemented: a per-view `decor.Decor_Index` keyed by (store UID, store revision, document, engine revision). It is built only when the store has owners. Window queries run over visible bytes (spans) and visible lines (formats). Marks and formats are copied to plain structs. Per row, marks are clipped to the row, boundaries are partitioned, and ink resolves as: base, then syntax (engine palette), then the first line format color, then marks in ordinal order (color replaces, opacity multiplies alpha), then line opacity. Equal touching runs merge, collapsed display spans and base-colored spans drop, and `display_of_source` floors interior bytes. Tokens are validated and converted with `engine_line_token_range`. Store-only changes defeat stored-color reuse and the frame stamp. A composition change makes geometry stale.

### Round 2: window queries and copies

`syntax_decor_window` queries spans over the visible bytes and width-bearing points over the same range (`include_eof` only on the final window), merges them in canonical ordinal order and calls `index_line_format` per visible row (O(log F)). Marks go into plain `Win_Mark` structs, formats into dense per-window-slot `Win_Format`, marker text into `Syntax.marker_blob`, and marks are bucketed per row in CSR form (`row_start`, `row_idx`), so a row touches only its own marks. Errors are classified: `Out_Of_Memory` is `.Allocation`, everything else `.Syntax`. Opacity of any finite value is clamped by `decor.rgba_mul_alpha`; non-finite is ignored.

The window copies carry their own key (`Decor_Window`: window, store UID, store revision, engine revision, set only on success). `stored_ok` also requires it, so a pass that failed after the copies were rebuilt can never let a later reuse trust them. `syntax.hold` is consumed only in `syntax_publish`, so a prepare that fails before commit keeps the hold. After each pass `syntax_trim_scratch` drops transient arrays and shrinks committed copies above `SCRATCH_TRIM_ELEMS` (4096 elements).

### Round 2: painting (`paint.odin`)

The review's claims that the engine and host lacked a foreground-quad composite entry and an adapter hook were wrong. `vendor/gekko/text/interleave.odin` provides `validate_draws`, `emit_quads` and `emit_draws`; metalview already owns the scene, so it splices.

* `overlay_stage` runs in `prepare` before the scene build and fills the staged `Overlay` (`gutter`, `lines`, `marks`, `fg`) from the staged rows. Geometry is measured from the shaped line: `text.caret_at(&line, display_of_source(...)).x`, so decorated and plain rows have identical metrics. All quads are clipped to row band ∩ content (or gutter) ∩ root.
  * line background: content width by row band; gutter fill; gutter bar (width clamped to the gutter, at its left edge);
  * mark backgrounds over the measured range, `min_width` widens the background only, zero-length points are background only;
  * underline (thickness ≥ 1, at baseline + 1, clamped into the band) and strike (at 0.35 ascent above the baseline, thickness 1) go into `fg`, drawn after glyphs;
  * composition strip: 2 pt, `palette.composition`, with no edit needed to move it.
* `markers_stage` shapes and uploads gutter marker labels (left aligned, 3 pt inset). A committed label is reused by row, text, color, font generation, size, scale and device. Labels have their own byte budget (`max_label_bytes` minus committed and staged label bytes). `build_marker_draws` appends their draws.
* `paint_publish` commits overlay, markers and byte counts together with the rows swap. `paint_rollback` (called from `rollback_stage`) discards them, so a failed prepare keeps the committed pixels.
* `encode` projects the scene, locates the prefix count with `scene_prefix_quads`, and `splice_overlay` inserts gutter, line and mark quads after the Target quad and before selection or caret, giving gutter fill, line background, mark background, selection or caret, text, then underline and strike. The caret index is computed before `apply_caret_shape`, so Vim shapes are unchanged. `encode_interleaved` validates and emits one Metal pass (`emit_quads`, `emit_draws`, `emit_quads`) instead of `text.encode_composite`.

### Still genuinely missing upstream

* Live theme replacement: `engine_set_palette(e: ^Engine, p: ^decor.Palette) -> editor.Error` with an atomic clone and an observable palette generation. Today a palette comes only from `Config.palette`.
* Bold and italic faces: `text.Color_Run` carries only from, to and rgba. Weight and slant fields in the store are read and ignored.
* Underline and strike placement is a metrics heuristic, not GPUI-identical.

## Palette

`editor.engine_palette` is read on demand when a token fetch maps rows, and its error propagates (`.Allocation` or `.Syntax`, `last_error` set). Default token colors are now the engine's (`decor.DEFAULT_TOKENS`), which differ from the old Metal table and are lighter on the default white surface. Overrides and removed tags come through `Config.palette`. Base ink, clear, surface, selection, caret and gutter colors still come from the host `Style`.

## Known behavior differences to review

* A decoration-only change refetches tokens (the batch is not retained across commits), at one request.
* A language change reshapes rows because shaped rows are keyed by revision.
* The approximate branch is exercised only by native tests; the model domain is exact.

## Round 3 (review blockers 1 to 3)

Edited only `paint.odin`, `cache.odin`, the new `styles_strips_test.odin` and these docs. Nothing was compiled or run (shell approval refused).

1. **Underline and strike precedence.** `overlay_stage` no longer emits a quad per mark. `stage_strips` collects the clipped row-local endpoints of the non-point marks that carry an underline or a strike, sorts and de-duplicates them, and resolves per interval the last present underline and the last present strike independently (canonical bucket order). An explicit transparent or zero-thickness winner replaces earlier values and draws nothing. Adjacent intervals with equal resolved values merge into one run (`strip_flush`). Mark backgrounds are unchanged (one quad per mark, blended in order). Explicit `thickness == 0` is no longer coerced to 1.
2. **Row-band clipping.** Each row computes `rclip = cclip ∩ {content.left, top, content.width, h}`. Underline, strike and composition strips clip to `rclip`, so a thick underline, a strike on a tight row or a 2pt composition strip on a short row cannot reach a neighbouring row. An empty intersection drops the strip.
3. **Marker label budget.** `v.marker_bytes` (committed labels, alive until publish) is now part of the peak: `label_live` = retained + staged line-number labels + `marker_bytes`, used by `label_budget`, `entry_create` (through `usage_live`) and `markers_stage`. A fresh marker label must fit `label_live + fresh_bytes` (bytes created in this attempt); the post-publish check `stage_marker_bytes + usage.label + stage_extra.label <= max` is kept. All sums use `sat_add` (non-negative, saturating); `label_budget` is clamped at 0.

Residual: `stage_strips` resolves each interval by scanning the row bucket, O(endpoints x marks) per row; a sweep would remove the quadratic case of one row with thousands of underline marks. Underline and strike vertical placement is still the font-metrics heuristic.
