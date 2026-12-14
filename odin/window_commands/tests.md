# Tests: JSON commands on a live diagram window

Covers `odin/window_commands` against [design.md](design.md). Test step of window-commands-session-48.

## Round 2 additions (not yet compiled or run)

`acceptance_test.odin` adds: `test_unwind_flushes_coalesced_host_work`,
`test_demand_exhaustion_after_publication`, `test_label_draft_is_preserved_then_cancelled`,
`test_read_only_with_populated_history_and_decoys`, `test_export_during_preview_is_committed_only`,
`test_stale_token_cannot_finish_a_fresh_gesture`, `test_suspended_and_deferred_damage_is_retained`,
`test_reply_line_tolerates_nil`. `test_parse_args` gains trailing-operand cases and the
escaped-key test uses real `\u` escapes. Replay build command: add `-vet-packages:main`
(`mise exec -- odin build odin/window_commands/replay -vet -vet-packages:main -out:.raven/window-commands-replay`).
A camera-only change adds `demand + 1` and `dsc + 1` (the older note below saying otherwise was wrong).
The 38 round-1 tests passed independently before round 2; round 2 has no run yet. Expect first-run
fixes in the new tests (label-draft opening, SVG/JSONL formats, the stale-token status).

## Round 1 verification status (historical)

**Nothing had been compiled, run or proved in the round-1 test step.**

In this step the shell refused every `odin`, `mise exec` and `.raven/raven` call with "requires approval", including the first one, `mise exec -- odin check odin/window_commands -no-entry-point -vet`. I did not try to work around that. No log was written under `.raven/` by this step, and no test result below is a pass.

What I did instead:

* Read design.md, implementation.md, `dispatch.odin`, `render.odin`, `driver.odin` and all of `dispatch_test.odin`.
* Checked by reading that the host, controller and bridge identifiers `dispatch.odin` uses exist with the signatures it assumes: `win.fail`, `host_after`, `probe_of`, `host_single_authority`, `host_accepting`, `input.controller_sync`, `controller_set_camera`, `check_binding`, `outcome_destroy`, `cmd.decode_command`, `execute_json_borrowed`, `decoded_destroy`, `json_result_destroy`, and the full `cmd.Status` enum used by the exhaustive switches. This is not a compile.
* Added `independent_test.odin` (below), and corrected two wrong assumptions in it against the bridge source (see "Findings").

Expect compile errors or wrong expectations on the first real run, in both the implementation and these tests.

## Added tests (`independent_test.odin`)

They are written from design.md and the bridge source, not from the implementation, and reuse the helpers of `dispatch_test.odin`.

| Kind | Test | What it checks |
| --- | --- | --- |
| Differential | `test_differential_json_move_equals_native_drag` | A +20 JSON move and a native drag 90 to 110 give the same x, generation, stack depths, clean flag and the same export bytes. |
| Differential | `test_differential_dispatch_equals_bare_bridge_for_reads` | For all five read and export commands (plus a missing element), dispatch returns the same bytes, or the same error code, as `cmd.execute_json_borrowed` called directly on a twin host. |
| Differential | `test_differential_history_native_vs_json` | Eight undo and redo steps, including unavailable ones, leave a native-key host and a JSON host in identical state after every step. |
| Boundary | `test_boundary_bad_allocators_and_reply_reuse` | Zero result or scratch allocator is `Bad_Allocator` with no state change. A zero reply is `Rejected`. A destroyed reply is reusable and destroy is idempotent, also on nil. |
| Boundary | `test_boundary_hostile_request_text` | 5000-deep nesting, NUL byte, BOM, trailing second object, `null` or array or wrongly cased `cmd`, a 1 MiB id, all inert. Escaped member names (`cmd`, `export_jsonl` then `undo`) decode to the same kind used for policy in read-only mode. |
| Boundary | `test_boundary_unavailable_history_and_empty_batches` | Undo and redo with nothing to transfer succeed with `changed:false`, do not publish and change no host state. A zero-touch move still publishes once. |
| Boundary | `test_boundary_reply_generations_and_flags` | `published`, `camera_changed`, `gen_before` and `gen_after` for write, read, camera change and an unchanged camera (no state change). |
| Allocation | `test_allocation_result_allocator_is_balanced` | Tracking allocators as result and scratch, editable and read-only, on success, bridge failure, decode failure and denial. No bad free on either, and no result block left after `reply_destroy`. |
| Allocation | `test_allocation_scratch_is_not_retained` | The scratch tracker is torn down before the reply is rendered, so a reply that points into scratch would misread. Unfreed scratch blocks are reported by `ODIN_TEST_FAIL_ON_BAD_MEMORY` as leaks. |
| Allocation | `test_allocation_scratch_failure_sweep` | Fails the scratch allocator at every call number for move, undo and export. Each failure leaves the host exactly as before, retry succeeds, and each command eventually succeeds within the bound. (The existing sweep fails the host allocator.) |
| Integration | `test_integration_mixed_session_keeps_host_invariants` | Native move, JSON move, native undo, JSON redo, camera, fit, two JSON undos: clean returns, baseline is 1, `io_calls` is 0, identity of session and catalog is stable, `lc_invariants` hold. |
| Integration | `test_integration_display_demand_accounting` | Reads add no demand or display request. One publication adds one demand step. A camera-only change adds one demand step and one `dsc`. |
| Integration | `test_integration_camera_during_drag_then_release` | A camera command during a drag cancels it without a commit. The stale release changes nothing. |
| Integration | `test_integration_closed_host_has_no_allowed_column` | A closed host rejects all eleven commands with `Not_Live`, editable and read-only. |

