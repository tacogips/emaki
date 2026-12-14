# diagram_input implementation notes

Package `emaki_diagram_input` is a headless diagram canvas input controller,
ported from `diagram_canvas/input.rs` and its five interaction tests. The
native event adapter is not part of this package: callers translate platform
events into the typed `Event` union.

## Verification status (read first)

Evidence comes from two sources. Do not read more into either than it says.

**Round 1 review (independent, foreground, complete logs under `.raven/`,
`diagram-input-review-*.log`)**: `odin check -vet` exit 0, 19/19 native tests
passed with memory tracking, `input.qnt` typechecks, the replay runner builds.
`Input.lean` failed to compile and the 100x60 replay diverged at trace 19
step 42.

**Coordinator after round 1** (reported to this session, not re-run here):
Lean compilation fixed, flipped-label replay fixed
(`tests/regression/diagram-input-flipped-label.itf.json`, `item_world` hits
the upper interior), `mise run test:diagram-input` added and passing. Those
fixes are preserved.

**Coordinator after round 2** (reported to this session, not re-run here):
`Snap.drag_adj` type repaired, insert coverage expanded to repeated clicks,
undo, branch and redo. `mise run test:diagram-input` passed **47 native
tests and 100 replays** plus the flipped-label regression
(`.raven/input-coord-r2b.log`, ends `Replayed 100 traces ... leaks=0
bad_frees=0`, `Finished in 26.44s`). Preserved unchanged.

**Round 3 (this change): written but not compiled and not run.** In the
round 3 session `odin`, `mise` and `.raven/raven` invocations were refused
("This command requires approval"); only read-only commands ran, so there is
no round 3 log and no exit status. Round 3 touched test code only
(`input_atomic_test.odin`, new `input_round3_test.odin`, the `rig_init`
fixture helper in `input_test.odin`) and the documents; no source,
`Input.lean`, `input.qnt` or replay file changed, so the 100x60 replay,
Lean and Quint results above still describe those files. Expected native
count after round 3: 19 + 30 + 8 = **57**. Expect to fix compile errors in the
first run (see `tests.md` for the assumptions most likely to be wrong). Run,
from the repo root, in the foreground:

```sh
mise exec -- odin check odin/diagram_input -no-entry-point -vet
mise exec -- odin test odin/diagram_input -vet -out:.raven/diagram-input-tests
.raven/raven lean prove odin/diagram_input/Input.lean
.raven/raven quint check odin/diagram_input/input.qnt
mise run test:diagram-input        # includes the 100x60 seed 12345 replay
```

`Input.lean` was not edited in round 3; it compiled and proved in round 2
review (169 declarations, 70 theorems) and under the coordinator.

## Layout

| File | Role |
| --- | --- |
| `types.odin` | `Status`, `Binding`, events, `Command`, `Outcome`, `Drag`, `Draft`, `Controller` |
| `controller.odin` | lifecycle, binding, checked sizes, owned-string helpers, call-local `Scope` |
| `gesture.odin` | press, staged pointer samples, release, label drafts |
| `edit_ops.odin` | building reducer ops, `commit_edit`, label, delete, flip, history, select-all |
| `events.odin` | `handle_event` dispatch, tokens, commands, wheel/pinch/zoom/fit |
| `overlay.odin` | `Frame` and `frame_build`: borrowed `diagram_view.Overlay` |
| `input_test.odin` | round 1 core tests |
| `input_atomic_test.odin` | round 2 tests: atomicity sweeps, tokens, guards, geometry, capacity, matrix gaps |
| `input.qnt`, `replay/main.odin` | Quint action model and Odin ITF replay |
| `Input.lean` | proofs of the authorization, history and release rules |

## Failure atomicity

A call that returns a status other than `.Ok` leaves the session, both history
stacks, the catalog and every session borrow unchanged. It leaves the input
state unchanged too, except for two documented mutations:

1. Synchronization with an externally changed session (`acquire`): stale
   gestures and drafts are discarded and the selection is intersected.
2. Cancellation of a gesture that is itself stale (`.Stale` after a key,
   epoch or element mismatch) or a draft whose target vanished.

How each path achieves this:

- **Release with a final sample** (`apply_up`): the sample is staged against a
  shallow copy of the drag (`Staged`, `stage_move`); ops are built from the
  staged copy; `c.drag`, `c.last_sample`, `c.has_sample`, the camera and the
  overlay revision are published only when the edit is accepted or the release
  completes without an edit. A rejected release (reducer, allocation,
  generation exhaustion, invalid extent) keeps the previous drag and preview
  for retry or explicit cancel.
- **Pointer move** (`apply_move` = `stage_move` + `publish_staged`): owned
  clones (adjustments, port IDs) are allocated before the first write, then
  swapped in.
- **Edits** (`commit_edit`): one synchronous `apply_batch_if_current`;
  gestures, drafts and selection change only after the batch is accepted.
- **Selection, press, label draft**: staged privately, installed by
  infallible swaps (unchanged from round 1).
- **History** (`history_step`): `out.kind` is set only for a successful step;
  every `edit.Status` is mapped explicitly.
- A read-only or unchanged release is a *successful* transition that ends the
  gesture (`finish_drag`); it is not a rejection and the Lean model treats it
  as `cancel` (`release_read_only`).

