# Metal viewport styles: tests

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

**Status: no test, build, proof, model check or replay was executed.** Every `odin`, `mise` and `raven` command in this session was refused pending approval. The files below were written and statically reviewed only. Treat all of them as unverified until the coordinator runs the commands at the end.

## Added or migrated tests

`styles_test.odin` (new):

| Test | Observes |
| --- | --- |
| `test_styles_resolve_precedence_matches_byte_oracle` | All pairs of overlapping marks, with and without a line format, against an independent per-byte ink oracle (token, line color, mark color then opacity). |
| `test_styles_resolve_interior_marks_floor_and_rejects_bad_tokens` | Interior mark bytes floor and drop; interior token endpoints are rejected. |
| `test_styles_path_load_and_bind_headroom` | M−2 path load succeeds to M. M−1 path load fails unchanged while bind succeeds. M refuses both. |
| `test_styles_stale_or_reused_stage_changes_nothing` | A stage invalidated by an engine change, and a reused stage, mutate nothing. |
| `test_styles_phases_walk_catching_up_requery_exact` | 7,000-row Rust: catching up, hold keeps phase and spends nothing, requery, exact; ≤ 1 advance per pass; exact retries do zero work. |
| `test_styles_engine_palette_overrides_and_removed_tags` | Configured override is used; a removed tag adds no ink. |
| `test_styles_marks_color_plaintext_and_store_only_changes` | Plaintext marks color rows; store-only change defeats freshness at an unchanged revision; shaped rows are reused; unchanged store reuses colors and the index. |
| `test_styles_line_format_color_and_opacity_apply_last` | Lowest-ordinal format wins and opacity applies last. |
| `test_styles_composition_change_marks_geometry_stale` | Composition set and clear change freshness without an edit. |
| `test_styles_external_language_change_is_observed` | Engine-side language changes are seen by the view. |
| `test_styles_decoration_allocation_failures_keep_the_old_frame` | Failing-allocator sweep through prepare with decorations: old frame intact, retry succeeds, no leaks. |

Migrated: `syntax_test.odin` and `syntax_regress_test.odin` no longer inspect view lexer internals. The sync test became one fetch per pass. The corrupt-descriptor test now asserts the view ignores `Transition`. Refinement tests assert catch-up passes and the ≤ 1 advance bound. Default palette expectations use the engine colors.

## Round 2 tests (all unverified: never compiled)

`styles_paint_test.odin` (helpers prefixed `pt_`):

| Test | Observes |
| --- | --- |
| `test_paint_line_gutter_and_marker_geometry` | Line background, gutter fill, bar and marker label quads and draws. |
| `test_paint_mark_geometry_is_measured_from_the_shaped_line` | Mark x range equals `caret_at` of the mapped bytes; `min_width`; points. |
| `test_paint_owner_order_and_clipping_follow_canonical_precedence` | Two owners, ordering, clipping to band, content and root. |
| `test_paint_composition_strip_moves_without_an_edit` | Composition strip appears and moves with no revision change. |
| `test_paint_decorated_rows_keep_text_metrics_identical` | Decorated and plain rows have identical shaped metrics. |
| `test_paint_gpu_decorations_order_and_clipping_1x_2x` | Real Metal readback of background, underline and strike ordering and clipping. |
| `test_paint_gpu_composition_and_viewport_clip_1x_2x` | Composition and viewport clipping pixels. |
| `test_paint_gpu_palette_override_and_removed_tag_1x_2x` | Palette override pixels; a removed tag renders as base ink. |
| `test_paint_gpu_vim_shapes_and_a_caret_colored_decoration` | Block, bar and underline caret over decorations; a caret-colored decoration is not mistaken for the caret. |

`styles_history_test.odin` (helpers prefixed `ht_`; `harness_init` gained a trailing `eng_allocator` parameter so the engine allocator is faultable):

