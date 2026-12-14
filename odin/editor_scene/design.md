# Extract the editor scene adapter

## Decision and scope

The same initialized engine, layout, shaping results and ordered UI inputs must produce the same commands, effects, engine observations and errors after extraction. The only intended change is which packages compile Gekko. This design reviews the existing behavior against `ODIN-PACKAGES.md`, `odin/editor/design.md`, `odin/editor/review.md`, the current engine and scene sources, tests and host call sites. It supersedes the earlier same-directory placement only.

The coordinator measured `rich_commands → editor → vendor/gekko/ui`. The direct editor import in `odin/rich_commands/commands_test.odin` supports engine comparisons. Keep that coverage. Both `scene.odin` and `scene_test.odin` import UI, and compiler dependency reports can include test sources.

* Move both files from `odin/editor/` to `odin/editor_scene/` as package `editor_scene`. Import `../editor`, retain document, heightmap, core and Gekko UI dependencies. Neither editor nor rich_commands may reach Gekko. The adapter may reach neither Gekko Metal nor window. Keep native shaping, bridge projection, rendering and platform lifecycle with their existing consumers.
* In `odin/metalview/{view,frame,input}.odin` redirect adapter storage, scene style/default, shaper, frame, redraw and input calls. In `odin/mac/{geometry,host}.odin` redirect committed shaping and effect delivery. In `tests/editor_integration/{scene_test,native_test}.odin` use both packages and add the independent test in the existing scene test file. Preserve engine references, host style fields and call order. Change another immediate caller only for a demonstrated compile error.
* No forwarding aliases, duplicated implementation, reverse imports or new engine API. If removal is blocked, report to the coordinator “Remove odin/editor/scene.odin and odin/editor/scene_test.odin after confirming their moved copies in odin/editor_scene/.” The boundary remains incomplete until both originals are gone.
* Leave engine transitions, review fixes, models, proofs and replay untouched. Leave rich_editor, rich_paint, hop, lasso and their tests untouched. The coordinator owns mise tasks, the import gate and full suite. Keep workflow documents here.

## Ownership and API

The caller owns the initialized `editor.Engine` and its allocator through `engine_destroy`. Document, history, baseline and heightmap remain engine-owned. The host owns the in-memory `ui.Window`, allocates a stable nonzero ID per editor and closes the window. The view owns the adapter by value. It stores interaction state, style, staged and committed geometry and a drawn snapshot. No retained engine pointer, owned text, new buffers, per-row copies or additional allocations.

Use `engine_doc`, `engine_heightmap`, `engine_selection`, `engine_revision`, `engine_scroll_top` and `engine_viewport_height`. Read the map revision with `heightmap.revision`. A checked getter at entry preserves private `check(eng)` in `adapter_add` and before `ui.commit_frame` in `adapter_commit` (e.g. discard the result of `editor.engine_revision` there). Keep writes through `engine_set_selection`, `engine_set_viewport_height` and `engine_scroll_by`. Keep clipping, decoration and delivery helpers private.

Borrow document and map views only while valid. Shaper context must outlive synchronous calls. LF-free line text expires on callback return. Hit and measure use the same shaped line and layout. Keep stack delivery context within `ui.deliver`. Preserve existing UI buffer ownership, host cleanup and error paths.

## Reviewed invariants

1. **Frame transaction.** Begin, push content clip, add one focusable Ordinary target, add non-pickable decorations, pop, then stage. Draw with proposed clamped scroll and positive content height, falling back to engine viewport for nonpositive height. Build aborts on add failure. A host managing its own builder aborts and discards affected staging on failure. For shared frames begin and commit once, publish each successful stage and route effects to the matching adapters. Only successful commit publishes geometry, applies positive viewport height with reclamping, snapshots drawn state and clears redraw before delivery. On commit error discard staging, retain prior input geometry and propagate the error. Never commit reentrantly during delivery. Deferred UI publication has no matching adapter publication path.
2. **Invalidation.** Redraw on explicit request, missing snapshot or change in engine revision, independent heightmap revision, scroll, directed selection or caret visibility. Selection, wheel and layout changes need no engine revision bump. Keep both revision comparisons and the final clipped-rectangle validation from the review fixes.
3. **Geometry.** Clamp points to committed content, add engine scroll and use the preceding representable f32 at the bottom edge. Sparse block space hits the owning row. Bound local byte offsets before adding the line start and retreat to a UTF-8 scalar boundary. Failed hits preserve selection. Measure visible selection endpoints in either x order, including a selected LF marker on empty lines. Keep one contiguous span per row. Draw a visible collapsed caret at the measured head. Exclude block space, clip to content and skip failed, nonfinite or nonpositive rectangles, including overflow after intersection.
4. **Delivery.** Submit each pointer input once. Preserve effect order, including deactivation and target removal, and ignore foreign or zero adapter IDs. Focus shows the caret. Successful Down fixes the anchor and collapses selection. Captured Move and final Up extend directionally even outside content. Up ends drag even on failed hit. Cancel ends drag without blur. Blur hides the caret and clears drag. Read-only selection remains available. Finite wheel input uses the winning target from window pick, positive down. Return handled even at a scroll limit and mark redraw on actual movement.

