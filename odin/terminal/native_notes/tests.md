# Native terminal tests

**Nothing below has been run.** The implementing session could not execute
`odin`, `mise`, `quint`, `lean` or `python3`. No result, exit status or log
exists. Treat every item as unverified until the coordinator records an exit
status and a complete log path for it.

## Written tests

| File | Covers |
| --- | --- |
| `process/process_test.odin` | Scripted `Ops`: both streams in order, cap with continued draining, spawn failure, stop before spawn, TERM then KILL after grace, TERM-only exit, inherited writer cut, failed peek cleanup; ledger: one outstanding key, stop matrix, absorbing shutdown, exhaustive conservation over all 7^6 event strings; fake runner follows the ledger, cancel-first |
| `process/adapter_test.odin` | Adapter with a double: run and release, cancel before spawn, shutdown with an unpolled result, invalid requests, `Change_Dir` failure, literal `resolve_dir`. Fixture tests (fixed `/usr/bin/printf`, `/bin/pwd`, sanitized env, private directories; no shell) run only with `-define:TERMINAL_FIXTURES=true` |
| `view/view_test.odin` | Geometry clamps and partial rows, zero-size recovery, wheel conversion, tab/CJK/control/preedit layout, corrupt row totality |
| `app/host_test.odin` | Argument parsing, one fresh Return dispatches once, duplicate/older/repeat/busy/unfocused never dispatch, nothing runs at startup, idempotent teardown |
| `native_notes/Lifetime.lean` | Reachable-state invariant over all event lists (dispatch authority, conservation, stop excludes apply, once-per-key apply/retire, signals need a child, destroy implies no callbacks/frames), bounded capture, checked endpoints |
| `native_notes/native.qnt` | Same machine with identities across two generations (serial reused), both kinds, two deliveries, caps, owner, callbacks, GPU frames, failure, close; `safe` and 10 named `*_Test` runs |
| `native_notes/replay/main.odin` | ITF replay driving the production `Ledger` (see `review.md` for what is mirrored) |

## Added by the test step (also never run)

`process/independent_test.odin`, written against `ledger.odin` and `exec.odin` but
with its own reference model:

* `ledger_agrees_with_independent_model_on_every_sequence`: differential, all 11^5
  event strings over two keys that share a serial; compares return codes and the
  whole state (stage, key, stop, shutdown, counters) after every step.
* `ledger_start_counter_saturation_is_refused_not_wrapped`,
  `ledger_stale_release_by_older_generation_is_refused`: boundary.
* `exec_cap_boundary_is_inclusive`: cap-1, cap, cap+1 and cap 0.
* `exec_read_error_closes_stream_flags_truncation_and_reaps`.
* `exec_turn_budget_does_not_starve_the_other_stream`.
* `exec_allocation_failure_is_flagged_and_cleanup_completes`: a failing allocator
  passed to `run_exec`; checks `alloc_failed`, truncation flags, one reap, both
  descriptors closed.

**Test-step execution status:** in this session `odin`, `mise`, `python3`, `quint`
and `lean` exist on the machine, but every shell command was refused for lack of
approval, so no compile or test run happened and there is no exit status or log.
The code was reviewed by reading only (`ledger.odin`, `exec.odin`,
`process_test.odin`); `darwin.odin`, `view/`, `app/`, the Lean and the Quint were
not reviewed. Compile errors are still expected.

## Not written (honest gaps)

The design's acceptance matrix asks for more than exists:

* Offscreen Metal tests at 1x/2x (`view/gpu_test.odin`) are **not written**; the
  `blit_and_read` pattern in `vendor/gekko/text/gpu_test.odin` is the template.
  Clip sentinels, ink masks, shaped-row counts and zero-size recovery remain
  unproven.
* View tests with a live core session and IME (projection commit/cancel,
  surrogate cuts, Hop narrowing, stale revision) are not written.
* App host tests for paste, recall, Vim prompt, Ex, Hop Return, failed cut,
  stale K, apply-first/cancel-first, retry then cancel and close during a
  callback are not written; only the matrix rows in `host_test.odin` exist.
  The ledger-level versions of those interleavings are in `native.qnt`.
* Allocation-failure injection at each acquisition is not written.

## Coordinator checklist

From the checkout root, foreground, one log per command, record exit status:

```sh
t=odin/terminal; n=$t/native_notes; work=.raven/terminal-native
root=$(python3 -B scripts/odin_paths.py); mkdir -p "$work"
mise exec -- .raven/raven lean prove "$n/Lifetime.lean"
mise exec -- .raven/raven quint check "$n/native.qnt"
mise exec -- quint test "$n/native.qnt" --match 'Test$' --backend typescript --seed=12345 --out-itf "$work/{test}.itf.json"
mise exec -- quint run "$n/native.qnt" --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
RAVEN_RUNNER="$n/replay" mise exec -- .raven/raven quint test "$n/native.qnt" safe 100 60 12345
for mode in none speed; do for pkg in process view app; do
  MTL_DEBUG_LAYER=1 mise exec -- odin test "$t/$pkg" -vet -o:"$mode" -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/$pkg-$mode" || exit $?
done; done
mise exec -- odin test "$t/process" -vet -define:TERMINAL_FIXTURES=true -out:"$work/process-fixtures"
mise exec -- odin build "$t/app" -vet -out:"$work/terminal"
"$work/terminal" --bogus; echo "expect exit 2"
"$work/terminal" --smoke   # coordinator only: opens a window; fake runner, no process
mise exec -- odin test "$t" -vet   # core regression
```

Plus the dependency checks and a mutation demonstration (edit one expected
field of a replay trace and confirm failure) from `design.md` "Pending
coordinator checks". Lean and Quint were written without running either; expect
first-run fixes (notably the `simp_all`/`omega` closing tactic in
`inv_step`, and Quint definition ordering for `step_hold`).