| Test | Observes |
| --- | --- |
| `test_styles_engine_and_view_allocator_failures_roll_back` | Failing-allocator sweeps on engine and view allocators: old frame intact, retry succeeds. |
| `test_styles_overlay_allocation_failures_keep_committed_pixels` | Overlay and label allocation failures. |
| `test_styles_encode_reserve_failure_and_styled_frame_retirement` | Encode reserve failure; retirement of styled frames. |
| `test_styles_edits_and_history_match_the_store_oracle` | Edits, undo and redo against a sequential store oracle. |
| `test_styles_window_copies_match_a_linear_oracle` | Index window copies against a linear scan. |
| `test_styles_failed_prepare_keeps_the_focus_hold` | Finding 4. |
| `test_styles_decoration_scratch_is_trimmed_after_a_big_window` | Finding 5. |
| `test_styles_opacity_clamps_and_nonfinite_is_ignored` | Finding 6. |

Quint (`styles.qnt`, rewritten): two owners with precedence, window and decor-copy key, failed pass, hold after a failed prepare, pending tokens and late/latest/failed completion, pending limit, and `never_*` witnesses for non-vacuity. `style_replay/main.odin` drives real production transitions, including a real failing prepare via `hooks.fail_measure_at`.

## Not covered (gaps, not claims)

* Approximate, catch-up and hold-suppression phases are native-only; the model domain is exact.
* Vim right-edge readback is covered only by the existing pure tests.
* Real allocator OOM is not in the model; the sweeps are native.
* No live palette API and no bold/italic faces exist upstream, so neither is tested.
* The window smoke test is the coordinator's.

## Commands for the coordinator (not run)

```sh
mise exec -- odin test odin/metalview -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/metalview-styles-tests
mise exec -- odin build odin/mac -vet -o:speed -out:.raven/emaki-styles-check
mise exec -- .raven/raven lean prove odin/metalview/proofs/Styles.lean
mise exec -- .raven/raven quint check odin/metalview/styles.qnt
mise exec -- odin build odin/metalview/style_replay -vet -vet-packages:main -out:.raven/metalview-style-replay
RAVEN_RUNNER=odin/metalview/style_replay mise exec -- .raven/raven quint test odin/metalview/styles.qnt safe 100 60 12345
```

Also `quint test odin/metalview/styles.qnt`. The old `tests/regression/metal-styles-owned-edit.itf.json` is stale (ITF variables changed) and must be regenerated by the coordinator, as must the Lean and `ownedEditTest` follow-ups.

Keep complete logs under `.raven`. Expect first-run fixes: compile errors in the new Odin files, Lean tactic failures, Quint syntax issues and replay divergences (for example the `damage_gen` count of `load_path`).

## Verification pass (test step)

Neither step could run anything: `odin`, `mise` and `raven` were refused as needing approval, so no compile, test, proof, model check or replay result exists. Round 2 added the tests listed above anyway. If the package fails to compile, fix the new files first (`paint.odin`, `styles_paint_test.odin`, `styles_history_test.odin`, `style_replay/main.odin`), because one compile error hides every test result.

## Round 3 tests (not compiled or run: shell approval was refused)

`styles_strips_test.odin`:

* `test_strips_overlap_resolves_last_present_per_interval`: two owners overlap; three strips partitioned at the actual endpoints, then explicit transparent and explicit zero-thickness winners leave two strips, and a lone zero-thickness underline draws nothing.
* `test_strips_equal_neighbours_merge_and_strikes_resolve_independently`: adjacent equal underlines merge; a later strike does not displace the earlier underline.
* `test_strips_never_leave_their_row_band`: a 255pt underline, a strike and a composition strip on row 1 stay within `[20, 40]`.
* `test_marker_budget_counts_committed_labels_until_publish`: limit set to retained plus committed marker bytes plus 1; replacing the label returns `Over_Budget`, keeps the old label, leaves no fresh or staged bytes; with room it commits.
* `test_label_counters_saturate`: `sat_add`, `label_budget` and `usage_live` at `max(int)`.

Commands for the coordinator: `mise exec -- odin test odin/metalview -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/metalview-r3-tests`, then `mise run test:metalview` and `mise run test:metal-styles`. Pixel readback of these strips stays in `overlay_pixels_test.odin` (coordinator). Not covered: a custom heightmap row shorter than 2pt for the composition strip (the harness has no row-height hook).
