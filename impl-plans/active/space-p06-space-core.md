# space-p06-space-core: `createSpace`, elements, frame loop, picking, gestures, focus and snapshots

- **Wave:** 3
- **dependsOn:** `space-p01-client-mapper`, `space-p02-math-camera`, `space-p03-connectors`, `space-p04-depth`, `space-p05-overlay`
- **Design:** §4.2–§4.3, §6 (camera API, `flyTo`), §7 (all), §8 (eligibility), §9.3 (scheduling and overlay invalidation), §10 (all), §11, §12, §14 (`space`/`picking`/`serialize` tests), D1–D13
- **writePaths:**
  - `src/space/element.ts`
  - `src/space/space.ts`
  - `src/space/index.ts`
  - `test/space/space.test.ts`
  - `test/space/picking.test.ts`
  - `test/space/serialize.test.ts`
  - `impl-plans/progress/space-p06-space-core.md`
  - `tmp/space-3d-20261125/space-p06-space-core` (artifact root)
- **sharedPaths:** none

## Intent and context

This plan composes the wave 1–2 modules into the public `emaki/space` entry (C6). A host calls `createSpace(host, options)`. It gets a scene of editable emaki editors, each placed in world space with a per-element CSS `matrix3d`, plus:

- an orbit camera with gestures and `flyTo`
- depth-ranked stacking, culling and LOD
- connectors and render layers through the lazy overlay
- frame hooks, `pick`, focus routing, events and snapshots

Follow `src/board/board.ts:createBoard` for overall structure:

- option validation and rollback on construction failure
- a shared GL created on demand (`sharedGl()`)
- `listen()` with cleanups
- note handles that do nothing once removed
- `emit` over a listener copy
- rasterization settle batching (SETTLE_MS = 140, SETTLE_BATCH = 6)
- touch tracking and `cancelEditorGesture` for pinch takeover (`board.ts:269-304`)

## Non-goals

- Never edit `src/board/**`, `src/render/**`, `src/editor.ts` or other plans' files. A defect there goes in the progress log as a blocker.
- No built-in element drag, move or resize. No inertia, `load()` method, `controls` toggle or element `data` payload.
- No mind-map concepts.
- `package.json` export, README and example are owned by p07, p10 and p08.

## File-level changes

### `src/space/element.ts`

- Export `SPACE_THEME`: `--emaki-space-*` tokens with fallbacks, using the board `token()` pattern (`src/board/note-element.ts:7`). The tokens are `bg`, `element-bg`, `element-border`, `element-radius`, `accent` and `text`.
- Export `createElementDom(doc, id): { element: HTMLElement; body: HTMLElement }`:
  - `section.emaki-space-element`, with `data-element-id`, `role="group"`, `position: absolute; left: 0; top: 0; transform-origin: 0 0; box-sizing: border-box`, border, radius, background and color from the theme.
  - `div.emaki-space-element-body` fills the content box (`position: absolute; inset: 0` inside the padding box) and is the editor host.
- Set all styles through `Object.assign(el.style, …)` (CSSOM only).

### `src/space/space.ts`

`createSpace(host, options): SpaceHandle`, implementing the exact §12 interfaces.

**Construction**

- **Validation.** Validate `minDistance`/`maxDistance`; `normalizeCamera` (C2) validates `options.camera`. Accept snapshot fields: `version`, if present, must be 1; `elements` and `connectors` use the same shapes. Duplicate element ids throw `RangeError`.
- **DOM.** Build `div.emaki-space`: `position: absolute; inset: 0; overflow: hidden; touch-action: none; user-select: none`, `tabindex = 0`, `role = application`, background from the theme. Inside it, build `div.emaki-space-elements` (`position: absolute; inset: 0; isolation: isolate`).
- **Rollback.** If any initial element or connector fails, destroy everything created so far and rethrow (board rollback).

**Elements**

