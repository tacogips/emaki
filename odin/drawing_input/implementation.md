# Drawing input implementation record

Package `drawing_input`, Odin dev-2026-12, 64-bit macOS. Interaction logic of
`crates/emaki-gpui/src/kit/draw_canvas.rs` at commit `6937479`, driving the
existing [drawing](../drawing/drawing.odin) package. Contract:
[design.md](design.md). Nothing outside `odin/drawing_input` was written; the
existing `odin/drawing`, `mise.toml` and the vendored Raven code are untouched.

## Status

**Round 1** (baseline): independently verified in `review.md` (Odin 37/37 in
three modes, 864/864 Rust differential gestures, Lean, Quint check, 8/8 `_run`
witnesses, replay `leaks=0 bad_frees=0`). Those results describe the round 1
files, not the round 2 edits below.

**Round 2 edits are unverified.** In this turn the shell refused every `odin`,
`quint`, `.raven/raven`, `python3` and `mise` command (each needs interactive
approval; a delegated subagent was denied Bash as well), so none of the round 2
changes was compiled, proved, model-checked or run. They were desk-checked
against the existing, passing code. Treat each item as unverified until the
commands at the end pass:

| Round 2 change | Closes | Highest-risk spot if it fails |
| --- | --- | --- |
| `input.qnt` `step` rebalanced, `reps(19, _ => thick)`, `order_run`, `never_*` witnesses, `inv_events` clause | Medium 1, Low 1, Low 3, Low 5 | `reps(19, _ => thick)` syntax; `val` bindings inside `step`; the coverage actually reached (see `coverage.py`) |
| `proofs/Input.lean` `leftOk_step`, `pathOk_step`, `inv_step`, `Reach`, `readonly_reachable`, `counter_mono`, `navigation_preserves_history`, `redo_empty` | Medium 2 | tactic details (`exact fun hl => (hl rfl).elim`, `refine pathOk_of_dropped _ ?_ ?_ <;> rfl`, `cons_first`), written to mirror proofs that compiled in round 1 |
| `input.odin` five constants `@(private)` | Low 2 | none expected (same-package tests only) |
| `input_test.odin` four tests: restored overlap and ID 0, nonopaque alpha, middle-before-left resume, cancel with allocations disabled | Low 3 | composite literals inside `testing.expect`, restored `Freehand{points = nil}` |
| `differential_test.odin` sweep asserts `failing_runs >= 3`, no unused `tok_idx`/`failed`, `o_push_pen` fails loudly | Low 4 | the count `3` is the review's measured n = 1, 2, 3 |
| `replay/main.odin` zero payload for absent bounds and failed preview | Low 5 | none expected |
| `coverage.py` (new) | Medium 1 | none; stdlib only |

Not touched: `odin/drawing`, `mise.toml`, tests outside this directory,
`review.md` (the Neon round 2 verdict is appended by that reviewer), the
coordinator's changes in `input.qnt` (select-hit bias in `step`,
`ed0 = Set(true, false)`) and in `input.odin` (freehand endpoint handling). No
git writes.

## Files

| File | Content |
| --- | --- |
| `input.odin` | Production package: frozen declarations of the design, nothing else imported than `base:runtime`, `core:math` and `../drawing` |
| `input_test.odin` | Focused tests: nine Rust regressions, capture and permission safety, numeric guards, allocation failure, linear storage |
| `proofs/Input.lean` | Abstract transition model and theorems (core Lean 4, no Mathlib) |
| `input.qnt` | Quint model: `init`, `step`, `safe`, eight `_run` traces |
| `replay/main.odin` | ITF replay driver over `vendor/raven/quint-odin` with memory tracking |

## Production summary

* **Controller** holds the document pointer, allocator, last issued token
  (`counter`, never reset), editable flag, optional bounds, both captures, start,
  current and previous points, and one owned point buffer with a separate used
  count. `State.path` and a Pen preview borrow `buf[:used]`.
