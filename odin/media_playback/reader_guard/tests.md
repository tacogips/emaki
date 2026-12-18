# Reader guard tests

Independent tests and executable controls for the cooperative reader guard.
All `*_test.odin` files under `odin/media_playback/` carry `#+test`; the
consumer carries `#+build darwin`. Exact-once, overlap and balance claims are
checked against live counters, never constants.

## Deterministic guard tests (`guard_test.odin`, package `reader_guard`)

Run through `odin test odin/media_playback/reader_guard` (and selected by
name from `controls.py` under `ODIN_TEST_NAMES`):

| Test | Forces / proves |
| --- | --- |
| `test_reader_decide_invariants` | All 320 `reader_decide` rows against the Lean invariants: foreign denial, admission iff, reading exclusion, no stopped publish, cancelled Leave discards, close-once drain, release-only drained destroy with effect by running flag, dead-only-from-dead-or-destroy, terminal dead, closing waits for drain. |
| `test_reader_callback_vectors` | All 6 `reader_callback` rows, signal idempotence, released-never-drops, only live/signalled drops. |
| `test_pre_registration_latch_services_once` | Latch before registration: register returns `Cancelled` into the claim slot; repeated raw signals publish sticky stop idempotently; one service signals/releases exactly once (token counters 1/1); stop never cleared. |
| `test_unregister_unlatched_then_latch_finds_nothing` | Registration win, then unregister releases without signalling; a later latch finds no handle (the Quint unlatched-unregister path). |
| `test_repeated_service_stale_token_isolation` | Delayed old-token service never latches, signals or counts against the new token; repeated service finds nothing. |
| `test_latch_during_admitted_read_is_cooperative` | Real reader thread admitted (Enter/Read), latch plus service from the owner side while active: stop published, zero native cancels inside the interval, Leave discards to Ready; serialized Close/Drain then Destroy emits exactly one owner cancel-release. |
| `test_inflight_unregister_waits_and_register_rejected` | Service paused inside signal after stop publication: fresh registration rejected `Protocol` with its callback reference dropped; concurrent unregister waits for inflight to clear; token counts exactly 1/1. |
| `test_cancel_new_allocation_failures` | Allocation failure at each new token allocation returns `Allocation` with no token and no leak. |
| `test_wrong_thread_stream_decisions` | Foreign decisions reject unchanged at every phase/op, including drained running destroy. |
| `test_enum_tags_and_exact_decide_table` | Numerical tag contract (all four enums numbered from zero in Lean order) plus the exact 320-row table against an independent oracle transcribed from `ReaderGuard.decide`, nine named counterexample spot rows (e.g. stopped Ready Enter/Emit is `Discard`, not `Reject`), and hand-counted histograms: effects Reject 284, Read 4, Accept 4, Discard 12, Publish 4, Drain 8, Release 2, Cancel_Release 2; output phases Ready 76, Reading 76, Closing 84, Dead 84; callback outputs Live 0, Signalled 2, Released 4 with exactly 2 drops. |
| `test_release_at_most_once_state_exploration` | Fixed-point exploration of all reachable `(phase, releases)` configurations under all 80 inputs (exactly 4 reachable: Ready/Reading/Closing with 0 releases and Dead with 1; Dead with 0 unreachable), plus 64 fixed-seed LCG walks of 500 steps asserting at most one release and terminal Dead thereafter. |
| `test_callback_sequences_drop_at_most_once` | All 32 signal/release sequences of length 5 over the pure callback: at most one drop, Released sticky, released exactly when a release was attempted. |
| `test_replay_vector_coverage_indexing` | The replay `--vectors` index formula enumerates all 320 decide and 6 callback inputs exactly once, and index-decoded rows reproduce the independent oracle row for every index. |
| `test_allocation_failure_sweep_no_leaks` | Counting/failing allocator sweep over ordinals 1-4 of the three-allocation lifecycle (`cancel_new` token+state, then the cell mirroring the production `Interrupt_Cell` site): failure at 1 or 2 returns `Allocation` with nil token, failure at 3 frees the token on rollback, every failure path and the balanced success cleanup (`live 3 -> 0`, 3 allocations total) leave zero live allocations; `cancel_free(nil)` is a no-op. |
| `test_paused_signal_lifecycle_and_fresh` | Full lifecycle through a signal paused inside the callback: admission discards and the admitted read discards at Leave with zero native cancels in the interval, undrained Destroy refuses, drained Destroy cancel-releases exactly once and Dead refuses all later ops; a fresh token/cell then runs the unstopped Accept/Publish/plain-Release lifecycle with the old token's counts (1/1) untouched. |
| `test_concurrent_service_and_signal_exactly_once` | Ownership hammer: 8 threads × 200 racing `service_claim` + raw signal calls behind a start gate produce exactly one winning service, 1600 raw signal entries plus the winning service's own signal (1601 callback entries), token counts 1/1, one cell drop, published stop; late unregister/repeated service change nothing. |
| `test_concurrent_register_exactly_one_wins` | 8 threads racing `register_interrupt` on one token: exactly one `None`, seven `Protocol` with their callback references dropped exactly once, winner released once by unregister (counts sig 0, rel 1). |
| `test_unregister_vs_latch_race_exactly_once` | 40 iterations of unregister racing latch+service on fresh tokens: exactly one outcome each time (unlatched release sig 0 with unpublished stop, or latched service sig 1 with published stop), always rel 1 and one drop, and a second unregister changes nothing. |

