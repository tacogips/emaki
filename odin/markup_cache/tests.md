# Tests

## Current coverage notes

This file is a chronological record. Entries below describe past revisions and
their runs, and no entry is a current verdict. Log names such as
`markup-cache-<id>/commands.log` refer to scratch directories that were removed.

`tests/test_evidence.py` also covers the two gate invocations. It checks that
`--package-only` runs every stage but `repo_tests`, refuses
`EMAKI_CACHE_EVIDENCE`, writes no evidence or `complete.json` and ends with
`PACKAGE CHECKS PASSED`. It checks that the unflagged gate keeps `repo_tests`
and its evidence, that the repository child loses `EMAKI_CACHE_EVIDENCE` and
receives `EMAKI_CACHE_OUTER_GATE`, that a nested unflagged run is refused, that a
failure tail names the stage, command and cause, and that `mise.toml` makes
`verify:markup-cache` a dependency of `test`.

---

# Test-step update: lookup transition coverage

The evidence parser now requires the numeric exit record to precede the
command-end record. `test_status_must_precede_command_end` supplies a reversed
transcript and requires incomplete evidence and no completion marker. This is
an evidence bookkeeping regression, not a cache or mutation-control test.

No executable checks were run in this file-only step. The independent verifier
should run `mise exec -- python -B odin/markup_cache/tests/test_evidence.py`,
then `mise run build:port-raven` and `mise exec -- python -B
odin/markup_cache/check.py` with a fresh absolute `EMAKI_CACHE_EVIDENCE`
directory, retaining complete output and final exit statuses. All checks on
this revision remain pending. The latest prior complete workflow log is
`.raven/markup-cache-workflow.log`, exit 1; its gate log is
`markup-cache-n0ff_kvp/commands.log (removed scratch)`.
It reports missing Quint production replay and dependent controls and a
repository failure at `verify:video-source`. Earlier passing stages do not
verify the current revision.

The evidence parser now rejects a stage whose closing marker occurs only after
another stage begins. `test_later_stage_cannot_close_interrupted_section`
constructs that interrupted-log case and checks that no completion marker is
written. This checks bookkeeping only; it does not validate stage assertions.

No executable checks ran in this file-only step. Run `mise exec -- python -B
odin/markup_cache/tests/test_evidence.py`, then `mise run build:port-raven` and
`mise exec -- python -B odin/markup_cache/check.py` with a fresh absolute
`EMAKI_CACHE_EVIDENCE` directory. Preserve the complete logs and final exit
statuses. All current groups are pending. The latest supplied complete log,
`.raven/markup-cache-workflow.log`, ended with exit 1; its command log is
`markup-cache-cvhqvl3h/commands.log (removed scratch)`.
It reports missing Quint production replay and dependent controls, and failure
of `mise run test` at the video evidence-path check. The latest production
edits have not been verified by that run.

`cancelled_publication_delivers_failure_to_attached_follower` drives the actual
publication transition after invalidation. It checks that a pending delivery
does not consume a follower reference, a stale success cannot be indexed or
reserve pins, the candidate is retired, the borrowed key is cleared, and the
attached follower receives cancellation. This is a sequential transition
regression; it is not concurrent replay or proof of the complete protocol.

No executable checks ran in this file-only step. The regression and all
verification groups remain pending. The separate verifier should run
`mise run build:port-raven` and `mise exec -- python -B
odin/markup_cache/check.py` with a fresh absolute `EMAKI_CACHE_EVIDENCE`
directory, retaining complete logs and final exit statuses. The latest
supplied complete gate log is `.raven/markup-cache-workflow.log`, exit 1;
its command log is
`markup-cache-ulptz7o5/commands.log (removed scratch)`.
It reports unexecuted Quint production replay and dependent controls, and a
repository failure at the video evidence-path check. Subsequent implementation
edits and this regression have not been compiled or verified.