## Acceptance matrix

| Check | Required evidence |
| --- | --- |
| Headless closure | Compiler reports for editor and rich_commands exclude all of vendor/gekko. Both build and test in an isolated source tree lacking that directory. |
| Adapter closure | Direct imports include editor and UI. Compiler report requires both and excludes Metal and window. Neither old scene file remains. |
| Retained unit coverage | Compare all 15 original test names and assertions. Replace editor-test-only `sel` with directed document selection literals and `expect_ok` / `expect_rejected` with explicit error and applied assertions. Keep the engine-only case, layout revision and block hits, overflow clipping, failed builds and duplicate-ID rollback, overlap, capture, removal, wheel, read-only and shaped geometry cases. |
| External integration | Keep `drag_projects_selection` and Darwin `shaped_drag_second_line` with their projected quad checks. Add the public API case below. |
| Consumers and memory | Run editor, rich_commands, editor_scene, integration, metalview and mac tests with vet and bad-memory failure enabled. Link the mac host without launching it. Review the hot path for unchanged allocation sites. |
| Formal scope | Coordinator runs the full suite. Existing Quint replay checks bounded engine behavior and Lean covers selection boundary mathematics. Neither verifies scene geometry, UI delivery or native resource lifetimes. |

**Independent test.** In package `editor_integration`, create a fresh engine for “あB” and an in-memory window. Use fixture stops 0, 16, 24 and commit content at (10,20) sized 100×40. Drag from (34,25) to (26,25). Expect directed bytes (4,3), selected “B”, released capture and redraw. Recommit and expect a clean snapshot. Add four points above row zero through `engine_heightmap_mut` and `heightmap.set_blocks`. Require unchanged engine revision and renewed redraw. Recommit and inspect public UI commands for selection bounds (26,24,8,20) and cleared redraw. Derive expectations from fixture constants independently of adapter helpers. Close the window and destroy the engine on every exit.

## Verification plan

Design-only status — no builds or tests run. Use installed Odin dev-2026-12 on macOS Metal. Run from repository root after the move, in the foreground. Keep each complete combined log and final exit status under `.raven`. Missing or truncated evidence is inconclusive. No interactive windows.

```sh
set -eu
work=$(mktemp -d .raven/editor-scene.XXXXXXXX)
record() {
  local label=$1 result_code=0
  shift
  "$@" >"$work/$label.log" 2>&1 || result_code=$?
  printf 'exit=%s log=%s/%s.log\n' "$result_code" "$work" "$label" >"$work/$label.status"
  cat "$work/$label.status"
  return "$result_code"
}
record boundary mise run verify:editor-boundary
for pkg in odin/editor odin/rich_commands tests/editor_integration odin/metalview odin/mac
do
  name=${pkg##*/}
  record "$name" mise exec -- odin test "$pkg" -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/$name-test"
done
record link mise exec -- odin build odin/mac -vet -o:speed -out:"$work/emaki"
```

The boundary task runs the compiler closure checks and adapter tests with Gekko present. For physical absence, continue in the same shell using an isolated copy of local Odin sources. Preserve relative paths and leave the checkout's vendor tree intact. The dependency helper requires existing directories for forbidden paths, so use direct builds here.

```sh
mkdir "$work/headless"
record copy cp -R odin "$work/headless/"
test ! -e "$work/headless/vendor/gekko"
for name in editor rich_commands
do
  pkg="$work/headless/odin/$name"
  record "$name-obj" mise exec -- odin build "$pkg" -build-mode:obj -no-entry-point -out:"$work/$name.o"
  record "$name-absent" mise exec -- odin test "$pkg" -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/$name-absent"
done
# Coordinator only
record suite mise run test
```