* **Order of work** in `dispatch`: nil command and enum ranges, then present
  bounds and every supplied position are validated, then capture and permission
  guards, then only the geometry the command needs. Any failure returns only
  `err`.
* **Tokens.** One checked successor per accepted capture (`issue_token`),
  `.Overflow` before any mutation. Moves are routed to middle if active, else
  left, and ignored on a zero or mismatched token. A release only matches its
  own button's nonzero token.
* **Pen storage.** `stage_append` writes the new sample into spare capacity
  (unpublished) or into a larger replacement filled by copying the used prefix.
  Growth is 8, then doubling, saturating at `max(int) / size_of(Pt)`
  (`next_capacity_in`), `.Overflow` beyond. A move publishes by `commit_append`;
  a release passes the candidate slice to `drawing.add_shape`, then adopts the
  staged buffer and resets the length, or frees only the staged buffer on error.
  Cancel, focus loss, history and tool switches only reset the length.
* **Add.** Rect and Ellipse get a fill of the active RGB with alpha 0.18; the
  committed stroke and width come from `add_shape` (active color, floor 1).
  Preview uses the active RGB with alpha 0.85, no fill, the raw width.
* **Pan** stages both axes (delta, quotient, new pan) with finite checks before
  assigning either.
* **Conversion** subtracts the origin once per axis and calls
  `drawing.screen_to_world`; nonpositive zoom, nonfinite operands, intermediates
  or results are `.Invalid_Data`. `world` reports false for missing layout or a
  failed conversion; dispatch distinguishes the two (missing layout is silent).

### Additions to the frozen surface

None. `POINT_LIMIT`, `INITIAL_CAPACITY`, `ZOOM_STEP`, `PREVIEW_ALPHA` and
`FILL_ALPHA` are `@(private)` (round 2); the package tests share them and the
replay driver declares its own copies. The controller layout is private.

## Tests (`input_test.odin`)

Rust regressions: `rust_rectangle_bounds_normalize_both_drag_directions`,
`rust_zero_size_rect_and_ellipse_are_rejected`, `rust_pen_requires_two_points`,
`rust_pen_preserves_points_in_order`, `rust_line_and_arrow_preserve_endpoints`,
`rust_select_creates_no_shape`, `rust_one_gesture_is_one_undo_and_redo`,
`rust_read_only_rejects_edits_but_accepts_pan_and_zoom`,
`rust_camera_round_trip_with_pan_and_zoom` (including the exact fractional
fixture (12.5, −8) → (9.25, −9) and origin (100, 50) → window (112.5, 42)).

Behavior: corner preview and committed style, Pen sample order and duplicates,
Select and stale selection, history branching and draft dropping, cancellation
and re-enable, middle priority and independence, absent bounds and layout
changes, tool/color/width/zoom toolbar rules and clamps, bounds validation,
NaN/inf/overflow guards with a retry afterwards, atomic pan failure, token
exhaustion, init validation, destroy repeatability and rebinding, capacity
growth rules, restored ID exhaustion with draft retained.

Failure and complexity: allocation failure at Pen down, move growth, and
distinct up at capacity with state snapshots compared by pointer and content,
exact retry; failure of every allocation inside `drawing.add_shape`; 100,000
moves with a preview each time, asserting at most 20 allocations and copied
bytes linear in the point count, reuse after commit with zero allocations, and
undo/redo of the long stroke.

## Proofs (`proofs/Input.lean`)

Round 2 additions, all over the same `step` function: `leftOk_step`,
`pathOk_step` and `inv_step` (`Inv = TokOk ∧ LeftOk ∧ PathOk`, built from
per-command lemmas `leftOk_*`, `pathOk_*`), `reach_inv` over the inductive
`Reach` (a fresh binding, then any command sequence), `readonly_reachable`
(read-only safety over every reachable state, replacing the unproved `LeftOk`
assumption), `counter_mono` (with `counter_mono_*` per command),
`navigation_preserves_history` (`setBounds`, `downM`, `moveM`, `upM` keep
shapes, both stacks, next ID and output flags regardless of editability; zoom
and pan live in the document camera, which the model does not contain) and
`redo_empty`. `PathOk`: no left capture means an empty path; a Pen capture has
`path.head? = cur` and `path.reverse.head? = start`; any other tool has no path.