The lookup refactor moved the hit-promotion and duplicate-join mutation targets
from render.odin to index.odin. The join mutant now names the direct probe
regression as its detector, avoiding reliance on a potentially blocked thread.
A new reader-pin mutant and probe_hit_reserves_and_releases_reader_pin check
that a warm lookup takes and releases a pin. This direct transition test does
not replace production replay or its per-step reference-count control.

No executable checks ran in this file-only step. Reproduce with
`mise exec -- python -B odin/markup_cache/tests/test_evidence.py`, then
`mise run build:port-raven` and `mise exec -- python -B
odin/markup_cache/check.py` with a fresh absolute
`EMAKI_CACHE_EVIDENCE` directory. Preserve the full command output and final
exit status. Compilation, native tests, controls and all evidence groups remain
pending for this revision. The latest supplied complete log is
`.raven/markup-cache-workflow.log`, exit 1, with its command log at
`markup-cache-z5kyfl9m/commands.log (removed scratch)`:
Quint production replay and dependent controls were unexecuted, and the
repository gate failed at verify:video-source (evidence path).

# Test-step update, 2026-12-17

`test_nested_success_marker_cannot_complete_unfinished_stage` complements the
previous nested-marker regression: a subprocess prints a passing stage marker,
but evidence must stay incomplete until the gate emits its own closing marker.
The latest `.raven/markup-cache-workflow.log` ended with exit 1 and recorded a
failure of the prior nested-marker test; the reported parser fix and this new
regression have not been executed. Reproduce with `mise exec -- python -B
odin/markup_cache/tests/test_evidence.py`, then run `mise run build:port-raven`
and `mise exec -- python -B odin/markup_cache/check.py` with a fresh absolute
`EMAKI_CACHE_EVIDENCE` directory. Preserve the complete log path and final exit
status. All groups remain pending for this revision. Production Quint replay,
shrink and related controls remain unimplemented, and the prior repository
gate failed at `verify:video-source`.

The evidence regression `test_nested_stage_markers_cannot_close_gate_section`
checks that stage-like lines printed by a nested command are quoted as output,
so they cannot truncate a gate-owned stage section. This is an evidence
parser check and makes no claim about cache behavior. Run `mise exec -- python
-B odin/markup_cache/tests/test_evidence.py`, then build Raven and run
`mise exec -- python -B odin/markup_cache/check.py` with a fresh absolute
`EMAKI_CACHE_EVIDENCE` directory. Preserve complete logs and final exit
statuses. Neither command was executed in this file-only step; all verification
groups remain pending on this revision. The latest complete prior log is
`.raven/markup-cache-workflow.log` (exit 1): native and sanitizer builds failed,
Quint production replay and controls were unexecuted, and `mise run test`
failed. The reported flight-delivery compilation fix is also unverified.

`oversized_publication_transfers_follower_pins` exercises production
publication and delivery transitions with two followers and an unindexed
positive candidate. It checks the three reserved pins, both deliveries,
flight retirement and garbage collection after the final release. This is a
sequential transition regression, not concurrent replay or an allocator proof.
It has not been compiled or executed. All evidence groups remain pending on
this revision; Quint production replay and its dependent controls are missing.
The separate verifier must retain its complete log and final exit status.

This retry tightens the Odin runner summary parser: it requires exactly one
complete success summary with a nonzero count and matching singular or plural
wording. `tests/test_evidence.py` adds positive cases and rejects detached
success text, inconsistent counts, duplicate summaries, failures and skips.
This checks evidence parsing, not the cache or the assertions in a test run.

No commands or executable checks were run in this file-only step. Run
`mise exec -- python -B odin/markup_cache/tests/test_evidence.py`, then build
Raven and run `mise exec -- python -B odin/markup_cache/check.py` with a fresh
absolute `EMAKI_CACHE_EVIDENCE` directory. Preserve the final exit status and
complete log path; all groups and the new regression remain pending for this
revision. The latest supplied complete log is
`.raven/markup-cache-workflow.log` (exit 1): it reports the old can-commit
mutation target mismatch, missing Quint production replay and controls, and
`mise run test` failing at `verify:video-source`. The mutation target has since
been updated, but its repair has not been verified. The missing replay and
repository failure remain unresolved.

