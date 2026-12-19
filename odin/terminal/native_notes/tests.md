# Native terminal tests

## Verified by the coordinator

- `mise run verify:terminal-native` passed 98 Lean theorems, 14 named replays,
  100 generated replays and 1,000 random runs at depth 60.
- `mise run test:terminal-native` passed 28 process, 46 view and 17 app
  tests in both build modes, including 1× and 2× Metal readback.
- The opt-in process suite passed 30 tests. `mise run smoke:terminal-native`
  passed Japanese IME, Hop, resize, drag, wheel and a settled completion frame.
- See review-r3.md for remaining coverage gaps and non-blocking follow-ups.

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

## Added by the test step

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

## Round 2 checks

New tests: `view/retire_test.odin` (refused retirement, drain on settled GPU, entry and
label retention) and `app/host_r2_test.odin` (Vim prompt Return, Normal Return, refused
cut keeps the clipboard, NaN timestamp, cancelled refused start, close inside a callback).
The model variables changed (`cancelling`, `withdrawn`, `rej`, `rejects`, `retries`), so
stale `.itf.json` files must be regenerated by the `quint test` command before replay.

## Follow-up to native review round 3

- `only_outermost_text_return_resets_a_dirty_projection` starts at depth two.
  The inner return must leave the projection dirty. The outer return must
  resynchronize it exactly once.
- `ime_geometry_defers_projection_reset_during_screen_conversion` runs both
  Gekko geometry queries against a rendered terminal. The screen converters
  request a projection reset while the IME session is busy. The hook depth
  must return to zero before the pending reset can complete.
- `gpu_hop_badges_1x` and `gpu_hop_badges_2x` check the filled mode badge
  through pixel readback. They also inspect submitted sprites for the switch
  between the normal and active Hop hints and the restoration after cancel.
  The label cache alone retains both hints.

- `gpu_ansi_ink_1x` and `gpu_ansi_ink_2x` compare integrated foreground
  contrast for identical glyphs at a fixed horizontal origin. They also check
  the color distribution before and after ANSI inversion. In isolated copies
  the unmodified pair passed. Removing each of bold, dim, inverse and conceal
  separately failed the corresponding assertion at both scales.
