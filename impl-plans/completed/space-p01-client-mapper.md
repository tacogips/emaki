# space-p01-client-mapper: the editor `ClientMapper` (core, opt-in)

- **Wave:** 1
- **dependsOn:** none
- **Design:** §1 (baseline rows), §5 items 1–9, §10.3, §14 (`test/view/client-mapper.test.ts`), D3
- **writePaths:**
  - `src/types.ts`
  - `src/core/editor-core.ts`
  - `src/view/view-host.ts`
  - `src/render/frame.ts`
  - `src/input/pointer.ts`
  - `src/editor.ts`
  - `src/index.ts`
  - `test/view/client-mapper.test.ts`
  - `impl-plans/progress/space-p01-client-mapper.md`
  - `tmp/space-3d-20261125/space-p01-client-mapper` (artifact root)
- **sharedPaths:** none

## Intent and context

Editors on a transformed host need exact client ↔ local mapping. `emaki/space` (p06) gives each element editor a mapper built from its projection, and any host with a rotated or perspective transform can use the same option. Today, every client conversion is `rect origin + (client − origin) / scale`:

- `src/view/view-host.ts:28-55` (bridge)
- `:143-151` (`readRect`)
- `src/render/frame.ts:182-188` (`readViewport`)
- `src/input/pointer.ts:56-62` (`hitHandle`) and `:127-140` (`autoscroll`)
- `src/editor.ts:106-111` (rich element hit)

This plan adds the C1 contract (overview) and switches each of those paths to the mapper only when one is set.

## Non-goals

- No change to any path when no mapper is set. That includes `setScale` semantics and the `rasterize: false` option.
- No `src/space/**` code. No edits to `src/board/**`, `src/render/shared-gl.ts`, the renderer or decoration pass.
- `coordsAtPos` keeps its public "client rect" contract. Under a mapper it returns an axis-aligned box.

## File-level changes

### `src/types.ts`

Add `ClientPoint` and `ClientMapper` (C1). Change nothing else.

### `src/core/editor-core.ts`

- Add the optional bridge member `handlePoint?(pos: number, end: boolean): ClientPoint | null` to `SurfaceBridge` (`:7-12`).
- Add `EditorCore.handlePoint(pos, end)`. It delegates to the bridge when present. Otherwise it computes from `this.coordsAtPos(pos)` as `{ x: r.left, y: end ? r.bottom : r.top }`, or null. Imitate `EditorCore.hitAt` (`:115-118`).

### `src/view/view-host.ts`

- **State.** Add `private mapper: ClientMapper | null = null` and `setClientMapper(m)`. The setter stores the mapper and calls `invalidateRect()`.
- **`readRect()`.** When mapped, return `{ left: 0, top: 0 }` without calling `getBoundingClientRect()`. Do not increment `stats.rectReads`.
- **`toLocal(client): ClientPoint | null`.**
  - Mapped: return `mapper.toLocal(client)`.
  - Unmapped: return the rescaled point relative to the rect, which is what the bridge does today.
- **Bridge, when mapped:**
  - `posAtCoords` and `hitAt` map the point through `mapper.toLocal`. A null result returns null.
  - `coordsAtPos` maps the 4 corners of the local rect with `mapper.toClient` and returns their min/max box. If any corner is null, it returns null.
  - `verticalTarget` is unchanged, because it already works in layout coordinates with `view`.
- **`handlePoint(pos, end)` on the bridge.**
  - Unmapped: return exactly today's value, `{ x: rect.left, y: end ? rect.bottom : rect.top }` from the scaled `coordsAtPos` result.
  - Mapped: compute the local rect with `layout.coordsAtPos(pos, viewport, end ? 1 : -1)`. Use the same side as today's `coordsAtPos(s[end])` call, which passes no side, so use the default. Then return `mapper.toClient({ x: r.left, y: end ? r.bottom : r.top })`. This is the point `src/render/decoration-pass.ts:172-175` draws at.
