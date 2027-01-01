# Rich lasso between wheel delivery and repaint

## Decision

Two defects in the Rich lasso are repaired by two separate changes, in this
order. Both were found by reading the source.

O1 evidence at `a398f441b29d48c7864042d3fd06efe2fdef1cc1` (2027-01-02 JST).
The 2027-01-01 log entries at 19:11:18 in `emoi246.log` show ordinary
passes at 1× and 2×. At 19:12:09, `emneg246b.log` records a successful
one-replacement build and exit 1 at both scales. All 12 strokes kept the
same ink boxes and selected the wrong text or none with the inset removed.
`review-emaki-o1.json` accepts this O1 evidence. F1 verification is pending.

* **O1, horizontal origin (P1, older than F1).** The published boxes lie 8
  points left of the painted text. A stroke over the end of one sentence
  can select the next one.
* **F1, vertical key (P2).** A wheel step inside one device pixel makes a
  live publication unavailable until the next draw. This is an availability
  gap. It does not establish a lost stroke.

O1 comes first, so that the regression for F1 can compare boxes with painted
text on both axes. Each change has its own commit, test and detector. Noko
activation of the Rich lasso remains gated on both results.

F1 is reachable at `24c68221583773266ed3e92e552d8ea0a83ceb00` at both 1× and
2×. A previously live attachment must still return the same frame, stamp and
stamped block text immediately after a successful same-translation adoption,
provided all other projection inputs remain current. No draw is owed.

The boundary is the public composed workspace wheel input. The argument
does not depend on a particular device emitting a particular delta.
This checkout contains Emaki. Noko activation and device delivery remain
separate questions.

## O1: coordinates of the Rich projection

| Value | Horizontal origin |
| --- | --- |
| Pointer samples, hit fill, `lasso_frame` boxes | `b.body.x` |
| Panel bounds, painted glyphs and media, editor hit test | `b.body.x + inset` |
| Targets of `rich_editor.plan_frame` | panel bounds, so `inset` is missing |
| `text_clip` | window points, converted correctly to body-local |

`inset` is `min(controls.EDGE, b.body.w/2)` from `rich_content_bounds`
(`odin/workspace_host/rich.odin:94–97`). The painter adds the panel bounds
(`odin/rich_editor/frame.odin:55`) and the editor hit test subtracts them
(`odin/rich_editor/dispatch.odin:562–563`). `lasso_project_rich` adds nothing.
The comment above it, which calls plan coordinates relative to the pane
body, is wrong horizontally. Vertically the two origins are equal.

### Change

Keep it in the Rich route of `workspace_host`.

1. Give the inset one definition that both `rich_content_bounds` and
   `lasso_project_rich` use. Do not compute it as `bounds.x - body.x`. That
   difference can miss 8 by a rounding error at a fractional body origin.
   A panel with a valid viewport is at least 17 points wide, so its inset is
   exactly 8. Fail the projection if the inset is not a whole number.
2. Fail the projection if the panel bounds differ from the current
   `rich_content_bounds(b)`. Boxes and paint then always share one origin.
3. Add the inset to `rect.x` of every text and media target in the owned
   `rl.Frame` that `rich_editor.plan_frame` returned, before
   `lasso_project_frame` converts and clips it. Use a checked sum and fail
   the projection on overflow. This needs no allocation. The plan itself is
   not modified.
4. Correct the comment above `lasso_project_rich`.

The clip conversion in `lasso.odin:291–301` is already body-local and stays.
Translate first, then clip. Do not add the editor gutter: a plan with a gutter
already starts its text there.

Do not move the pointer, the stroke, the hit fill or `b.body` instead. Do not
put the offset into `lasso_project_frame`, `lasso/layout.convert`,
`rich_layout` or `rich_editor.plan_frame`. Code panes and other consumers
share those and are correct today. The Document route already adds its own
`DOC_PAD`. The effects of this change are limited to Rich `lasso_frame`
boxes, the hit fill and the selection crop, which all move onto the painted
text. Block IDs, byte ranges, text and sentence rules do not change.

`bounds` and `clip` in the attachment inputs already cover the offset,
because it depends only on the body width. No new input field is needed.

### Sentence boundary

Take the line `Aé猫. Next.` at 16 point Helvetica. Word runs exclude
whitespace and may be split further where the font changes. Extraction widens
any hit to its sentence and trims nothing
(`odin/lasso/sentence.odin:55–65`). The space after the first full stop
therefore belongs to the second sentence.

| Stroke around the painted ink of | Required text | Predicted today |
| --- | --- | --- |
| the first full stop | `Aé猫.` | ` Next.` |
| the last full stop | ` Next.` | no text |
| both full stops and the text between | `Aé猫. Next.` | not a detector |