Scope: an abstract transition system over validated integer points, with
checked successor and the drawing add as definitions. Proved (if it checks):
Pen eligibility and order, corner eligibility and endpoint preservation,
direction symmetry, endpoint-append-iff-distinct, moves preserve earlier
samples and the last sample is the last move, token freshness and monotonicity
and the token invariant across every command, stale move and release identity,
cancel clears and keeps the counter (so old tokens stay stale after a fresh
down), read-only preservation across every command, undo/redo identities and
empty-source identity, successful release as exactly one push with redo cleared,
Changed and the fresh ID, undo and redo after a release, rejection identity, and
the geometric copy bound (`copied k + 8 = 8 * 2^k`, below twice the previous
capacity). Not modeled: f32, ownership, allocation failure, selection, bounds
geometry. The Select tool is simply never captured (`doDownL` requires a
non-Select tool).

## Model and replay

`input.qnt` keeps one variable, `row`, with the inputs, result, document and
controller post-state, pre-state witnesses, preview and a world probe. `safe`
checks, independently of the transition code: capture structure and path laws,
ID freshness in every snapshot, add as exactly one edit, event equivalences,
history traversal laws, read-only preservation, error preservation, pan and
cancel laws, token routing, and preview agreement. Named runs: `corners_run`,
`pen_run`, `tools_run`, `history_run`, `readonly_run`, `camera_run`,
`toolbar_run`, `capture_run`.

Deliberate model limits (covered by native tests instead): fractional
coordinates and accumulated f32 rounding (the camera fixture uses integer pan 3,
−5, zoom 200 and local (12, −8) → (9, −9)), token exhaustion, allocation
failure, overflow, restored ID `max(u64) − 1`, Text and ID-zero hit cases,
nonfinite style. Pointer commands are enabled only while the zoom is an exact
projection (`zexact`: 50, 100, 200, 400 from `rebind`, or 100 through the
exactly invertible toolbar lattice 80/100/120). Positions at zoom 200 or 400
must be multiples of 2 or 4.

### Random exploration (round 2)

Round 1 review measured the random `step` as vacuous (no left capture, add,
preview, selection hit or history move in 6,100 states). `step` now lists
branches with weights (Quint's `any` picks uniformly among enabled branches, so
a branch written k times is k times as likely): pointer branches reuse the live
left and middle tokens and are enabled together with bounds and an exact zoom;
bounds, editability and the binding are re-enabled with extra weight when they
are missing; zoom prefers the exact lattice; stale and zero tokens, invalid
positions and tags, free zoom and rebinding stay reachable. The coordinator's
select-hit bias (`goal`, `hasGoal`, `click`) and `ed0 = Set(true, false)` in
`step` were kept unchanged.

Reachability is checked two ways, neither a model assertion:

1. `odin/drawing_input/coverage.py <traces dir>` counts, over every state of the
   ITF traces written by the official randomized run, left and middle captures,
   both-active states, adds, `Changed`, active previews, undo and redo moves,
   select hits, nonempty stacks, cancels that dropped a left capture, read-only
   states and errors; it exits 1 if any required count is zero.
2. Eight witness values `never_left`, `never_both`, `never_preview`,
   `never_added`, `never_changed`, `never_undo`, `never_redo`, `never_select`
   (not part of `safe`) are false in some reachable state; `quint run --invariant=never_X`
   must therefore find a violation. "No violation found" means the event is
   unreachable by random exploration.

Other round 2 model changes: `toolbar_run` uses `reps(19, _ => thick)` instead
of 19 chained `.then(thick)` so the serialized expression stays below the
128-level nesting limit of the default Rust evaluator (`QNT516`); `order_run`
is a new witness for design.md's opposite acquisition order (middle first, left
moves ignored during the pan, pan moves only the camera, left resumes after the
middle release); the `inv_events` clause on undo/redo is now exactly
`left == 0`.

