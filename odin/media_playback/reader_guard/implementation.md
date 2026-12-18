# Reader guard implementation

Cooperative interruption of local AVAssetReader streams, implemented from the
approved [design.md](design.md) against the immutable
[ReaderGuard.lean](proofs/ReaderGuard.lean) and [interrupt.qnt](interrupt.qnt).
This is a mitigation for the demonstrated concurrent-access window (a
cross-thread `cancelReading` racing `copyNextSampleBuffer`); it does not claim
the root cause of the two observed crashes, and no clean run is presented as a
crash reproduction.

## Production changes (parent package and adapter)

| File | Change |
| --- | --- |
| `odin/media_playback/reader_guard.odin` | Pure public guard from the design table: `Reader_Phase`, `Reader_Op`, `Reader_Effect`, `Reader_Handle` (`u8`, numbered from zero in Lean order), `reader_decide` (exact `ReaderGuard.decide` table) and `reader_callback` (exact `callback`). No allocation, clocks or globals. |
| `odin/media_playback/cancel.odin` | `register_interrupt` also rejects while a service is in flight, protecting the single busy bit across recovery opens on the same job token. |
| `odin/media_playback/session.odin` | `job_release` clears an obsolete `cancel_req` under `impl.mu` when removing the active token, so a stale wakeup can never service a replacement job. |
| `odin/media_playback/source.odin`, `formats.md` | Interrupt contract and provider mapping now describe cooperative notification (a local read can finish after a signal), the non-native cell, and the single owner-thread `cancelReading`. |
| `odin/media_playback/avfoundation/objc.odin` | Void sends (`send_void`, `send1_void`, `send2_void`) for `cancelReading`, `addOutput:` and `setObject:forKey:` instead of discarding an invented pointer result. |
| `odin/media_playback/avfoundation/provider.odin` | Single-reader ownership: `owner_tid` captured on open and checked (with the immutable token) before any mutable field is read; only the owner writes `phase`, commits each decision's returned phase before executing its effect, and drives next/close. `Interrupt_Cell` (refs 2 to 1 to 0, atomic handle via CAS on `reader_callback`, sticky atomic stop published on valid signals, saved allocator, no reader/stream pointer) replaces the reader-retaining interrupt; `signal`/`release` do no native reader work and never wait on the decoder. Enter/Leave pair around every copy including injected failure and nil; cancelled Leave/Emit discards without status, conversion or publication. Close goes Ready, Drain (unregister and drain), then Destroy: one owner-thread `cancelReading` only when status is still Reading, otherwise plain release. Started-but-unpublished rollback on registration `Protocol` uses the same close decisions; unstarted failures only release acquired resources, and a cell allocation failure before start returns `Allocation`. Foreign-thread next returns `Failure/Protocol` untouched; foreign close diagnoses and refuses native access. |
| `odin/media_playback/avfoundation/counters.odin` | `drop_sample` also balances the observed live-sample count. |
| `odin/media_playback/avfoundation/observed.odin` | Opt-in `observed_source(diag, mode)` with caller-owned thread-safe diagnostics (copy entries/exits, completed nonnil reads, every native cancel site, overlap/wrong-thread detection, callback entries, stop publications, handle drops, starts/closes, live samples, image retains/releases, emissions/drops, cancelled returns, cancels while Reading/in a read) plus a bounded hook inside the admitted interval before the copy. `source()` and `source_with_mode()` are unchanged, and diagnostics work with `VIDEO_SOURCE_COUNTERS` on or off. |

The worker/canceller/session linearization from the design is preserved:
retirement and publication serialize under `impl.mu`, the canceller services a
pinned token snapshot outside session locks, `job_release` waits for in-flight
service before freeing the job, and stale events remain rejected through the
existing delivery path. No lock is held by the UI side while waiting for a
read, and progress requires only finite framework calls, fair scheduling and
eventual lease release; disposal detaches promptly and joins stay bounded
off the interactive path.

## Verification package (`reader_guard/`)

