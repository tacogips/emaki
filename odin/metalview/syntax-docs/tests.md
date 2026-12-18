# Tests: incremental syntax color

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

All entries are **written but not executed** in this stage (the shell refused `odin`, `mise` and `lean`). No weakened or removed assertions: existing tests were not edited, and `raster` comparisons in `view_test.odin` (`e.raster.scale`) still type-check against the extended `Raster_Key`.

## Added

| File | Test | Observation |
| --- | --- | --- |
| `odin/editor/transition_test.odin` | `transition_initial_is_zero`, `transition_edit_shapes`, `transition_documented_examples` | Descriptor equals an LF-count oracle for paste, join, split, EOF, CR losing/gaining LF, Unicode, accepted empty edit, and the (4,4,-1) example |
| same | `transition_preserved_on_rejection` | read-only rejection, invalid UTF-8 and empty undo keep the preceding descriptor |
| same | `transition_reset_for_set_doc_undo_redo`, `transition_clone_and_ime_replacement` | reset for identical-byte `set_doc`, undo, redo; no-history replacement; clone copies |
| `odin/metalview/syntax_test.odin` | `test_syntax_palette_is_total_and_opaque` | all 18 tags, opaque, two spot values, unknown tag |
| same | `test_syntax_map_design_example` | `a\t界\r` + LF gives tab run [1,4), CJK [4,7), CR dropped |
| same | `test_syntax_map_drops_empty_default_and_merges` | fenced empty token, unknown tag, touching merge, base-colored gap |
| same | `test_syntax_map_rejects_malformed_tokens` | interior byte, reversed, past end, overlap, unordered, unknown tag with bad endpoints; output left empty |
| same | `test_syntax_map_matches_bytewise_oracle` | every boundary pair/triple on 14 fixtures (tab, CRLF CR, isolated CR, VT, LS, combining, CJK, emoji, ZWJ, RTL, NUL, empty) against an independent byte-wise display oracle; runs sorted, disjoint, in bounds |
| same | `test_syntax_bind_detects_language_by_path` | mixed case `.RS`, `.jsonc`, `.md`, `.TSX`, `.txt`, `Makefile`, empty, bare `rs` |
| same | `test_syntax_plaintext_fast_path_does_no_syntax_work` | zero requests, zero mapped rows, zero styled sprites, empty keys |
| same | `test_syntax_load_path_rebinds_and_failure_keeps_pairing` | identical bytes under another suffix, same-path reload, forced `engine_set_doc` overflow keeps language and text, plaintext releases the lexer |
| same | `test_syntax_sync_invalidates_once_and_resets_on_gaps` | one `invalidate_from` per certified edit, none on retry, one reset for two skipped revisions, resets for undo and redo |
| same | `test_syntax_incremental_colors_match_full_tokenization` | committed runs equal an uncached from-row-0 tokenization mapped through the same display maps, before and after deleting and restoring a comment closer |
| same | `test_syntax_refinement_converges_without_edit_or_reshape` | 7,000-row Rust fixture, opener at row 0, row 6500 visible: approximate first, hold pass does not advance, exact within 4 follow-ups, `shaped` unchanged, single comment run, no request on a pure scale change |
| same | `test_syntax_suspension_clears_refinement` | suspension clears scheduling; resume re-requests instead of reusing approximate runs |
| same | `test_syntax_runs_are_accounted_and_released` | `entry_usage` includes run bytes, usage fits, plaintext rebinding drops styled keys, zero leaked allocations and bad frees (tracking allocator) |
| same | `test_syntax_allocation_failures_leave_the_previous_frame` | allocation sweep 0–59 after staging: old frame intact, retry succeeds, harness teardown clean |
| same | `test_gpu_syntax_colors_match_uniform_witnesses` | real Metal readback at 1x and 2x: styled `fn   12` row vs uniform plaintext witnesses in the keyword and number colors, within 2 byte values, with ink in each region |
| `odin/metalview/proofs/Syntax.lean` | theorems listed in `implementation.md` | see `review.md` for status |

## Open (not covered here)

