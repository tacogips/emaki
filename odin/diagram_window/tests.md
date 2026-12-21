# diagram_window tests

The coordinator ran `mise run test:diagram-window` after adding the nested
resize and blur regression. All 123 native tests and 10 replay tests passed.
Raven audited 173 theorems and replayed 100 generated traces. With Metal API
validation enabled, `mise run smoke:diagram-window` verified four frames in
four attempts without an abandoned frame.

The regression first failed with one premature wake before the deferred
frame had returned to Gekko. It now requires zero early wakes, one timer
wake and no repeat wake. The Quint model covers the scheduling protocol.
The nested AppKit callback order is exercised by the native test.

No file outside `odin/diagram_window` was touched. No git write, network, dependency change, GUI
launch or `mise.toml` edit happened.

## Round 2

| File | New tests |
|---|---|
| `reentrancy_test.odin` | nested draw retains damage and wakes on unwind; nested draw without capacity keeps the damage for the tick; a request issued while a deferred draw unwinds stays retained for the timer; `host_draw` orchestration (no capacity, scale-only metrics sync, zero extent, closing skip, failed host) through the production `host_draw` with a stand-in view; smoke mode ignores native pointer, scroll and key input; nested resize coalesced and applied once; nested pointer, double click, keys, Space release, tool and shape changes, blur, save and title postponed; UTF-8-safe status truncation; epochs strictly increasing |
| `matrix_test.odin` | rotate handle drag and undo; adjust handle drag (hexagon) and undo; straight and orthogonal connector creation with the overlay draft; connector double-click label draft, overlay and committed label; Space-drag pan and release; wheel zoom keeps the cursor anchor |
| `lifecycle_test.odin` | `lc_busy_draw` (retain, coalesce, one wake, closed or failed retains nothing, suspended); non-retry cancel fails in the same transition |
| `boundary_test.odin` | the invariant table gains "drained while pinned" and "destroyed with an occupied slot" |
| `replay/replay_test.odin` | valid inputs for `busy` and the two-valued `edit`; actions reach the session through the controller (`host_key`) and the presenter (`compose_prepare`); busy draw then tick |

`host_draw` is exercised headless by attaching a stand-in `.View` flag and non-nil frame pointers that
are never dereferenced: each path in the tests returns before any Metal call. The encode path itself is
covered by `gpu_test` (offscreen readback) and, natively, by the coordinator's smoke run.

## First-round files

| File | Kind | What it checks |
|---|---|---|
| `differential_test.odin` | differential | An independent second implementation of the lifecycle (`Ref`) against `lifecycle.odin`, and the real hooks against a plain history model |
| `boundary_test.odin` | boundary | Exact limits of translation, lifecycle counters and indices, the invariant checker itself, host edge handling |
| `alloc_test.odin` | allocation | Ownership, leak freedom, fault injection over `host_open_document`, steady-state growth, allocation-free pure procedures |
| `integration_test.odin` | integration | `run_app` statuses, edit → save → reopen with a second writer, presenter/session coherence, smoke verdict machine, title feedback |

The existing `lifecycle_test`, `translate_test`, `host_test`, `file_test`, `gpu_test` and `fake_test`
were unchanged in round one (`lifecycle_test` gained tests in round 2). New helper names avoid theirs (`probe`, `near`, `ptr`, `press`, `fresh`, `draw_frame`
and so on are reused, not redefined). New package-level names: `Ref*`, `ref_*`, `Diff_Counts`,
`xorshift`, `f_inf`, `f_nan`, `Fail_Nth`, `fail_nth_proc`, `workout`, `Assembled`, `assemble_probe`,
`smoke_meta`, `smoke_host`, `title_of`.

## Differential