`input_atomic_test.odin` checks this with allocation-failure sweeps over every
event kind: the controller allocator and the result allocator fail separately
at every allocation of one step, the full input snapshot (selection, drag,
draft, camera, revision, sample, document geometry, stacks, generation) must be
identical after a rejection, the same event must succeed on retry, and leak
tracking must stay clean.

## Stale continuations

Every continuation that targets a gesture or draft carries an optional token
(zero means the current one): `Pointer_Move`, `Pointer_Up`, `Pointer_Exit`,
`Text_Input`, `Key_Event` (`Escape`, `Backspace`, `Enter`, `Focus_Lost`). A
nonzero token that does not name the live gesture or draft is `.Stale` and
changes nothing. `acquire` reports `drag_stale` and `draft_stale` separately,
so a drag invalidated by an external edit no longer makes a later `Enter`
stale and a draft invalidated that way no longer makes a later release stale.

## Allocator and capacity guards

- `handle_event` rejects a nil `result_allocator` and `frame_build` a nil
  `allocator` with `.Invalid_Argument` before any mutation.
- `count_fits` (n * element size <= `max(int)/4`), `add_count`, `make_slice`
  and `make_list` guard every slice, list, reserve and `len + k` sum:
  oversized counts are `.Capacity`, not `.Allocation`. Oversized draft text is
  `.Capacity` before any byte is read.
- Derived geometry is checked: insert and marquee extents, moved preview
  coordinates (`el.x + dx`), resize, rotation. Failures are `.Invalid_Input`
  and change nothing. `fill_overlay` re-checks and returns a status.
- Wheel and pinch zoom-out underflow (`exp` returns 0) clamps to `MIN_ZOOM`
  instead of being rejected. Overflow is still `.Invalid_Input`.

## Ownership and lifetimes

- The controller owns selection ids, drag/draft state, port ids, label text,
  adjust names and the tool shape, all copied into `Controller.allocator`.
  Event strings are borrowed for the call only (tested by poisoning).
- Per-call scratch lives in a call-local `Scope` region released before return.
- `Outcome` is owned (`outcome_destroy`); it holds the reducer `Batch_Result`
  from the caller's `result_allocator` and survives session teardown.
- `Frame` is the clearly scoped borrow (caller-owned region with the
  `view.Overlay`). It is valid until `frame_destroy` or any input change.
  `frame_build` overwrites its target: pass a zero `Frame` or one already
  destroyed (rebuilding over a live frame leaks its region).
- The controller does not own the session or catalog. `controller_detach` /
  `controller_bind` handle host teardown and active session swap; a new
  session epoch resets all input state.

## Overlay revision

The revision is a checked `u64`. At the maximum, overlay-changing events and
`controller_set_tool` return `.Revision_Exhausted` without changing anything;
camera events and `Space_Down/Up` (which do not change the overlay) stay
available. `controller_retire_view` restarts the counter.

## Deviations from the Rust source

- The controller owns the camera and viewport.
- Tokens on continuations (above) so an old continuation cannot clear a newer
  gesture.
- `Pointer_Exit` cancels only an in-flight drag, not drafts.
- Draft keys suppress document shortcuts while a label is edited.

## Model, proof and replay coverage

`input.qnt` models press, move, release, stale continuations (seven kinds),
rejected releases, invalid arguments, lazily detected external edits (drag and
draft), cancel, camera, label begin/type/backspace/commit, delete, flip,
undo/redo, external edit, catalog reload, session swap and editable toggle.
`safe` combines authorization, preservation, undo/redo, generation, cancel,
stale, rejected, lazy external, read-only, swap, selection, preview and bounds.

The replay drives real sessions and controllers and compares observed state,
the preview x of both elements and, from the built `Frame`, the overlay's
selected IDs, marquee presence and label draft. The `selc` observation matches
the connector's fixed ID so a leaked selection stays visible. `external_lazy`
applies an external edit with no synchronization and lets the next event find
it. `reject_release` swaps in an unknown move target to make the reducer reject
a release that carries a new final sample.

`Input.lean` proves: only an authorized completion publishes; rejections
preserve state; cancel blocks completion; old tokens are rejected (including
the zero-token wildcard `resolve`); publish-then-undo restores; external edits,
reloads and swaps invalidate captures; controller-level undo/redo is gated by
editability, ends the capture and keeps camera and serial; and `release`
distinguishes obsolete tokens (no change), stale key and read-only (capture
ends), and rejected edits (no change). Floating-point geometry, hit testing,
and allocator behavior are not modeled; the native tests and the replay cover
them.

## Known risks

- Round 2 passed under the coordinator (47 tests, 100 replays). Round 3 test
  additions are unverified (see the status section). The Round 2 review's Low
  observations 1-4 (`apply_up` stale cleanup after a `stage_move` `.Stale`,
  `own_str` capacity check, replay comment/`reject_release` assertions, the
  `Input.lean` header comment) were out of the round 3 scope and are untouched.
- The replay's `reject_release` assumes the reducer rejects `Move_Elements`
  with an unknown ID and reports `.Reducer`.
- The allocation sweeps assume `diagram_edit` and `diagram` propagate every
  allocation failure. A swallowed failure is reported by the sweep as a
  defect ("an allocation failure was swallowed") and belongs to that package.
- Two-op batches that fail on the second op are tested through `commit_edit`
  directly because the gesture paths build single-op batches.
