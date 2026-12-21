# Implementation status

## Current status

No verdict is recorded here. The full gate has not been accepted. The earlier
`review.md` rejection and the entries below are historical. They describe the
state of each past revision and do not describe the current sources.

The package now has two gate invocations.

- `mise run verify:markup-cache` runs `python -B odin/markup_cache/check.py --package-only`.
  It runs every stage except `repo_tests`, the enclosing `mise run test`. It
  writes no evidence groups or `complete.json`, refuses `EMAKI_CACHE_EVIDENCE`
  and ends with `PACKAGE CHECKS PASSED`, never `ALL CHECKS PASSED`. `mise run test`
  depends on this task.
- `python -B odin/markup_cache/check.py` is the exhaustive workflow gate. It
  also runs `mise run test` with `EMAKI_CACHE_EVIDENCE` removed from that child
  only and `EMAKI_CACHE_OUTER_GATE` set, so a nested unflagged run is refused.

A failed run ends its output with each failed stage, its command and its cause.
`tests/test_evidence.py` checks this distinction and the evidence bookkeeping.
Results for these invocations come from the verification step, not from this file.

Absolute log paths in the historical entries below name scratch directories
that have since been removed. They are kept as `markup-cache-<id>/commands.log`.

---

# Historical: retry with three harness defects and staged deps path

The independent gate log `.raven/markup-cache-workflow.log` ended with exit 1.
Stages `consumer`, `lean`, `oracle`, `deps`, `structure`, `preflight` and
`markup_gate` passed. The failures were:

- `tests`/`tsan`/`controls`: exactly three of 68 tests failed, all in test
  code written in the previous retry, not in production transitions:
  `fault_sweep_joined_copies` never started the follower thread, so
  `pred_two_attached` timed out after 20 s and the scenario reported
  `Busy` (its not-attached sentinel) instead of running. The scenario now
  starts the follower after the leader's host has entered and before
  awaiting attachment.
  `same_thread_two_cache_cycle_is_recursive` discarded the cache-B result
  returned to `nest_a_invoke` without `m.result_destroy`, leaking the
  storage, pages array and PNG copy that the runner's tracking allocator
  reported. The invoke now captures and destroys that result.
  `cross_thread_cycle_is_broken_only_by_invalidation` made the leader host
  wait on the cycle job's own `done` semaphore, which `finished(&cycle)`
  also waits on; whichever waiter consumed the single post, the other
  timed out after 20 s. The leader now waits on its own
  `Cycle_Host.release_sema`, posted by the test after the cycle thread is
  observed finished (and by the deferred cleanup so a failed check can
  never leave the leader parked).
- `quint_replay`: exit 2 from `deps.py` before any replay ran. The staged
  tree is under `.raven`, which in this environment is a symlink outside
  the checkout; `deps.py` resolves every directory and requires it inside
  the resolved checkout, so the resolved staged path was rejected.
  `check.py` now runs the staged deps check on a physical copy created
  inside the checkout (`tempfile.mkdtemp(dir=ROOT)`, removed in a
  `finally`), and compares against resolved-relative directory names.
  Production replay binaries still build from the evidence tree unchanged.
- `repo_tests`: `mise run test` still fails at `verify:video-source`
  (`FAIL: use evidence under .raven`). That check resolves the checkout's
  `.raven` symlink but compares it against the unresolved `$PWD/.raven`
  path. It is outside the permitted edit scope (`mise.toml`,
  `odin/video_source/`) and remains unresolved; no fix is claimed here.

No commands were executed in this file-only step. Compilation and every
evidence group for this revision — debug, speed, consumer, deps,
allocation, concurrency, tsan, lean, oracle, quint, replay, mutations,
markup and repository — are pending the independent verification command
(`mise run build:port-raven`, then
`mise exec -- python -B odin/markup_cache/check.py` with a fresh absolute
`EMAKI_CACHE_EVIDENCE`). The Quint stage has not yet run past the deps
check on these sources, so replay agreement, shrink behaviour and the
replay mutants remain unexecuted. No Typst/LaTeX engine parity is claimed
from synthetic providers.

# Retry: disposal batch invariant (verification pending)

`garbage_add` now asserts its fixed capacity before recording a non-nil owner, rather than silently losing that owner if the stated bound is violated. `garbage_batch_retains_each_owner_at_capacity` checks the entire batch and nil handling. These changes have not been compiled or executed in this file-only step.

