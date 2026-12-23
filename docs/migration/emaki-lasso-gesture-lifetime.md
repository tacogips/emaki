# Attached editable lasso: gesture lifetime in the native workspace

Status: design approved; the test change below is written and awaits the verify
step. Every finding comes from reading the sources. Nothing was built or run.

## Scope

Allowed edits: this file, `odin/workspace_host/{lasso,lasso_test,draw,pointer,lasso_rich,lasso_code}.odin`,
`odin/editable_lasso/` and `tests/editable_lasso/workspace/`. The planned change
touches only `tests/editable_lasso/workspace/workspace_test.odin` and this file.
No production defect was found by inspection, so no production, proof, model,
replay, task or dependency change is planned.

## Contract

These are existing behaviours that the change must keep.

1. **Admission.** A physical Down is accepted only inside `body_clip`, on a book
   tool or on the lasso button (`pointer_hit`, `events.odin`; `current_body`,
   `pointer.odin`). A point in chrome or outside the pane starts no stroke.
2. **Precedence.** The lasso button routes first, then an enabled overlay, then
   editor selection (`component_pointer`). Composition disarms a button-armed
   overlay before chrome paints.
3. **Ownership.** A stroke belongs to one attachment lifetime and one pane. The
   publication owns copies of targets and block text. A sink borrows the event
   for the call only. Projection arrays are released and zeroed in
   `lasso_finish`, and teardown clears `b.lasso` after `detach`.
4. **Settlement.** Each stroke delivers once. Release against stale inputs stays
   Pending with one armed request. A publication with a new stamp settles it. A
   stale or revoked stamp reads nothing, and a retired handle stays `.Stale`.
5. **Paint.** Hit fill and open stroke draw after content, clipped to
   `body_clip`. The polygon is never closed.
6. **First row.** Code and Rich content starts at the body origin: the first row
   has `y0 = 0`, and Rich without a line gutter has `x0 = 0`.

## Diagnosis

### A. First frame fails (`workspace_test.odin:219`): fixture

`capture` polls the GPU at most 50,000 times with no wait, then returns failure.
This bounds iterations, not time, so a slow first command (pipeline and glyph
setup) can still be Pending. The other native harnesses either block with
`gt.wait` or use a time bound.

This fits the report: Code, the first pane of each scene, fails, while Rich,
drawn afterwards, gets further. It is an inference, not a reproduction.
A consequence is that the Code gesture sequence has probably never run.

### B. Rich observes Idle instead of Drawing (line 247): fixture

The test presses at `(box.x0 - 1, box.y0 - 1)`. By contract 6 the first Rich
target gives `(-1, -1)`, which contract 1 rejects. The overlay never starts.
The missing fill, zero stroke width, missing `Emitted` text, missing Pending and
missing retry all follow from that one refused Down.

Code has the same defect on the vertical axis (`y = -1` is chrome) and would
fail the same way once A is fixed.

### C. Closing-edge probe lies inside a hit box: fixture

The probe sits at `x0 - 1.5`, midway up the row. For the Code target (猫,
`from == 3`) that pixel belongs to é, which the polygon overlaps and therefore
highlights. The pixel must differ even though no closing edge exists.

Changing admission, adding body padding or suppressing neighbour highlights to
satisfy the fixture would break contracts 1, 5 or 6. Production stays as is.

## Change

All in `workspace_test.odin`. No test or assertion is removed, and no expected
value for text, count, phase, reason, colour difference or width changes.

1. **Completion.** Replace the poll loop with `gt.wait(&k)` and require `.Ok`.
   This blocks on the command without sleeping or counting.
2. **Margin rows.** In `run_scale` only, prefix the Code and Rich texts with one
   empty line. The Code text is `"\nAé猫. Next.\n\nsecond line here\n"`, with a
   blank row above and below the target. Rich already has the blank row below.
3. **Caret.** In `attached_pane`, settle one initial frame first so the pane is
   mounted, placed and focused (and discard that frame), then send Down arrow
   (key code 125) through `sw.host_key` and require it to return `true`, and
   then capture `px0` with a second `settled(s)` frame. Both the moved caret
   and Rich's updated `layout_gen` / lasso publication are then settled before
   the first stroke, and the later `x` still edits the target line.
4. **Code target.** The selector becomes `tg.id == 1 && tg.from == 3`, following
   the added row. Rich keeps its selector, which now finds line 1.
5. **Preconditions.** Assert `box.y0 >= 8` and `box.y1 + 9 <= b.body.h`, so a
   layout change cannot silently move probes out of the body.
6. **Stroke path.** Let `left = max(box.x0 - 1, 0)`. Use `left` wherever the
   gesture or release used `box.x0 - 1`. The fourth sample of the first stroke
   becomes `(left, box.y1 + 9)`, which runs into the blank row.
7. **Closing-edge probe.** Probe `(left + 0.5, box.y1 + 5)` and keep the
   `same_pixel` requirement. The point is on the would-be closing edge, outside
   every hit box and away from the three drawn edges, so a closed polygon still
   fails the check. It no longer depends on how Rich splits runs.

A negative control precedes the first stroke: with the overlay on, a Down at
body-local `(-1, -1)` leaves the phase Idle and delivers nothing (contract 1).

The second stroke keeps its four events and release point, apart from `left`.
The blur and detach test is unchanged; its points are already inside the body.

## Risks

* A has not been reproduced. If the first frame still fails with `gt.wait`,
  find which `capture` step returns false before changing anything else.
* Rich run splitting and blank-row height were not measured. Precondition 5 and
  the existing target assertions expose a wrong assumption.
* Code runtime behaviour after the first frame is unobserved and may reveal a
  real production defect. Repair it in the allowed production files through a
  failure handoff, with the assertion unchanged, and revise this document. A
  cause outside the allowed paths is a blocker.

## Acceptance

Run by the verify step, unchanged:

1. `git diff --check HEAD` and the retained-file and test-inventory check.
2. The workspace package under `-vet -thread-count:2`, with `-o:none` and
   `-o:speed`.
3. `mise run --jobs 1 verify:editable-lasso`.

Required results:

* All three workspace tests pass in both modes, so 1x and 2x Code and Rich each
  reach: publication; Drawing; hit fill; stroke width in `1..3 * scale`;
  unpainted closing edge; one `Emitted` with the literal text; edit leading to
  Pending and one retry delivery; revocation and republication; stale stamp and
  handle rejection; detach with no further event.
* The refused second attach, the refused Document attach and the blur and detach
  settlement stay as asserted.
* Proofs, bindings, Quint checks, replay, mutation controls and unit and
  consumer tests in `verify:editable-lasso` pass unchanged.
* Logs are complete with exit statuses. Generated files stay under `.raven`.
* Review confirms that no production path reads fixture values and that no
  assertion, case, control or command was dropped or weakened.

The full aggregate run belongs to the downstream joined candidate.