This retry adds `cancelled_flight_decision_survives_close`, exercising the
production index transitions for an attached reader: invalidation cancels the
flight, subsequent close preserves that decision, and the flight stays in use
until both references leave. It is a direct transition test, not Quint replay
or evidence of concurrent scheduling. The evidence regression also checks that
a successful command cannot mask a later command with no numeric exit status;
the evidence writer now requires a numeric exit for each logged command.

These changes were not executed. The independent verifier must build Raven and
run `mise exec -- python -B odin/markup_cache/check.py` with fresh evidence,
retaining the complete logs and final statuses. All groups remain pending for
this revision. The supplied `.raven/markup-cache-workflow.log` ends in exit 1:
Quint production replay and associated controls were unexecuted, and
`mise run test` failed at `verify:video-source`. No production files were
changed in this test step.

This retry adds a regression for a stage reported as passed without a complete
evidence section. `write_evidence` now returns whether every requested group is
complete, and the final gate exits nonzero and records a failed manifest if it
is not. The regression invokes `main` with a mocked passing stage that emits no
command; it checks the exit status, manifest status, group log and absence of
`complete.json`. This guards evidence bookkeeping only, not the assertions
inside a stage. Run `mise exec -- python -B odin/markup_cache/tests/test_evidence.py`
and then the independent full gate described below. Neither was executed in
this retry; their exit statuses and complete logs are pending.

The latest `.raven/markup-cache-workflow.log` ends with exit 1: the repository
test failed at video source evidence validation, and Quint production replay
and several mutation controls were unexecuted. The most recent implementation
changes also remain uncompiled and untested. All required verification groups
remain pending for this retry.

The evidence writer now requires each reported passing stage to include a
command line and a successful command exit, in addition to its passing stage
result and complete section. `tests/test_evidence.py` covers empty passing
sections, sections containing only a failed command, missing command or exit
lines, stale completion markers, timeouts with partial output, and commands
that cannot start. This is a bookkeeping guard; it does not establish that a
stage ran the correct checks or that its assertions are sound.

These changes have not been executed in this step. The separate verifier should
run `mise run build:port-raven` and `mise exec -- python -B
odin/markup_cache/check.py` with a fresh absolute `EMAKI_CACHE_EVIDENCE`
directory and preserve the complete logs and exit statuses. All current checks,
including the new regression tests, remain pending. The previous full gate
exited 1 in `.raven/markup-cache-workflow.log`: Quint production replay and
associated controls were unexecuted and the ThreadSanitizer control build
failed. Those gaps remain; synthetic providers do not establish engine parity.

# Earlier independent verification, 2026-12-16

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

## Current test-step addition (pending verification)

`probe_warm_hit_precedes_unrelated_flight_but_not_stale_epoch` exercises the
production lookup transition with a ready entry and an unrelated active flight.
It checks the hit's pin and release, then checks that an old epoch returns
`Cancelled` without acquiring a reference or disturbing the flight. This is a
direct transition test; the existing barrier-based warm-hit test is the
separate concurrent check.

No commands were executed in this file-only step. Run the independent verifier
with a fresh absolute `EMAKI_CACHE_EVIDENCE` directory: build Raven using
`mise run build:port-raven`, then run `mise exec -- python -B
odin/markup_cache/check.py`. Preserve the complete command log and final exit
status. The new test, the redeclaration repair, and all other checks on this
revision remain pending. The latest prior workflow log is
`.raven/markup-cache-workflow.log`, exit 1; its complete gate command log is
`markup-cache-h4povang/commands.log (removed scratch)`.
It reports missing Quint production replay and controls, compilation failures,
and a repository test failure at `verify:video-source`. No engine parity is
established by the synthetic providers.

