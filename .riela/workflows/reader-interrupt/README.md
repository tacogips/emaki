# Keep AVFoundation reads safe during rapid playback replacement

Start at 5719027. Read AGENTS.md and use odin-coding, odin-package-design,
raven-lean and raven-quint. No Git writes, network, external media or vendor
changes. Only edit under odin/media_playback. Keep the new contract, proofs,
state model, replay, tests, consumer and review reports under reader_guard/.
Production fixes belong in avfoundation and its actual callers. Preserve
existing contracts and gates including barrier tests and all native controls.
Use only checkout-hashed scratch and Raven home for evidence.

## Incident and investigation

A live embedded video test on Apple silicon played a local two-second movie,
paused and sought a distinct slot while replacing decode jobs. One execution
terminated with SIGSEGV (EXC_BAD_ACCESS) on the decoder thread. Top frames:
WaitOnCondition, FigSemaphoreWaitRelative, AVAssetReaderOutput copyNextSampleBuffer,
AVAssetReaderTrackOutput copyNextSampleBuffer, avfoundation::send, thread_start.
Another independent failure during playback hit _os_unfair_lock_unowned_abort
through FigSimpleMutexUnlock and FigSemaphoreWaitRelative at the same read site.
This implicates sample reading. The exact cause is unproven. Examine the
Objective-C ABI, object and pool lifetime, thread affinity and stack budgets,
active interruption, token race, pending samples and teardown. Trace actual
calls through provider.odin, objc.odin, worker.odin, cancel.odin, session.odin
and native_smoke. Do not claim a crash reproduction from a model or a clean run.

Investigate whether interrupt.signal can send cancelReading concurrently with
copyNextSampleBuffer and whether a stale cancellation can reach a new reader.
Eliminate unsafe cross-thread reader access and redundant native cancellation.
Prefer single reader ownership with cooperative cancellation for local media,
or an equally justified protocol. Keep UI and cancellation service responsive.
Do not introduce a lock held by the UI while waiting for a read. Specify
progress assumptions, error paths, atomic publication and all exact-once release
edges. Preserve the retained interrupt signal/release contract and cancellation
of stale events. Update formats.md to match the reviewed policy.

## Acceptance

Read verify.py. Model operation admission and teardown interleavings in
interrupt.qnt (safe), prove lifecycle and exclusion rules in proofs/ReaderGuard.lean.
Compare Lean vectors and 100 Quint traces to real production decisions through
replay/. Provide independent tests, including actual adversarial interleavings
with barriers at registration, active read, cancellation and teardown. Verify
no concurrent native cancellation, late reuse, stale publication or double free.
Keep the guard package independent of AVFoundation for deterministic tests.

consumer/ takes a fresh absolute fixture directory. Generate local clips with
fixture_gen. Use real threaded playback including Prefer_Native, software and
rapid replacement, pause, seek and disposal under read pressure. Execute 100
actual seek transitions with nonzero observed sample reads. Require forward
progress, fresh displayed frames, cancellation, bounded cleanup, balanced
ownership and native counters. Verify overlap with production instrumentation
or deterministic test hooks, never a constant. Reject crashes, timeouts and
missing observations. Emit the READER_GUARD_CONSUMER_OK line required by
verify.py once on success with measured counts. No test may require UI focus.

controls.py receives an empty directory. Run isolated mutations for ownership,
in-read cancellation and release. Require green baseline, intended specific
failure (no compilation failure, crash or timeout) and restored pass. Print
READER_GUARD_CONTROLS_OK once on success. Run existing media verification
unchanged. Review all logs, and clearly separate mitigations from root cause.