The leading space in ` Next.` is the existing contract. The review's
prediction omitted it.

Run boxes have whole-point edges. The left edge is the floor of the run start
and the width is the floor of the run width, so a box can end up to two
points before the run does. A vertical edge is the floor of the translated
row top. Overlap includes the edges. Keep these rules. Tests aim at the centre
of painted ink and allow for this rounding instead of demanding equal edges.

## F1: one event through the composition

Start with a settled, focused, scrollable Rich pane at zero, a completed
draw with an attached lasso and visible text, normal strip mode, current
metrics, no animation, capture, composition, pending pointer or media
gesture. Use a point inside the visible text band away from controls.

1. `odin/workspace_host/native.odin:275–286` forwards precise input.
   `odin/strip_window/routing.odin:318–360` hit-tests and offers it to the
   controller first. With dx zero, dy −1/16 point, no Shift and no terminal
   phase, `odin/strip_layout/tiers.odin:174–187` selects no strip axis.
   `odin/strip_controller/input.odin:155–183` passes it through.
   `odin/workspace_host/events.odin:123–145` tests the body and rebases the
   window point. Overlay pointer routing does not intercept this wheel.
2. `odin/workspace_host/rich.odin:79–135,315–327` checks the real metrics
   and placement. With unchanged viewport and style, layout returns current
   (`odin/rich_editor/layout.odin:142`). The precise delta reaches
   `odin/rich_editor/dispatch.odin:121–130,635–660` unscaled. The body
   has room to scroll, so the handled event changes raw f32 scroll to 1/16.
3. `odin/rich_editor/panel.odin:515–554` supplies the native metrics scale.
   `odin/rich_layout/row_position.odin:34–42` computes
   `viewport.y - round(scroll_y * pixel_scale) / pixel_scale` in f64,
   ties away from zero. The device displacement is 1/16 or 1/8 pixel.
   Both round to zero. From zero the first change is at **1/2 point at
   1×** or **1/4 point at 2×**. In general compare both translations.
   Even a tiny delta can cross a rounding boundary.
4. `odin/rich_layout/query.odin:35–53` checks the live plan, positive
   scale, every other input and exact translation equality. It adopts
   raw scroll in place. Dispatch lines 211–235 synchronize the built and
   retained snapshots and clear redraw without a bump. The view stays
   current. Rich returns handled with damage false. In the settled case
   neither controller nor child requests damage
   (`odin/strip_window/host.odin:558–596,701–711`).
5. Before any new draw, `odin/workspace_host/lasso.odin:118–144,162–185`
   passes the current-view gate but samples raw 1/16 against published
   zero. Both queries fail exact equality in
   `odin/editable_lasso/editable_lasso.odin:173–198`. The collection and
   publication path in `odin/workspace_host/draw.odin:123–144` has not
   run. A later repaint can hide the defect.

### Change

Change only the Rich branch of `workspace_host.lasso_inputs`. With
`view, ok := rich_editor.view(&b.panel)` the fields are:

| Field | View is current | View is unavailable |
| --- | --- | --- |
| `source` | published plan revision, never zero | 0 |
| `layout` | `p.layout_gen` | `p.layout_gen` |
| `scroll` | `f64(view.inputs.viewport.y) - view.translation` | 0 |

All other fields stay as they are. The raw accumulator stays exact in the
editor. Collection, finish, queries, pointer settlement and overlay paint all
use this one sampler. Paths that skip `lasso_current`, such as
`lasso_pointer`, are then safe too: source 0 never equals a stored
publication, so a fallback scroll of 0 cannot match one made at zero.

That argument needs source 0 never to be stored. `lasso_project_rich`
therefore fails the projection when its sampled source is 0, before the
early return for an empty clip. An empty projection of a current view stays
valid.

This narrows the meaning of scroll for this projection in
`emaki-layout-parity.md` to the published position. The editor still
checks exact live inputs. Only adoption keeps the same current plan.
A different translation, ordinary invalidating scroll, edit, IME switch,
selection, style, wrap, metrics, suspension, failed build, revoke or
replacement must still fence the old publication. Preserve lifetime,
epoch, surface, font, body including origin, effective text clip, extent,
pixels and scale. Keep the revision-bound line lookup in
`lasso.odin:449–490`. Equal translation alone grants no authority. Do not
infer scale from drawable ratios, use an epsilon, weaken portable equality,
force damage or republish on wheel.

## Unchanged by both changes

Leave Code, Document, gesture settlement, pending wake bounds, VM state,
input limits, frame slots, retirement and all scheduling unchanged. Neither
change requires an allocation, new owner, callback or retained view. Borrow
on the owner thread only. Keep Gekko rendering in the existing harness.

