# Latest independent verification, 2026-12-16

The command-status regression in `tests/test_evidence.py` now checks that an
expected-failure control rejects both exit 0 and termination by signal, and
accepts a normal nonzero exit. Run `python3 -B
odin/markup_cache/tests/test_evidence.py`: two tests passed, exit 0; the full
output is `.raven/markup-cache-test-current/evidence-test.log`. This exercises
the Python gate with mocked commands, not a real mutation or the cache.

The requested Raven build was not started: fresh scratch creation under the
root returned by `python3 -B scripts/odin_paths.py` failed with
`PermissionError: Operation not permitted` (setup exit 1). The independent
gate was invoked with a fresh absolute evidence directory and exited 1 for the
same reason; complete output is
`.raven/markup-cache-test-current/verification.log`, with the gate's own log
at `.raven/markup-cache-8lrgcbsr/commands.log`. No verification group ran and
no `complete.json` was produced. The build, native and allocation checks,
sanitizer, proof, oracle, Quint/replay, mutations, markup and repository gate
therefore remain pending in this retry. Quint production replay and its
required mutation controls are still unimplemented; earlier evidence cannot
establish their correctness. No production sources were changed in this retry.

This retry adds a regression test for evidence bookkeeping and runs it in the
structure stage. A group now requires both passing stage results and complete
log sections before its PASS line; evidence is refreshed after each stage, so
an interrupted run retains completed groups without creating a completion
marker. Timeout and command-start failures are explicitly recorded in the
command log. The regression exercises a stale completion marker, a missing
stage section, partial results, and the eventual all-passing case. Reproduce
with `python3 -B odin/markup_cache/tests/test_evidence.py`; exit 0 and complete
output are in `.raven/markup-cache-independent/evidence-test.log`. This tests
the bookkeeping only, not the underlying cache checks.

The independent Raven build could not create its fresh private scratch directory
under the inherited hashed build root; exit 1 and complete output are in
`.raven/markup-cache-independent/build.log`. The gate likewise stopped at
scratch setup, with no groups executed; its complete output and failed manifest
are in `.raven/markup-cache-nehaz6hp/commands.log` and `manifest.json`, and the
14 group files in `.raven/markup-cache-independent/evidence/` are incomplete.
The shell wrapper intended to capture the gate exit status failed because
`status` is read-only in zsh, so its direct numeric status was not captured;
the gate's setup failure path explicitly exits 1. No completion marker exists.
The independent gate was run before adding the regression to its structure
stage and could not reach that stage. Native tests, Lean, Quint replay,
sanitizer, mutations, markup and repository checks remain unexecuted in this
retry; historical results below are not current passing evidence.

This retry strengthened the mutation gate: a nonzero mutant run must now list
its designated detector in the Odin runner's failed-test summary, rather than
merely mention the test name. A Python syntax and positive/negative pattern
probe exited 0; output and status are in `.raven/markup-cache-gate-pattern.log`.
Reproduce with `python3 -B -c 'import ast,re; ast.parse(open("odin/markup_cache/check.py").read()); p=re.compile(r"^\s*-\s+markup_cache\."+re.escape("detector")+r"\s",re.M); assert p.search(" - markup_cache.detector  expected false\n"); assert not p.search("Finished 1 test. All tests were successful. markup_cache.detector\n")'`.
This probe does not run a mutant or establish the full gate. A timeout without
a failed-test summary is now an incomplete control, not a successful detection.
The full gate was not retried after the prior scratch permission failure; the
previous failure and pending checks below remain applicable.

The current independent gate exited **1** before any verification group ran: the inherited hashed build root resolved to `$ODIN_BUILD_ROOT/markup-cache-tree.GAbLH7vd-cf4f6c31120e`, but creation of its fresh `run.*` directory failed with `PermissionError: Operation not permitted`. The complete command output and exit status are in `.raven/markup-cache-test-step/verification.log`; the gate's own log is `.raven/markup-cache-vixbd_pn/commands.log`. All 14 evidence group logs in `.raven/markup-cache-test-step/` report incomplete. A deliberately pre-existing `complete.json` was removed before scratch setup, and no new completion marker was written. `check.py` was parsed successfully with Python's `ast.parse` (exit 0). The preceding Raven build attempt exited 1 because its temporary directory was inaccessible; no successful rebuild is claimed.