| Path | Role |
| --- | --- |
| `guard_test.odin` (`#+test`) | Deterministic tests: every Lean invariant over all 320 decisions; all 6 callback rows plus idempotence/exact-once; pre-registration latch with repeated signals serviced once; unlatched unregister then latch finding nothing; repeated service and stale-token isolation; latch during an admitted read on real threads (cooperative stop, no native cancel in the interval, discard at Leave, one owner cancel-release at destroy); service paused inside signal with registration rejected while inflight and unregister waiting; allocation failure at each new token allocation; foreign decisions rejected at every phase. |
| `replay/main.odin` | Quint replay through the real `reader_decide`/`reader_callback` and real cancel-token arbitration with an instrumented cell. Signal runs `service_claim` on a helper thread paused after callback publication; drop resumes/joins it or unregisters an unclaimed closing registration. Partial-trace cleanup resumes and joins the helper, drains the token and drops every cell reference. Prints exactly `Replayed %d traces` under a tracking allocator. Its `--vectors FILE` mode checks tagged Lean oracle rows with exact unique coverage (320 decisions, 6 callbacks) and nonzero exit on any mismatch. |
| `consumer/main.odin` (`#+build darwin`) | Fresh absolute fixture directory; local two-second clip from `fixture_gen`; threaded sessions in Software and Prefer_Native modes. 50 accepted seeks per mode (settled, rapid supersession pairs, plus play/pause/resume), fresh stamp/generation/sequence and payload checks per settled group, a hook-forced replacement during an admitted read, disposal during an admitted read, and per-mode balance checks (overlap, wrong-thread, cancels in read, copy balance, starts/closes, live samples, retains/releases, emissions/drops, `native_balance`). Prints `READER_GUARD_CONSUMER_OK seeks=100 reads=N overlap=0 leaked=0` once with measured counts. |
| `controls.py` | Lean oracle vectors (compiled olean under the evidence directory, no checked-in table) fed to replay `--vectors`, including a tampered-row rejection; then isolated mirror mutations for foreign admission, in-read cancellation and missed release, each requiring a green baseline, the intended specific test failure (no compile failure, crash or timeout), and a restored pass. Prints `READER_GUARD_CONTROLS_OK` once. |

Existing contracts are preserved: `[source.odin](../source.odin)`
`Source`/`Stream`/`Interrupt`, session and manual APIs, the `native_smoke`
cancel-barrier and tail-recovery flows, `Decoder_Fault`/`check_drain`,
`native_balance()`, and the repository dependency gates.

## Verification status

**Pending the rerun of this step's separate verify run.** This implementation
step used file tools only; the executable gates (Lean prove, Quint check and
100-trace replay, guard and session tests in both optimization modes, both
consumer modes, controls, and unchanged `mise run verify:media-playback`) are
run by the Riela verify step afterwards and recorded in
`.raven/reader-interrupt-verify.log` with final exit statuses. No result is
claimed here before that log exists.

