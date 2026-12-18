# Reader Guard Design Review

## Verdict

**APPROVED.**

Independent verification of [design.md](design.md), [ReaderGuard.lean](proofs/ReaderGuard.lean), and [interrupt.qnt](interrupt.qnt) against `.riela/workflows/reader-interrupt/README.md`, `.riela/workflows/reader-interrupt/verify.py`, the production Odin sources (`odin/media_playback/{cancel,worker,session,source,lease,scheduler}.odin`, `odin/media_playback/avfoundation/{provider,objc,counters,faults,storage,pure}.odin`, `odin/media_playback/platform/source_darwin.odin`, `odin/media_playback/native_smoke/{main,tail}.odin`, `odin/editor_video/panel_binding_test.odin`), repository gates (`odin/media_playback/check.py`, `odin/video_source/verify_deps.py`, `mise.toml`), and the pinned toolchain (`odin dev-2026-12-nightly:709b1cf`, `lean 4.36.0`, `quint 0.35.0`) finds no blocking defects.

## Independent Verification Summary

1. **Incident analysis and root-cause discipline**
   - Verified the baseline concurrent-access window across `worker.odin:181-187`, `avfoundation/provider.odin:252-261, 404-411, 574-576, 652`, `session.odin:416-439`, `cancel.odin:77-124`, and `worker.odin:32-59`: `canceller_main` calls `intr_signal` -> `send(ctx, "cancelReading")` on the live `AVAssetReader` outside both locks while the decode worker can be inside `AVAssetReaderTrackOutput copyNextSampleBuffer`, and `stream_close` unconditionally sends `cancelReading` a second time.
   - Verified Objective-C ABI audit against `avfoundation/objc.odin:122-200, 260-262, 303-322` and `avfoundation/provider.odin:254, 321, 409`: `cancelReading`, `addOutput:`, and `setObject:forKey:` are currently invoked via pointer-returning `send`/`send1`/`send2` casts and will be tightened to void signatures.
   - Verified `core:thread/thread_unix.odin:82-85` in the pinned Odin stdlib: `pthread_attr_setstacksize` requests `rlim_cur` and ignores failure.
   - Verified `core:sync/primitives_darwin.odin:10-18`: `sync.current_thread_id()` returns `int(tid)` via `pthread_threadid_np` and is portable across Darwin, Linux, and Windows.
   - `design.md` properly separates the concrete overlap mitigation from unproven root cause of the two observed crashes and does not claim reproduction from models or clean runs.

2. **Concurrency, linearization, and lifetime**
   - **Single-thread ownership & cooperative cancellation:** Replacing cross-thread `cancelReading` with a separate non-native `Interrupt_Cell` (`refs = 2 -> 1 -> 0`, atomic `Reader_Handle`, sticky atomic `stop`, saved allocator, no reader/stream pointers) eliminates concurrent native reader calls and prevents `intr_signal`/`intr_release` from waiting on the decoder or acquiring session/token locks.
   - **Lock ordering:** Verified strict hierarchy `Session_Impl.mu -> Cancel_State.mu` across `session.odin:428`, `worker.odin:94, 112`, and `cancel.odin`, with zero reverse acquisitions from callbacks.
   - **Token arbitration fixes:** Rejecting `register_interrupt` while `st.inflight` (in addition to `has_reg || has_claim`) in `cancel.odin:136` protects the single `inflight` flag across recovery opens on the same job token (`native_smoke/tail.odin`). Clearing obsolete `impl.cancel_req` under `impl.mu` in `session.odin:1397` (`job_release`) removes stale wakeups across consecutive jobs.
   - **Exact-once teardown & rollback:** Conditional single `cancelReading` only on the owner thread after `unregister_interrupt` drain and only when `status == 1` (`AVAssetReaderStatusReading`) prevents redundant cancellation on completed/failed/cancelled/unknown readers. Started-but-unpublished rollback on `register_interrupt == .Protocol` (fixing baseline `provider.odin:373-377`, which previously skipped `cancelReading` on a started reader) and reverse-order cleanup of untransferred cell references on pre-registration failure are sound.
   - **Compatibility with real callers:** Preserves `Source`, `Stream`, `Interrupt`, `Session`, manual executor APIs, `native_smoke` (`test_cancel_barrier` pre-latched open and post-open barrier, `tail_smoke` recovery), `avfoundation/faults_test.odin` (`Decoder_Fault` and `check_drain`), `editor_video`, and `native_balance()`.

3. **Package boundaries and repository gates**
   - Placing the pure value API (`Reader_Phase`, `Reader_Op`, `Reader_Effect`, `Reader_Handle`, `reader_decide`, `reader_callback`) in parent package `odin/media_playback` (`reader_guard.odin`) preserves exact compiler dependency closures in `odin/media_playback/check.py:441-463`, `odin/video_source/verify_deps.py:80-92`, and `mise.toml:1090-1096` (including `linux_amd64` and `windows_amd64` cross-checks), without adding a production dependency on `reader_guard/` or duplicating logic.
   - Opt-in caller-owned observed `Source` via `mp.Source.ctx` enables non-constant read/overlap/balance diagnostics in `reader_guard/consumer/` when `verify.py` builds without `-define:VIDEO_SOURCE_COUNTERS=true`, while keeping `avfoundation.source()` and `avfoundation.source_with_mode()` unchanged.