The latest workflow log `.raven/markup-cache-workflow.log` ended with exit 1. Quint production replay and its controls remain unimplemented. The repository gate failed at `verify:video-source`: `.raven` resolves outside the checkout in this environment, while that gate compares its resolved evidence path to the unresolved checkout path. All checks for this revision, including `mise run test`, are pending; no engine parity is claimed.

# Current file-only retry

Extracted the nonblocking lookup decision into the production index transition
`probe`, including atomic hit pinning, duplicate attachment, different-key
waiting and leader election. The render adapter now calls this transition and
rechecks it after waking. Added a direct transition test for election, joining,
waiting, invalidation and closed precedence. This is groundwork for production
replay; the Quint model, replay and dependent mutation controls remain absent.

No executable checks ran in this step. All checks for these edits are pending.
The latest independent workflow log, `.raven/markup-cache-workflow.log`,
ended in exit 1; its complete command log is
`markup-cache-z5kyfl9m/commands.log (removed scratch)`.
It reported the replay and related controls unexecuted and repository testing
failed at the video-source evidence-path check. Prior passing groups do not
verify this revision.

# Retry: flight test compile repair

The latest independent `.raven/markup-cache-workflow.log` ended with exit 1;
its complete inner log is
`markup-cache-tkpjqtbw/commands.log (removed scratch)`.
The flight-delivery test redeclared `entry` and `failure` when introducing
`status`. It now declares all three on the first call and assigns on the
second, preserving the pending and terminal assertions. This repair has not
been compiled or tested in this file-only step. All checks on this revision
are pending. The log also identifies unimplemented Quint production replay
and controls, and the repository gate's video-source evidence-path failure;
these remain unresolved and the overall implementation is incomplete.

# Retry: follower transition extraction

The latest `.raven/markup-cache-workflow.log` ended with exit 1. Native debug
and speed tests, consumer, Lean, oracle, TSan, and the markup gate passed in
that run. Quint production replay and its dependent controls remain missing;
`mise run test` failed at the video-source evidence path check. Follower
delivery now uses a separate production index transition, with a direct test
for pending, successful, and cancelled decisions. This is groundwork for
replay, not a substitute for it. These edits have not been verified; all
checks after them are pending the independent verification step.

# Retry: evidence status validation

The gate now distinguishes nested shell transcript lines in command output from commands it actually launched. Evidence sections require exactly one normal exit and one matching expected-status record per gate command; a signal or a zero exit for an expected failure cannot satisfy the evidence. Added bookkeeping regression cases for mismatched and signalled exits. These edits have not been executed in this step.

The latest independent `.raven/markup-cache-workflow.log` exited 1: Quint production replay and its mutation controls remain unimplemented, and `mise run test` failed in the video-source evidence path check. The native cache tests, consumer, Lean, oracle, ThreadSanitizer and markup gate passed in that earlier run, but do not verify this retry. All checks are pending after these edits; no complete evidence or engine parity is claimed.

# Implementation record: markup_cache

## Status

**Latest file-only repair:** Updated the `can-commit` mutation control to
target `index.odin`, where the production publication guard was moved, and
added a regression check that every configured mutation target occurs exactly
once in its source. The independent gate has not run on this revision. The
latest supplied workflow log, `.raven/markup-cache-workflow.log`, ended with
exit 1; its complete command log is
`markup-cache-y6vyjr3k/commands.log (removed scratch)`.
Production Quint replay and its controls remain unimplemented. The repository
gate also failed because `verify:video-source` resolves the `.raven` evidence
directory through a symlink but compares it to an unresolved checkout path;
that check is outside the permitted edit scope. All checks on this revision
remain pending; prior passing stages do not establish a passing current gate.

**Current retry:** Moved the leader publication and retirement decision from
`finish_leader` into `resolve_leader` in `index.odin`. The live render path
calls the same transition while holding the mutex; notification, disposal and
result copying remain outside it. This is a prerequisite for production replay,
not the replay itself. The extracted transition still depends on `Ctx`; probe,
join and delivery remain to be exposed. No executable checks were run in this
file-only step, so compilation and all verification of this revision are pending.
The latest supplied `.raven/markup-cache-workflow.log` ended with exit 1: Quint
replay and related controls were unexecuted, and `mise run test` failed at
`verify:video-source` (`FAIL: use evidence under .raven`). Its complete inner
log is `markup-cache-jv462uhh/commands.log (removed scratch)`.