The model has one operation beyond the design's command list, `rebind`: it sets
the document camera and replaces the controller binding (fresh state, counter
zero, no bounds), which lets traces start from a non-default camera without any
external write during a binding. The replay performs it as destroy, set camera,
`init`.

`replay/main.odin` decodes `row.inp` only and drives production through
`dispatch`; it never substitutes expected tokens, geometry or state. It compares
events, added ID, error, document identity, metadata, camera, selection, ordered
shapes (kind, endpoints, points, swatch indices, fill alpha, tenths), next ID,
stack depths, stack contents (from a second binding that replays the prefix, is
detached, then walks undo and redo both ways), controller state, preview
(presence, tag, endpoints, points, stroke alpha, borrowed storage), the world
probe, and the pre-state witnesses. The token counter is private and is checked
only through the tokens later issued. Cleanup is controller before document on
every path; the driver's tracking allocator reports leaks and bad frees.

## Known gaps and risks

* Round 2 edits were not executed; see Status. No coverage number is claimed:
  the measured counts are produced by `coverage.py` and by the `never_*`
  witnesses and must be taken from a run, not from this file.
* The model cannot reach token exhaustion or allocation failure; the replay does
  not inject faults. Those are native-test only.
* Lean `Reach` starts from any state with no capture, an empty path and a zero
  counter; it does not model the f32 conversion, allocation failure or the
  selection field (see the scope comment of the file).
* The Lean `Cmd` has no zoom or pan constructor: zoom and pan act on the
  document camera, which the model does not contain, so
  `navigation_preserves_history` covers layout and the middle capture only.
* The Quint `any` weighting assumes the simulator picks uniformly among enabled
  branches (round 1's per-operation counts were uniform, which supports it).
* The sweep in `differential_test.odin` still never grows the store lists
  (`stage_items`/`stage_edits`); the drawing package's own tests cover them.
* Lean proofs lean on `show`/`rfl` unfolding of `step`; if a `rw` leaves a goal
  that `rfl` would have closed, add `all_goals rfl` as in `release_success`.

## Commands for the coordinator (foreground, from the repository root)

```sh
.raven/raven lean prove odin/drawing_input/proofs/Input.lean
.raven/raven quint check odin/drawing_input/input.qnt
odin test odin/drawing_input -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-input-debug
odin test odin/drawing_input -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-input-speed
odin build odin/drawing_input/replay -debug -vet -vet-packages:main -out:.raven/drawing-input-replay-debug
odin build odin/drawing_input/replay -o:speed -vet -vet-packages:main -out:.raven/drawing-input-replay-speed
traces=$(mktemp -d .raven/drawing-input.XXXXXXXX)
quint test odin/drawing_input/input.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
.raven/drawing-input-replay-debug "$traces"/*_run.itf.json
.raven/drawing-input-replay-speed "$traces"/*_run.itf.json
.raven/drawing-input-replay-debug tests/regression/drawing-pen.itf.json
RAVEN_RUNNER=odin/drawing_input/replay .raven/raven quint test odin/drawing_input/input.qnt safe 100 60 12345
# prints the trace directory .raven/traces.NNNNNNNNNN; measure what it reached:
python3 -I odin/drawing_input/coverage.py .raven/traces.NNNNNNNNNN
# default Rust evaluator (must not report QNT516), then each reachability witness (each must exit 1):
quint run odin/drawing_input/input.qnt --invariant=safe --max-samples=500 --max-steps=60 --seed=12345
for w in never_left never_both never_preview never_added never_changed never_undo never_redo never_select; do
  quint run odin/drawing_input/input.qnt --invariant=$w --max-samples=100 --max-steps=60 --seed=12345 --backend=typescript
done
```

Capture full stdout and stderr, the seed and the final exit status of each
command under `.raven`; an incomplete log is not a pass. Minimize any failing
trace there and keep it under `tests` when it becomes a regression.