* `lifecycle_matches_independent_reference_model`: 1200 walks of 90 steps (seed constant unrelated to the
  12345 used by `lifecycle_test` and the replay). `Ref` was written from `design.md` invariants 2 to 5,
  with a different encoding (integer slot stages, obligations counted by event, occupancy derived).
  After every operation the test compares every observable field (phase, authority, generation,
  descriptor, demand, ack, prepared stamp, slot occupancy, stage, incarnation, sequence, serial,
  obligation, counters, flags, baseline, save state) and every return value. It also checks that
  incarnations are fresh and consecutive across a run, conserves `created = released + live` from the
  reference's own event counts, and runs `lc_invariants`. Inputs come from reference state. Non-vacuity
  assertions require every draw decision, completion result and save authorization, abandoned
  attempts, wakes, a pinned timeout, teardown with reopen and refused encodes.
* `counters_at_the_limit_match_the_reference`: demand, descriptor revision and incarnation counter placed
  at max−2, max−1 and max, driven by a fixed script, against the reference.
* `violations_match_the_reference`: unauthorized and regressing generation changes.
* `hooks_match_a_linear_history_model`: 480 random drags, undos and redos through the real pointer and
  key hooks. A list of positions with a cursor is the oracle for the element position, `clean`
  (clean iff position 40), the canonical-serialization comparison, generation monotonicity, history
  flags, lifecycle invariants and single authority.

Limit: `Ref` is independent code but not an independent derivation of the semantics. Both come from the
same contract, so a contract misreading shared by both would not be caught. The generation advancing on
undo and redo, and a no-op undo not advancing it, are model assumptions (see Assumptions).

## Boundary

* Scroll: coordinate limit inclusive at `MAX_COORD`, delta limit exact at 25000 lines and at 1e6 precise,
  every non-finite field, overflow after scaling, zoom selection by every modifier combination, sign and
  position pass-through.
* Predicates: `point_ok`, half-open `canvas_contains`, `metrics_ok` for each field at 0, −1, NaN, ±inf and
  tiny positive values, `text_printable` table at every range edge (C0, DEL, C1, U+00A0, U+F6FF/F700/F8FF/F900,
  U+FFFD, U+10FFFF, overlong, truncated, surrogate, invalid tail).
* Key plans: flag changes, orphan releases, Space with each modifier and repeat, once-per-press save,
  Command+unmodified-tool keys, Option, Shift-only Z, the mutating flag on exactly the editing keys,
  every draft key edge (Command+Return, Command+Backspace, keypad Enter, function modifier, empty
  characters, private-use characters).
* Lifecycle: out-of-range and wrong-state slot indices change nothing (whole-struct equality),
  inclusive reconcile boundary at `seq == submitted`, reconcile outside Live, counters failing instead of
  wrapping (incarnation, descriptor, demand, baseline saturation, epoch max), sequence 0 and `max(u32)`,
  suspended wake, out-of-order phase transitions.
* `invariant_checker_rejects_each_broken_state`: 18 hand-broken states, each must be rejected with its own
  message, so a rule silently dropped from `lc_invariants` fails a test.
* Host: release exactly on the far canvas edge cancels, just inside commits; coordinates at and beyond
  `MAX_COORD`; five kinds of invalid metrics suspend input and drawing without reaching the controller;
  double and triple click swallow exactly one press; lost release closes the old gesture first; hooks
  before the first resize are inert; undo and redo past the ends.

## Allocation

All use a tracking allocator over the test allocator, installed as `context.allocator` before the host is
made so `Host.allocator` is tracked.

* `workout_leaves_no_allocation_behind`: 12 hosts (every fourth read-only) run a workout over every hook
  (drags, marquee, flips, label drafts with multibyte text, insert, both connector tools, delete, scroll,
  zoom, scale-only resize, focus), then destroy; zero live allocations and no bad frees each round.