## Latest test-step addition (unexecuted)

`tests/test_evidence.py` now exercises the real `run`-to-`write_evidence`
path with a mocked successful outer command whose output includes a nested
command and a failing nested status. It checks that the nested transcript is
quoted as output and does not become a gate-owned command. A second regression
checks that a clean baseline and a normal, expected nonzero mutation control
can produce complete evidence together. These are evidence-format tests, not
proof that the nested command or mutation detected the intended defect.

No executable checks ran in this step. The separate verifier should build Raven
and run `mise exec -- python -B odin/markup_cache/check.py` with a fresh
absolute `EMAKI_CACHE_EVIDENCE` directory, retaining the complete output and
final exit status. All checks on this revision are pending, including these
regressions. The latest complete prior log,
`.raven/markup-cache-workflow.log`, records exit 1; Quint production replay
and related mutation controls were unexecuted and `mise run test` failed at
`verify:video-source`. Its gate-owned command log is
`markup-cache-et5rixs1/commands.log (removed scratch)`.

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

* Allocation-failure sweeps of the transport-error dummy allocations and of the joined leader/follower copies are written at the end of this file (`fault_sweep_stale_unwind_dummy`, `fault_sweep_joined_copies`) but have not been executed; a deterministic per-caller victim assignment for the joined sweep is not claimed.
* A parked-copy test with allocator gates is now written (`parked_copy_does_not_block_unrelated_render`, final section below) but has not been executed.
* Direct spurious-wake observation is now written (`spurious_broadcasts_leave_joined_reader_pending_until_resolve`, final section below) but has not been executed.
* Cross-thread dependency cycles are now written (`cross_thread_cycle_is_broken_only_by_invalidation`, `same_thread_two_cache_cycle_is_recursive`, final section below) but have not been executed.
* Quint model, ITF replay of production transitions, `raven quint shrink` and the ITF controls are now written (see the final section below) but have not been executed in this file-only step.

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

## Latest test-step addition (unexecuted)

`flight_cancelled_before_preparation_keeps_borrowed_key` exercises both cancellation and closure before key preparation, with an attached follower. It checks that a candidate or failed allocation cannot replace the borrowed key or override the terminal failure, and that the follower receives that failure while the leader retains its flight reference. This is a direct transition test, not a synchronized scheduling or replay test. Compilation and execution are pending the separate verifier.

The latest supplied complete workflow log is `.raven/markup-cache-workflow.log`; its outer verification exited 1 and records the full command log at `markup-cache-hsbkrozm/commands.log` (removed scratch). Quint production replay, shrinking and replay-dependent mutation controls remain unexecuted; the repository gate reported the video-source evidence-path failure. This file-only step ran no executable checks, so no new log or passing result is claimed. Reproduce through `mise run build:port-raven` followed by `mise exec -- python -B odin/markup_cache/check.py` using the required inherited hashed scratch root and evidence directory.

## Test-step update: reader-pin crash regression and threaded fault sweeps (unexecuted)

The latest `.raven/markup-cache-workflow.log` ends with exit 1. Native debug
and speed tests (62), consumer, dependencies, Lean, oracle and markup gate
passed; TSan passed. The controls stage failed at the reader-pin mutant: the
runner aborted by signal 6 on the production assertion in `unpin`
(`[FATAL] ... runtime assertion: st.pins > 0`) before reporting the declared
detector, so the remaining controls never ran. The joined-retry mutant also
needed eight 20-second attachment timeouts. Quint production replay remained
UNEXECUTED, and `mise run test` failed at `verify:video-source`
(`FAIL: use evidence under .raven`), which is outside this package's scope.