**Latest implementation retry:** Extracted leader election and flight reference
transitions into `index.odin` and made the live adapter call them. Added a test
for a delayed attached reader retaining its retired flight while a new leader
is elected. This is preparation for replay, not the requested production replay:
probe, resolve, and delivery still need a shared transition interface, and the
Quint model, replay, shrink and associated mutation controls remain absent.
The new source and test have not been compiled or executed in this step.

The preceding independent run ended with exit 1 in
`.raven/markup-cache-workflow.log` (complete inner log
`markup-cache-z093dhb_/commands.log (removed scratch)`).
It reported native tests, consumer, Lean, oracle, ThreadSanitizer and markup
gate passed on the preceding sources; Quint replay and its controls were
unexecuted. `mise run test` exited 1 at `verify:video-source` with
`FAIL: use evidence under .raven`. Those earlier results do not validate this
retry. All checks for the changed sources and a complete gate remain pending.

**Current implementation step:** Hardened the production budget helpers against
two invalid inputs: an existing FIFO charge above the per-entry limit and a
negative charge-fold limit with an empty page list. Added regression assertions
to the existing budget tests. These checks fail closed; valid queues and
nonnegative limits retain their previous behavior. The Lean model uses natural
numbers and proves admission for valid queues, so the extra defensive rejection
is outside that theorem's domain. No commands or executable verification were
run in this step. Debug, optimized, oracle, and all other gates remain pending
for the independent verification run. Quint production replay and its controls
are still unimplemented; this is not a completed implementation.

**Current retry:** Hardened evidence bookkeeping so a stage section must end
with its own `PASSED` marker, even if the in-memory result says it passed.
Mutation controls also require a nonzero mutant exit status. The evidence
bookkeeping regression passed (`python3 -B odin/markup_cache/tests/test_evidence.py`,
exit 0). A scratch-wrapped attempt was rejected before execution by the shell
policy. The full gate was not rerun in this retry. The previous complete gate
is `.raven/markup-cache-65epds0m/commands.log`, exit 1: Quint production replay
and its controls are unimplemented, and the ThreadSanitizer control failed to
build. These remain blockers; no complete evidence or engine parity is claimed.

**Latest retry:** Fixed `check.py` to recognize Odin's singular success message
when exactly one test ran. The targeted oracle stage now passes in debug and
speed with memory tracking, and the tampered-vector control fails as expected.
It used the vectors from the previous gate rather than regenerating them; the
complete command log is `.raven/markup-cache-q7ojx03_/commands.log` (targeted
command exit 0). A separate attempt to regenerate vectors exited 1 because
Lean selected an unconfigured elan toolchain; its log is
`.raven/markup-cache-ubf6zv21/commands.log`. The full gate was not rerun:
creating a fresh run directory under the inherited build root was denied by
the sandbox. Quint production replay, its controls and TSan remain unresolved;
this retry does not constitute a passing verification or implementation.

**Retry:** The gate at `.raven/markup-cache-workflow.log` exited 1. Its oracle
reported two bad frees: invalid vectors can reconstruct a different FIFO after
incremental admission, and the harness freed a candidate even when admission
had transferred it to that FIFO. The oracle now checks that reconstruction is
exact before comparing the transition and frees candidates only when admission
did not take ownership. The oracle corruption and race controls now require a
nonzero exit as well as their expected diagnostics. These changes are not yet
verified. A targeted run could not create its fresh scratch directory under the
inherited build root (permission denied); no test process started. Quint replay,
its controls, ThreadSanitizer and the full repository gate remain outstanding.

**Update, 2026-12-16:** The previous independent gate ran the existing native tests and consumer, but failed overall. Its complete output is `.raven/markup-cache-6q3ykelt/commands.log` (exit 1); the repository test timed out. Quint production replay and its mutation controls remain unimplemented, and ThreadSanitizer failed to link its runtime. The Lean proof was repaired and `.raven/raven lean prove odin/markup_cache/proofs/Verified.lean` subsequently exited 0 with its axiom audit; see `.raven/markup-cache-lean-verified.log`. This does not establish the missing concurrent replay or a passing gate. `check.py` now writes per-group evidence when `EMAKI_CACHE_EVIDENCE` names an existing absolute directory and withholds `complete.json` for incomplete runs. The revised full gate has not been executed.