* `destroy_is_idempotent_and_safe_on_a_never_opened_host`.
* `failed_opens_leave_nothing_whatever_allocation_fails`: fault injection. The Host is allocated first,
  then `Host.allocator` is replaced by a wrapper that fails the Nth allocation; N sweeps 0 to 600 one by
  one and then geometrically until the open succeeds. Each failed open must leave a non-live lifecycle,
  must have actually seen an allocation failure and must leave zero live allocations after destroy. At
  least 20 failures and one success are required. This is the "inject partial init failures" evidence.
* `repeated_edit_undo_redo_does_not_grow_memory`: 30 warm-up cycles, then 400 cycles may grow live bytes
  by at most 8 KiB and live allocations by at most 8.
* `rejected_and_ignored_events_retain_nothing`: read-only host, 500 bursts of refused or ignored events
  (orphans, NaN, huge coordinates, refused edits, unknown keys, nested dispatch) retain at most 512 bytes.
* `pure_procedures_allocate_nothing`: 4000 random key, scroll, text and metrics calls and 3000 lifecycle
  operations with the tracker as both `allocator` and `temp_allocator`; `total_allocation_count` must be 0.
* `save_paths_leave_no_allocation_behind`: verified save plus undo and second save, conflict, uncertain
  replacement, close with unsaved edits; zero live allocations after each.

## Integration

* `invalid_command_lines_exit_2_before_any_work`: 13 invalid forms; each is checked to be refused by
  `parse_cli` first (a form that parsed would open a window, so it is skipped rather than run), then
  `run_app` must return 2 and leave no allocation.
* `unopenable_documents_exit_1_without_a_window_or_leaks`: missing file, a flag-like name after `--`,
  directory, malformed JSONL (with and without `--read-only`), invalid UTF-8, symlink; each `run_app`
  returns 1, leaves zero live allocations, and the fixture directory and the good file are unchanged.
  Every case fails before `window.run`.
* `saved_documents_reopen_identically_and_a_second_writer_conflicts`: save, reopen (same document and
  canonical text, fresh epochs, empty history), a second writer saves, the first writer's later save is a
  conflict that keeps its edits, baseline and the winner's bytes, no temp file remains, a third open sees
  the winner.
* `presenter_follows_the_single_session_through_edits` and `refused_edits_never_move_the_presenter_key`:
  real `frame_build` + `presenter_assemble` (no GPU) after each change: frame key equals the live
  (epoch, generation, catalog epoch), snapshot generation equals the session's, metadata is reused when only
  the camera changes or when read-only refuses edits, and rebuilt with a new revision after edit, undo and redo.
* `smoke_sequence_matches_the_documented_positions_and_history`, `smoke_rejects_wrong_evidence`,
  `smoke_draw_budget_and_progress_are_bounded`: the smoke state machine against positions 40, 160, 40, 160
  and the history flags of `design.md`, written as literals rather than read from `smoke.odin`; seven kinds
  of wrong evidence fail the run; a frame older than the awaited generation is ignored; the 33rd draw
  attempt, an expired watchdog and an unfinished run fail; the verdict needs reason `Requested`, no file
  operation and three pointer events.
* `title_reports_tool_shape_modified_read_only_and_status`: `build_title` for tool, shape, modified bullet,
  `[read-only]`, the read-only refusal text and a conflict status.

## Not covered

* No test reaches `window.run`, the AppKit timer, `host_init`, or the encode path of `host_draw` on a real
  window (the headless `host_draw` tests stop before Metal). Native smoke is the coordinator's step. `smoke_advance` in the `Initial` phase needs a window and is not driven here;
  the move is made through the same hooks instead.
* The fault injection fails only `host_open_document`. Allocation failure inside hooks, `host_draw` and
  `file_save` is not injected.
* Metal readback is covered only by the existing `gpu_test`. No new GPU test was added.
* Allocation-free claims are for the pure procedures only. Hooks allocate transiently (outcomes, frames);
  the tests show they release them, not that they avoid them.
* `update_title` only records `title_dirty` while busy and is a no-op headless otherwise, so UTF-8-safe
  title truncation in the AppKit setter is untested (status truncation is tested).