## Findings from reading (not from running)

* Undo or redo with an empty stack is a **successful** `changed:false` reply, not a failure (`diagram_command/execute.odin`, `prepare_history`). The first draft of the new test expected a command error. It is corrected. design.md's "deny unavailable history" means no publication, which holds.
* `fit_to_content` requires `viewportW` and `viewportH`. The first draft omitted them. It is corrected.
* No defect found in `dispatch.odin` by inspection.

## Still not covered

These need hooks the package does not expose, or a process-level run:

* A forced canonical comparison failure after commit, and forced demand exhaustion (`Fault.Lifecycle_Failed`).
* Label drafts, and read-only native gestures.
* Export SVG bytes against an independent fixture. SVG is only compared with the bare bridge.
* A process-level CLI run: mixed valid, invalid, CRLF and unterminated lines, exit codes, broken output, unchanged file bytes.
* Positive public-path (`execute`) coverage under the test harness if it runs tests on worker threads. `run_json` uses the package seam there, and only `test_off_main_rejected` tests the real gate.
* The Lean proofs, the Quint model and the replay were not touched or checked by this step.

## Commands to run

From the repository root, in the foreground. Keep each log under `.raven/` and record its exit status. The coordinator runs `mise run test` and native smoke.

| Command | Log |
| --- | --- |
| `mise exec -- odin check odin/window_commands -no-entry-point -vet` | .raven/window-commands-check.log |
| `mise exec -- odin test odin/window_commands -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/window-commands-tests` | .raven/window-commands-tests.log |
| `mise exec -- odin build odin/window_commands/cli -vet -out:.raven/window-commands` | .raven/window-commands-cli.log |
| `.raven/raven lean prove odin/window_commands/Commands.lean` | .raven/window-commands-lean.log |
| `.raven/raven quint check odin/window_commands/commands.qnt` | .raven/window-commands-quint.log |
| `mise exec -- quint test odin/window_commands/commands.qnt --main commands --match '_run$'` | .raven/window-commands-witness.log |
| `mise exec -- odin build odin/window_commands/replay -vet -out:.raven/window-commands-replay` | .raven/window-commands-build-replay.log |
| `RAVEN_RUNNER=odin/window_commands/replay .raven/raven quint test odin/window_commands/commands.qnt safe 100 60 12345` | .raven/window-commands-replay.log |

Run the first two before anything else: the tests have never been compiled. Focus on one test while fixing with `-define:ODIN_TEST_NAMES=emaki_window_commands.<test_name>`. The `RAVEN_RUNNER` value is a directory in the task text but Raven may need the built binary; confirm that before the last row.