4. **Lean proofs and Quint model obligations**
   - `reader-interrupt-prove.log` passed `.raven/raven lean prove` (75 theorems, axiom audit ok) and `.raven/raven quint check`.
   - Independently compiled `proofs/ReaderGuard.lean` with pinned Lean 4.36.0 (`lean -o ReaderGuard.olean`) and audited all 16 user theorems (`foreign_denied`, `admission`, `exclusion`, `no_stale_emit`, `close_once`, `destruction`, `final_effect`, `release_only`, `terminal`, `closing_waits`, `cancelled_return`, `no_reuse`, `at_most_once`, `handle_drop`, `handle_once`, `signal_idempotent`): every theorem depends solely on `[propext]`, with zero `sorry`, `admit`, `axiom`, `native_decide`, `unsafe`, or `partial`. Verified `import ReaderGuard` under `LEAN_PATH` with `lean --run` covers all 320 `decide` rows (`4 * 5 * 16`) and 6 `callback` rows (`3 * 2`).
   - Independently ran `quint run` on `interrupt.qnt` with `--backend=rust --invariant=safe`: 2000 samples x 60 steps completed with 0 invariant violations.
   - Independently checked coverage on the exact `verify.py` parameters (`100` traces, `60` steps, seed `12345`): every operation (`init`, `register`, `latch`, `signal`, `drop`, `enter`, `leave`, `emit`, `close`, `destroy`, `fresh`), every effect (`ok`, `cancelled`, `none`, `drop`, `read`, `accept`, `discard`, `publish`, `drain`, `release`, `cancelRelease`, `reject`), and the unlatched-unregister-followed-by-latch path (`4` occurrences) are all exercised.

## Non-Blocking Implementation Cautions

These items do not require contract changes to `design.md`, `proofs/ReaderGuard.lean`, or `interrupt.qnt`, but implementation and tests should observe them carefully:

1. **Exact `verify.py` replay output regex (`verify.py:82`):** `verify.py` asserts `r'^Replayed 100 traces$'` (anchored end-of-line). `vendor/raven/quint-odin/driver.odin:339`'s `q.run_cli` prints `Replayed %d traces (%s) leaks=0 bad_frees=0`, which will not match that anchored regex. `reader_guard/replay/main.odin` should run its trace loop with tracking-allocator leak verification and print exactly `Replayed %d traces` on success (matching `odin/space/replay/main.odin:336`).
2. **Avoid unsynchronized reads on foreign-thread calls (`design.md:26`):** Check `st != nil` and immutable `st.owner_tid` (and immutable `st.token` in `stream_next`) before reading any mutable stream field (`st.phase`, `st.failed`, `st.eof`, `st.emit_left`). When `!owner`, pass a constant phase to `reader_decide` (or avoid reading non-atomic `st.phase`) so concurrent foreign-thread stress tests cannot data-race against the owner thread.
3. **Partial-trace thread teardown in `reader_guard/replay/` (`design.md:58`):** When a Quint trace ends while `s.token == "busy"` (the helper thread is paused inside `h.signal` awaiting the drop barrier), trace cleanup must unblock the barrier, join the helper thread, drain/unregister the token, drop the owner cell reference, and call `cancel_free` so no thread hangs or leaks memory.
4. **Safe mutation targets in `controls.py` (`design.md:59`):** Target the three isolated mutations (foreign admission, in-read cancellation, missed release) so each mutant triggers a deterministic assertion failure rather than crashing inside Apple's live `copyNextSampleBuffer` (README forbids crashes, compile errors, or timeouts on mutants).
5. **Preserve existing gates and dual counter builds:**
   - Tag every `*_test.odin` under `odin/media_playback/` (including `reader_guard/`) with `#+test` (`verify.py:68` `--forbid-tests-under odin/media_playback`).
   - Tag `reader_guard/consumer/*.odin` with `#+build darwin` (`mise.toml:1086` `darwin_imports.py`).
   - Ensure `avfoundation` compiles cleanly under `-vet -warnings-as-errors` for both `VIDEO_SOURCE_COUNTERS=false` (`check.py`, `verify.py`) and `VIDEO_SOURCE_COUNTERS=true` (`odin/video_source/verify_deps.py`).
   - Preserve `STALE_OLD` in `session.odin:963` and `OLD` in `scheduler.odin:285-289` verbatim for `check.py`'s negative controls, and keep `avfoundation/faults.odin`'s `Decoder_Fault` enum consistent with `avfoundation/faults_test.odin`.
6. **Callback `stop` publication (`design.md:28`):** Publish `stop = true` in `cell_signal` only on valid non-released states (`cur != .Released`, i.e., `Live` or `Signalled`) and drop the callback reference in `cell_release` only when `reader_callback` returns `true`.