Supplementary deterministic tests in `guard_extra_test.odin` (same package,
reusing the instrumented cell and counting allocator from `guard_test.odin`):

| Test | Forces / proves |
| --- | --- |
| `test_reader_malformed_tags_reject` | Cast phase tags 4/5/255 and op tags 5/6/255 reject with the phase unchanged for every valid op/phase and owner value: no malformed tag admits, drains, releases or publishes. |
| `test_reader_transition_matrix` | Hand-counted 4×4 phase-transition matrix over all 320 rows (Ready 68/4/8/0, Reading 8/72/0/0, Closing 0/0/76/4, Dead 0/0/0/80; exactly 24 moved rows). |
| `test_reregister_after_drain_latched_sticky` | Recovery on a drained token: the latch stays sticky through service and unregister, a fresh registration is claimed and rejected `Cancelled` unsignalled, then services exactly once; counters accumulate to 2/2 and never reset. |
| `test_register_rejected_while_registered_and_claimed` | Single-threaded pin of both rejection slots: fresh registrations while `reg` and while `claim` is waiting return `Protocol`, drop only their own callback reference, and leave the incumbent Live; double latch still reports the one waiting claim. |
| `test_unregister_mismatched_handle_is_noop` | Unregistering a foreign handle releases neither the incumbent nor the foreign cell and counts 0/0; the owning unregister then releases exactly once. |
| `test_nil_token_operations` | `cancelled`/`cancel_latch`/`service_claim`/`cancel_counts`/`unregister`/`cancel_free` on a nil token are no-ops (0/0); registering against nil is `Protocol` and still consumes the offered handle exactly once. |
| `test_signal_after_release_publishes_nothing` | Three raw signals after unregister-release are counted as entries (3) but publish no stop, drop nothing again, and change no token counter (0/1); a further raw release is also a no-op. |
| `test_callback_index_decode_matches_oracle` | Every callback vector index 0–5 decodes to the independent-oracle row, round-trips through `handle*2+drop`, and drops only at indices 1 and 3. |
| `test_allocation_failure_then_retry_on_same_token` | Cell allocation failure (attempt 3) after a successful `cancel_new` leaves 2 live allocations and returns nil; clearing the failure and retrying on the same token (attempt 4) runs the full lifecycle and ends at 0 live / 4 attempts. |
| `test_reader_op_effect_matrix` | Hand-counted per-op effect matrix over all 320 rows (Enter Reject 56/Read 4/Discard 4, Leave 56/Accept 4/Discard 4, Emit 56/Publish 4/Discard 4, Close 56/Drain 8, Destroy Reject 60/Release 2/Cancel_Release 2; 64 rows per op), transposing the per-effect histogram as an independent numerical cross-check. |
| `test_reader_counterexample_spots` | Eight named rows loose invariants miss: Reading Enter/Close/Emit reject, Ready Leave/Destroy reject, Closing Enter and second Close reject even when drained, and a foreign drained Destroy releases nothing. |
| `test_service_before_latch_is_noop_then_services` | `service_claim` on a registered-but-unlatched handle signals/releases/counts nothing and leaves the registration Live; after latch the same handle services exactly once (1/1). |
| `test_double_unregister_unlatched_no_double_count` | Second unregister of an already-released unlatched handle drops nothing, moves no counter (stays 0/1), and leaves no claim for a later latch/service. |
| `test_cancel_new_second_allocation_rollback_counts` | Failure at the second `cancel_new` allocation frees the first: `Allocation`, nil token, exactly 2 counted attempts and 0 live allocations on plain single-threaded reads. |
| `test_replay_boundary_indices` | Replay index-space boundaries: decide index 0 (all-false, foreign Reject) and 319 (all-true Dead/Destroy, terminal Reject), callback indices 0 (Live signal, no drop) and 5 (Released drop attempt, no drop). |

