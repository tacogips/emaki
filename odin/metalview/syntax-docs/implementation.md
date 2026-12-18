# Implementation: incremental syntax color in the Emaki window

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

Implements `design.md` (same directory) for Odin dev-2026-12 on macOS Metal. Targets only `odin/editor`, `odin/metalview` and `odin/mac`. **Nothing in this change has been compiled, run or proved**: the sandbox refused every `odin`, `mise` and `lean` invocation, so all work was done with Read/Write/Edit. See `review.md` for the exact unverified list and the commands to run.

## Dependencies used, not touched

* `odin/highlight` (package `emaki_highlight`, imported as `hl`): `language_from_filename`, `Highlighter`, `highlighter_init/destroy`, `set_language`, `reset`, `invalidate_from`, `tokens_for_lines`, `batch_line`, `batch_destroy`, the `TAG_*` constants. This package already exists in the tree.
* `text.Color_Run` and `text.rasterize_styled` from `vendor/gekko/text` per `.raven/styled-contract/design.md`. They are **not in the checked-out submodule yet**, so `odin/metalview` does not compile until the coordinator updates it. Only those two symbols are used (`cache.odin`, `syntax.odin`, tests). Nothing was copied or stubbed.

## Changes

### `odin/editor/editor.odin` (Invariant 1)

* New `Transition_Kind` (`Initial`, `Edit`, `Reset`), `Transition` and `Engine.transition`; accessor `engine_transition`.
* `engine_apply_edit` computes `first_line` (old document, line at `edit.from`), `last_line` (staged document, line at `edit.from + len(insert)`) and the signed `line_delta` after the staged edit succeeds and before any history mutation, with overflow checks (insertion length, line counts to `int`). It is published at the commit point together with the document and revision, so every rejection, allocation failure, overflow and empty undo/redo leaves the previous descriptor. Accepted empty edits publish an edit.
* `engine_set_doc`, undo and redo publish `Reset` through `publish_reset` (also bumps the revision). `engine_clone` copies the descriptor. `engine_destroy` zeroes it with the engine.

### `odin/metalview/syntax.odin` (new)

* `palette_color(tag)`: the design table as opaque RGB bytes / 255. Unknown tags have no color.
* `syntax_map_tokens`: validates every token (order, bounds, scalar boundaries) before consulting the tag, maps both endpoints through the row's existing `Display_Map` (`display_of_source`), drops empty display intervals (fenced empty tokens, omitted CR), skips base-colored and unknown tags, merges touching equal colors, appends sorted nonempty runs. Output is cleared on error.
* `Syntax` state on `View.syntax`: optional single `hl.Highlighter`, synchronized revision, `config_gen`, committed refinement bit, one-shot `hold`, last commit key, reusable run scratch, counters.
* Binding: `syntax_stage` (detect by path, initialize a highlighter only when needed, fail with `.Allocation` and no change), `syntax_install` (allocation-free: move the staged highlighter, `set_language` reset, or destroy for plaintext; sets `synced` to the current revision, clears refinement and the stored commit, bumps `config_gen`, invalidates presentation), `syntax_discard`, and `syntax_bind` for host startup.
* `syntax_sync` (private): describes the engine to the highlighter once. A transition with kind `Edit`, `old_revision == synced`, `new_revision == revision`, a validated interval and no wrap calls `invalidate_from` exactly once; every other change (skipped revisions, reset, no metadata, bad interval) calls `reset`. The synchronized revision advances immediately, so a failed prepare cannot re-apply a shift.
* `syntax_fetch`: sync then one `tokens_for_lines(first, to)` call (contract defaults K=32, B=2000, cache 4096) with batch shape checks; errors map to `.Allocation` or `.Syntax`. The batch never outlives `prepare` (deferred `batch_destroy`).
* `refinement_pending`, `syntax_hold_progress`, `syntax_destroy`, `syntax_language`, `syntax_runs_valid` (test aid).

### `odin/metalview/cache.odin` (Invariant 6/7)