`check.py` now decides detection with the pure predicate `clean_detection`:
a mutant counts only on a normal nonzero exit, no `[FATAL]` abort, exactly
one finished test, and the declared detector named in the runner's
failed-test summary; a crash or a full-suite run is not detection. The
controls stage still runs each detector in isolation through
`ODIN_TEST_NAMES` and now fails explicitly when that isolation did not hold.
`tests/test_evidence.py` adds
`test_clean_detection_requires_isolated_clean_failure`, which accepts a
clean isolated failure and rejects the logged `[FATAL]` output, signal
status, success status, a 62-test summary, a wrong detector and a missing
summary. This is gate bookkeeping only; whether the pinned Odin runner
honours `ODIN_TEST_NAMES` is decided by the next gate run, and a full-suite
summary will now fail the control with a named message instead of a crash.

Two threaded fault sweeps close the allocation gaps listed above.
`fault_sweep_stale_unwind_dummy` parks the leader, invalidates, arms the
allocator and releases the host, then fails every allocation ordinal of the
stale unwind (dummy Unsupported header plus nonempty fallback buffer),
requiring `Cancelled`, a zero owner, quiescence, no leaks and a successful
fresh call. `fault_sweep_joined_copies` parks the leader with an attached
follower, arms the allocator and releases the host; the single injected
failure reaches the leader copy, the follower copy or the flight, so it
requires each caller to see `None` or `Out_Of_Memory` with at least one
`Out_Of_Memory`, then quiescence, no leaks and a successful fresh call. The
victim is scheduling-dependent; the aggregate assertions are not. A
parked-copy test with allocator gates and direct observation of a spurious
wake remain unwritten, as do cross-thread recursion cycles.

No executable checks ran in this file-only step, and no production file was
changed. Reproduce with `mise exec -- python -B
odin/markup_cache/tests/test_evidence.py`, then `mise run build:port-raven`
and `mise exec -- python -B odin/markup_cache/check.py` with a fresh absolute
`EMAKI_CACHE_EVIDENCE` directory, preserving complete logs and final exit
statuses. All groups for this revision, including the two new sweeps and the
clean-detection regression, remain pending. Quint production replay, shrink
and the replay-dependent controls remain unimplemented, so the gate must
still fail until they exist and pass; synthetic providers do not establish
Typst or LaTeX engine parity.

## Quint production replay added (unexecuted)

`cache.qnt` models the production index transitions directly: register,
probe, prepare/hostret split, resolve, wake/deliver, release, invalidate,
close and destroy+init, with four actors, four keys (two bodies by two
generations), replay limits (2, 18, 27) and charges 0/9/18/19. Flight slot
ids mirror the production lowest-free-slot election so the adapter derives
them from actual elections. Twelve directed runs cover warm hit beside a
parked cold flight, count eviction with a pinned oldest, byte eviction,
oversized joins, stale publication, cancelled waiter, close/drain/reinit,
different-key retry, worker-failure caching, temporary retry, copy failure
and prepare failure. `tests/replay/replay_test.odin` is staged by
`check.py` into a byte-checked copy with only `cache_replay` present, reads
`CACHE_ITF` with `context.allocator`, replays through
`q.run_suite` (exactly one trace, exactly one passed test) and prints
consumed states. `check.py` stage `quint_replay` runs Raven quint check,
Quint typecheck, Rust-backend safe exploration, directed and 100x40 random
ITF generation (seed 194), replay in debug and speed, reachability
witnesses, the charge-corruption and unknown-op controls, the shrink
wrapper (green once, mismatch twice, shortest prefix), the Quint oversized
admission counterexample, and reader-pin/can-commit replay mutants. The
former UNEXECUTED controls are executed there; `UNEXECUTED_CONTROLS` is
gone. No shrunk regression ITF is checked in, because none can be produced
without executing shrink.