Supplementary tests in `guard_more_test.odin` (same package, reusing the
instrumented cell, oracle and counting allocator):

| Test | Forces / proves |
| --- | --- |
| `test_reader_flag_marginals_handcounted` | Numerical per-flag effect marginals over all 320 rows, hand-counted from the table: owner (124/160 foreign-free vs 160 Reject foreign), stopped (142/12/4/1/1 vs 142 with Read/Accept/Publish), drained (140 with 2/2 releases vs 144 with none/release-free), running (Cancel_Release only when true, Release only when false); each pair sums to 160 and to the known effect totals. |
| `test_latch_between_accept_and_emit_discards` | Real token/cell sequence across the latch boundary at emission: unstopped Enter/Leave accept and a pre-latch Emit publishes, then latch+service makes both following Emits and a fresh Enter `Discard` in Ready (never Publish), Close drains, undrained Destroy refuses, and the single drained non-running Destroy releases plainly with zero native cancels. |
| `test_nil_interrupt_procs_are_guarded` | A zero `Interrupt` (nil ctx/signal/release) through every token path: registration, Protocol rejection while occupied, latch to claim, service counting 1/1 without calling nil procedures, unlatched unregister counting 0/0, sticky latch with no claim, and Cancelled re-registration on the latched token servicing exactly once. |
| `test_two_cell_allocation_failure_sweep` | Four-site allocation sweep (token, state, cell A, cell B): failure at each ordinal 1-4 returns nil/`Allocation` where applicable and leaves zero live allocations after rollback (attempt/live counts pinned per branch, including the cell A release+unref cleanup when cell B fails); the never-firing ordinal 5 runs A-services/B-rejected lifecycle to 0 live / 4 attempts. |
| `test_cell_storage_freed_only_at_last_owner_ref` | Ownership timing under the counting allocator: token 2 live, cell +1 = 3 live / 3 attempts; the service callback drop leaves refs 1 and live 3 (owner ref held, storage alive through post-release raw signals: signals 3, drops still 1); the final owner unref frees the cell (live 2), and `cancel_free` returns to live 0. |
| `test_replay_index_roundtrip_and_adjacency` | Replay index decode->encode round-trip for all 320 indices (re-encoded index equals the decoded index and the row matches the independent oracle), plus the Ready/Reading adjacency rows 79 (Ready Destroy, all flags true, Reject in place) and 80 (Reading Enter, all flags false, foreign Reject in place). |

The invariant rows alone cannot distinguish some wrong effects (for
example `Reject` instead of `Discard` on a stopped Ready Enter/Emit still
satisfies "never Publish"); the exact-table, histogram, sequence and
concurrency tests above close those gaps with values counted by hand from
the Lean definitions, and the allocation sweep pins the two-allocation
`cancel_new` contract plus the cell allocation rollback with a live-count
allocator.