The following paragraphs describe the earlier implementation session and its then-current status.

**Written, not compiled, not run.** In this session every command that executes a program (`odin`, `python`, `mise exec`, `sed -i`) was refused with "requires approval"; only reads, writes and edits worked. The code was therefore reviewed by reading against the Odin and Lean sources in the repository, not by a compiler. The first execution will be the independent command (`mise run build:port-raven`, then `mise exec -- python -B odin/markup_cache/check.py`). Expect compile, `-vet` and proof errors, and treat anything not in a passing `.raven/markup-cache-workflow.log` as unverified.

The previous gate log showed the earlier 14 tests green; that evidence does not cover the code below.

**The gate is expected to fail.** `check.py` now reports PASSED, FAILED or UNEXECUTED per stage and exits 0 only when every stage passed. Stage `quint_replay` always reports UNEXECUTED because the Quint model and replay are not written, and the `controls` stage reports UNEXECUTED for the three controls that need them.

This revision answers `review.md` (the previous rejection). No engine parity is claimed: every provider is synthetic.

## Files (all under `odin/markup_cache/`)

| File | Content |
|---|---|
| `budget.odin` | `Limits`, `PRODUCTION_LIMITS` (32, 8 MiB, 16 MiB), `plan_admit` (the verified eviction planner) and `charge_of` (the checked page-length fold). Unchanged except that `charge_of` is now called by production code |
| `index.odin` (new) | `Key`, `Entry`, `Flight`, `State`, `Garbage` and the deterministic locked transitions: `register`, `deregister`, `find_ready`, `pin`/`unpin` with a saturation check, `admit`, `detach_all`, `cancel_pending`, `invalidate_locked`, `close_locked`. Nothing here locks, allocates or calls host code; callers lock and dispose of garbage after unlocking |
| `cache.odin` | public types and `init`, `invalidate`, `close`, `destroy` (lifecycle shell around the index transitions) |
| `render.odin` | the stack adapter: lookup, join, leader election, candidate preparation before host work, host call outside the lock, `finish_leader` single-critical-section resolve, replay-only leader copy |
| `cache_test.odin`, `concurrency_test.odin`, `fixtures_test.odin`, `fault_test.odin`, `support_test.odin` | package tests, all `#+test` (see `tests.md`) |
| `tests/oracle/oracle_test.odin` | Lean oracle comparison, staged by `check.py` |
| `proofs/Verified.lean`, `proofs/Oracle.lean` | admission, accounting and eviction theorems; vector generator |
| `consumer/main.odin` | external consumer through `markup.parse`, `cache.render`, `markup.view`, `markup.result_destroy` |
| `tsan_control/main.odin` | deliberately racing barrier control and its synchronized twin |
| `check.py` | the gate |

`odin/markup/` is untouched. No git, vendor, dependency or workflow edits.

## Review findings and what was done

1. **False-passing partial gate.** `check.py` rewritten: all stages listed in the design are stages of the script (preflight, structure, deps, tests with exact names, consumer and `otool -L`, Lean and axiom audit, staged oracle, Quint/replay, ThreadSanitizer, mutation controls, existing markup gate, `mise run test`); every stage runs and a non-PASSED stage fails the gate. It no longer overrides `ODIN_BUILD_ROOT` (the inherited hashed root is used; an unusable root is recorded in the manifest and a directory inside the output is used instead), it removes only its own run directory, it compares the runner's test count with the names found in the sources and passes them through `ODIN_TEST_NAMES`, and it rejects runner `[ERROR]`/`[WARNING]` records. The docstring no longer claims things it does not run.
2. **Production defects.**
   * `invalidate_locked` decides exhaustion first, so a pending flight gets `Closed` at the maximum epoch and `Cancelled` otherwise. Both lifecycle procedures read `st.allocator` before unlocking, and `destroy` copies it before freeing the state.
   * `register` applies the order closed, then recursion, then capacity, under the mutex; `render` only computes whether the calling thread already has a frame of this cache.
   * The candidate entry and the owned key copy are allocated outside the lock after election and before the host call (`prepare_candidate`). A preparation failure or a cancellation seen after it returns without calling the host and resolves through `finish_leader`. The flight's key is replaced by the owned copy and is cleared in the same critical section that resolves the flight, so no borrowed pointer remains in a retired flight.
   * `charge_of` is the fold used for the charge (`reply_charge`); the private duplicate against the 64 MiB markup limit is gone. Anything over the entry limit reports `max(int)` and is rejected by the planner without eviction.
   * `State.pins` counts non-index references; `destroy` returns Busy while `ops`, an active flight or a pin exists. `pin` refuses at `MAX_REFS` (one index reference plus 128 operations).
   * An attach now broadcasts the condition variable so tests can observe attachment deterministically (a spurious wake for other waiters, which re-check their predicate).
