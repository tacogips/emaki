# Editable canvas press lifetime

Proposed for Neon review under the [canvas contract](../../odin/rich_editor/canvas-controls.md) and [block layout rules](../../odin/rich_layout/design.md). The supplied debug run failed 9 of 162 tests. This diagnosis follows the candidate source. Verification is pending.

## Release identity

[Dispatch](../../odin/rich_editor/dispatch.odin) passes the held stamp field directly to [blocks_release](../../odin/rich_editor/canvas.odin). Odin can pass this large argument by reference. Clearing the gesture after validation then zeros the very storage read for the effect. The route becomes Left and the token becomes zero. [Drawing input](../../odin/drawing_input/input.odin) ignores that Up, leaving its capture and eligible preview alive after the panel forgot the press. Eight expected commits disappear and the window Rect click leaves Pen active. A separately stored delayed stamp can miss this bug.

Fix the lifetime inside rich_editor. Under the panel guard compare all stamp fields, then validate current attachment, document, layout, focus, anchor membership and controller token. A mismatch leaves the successor untouched. A matching obsolete press cancels. Copy the validated stamp into independent local storage before clearing the gesture. Consume once before effects and use only the snapshot thereafter, including route, token, element, canvas and cell. Keep normal dispatch and delayed replay on this same path.

The copy inside release is not enough alone, because `incoming` could still alias `b.gesture.stamp` and read Left after the clear. Dispatch must copy `p.blocks.gesture.stamp` into its own local and pass that copy to both `blocks_drag` and `blocks_release`. Release keeps its defensive snapshot for other aliasing callers. The history-not-published [mutant](../../tests/rich_editor/canvas_mutations.py) then still tests its route exclusion, since `incoming.route` stays Cell for toolbar Undo and Redo. If publication reads a renamed snapshot, update the mutant's text to inspect that snapshot, never a value the clear can zero.

* Body capture keeps its original bounds and Left or Pan token across moves and release outside the body. Preview borrows controller samples for synchronous paint. Visual damage, layout queries, save and frame retirement preserve a valid press. Release or cancellation clears capture and preview, including on controller error. Preserve all interruption, exhaustion and failed-load rules.
* Only controller Changed publishes once through dispatch, bump and client notification. Keep drawing undo and redo separate from rich history, preserve camera snapshots, shared first-row edits, missing-row order and rollback. Selection uses the last containing world-space box on Down. Selection, navigation, tool choice and preview never publish.

## Placement and callers

Insertion records 320 × 200 metrics. Like loaded blocks, [layout](../../odin/rich_layout/build.odin) uses the full text viewport width and the element height. Add panel origin once to the raw, already scrolled slot. Keep that origin for input and paint. Clip against published media, text viewport, panel, clip and target. Scale only for pixels. Preserve focus replay, composition and observer precedence, then hit the topmost visible media in reverse paint order. No click through another medium or a disabled control.

At 192 × 64 or larger the bottom 44 points belong to two rows of eight cells. Use half-open edges and require release over the same visible enabled cell and element, even for aliases. Smaller slots are all body. The reported stroke starts are inside the body. In the 360-wide private rig cells span 45 points, but the old `cell_point` driver assumes 40. Its Undo point x = 180 is the left boundary of Undo [180, 225), next to Thick [135, 180), not the center x = 202.5. It still hits Undo, so replay passes only on an edge. Later columns shift into the preceding cell. Redo at 220 hits Undo, Zoom_Out at 260 hits Redo, Zoom_In at 300 hits Zoom_Out and Cyan at 300 hits Pan. This driver error is separate from the release failure.

Use fixture bounds and published raw slots for private, public and replay points. Choose named cell interiors independently of production helpers. Give the 320-wide edge and pixel cases an actual 320-wide text area. Retain checks of both aliases’ stored 320 × 200 and 240 × 120 metrics, their common 360-point displayed width and distinct heights. Exercise both original display sizes through separate viewport configurations. Keep cross-anchor refusals in one unchanged layout.

Delivery requires stable caller-attached Blocks and ordered media through encode_frame. Exercise host_pointer focus resampling and settle offscreen. Workspace and example callers do not attach Blocks. Physical middle input and reordered untagged native Up remain outside scope.

## Acceptance after review

1. Drive real dispatch on inserted and loaded canvases. Observe preview pixels and unchanged save across a frame, then one changed Up, exact saved points, idle controller, no preview, inert duplicate and a fresh stroke. Check Pan termination, Rect selection through the window hook and one notification per edit.
2. At width 360 with stored width 320, hit the visible center of Undo after a stroke. Require removal and Redo restoration. Press Thick, the width control beside Undo, and verify the next exported stroke width without a toolbar stroke. Pair body and bar boundary hits with clipped misses, cross-cell and alias refusals. Keep the 1× and 1.5× clipped projection, sibling and reload pixel checks.
3. Retain every named test, refusal, allocation and retirement check. Preserve Lean authority lemmas and Quint transitions. Replay decoded inputs only and compare actual state at init and every step, including stale recapture and frame debt. Require passing mutation controls and every intended assertion failure, including history publication. Build failures never count.
4. Workflow verification owns diff and frozen inventory checks, parity, the complete debug suite of at least 162 tests and both rich-editor and workspace-host gates. Record final statuses and complete log paths. Independent review checks repaired behavior, remaining gaps, hardcoding and readability.

## Focused gate inputs

`test_command_bound_completion` replays traces from `EMAKI_COMPLETION_DIR`. The `test:rich-editor` task in [mise.toml](../../mise.toml) generates them from [completion.qnt](../../odin/rich_editor/completion.qnt) before running the package tests. The focused gate passes a new empty directory and generates nothing, so reading `completion-reuse_run.itf.json` should fail before any renderer event is replayed. This follows from the source and gate command. The guard1 log was not readable during this diagnosis.

The repair belongs to the gate. After creating `$out`, run these commands before `odin test`.

```sh
quint test odin/rich_editor/completion.qnt --match reuse_run --backend rust --seed=12345 --out-itf "$out/completion-{test}.itf.json"
quint run odin/rich_editor/completion.qnt --invariant=safe --backend rust --seed=12345 --max-steps=40 --max-samples=100 --n-traces=100 --out-itf "$out/completion-{seq}.itf.json"
```

Keep the replay and its missing-file failure. Do not skip it or substitute saved traces.