* Host-level binding and idle behavior through `odin/mac` (timer shutdown, follow-up damage count, focus retry within a real draw, smoke phases) need the host with a window or a new deterministic host seam; the metalview tests cover the same logic below the host.
* Fractional scales, clipped partial rows, selection/caret/IME/gutter readback with colors, reload readback, and exhaustive failure injection for upload, label and scene errors after staging.
* Differential comparison against the Rust highlighter oracle beyond Rust (JSON, Markdown, TypeScript colored rows).
* Unicode shaping fixtures for color ownership (belongs with `text.rasterize_styled` tests).

## Commands (run from the checkout root, foreground, full logs under `.raven/`)

```
mise exec -- odin test odin/editor -vet -out:.raven/editor-test > .raven/syntax-editor.log 2>&1
mise exec -- odin test odin/metalview -vet -out:.raven/metalview-tests > .raven/syntax-metalview.log 2>&1
mise exec -- odin test odin/mac/sync -vet -out:.raven/mac-sync-tests > .raven/syntax-sync.log 2>&1
mise exec -- odin test odin/mac -vet -out:.raven/mac-tests > .raven/syntax-mac.log 2>&1
mise exec -- odin build odin/mac -vet -o:speed -out:.raven/emaki > .raven/syntax-build.log 2>&1
mise exec -- .raven/raven lean prove odin/metalview/proofs/Syntax.lean > .raven/syntax-lean.log 2>&1
```

Status of every command: **not run**. The metalview, mac and build commands additionally require the vendor update that provides `text.Color_Run` and `text.rasterize_styled`. The GPU test requires Metal access.

## Verification stage status (test node)

* **Executed: nothing.** In this stage `mise exec -- odin test odin/editor ...` was again refused by the sandbox approval gate (the command was not run, so there is no log and no exit status). The same applies to every command listed above; none was attempted via a sandbox override.
* **Dependency check:** `grep -rn "Color_Run\|rasterize_styled" vendor/gekko/text` finds no match, so `odin/metalview`, `odin/mac` and the build cannot compile until the coordinator updates the Gekko submodule. `odin/editor` does not depend on it and is the first thing to run.
* **Static check of `proofs/Syntax.lean`:** the only `sorry`/`axiom` text is in a header comment; no proof was checked by Lean.
* **No test was added, weakened or removed in this stage**, and no production code was changed. Any compile or assertion failure from the commands above is unreviewed and should be fixed against `design.md`, not by relaxing the tests.
* **Run order:** editor tests, then the Lean proof, then (after the vendor update) metalview, mac/sync, mac, build. The GPU test also needs Metal access.

## Round 2 (review findings 1, 2, 5, 6)

Status: **written, not run** (shell commands were gated in this session; no exit status or log exists). Expected counts after a clean build: editor 53 + 2, metalview 56 + 13, mac 25 + 2, plus the 10-step native smoke. Existing assertions were kept; three flawed tests were corrected in place (below).

### Regressions that fail on the round 1 code

| Test | Failure trace |
| --- | --- |
| `test_syntax_set_style_base_ink_recolors_stored_runs` | Ink set to the keyword color drops keyword runs, and setting it back at the same revision, window and font must restore them; round 1 reused the stored runs both ways. Each step also compares every row with an uncached tokenization. |
| `test_syntax_mixed_reuse_never_publishes_stale_approximate_rows` | 7,000 Rust rows, opener at row 4000, window at row 5000. Labels on, labels off with one-row scroll, then labels on with a focus hold: kept rows and a label-less fresh row. Round 1 incremented `reused_frames` while also fetching and mixed approximate and exact rows. The test asserts no reuse count change and that the committed rows are all exact (refinement off) or all approximate (refinement on). |
| `test_refinement_scheduling_failure_still_commits_the_encoded_frame` (mac) | A failing follow-up timer returns `true` from the scheduling step, calls the retain procedure once and latches `failed`; exact rows make no call. |
| `test_syntax_sync_rejects_corrupt_descriptors` | `min(int)` delta, delta above the span, reversed span and past-the-end span each produce exactly one reset and no invalidation, and colors still match. |

### Corrected tests

