# Media playback test evidence

## Coverage

The consumer checks all four frame acquisitions and the separate teardown lease.
Native runs report each clip check by name. The gate checks the required names
and counts in both build modes. Replay covers a release and a new display in
the same call using `tests/late-release-before-show.itf.json`.

| Area | Evidence added |
| --- | --- |
| Parent tests (`barrier_test.odin`, `scheduler_test.odin`) | `test_backward_clock_clamped`, `test_recovery_with_cache` (Rust `[21,0,9]`), `test_stage_barriers_replace_and_pause`, `test_stage_barriers_dispose_destroy_store`, `test_threaded_dispose_destroy_store_before_unblock`, `test_threaded_blocked_probe_cancel`, `test_threaded_blocked_open_replace`, `test_threaded_recovery_scan_replace`, `test_threaded_queued_show_replaced`, `test_threaded_queued_show_disposed`, `test_delayed_old_interrupt`, `test_repeated_pending_steps`, `test_cancel_while_probing`, `test_cross_thread_release_after_dispose`, `test_threaded_join_not_spuriously_busy`, `test_malformed_frame_rejected`, `test_threaded_worker_allocation`, `test_rich_allocation_failures` |
| Adapter tests | `test_rational_overflow_checked` (large coprime timescales) |
| Quint | `playWhilePlayingTest`, `recoverySupersededTest` (a recovered active job superseded before Finish, then its stale unwind is served; `recovery` must stay 0), `lateDropTest` (new `serveDrop` action, replayed through the production reducer) and a progress-weighted random `step`. 17 directed traces, 100 seeded random traces |
| Gate | Quint reuses the preinstalled Rust evaluator and fails on any fetch/download text; random replay requires `Playing` at least 20 times; directed replay requires a `late_drop` branch; expected test lists extended |
| Native smoke | VFR seek `start=1` on `[0,140,900]` and `start=5` on `[0,100,900]` |

## Verification status

**Pending.** The latest change (recovery attribution in `job_advance`, the
`recovery_count == 0` assertion in `test_threaded_recovery_scan_replace`, and
the hand-written `recoverySupersededTest`) has not been executed. The test
step could not run commands, so no log covers it. Prior passing logs predate
the change. `recoverySupersededTest` was not checked by the Quint evaluator,
and it is the first thing to inspect if the gate fails. The check count
(17 traces in the model, 17 in `DIRECTED_TESTS`) was cross-checked statically.

## Reproduce

From the repository root, in the foreground:

    mise exec -- python -B odin/media_playback/check.py

Pass means `.raven/media-playback-check.log` ends with `GATE COMPLETE status=PASS`. The manifest in
`.raven/media-playback-check-<stamp>-<id>/manifest.json` lists argv, statuses, seed, counts, log paths and
replay commands. The coordinator then runs `mise run test`.