3. **Tests.** The unsynchronized tracker is no longer shared: threaded tests install a mutex-serialized allocator (`Test_Alloc`) as `context.allocator`. The coalescing test no longer relies on a 200 ms negative wait: it waits for the follower to be observed attached. The invalidation test now has a real attached follower. The Rust fixtures, the acceptance cases listed in `tests.md`, the fault sweeps, the 128/129 capacity test and the stale 64 MiB test were added.

## Deviations from design.md (honest list)

* **No fixed `32 + 128` entry slot pool and no maintenance mutex.** Entries are heap allocated (`new(Entry)`) and bounded by the same limits: at most 32 ready entries, plus at most one candidate per registered operation; a retired entry is freed by the last pin. Disposal batches are local per call, not serialized by a separate mutex. Design obligations about stable slot arrays and serialized clear batches are not met.
* **`index.odin` separates the deterministic transitions but the live shell is not yet shared with a replay.** `register`, `pin`, `admit`, `detach_all`, `invalidate_locked` and `close_locked` are separate procedures, but probe, join, resolve and release are still in `render.odin` (`lookup`, `finish_leader`, `release_pin`). A Quint replay would need them extracted; this was not done.
* **Quint model, production replay, `raven quint shrink`, random and directed ITF traces: not written.** Concurrent-protocol conformance is therefore supported only by the native thread tests.
* **Oracle input.** The staged oracle test reads the vector path from a generated constant (`VECTORS_PATH`) instead of the `CACHE_VECTORS` environment variable, because the environment API of this Odin build could not be inspected here.
* **can_commit control.** Detected by a direct `finish_leader` unit test, not by a replay mismatch.
* **Unwind allocation budgeting (design step 5)** is not separately swept; the generic ordinal sweeps cover the allocations of the paths that do run.
* **Lean.** The proofs are new and uncompiled. The file sets `linter.unusedSimpArgs` and `linter.unusedVariables` to false (style linters only) so that `-DwarningAsError=true` is not defeated by a lint over a `simp only` argument; if either option name is unknown to the pinned Lean, remove the line. Property `plan_admits_valid` states validity, exact bytes and minimality of the planner's result; Odin memory safety, scheduling and the concurrent protocol are outside the proofs.

## Unexecuted checks (nothing in this list may be claimed as passing)

Everything: compile and `-vet` of all new sources in debug and optimized modes; the test suite; Lean proof, axiom audit and oracle comparison; the false-theorem control; the consumer, its leak control and `otool -L`; `deps.py` boundary checks; the macOS arm64 ThreadSanitizer control, twin and suite; all mutation controls; the existing `odin/markup/check.py` gate; `mise run test`. Not written at all: Quint model, replay, shrink, ITF controls, unwind-budget sweeps, allocator-gated parked-copy test.

## Next steps

1. Run the independent command and fix compile, `-vet` and Lean errors from `.raven/markup-cache-workflow.log`.
2. Extract probe/join/resolve/release into `index.odin` as deterministic procedures, then write `cache.qnt`, the replay adapter and the shrink runner per the design.
3. Re-run until every stage is PASSED; only then update this record with the log path and counts.
# Verification retry: evidence section parsing

The latest independent run, `.raven/markup-cache-workflow.log`, exited 1.
Its structure stage exposed an evidence parser defect: subprocess output can
contain stage markers, which `run` prefixes with `| `, but the parser searched
for the marker as a substring and accepted that nested marker as the end of
the outer stage. `check.py` now matches complete, unprefixed stage marker lines
and escapes the stage name. The existing nested-marker regression remains
unchanged. This edit has not been executed; the structure test and full gate
are pending the independent verification step.