* `test_syntax_sync_invalidates_once_and_resets_on_gaps`: the failed-then-retried prepare is now real (scene failure from `hooks.fail_measure_at` after synchronization), asserting one invalidation after the failure and still one after the retry.
* `test_syntax_allocation_failures_leave_the_previous_frame`: asserts at least one injected failure and one failed prepare, and exactly one invalidation and no reset after retry.
* `test_syntax_incremental_colors_match_full_tokenization`: edit results and every prepare are asserted; no silent break.
* `test_gpu_syntax_colors_match_uniform_witnesses`: splits inside the ink-free spaces (byte 3), compares all four channels, adds 1.25 by 1.5 independent scales.
* `editor/transition_test.odin`: the invalid UTF-8 rejection now asserts `Invalid_Utf8`.

### New matrix coverage

| Matrix row | Tests |
| --- | --- |
| Engine transitions | `transition_preserved_on_allocation_failure` (sweep, previous descriptor and revision preserved, retry publishes), `transition_preserved_on_revision_overflow` (edit, set_doc and undo at `max(u64)`). |
| Incremental differential | `test_syntax_incremental_differential_all_languages`: JSON, Markdown, TypeScript and Rust; delete/restore, aligned shift, same-count edit, unaligned break, two skipped revisions (one reset, no invalidation), undo and redo (one reset each), against uncached `tokenize_line` from row zero. |
| Progress and idle | `test_syntax_removed_opener_reconverges_within_the_work_bound`: first convergence in 2 to 4 requests, per-request hits plus misses at most `B` plus window rows, opener removal reconverges and recolors as code, scroll-back is exact immediately, residency bounded. Late completion not clearing refinement: GPU test below. |
| Mapping and geometry | `test_syntax_color_leaves_geometry_identical_to_plaintext`: tabs, CRLF, CJK, emoji, combining mark and blank row; text, stops, metrics, pairs, sprite size, caret positions, display lookups, draw baselines and clips equal the plaintext view. |
| Cache and failure | `test_syntax_run_key_preflight_reports_over_budget` (limit equal to the plaintext total, tracking allocator, no leak, plaintext still serves), `test_syntax_scene_failure_after_staging_keeps_the_old_frame` (rows, runs, usage, sprite, no staged owner, no leak, retry correct), `test_syntax_identical_runs_in_other_storage_reuse_the_sprite` (equal contents reuse, changed runs stage an owned copy that rollback drops), `test_syntax_selection_and_scale_changes_do_not_request_tokens`, `test_syntax_many_tokens_make_one_body_draw`. |
| Real Metal differential | `test_gpu_syntax_selection_and_clip_match_witnesses` (select-all, viewport clipping the second row, gutter independence, 1x and 1.25 by 1.5), `test_gpu_syntax_convergence_and_reload_readback` (approximate frame read back, completion does not clear refinement, converged frame equals a plaintext comment-color witness over the whole target including gutter, approximate differs, reload to plaintext equals a fresh plaintext view). Missing GPU access leaves these open. |

### Still open

* Host-level (`odin/mac`) timer shutdown, follow-up damage counts and smoke phase tests need a window or a larger host seam; only the scheduling decision is unit-tested.
* IME caret and underline, backward selection geometry and LF markers are covered by the plaintext-parity test only at the line and draw level; pixel-level IME readback is not added.
* Scale 2 fractional witnesses beyond 1.25 by 1.5, and Unicode shaping ownership (owned by `rasterize_styled`).
* Lean: the round 2 theorems were written without a Lean run; the audit line must be re-read (expect more than 51 theorems and only `propext`, `Classical.choice`, `Quot.sound`).

### Commands (foreground, full logs under `.raven/`)

```
mise exec -- odin test odin/editor -vet -out:.raven/editor-test > .raven/syntax-editor.log 2>&1
mise exec -- .raven/raven lean prove odin/metalview/proofs/Syntax.lean > .raven/syntax-lean.log 2>&1
mise exec -- odin test odin/metalview -vet -out:.raven/metalview-tests > .raven/syntax-metalview.log 2>&1
mise exec -- odin test odin/mac/sync -vet -out:.raven/mac-sync-tests > .raven/syntax-sync.log 2>&1
mise exec -- odin test odin/mac -vet -out:.raven/mac-tests > .raven/syntax-mac.log 2>&1
mise exec -- odin build odin/mac -vet -o:speed -out:.raven/emaki > .raven/syntax-build.log 2>&1
```

Then the 10-step native smoke as the coordinator ran it. Every command above is **not run** by this stage.
