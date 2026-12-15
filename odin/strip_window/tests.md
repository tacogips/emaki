# strip_window test report

## Coordinator verification on macOS

- `MTL_DEBUG_LAYER=1 mise run test:strip-window` passed 35 tests in both default and optimized builds, including 1x and 2x GPU readback.
- `mise run verify:strip-window` passed 9 driver tests, 11 named traces and 100 generated traces with no leaks or invalid frees. The Lean audit checked 155 theorems. Quint found no violation in 1,000 samples of up to 60 steps with seed 12345.
- `mise run smoke:strip-window` passed 14 checks on a real Metal window with editor and drawing panes. The run completed all 35 submissions with no abandoned work or live slots. Frame counts vary with timing.

The replay uses pixel-only changes for descriptor suspension. The separate
`logical_resume_invalidates_geometry_and_requests_a_frame` test checks logical
bounds changes, which also invalidate measured content. These checks cover
the host and lifecycle. The controller has a separate review and verification suite.


Every check the previous step marked "unchecked" is still unchecked: `proofs/Window.lean`,
`window.qnt`, the replay tests, `gpu_test.odin` pixel probes and the `--smoke` run.

## What was added: `independent_test.odin`

All tests are headless and use the fakes from `testsupport_test.odin`. No AppKit, no device.

| Test | Kind | Evidence |
| --- | --- | --- |
| `lifecycle_differential_against_shadow_ledger` | differential | 300 seeds × 80 steps of random `lc_*` operations. A shadow ledger kept only from return values and before/after copies checks created/released, ack, monotone demand and incarnation counter, fresh incarnation above all earlier ones, exact abandon counts, idempotent reconcile, stale and duplicate completion leaving the state byte-identical, no return to Live, and `lc_invariants` after every step. |
| `closed_lifecycle_refuses_every_admission` | boundary | After close nothing is admitted and state is unchanged. The frame in flight still retires, then drain and teardown succeed once. |
| `lifecycle_counters_fail_without_wrapping` | boundary | `demand`, `gen`, `dsc` and `next_inc` at `max(u64)` fail the host without wrapping. Zero epoch is refused. |
| `lifecycle_rejects_out_of_range_and_stale_stamps` | boundary | Encode without or after a stale stamp, out-of-range slot indexes, cancel without retry fails the host. |
| `suspended_drawing_waits_for_a_valid_resize` | boundary | Zero extent requests no paint. The first valid size requests exactly once. |
| `text_cache_keys_hits_and_pins` | boundary | Key components (text, size, color, per-axis scale) each give a distinct entry. A hit returns the same stable address. Over-unpin and bad slots are ignored. Japanese text is used. |
| `text_cache_pinned_entries_are_never_evicted` | boundary | Pinned entries return `Busy` and the rejected sprite is destroyed at once. Eviction is LRU among unpinned entries. |
| `text_cache_byte_limits_and_backend_failure` | boundary | Hard limit gives `Limit`, the byte budget gives `Busy`, backend refusal gives `Failed`, invalid slot is refused. Byte totals stay exact. |
| `text_cache_init_rejects_bad_configuration` | boundary | Bad limits and missing procedures are refused. Reinit of a live cache is refused. Destroy twice is harmless. |
| `text_cache_allocation_failure_leaks_nothing` | allocation | The n-th allocation after construction fails for n = 0..11. Every failure returns `Allocation` with no entry, zero bytes, zero pins and `made == destroyed`. |
| `warm_cache_and_pins_across_two_slots` | integration | A warm frame shapes nothing. Two frames in flight pin independently and release in either order. A scale change is a new key. Obligations balance. |
| `destroy_releases_every_child_and_sprite_exactly_once` | integration | Every child is destroyed once, every sprite is destroyed, a second teardown and a late completion do nothing. |
| `many_idle_ticks_with_resize_and_blur_request_no_extra_paint` | integration | Blur and refocus coalesce to at most one display request. 5000 ticks and timers add none. |

Existing `host_test.odin`, `accounting_test.odin`, `gpu_test.odin` and `replay/replay_test.odin`
were read but not changed.

## Assumptions to confirm on first run