- **Spec handling.** Apply the §7.1 defaults: width 240 and height 48 (minimum 16), scale 1, orientation `'billboard'`, and `quatNormalize` for quaternions. Ids are auto-generated as `element-N` without colliding with existing ids (board fix). Each editor is created with:
  - `createEditor(body, { ...options.editor, ...spec.editor, doc, readOnly, sharedGl, inputAnchor: 'host', clientMapper })`
- **Mapper per element** (§7.3):
  - `toClient` projects the local point through the element's model and the camera with `projectPoint` (C2), then adds the fresh root origin.
    - It returns null only when the point is outside `[near, far]`, which includes a depth-culled element.
    - A side-culled element keeps mapping: mappers are not bounded by the root (§7.3, §10.2).
  - `toLocal` uses `rayAt` and `rayPlane` (C2) against the element plane and converts the hit to body-local px. It returns null when the ray is parallel or the hit is outside `[near, far]`.
  - Body offset: account for `element.clientLeft/clientTop` plus padding. Read it on resize with `getComputedStyle`; in jsdom it is 0.
- **Handle.** `SpaceElement.update(patch)` validates, applies, marks dirty and emits `update`. `focus()` calls `space.focus(id)`. `remove()` destroys the editor, drops connectors referencing the element, emits `remove`, and blurs if the element was active. Handles of removed elements are inert.

**Frame loop (§4.3, §9.3)**

- **Scheduling.** `schedule()` requests one rAF on `options.editor?.frameHost ?? window`, only while something is dirty or active. An idle space schedules nothing.
- **Per frame:**
  1. Run `onFrame` hooks; remember whether any returned true.
  2. Advance `flyTo`.
  3. If the scene is dirty, compute `view`, `projection` and `viewport` matrices.
  4. For each element compute the frame (center, right/up from the orientation or the camera basis for billboards) and the corner depths. Classify each element (§7.5) as depth-culled, side-culled or displayed; the hidden flag comes from the spec.
  5. Write `transform = matrix3d(...)` only when the string changed. The value is the column-major `viewport·projection·view·model·local`, where `local` maps px to element frame units: `[(x − w/2)·s, (h/2 − y)·s, 0]`.
  6. Set `visibility` and `data-emaki-space-culled` to `"depth"`, `"side"` or nothing.
  7. Build `DepthItem`s for displayed elements and call `stackOrder` (C4). Write `z-index = 1 + rank` only when it changed.
  8. Emit at most one `camera` event per frame.
  9. If the overlay exists and is dirty (§9.3 conditions), build an `OverlayFrame` and call `overlay.draw`:
     - planes: world corners of displayed elements
     - polylines: eligible connectors, tessellated with `anchorPoint`/`tessellate`
  10. Schedule the next frame if a hook, layer, `flyTo` or gesture is active or the settle batch is pending.
- **Connector eligibility.** Skip a connector when either endpoint element is hidden or depth-culled. Side-culled endpoints still resolve (§7.5, §8).
- **Overlay lifecycle.**
  - Create the overlay on the first connector or layer; dispose it when both sets are empty.
  - `renderLayer(spec)` always marks the overlay dirty and schedules a frame, including the first layer with no connectors. It returns a disposer.
  - Disposing a layer marks dirty and schedules a frame only when connectors or other layers remain; otherwise it tears the overlay down.
  - `requestFrame()` marks the overlay dirty and schedules a frame.
  - An `onFrame` hook that returned true marks the next frame's overlay dirty.
- **LOD (§7.6).** Restart a 140ms settle timer whenever the camera or elements change. When it fires, compute for each displayed element `v = max over corners of f·s/depth` (orthographic: `f·s/distance`), quantize to `2^(round(4·log2 v)/4)` and clamp to [0.25, 4]. Call `editor.setScale(v)` on up to 6 elements per frame, active element first, and only when `v` changed.

**Root geometry (§7.2)**

