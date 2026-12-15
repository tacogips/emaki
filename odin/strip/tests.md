# odin/strip test report

## Verification

Run `mise run test:strip`. The coordinator verified 4,480 transitions per
build against the archived Rust reducer, 102 Lean theorems, four replay
tests, six named and 100 generated ITF traces, and 1,000 Quint samples
of up to 60 steps each. Native tests cover the additional left and right
close cases below. The original hand-written expectation incorrectly
emitted a second focus change after the swap had already moved focus.

## Test inventory

Existing, from the implement step:

| File | Covers |
| --- | --- |
| `strip_test.odin` | Lifecycle, command table for all three center modes, exact event sequences, empty and singleton, swap edges, i64 extremes, duplicates and OpenAdjacent, invalid input, last close with camera, donor redesign, expel while maximized, preset cycle, width, camera and prefix arithmetic, consumer sequences, overview, traversal |
| `alloc_test.odin` | Failure at every allocation ordinal, release after partial failure, retained results, zero allocator traffic for reads and non-growing commands, capacity overflow, `next_capacity` |
| `differential_test.odin` | Seeded random commands, including extreme integers, compared with the independent u128 model in `helpers_test.odin` |
| `replay/replay_test.odin`, `tests/*.itf.json` | A good ITF trace, plus a corrupted trace that must fail with a `st.cam` diff |

Added in this step, in `boundary_test.odin`:

- `test_boundary_ids_and_absolute_focus`
  - IDs 0 and u64 max are ordinary IDs.
  - Re-inserting either returns `Duplicate_Pane` with no events.
  - `FocusColumn(u64 max)` clamps to the last column.
  - Swap left and the left-edge no-op.
  - Closing to the right of focus preserves the index. Closing to the left changes the index and emits a focus event with the same pane.
  - The closed ID can be reused.
- `test_failed_apply_keeps_cursor_live`
  - A cursor survives an allocation failure and a rejected duplicate.
  - It expires after a successful apply.
- `test_scripted_session_against_model`
  - A 24-step script mixing stacks, consume and expel, overview, viewport changes (including 0 and u64 max), `SetCameraX(max)`, `OpenAdjacent` and closing every pane.
  - The script is checked against the model and `check_invariants` after each step.

## Commands to run

From the repository root, in the foreground. Keep each log under `.raven/strip-logs/`.

```sh
mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip --forbid vendor/gekko
mise exec -- odin test odin/strip -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-tests
mise exec -- odin test odin/strip/replay -vet -vet-packages:main -out:.raven/strip-replay-tests
mise exec -- .raven/raven lean prove odin/strip/proofs/Strip.lean
mise exec -- .raven/raven quint check odin/strip/strip.qnt
mise exec -- quint test odin/strip/strip.qnt --main strip --match 'Test$'
mise exec -- odin build odin/strip/replay -vet -vet-packages:main -out:.raven/strip-replay
RAVEN_RUNNER=odin/strip/replay mise exec -- .raven/raven quint test odin/strip/strip.qnt safe 100 60 12345
```

## Limitations

- The new tests' expected values were derived by hand from `design.md`. The model-based test relies on the model being correct.
- The model in `helpers_test.odin` was written by the same author as the implementation, from the same design. It restates the design with u128 arithmetic and no shared code, but a shared misreading of the design would pass. The coordinator's Rust comparison is the independent check.
- `test_scripted_session_against_model` asserts only the final empty state itself. All other expectations come from the model.
- Lean proofs cover the mathematical functions only. They do not show that the native code matches them.