* The two integration tests that count cache hits and misses assume that `canvas_text` and
  the compose headers go through `tc_get` in `host_begin_attempt` (seen in `canvas.odin:147`)
  and that `host_complete` unpins (seen in `compose.odin:183`). A failure in
  `warm_cache_and_pins_across_two_slots` is more likely a wrong assumption about metric
  handling in `host_resize` than a production bug.
* `destroy_releases_every_child_and_sprite_exactly_once` assumes `host_destroy` destroys the
  text cache so that `made == destroyed`.
* If `lc_invariants` fails in the differential test, read the printed seed, step and op first.
  The driver only issues operations through the public `lc_*` procedures and never leaves a
  slot `Reserved`, so a failure points at the lifecycle or at an invariant that is too strict.
* The pre-existing note from the previous step still applies: `host_test.odin` uses `Host` and
  `Counters` field names written from memory, and `gpu_test.odin` assumes 320-point columns,
  an 8-point gap and a 24-point header.

## Not covered

* GPU pixels, native hooks, Metal validation and the `--smoke` run need a graphical Mac and
  belong to the coordinator.
* Lean and Quint are not re-run. The lifecycle differential test is the independent check on
  `lc_*` that does not depend on `window.qnt`.
* Allocation failure is injected only in the text cache. Host initialization already has
  `init_unwinds_at_every_allocation`.
* No fuzzing of the strip controller itself, which has its own package tests.

## Commands to run (repository root)

Focused, in order. Record the exit status and the full log path of each.

```sh
mkdir -p .raven/strip-window-tests
mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window \
  -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true \
  -out:.raven/strip-window-tests/none 2>&1 | tee .raven/strip-window-tests/none.log
mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window \
  -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true \
  -out:.raven/strip-window-tests/speed 2>&1 | tee .raven/strip-window-tests/speed.log
# One test while fixing: add -define:ODIN_TEST_NAMES=emaki_strip_window.lifecycle_differential_against_shadow_ledger
```

The full handoff block, with the run-name correction from `implementation.md`, is in
`design.md` under "Coordinator verification handoff".

## Round 2: `round2_test.odin` (not yet compiled or run)

The round 2 sandbox refused every shell command, so these tests were written but never built.
Expected values are literals.

| Test | Covers |
| --- | --- |
| `latched_close_discards_retained_work_before_it_is_delivered` | finding 1: a close latched with a retained up and an action discards both; the child sees nothing |
| `blur_and_resize_invalidate_a_queued_replay_before_it_runs`, `latched_resize_invalidates_hits_before_a_replay` | finding 1: blur and resize run before the retained up, so no stale click reaches the child |
| `replay_up_carries_its_own_modifiers` | finding 6 |
| `other_button_down_does_not_cancel_or_retarget_a_held_child_sequence`, `stale_geometry_reaches_the_controller_as_an_in_strip_press` | finding 6 |
| `destroy_blurs_the_focused_child_before_releasing_it`, `destroy_refuses_while_busy_and_with_an_unfinished_slot`; `nested_dispatch_is_rejected_and_close_is_latched` (extended) | finding 2: reentrant close and destroy |
| `early_completion_before_reconcile_charges_once_and_late_reconcile_is_inert`, `gpu_error_completion_retires_and_fails_the_host` | early completion and GPU error |
| `closing_a_pane_with_an_inflight_custom_op_defers_its_destroy`, `custom_op_is_retired_on_compose_failure_and_on_abandoned_encode`, `custom_op_is_retired_when_gekko_never_commits_the_attempt` | finding 9: slot ownership of pane state and custom operations |
| `frame_events_request_no_damage_and_failed_attempts_request_no_animation`, `animation_requests_the_next_frame_only_after_encode`, `permanent_compose_failure_cancels_the_wheel_wake` | finding 3: glide and animation pacing, wake cancellation |
| `focus_changes_repaint_and_blur_is_delivered_once`, `blur_drops_and_counts_a_pending_replay`, `nested_blur_then_gain_is_not_lost`, `unmounted_focus_is_retained_but_suppressed_and_restored` | finding 4 |
| `exhausted_counters_fail_atomically_and_never_wrap` | finding 7: overflow of gen, dsc, demand, created and wakes |
| `blur_during_pending_wheel_cancels_the_wake_and_keeps_one_settlement` | wheel ownership across blur |