- **Root size.** Cache the size from a `ResizeObserver` (when available) and from the root rect on the first frame.
- **Origin.** `readRoot()` calls `getBoundingClientRect()` once per public operation and passes the result down. No cache across operations; no microtask cache.
- **Constraint.** The root must not sit under an ancestor transform. Document it in a code comment.

**Camera API (§6)**

- `camera` returns a copy.
- `setCamera`, `orbit`, `pan` and `dolly` use C2, interrupt `flyTo`, mark dirty and schedule.
- `flyTo(to, { duration = 600, easing = easeInOutCubic })` returns a promise.
  - For `{ element }`: target = the element centre; distance defaults to `focalLength(camera, H)·element.scale`, clamped.
  - Duration 0 applies immediately and resolves true.
  - Interruption by another `flyTo`, `setCamera`, a gesture or `destroy` resolves the previous promise false.
  - Timing uses rAF timestamps.
- `project(world)` adds the fresh root origin to `projectPoint`.
- `ray(client)` subtracts the fresh root origin and calls `rayAt`. It is not bounded by the root.

**`pick(client)` (§10.2)**

1. Read the root rect once. If the point is outside it, return null.
2. Use the current `DepthItem`s and stack order, and call `pickTop` at the root-local point.
3. For the chosen element, compute the ray hit. Return `{ element, local, world, distance }`, or null if the hit is out of depth range.

**Gestures (§10.1)**

Listen on the root.

- **Wheel (capture phase).** Ctrl/Cmd+wheel dollies anywhere. A plain wheel over the active element's body is left alone. Any other wheel dollies with `exp(deltaY·0.002)` (×16 for line mode), then `preventDefault` and `stopPropagation`.
- **Mouse on the background** (target not inside `.emaki-space-element`):
  - Primary drag orbits at 0.25°/px.
  - Secondary drag or Shift+primary drag pans.
  - A press released within 8px calls `focus(null)`.
- **Middle button.** Pans from anywhere (capture, stop propagation; board pattern).
- **`contextmenu`** is prevented on the background only.
- **Touch tracking.** Track touches in the capture phase with their original target.
- **Pinch takeover.** When the second touch lands anywhere:
  1. End any space gesture.
  2. Send `cancelEditorGesture(target, id)` for each participant whose original target is inside an element.
  3. Capture both pointers on the root.
  4. Stop the second `pointerdown`.
  5. Pinch-dolly (distance ratio) and pan (midpoint).
  Stop touches beyond two. One finger on the background orbits; one finger on an element belongs to the editor.
- **`flyTo`.** Any gesture interrupts a running `flyTo`.

**Focus (§10.4)**

- **`active`.** Track it from `focusin`/`focusout` on the root (find the element containing the event target).
- **`focus(id)`** calls `editor.focus()`. `focus(null)` blurs the active editor (`document.activeElement.blur()` if it is inside the space) and focuses the root.
- **Events.** Emit `active` on change. Mark the active container with `data-emaki-space-active` and the accent border.
- **Hiding the active element.** When the active element becomes hidden or culled (either kind), call `focus(null)`.

**Events and snapshot**

- `onChange` supports `camera`, `add`, `remove`, `update` and `active`.
- `snapshot()` returns plain JSON per §11, with copies of every array. `JSON.parse(JSON.stringify(s))` must equal `s`.
- `destroy()`:
  - cancels the rAF, timers and listeners
  - resolves a pending `flyTo` with false
  - destroys editors, disposes the overlay
  - disposes the owned `SharedGl` (not a supplied one), removes the root and restores host positioning, as the board does

### `src/space/index.ts`

Export `createSpace` and all §12 and C6 types. Re-export `createSharedGl` and `type SharedGl` from `../render/shared-gl`.

## Pitfalls