The gate now fails if the inherited root is inaccessible rather than switching build roots. It initializes incomplete group logs and removes a stale completion marker before setup, and records setup failures in its manifest and group logs. Reproduce after making the inherited hashed build root writable: run `mise run build:port-raven`, then set `EMAKI_CACHE_EVIDENCE` to a fresh absolute existing directory and run `mise exec -- python -B odin/markup_cache/check.py`. Both commands require the prescribed private scratch directory. Quint production replay, its controls, ThreadSanitizer and the full repository test remain blocking and are not established by this run. The older results and static review below are historical, not current passing evidence.

# Tests: markup_cache

## Status: written, NOT EXECUTED in this session

Every command that runs a program (`odin`, `python`, `mise exec`, `sed -i`) was again refused with "requires approval" in this session, so nothing below has been compiled or run. The only evidence is the previous gate log `.raven/markup-cache-workflow.log` (14 old tests green in `-o:none -debug` and `-o:speed`), which does not cover any of the code or tests listed here. The independent command (`mise run build:port-raven`, then `mise exec -- python -B odin/markup_cache/check.py`) is the first execution. Expect compile or `-vet` errors to fix on the next retry.

`check.py` no longer exits 0 on a partial run: each stage is PASSED, FAILED or UNEXECUTED and only all-PASSED exits 0. As written it **will fail** while the Quint model and production replay are missing (stage `quint_replay` always reports UNEXECUTED) and while three mutation controls cannot run.

## Test sources (all begin with `#+test`)

| File | Tests |
|---|---|
| `cache_test.odin` | budget policy (6), single-thread lookups, key fields, fallbacks, lifecycle, FIFO, integrated budgets, stale-success resolve |
| `concurrency_test.odin` | real threads with semaphores and predicates on production state |
| `fixtures_test.odin` | the Rust `src/tests.rs` typeset fixtures through the public parse/render API |
| `fault_test.odin` | allocation-failure ordinal sweeps |
| `support_test.odin` | synchronized fault-injecting allocator, scriptable host, bounded `await`, jobs |
| `tests/oracle/oracle_test.odin` | staged by `check.py` only: Lean vectors against the production planner, fold and FIFO |

`check.py` derives the exact test-name list from the sources, requires the count in the runner summary to equal it, and passes the full list through `-define:ODIN_TEST_NAMES` in the debug build.

## Rust correspondence

`.raven/markup-reference/src/typeset/cache/tests.rs`:

| Rust test | Odin test(s) | What is asserted |
|---|---|---|
| `warm_hit_completes_while_cold_compilation_is_parked` | `warm_hit_completes_while_unrelated_cold_job_is_parked` | warm hit finishes (5 s deadlock guard only) while the cold leader is parked and a duplicate is observed attached (`active.refs >= 2`); both cold readers get marker 2, the duplicate's own host never runs |
| `failures_are_cached_per_syntax_and_panics_release_the_active_slot` | `failures_are_cached_per_syntax`, `worker_failure_reaches_attached_waiter_and_is_cached`, `cancellation_frees_the_slot`, `rejected_is_cached_and_temporary_is_not` | same bytes fail under Typst and succeed under LaTeX; an explicit `Worker_Failed` with an attached waiter delivers Rejected to both and repeats from the negative entry. The Rust panic path has no Odin equivalent (no panic recovery is claimed) |
| `cache_enforces_entry_and_total_png_budgets` | `integrated_budgets_match_rust_cache_test`, `small_limits_exercise_count_and_byte_eviction`, `oversized_result_is_shared_by_joined_readers_without_indexing`, budget tests | a,b at E give T; c evicts a and leaves b first; E+1 is delivered, not indexed, recomputed; 32 numbered failures leave 32 entries and 0 bytes. The integrated c is the smallest valid 9-byte page (the Rust one-byte PNG is invalid in markup) so its expected bytes are E+9 |