`replay/replay_test.odin` adds literal scenario tests (`test_wheel_deadlines_literal`,
`test_release_variants_decide_replay_delivery`, `test_scenario_inputs_are_validated`) and ITF-level
mutation checks: `test_good_hand_derived_trace_replays_without_leaks`,
`test_mutated_rows_fail_at_the_intended_row_and_field` (21 single-field mutations of the init row and
later rows, each required to fail with `State_Mismatch` at that row and field with the expected and
actual text) and `test_malformed_rows_are_rejected_with_the_right_kind` (missing, extra and
mistyped fields, unknown tag, repeated init, out-of-range slot).

## Round 2 test-step status

Nothing was compiled or run in this step either. The sandbox required approval for every shell command
(`mise exec`, `odin check` and a direct `odin` call all stopped at the approval prompt), so the
verdict is **unverified**, not passing.

What was done instead is a static check of `round2_test.odin`. Every production and test-support symbol
it uses was found with the expected name: `host_dying_count`, `find_rec_any`, `host_reconcile_focus`,
`host_leave`, `host_close_pane`, the `Counters` fields `replays_dropped`, `timer_services`,
`focus_calls` and `stale`, `Host.pend_gain`, `win_capture`, `child_cap`, `Custom_Probe.retired`,
`Probe.fail_draw`, `rig_draw`, `rig_finish`, `rig_ready`, `pointer_events` and `tc_pin_count`. This is a name
check only. It does not show the code compiles under `-vet` or that the tests pass.

Assumptions most likely to fail on the first run (treat a failure here as a wrong assumption first):
* `host_focus(h, false, …)` bumps `lc.demand` and requests exactly one display.
* A right-click press and release yields exactly two child pointer events with the stated modifiers.
* `host_close_pane` with an in-flight custom op leaves `find_rec_any >= 0` until `host_complete`.
* `lc_tick` with `wakes == max(u64)` and `deferred` fails the lifecycle without a wake.
* The 150 ms wheel settlement delay in `blur_during_pending_wheel_cancels_the_wake_and_keeps_one_settlement`.

Commands for the coordinator (repository root, `MISE_JOBS=2`):

```sh
mkdir -p .raven/strip-window-tests
MISE_JOBS=2 mise exec -- odin check odin/strip_window -vet -strict-style -no-entry-point
MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window \
  -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true \
  -out:.raven/strip-window-tests/none 2>&1 | tee .raven/strip-window-tests/none.log
MISE_JOBS=2 mise exec -- odin test odin/strip_window/replay -vet \
  -out:.raven/strip-window-tests/replay 2>&1 | tee .raven/strip-window-tests/replay.log
```

Record the exit status and log path of each. Fix compile errors in `round2_test.odin` and
`replay/replay_test.odin` first, since neither has ever been built.

## Round 3 test-step status

Nothing was compiled or run. As in round 2, every `mise exec` and `odin` call stopped at an approval
prompt, so the verdict is **unverified**, not passing. I changed no source in this step.

Static check of `gpu_matrix_test.odin` and the round 3 `host.odin` focus-latch fix against the sources.
These checks found no mismatch, but they are name and signature checks only:
* Every symbol used exists with a compatible signature. This covers `Image`, `Gpu_Text`, `gpu_text_make`,
  `gpu_text_destroy`, `render_offscreen`, `near`, `bytes_of`, `PANE_FILL`, the compose color and title
  constants, `Probe` (`logs`, `host`, `label`), `probe_ops`, `tc_pin_count`, `Registration`,
  `Metrics_In`, `Host_Config.clip` (`Maybe(gest.Rect)`) and the `strip.cmd_*` constructors.
* The gekko text calls match the vendor signatures: `line_init`, `rasterize`, `Bitmap.pixels/stride/width/height`
  and `painter_init`.
* `pixel`, `count_near`, `ink_count` and `fixture_*` are defined only in this file, so no redeclaration clash.