- **`matrix3d` column order.** It takes the 16 values column-major (the same order as the `Float64Array`). Test it against `projectPoint`.
- **Write only on change.** Never write `transform` or `z-index` when unchanged. Tests count writes, and this is a performance invariant.
- **Body-local coordinates.** Mappers must use the body's local coordinates, not the container's.
- **No editor re-rendering on camera moves.** Do not call `editor.notifyMoved()` or force editor frames on every camera move.
- **No editors in culling decisions.** Do not create editors lazily, and do not destroy editors for culling. Culling only toggles visibility.
- **Touch takeover.** It must not depend on where the second finger lands (SPACE-D06).
- **Zero cost when unused.** No overlay is created and no GL calls are made when there are no connectors and no layers.
- **Strict CSP.** No `innerHTML` and no style strings.

## Test cases

### Shared setup

The setup follows `test/board/board.test.ts:5-15`:

- manual `frameHost` with `step(time)`
- `editor: { gl: recordingGL().gl, frameHost, createCanvas: rasterizer().createCanvas }`
- `sharedGl`: a `wrapSharedGl` over the same recording GL, so the overlay is exercised
- the root's `getBoundingClientRect` stubbed to an 800×600 rect at (100, 50)
- `offsetWidth`/`offsetHeight` of element bodies stubbed to the element size

### `test/space/space.test.ts`

**Elements and stacking**

- **Lifecycle.** Add, update and remove elements: events fire, handles become inert after removal, and auto ids skip existing `element-N` ids.
- **Removal drops connectors (design §8).** Set up connectors A→B and B→C, then call `removeElement('B')`. Repeat in a second variant with B's `handle.remove()`. In both variants:
  - `space.connectors` contains no connector that references B.
  - The next overlay pass draws no polyline for those connectors (count the connector-program draws in the recording GL).
  - A later `setConnectors` that doesn't reference B does not throw.
- **Transform.** For an element at the origin, parsing `matrix3d(...)` and applying it to the local corner (0, 0) equals `project(world corner)` minus the root origin, within 1e-6.
- **Stacking.** Two overlapping billboards at different depths → the nearer one has the higher `z-index`. After `orbit(180, 0)`, the order reverses. `z-index` equals `1 + rank` from `stackOrder`.
- **Depth culling.** With near 10 and far 2000:
  - an element beyond far → `data-emaki-space-culled="depth"`
  - an element straddling far → `"depth"`
  - an element straddling near → `"depth"`
  - an in-range element → displayed
  Repeat in orthographic mode.
- **Prepass membership (design §7.5).**
  - Fixture: one connector or layer so the overlay exists, plus one displayed element, one depth-culled element, one side-culled element and one `hidden: true` element.
  - Expected: the overlay prepass draws planes only for the displayed element. Observe this through recording-GL calls: the prepass `drawArrays` vertex count is 6 per plane, so 6 here. Do not add any public API for test observation.
  - Showing the hidden element again, or moving the culled element back into range, raises the prepass count accordingly.

**LOD**

- After 140ms of quiet, `setScale` is called with the quantized `v` (assert with a spy on the editor handle or on `CanvasRenderer.setViewport` dpr). At most 6 per frame, active element first.

**Input under the 3D transform**

- **Pointer-to-caret.** A billboard and an element with a quaternion rotation of 30° about Y. `pointerdown` on the element's canvas at `toClient(local point of character 3)` → that editor's `selection.main.head` is 3, and it becomes `active`.
- **Textarea.** After clicking, the textarea is positioned inside the body at `localCaret` (`style.left`/`top`).
- **Gestures:**
  - background mouse drag of 40px → yaw changes by 10
  - Shift+drag → target changes and yaw does not
  - wheel on the background → distance changes and the event is `defaultPrevented`
  - Plain wheel over the active element's body (doc taller than the element, e.g. 40 lines) → `space.camera.distance` is unchanged. The space neither calls `preventDefault` nor stops propagation, so the editor's own wheel handler runs and `editor.scrollTop` increases. The editor's handler calling `preventDefault` itself is existing behavior (`src/view/view-host.ts` wheel listener) and is expected; see the amendment below.
  - Ctrl+wheel over the active element's body → the space dollies and stops propagation, so `editor.scrollTop` is unchanged.