No executable checks ran in this step. Reproduce with `mise exec -- python
-B odin/markup_cache/tests/test_evidence.py`, then `mise run
build:port-raven` and `mise exec -- python -B odin/markup_cache/check.py`
with a fresh absolute `EMAKI_CACHE_EVIDENCE` directory. All groups remain
pending, including compilation of the staged replay fragment and the new
Odin fault sweeps. First-run risks are named honestly: Quint syntax in the
new actions, staged deps closure paths, random-trace length/diversity, and
model/adapter field agreement. The repository `verify:video-source`
failure is outside this package and remains unresolved. Synthetic
providers establish no Typst or LaTeX engine parity.

## Parked copy, spurious wake and recursion cycles (written, unexecuted)

`support_test.odin` gains an allocator gate: the first allocation of an
exact byte size parks without holding the allocator mutex, so unrelated
threads keep allocating through the same allocator.
`parked_copy_does_not_block_unrelated_render` primes an entry, parks a
warm-hit PNG copy (9 bytes) in the gate, then completes an invalidation and
an unrelated cold render on another key before opening the gate; the pinned
hit must still deliver its original marker with no extra host call and no
leaks. `spurious_broadcasts_leave_joined_reader_pending_until_resolve`
injects eight broadcasts, then parks the leader in its pre-resolve fallback
allocation (1 byte) and directly observes the flight still Pending with
both readers attached before opening the gate. Recursion coverage adds
`cross_thread_cycle_is_broken_only_by_invalidation` (a leader host waiting
on a spawned joiner of its own flight: state predicates prove the cycle
cannot complete, invalidation cancels both, and a fresh render succeeds;
this boundary is reported, not detected as Recursive) and
`same_thread_two_cache_cycle_is_recursive` (A-B-A on one thread is
Recursive at the innermost call while both outer renders succeed).

No executable checks ran in this step and no production file was changed.
Reproduce with `mise run build:port-raven` and `mise exec -- python -B
odin/markup_cache/check.py` with a fresh absolute `EMAKI_CACHE_EVIDENCE`
directory, preserving complete logs and final exit statuses; the three new
tests run under the package debug, speed and TSan suites. All results for
this revision remain pending. Synthetic providers establish no Typst or
LaTeX engine parity.

## Integrated typeset mapping

The tests in `odin/typeset/cache_test.odin` drive this cache with the real Typst provider. They check one launch for cold, warm and moved anchor renders, reuse of rejected results, no retention of a launch failure, a new launch after a generation change or invalidation, no admission after cancellation, a joined duplicate and results that outlive the document and cache. The joined duplicate in that file starts after a 250 ms delay. The tests in `odin/typeset/cache_flight_test.odin` add real page evidence. `count_limit_evicts_the_oldest_real_page_first` renders 33 distinct drawings and shows that only the oldest compiles again. `byte_budget_evicts_the_oldest_real_pages_first` measures three real outputs, one of them two pages, and uses `init_bounded` with their exact sum and with one byte less. The exact budget keeps all three. The smaller one drops only the oldest, in FIFO order although another entry was hit later. The production 16 MiB limit itself is exercised only by synthetic hosts. `negative_keys_are_separate_per_syntax` caches the same body as Typst math and LaTeX math in both orders, compares each cached answer with its direct render and counts launches per call. The three joined tests hold the leader until `joined_readers` reports the follower, then check a shared launch, a cached compiler rejection with a released active slot, and an uncached signal death of the real child that reaches the follower as Unsupported without a second launch. `odin/typeset/multiline_test.odin` renders a shape call split over lines to the same bytes as its single line form. `odin/typeset/png_format_test.odin` checks indexed color with tRNS, gray with alpha, color keys and 16 bit samples through `decode_image`. The pinned compiler is not shown to emit those formats. The Rust panic release case has no Odin equivalent. The older `review.md` records a rejection and no later verdict exists. The test `original_fixtures_render_identically_direct_cold_and_warm` compares direct, cold and warm renders of the absolute drawing, standalone Typst and standalone LaTeX fixtures by status, page count, dimensions, PNG bytes and fallback text, with a single launch per fixture.