* A genuinely reentrant AppKit display (a synchronous draw driven by `setTitle:`) cannot be produced
  headless: it is simulated by holding `busy` and delivering the callback.
* Counter exhaustion at `u64` limits is reached by setting fields directly, not by running 2^64 steps.
* The tracking tests assume the libraries keep no process-global allocation made through the caller's
  allocator.

## Historical test assumptions

These are guesses about code I read but could not run. If a test fails, check these before suspecting the
production code.

1. Compile errors anywhere. Nothing was type-checked, and `-vet` is strict (shadowing, unused names).
   Highest risk in `alloc_test.odin` (`mem` tracking fields, the allocator wrapper, `n += 1 if ... else ...`)
   and `integration_test.odin` (anonymous struct arrays of procedures, `window.Result` literals).
2. The session generation starts at 1, advances on every committed edit, undo and redo, and a no-op undo or
   redo leaves it unchanged. `smoke_begin` and `lc_open` already assume the first; the history model and
   `a4 > a3` assume the rest.
3. Drag semantics: a press at an element's center and a drag of 30 to 120 points moves it by exactly the
   pointer delta with no snapping, and a release just inside the canvas commits at that sample
   (`349.5`). A move under the controller's drag threshold would break `hooks_match_a_linear_history_model`
   (deltas are 30 or more).
4. A double click on empty canvas changes no document; a release outside is `Pointer_Exit`.
5. `Bundle.reused` is true exactly when the key and descriptor are unchanged, and `Bundle.revision` changes
   when the key changes.
6. `host_open_document` unwinds every acquisition on injected allocation failure. A leak here would be a
   real finding in `catalog.load_builtin` or in the host's own error paths, not a test fault. A crash
   instead of a failure return would mean some allocation result is unchecked.
7. `File_Save` conflict detail text is non-empty (the title test requires a status).
8. Race: `fixture_make` names directories by process id, so tests in one process share a name only
   when they reuse a prefix. The new tests use unique prefixes (`runapp`, `pipeline`, `title`, `allocsave`).

## Verification commands

Run from the repository root in the foreground. Each has no exit status yet.

| Command | Log |
|---|---|
| `mise exec -- odin check odin/diagram_window -no-entry-point -vet` | `.raven/diagram-window-check.log` |
| `mise exec -- odin test odin/diagram_window -vet -out:.raven/diagram-window-tests` | `.raven/diagram-window-tests.log` |
| `mise exec -- odin test odin/diagram_window -vet -out:.raven/diagram-window-tests -define:ODIN_TEST_NAMES=emaki_diagram_window.lifecycle_matches_independent_reference_model,emaki_diagram_window.hooks_match_a_linear_history_model,emaki_diagram_window.invariant_checker_rejects_each_broken_state` | `.raven/diagram-window-tests-differential.log` |
| `mise exec -- odin test odin/diagram_window -vet -out:.raven/diagram-window-tests -define:ODIN_TEST_NAMES=emaki_diagram_window.failed_opens_leave_nothing_whatever_allocation_fails` | `.raven/diagram-window-tests-inject.log` |

The focused runs are for triage after the full `odin test` run; the full run covers all of them. The full
command needs a Metal device for `gpu_test`; a missing device must fail. Record the exit status and keep the
complete log. An incomplete log or a skipped GPU test is not a pass. The remaining commands (Lean, Quint,
replay, smoke, `mise run test`) are listed in `implementation.md` and are unchanged by this step.

`actions_test.odin` drives the native action menu and the `Reloaded_Hook` notification on headless hosts. It covers tool and shape routing by stable key, both connector routings, flips, undo, redo and the camera factors, read-only hiding, stale menus after reload and teardown, nested refusal, hook order, epoch and count, the negative gates and strict open diagnostics over private synthetic files. The coordinator runs it with `test:diagram-window`.
