# Implementation record: markup_cache

## Status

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
