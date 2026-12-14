# drawing_window tests

## Status

The coordinator ran `mise run test:drawing-window ::: smoke:drawing-window`
with Metal validation. All 91 window tests passed in both builds, along with
13 replay tests. Raven audited 221 Lean theorems. The runner checked 14
directed traces, detected both corruptions, and replayed 100 sampled traces.
Quint also checked 1,000 histories of up to 60 steps at seed 12345.

The native demo and temporary file passed. The first save matched the
Rust encoder. Running the Command-S plan again left the clean file identity
and baseline unchanged. Reopening verified the second canvas was preserved.
The scripted run does not exercise a human response to a modal alert.

## Round 2 tests

| Test (file) | Finding | Negative control |
| --- | --- | --- |
| `test_gpu_toolbar_and_canvas_readback_at_1x/2x` (`gpu_test`) | 1 | blank picture, stale and premature highlight expectation, preview missing from base |
| `test_gpu_canvas_is_clipped_to_its_viewport_at_1x/2x` | 1 | unpanned picture shows the line, panned one shows none above the canvas |
| `test_gpu_zero_canvas_encodes_the_toolbar_without_a_debt` | 1 | zero ticket is `Stale` |
| `test_gpu_wrong_attachments_are_rejected_before_any_debt` | 1 | wrong size, wrong pixel format |
| `test_gpu_held_frame_cannot_be_destroyed_and_completes_once` | 1 | `Busy` while held, duplicate `frame_done` is `Stale` |
| `test_gpu_saved_file_reopens_to_the_same_canvas_pixels` | 1 | unedited document differs from the reopened one |
| `test_cmd_s_on_a_clean_file_writes_nothing` (`round2_test`) | 2 | same shortcut on a dirty file writes |
| `test_quit_never_terminates_a_session_directly`, `test_guard_forgets_the_previous_delegates` | 3 | `terminate_reply(nil)` is the only `NSTerminateNow`; another host's uninstall keeps the seed |
| `test_close_decision_applies_work_queued_during_the_alert` | 3 | no queued work, viewport unchanged; Discard path |
| `test_deferred_draw_unwind_keeps_its_wake_for_the_timer`, `test_service_tick_is_the_only_consumer_of_the_owed_redraw` | 4 | ordinary unwind does consume the wake |
| `test_deferring_on_a_cleanly_stopped_window_is_not_a_rejection` | 4 | Gekko's own `defer_frame` refuses |
| `test_drain_slots_*`, `test_reconcile_*`, `test_drain_for_close_*` | 7 | pending slot, forged incarnation, replayed completion, committed vs uncommitted |
| `test_save_refuses_a_replaced_inode_with_identical_bytes`, `test_save_survives_short_writes_and_fails_on_zero_progress`, `test_save_refuses_a_parent_replaced_by_a_symbolic_link`, `test_writable_open_refuses_bsd_file_flags` | 5, 7 | leftover temporary detected by `rmdir`, read-only open still works |
| `test_verify_proposed_compares_every_rich_row_field`, `test_two_saves_preserve_every_unrelated_row` | 6 | nine one-field variants with equal counts must not verify |
| `test_escape_clears_space_and_cancels_a_pressed_button`, `test_toolbar_labels_are_spelled_out` | 7, 9 | press without Escape activates |
| `test_baseline_ceiling_fails_instead_of_saturating` | 8 | one save below the ceiling succeeds |
| `test_tools_*`, `test_select_*` (`matrix_test`) | 7 | click without drag, blank click clears selection |
| `test_open_bytes_is_clean_when_any_allocation_fails`, `test_save_preallocation_failure_keeps_edits_and_disk`, `test_live_canvases_do_not_alias_the_source_bytes` | 7 | allocator refusing from the k-th allocation on, every k |

The old "Findings from review" and "Limitations" sections below describe round 1 and are kept as
history; the offscreen Metal gap they list is closed by `gpu_test.odin`.

## What was added (`odin/drawing_window/diff_test.odin`)