Preserved parent regressions (unchanged `odin test odin/media_playback`)
cover the remaining adversarial interleavings: stage barriers at
registration/open/read/Show/Finish, replacement and disposal while blocked,
stale queued Show publication, recovery-scan replacement, delayed old
interrupt, cross-thread release after dispose, allocator failure sweeps and
tail recovery. The Darwin fault sweep now includes the cell allocation injection and checks
release balance through `check_drain`; its revised run is pending.

## Differential vectors (Lean oracle to replay)

`controls.py` compiles `proofs/ReaderGuard.lean` with the pinned Lean into
the evidence directory, runs an oracle importing it (`lean --run`, 320
decide rows + 6 callback rows enumerated from the proved definitions, no
checked-in expected table), and feeds the tagged rows to
`reader_guard/replay --vectors`. Replay requires exact unique coverage of
every input combination and both outputs, and nonzero exit on any mismatch;
controls also verify a tampered row is rejected with `MISMATCH`. The
in-process `test_replay_vector_coverage_indexing` additionally pins the
replay index formula itself (unique 320/6 coverage and index-to-row decode
against the independent oracle) inside the deterministic suite.

## Quint replay

`mise exec -- .raven/raven quint test odin/media_playback/reader_guard/interrupt.qnt safe 100 60 12345`
with `RAVEN_RUNNER=odin/media_playback/reader_guard/replay` (as in
`verify.py`): module `interrupt`, init/step/safe, 100 traces of length 60,
seed 12345. Replay dispatches only op/owner/running, drives the real
decisions and real token arbitration with an instrumented cell (helper
thread paused inside signal for the busy step), and compares every state
field including effect and independent counters after init and each action.

## Consumer (Darwin)

`odin run odin/media_playback/reader_guard/consumer` with one fresh absolute
fixture directory, in both `none` and `speed` modes under `-vet`: local
two-second AVC clip via `fixture_gen.write_clip`; threaded sessions for
Software and Prefer_Native; 50 accepted seeks per mode (settled distinct
targets with fresh Display_Stamp/generation/sequence and payload validation,
15 rapid supersession pairs, play/pause/resume), a bounded hook parking the
worker before a copy while a replacement seek latches and the cooperative
signal publishes, and disposal during an admitted read. Success requires
nonzero observed reads per settled group, positive callback/stop/cancelled
observations, an early native close cancellation on a still-Reading fixture,
zero overlaps/wrong-thread/cancels-in-read, balanced starts/closes, live
samples, retains/releases and emissions/drops, and `native_balance()` back
at baseline. Prints `READER_GUARD_CONSUMER_OK seeks=100 reads=N overlap=0
leaked=0` exactly once. No UI focus is required; every wait has a monotonic
20-second deadline.

## Isolated mutation controls (`controls.py`)

The controls now mutate the production adapter in an isolated copy, testing
foreign-close diagnosis, active-read teardown exclusion, and callback-reference
release using production adapter and token paths. Baseline and restored runs
must pass; each mutant must compile and fail with the named assertion. The exclusion mutation drives production close with a synthetic reader holding
no native objects, so the mutant can fail without entering AVFoundation. The
controls also schedule the consumer with detailed counters enabled and the
Darwin adapter suite with counters both disabled and enabled. These revised
checks have not yet run.

## Status