## Offline regression

Add one scoped helper to `tests/editable_lasso/workspace/workspace_test.odin`
and call it from `run_scale`, so `attached_panes_at_1x` and
`attached_panes_at_2x` both run it and the number of tests stays the same. It
opens its own Scene with a Rich pane holding the blank line and sample line
of the existing fixture plus enough filler to scroll. The short sample alone
can clamp to zero. Keep all old assertions and the suite selection. Use
checked fixture allocation, a stable sink through detach, and the existing
close, completion and readback cleanup.

### Painted position

Existing tests take stroke points from the published boxes plus `b.body.x`,
so they repeat the shift and pass. The new strokes come from pixels.

* Settle a frame without an open stroke and with the caret away from both
  full stops. Ask `rich_editor.bounds_for_range` for the window rectangle of
  the full stop, UTF-16 range 4–5 for the first and 10–11 for the last. Use
  this only as the search area.
* Measure the first full stop directly. Inside its search area, find the
  readback pixels that differ from the pane background. Require ink with blank
  columns on both sides and a height below a quarter of the row.
* Measure the last full stop with the paired frame below, at both scales.
  There is no fallback from one method to the other.
* Convert each ink box to window points with the native scale. Record the
  search area, the ink box and both widths in device pixels.
* Draw a closed stroke one point around that ink. Never derive it from a
  published box. Require exactly one emitted event per stroke, with the
  literal text in the sentence table and the matching line-local range:
  0–7, 7–13 and 0–13.
* Require the ink centre to lie in a published text box that covers the full
  stop's byte. Require every box to lie inside the effective text clip.
* Run the first two sentence cases at scroll zero and again after the pixel
  step below. At 2× the row is then half a point off the whole-point grid.

#### Paired frame for the last full stop

The last full stop follows a `t`. At 1× its search area is x 85–89, and the
antialiased edge of the `t` also paints column 85, at y 75 and 76. Column 85 is
painted at y 82 and 83 too, beside the full stop, where one frame cannot show
which glyph painted it. So the direct check correctly refuses this sample: there
is no blank column on the left. The first full stop has blank columns on both
sides at 1×.

A second frame without the full stop separates the two glyphs.

1. **Reference.** Before the sample scene, open a scene that differs only in the
   last byte of the sample line: a space instead of the full stop,
   `Aé猫. Next ` for `Aé猫. Next.`. Byte and UTF-16 lengths stay equal. Use the
   same scale, pane, filler, focus, caret, attachment and overlay setting. Take
   a settled frame at scroll zero, send the same wheel event at the same window
   point, and take the second settled frame. Draw no stroke in this scene. Keep
   the two owned readbacks until the sample scene has used them and free them on
   every path.
2. **Same placement.** For each pair require equal metrics, body, text clip,
   raw scroll and translation, and the literal block text of each line. The
   first full stop, measured directly, must have the same ink box in both. Its
   centre is the wheel point in both scenes.
3. **Difference.** Compare the two readbacks by exact colour over the whole row
   of the sample line, for the full width of the text clip. Use no tolerance.
   The ink box is the smallest box around all differing pixels. Any shift of the
   `t` or another glyph therefore enlarges the box and fails the next step.
4. **Full stop.** Widen the search area of range 10–11, taken from the sample
   scene, by one point to the left and right. It must stay inside the text clip.
   Require all of the following:
   * The ink box is not empty. At least one unchanged column separates it from
     each side edge of the widened area.
   * It is no wider than the unwidened area, and its height is below a quarter
     of the row.
   * Every differing pixel in the sample differs from the pane background.
   * The column to the right of the ink is background over the whole row in both
     frames. On the left the column must be equal in both frames, because the
     `t` may paint it.
   * At least one column of the ink box is background over the whole row in the
     reference. The mark is then new ink on blank paper and not a changed edge
     of the `t`.
   * Range 9–10 still contains ink in both frames, so the `t` is present.
5. **Refusals.** The measurement returns a result and does not report test
   failures itself. In every run it must refuse the sample paired with itself,
   the two frames in swapped order, and the correct pair with range 9–10, the
   `t`, as its search area.

Kerning may move the full stop, but not the `t` before it. That the space leaves
all other pixels of the row unchanged is an expectation, not a measured fact.
Step 3 tests it. If a pair fails, keep both readbacks' row pixels and return to
this design. Do not add a tolerance, narrow the compared row, change the sample
or leave out a scale. A published box never takes part in the measurement.

### Fractional scroll

