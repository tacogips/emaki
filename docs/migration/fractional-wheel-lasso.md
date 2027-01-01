# Rich lasso between wheel delivery and repaint

## Decision

F1 in the Emaki frame review is reachable by source inspection at
`24c68221583773266ed3e92e552d8ea0a83ceb00` at both 1× and 2×. A previously
live attachment must still return the same frame, stamp and stamped block
text immediately after a successful same-translation adoption, provided
all other projection inputs remain current. No draw is owed. This is an
availability gap. It does not establish a lost stroke or an incorrect hit.

The boundary is the public composed workspace wheel input. The argument
does not depend on a particular device emitting a particular delta.
This checkout contains Emaki. Noko activation and device delivery remain
separate questions.

## One event through the composition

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

## Smallest change to review

Keep the change in the Rich branch of `workspace_host.lasso_inputs`.
Use the current `rich_editor.view` and its published f64 translation as
the vertical geometry key (or `f64(view.inputs.viewport.y) - view.translation`
for the scroll field). Keep the exact raw accumulator in the editor.
Use the same sampler for collection, finish, queries, pointer settlement
and overlay paint. Require a current view to authorize a match even on
paths that bypass `lasso_current`. One implementation can retain
`layout = p.layout_gen` and use the nonzero current plan revision for
the duplicate Rich source key, reserving zero for an unavailable view
and refusing publication then. Never let a stale fallback match zero
scroll. Preserve all existing identity and invalidation checks.

This narrows the meaning of scroll for this projection in
`emaki-layout-parity.md` to the published position. The editor still
checks exact live inputs. Only adoption keeps the same current plan.
A different translation, ordinary invalidating scroll, edit, IME switch,
selection, style, wrap, metrics, suspension, failed build, revoke or
replacement must still fence the old publication. Preserve lifetime,
epoch, surface, font, body including origin, effective text clip, extent,
pixels and scale. Keep the existing body-local clip conversion and
revision-bound line lookup in `lasso.odin:291–311,449–490`. Equal translation
alone grants no authority. Do not infer scale from drawable ratios, use
an epsilon, weaken portable equality, force damage or republish on wheel.

Leave Code, Document, gesture settlement, pending wake bounds, VM state,
input limits, frame slots, retirement and all scheduling unchanged. This
requires no allocation, new owner, callback or retained view. Borrow on
the owner thread only. Keep Gekko rendering in the existing harness.

## Offline regression and detector

Extend `tests/editable_lasso/workspace/workspace_test.odin` inside the
existing `attached_panes_at_1x` and `attached_panes_at_2x` path via
`run_scale`. Use a separate scoped helper with the existing Scene and
a tall plain Rich fixture, or append filler below the existing visible
sample and probe after its original assertions with a fresh attachment.
Keep all old assertions and suite selection intact. The short sample alone
can clamp to zero. Use checked fixture allocation, a stable sink through
detach, and the existing close, completion and readback cleanup.

* Focus, attach and settle a real offscreen frame. Require a nonempty
  current projection, a known visible text run with literal expected
  bytes, nonzero plan revision, integral starting scroll with headroom,
  matching native scale, body origin and effective clip. Save scalar
  generation, revision, translation, stamp, run ID, range and clipped box.
  Compare text immediately to the fixture. Never retain borrowed storage
  across repaint or revocation.
* Advance the scene clock and call `sw.host_wheel` at a window point
  inside the intersection of text clip and content, with the event above.
  Require handled, healthy host, raw scroll and current view input advanced
  exactly 1/16, unchanged translation, plan revision, layout generation,
  host `lc.gen`, `lc.demand` and scene sequence. The counters detect damage
  even when display requests coalesce. **Before any refresh, layout,
  pointer or capture**, require `host.lasso_frame` live with identical
  stamp, revision and run geometry, and `host.lasso_block_text` with the
  original stamp and ID returning the same bytes. Reject a foreign stamp.
* Continue in exact sixteenths to the first tie (step 8 or 4 from zero).
  Require reuse until then. At the tie require damage and immediate
  rejection of both old queries. After a successful settled draw require
  the new plan, one device pixel of translation, a fresh stamp, current
  clipped targets and matching text, with the old stamp still rejected.
  Integer boxes need not move at every half point. Keep edit, IME, resize,
  revoke and detach cases. Exercise a changed origin and a changed clip
  independently with unchanged translation, requiring rejection of the old
  stamp and checking new bounds against the actual painted text band.
* Run the same consumer against the original raw key and the fix. For
  the detector restore only the Rich raw-scroll expression in an isolated
  control copy under the existing fault-control policy. Require exactly
  one replacement, successful build and the named immediate liveness/text
  failure at both scales after the adoption witnesses pass. A missing
  test, clamped wheel, failed setup, timeout, unavailable Metal or other
  failure is inconclusive. Keep ordinary stale-input negatives always on.
  Do not edit validation tools or inject a fault into the working tree.

## Evidence required before integration

Coordinator-owned checks remain open. Run the workspace package check
with the repository vet flags and the memory-fatal offline consumer in
the default mode from `scripts/check_modes.py`. Include the two attached
pane cases, `pane_publications_follow_live_inputs`, and the editor's
`wheel_inside_a_pixel_publishes_nothing` in `odin/rich_editor/pixel_scroll_test.odin`.
Use the existing `test:rich-editor`, `test:workspace-host`,
`verify:editable-lasso` and `verify:editable-layout` coverage, sharing
dependencies. Preserve default model discovery, all invariants, bounds,
proofs, replay and controls. Include default layout publication and
editable attachment freshness/settlement coverage through the coordinator's
single formal run. Discrete models do not establish native wheel delivery
or pixel rounding. No new state transition is proposed.

Retain `verify:safety`, package boundaries, mode and Rust-free checks,
controlled runs with `ODIN_CHECK_CONTROLS=1` for affected checks, and
the final whole-project and downstream VM gates. Use isolated offline
fixtures and the default configured model without provider calls. Record
revision and pins, mode, exact selected cases, both scales, before/after
witness values, control diff and expected diagnostic, each command's
terminal status and complete log path. Report native, formal, control
and downstream evidence separately. Missing verdicts stay open.