`src/tests.rs`, through `fixtures_test.odin`, each document rendered directly and through the cache cold and warm, with a synthetic host:

`standalone_typeset_pages`, `explicit_page_break_is_preserved`, `rejected_inputs_remain_visible`, `djot_embeds_and_literal_code` (one Text plus four pages with an inline callback, five pages without), `fenced_math_has_compact_dimensions_and_unclosed_source_is_visible`, `embedded_drawing_uses_intrinsic_size_for_absolute_shapes` (192 and 960 are supplied by the synthetic host, not computed), and `document_structure_fixtures_have_no_requests_and_no_host_work` for the three parse-only tests whose assertions stay in `odin/markup`.

None of these show Typst or LaTeX engine behavior, translation, fonts, cropping, layout or encoding.

## Other native coverage

All five syntaxes and four placements are reached (`syntaxes_and_placements_are_all_reached`); single key fields differ (`key_fields_select_distinct_entries`: placement, generation, identity, route); malformed and non-Reply outcomes equal the direct render and are cached status-only (`malformed_replies_are_cached_status_only_and_match_direct_render`); anchor independence and per-caller fallback (`reuse_is_anchor_independent_and_survives_document_destruction`); request 65/66 and over-long bodies are Limited before any lookup (`preflight_limits_bypass_the_cache`); absent callbacks (`absent_callbacks_are_unsupported_without_retry`); no hit promotion (`fifo_has_no_hit_promotion`); lifecycle, repeated invalidate, init/destroy/Busy (`invalidate_forces_recompute_and_lifecycle_errors`, `epoch_exhaustion_closes_instead_of_wrapping`); Closed wins over Recursive and Busy destroy inside a render (`recursion_is_rejected_and_closed_wins_over_recursion`); a staged valid success after the host recheck and an invalidation before the resolve is discarded by the real `finish_leader` (`stale_success_after_recheck_is_not_published`).

Threads: `duplicate_cold_misses_coalesce_into_one_host_call` (the follower is observed attached before the gate opens, so it cannot lead), `invalidate_cancels_parked_leader_and_attached_follower` (the follower returns Cancelled while the provider is still parked), `different_key_waiter_retries_after_leader_finishes_with_one_host_at_a_time` (peak simultaneous host work is 1), `close_wakes_joined_readers_and_destroy_is_busy_until_they_leave`, `capacity_of_128_registered_renders_then_busy`, `stale_large_reply_after_invalidate_is_not_copied` (64 MiB reply, zero full-size allocations when stale, exactly one for a fresh lone oversized leader), `results_outlive_eviction_invalidation_and_destruction_and_free_on_another_thread`, `parallel_readers_of_one_entry_see_the_same_bytes`.

`injected_broadcasts_do_not_complete_a_joined_reader` injects eight broadcasts while the decision is pending and then checks the follower carries the published pages. It cannot observe that the follower actually re-entered its wait between broadcasts, so it is weaker than a hook-based proof; a reader that returned early would still fail it because it would carry a zero reply.

Faults (`fault_test.odin`): every allocation ordinal of cold single page, cold two pages, warm hit, negative (Rejected), Temporary and inline Text is failed once. Each must return exactly `Out_Of_Memory` with a zero result, leave no registered operation, active flight or pin, free everything (tracker) and allow a successful fresh call; the ordinal after the last never fails. `fault_init_failure_leaves_a_zero_handle_and_retries` covers `init`.

## Not covered by the native tests (listed, not claimed)

* Allocation-failure sweeps of the joined-reader copy, the shared-leader copy and the transport-error dummy allocations (design step 5 budgeting) are not written.
* A parked-copy test with allocator gates is not written.
* No test observes a spurious wake directly (see above).
* Recursion across two threads and cross-thread dependency cycles are not tested.
* Quint model, ITF replay of production transitions, `raven quint shrink` and the ITF controls are not written.