Execution is pending the separate Riela verify step; see
[implementation.md](implementation.md) for the evidence locations. A passing
suite supports a mitigation only and does not prove the crash root cause.
The first verify attempt failed compiling bare `[2]bool{...}` compound
literals in `for-in` headers (`guard_test.odin:22` in
`.raven/reader-interrupt-verify.log`); the repaired suite now uses the
parenthesized `([2]bool{false, true})` form throughout, including every
header in `guard_extra_test.odin`, so suite compilation itself is the
regression check for that failure. The second verify attempt then failed
compiling `guard_extra_test.odin` because `matrix` is the Odin `matrix`
type keyword and cannot name a variable; the transition-matrix variable is
now `trans`. No executable result is claimed for the supplementary tests
here until the rerun. The same audit pass also aligned the replay decode
success returns (`get_str`, `decode_action`, `decode_expected` in
`replay/main.odin`) to return `nil` for the Maybe `Decode_Error`, matching
every proven replay driver in the repository, instead of an empty literal.
The third verify attempt then failed compiling `guard_test.odin`: loop
variables named `_seq`/`_step`/`_iter` are declared-but-unused (a bare `_`
discards), `atomic_load(&c.wins)` addressed a range copy, and the `cs2`
counting state was vet-flagged for atomic-only access. Those loops now use
bare `_`, the hammer tally reads `&cases[i].wins` by index, and the `cs2`
checks are plain reads after `cancel_free(nil)`. No executable result is
claimed for the suite here until the rerun recorded in
`.raven/reader-interrupt-verify.log`. The following test-step pass added the
six supplementary tests tabled above (per-op numerical matrix, named
counterexample rows, service-before-latch and double-unregister ownership,
second-allocation rollback attempt/live counts, and replay boundary
indices) and aligned replay `--vectors` empty-line handling with the proven
`odin/media_playback/vectors_test.odin` reader: blank lines are skipped
(including any trailing newline in the controls vectors file) while exact
unique 320/6 coverage is still required, so a trailing newline can no
longer fail an otherwise exact vector file. All six new tests use only
parenthesized boolean literals in `for-in` headers, bare `_` loop
discards, and plain reads for the single-threaded counting state. This
step used file tools only, so every executable gate remains pending the
separate Riela verify rerun and no passing result is claimed here. The
fourth verify attempt passed the 33-test reader_guard suite in `-o:none`
mode, then failed the parent-package run on `test_lean_vectors` alone:
`verify.py` does not set `MEDIA_PLAYBACK_VECTORS`, which that test
previously treated as a failure. Preserved parent regressions now skip
the oracle comparison only when the variable is unset (a
`VECTORS SKIPPED` report note); `check.py` and its stale control always
set the variable from freshly generated Lean oracle rows, so the compared
vector gate there is unchanged. All gates after the parent `-o:none` run
remain pending the rerun. A fifth local attempt then passed the parent
(59) and guard (33) suites in both modes, the env-set parent vectors
(`VECTORS OK rows=2020 unique=2020`), the 100-trace Quint replay, and all
controls stages; it also repaired two replay compile defects (a
`default:` switch label and an unreachable `defer` before `os.exit` in
`replay/main.odin`). The consumer runtime and the full
`verify:media-playback` gate remain pending the unsandboxed rerun: in
this sandbox `AVAssetWriter` `startWriting` fails for the new consumer
and, identically, for the pre-existing `native_smoke` at its first clip
write. The following test-step pass added the six supplementary tests in
`guard_more_test.odin` tabled above (per-flag numerical marginals, the
Accept->latch->Emit discard boundary through a real token/cell,
nil-procedure `Interrupt` guard coverage, the four-site two-cell
allocation sweep, cell storage freed only at the last owner reference,
and replay index round-trip with Ready/Reading adjacency rows 79/80).
This step used file tools only and modified no production code, no
`design.md`, `proofs/ReaderGuard.lean` or `interrupt.qnt`, so every
executable gate — including the six new tests, which bring the
reader_guard suite from 33 to 39 tests — remains pending the separate
Riela verify rerun recorded in `.raven/reader-interrupt-verify.log`, and
no passing result is claimed here.


## Latest verification and regression update

The latest Riela verification log is
`.raven/reader-interrupt-verify.log`. It records
exit 0 for Lean proof, Quint check, consumer dependency closure, the 39
reader guard tests and 59 parent tests in `-o:none`. The consumer command
then exited 1 at its second settled seek, because the test demanded that
sequence numbers increase across different request generations. The overall
verification failed; subsequent gates were not reached in this attempt.
The proof log is `.raven/reader-interrupt-prove.log`
and records exit 0 for its Lean and Quint commands.

The consumer now exercises that failed case on consecutive settled seeks:
frame sequence must be positive, and freshness is established by the changed
request generation, matching current frame identity and requested slot.
A sequence is scoped to a job: `commit_job` resets the expected sequence to
1 and `job_event` increments the new job's counter. Rapid replacement and
hook replacement also explicitly check that the generation changed.
The new `test_cancelled_read_replay_counterexample` checks a literal
seven-step cancelled-read trace, including rejection of close during a read,
discard on leave and emit, drain, one cancel-release and terminal retry.
Existing numerical, allocation-failure, ownership, replay and threaded
barrier tests remain in place.