- **Wheel.** When mapped, scroll by `deltaX`/`deltaY` 1:1, ignoring `this.scale`.
- **`localCaret()`** is unchanged, because `view.left` and `view.top` are 0 when mapped.

### `src/render/frame.ts`

- Add `mapped?: () => boolean` to the constructor options.
- In `readViewport`, when `mapped?.()` is true, use `element.offsetWidth` and `offsetHeight` (unrounded, no scale) instead of the bounding rect divided by scale.
- Add a public `invalidateViewport()` that calls the existing private `markViewportDirty()`.

### `src/input/pointer.ts`

- Add `PointerOptions.localBounds?: () => { toLocal(p: ClientPoint): ClientPoint | null; width: number; height: number } | null`.
- **`hitHandle`.** Use `this.surface.handlePoint(s[end], end === 'head')`, keeping the 14px threshold. A null point means that handle is not hit.
- **`autoscroll` and `overflow`.** When `localBounds()` is non-null, compute overflow from the local point:
  - `x < 0` gives −12 and `x > width` gives +12. The same applies to y.
  - A null local point gives no autoscroll.
  - Otherwise, keep today's client-rect logic.

### `src/editor.ts`

- **Option.** Add `clientMapper?: ClientMapper` to `EditorOptions` with a doc comment.
- **Handle.** Add `setClientMapper(mapper)` to `EditorHandle`.
- **State.** Keep the existing `scale` (coordinate) and `renderScale` (raster) variables. Add `let mapper = options.clientMapper ?? null`. Pass it to `view.setClientMapper` at construction.
- **Scheduler.** Pass `mapped: () => mapper !== null` to the `FrameScheduler` options.
- **Pointer.** Pass `localBounds: () => mapper ? { toLocal: p => view.toLocal(p), width: view.viewport.width, height: view.viewport.height } : null`.
- **`setScale(next, opts)` when mapped.**
  - Validate as today (`view.setScale` throws `RangeError` for invalid values, so validate explicitly before branching).
  - If `opts?.rasterize !== false` and `renderScale !== next`, set `renderScale = next` and call `scheduler.invalidateText('gpu')`. With `rasterize: false`, this is a no-op.
  - Do not touch `scale` or `view.setScale`.
  - When unmapped, keep the existing code path unchanged.
- **`setClientMapper(m)`.**
  1. Ignore the call after `destroy`.
  2. Set `mapper`, then call `view.setClientMapper(m)`, `input.accessibility.markPositionDirty()` and `scheduler.invalidateViewport()`.
  3. Call `scheduler.invalidateText('view')`.
  4. When removing a mapper (`m === null` and there was one before), set `renderScale = scale` and call `scheduler.invalidateText('gpu')`.
- **Rich element hit** (`:106-111`). Replace `(event.clientX - v.left) / scale` with `const local = view.toLocal({ x: event.clientX, y: event.clientY })`. If `local` is null, skip the element payload.

### `src/index.ts`

Add `ClientMapper` and `ClientPoint` to the type export list.

## Pitfalls