* Focus, attach and settle a real offscreen frame. Require a nonempty
  current projection, the sample run with literal expected bytes, nonzero
  plan revision, integral starting scroll with headroom, matching native
  scale, body origin and effective clip. Save scalar generation, revision,
  translation, stamp, run ID, range and clipped box. Compare text immediately
  to the fixture. Never retain borrowed storage across repaint or revocation.
* Advance the scene clock and call `sw.host_wheel` at a window point
  inside the intersection of text clip and content, with the event above.
  Require handled, healthy host, raw scroll and current view input advanced
  exactly 1/16, unchanged translation, plan revision, layout generation,
  host `lc.gen`, `lc.demand` and scene sequence. The counters detect damage
  even when display requests coalesce. **Before any refresh, layout,
  pointer or capture**, require `host.lasso_frame` live with identical
  stamp, revision and run geometry, and `host.lasso_block_text` with the
  original stamp and ID returning the same bytes. Reject a foreign stamp.
* Then, still without a draw, stroke around the saved ink of the first full
  stop. Require `Aé猫.` to be emitted on release, with the same stamp and no
  new publication. Settle the overlay damage that this stroke causes before
  recording new counters.
* Continue in exact sixteenths to the first tie (step 8 or 4 from zero).
  Require reuse until then. At the tie require damage and immediate
  rejection of both old queries. A stroke released now must stay pending and
  settle exactly once with `Aé猫.` after the next successful draw. Then
  require the new plan, one device pixel of translation, a fresh stamp,
  current clipped targets and matching text, with the old stamp still
  rejected. Integer boxes need not move at every half point.
* Keep edit, IME, resize, revoke and detach cases. Exercise a changed body
  origin and a changed clip independently with unchanged translation.
  Require rejection of the old stamp, then repeat the painted position check
  on the new frame. The reference scene makes the same changes in the same
  order, because a pair must have the same geometry. With a clip that cuts the
  line, require the remaining boxes to end at the visible text.

## Detectors

Each detector is one isolated control copy with exactly one replacement,
a successful build and the named failure at both scales.

| Control | Replacement | Required failure |
| --- | --- | --- |
| O1 | drop the added inset | first full stop emits ` Next.` instead of `Aé猫.` |
| F1 | restore the raw-scroll expression | immediate liveness and text query fail after the adoption witnesses pass |

The O1 control counts only after the ordinary check passes at both scales. In the
control copy the measurement must succeed with the same ink boxes as in that
run, because the inset moves no painted pixel. A failed measurement is not a
detected fault.

A missing test, clamped wheel, failed setup, timeout, unavailable Metal or
other failure is inconclusive. If O1 fails with other text, correct the
prediction above from the recorded ink and boxes before relying on it.
Ordinary stale-input negatives always run.

No existing control script reaches the Rich projection in
`odin/workspace_host/lasso.odin`. For this repair the coordinator runs both
controls once and records the diff, diagnostic, exit status and log path.
`ODIN_CHECK_CONTROLS=1` and `test:controls` will not repeat them. A permanent
entry changes a validation tool and needs separate permission from the owner.
The `document-inset` control in `tests/stream_pane/check.py` is the closest
precedent. The regression itself runs in every ordinary test. Do not edit
validation tools or inject a fault into the working tree.

## Evidence required before integration

Coordinator-owned checks remain open. Run the workspace package check
with the repository vet flags and the memory-fatal offline consumer in
the default mode from `scripts/check_modes.py`. Include the two attached
pane cases, `pane_publications_follow_live_inputs`, and the editor's
`wheel_inside_a_pixel_publishes_nothing` in `odin/rich_editor/pixel_scroll_test.odin`.
Include `lasso_button_at_1x` and `lasso_button_at_2x` of the workspace
consumer, because O1 moves the boxes they use.
Use the existing `test:rich-editor`, `test:workspace-host`,
`verify:editable-lasso` and `verify:editable-layout` coverage, sharing
dependencies. Preserve default model discovery, all invariants, bounds,
proofs, replay and controls. Include default layout publication and
editable attachment freshness/settlement coverage through the coordinator's
single formal run. Discrete models do not establish native wheel delivery,
pixel rounding or the painted origin. No new state transition is proposed.

Retain `verify:safety`, package boundaries, mode and Rust-free checks,
controlled runs with `ODIN_CHECK_CONTROLS=1` for affected checks, and
the final whole-project and downstream VM gates. Use isolated offline
fixtures and the default configured model without provider calls. Record
revision and pins, mode, exact selected cases, both scales, before/after
witness values, control diff and expected diagnostic, each command's
terminal status and complete log path. Report native, formal, control
and downstream evidence separately. Missing verdicts stay open.
