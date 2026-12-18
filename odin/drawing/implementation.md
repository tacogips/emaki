# Drawing canvas implementation record

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

Package `drawing`, Odin dev-2026-12, 64-bit macOS. Port of
`crates/emaki-core/src/canvas.rs` and `proofs/Emaki/Canvas.lean` at commit
`6937479`. Contract: [design.md](design.md). This file records what was built
and what has and has not been verified.

## Status

**No check was run.** In this turn the shell refused every `odin`, `mise`,
`quint`, `lean` and `.raven/raven` invocation as requiring approval, so nothing
below has been compiled, proved or executed. The code was desk-checked only.
Treat every item under "Unverified" as open. Exact commands are listed at the
end for the coordinator.

Files in `odin/drawing` were also modified on disk by something other than this
turn's edits while it ran (`drawing_test.odin`, `drawing.qnt`,
`proofs/Canvas.lean`). They were re-read and kept as found; the test fixes made
there match what this turn intended.

## Files

| File | Content |
| --- | --- |
| `drawing.odin` | The whole production package. Frozen API of design.md, imports only `base:runtime`, `core:math`, `core:slice`, `core:unicode/utf8` |
| `drawing_test.odin` | Core tests (see below) |
| `proofs/Canvas.lean` | Baseline model unchanged, plus new theorems |
| `drawing.qnt` | Quint model: `init`, `step`, `safe`, five `_run` tests |
| `replay/main.odin` | ITF replay driver over `vendor/raven/quint-odin` |

No other path was written. `mise.toml`, `odin/rich`, the CLI, dependencies and
host files are untouched; no task is registered.

## Storage and algorithms

* **Owner.** `Canvas_Doc` holds the public fields of the design plus a private
  `store`: allocator, list buffer (`items`, `count`), edit buffer (`edits`,
  `edit_count`, `cursor`), `next_id`, `ready`. Buffers keep `len` as capacity.
* **History.** One edit sequence and a cursor instead of snapshots. `Add`
  remembers its index, `Delete` the index and the removed shape, `Clear` swaps
  the whole list buffer with the entry. Payloads move between list and entry
  and are never cloned. Undo and redo are `list_insert`, `list_remove` or a
  buffer swap and cannot allocate. List capacity never shrinks and a swap
  reinstalls the exact buffer it took, which is why the reverse insert always
  fits (`list_insert` asserts it).
* **Edit protocol.** Check ID exhaustion, validate values, then stage: clone
  the kind, stage a larger list buffer if full, stage a larger edit buffer if
  full. Any failure frees only what was staged. Commit is infallible: install
  staged buffers (copying headers, freeing the old buffer), prune the redo
  suffix, apply the edit, bump the counters. Delete and clear stage only the
  edit buffer.
* **Prune.** Frees owned payloads of entries at or after the cursor: the held
  shape of an unapplied `Add` or an applied `Delete`, and both the shapes and
  the buffer of a `Clear`.
* **Restore.** IDs are checked first with a sorted `(id, index)` temporary
  (`check_ids`); the first repeated occurrence in input order is the least
  second index over all groups. Duplicates win over exhaustion (`[M, 3, 3]`
  reports 3). Then title UTF-8, camera, each shape; then title, list buffer and
  every shape are cloned and only on full success is the owner filled in.
  Absent fills are stored zeroed.
* **Numbers.** `finite(x)` is `abs(x) <= F32_MAX`. Boxes, containment, camera
  projections and `set_zoom` follow the policy of design.md.

## Decisions beyond design.md

* Validation order in `add_shape`: exhaustion, kind (nil, nonfinite, then UTF-8
  of a label), fill, active color, stroke width. Restore validates title, then
  camera, then shapes in input order, each kind before its colors and width.
* Misuse is a programmer error, not a status: `ensure` stops on `canvas_init`
  or `canvas_restore` into a live owner and on edits to an owner that was
  never initialized. A zeroed owner is fine for destroy and the read-only
  queries.
* `undo` and `redo` are ordinary procedures (not `contextless`) because they
  carry `assert`. `shapes`, `hit_test`, `next_shape_id`, `history_depths`,
  geometry and camera procedures are `contextless`.
* `clear` shadows the builtin inside the package. Package code does not use the
  builtin; tests use `clear_dynamic_array`. Callers write `drawing.clear`.
* The stored zero-length payloads are nil slices and empty strings; they own no
  allocation.

## Tests (`drawing_test.odin`)

