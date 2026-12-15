# Bento grid test report

## Coordinator verification

`mise run verify:bento-grid` passed the 77-theorem Lean audit, 8 directed
traces, 100 generated trace replays, 5 negative tests and 1,000 model runs.
The original 26 native tests passed both build modes. A subsequent six
integration tests also passed in both modes. The grid remains headless.

The read-through checked these things by hand:

- Drop table against `project_rows`: all four placements, with a single or a full anchor row, after removing the dragged id.
- Half-open hit edges and the gutter and gap misses.
- Session precedence: idle, then stale revision, then stale token, then wrong mode.
- Atomicity: every mutation stages and swaps only after validation.
- Allocation: `grid_move_pointer` uses only preallocated `preview` storage.
- `-vet` risks: shadowing, unused names, and `@(private)` scope.

## Existing coverage (`grid_test.odin`, `replay/replay_test.odin`)

| Area | Tests |
| --- | --- |
| Rust ports | `test_rust_drop_and_visibility`, `test_rust_normalize_splits_wide_rows_and_appends_missing`, `test_rust_classify_zones` |
| Exhaustive differential against an array oracle | `test_exhaustive_drops_match_oracle`, `test_drops_keep_non_dragged_sequence_and_hidden_order`, `test_dirty_imports_match_oracle_and_are_idempotent` |
| Corrections and atomicity | `test_drop_and_visibility_rejections_are_atomic`, `test_hidden_partner_fallback`, `test_hide_show_restores_position_after_moves`, `test_hide_everything_is_legal` |
| Hit zones and thresholds | `test_classify_exact_thresholds_and_invalid_input` |
| Frame | `test_wide_frame_rects`, `test_narrow_frame_rects_and_round_trip`, `test_invalid_metrics_are_rejected_atomically`, `test_empty_frame_has_zero_height` |
| Interaction | pointer flow, pointer rejections, keyboard directions, unchanged commit, external edit, counter exhaustion |
| Capacity and allocation | `test_capacity_and_output_bounds`, `test_init_failure_unwinds_every_partial_allocation`, `test_warm_pointer_moves_do_not_allocate` |
| Replay | good trace, one-field mutation per step, rejected-operation streams, empty and malformed traces |

## Added in `integration_test.odin`

| Test | What it adds |
| --- | --- |
| `test_frame_matches_independent_geometry_model` | Checks the full cell rectangles and total height of the frame against a separate straight-line geometry model. It covers the 5 row shapes of 4 ids, all 16 hidden subsets, and wide, narrow-by-width and forced-single modes (240 cases). Each case also begins a pointer drag at every cell center and checks the dragged id and that the ghost starts on the cell rectangle. |
| `test_pointer_hit_edges_second_anchor_and_grab_offset` | Left and top edges hit, and right and bottom edges miss. It covers the gutter miss, the vertical-gap miss and the dragged-only row. It checks that a pair row anchors on its first candidate wherever the pointer is. It checks that a second anchor appears once card 1 is dragged, with the left/right halves. It checks that an unchanged commit keeps the revision and that a regrouping commit changes it. It also checks that the ghost keeps the grab offset outside the grid and at negative coordinates. |
| `test_extreme_ids_through_keyboard_and_pointer` | Uses ids 0, 2^63 and the u64 maximum in a keyboard Left_Of drop, then drags id 0 by pointer. |
| `test_dirty_import_hide_drag_show_end_to_end` | Loads a dirty import, hides an id, runs a pointer drag with a preview, and then checks the projected placeholder rect. The hidden id keeps its place through the drag. The flat order is conserved, and showing the id restores its retained position. |
| `test_geometry_overflow_load_is_atomic` | Rejects an f32 overflow in stacked heights and rejects NaN or zero heights. A failed load leaves the previous grid, or an empty one, untouched. |
| `test_every_edit_and_query_path_is_allocation_free` | Runs 200 rounds of load, metrics, drop, visibility, preview, keyboard drag, row exports, catalog and view. It requires zero allocations from the grid allocator and from the temp allocator, and leak-free teardown. |

## Not covered, and limitations

- **Rust fixtures:** No fixtures were generated from the original Rust crate, because there was no cargo run and no network. The array oracle in `grid_test.odin` is an independent exhaustive reference that stands in, as the design allows.
- **Release and speed builds:** Allocation counting is asserted in the test build only. The speed build is still requested in the acceptance block.
- **Lean, Quint and replay:** `proofs/Grid.lean`, `grid.qnt` and `replay/` were not run. The implementer flagged the likeliest first-run failures:
  - Lean lemma and tactic names.
  - Quint syntax in the directed runs.
  - Hand-traced expected values in the Quint runs and the replay good trace.
- **Hand-computed expected values:** Expectations in the new tests were computed by hand. A mismatch on first run may be a typo in the test rather than in the package.
- **`grid_load`:** It takes no expected revision, because it is the catalog replacement operation. It retires a session only when it changes the layout.

## Exact commands

Run from the repository root, with the toolchain approved. Outputs go under `.raven`.

Focused Odin tests:

```sh
mkdir -p .raven/bento-focus
odin check odin/bento_grid -no-entry-point -vet
for mode in none speed; do
  odin test odin/bento_grid -vet -o:$mode -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/bento-focus/grid-$mode
done
odin test odin/bento_grid/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/bento-focus/replay-tests
```

To run one new test, add `-define:ODIN_TEST_NAMES=emaki_bento_grid.test_frame_matches_independent_geometry_model` to the `odin test` line.

Full acceptance (Lean, Quint, ITF replay, deps check) is the foreground block at the end of `design.md`, reproduced in `implementation.md`. It writes `.raven/bento.*/verify.log` and a final `exit=` line. A missing `exit=` line means the run is inconclusive.