Reviewed `checked.odin`, `lifecycle.odin` and `layout.odin` and the existing tests
(`logic_test`, `doc_test`, `host_test`, `sandbox_test`, `file_test`). The new tests use
references that do not share code with the production expressions.

| Test | Kind | Reference and negative control |
| --- | --- | --- |
| `test_diff_checked_arithmetic_matches_u128` | differential, boundary | `succ_u64`, `add_within`, `mul_within`, `succ_u32` against u128 arithmetic over a grid of boundary values (0, 2^31, 2^32, 2^63, max) and limits. A refusal must return zero. |
| `test_diff_bgra_bytes_matches_reference` | differential, boundary | `bgra_bytes` against u128 for negative, zero, 16384/16385 and 2^40 extents. |
| `test_diff_lifecycle_random_walk` | differential, integration | Five fixed seeds, 600 steps each, mixing edits, resizes, draws, cancels, partial submissions, out-of-order completions and forged ones. A mirror list of in-flight completions is the reference. Checked: `lc_invariants` after every step, at most two occupied slots, strictly increasing incarnations, `ack` never regresses, a duplicate or forged completion changes no field, and teardown ends with created = released. Seeds appear in every failure message. |
| `test_diff_invariants_detect_corruption` | negative control | Corrupted copies (unmatched release, ack beyond demand) must fail `lc_invariants`. |
| `test_diff_every_counter_ceiling_refuses_without_publication` | boundary | demand, dsc, resize and incarnation at a lowered limit fail the host and leave counters untouched. A zero epoch is rejected without touching the state. |
| `test_diff_layout_geometry_grid` | differential, boundary | 13 × 13 sizes (1 to 100000): canvas and toolbar partition the height, visible cells stay in bounds, no two overlap, each centre hits itself, the exclusive edge never hits the same cell, a toolbar cell lies above the canvas. Invalid sizes (0, negative, 1e300, NaN, Inf) give an inert layout. |
| `test_diff_demo_host_allocation_balance` | allocation | A tracking allocator around demo open, edits, undo, redo and `host_free`: zero leaks, zero bad frees. |
| `test_diff_repeated_open_close_is_allocation_stable` | allocation | 25 open/close cycles leave an empty allocation map. |
| `test_diff_read_only_integration_changes_no_document_state` | integration | Through the production pointer and key hooks, a read-only host keeps generation, shapes and clean flag, and its close is never vetoed. |

## Findings from review

Not run, so these are static observations only.

1. `lc_save_end` saturates `baseline` at `max(u64)` instead of failing like the other
   counters. It is unreachable in practice, and the Lean model should say so.
2. `lc_invariants` rule "closed with unsaved edits and no discard" would reject a direct
   `lc_close` on a dirty editable session. That is intended, since production closes go
   through `lc_request_close` or `lc_fail`, and the walk test uses only those paths.
3. The random walk can still fail for a real lifecycle bug or for an assumption in the
   mirror, for example the damage-coverage invariant after interleaved camera-only changes.
   Triage by seed and step from the message.

## Commands for the coordinator

Run from the repository root in the foreground. Record the exit status and the full log.

```
odin test odin/drawing_window -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/drawing-window-tests
odin test odin/drawing_window -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-window-speed
odin test odin/drawing_window/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-window-replay
```

(`-vet-packages:main` is required for the replay package: without it `vendor/raven/quint-odin`
fails vetting.) Round 2 adds `odin check odin/drawing_window -no-entry-point -vet` and the
`ODIN_TEST_THREADS=1` variant of the first command.

Then the remaining items of the design's "Future verification" section: the Lean proof,
the Quint `safe` run and `_run` witnesses, the ITF replay, both GUI smoke runs and
`mise run test`.

## Limitations

- Round 2: offscreen Metal readback exists (`gpu_test.odin`); no real AppKit event, window
  or Gekko-driven GPU completion is exercised outside the coordinator's `--smoke` runs.
- Headless hosts have no window: the native alert, delegate installation and Gekko's
  classification of a stopped draw are covered through seams (`terminate_reply`,
  `guard_seed`, `host_defer_frame`) and by the smoke, not end to end.