Transcribed Rust tests (`canvas_restore_ids`, `hit_test_excludes_outside_bbox`,
`canvas_add_hit_test_and_undo_redo`); restore ID cases including multiple
duplicate groups, ID zero, `M`, `M-1`, `M-2` and the issue-then-fail path across
undo; init defaults; box rules for every variant, inverted and zero text, padding
and overflow; hit order and skips; history semantics (middle delete, clear,
unwind and replay, stale and matching selection, no-ops keeping redo, metadata
surviving traversal, branching); camera clamp, zero and negative zoom,
nonfinite and overflowing intermediates; add and restore rejection of every
nonfinite field, nil kind and bad UTF-8 with exact state preservation; verbatim
restore of widths, colors, IDs above 2^53, NUL and non-ASCII text; deep
ownership with poisoned sources, adds from the document's own live view and
aliased restore inputs; the replacement handshake; failure injection that fails
the n-th allocation for init, restore, add (growth, clone, prune), delete and
clear, checking pointers and contents unchanged, with the test runner's tracking
allocator catching leaks; undo and redo with every allocation failing; and a
4000-step randomized differential run against a snapshot-stack reference that
mirrors the Rust implementation.

Native u64 limits are exercised there, not in Quint.

## Proofs (`proofs/Canvas.lean`)

Baseline definitions and theorems are kept verbatim. Added: unit-zoom
projections, `hitTest_eq`, `hitTest_last` (last containing shape wins),
`clear` with no-op and round-trip laws, `deleteChecked` (membership guard at
the runtime boundary) with no-op and round-trip laws, empty-stack no-ops,
undo/redo exactness, and `Reachable.inv`: distinct IDs below the counter in the
list and in every undo and redo snapshot for all reachable documents, from
which `next_fresh` follows. No `sorry`, no axioms. The file comment records
that the baseline's natural text dimensions and its width predicate are not
restore guarantees. Floating point, allocation and Rust correspondence are
test territory.

## Quint model and replay

`drawing.qnt` records op, every input, result, the full state with ordered
snapshot stacks, probes and pre-state witnesses in each row. Shape kinds come
from a nine-entry hand-written catalog. `restore_run`, `bounds_run`,
`overlap_run`, `history_run` and `camera_run` map to the acceptance matrix
rows. `restore_a` uses the real `2^64 - 1`. `restore` is only reachable from
the named runs, `step` never restores.

`replay/main.odin` decodes inputs only, applies them with the production API
(restore builds a fresh owner and replaces the old one only on success), and
compares status, result, ordered shapes, next ID, selection, metadata, camera,
depths, hit, projections and the pre-state witnesses. Stack contents come from a
second owner that replays the input prefix and walks undo and redo. Zoom `0.2`
is the only inexact projection and is compared by tolerance.

## Unverified

Everything: compilation of the three Odin files under `-vet`, test results in
debug and speed, the Lean file, `quint typecheck`/`check`/`test`, trace
generation and replay. Likeliest trouble spots to look at first if a check
fails:

1. Lean: `Distinct.append_fresh`, `good_filter` and the `show` unfoldings in
   `IdDoc.*_inv` (written without a Lean run).
2. Quint: `foldl` over records with `if/else if`, record spread in actions and
   the `if ... (and {...}) else (and {...})` invariants.
3. Odin: the package-level `clear`, `slice.sort_by` with a literal, the
   `#partial switch` in `apply_action` and the nested `check` in
   `restore_rejects_invalid_values`.

## Commands for the coordinator

From the repository root, each run to completion with its log kept under
`.raven`:

```sh
.raven/raven lean prove odin/drawing/proofs/Canvas.lean
.raven/raven quint check odin/drawing/drawing.qnt
traces=$(mktemp -d .raven/drawing.XXXXXXXX)
quint test odin/drawing/drawing.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
odin test odin/drawing -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-debug
odin test odin/drawing -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-speed
odin build odin/drawing/replay -debug -vet -out:.raven/drawing-replay-debug
.raven/drawing-replay-debug "$traces"/*_run.itf.json
odin build odin/drawing/replay -o:speed -vet -out:.raven/drawing-replay-speed
.raven/drawing-replay-speed "$traces"/*_run.itf.json
RAVEN_RUNNER=odin/drawing/replay .raven/raven quint test odin/drawing/drawing.qnt safe 100 60 12345
```

Task registration in `mise.toml` is left to the coordinator.