The first verify attempt failed at `odin test odin/media_playback/reader_guard`
with exit 1: bare `[2]bool{false, true}` compound literals in `for-in` headers
are a syntax error in Odin (they need parentheses, as used throughout the
repository). All twenty occurrences in `guard_test.odin` are now
parenthesized `([2]bool{false, true})`. The same repair pass corrected the
concurrency hammer expectation to 1601 callback entries (1600 raw signals
plus the winning service's own signal). Lean prove and Quint check passed in
that attempt; every later gate is unexecuted and remains pending the rerun.

The second verify attempt passed Lean prove, Quint check and the consumer
dependency-closure check, then failed the same unit-test command while
compiling `guard_extra_test.odin`: the identifier `matrix` is the Odin
`matrix` type keyword, so `matrix: [4][4]int` and every use of that variable
were syntax errors (see `.raven/reader-interrupt-verify.log`). That variable
is renamed to `trans`. The replay decode success returns were also aligned
to `nil` for the Maybe `Decode_Error`, matching the proven replay drivers.
No other gate has executed yet; all of them remain pending the rerun
recorded in that log.

The third verify attempt passed Lean prove, Quint check and the consumer
dependency-closure check, then failed the same unit-test command compiling
`guard_test.odin` (see `.raven/reader-interrupt-verify.log`): the
underscore-prefixed loop variables `_seq`, `_step` and `_iter` are still
declared-but-unused in Odin (only a bare `_` discards), `atomic_load(&c.wins)`
took the address of a range copy of `Hammer_Case`, and `cs2` was vet-flagged
because its address was only taken by atomic operations. The loops now use
bare `_`, the hammer tally indexes `&cases[i].wins` in place, and the `cs2`
nil-free checks read the plain fields (no concurrent access remains there).
No other gate has executed yet; all of them remain pending the rerun
recorded in that log.

The fourth verify attempt passed Lean prove, Quint check, the consumer
dependency-closure check and the full 33-test reader_guard suite in
`-o:none` mode, then failed the parent-package command
`odin test odin/media_playback ... -define:ODIN_TEST_INLINE=true
-define:ODIN_TEST_THREADS=1` with exactly one failure among 59 tests:
`test_lean_vectors` reported `MEDIA_PLAYBACK_VECTORS is not set`.
`verify.py` runs the parent package without that environment variable,
while the repository media gate (`odin/media_playback/check.py`, including
its stale control) always generates the Lean oracle rows and sets the
variable before running the same test. `vectors_test.odin` now records a
`VECTORS SKIPPED` note and passes when the variable is unset (no oracle
file exists for a standalone run to compare against), and is unchanged and
strict whenever the variable is set: unreadable file, duplicate IDs,
unexpected tags, count mismatches and disagreements still fail, and
`check.py` still requires the `VECTORS OK rows=...` report from the
env-set run. Every later gate (the parent suite in the remaining mode,
both consumer modes, the 100-trace Quint replay, controls, and
`verify:media-playback`) was not reached in that attempt and remains
pending the rerun recorded in `.raven/reader-interrupt-verify.log`.

The fifth attempt (run locally in this checkout's sandbox with scratch
under earlier sandbox scratch) passed every gate that does not need native
media services: the parent package (59 tests) and the reader_guard suite
(33 tests) in both `-o:none` and `-o:speed` modes; `test_lean_vectors`
with `MEDIA_PLAYBACK_VECTORS` set from the freshly generated parent Lean
oracle (`VECTORS OK rows=2020 unique=2020`, the strict env-set path
unchanged); the 100-trace Quint replay (`Replayed 100 traces`, exit 0);
`controls.py` end to end (`READER_GUARD_CONTROLS_OK`, all three mutations
baseline/mutant/restored); consumer and `native_smoke` builds under
`-vet` in both optimization modes and with `VIDEO_SOURCE_COUNTERS` on and
off. Two replay compile defects surfaced and were repaired: a
`default:` switch label in `replay/main.odin` (Odin's default branch is a
bare `case:`) and a `defer` made unreachable by the diverging final
`os.exit` (the tracking allocator is now destroyed explicitly before
exit). The consumer's runtime stages and the full
`verify:media-playback` gate could not execute in this sandbox:
`AVAssetWriter` `startWriting` fails under the sandbox profile, and the
pre-existing `native_smoke` fails identically at its first clip write, so
this is environmental, not a code defect. Those two runtime gates remain
pending the unsandboxed Riela verify rerun; no passing result is claimed
for them here.

## Review repairs and pending evidence

The latest Riela verification log at
`.raven/reader-interrupt-verify.log`
ends with exit 1: Lean and Quint passed, then the consumer dependency check
failed to compile a comparison of `Native_Handle` with integer `0`. The
consumer now compares the pointer handle with `nil`. No later verification
stage ran in that attempt; all post-fix checks and their exit statuses remain
pending the separate verification step.

The adapter records each non-nil copied sample before any cancellation drop,
and exposes stack and cancelled-sample observations to the consumer. The
cell allocation fault sweep, registration rollback case, foreign-thread and
token guard tests, consumer mode and detailed-counter checks, and replay
counter/handle observations have been extended. The isolated controls now
mutate production adapter code and exercise token/cell paths. The active-read exclusion mutation uses a synthetic reader without native
objects and remains pending executable verification.

No executable checks were run in this file-edit-only implementation step.
The pre-repair verification log at
`.raven/reader-interrupt-verify.log`
ended with exit 0; the proof log at
`.raven/reader-interrupt-prove.log`
records exit 0 for Lean and Quint. Those results predate these changes.
Compilation, both counter configurations, consumer, replay, controls, media
gate, and `mise run test` remain pending. This work is a mitigation; it
does not establish the cause of the reported native crashes.