- **Pinch takeover, order 1.** Touch A on an element body, then touch B on the background. The editor canvas receives `pointercancel` for A; moving B pans or zooms; releasing both causes no selection change and no focus.
- **Pinch takeover, order 2.** B on the background first, then A on an element → same outcome. A single touch tap on an element still places the caret.

**Focus and scheduling**

- **Focus routing.** `focus(id)` makes the element active and emits `active`. `focus(null)` focuses the root. Hiding the active element → `active` becomes null.
- **Idle.** After settle, `frameHost` has no pending callbacks.
- **`onFrame` continuation.** A hook returning true twice, then false → exactly 3 hook calls, then idle.
- **Layer refresh (§9.3).** Static camera; a layer draws "blue" and returns false. Change the captured color to "red" and call `requestFrame()` → exactly one more layer draw, seeing "red", then idle.
- **Layer membership with a connector.** A persistent connector exists. `renderLayer(marker)` → the marker draws on the next frame without `requestFrame`. Disposing it → one redraw without the marker while the connector still draws. Then idle.
- **First layer only.** No connectors and no layers. `renderLayer(marker)` creates the overlay canvas and draws the marker in exactly one pass, then idle. Disposing it removes the overlay canvas and schedules nothing.
- **Side culling.** An element projected entirely at root-local x 850..890 in an 800px-wide root, connected from a visible element (this is the design's 650..690-in-600px fixture, scaled to the test root):
  - Its box is outside the root, so it is `data-emaki-space-culled="side"` and the connector still draws: the overlay polylines include it.
  - The same connector to a hidden element → excluded.
  - The same connector to a depth-culled element → excluded.

**Cost when unused and `flyTo`**

- **Zero cost.** A space with no connectors and no layers → no `.emaki-space-overlay` in the DOM, and no overlay GL calls (no `createFramebuffer` in the recording).
- **`flyTo`:**
  - `flyTo({ element })` resolves true after the duration (stepping frame times), with the target at the element centre and distance `f·scale`.
  - A second `flyTo` started midway → the first resolves false.
  - A gesture interrupts → resolves false.
  - `destroy` → resolves false.

### `test/space/picking.test.ts`

- **Stack consistency.** Using the §7.4 counterexample built from real elements (orthographic camera, element A rotated so its depth varies along x, element B parallel to the screen), `pick` at the overlap returns A, and A's `z-index` is greater than B's. Run once with `far = 100000` and once with `far = 1e9`.
- **Tie and cycle.** For the tie and cycle fixtures, `pick` returns the element with the highest `z-index` at that point.
- **Not pickable.** Background → null. Hidden, depth-culled and out-of-range elements → not picked.
- **Rotated element.** For an element rotated 30° about Y, `pick(...).local` matches the local point used to compute the client point, within 1e-6.
- **Mapper round trip.** `toLocal(toClient(p))` returns `p`. Both return null outside the depth range.
- **Root clip (SPACE-D10).** An element spanning root-local x −30..30 and y 180..220:
  - `pick` at root-local (10, 200) → hit
  - `pick` at (−10, 200) → null
  - `ray()` at (−10, 200) is still returned, and the element's mapper `toLocal` still maps that client point
- **Same-callback move (SPACE-D08).** In one synchronous test body: `project(target).y === 50 + 300`. Change the stubbed root rect top from 50 to 150, then `project(target).y === 150 + 300`, and `pick` at the new centre returns the same element. No `await`, resize or `pointerdown` in between.

### `test/space/serialize.test.ts`

- **Round trip.** `snapshot()` → `JSON.parse(JSON.stringify(...))` → `createSpace(host2, snapshot)` → `snapshot()` is deep-equal, covering the camera, elements (including the quaternion, hidden flag, `readOnly` and `doc`) and connectors with defaults filled.
- **Validation errors.** Each of these → `RangeError`, and the host has no leftover children (rollback):
  - `version: 2`
  - duplicate element ids
  - an unknown connector element
  - `camera.near` 0
  - a non-finite position
- **Owned GL cleanup.** `destroy` disposes an owned `SharedGl` (spy on its `dispose`) and does not dispose a supplied one.

## Verification

Write logs to `tmp/space-3d-20261125/space-p06-space-core/`.

- `npx vitest run test/space > space-all.log 2>&1` → exit 0. All of `camera`, `connectors`, `depth`, `overlay`, `space`, `picking` and `serialize` pass.
- `npx vitest run test/board test/editor.test.ts test/view > regressions.log 2>&1` → exit 0.
- `npx tsc --noEmit > tsc.log 2>&1` → exit 0.
- `npx vitest run test/boundary.test.ts > boundary.log 2>&1` → exit 0.

## Done criteria

- [ ] `src/space/index.ts` exports every §12 and C6 name. `grep -n "export" src/space/index.ts` is recorded in the progress log.
- [ ] Every test case above passes. The SPACE-D01 to D10 fixtures are named in test titles, for example `'SPACE-D06 pinch takeover: element then background'`.
- [ ] No edits outside the writePaths. `git status --porcelain` is recorded.
- [ ] The progress log is complete.

## Amendment 2026-11-25 (blocked-wave-scope-or-contract, round 1)

**Blocker** (checkpointAmendment, wave-003, paths `src/view/view-host.ts` and `test/space/space.test.ts`). The previous test bullet required a plain wheel over the active editor body to stay "not prevented". The editor's existing wheel handler in `src/view/view-host.ts` (accepted p01 code, unchanged since a78c21f in this respect) always calls `preventDefault` when it scrolls. So that assertion contradicted existing behavior that is outside p06 scope.

**Decision.** This clarifies the acceptance criterion only. There is no ownership change and no design change.

- **Intended behavior.** Design §10.1 says "a plain wheel over the active element's body is left to its editor". That means the *space* must not consume the event: no space-side `preventDefault`, no `stopPropagation`, no camera change. It does not mean the event must stay unprevented after the editor handles it. The editor scrolling and preventing default is the intended result.
- **Contract for `src/space/space.ts`.** On a capture-phase wheel at the root, when the target is inside the active element's body and neither Ctrl nor Meta is held, return immediately without touching the event. In every other case, dolly, then call `preventDefault` and `stopPropagation`.
- **Required test** (replaces the old bullet in `test/space/space.test.ts`): see the two wheel bullets above. Assert that the camera is unchanged and `editor.scrollTop` increased. Do not assert `defaultPrevented === false`. The Ctrl+wheel case must show a dolly and an unchanged `editor.scrollTop`.
- **Paths.** `src/view/view-host.ts` stays **out of scope** for p06 and must not be edited. Its wheel behavior is correct and accepted. No extra paths are authorized; p06 `writePaths` are unchanged.
- **Remaining work is still required.** The resumed worker must still complete and verify every other case in the test list above. Its earlier progress log named these as unverified:
  - matrix3d equivalence
  - reverse-orbit stacking
  - near/far culling
  - LOD batching
  - caret and textarea mapping
  - the remaining gestures
  - settled idle
  - persistent-connector layer membership
  - mapper round trips
  - cycle picking
  - owned-GL disposal

  The removal-drops-connectors and prepass-membership cases are also still required. None of these are relaxed by this amendment.
- **Resume criterion.** `npx vitest run test/space > tmp/space-3d-20261125/space-p06-space-core/space-all.log 2>&1` exits 0 with every listed case present. The regression, tsc and boundary gates stay green.