These edits were made with file tools only. Their compilation and execution,
both optimization modes, both consumer modes, 100 Quint traces, controls,
unchanged media verification and `mise run test` are pending the separate
Riela verification. No post-edit exit status or complete post-edit log exists
yet; the prior results do not establish that the modified suite passes.

## Review repair status

The latest verification log is
`.raven/reader-interrupt-verify.log`.
Lean and Quint exited 0, but the dependency-closure command exited 1 because
the consumer compared a `Native_Handle` with `0`. That comparison now uses
`nil`. Later stages were not reached, and all checks after this edit remain
pending; this file-only step did not run commands.

The sample accounting fix records SampleIn immediately on acquisition. The
consumer now requires a non-nil cancelled sample, checks frame mode, worker
stack observations and enabled detailed counters. The Darwin fault sweep adds
cell-allocation injection and a registration Protocol rollback scenario; a
new adapter test covers foreign next/close and a mismatched token. Replay
observes token counts after drain and captures the handle before freeing.
All of these additions are pending compilation and execution. The active-read exclusion mutation remains pending executable verification.

The latest pre-repair verification log is
`.raven/reader-interrupt-verify.log`:
its last command exited 0, including the previous media gate. The proof log
`.raven/reader-interrupt-prove.log`
records exit 0 for Lean and Quint. Neither log validates these subsequent
edits. All required post-edit checks, including `mise run test`, are pending.

## Test-step update: foreign admission

`test_adapter_foreign_and_mismatched` now tests the two guards separately:
an owner-thread call with a different token must fail, and a foreign-thread
call with the matching token must fail and leave the queued emission, phase
and failure state untouched. The synthetic stream is in `Reading` with one
queued emission, so if the owner guard is removed the emission decision
rejects before native access; the diagnostic and unchanged-state assertions
identify the violation. The previous foreign call also supplied the wrong
token, which could mask a missing owner check.

The independent numerical tables, literal cancelled-read counterexample,
allocation sweeps, token/cell ownership tests and replay checks described
above remain in the suite. The adapter fault sweep and consumer exercise
the production allocation and non-nil cancelled-sample paths; their
results after the implementation repairs are pending.

For reproducibility, the separate verification step should run
`python -B .riela/workflows/reader-interrupt/verify.py` in the prescribed
checkout-hashed isolation. It covers both optimization modes, the consumer,
100 seeded Quint traces and replay, mutation controls (including adapter tests
with counters disabled and enabled), and the media gate. Run `mise run test`
as well. Record the final status and complete log path for each run; the
existing `.raven/reader-interrupt-verify.log` ends with exit 0 for its final
command but predates the implementation repairs and this test edit. No
post-edit command was executed in this file-only step, so all of those checks
and their final exit statuses remain pending.

## Test-step update: independent flag comparisons

Added `test_irrelevant_flags_do_not_change_decisions` in
`guard_more_test.odin`. It compares 640 paired decisions without using the
oracle: flipping drained or running must not change a non-Destroy decision,
and flipping stopped must not change a Close or Destroy decision. This
supplements the existing numerical, counterexample, allocation-failure,
ownership and replay cases. The last failed case was a consumer pointer type
error; the consumer dependency check is the direct compile regression for it.

The latest available verification log is
`.raven/reader-interrupt-verify.log`.
It ends in exit 1 at the consumer dependency check, before the current fixes
and this new test; Lean and Quint had exited 0 in that run. This file-only
step ran no commands. The new test, consumer dependency check, adapter tests
with counters disabled and enabled, consumer, replay, mutation controls,
media gate and `mise run test` are pending the separate Riela verify step.
Run `python -B .riela/workflows/reader-interrupt/verify.py` in the required
checkout-hashed isolation and `mise run test`, preserving the complete log
path and final exit status for each. Prior passing logs predate these edits.