That run passed the native debug and optimized tests, consumer, dependency,
Lean, oracle, ThreadSanitizer, and markup stages. It did not implement or run
the required Quint production replay or its mutation controls. `mise run test`
also exited 1 at `verify:video-source` with `FAIL: use evidence under .raven`;
the repository gate is therefore not passing. These results describe the prior
run, not verification of this edit. No engine parity is claimed.


# Verification retry: publication interface

The latest independent `.raven/markup-cache-workflow.log` ended with exit 1; its complete command log is `markup-cache-ulptz7o5/commands.log (removed scratch)`. It reports native tests, consumer, dependencies, Lean, oracle, TSan and markup passing for that prior revision. Quint production replay and its mutation controls were unexecuted, and `mise run test` failed at the video evidence path check: the checkout `.raven` resolves to a different absolute path than the unresolved path used by that independent check.

`resolve_leader` now accepts the candidate directly and returns the leader pin, rather than accessing the render adapter’s `Ctx`. The live adapter and oversized follower-pin regression use that same transition. This removes one render-specific dependency from the transition interface needed for production replay; it does not implement the missing model or replay. No commands were executed in this file-only step. Compilation, all gates and complete evidence for this revision remain pending.


# Verification retry: cancellation test compilation

The independent run `.raven/markup-cache-workflow.log` ended with exit 1; its complete command log is `markup-cache-h4povang/commands.log (removed scratch)`. The cancellation transition test redeclared `failure` in one scope, preventing the native suite, TSan suite and mutation baseline from compiling. The leader result now uses a distinct `leader_failure` binding while the follower assertions continue to inspect `failure`. No assertions were removed.

This edit has not been executed. Debug, optimized, allocation, concurrency, TSan, mutation and complete-gate results for this revision are pending independent verification. The previous run reported consumer, dependency, Lean, oracle and markup stages passed, but Quint production replay was unexecuted. The repository test exited 1 at `verify:video-source` with `FAIL: use evidence under .raven`; it remains unresolved. The required Quint model, production replay, shrink and associated controls remain unimplemented, so the cache work is not complete and the gate must continue to fail until they exist and pass.


# Verification retry: ambiguous evidence sections

The latest independent run ended with exit 1; its complete command log is
`markup-cache-4w6v8eug/commands.log (removed scratch)`.
The gate now rejects duplicate unprefixed boundaries for a stage, so concatenated
or corrupted transcripts cannot certify an earlier successful section. A regression
test exercises duplicate successful sections. This change and its test have not
been executed in this file-only step.

The required Quint model, production replay, shrink, and associated mutation
controls remain unimplemented. The repository test in the independent run failed
at video-source evidence validation because the checkout's .raven is a symlink
to a location outside the unresolved checkout .raven path used by that check.
All checks for the current revision, including the evidence regression, remain
pending; no completion manifest or passing verification is claimed.

# Verification retry: preparation transition

The latest supplied workflow log ends with exit 1. Its complete command log is
`markup-cache-hsbkrozm/commands.log (removed scratch)`.
It reports Quint replay and several controls unexecuted, and `mise run test`
failed at `verify:video-source` with `FAIL: use evidence under .raven`.

The live adapter now calls the allocation-free `prepare_flight` transition
under the index mutex to install the owned key or report cancellation or
allocation failure. A transition test checks that a cancelled flight retains
its previous key and that cancellation wins over allocation failure. This is
one prerequisite for a replay of the production protocol; it is not the
required Quint model or replay. No commands were run in this file-only step.
The new test, compilation and all verification groups for this revision are
pending. No engine parity or passing gate is claimed.


# Verification retry: cancellation loop syntax

The latest independent workflow exited 1; its complete command log is `markup-cache-0qmbvjs1/commands.log (removed scratch)`. The compiler rejected the inline array literal in the cancellation test loop. The test now binds the same two `Failure` values to an array before iterating, retaining all existing assertions. The native suite, TSan suite, and mutation baseline were blocked by that syntax error.