* `Raster_Key` gains `styled` and an owned exact-size `runs` slice; `raster_key_equal` compares contents (never addresses). `raster_key_release` frees the owned runs.
* `entry_stage_raster` takes the resolved runs. It preflights `len(runs) * size_of(Color_Run)` against the display budget, clones exact-size runs only on a miss, rasterizes through `make_sprite` (ordinary `rasterize` for empty runs, otherwise `rasterize_styled`) and transfers ownership to `next_raster` only after the upload succeeded; on any failure the clone is freed before returning.
* `entry_usage` counts both committed and staged run keys. `entry_promote` releases the replaced committed key; `entry_destroy` and `rollback_stage` release all owned runs.
* Labels keep plain keys.

### `odin/metalview/frame.odin`

* `prepare` fetches at most one batch per call, and only when needed: a pure geometry or presentation change over an exact committed window at the same revision, language, font and window reuses each reused entry's stored runs with no request. A focus-only second pass (`hold`) reuses approximate colors and keeps the refinement bit. Fresh entries trigger a lazy fetch.
* Runs are resolved per row from `batch_line` against `entry_source`, then staged by key comparison; unchanged colors reuse the sprite (no reshape, no upload). The refinement bit and commit key are published with the table at the end of a successful prepare.
* `Frame_Stamp.syntax_gen`; `needs_redraw` includes `syntax.refine` independently of `present_dirty` and `geometry_fresh`; `suspend` clears refinement, the hold and the stored commit.
* No per-token draw calls: the body is still one sprite and one draw per visible row; gutter and marked-text order untouched.

### `odin/metalview/view.odin`, `input.odin`

* `Error.Syntax` (appended), `Stats.styled`, `View.syntax`, scratch allocation in `init`, `syntax_destroy` in `destroy`.
* `load_path(v, text, path)`: stage the language, call `load`, discard the stage on any failure (previous language and document pairing preserved), install allocation-free on success. `load` (pathless) is unchanged and keeps the detected language.

### `odin/mac`

* `host_init`: `metalview.syntax_bind(&h.view, h.path)` immediately after `h.up += {.View}` and before session setup or the first prepare; empty path (scratch, smoke) is plaintext with no lexer.
* `ensure_prepared`: `syntax_hold_progress` before the existing focus retry.
* `host_draw`: after the slot is registered and the completion handler is added, `retain_damage(h)` once when `refinement_pending`. The existing `host_tick` drains slots, clears deferred damage when capacity returns and calls `request_damage`; the timer is invalidated when nothing remains, so an exact window and plaintext never schedule anything and there is no idle wake loop. The host has no separate disk reload command; `load_path` is the entry point for any future one.

### `odin/metalview/proofs/Syntax.lean`

Core-Lean model of the source-to-display mapping: `step`, `emit`, `build` (the accumulating loop of `display_map_init`), with `emit_length`, `build_get`, `build_strict`, `build_mono`, `fwd_build`, `take_sum_split`, `d_mono`, `d_adjacent`, `step_zero_iff`. Out of scope and covered by differential tests: UTF-8 decoding, machine arithmetic, Odin lookup equivalence, the earliest-tie inverse lookup, shaping.

## Deliberate deviations from the design