Assumptions most likely to fail on the first run:
* The 24-point header height and the `> 500` focus-header pixel threshold in `offscreen_focus_change_moves_the_focus_header`.
  The scale-2 header is 48 rows, so the threshold may need tuning against the real third-width geometry.
* The `Probe` body label "本文" is drawn inside the pane. The interior sample at (third/2, 450) could land
  on glyph ink. Move the sample if that fails.
* Stack divider pixels appearing after `cmd_consume_right_into_focused` at `now = 5`, and overview colors
  appearing within 60 renders at a fixed host time.
* The reference-ink bounds (`ink` within a third to 3x of the shaped mask) and `beyond == 0` assume the title
  is not clipped or shifted by the header inset.
* `host_resize` is called before panes are added, so no initial layout may be observable until the first render.
* `ink_count` counts any pixel with all channels above 180, so a divider pixel `{0.52, 0.55, 0.63}` (about 133 to 161)
  is excluded, but a bright focus indicator would not be.

Commands for the coordinator (repository root, `MISE_JOBS=2`):

```sh
mkdir -p .raven/strip-window-tests
MISE_JOBS=2 mise exec -- odin check odin/strip_window -vet -strict-style -no-entry-point
MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window \
  -o:none -out:.raven/strip-window-tests/none 2>&1 | tee .raven/strip-window-tests/none.log
MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window \
  -o:speed -out:.raven/strip-window-tests/speed 2>&1 | tee .raven/strip-window-tests/speed.log
# focused: ODIN_TEST_NAMES=emaki_strip_window.offscreen_asymmetric_rounding_and_title_ink,... (comma separated)
```

Then run the unchanged replay and Quint checks from the round 2 section. Report the exit status and the
complete log path for each.

## Round 4 additions (review-r3.md item 2)

| Gap | Test | File |
| --- | --- | --- |
| Example pane pixels | `offscreen_example_panes_render_real_content`: editor background, seed ink, caret, typed-character pixel change through `host_key`, canvas background, a dragged rectangle changing only canvas-column pixels (`canvas_shapes == 1`) | `example/gpu_test.odin` (own offscreen harness; the root `_test` helpers cannot be imported without a cycle) |
| Rendered header differences | `mask_diff` of the title boxes of two plain headers (different Japanese titles) in `offscreen_asymmetric_rounding_and_title_ink`; focused vs plain header band in the example test; focus bands come from delivered placements | `gpu_matrix_test.odin`, `example/gpu_test.odin` |
| Outside-clip colors | Every pixel beyond a 2 px margin outside the fractional clip must equal the clear color (`count_not_near == 0` in four bands) | `gpu_matrix_test.odin` |
| Example units | `parse_cli_accepts_only_smoke_once`, `editor_pane_edits_undoes_and_survives_unmounting`, `editor_pane_pointer_capture_and_blur`, `canvas_pane_draws_a_shape_and_undoes_it` | `example/example_test.odin` |
| External consumer | `public_api_drives_a_host_end_to_end`, `rejected_registration_stays_with_the_caller`, `close_request_is_orderly_and_final` (separate package, exported API only) | `consumer/consumer_test.odin` |
| Interaction | `divider_drag_resizes_a_stack_and_ends_with_the_press`, `overview_header_drag_reorders_and_suppresses_the_click`, `pinch_enters_and_exits_overview`, `option_left_pans_and_replays_a_click_with_its_modifier`, `middle_press_is_not_a_pan_by_default`, `custom_trigger_list_replaces_the_defaults`, `disabled_triggers_never_pan_or_replay`, `fast_pan_glides_and_a_wheel_takes_the_glide_over`, `cache_busy_defers_the_attempt_until_a_slot_completes` | `interaction_test.odin` |

Everything in this table was written without a working shell and has not been compiled or run
(see `implementation.md`, Round 4). Extra commands for the coordinator:

```sh
MISE_JOBS=2 mise exec -- odin test odin/strip_window/example -vet -vet-packages:emaki_strip_window_example \
  -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-window-tests/example
MISE_JOBS=2 mise exec -- odin test odin/strip_window/consumer -vet -vet-packages:emaki_strip_window_consumer \
  -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-window-tests/consumer
```

`mise.toml` is not edited here: the coordinator adds `example` and `consumer` to the test task if wanted.