No executable checks ran in this file-only step. Compilation and every evidence group for this revision remain pending. Quint production replay and associated controls remain incomplete; the prior repository test also failed its video-source evidence path check. No completion manifest or passing gate is claimed.
# Verification retry: drain transition

The latest independent workflow ended with exit 1; its complete command log
is `markup-cache-yj0kicno/commands.log (removed scratch)`.
Native debug and optimized tests, consumer, dependencies, Lean, oracle, TSan,
and the markup gate passed in that run. Quint production replay and several
mutation controls were unexecuted. The repository test failed at
`verify:video-source` with `FAIL: use evidence under .raven`.

The production destroy guard now calls the allocation-free `drained` index
predicate. A transition test checks registered operations, a physically active
flight after cancellation, and reader pins independently. This makes the
actual shutdown predicate available to a future production replay; it does
not provide that replay. The new test and all checks for this revision remain
pending the independent verification step. No completion manifest or engine
parity is claimed.


# Verification retry: reader reference invariant

The latest supplied workflow log ended with exit 1; its full command log is
`markup-cache-n0ff_kvp/commands.log (removed scratch)`.
The required Quint model, production replay and related mutation controls remain
unimplemented. The repository test also failed at video-source evidence path
validation.

The production reference-release transitions now assert that a reference exists
and that a reader pin cannot consume the index's reference. Previously an
unbalanced release could silently decrement a nonpositive count or leave the
global pin count unchanged. A transition test covers two reader pins, eviction,
and final retirement of the owner. These assertions diagnose invariant violations;
they do not replace the required production replay.

No executable checks were run in this file-only step. Compilation, this new test,
all evidence groups and the full gate for this revision remain pending independent
verification. No completion manifest or engine parity is claimed.
# Verification retry: mutation detector isolation

The latest independent workflow log `.raven/markup-cache-workflow.log` ended
with exit 1; its complete command log is
`markup-cache-d2ur312_/commands.log (removed scratch)`.
The reader-pin mutant aborted in an unrelated test before the declared detector
could report its failure. Each mutant now runs its declared detector alone, while
the unchanged full suite remains the baseline before and after the controls. The
reader-pin detector stops after reporting a missing pin rather than releasing an
unacquired reference. The gate still requires a normal failing test summary.

These edits have not been executed. All checks for this revision are pending.
Quint production replay and its controls remain unimplemented; the previous
repository test also failed its video-source evidence path check. The gate must
remain nonzero until all required checks pass.

# Quint production replay (written, unexecuted)

`cache.qnt` and the staged `tests/replay/replay_test.odin` adapter now
implement the design's replay map against the unchanged production
transitions; `check.py` stage `quint_replay` executes directed and random
Rust-backend traces in both builds, the ITF corruption/shrink controls, the
Quint oversized counterexample and the reader-pin/can-commit replay mutants,
and the controls stage no longer stops at UNEXECUTED. Production sources,
the Lean proofs and the clean-detection predicate are unchanged in this
step. No commands were executed: compilation of the staged fragment, Quint
typechecking, trace generation, replay agreement and shrink behaviour are
all pending the independent verifier (`mise run build:port-raven`, then
`mise exec -- python -B odin/markup_cache/check.py` with a fresh absolute
`EMAKI_CACHE_EVIDENCE`). The repository `mise run test` failure at
`verify:video-source` is outside the permitted edit scope and remains
unresolved. No Typst/LaTeX engine parity is claimed from synthetic
providers.

# Parked copy, spurious wake and recursion cycles (written, unexecuted)

Test-only additions under `odin/markup_cache/` close the three gaps the test
record listed as unwritten: an allocator gate in `support_test.odin` (exact
size, mutex released while parked) with
`parked_copy_does_not_block_unrelated_render` in `fault_test.odin`; a gated
direct spurious-wake observation in `concurrency_test.odin`
(`spurious_broadcasts_leave_joined_reader_pending_until_resolve`); and
recursion-cycle coverage (`cross_thread_cycle_is_broken_only_by_invalidation`
rescued by invalidation, since a spawned joiner is outside the thread-local
frame chain, plus `same_thread_two_cache_cycle_is_recursive` for the
same-thread A-B-A chain). Production files, the Quint model/replay, proofs
and gate logic are unchanged. No commands were executed; compilation and
all runs are pending the separate verifier. No Typst/LaTeX parity is
claimed.
