# Media playback implementation

## Verification scope

The replay records release callbacks even when the same scheduler call returns a new
display frame. The minimized seven-transition regression lives in
`tests/late-release-before-show.itf.json`. A seek while playing checks the first
published slot separately from the final slot after continued playback.

## Files (all under odin/media_playback/)

| Area | Files |
| --- | --- |
| Contract and arithmetic | source.odin, arithmetic.odin |
| Deterministic reducer (port of driver.rs) | scheduler.odin |
| Cancellation token, exactly-once interrupt signal and release | cancel.odin |
| Owner, executors, four-slot lease table | session.odin, worker.odin, lease.odin |
| Parent tests | arithmetic_test.odin, scheduler_test.odin, fake_source_test.odin, session_test.odin, barrier_test.odin, vectors_test.odin |
| Runnable consumer (real rich store and Video rows) | consumer/main.odin |
| macOS provider | avfoundation/{pure,objc,provider}.odin, avfoundation_test.odin, formats.md |
| Synthetic clip writer and native smoke | fixture_gen/, native_smoke/main.odin |
| Proofs and model | proofs/Verified.lean, proofs/Oracle.lean, lifecycle.qnt |
| Replay, regressions, gate | replay/main.odin, tests/README.md, check.py |

## Review changes

| Finding | Repair |
| --- | --- |
| 1. `play` while Playing was a no-op | Removed the early return in `session.play`; it now restarts from the position slot like `lifecycle.qnt` `doPlay` and `view.rs`. Quint gained `playWhilePlayingTest`. Random Quint steps are weighted toward progress (take/serve/play) and terminal actions (dispose, probe failure, cancel) are gated, so random traces reach Playing; `check.py` requires at least 20 random `Playing` states. |
| 2. rich.Error paths | `apply_probe` and `apply_finish(.Failed)` reject the acknowledgment with `Failed/Allocation` when `rich.failed` runs out of memory (the allocation-free `rich.failed(p, "")` fallback still runs and the original error stays in `diagnostic`). `apply_finish(.Ended)` keeps `.No_Frames` as the diagnostic for an empty EOF and clears the display. `fail_row` clears the display. Tests: `test_rich_allocation_failures` injects `Out_Of_Memory` through the `rich.Rich_Store` allocator for probe failure, decode failure and empty EOF. Note: `rich.presented` allocates only when the saved reason is non-empty, which `Loading` never saves, so its OOM branch is unreachable through the public API and is not tested. |
| 3. `join_destroy` | Busy only for a held consumer lease or, in manual mode, an active job or manual service call. Threaded shutdown drains inside the join. Zero occupied slots and zero lease balance are asserted before `impl` is freed. `join_retry` in the tests now calls `join_destroy` once; `test_threaded_join_not_spuriously_busy` covers 20 dispose-while-blocked cycles. |
| 4. Quint downloads evaluator | `check.py` copies the preinstalled Rust evaluator into the isolated HOME and fails the Quint steps if their output matches `Fetching/Downloading ... evaluator`, `api.github.com` or `github.com/quint`. The environment step fails if no evaluator is installed. |
| 5. Rational overflow | `rat_sub` and `rat_add` check `rat_small` on the reduced result; `sel_push` and `sel_finish` check `rat_small` before any `rat_cmp`. Test: `test_rational_overflow_checked`. |
| 6. Missing tests | `barrier_test.odin` adds the stage barrier sweeps (replace, pause, dispose and dispose plus destroying the store at every executor stage), threaded blocked probe, open, read and recovery scan, queued Show replaced and disposed, delayed old interrupt, repeated pending steps, cancel while probing, cross-thread release after dispose, malformed frame buffers, threaded worker allocation tracking and failure sweep. `session_test`/`barrier_test` include `test_recovery_with_cache` (Rust `[21,0,9]`) and `scheduler_test.odin` includes `test_backward_clock_clamped`. Quint has `lateDropTest` (a new `serveDrop` action, replayed by a new `Drop` serve mode in `replay/main.odin` with a `late_drop` coverage counter). `native_smoke` adds VFR seek checks (`start=1` on `[0,140,900]`, `start=5` on `[0,100,900]`). The stale status texts in this file, `formats.md` and `tests.md` were rewritten. |

## Retry 2: stale recovery write

| Finding | Repair |
| --- | --- |
| Stale retired job overwrote `impl.recovery_count` of a newer request in `job_advance` | `session.odin` now writes `recovery_count = 1` only when `j.drive.recovered && impl.current == j.id`. `test_threaded_recovery_scan_replace` asserts `snapshot(&s).recovery_count == 0` after the replacement settles. Quint gained directed `recoverySupersededTest` (recovered active job superseded by `play`, stale unwind served, `recovery` must stay 0), registered in `DIRECTED_TESTS` in `check.py` (17 directed traces). |

**Verification status: pending.** This step had file tools only, so none of the checks were run after this edit. The coordinator's verify step must run `mise exec -- python -B odin/media_playback/check.py` for a fresh passing log. Until then the earlier PASS log predates this fix.

The three non-blocking review notes (arm64 assert, `S_ISREG` file type check, cancellation check before reader setup in `open_proc`) were not applied; they do not change any contract.

## Design decisions made during implementation

- Drive gained bookkeeping fields (shown, cand_pts, origin, expect, pinned, terminating, reopen, cancelled, took, done). `successor` was dropped: a valid lookahead frame replaces the candidate after the old one is released.
- `Drive.took` tells the interpreter whether `advance` adopted an incoming frame. Otherwise the interpreter releases it, so duplicate slots cannot collide in the slot-keyed table.
- `Input.accepted` on Cancel tells whether an outstanding Show lease was already delivered. If it was not, the reducer releases it.
- A Wake after Wait shows once due, regardless of lateness. Lookahead EOF, failure or malformed successor shows the current candidate and queues the terminal result behind its Ack.
- Recovery reopens only after Close of the first stream, and scans without waits.
- Provider text is never borrowed; errors map to static strings.
- Typed `objc_msgSend` casts and `objc_autoreleasePoolPush/Pop` are used by the provider (arm64 only).

## Known limits

- `lifecycle.qnt` abstracts time. Late drop and late EOF are modelled as dedicated actions (`serveDrop`, `serveLate`) whose lateness the replay reproduces with real elapsed times.
- Threaded failure sweeps (`test_threaded_worker_allocation`) assert clean settlement and balanced releases, not a specific failure site.
- The negative control mutates the Lookahead-EOF branch in scheduler.odin by exact-text patch in an isolated copy; its expected divergence is `field look: expected show:4 actual release:4`.

## Verification

`mise exec -- python -B odin/media_playback/check.py` from the repository root. Every step is logged to `.raven/media-playback-check.log` with a running marker and a final `GATE COMPLETE status=` line.
