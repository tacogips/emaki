# Diagram presenter tests

## Status: NOT RUN

No test, proof or replay in this package has been executed. In this session every toolchain command (`mise exec -- odin ...`, `.raven/raven ...`) was refused with "This command requires approval". Only read-only shell commands such as `ls` ran. All checking so far is by hand against the sibling packages' real signatures. Nothing here is a passing result.

| Check | Status |
| --- | --- |
| `odin test` (native, fault injection, replay-independent) | not run |
| `odin check` of `replay` | not run |
| `raven lean prove Presenter.lean` | not run |
| `raven quint check presenter.qnt` | not run |
| `raven quint test ... safe` with the real replay | not run |
| Native Metal `view_prepare` case | not run; with no Metal device the test logs and returns, so it counts as unverified |

## Commands (repository root, foreground)

```sh
mise exec -- odin test odin/diagram_presenter -vet -out:.raven/diagram-presenter-tests
mise exec -- odin check odin/diagram_presenter/replay -vet
.raven/raven lean prove odin/diagram_presenter/Presenter.lean
.raven/raven quint check odin/diagram_presenter/presenter.qnt
RAVEN_RUNNER=odin/diagram_presenter/replay .raven/raven quint test odin/diagram_presenter/presenter.qnt safe 100 60 12345
```

Keep the logs under `.raven`, for example by appending `2>&1 | tee .raven/diagram-presenter-<step>.log`.

## Coverage in `presenter_test.odin`

- **Integration**: builtin shape load, JSONL, a real session, edit, undo, redo, SVG export and Metal `view_prepare`.
- **Differential and field fidelity**: each style field reaches the right view slot. The SVG shape styles carry the full default style. Label pairs with embedded NULs and arbitrary IDs stay distinct.
- **Boundary**: empty document and catalog, class de-duplication, the dash decoder (escapes, surrogates, non-ASCII, truncated input, trailing bytes), the revision ceiling and count overflow.
- **Cache**: exact reuse (no allocation), scene or family change (rows reused), session, generation and catalog change (rows rebuilt), and rejection of a stale catalog pairing even on a hit.
- **Allocation**: a one-shot failure sweep over every allocation of a build and of a descriptor change, with a leak check. After each failure the old state, key and revision are unchanged and the bundle is zeroed.

## Changes made in this review (by hand, unverified)

- `build_rows` used `or_return` on the enum `Status`. I am not sure Odin accepts an enum as the `or_return` error value, and the sibling packages only use it with `bool`. I replaced the seven calls with explicit `if st != .Ok` returns. The deferred cleanup still sees the status through the named result.
- I checked the other flagged compile risks against the sources and found no defect. A struct field named `catalog` alongside the imported package does not clash, because field names are not in file scope. The nested helper procs in `dash_preset_of` declare no shadowing names. `is_val(m: Maybe($T), want: T)` is a valid inference form.

## Known risks to check first when the toolchain runs

1. Compile errors anywhere, since the code has not seen the compiler.
2. Test assumptions about sibling behaviour: SVG output contains the escaped label text, the view rejects a NaN canvas size, and `view_item_count > 0`.
3. Lean: the `split`-based proofs assume `split` takes the outermost `if` first.
4. Without a Metal device the native case is skipped, so run it on a machine with one.

## Limitations

- The tests cannot show that `view_prepare` renders correctly. They show only that the assembled inputs are coherent and that each consumer accepts them.
- The Quint replay compares status, generation, key, revision and the published label and paint. It does not compare every row.
