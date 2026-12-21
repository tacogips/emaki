# diagram_edit test status

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

## Round 2 status

R1 independently ran the round-1 suite (24/24). Round 2 added `style.odin` and `round2_test.odin`
(14 tests, listed in `implementation.md`) and fixed `result_reset` and `check.py`; **none of that
has been compiled or run** (shell refused `odin`/`mise`/`python3`). Run, from the repo root:

```
mise exec -- odin check odin/diagram_edit -no-entry-point -vet
mise exec -- odin test odin/diagram_edit -vet -out:.raven/diagram-edit-tests
mise exec -- python3 odin/diagram_edit/check.py
mise run test:diagram-edit
mise run parity:diagram-edit
```

## Round 1 status (historical): nothing was compiled or run by the author

In this test step the shell refused `odin`, `mise exec`, `python3` and compound commands
("requires approval"; no approval was given). Only Read, Write and Edit worked. So **no Odin,
Lean, Quint or replay result exists**, and no failing test or implementation was fixed. The
`implementation.md` author had the same limit. The package has never been compiled, so expect
first-compile fixes (see implementation.md).

## Added in this step

`boundary_test.odin` (unverified, written against the public API in `session.odin` and `ops.odin`):

| Test | Kind | Checks |
| --- | --- | --- |
| `move_counts_duplicate_ids_and_applies_each_occurrence` | differential | three occurrences add three offsets, `touched == 3`, one undo entry |
| `invalid_size_rejected_atomically_with_op_index` | boundary | w of 0, -1, NaN and ±inf gives InvalidGeometry at op_index 1, with the successful first add rolled back, generation and undo depth unchanged |
| `ids_are_unique_across_kinds_and_generation_reuses_gaps` | boundary | connector reusing an element ID gives DuplicateId, generated IDs skip taken `diagram-00000001` |
| `empty_batch_preserves_redo_and_failure_preserves_redo` | integration | empty batch and failed batch keep redo and generation, a successful batch clears redo |
| `history_transfers_do_not_allocate` | allocation | tracking allocator: undo, redo and clear allocate nothing, destroy leaves no live allocation |
| `detach_after_move_in_same_batch_uses_moved_geometry` | integration | detach in the same batch as a move lands on (110,45), the other end is untouched |

Existing coverage (reducer_test.odin, fault_test.odin) was reviewed, not re-run: Rust
fixtures, prefix ids, endpoint validation, styles, history, catalog replacement, projection,
a 2600-comparison oracle and fail-at-N allocation sweeps.

## Assumptions in the new tests

- `Free_Ep.pt` is indexable by 0 and 1, and `Session.undo_len`/`redo_len` are readable. Both are used by the existing tests.
- The expected port "r" position (110,45) assumes `vc` resolves to half the height for the 100x50 `rect`.
- The expected `touched` and error index values come from design.md, not from the implementation.

## Commands to run, from the repo root

```
odin test odin/diagram_edit -vet -out:.raven/diagram-edit-tests
.raven/raven lean prove odin/diagram_edit/Reducer.lean
.raven/raven quint check odin/diagram_edit/reducer.qnt
RAVEN_RUNNER=odin/diagram_edit/replay .raven/raven quint test odin/diagram_edit/reducer.qnt safe 100 60 12345
python odin/diagram_edit/check.py
```

A step passes only if its complete log under `.raven` ends with `exit status: 0`.

## Limitations

- No Rust-oracle comparison was run; the 2600 comparisons come from the in-package seeded oracle only, and only once it compiles.
- Lean proofs cover the abstract functions, not the native allocator or geometry.
- The coordinator owns `mise run test`.

## Lean oracle row mapping

`lean_oracle_test.odin` maps the two non-oracle tests of `crates/emaki-diagram-core/tests/lean_oracle.rs`. The first applies two adds and a failing third operation, expects `Invalid_Port` at index 2 on `to.port`, an unchanged document and empty stacks, then resolves `abcdef-o`, misses `abcde` and reports both candidates for `abcdef`. The second removes the ports, then the whole shape from the catalog, edits the unchanged shape, rejects a different missing shape with `Invalid_Shape` at index 0, detaches to the element centre and restores through undo and redo. `oracle_scenarios` in `reducer_test.odin` remains the 260 scenario family. Nothing in this section was run when it was written.