## Controls (`check.py`, stage `controls`)

Each runs on a copy under `.raven/markup-cache-<nonce>/controls/<case>`; the unmodified copy must first pass the identical command, the target expression must occur exactly once, the mutant must build, and the failing run must name the expected test. After all mutants the original is rerun.

| Control | Change | Detector |
|---|---|---|
| entry-bound | `charge > l.entry` to `charge >= l.entry` | `budget_rejects_oversized_without_eviction` |
| head-subtraction | `bytes -= head` to `bytes -= 0` | `budget_total_eviction_matches_rust_fixture` |
| placement-equality / generation-equality | field comparison replaced by `true` | `key_fields_select_distinct_entries` |
| hit-promotion | move a hit head to the tail | `fifo_has_no_hit_promotion` |
| joined-retry | never join (`&& false`) | `duplicate_cold_misses_coalesce_into_one_host_call` (fails by the 20 s attach deadline) |
| can-commit | right-hand side replaced by `true` | `stale_success_after_recheck_is_not_published` |
| temporary-cached | `transient := false` | `rejected_is_cached_and_temporary_is_not` |
| negative-as-text | negative entry replayed as `Text` | `rejected_is_cached_and_temporary_is_not` |
| consumer leak | skip one `result_destroy` | tracker report and exit 1 |
| false Lean boundary | append a false `decide` theorem | Lean failure naming it (in the `lean` stage) |

Not executed (the stage reports UNEXECUTED): omit a reader pin, corrupt an ITF observable or operation tag, admit oversized in Quint.
The can-commit detector is the direct `finish_leader` unit test, not the replay mismatch on the ready count that the design prescribes.

## Independent test-step review (static only, nothing executed)

In the test step `python3 -B scripts/odin_paths.py`, `odin version` and every other program invocation were refused with "This command requires approval". No build, test, Lean, TSan or control was run, and no hashed scratch root could be resolved. The only execution evidence in `.raven` remains the old 14-test run, which predates the current sources. No production file was changed.

Read-only inspection of `budget.odin`, `index.odin`, `cache.odin`, `render.odin`, `proofs/` and the test headers found:

* All five test sources start with `#+test`. There are 49 `@(test)` procedures (cache 23, concurrency 12, fault 7, fixtures 7). `support_test.odin` has none.
* `Verified.lean` contains no `sorry`, `axiom`, `admit` or `native_decide` (the grep hits are only the comment that says so).
* Lock discipline: `lookup`, `finish_leader`, `release_pin`, `invalidate` and `close` allocate, copy, call the host and free only outside `st.mu`. `index.odin` never blocks, allocates or calls host code.
* Pin and reference accounting is consistent on every path read: the index reference, `followers` preloaded pins and the leader pin in `finish_leader`. Retired flights clear `f.key` under the lock, so a borrowed key is not compared after the leader's document may go away.
* No defect was found by reading. This is not a substitute for the compiler: `-vet` shadowing and unused checks, `Garbage` capacity (silent drop at 34 items, bounded by 32 ready entries plus the candidate) and the Lean `set_option` lines are unverified.

Gaps beyond those listed above:

* Two caches used from two threads whose providers call each other can deadlock. Same-thread recursion is detected through `top_ctx`, and cross-thread cycles across caches are not.
* After `invalidate` with a parked leader, callers on the new epoch wait for that leader to return, because one cold job runs at a time. The tests assert Cancelled for the old-epoch readers only, not new-epoch latency.
* The independent command is expected to exit non-zero: `check.py` reports the `quint_replay` stage and three controls as UNEXECUTED.

Required next run: `mise run build:port-raven`, then `mise exec -- python -B odin/markup_cache/check.py`. Fix the first compile, `-vet` or Lean error it reports. After that, write the Quint model and replay, or the gate cannot pass.