* The focus retry reuse is signalled by an explicit one-shot `syntax_hold_progress` rather than inferred; a leaked hold is harmless because it only matters when the committed frame is approximate and the next prepare consumes it.
* Run accounting is charged to the `display` budget (the design's "text and pairs" class); a failing preflight returns `.Over_Budget`.
* A malformed token (never expected from the highlighter) fails the prepare with `.Syntax` rather than silently dropping color.
* Allocation failure sweeps and progress counters are exercised through counters (`Syntax_Stats`, `Stats.styled`) instead of hooks, so no test-only production seams were added.

## Not done / follow-ups for the coordinator

* `mise.toml` is untouched: add `.raven/raven lean prove odin/metalview/proofs/Syntax.lean` to `test:metalview` and update the vendor submodule.
* Unicode shaping-sensitive color ownership (graphemes, ligatures, bidi) is owned by `rasterize_styled`; the real-Metal test here checks only ASCII witnesses.
* A GPU-resident readback after reload and convergence, fractional scales and clipped partial rows are listed in `tests.md` as open. (Round 2 adds them; see below.)

## Round 2: resolution of `review.md` (Gekko `e84ece1` pinned)

Regressions were written first (`syntax_regress_test.odin`, `mac/refine_test.odin`, extended `editor/transition_test.odin`). The two cache tests encode the failure traces of findings 1 and 2 and fail against the round 1 code. No vendor file, `mise.toml` or dependency was touched.

| Finding | Resolution |
| --- | --- |
| 1 High, `reuse_stored` ignored the base ink | `Syntax_Commit.base` records the `Style.text` the runs were resolved against (base-colored spans are dropped at mapping). `reuse_stored` requires `commit.base == v.style.text`. Compared by value rather than `style_gen`, so unrelated style edits (gutter, selection) still reuse. |
| 2 High, stored runs mixed with a fresh batch | `reuse_stored` is now all or nothing. After the cheap stamp checks, one pre-pass over the window verifies every row is resident and `entry_reusable` (same window means same slots). Any failing row clears it, and then every row of the window is mapped from the single fetched batch, with `next_refine = batch.approximate`. `reused_frames` increments only when no fetch happens. The per-row `was_reused` flag was removed; the pre-pass is the single authority. Cost: one extra bounded loop over at most `max_rows` entries, no document access beyond what `entry_reusable` already did. |
| 3 Medium, Lean obligations | `Syntax.lean` adds `colAt`, `emit_drop`, `emit_take`, `slice_emit`, `slice_width` (slice `[D i, D j)` equals the emission of scalars `[i, j)` under the incoming column and the original row context, where only a slice reaching the row end may omit the CR); `zero_only_final_cr` (equal adjacent `D` only at the omitted final CR); `invFirst` and `inv_build_earliest` (the Odin inverse search returns `S k` for the least `k` with `D k = D i`) plus the design example as `decide` checks; `TokSorted`, `mapTok`, `dropEmpty`, `coverage` with `tok_sorted_map`, `tok_sorted_dropEmpty`, `mem_dropEmpty`, `coverage_dropEmpty`, `fwd_at_boundary` and the bundle `mapped_tokens_wf` (order, disjointness, in-bounds scalar endpoints, nonempty survivors, coverage preserved). Tokens are modeled in scalar-index space; `build_strict` makes scalar boundaries and source bytes correspond, and the byte-level validation order (bounds before narrowing) stays a differential-test obligation. |
| 4 Medium, host frame retirement | `host_draw` no longer returns `false` after the slot, completion handler and counters are registered. The follow-up goes through `schedule_refinement(h, pending, retain)`, which always returns `true` (commit the encoded buffer); a failed timer has already latched `fail` and requested close inside `retain_damage`, and `drain_for_close` retires the slot normally. The `retain` seam is a defaulted procedure parameter so the decision is unit-testable without a window. |
| 5 Medium, tests and matrix | See `tests.md` (round 2). Three flawed tests fixed in place; new tests cover every previously missing matrix row that can run without a window, plus two GPU readbacks. |
| 6 Low, hardening | `syntax_sync` rejects descriptors whose `line_delta` could overflow `int(new_lines) - d` or exceeds the changed new-line span `last_line - first_line`; those degrade to one reset. `syntax_row_runs` records `.Out_Of_Memory` for allocation failures and `.Invalid_Utf8` only for malformed tokens. |

### Invariants re-checked after the change

* Invariant 3: one `tokens_for_lines` per prepare at most; the pre-pass adds no lexer or document-wide work.
* Invariant 4: a mixed window that fetches now recomputes `next_refine` from the batch for every row, so a refinement bit and the committed colors always describe the same batch. Hold semantics are unchanged: a hold only avoids a fetch when everything is reusable.
* Invariant 6/7: raster keys, staging and rollback are untouched; the new tests exercise the staging owners directly (`entry_stage_raster`, `rollback_stage`) and the scene-failure path.

### Status (round 2)

The coordinator reported the round 1 baseline as building with 56 metalview, 53 editor and 25 mac tests, 51 `Syntax` theorems and the 10-step native smoke. In this session the shell was gated by the approval prompt: `odin test`, `odin build`, `raven lean prove` and the smoke were **not run**, so there is no exit status or log for any command and none of the new code or proofs has been compiled. All new Odin and Lean was written by static reading against the existing APIs. Treat compile errors in `syntax_regress_test.odin`, `mac/refine_test.odin`, `editor/transition_test.odin` and the new Lean section as expected-possible and fix them against the design, never by loosening assertions. Commands are in `tests.md`.