- **`toLocal` returns local coordinates** (origin at the host's top-left), not client coordinates. Layout APIs subtract `view.left`/`view.top`, which are 0 when mapped. Do not add the rect origin back.
- **Rounding.** Do not round `offsetWidth`/`offsetHeight` beyond what the browser gives. Keep the existing `unscale` rounding only on the unmapped path.
- **`scale` must not change while mapped.** `EditorHandle.scale` must keep returning the coordinate scale.
- **Order in `setClientMapper`.** Invalidate the viewport after storing the mapper, so the next frame measures with the new rule.
- **Do not touch `src/input/accessibility.ts`.** The `'host'` anchor already uses `localCaret()`.

## Test cases (`test/view/client-mapper.test.ts`)

Use the `setup` pattern from `test/editor.test.ts:7-16` (`recordingGL`, `rasterizer`, manual `frameHost`, stubbed `getBoundingClientRect`). Stub `offsetWidth`/`offsetHeight` with `Object.defineProperty`. The mappers are simple, invertible test homographies:

- a 30° rotation about the host's top-left plus a translation
- a perspective homography (a 3×3 matrix with a non-zero bottom row)

Cases:

- **Click to caret.** Rotation mapper; `pointerdown` on the canvas at `mapper.toClient(local point of the character at line 2, column 3)` → `selection.main.head` is that position. Repeat with the perspective mapper.
- **Drag selection.** Mouse drag from one mapped character point to another → the selection anchor and head equal those positions.
- **`coordsAtPos` box.** Under the rotation mapper, `coordsAtPos(pos)` equals the min/max of the 4 mapped corners of the local rect.
- **Unmappable point.** A mapper returning null for `toLocal` → `pointerdown` does not change the selection.
- **Attach measurement.**
  - Fixture: `offsetWidth` 300, a client rect 675 wide, `scale` 1.5. The rect path gives 675 / 1.5 = 450, which differs from `offsetWidth` on purpose.
  - Before attaching: the first frame reports width 450.
  - Attach the mapper with no resize and no ResizeObserver event. Spy on `CanvasRenderer.prototype.setViewport` (as `test/editor.test.ts:79-80` does). The next frame reports width 300.
  - The case must fail if `invalidateViewport()` or the mapped branch of `readViewport` is missing.
- **Detach measurement.**
  - Detach with no resize → the next frame reports 450 (675 / 1.5) from the rect path.
  - Then change the rect width to 900 and trigger a viewport re-measure (`setClientMapper(null)` again, or a stubbed ResizeObserver callback) → 600. This proves the rect path is active again.
  - The case must fail if detaching does not invalidate the viewport.
- **Scale retention.** Host with `scale: 2`; attach the mapper; `setScale(4)` → `editor.scale === 2`, and `setViewport` receives `dpr` 4. Hit testing goes through the mapper. Detach → `editor.scale === 2`, the next frame's `dpr` is 2, and a click at the scaled rect point hits as in `test/editor.test.ts:86-87`.
- **`rasterize: false` while mapped.** `setScale(3, { rasterize: false })` → no change in `dpr` or `scale`.
- **Touch handles.** 45° rotation mapper, non-empty selection. A touch `pointerdown` at `mapper.toClient` of the head handle's local point (caret left, bottom), then a move → the head moves and the anchor is kept. The same for the anchor handle (caret left, top) → the anchor moves and the head is kept. A mapper returning null for that point → the handle is not hit, and the touch starts the normal tap path.
- **Rich element hit.** Rich editor (`richText()` with one inline element, as `test/examples/rich-text.test.ts` sets one up) under the rotation mapper. A `pointerdown` listener sees `payload.element` with the correct local `x`/`y`.
- **Wheel.** Wheel `deltaY` 40 while mapped with `scale` 2 → `scrollTop` increases by 40, not 20.
- **No mapper.** Existing `test/editor.test.ts` (`scaled hosts`) and `test/input/*` stay green and unmodified.

## Verification

Write logs to `tmp/space-3d-20261125/space-p01-client-mapper/`.

- `npx vitest run test/view/client-mapper.test.ts > client-mapper.log 2>&1` → exit 0, all cases pass.
- `npx vitest run test/editor.test.ts test/input test/view test/board test/rich > regressions.log 2>&1` → exit 0, with no modified existing tests.
- `npx tsc --noEmit > tsc.log 2>&1` → exit 0. Sibling-only failures are handled as in the overview.
- `npx vitest run test/boundary.test.ts > boundary.log 2>&1` → exit 0.

## Done criteria

- [ ] All C1 symbols exist with the exact names. `grep -n "setClientMapper\|invalidateViewport\|handlePoint\|ClientMapper" src` shows them in the owned files.
- [ ] All listed test cases pass. Existing tests are unmodified and green.
- [ ] `git diff a78c21f -- src/types.ts src/index.ts` is additive only.
- [ ] The progress log records hashes, intents, commands, exit codes and log paths.
