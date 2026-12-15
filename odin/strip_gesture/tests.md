# strip_gesture test results and limitations

## Status

The coordinator ran `mise run test:gesture` after the host order fix
(exit 0, `.raven/co-gesture-r2.log`) and again with the regressions
(exit 0, `.raven/co-gesture-r3.log`). Both native builds passed 55 tests.
The replay package also passed all eight tests directly (exit 0,
`.raven/co-r3-replay.log`). Raven audited 80 Lean theorems, replayed 11
named traces and 100 generated traces, and Quint checked 1,000 samples.
The Rust comparison matched 7,232 transitions and 16,384 placement choices
in each build. This gate exercises a headless host.

## Round 2 changes

* Down order now matches `view/pan.rs:128-174`: only `Gliding && over` is
  observed before eligibility; `active` is Pending, Panning or Gliding; a refused
  gate then calls `observe_down`. A different down in Pending or Panning cancels
  without reclaiming that event, with `owned` preserved. When a glide was
  interrupted first, that `Settle` outcome is the reported result.
* `gesture.qnt`: `doDown`, `claimOk`, `gateOk` updated; `gateOk` asserts the
  cancel-no-reclaim rule. `cancelTest` gains Alt+Left over the strip with
  `other == false` during Panning and Pending.
* `replay/main.odin`: `apply_down` as above; `apply_up` always calls
  `sg.up_on_up(..., i.replaying)` and records `obs.consumed`.
* `independent_test.odin`: `host_down` as above; glide-rejection test asserts
  bit-equal non-mutation.
* The minimized `tests/cancel-no-reclaim.itf.json` starts a pending Right
  drag and sends Alt+Left. The driver and the replay unit test both check
  cancellation with the Right release still owned. Native tests also cover
  a moving drag and a glide interrupted over chrome or over content.

## What was added

`independent_test.odin` (new, package `emaki_strip_gesture`). It reuses only the
small fixtures of `gesture_test.odin` (`new_drag`, `axis_at`, `expect_out`,
`do_begin`, `panning_at`, `nan32`, `inf32`, `right_trigger`) and otherwise carries
its own references, written from design.md rather than from the implementation.

| Kind | Test | What it checks |
| --- | --- | --- |
| Differential | `test_indep_velocity_matches_exact_reference` | 6000 random sample pairs against an f64 reference for the 50 ms pause, zero below 50, cap at 8000, bad spans. A middle sample must be ignored. Cases within 1e-3 of 50 or 8000 are skipped because f32 rounding may land on either side. Asserts the generator hit the zero and capped branches. |
| Differential | `test_indep_tracking_matches_reference_model` | 300 random drags over scales 1, 2 and 0.5 against an f64 anchor and rebase model. Later axis values are randomized and must be ignored. Compares each `Set_Visual`, the camera and the latched anchors, scale and max. Asserts more than 100 overshoots. |
| Differential | `test_indep_glide_matches_closed_form_and_settles_once` | Six glides (free, negative, both bounds, nonzero lower bound, slow, on the bound) against the closed form at 60 Hz. Checks per-frame position and speed within tolerance, monotone travel, bounds, finite state, conservation of the initial projected rest, one settlement and `Stopped` afterwards. |
| Boundary | `test_indep_velocity_time_and_speed_edges` | The pause equals 50 ms exactly and one f32 above and below. Speed exactly 50 and one f32 below, both signs. Cap at and beyond 8000, an f32 overflow difference, equal and reversed times, one and zero samples, a release earlier than the last sample. |
| Boundary | `test_indep_history_window_edge_is_inclusive` | A sample exactly 100 ms old is kept and one f32 older is evicted. |
| Boundary | `test_indep_threshold_is_euclidean_and_inclusive`, `test_indep_threshold_normalization` | 3-4-5 against threshold 5 and the next f32 above, for move and for release alone. Negative, NaN and infinite thresholds. Re-init drops all state. |
| Boundary | `test_indep_glide_dt_rules` | Zero, negative, NaN and infinite dt make no progress. Large dt equals the 1/30 cap. Five malformed glides are rejected without mutation. |
| Boundary | `test_indep_hit_edges_and_degenerate_rects`, `test_indep_overview_transform_values` | Half-open edges one f32 either side, empty, reversed and nonfinite rectangles, far-edge overflow, ordered overlap, the 45% example (495, 270, 374.85), overview basis and display round trip, zero zoom, an overflowing conversion, maximum u64 camera. |
| State machine | `test_indep_cancel_and_deactivate_table`, `test_indep_observe_down_table`, `test_indep_begin_and_move_outside_active_phases`, `test_indep_release_ownership_table` | Every phase against cancel, deactivate, every button with both strip flags for a down, busy begin, move outside active phases, and every optional button with the outside flag for an up. Checks that the trigger exists exactly in Pending and Panning, that a glide exists exactly in Gliding, that a repeat is a no-op and that a busy call changes nothing. |
| Integration | `test_indep_host_click_replay_and_drop`, `test_indep_host_pointer_leaves_pane_and_id_extremes` | The documented host sequence (down gates, claim, placement decision, physical up, release) for a plain click, then changed epoch, camera, animation and clip. IDs 0 and max(u64), top and bottom edges, cached release target ignored, sticky movement. |
| Integration | `test_indep_host_drag_glide_wheel_and_foreign_down`, `test_indep_host_second_button_cancels_held_drag_and_keeps_up`, `test_indep_trigger_modifier_exactness` | A drag into a glide with the exact start state `{590, 5120, 0, 1200}`. An off-strip down leaves it running. Wheel takes it once with no stale settle. The right up is still consumed once afterwards. A second button cancels once and is not claimed. All 48 button and modifier combinations. The gate truth tables. |
| Allocation | `test_indep_no_allocator_use_on_any_path` | 20000 hostile events (NaN, infinities, F32_MAX, out-of-order and nonfinite times) over the whole public surface with tracking allocators on both `allocator` and `temp_allocator`. Expects zero allocations and frees, no bad frees, and trigger and glide presence to match the phase after every event. |

## Limitations

* The differential references share the design's formulas, so an error in the
  design itself would not be caught. The Rust comparison belongs to the
  coordinator.
* The glide test tolerance (0.05 position, 1e-3 relative speed) allows for f32
  accumulation over about 150 frames. If it fails by a small margin, check
  rounding before suspecting the implementation.

## Commands to run (foreground, repository root)

Full gate: `mise run test:gesture` (runs `parity:gesture` and `verify:gesture`).
The replay test needs `-vet-packages:main` because `-vet` otherwise fails inside
`vendor/raven/quint-odin`.

```sh
mise run test:gesture
mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_gesture --forbid vendor/gekko
mise exec -- odin test odin/strip_gesture -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-gesture-tests
mise exec -- odin test odin/strip_gesture/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-gesture-replay-tests
mise exec -- odin build odin/strip_gesture/replay -vet -vet-packages:main -out:.raven/strip-gesture-replay
mise exec -- .raven/raven lean prove odin/strip_gesture/proofs/Gesture.lean
mise exec -- .raven/raven quint check odin/strip_gesture/gesture.qnt
mise exec -- quint test odin/strip_gesture/gesture.qnt --main gesture --match 'Test$'
RAVEN_RUNNER=odin/strip_gesture/replay mise exec -- .raven/raven quint test odin/strip_gesture/gesture.qnt safe 100 60 12345
```

To run only the new tests: add `-define:ODIN_TEST_NAMES=emaki_strip_gesture.test_indep_...`
(comma separated) to the first `odin test` command.
