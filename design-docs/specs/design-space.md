# Design: 3D spatial scene (`emaki/space`) and editor client mappers

**Status.** Draft for implementation (revision 4). Revision 4 separates layer registration from disposal in §9.3 (SPACE-D07, comm-021283). Revision 2 addressed design-review findings SPACE-D01 to SPACE-D08 (comm-021279). Revision 3 addresses the follow-ups on SPACE-D01, D07 and D08 and the new findings SPACE-D09 and D10 (comm-021281). §19 and §19.1 record where each one is resolved.

**Scope.** Generic, opt-in primitives that let a host build a 3D scene of editable emaki text elements, and one proof example (an interactive 3D mind map) built only on public APIs:

- one editor addition: `EditorOptions.clientMapper` / `EditorHandle.setClientMapper` (§5)
- a new public entry `emaki/space` (`src/space/`): camera, world-space elements, depth ordering, scale-aware rasterization, connectors, an overlay render pass with host render layers, per-frame hooks, ray-cast picking, focus routing and serialization (§6 to §11)
- `examples/mind-map-3d`, tests, README (§13, §14)

**Non-goals.** emaki does not gain a mind-map (or graph) data model, a tree or graph layout algorithm, mind-map commands or key bindings, built-in element drag/move/resize gestures in 3D, multi-selection, intersecting-plane sorting, DOM element content other than an emaki editor, or a WebGL 3D engine (meshes, lighting, textures). `emaki/board` is not changed.

## 1. Baseline (HEAD a78c21f)

| Area | Current behavior | Gap for a 3D scene |
| --- | --- | --- |
| Board (`src/board/board.ts`, `design-board.md`) | 2D world element with `transform: scale()`; notes are DOM sections hosting editors through one `SharedGl`. | No depth, rotation or perspective; no camera; no connectors (an explicit board non-goal). |
| Shared GL (`src/render/shared-gl.ts`) | One WebGL2 context (`depth: false`) and one glyph atlas keyed by raster scale; `begin(width, height)` + `presenter(target)` hand a frame to any canvas. | Reusable as is. A depth-tested pass needs its own framebuffer inside that context. |
| Coordinate bridge (`src/view/view-host.ts:28-55,143-151`) | Client → layout conversion is `rect origin + (client − origin) / scale`, with `rect` from `getBoundingClientRect()`. | Wrong under any non-uniform transform (rotation, perspective): the bounding rect is the projected box and the mapping is a homography, not a scale. |
| Viewport measurement (`src/render/frame.ts:182-188`) | `getBoundingClientRect()` divided by `scale`. | Under a 3D transform this is the projected box, not the layout size. |
| Pointer autoscroll (`src/input/pointer.ts:127-140`) | Overflow tested against the canvas client rect. | Same problem. |
| Rich element hit (`src/editor.ts:106-111`) | `(clientX − left) / scale`. | Same problem. |
| Hidden input (`src/input/accessibility.ts:50-57,108-112`) | `inputAnchor: 'host'` positions the textarea inside the host at the local caret. | Already correct under a transformed host: the textarea is transformed with the host, so its client box (which anchors the IME window) lands on the projected caret. |
| Plugin render layers (`src/types.ts` `RenderLayerSpec`) | 2D canvas per editor. | Per-editor only; no scene-level 3D layer or frame hook. |

The test baseline is 1814 (commit a78c21f message, vitest 1814/1814). It could not be re-measured in the design sandbox: `npm test` was denied by the permission mode. Implementation step V0 (§16) measures and records it before any edit.

## 2. Goals

1. Hosts place multiple editable emaki editors at 3D world positions (billboarded or with a fixed orientation) and view them through a perspective or orthographic camera.
2. The camera orbits, pans and zooms by pointer, wheel and touch, and programmatically, including an animated `flyTo` that can target an element.
3. Text stays crisp: each element is re-rasterized from the shared atlas at its projected scale once the camera settles. Elements are depth ordered.
4. Clicking an element through the camera focuses it and places the caret exactly; typing, selection and IME work in the focused element.
5. Hosts draw connectors between elements (straight or cubic, host colors and widths) with correct occlusion against element planes, and add custom WebGL render layers and per-frame hooks.
6. Hosts serialize and restore camera, elements and connectors as plain JSON.
7. Nothing changes for code that does not use these features: no `clientMapper` means today's arithmetic, and `emaki/space` is a separate entry that is not imported by the core or the board.

## 3. Primitive inventory (generic vs host)

| Primitive | Why it is generic | Intentionally left to the host |
| --- | --- | --- |
| `ClientMapper` editor option (§5) | Any host that applies a transform other than a uniform scale (rotation, skew, perspective, a 3D scene, a VR panel) needs client ↔ local mapping for hit testing and caret geometry. Not 3D-specific. | Computing the mapping when the editor is used outside `emaki/space`. |
| Camera with orbit/pan/dolly, `flyTo`, perspective/orthographic, `project`/`ray` (§6) | Every 3D viewer (graphs, timelines, spatial boards) needs a camera; orbit-about-target is the common default. | Camera paths, constraints beyond min/max distance, choosing when to fly. |
| World-space elements: position, `'billboard'` or quaternion orientation, size, world scale, hidden flag (§7) | A positioned, sized, editable text plane is the unit of any spatial text UI. `hidden` lets hosts hide content without unmounting editors (keeps undo history). | What elements mean, their layout, their CSS styling and their size policy (for example auto-sizing to text). |
| Depth ordering, culling and scale-aware rasterization (§7.4 to §7.6) | Rendering correctness and crispness for any scene. | — |
| Connectors: anchors on elements or world points, straight or cubic with host tangents, color, width (§8) | Edges between spatial items appear in graphs, mind maps, flow diagrams and timelines. No routing policy is built in. | Which elements connect, tangents/routing, semantics. |
| Overlay render layers with camera matrices and frame hooks (§9) | Grids, highlights, particles and animated transitions are host-specific visuals that need the scene's camera and depth. | All drawing inside a layer; all animation logic. |
| Picking (`pick(client)`), focus routing (`focus(id)`, `active`, events) (§10) | Hosts need to know what is under the pointer and which element has the keyboard. | Navigation shortcuts between elements, commands. |
| Snapshot/restore (§11) | Persisting a scene and a viewpoint is needed by every host. | The host's own model; reattaching languages and plugins. |

Mind-map specifics (tree model, layout, node styling, add/delete/collapse commands, shortcuts, save format) live only in `examples/mind-map-3d` (§13).

## 4. Architecture and module ownership

### 4.1 Rendering model (decision D1)

Elements stay real DOM: each element is an absolutely positioned container hosting an unmodified emaki editor that renders through the space's `SharedGl` (as board notes do). The space gives each container a CSS `matrix3d` that is the element's full projection (viewport × projection × view × model × local), so the browser projects the editor canvas, the hidden textarea, widgets and render-layer canvases together, and native event targeting already finds the element under the pointer. There is no `transform-style: preserve-3d`: every element is flattened individually and stacked by an explicit `z-index` computed from view depth (§7.4), which is deterministic across browsers and testable in jsdom.

Connectors and host layers draw into one transparent overlay canvas above the elements (`pointer-events: none`). The overlay pass first writes every displayed element's quad into a depth buffer (color writes off), then draws connectors and layers depth-tested against it, so a connector behind an element is hidden and one in front of it is drawn over it (§9.1). Both the CSS matrices and the overlay's WebGL matrices come from the same camera math (§6), so they line up exactly.

Rejected: compositing editor frames as textured quads in a single WebGL scene. It needs editors to render into textures (a renderer target change), loses DOM widgets, rich element content and render-layer canvases, and needs a new IME placement path. Rejected: `preserve-3d` with browser sorting (engine-specific plane splitting, untestable in jsdom). Rejected: a 3D mode inside `emaki/board` (its 2D model, gestures and pixel snapping would have to branch everywhere; risk to the unchanged board).

### 4.2 Files

| File | Owns |
| --- | --- |
| `src/types.ts` | `ClientPoint`, `ClientMapper` types |
| `src/core/editor-core.ts` | Optional bridge method `handlePoint(pos, end)` (§5 item 9) |
| `src/view/view-host.ts` | Mapper-aware client ↔ local conversion (`toLocal`, `toClient`), `handlePoint`, `setClientMapper` |
| `src/render/frame.ts` | Layout-size measurement when a mapper is set; public `invalidateViewport()` |
| `src/input/pointer.ts` | Autoscroll overflow in local coordinates when a mapper is set; handle hit test through `handlePoint` |
| `src/editor.ts` | `clientMapper` option, `setClientMapper`, separate coordinate and raster scale while mapped, rich element hit through `ViewHost.toLocal` |
| `src/index.ts` | Export the `ClientMapper`/`ClientPoint` types |
| `src/space/math.ts` | Vec3/quaternion/mat4 helpers (column-major `Float32Array`/number arrays), lookAt, perspective, orthographic, invert, ray-plane intersection |
| `src/space/camera.ts` | `SpaceCamera` validation/normalization, eye position, matrices, focal length, orbit/pan/dolly math, `flyTo` interpolation |
| `src/space/connectors.ts` | Anchor resolution and tessellation (pure geometry) |
| `src/space/depth.ts` | Depth-range test, projected-quad overlap, pairwise front/back, stack order, stack-consistent pick (pure geometry, §7.4, §10.2) |
| `src/space/gl-state.ts` | `resetSharedGlState(gl)`: restores the shared-context baseline (§9.4) |
| `src/space/overlay.ts` | Overlay canvas, framebuffer, element depth prepass, connector program, layer invocation, blit + present, context loss |
| `src/space/element.ts` | Element DOM (container + body), theme tokens |
| `src/space/space.ts` | `createSpace`: element registry, frame loop, transforms, depth order, culling, LOD settle, mappers, gestures, picking, focus, events, snapshot |
| `src/space/index.ts` | Public exports of `emaki/space` |
| `package.json` | `"./space": "./src/space/index.ts"` export |
| `scripts/bundle-size.mjs` | `./space` entry |

### 4.3 Frame data flow

A space frame runs only when something is dirty or active (§9.3). One frame:

1. Call `onFrame` hooks (hosts may move elements or the camera).
2. Advance a running `flyTo`.
3. If the camera, root size or any element changed: compute view/projection; for each element compute the model matrix (billboards use the camera basis), apply the depth-range test (§7.5), write the `matrix3d` string only when it changed, recompute the stack order (§7.4) and write `z-index` only for elements whose rank changed. Emit at most one `camera` event.
4. If the overlay exists and the overlay is dirty (§9.3): run the overlay pass (§9.1).
5. If the camera stopped moving, (re)start the 140ms settle timer for rasterization (§7.6).

Editors keep their own frame schedulers. A camera move does not re-render any editor: only CSS transforms and the overlay change.

## 5. Editor addition: `ClientMapper` (core)

```ts
export interface ClientPoint { x: number; y: number }
export interface ClientMapper {
  /** Client (viewport CSS px) point → host-local, unscaled layout px with the origin at the host's top-left corner; null when the point does not map onto the host. */
  toLocal(client: ClientPoint): ClientPoint | null;
  /** Host-local layout px → client px; null when the point is not visible (for example behind a camera). */
  toClient(local: ClientPoint): ClientPoint | null;
}
EditorOptions.clientMapper?: ClientMapper
EditorHandle.setClientMapper(mapper: ClientMapper | null): void
```

When a mapper is set (and only then):

1. `ViewHost` does not read `getBoundingClientRect()`; the layout viewport's `left`/`top` are 0, so layout coordinates are host-local.
2. `posAtCoords`/`hitAt` convert through `mapper.toLocal`; a null result means no hit.
3. `coordsAtPos` (and so `PluginHost.coordsAtPos` and the `'viewport'` input anchor) returns the axis-aligned client bounding box of the four mapped corners of the local rect, or null if any corner maps to null. For an element parallel to the screen (billboards, §7.2) this box is exact; for rotated elements it is the enclosing box, and client-rect round trips such as PageUp/PageDown (`src/input/keyboard.ts:122-125`) are approximate.
4. Coordinate scale and raster scale are kept separately. The editor stores a coordinate scale (from `options.scale` and from `setScale` calls made while no mapper is set) and a raster scale. While a mapper is set, conversions and wheel deltas ignore the coordinate scale (wheel applied 1:1), and `setScale(v)` changes only the raster scale (`setScale(v, { rasterize: false })` is then a no-op); the stored coordinate scale and `ViewHost`'s scale are not touched. `EditorHandle.scale` keeps returning the coordinate scale. This is how `emaki/space` controls crispness.
5. `FrameScheduler` measures the host with `offsetWidth`/`offsetHeight` (untransformed layout size) instead of the scaled bounding rect.
6. Pointer autoscroll compares `toLocal(pointer)` with `[0, width] × [0, height]`.
7. The rich element hit in `src/editor.ts` uses the same `ViewHost.toLocal`.
8. Attaching or removing a mapper (`setClientMapper`) marks the input position dirty, invalidates `ViewHost`'s cached rect, calls `FrameScheduler.invalidateViewport()` (marks the viewport measurement dirty and requests a frame), and invalidates text, so the next frame re-measures with the right rule and re-renders without a resize event. On removal, conversions resume with the retained coordinate scale, and the raster scale is reset to the coordinate scale (restoring today's invariant that both match unless `rasterize: false` was used).
9. Touch selection handles: `EditorCore`'s bridge gains an optional `handlePoint(pos, end)` returning the client point of the handle anchor, which is the same local point the renderer draws the handle at (`src/render/decoration-pass.ts:172-175`: caret left, bottom for the head and top for the anchor). `ViewHost` implements it with `mapper.toClient(localPoint)` when a mapper is set, and from the client rect exactly as `PointerController.hitHandle` does today otherwise. `hitHandle` uses `handlePoint` with the existing 14px threshold. A null point means that handle is not hit.

Without a mapper, every path above behaves as today (a single null check; `setScale` updates coordinate and raster scale together as now). `inputAnchor: 'host'` stays the way to keep the hidden textarea (and therefore the IME candidate window) on the caret under a transform.

## 6. Coordinates and camera (`src/space/math.ts`, `src/space/camera.ts`)

**World.** Right-handed, +Y up, +Z toward the default viewer. Units are arbitrary; an element's `scale` converts its CSS pixels to world units (§7.1).

**Camera state** (all angles in degrees, JSON-safe):

```ts
interface SpaceCamera {
  projection: 'perspective' | 'orthographic';
  target: Vec3;        // orbit centre
  distance: number;    // eye–target distance, clamped to [minDistance, maxDistance]
  yaw: number;         // around +Y, normalized to (-180, 180]
  pitch: number;       // clamped to [-89, 89]
  fov: number;         // vertical field of view, [1, 170]
  near: number; far: number; // 0 < near < far
}
type Vec3 = [number, number, number]; type Quat = [number, number, number, number]; // x, y, z, w
```

Defaults: perspective, target `[0,0,0]`, distance 1200, yaw 0, pitch 0, fov 45, near 10, far 100000. `SpaceOptions.minDistance` (default 50) and `maxDistance` (default 50000). Non-finite values, `near >= far`, or out-of-range `fov` throw `RangeError` naming the field.

**Matrices.** `eye = target + distance · (cos p · sin y, sin p, cos p · cos y)`; `view = lookAt(eye, target, +Y)`. Perspective uses the WebGL convention (NDC z in −1..1) with aspect = root width / height in CSS px. Orthographic uses `halfHeight = distance · tan(fov/2)`, `halfWidth = halfHeight · aspect`, so switching projection keeps the framing at the target. The viewport matrix maps NDC to root-local CSS px (`x = (ndcX + 1)/2 · W`, `y = (1 − ndcY)/2 · H`). The focal length is `f = (H/2) / tan(fov/2)`: an element with scale `s` at view depth `z` shows `f · s / z` client px per local px (orthographic: `f · s / distance`).

**Camera API.**

- `camera` (a copy), `setCamera(patch)` (validated, applied next frame, interrupts `flyTo`).
- `orbit(dYaw, dPitch)`, `pan(dx, dy)` (screen px; moves the target in the camera plane by `dx · 2 · distance · tan(fov/2) / H` world units per px, so the point at target depth follows the pointer), `dolly(factor)` (`distance *= factor`, clamped).
- `flyTo(to, options?) → Promise<boolean>`, where `to` is `Partial<SpaceCamera>` or `{ element: id; distance?: number }`. Options: `duration` ms (default 600; 0 applies immediately) and `easing(t)` (default ease-in-out cubic). Target and fov interpolate linearly, distance logarithmically, yaw along the shorter arc, and pitch linearly. `projection` switches at the start. For an element: target = the element's world centre, yaw/pitch unchanged, and distance defaults to `f · element.scale` (the distance at which the element renders 1:1), clamped. The promise resolves true when finished and false when interrupted by another `flyTo`, `setCamera`, a user gesture, or `destroy`. Timing uses frame timestamps (deterministic with an injected frame host).
- `project(world) → { x, y, depth } | null` (client px; `depth` is the view-space depth along the camera axis; null when `depth` is outside `[near, far]`, in both projections) and `ray(client) → { origin: Vec3; direction: Vec3 }` (unit direction; in orthographic mode the origin is on the near plane and the direction is the camera axis).

## 7. Elements (`src/space/element.ts`, `src/space/space.ts`)

### 7.1 Spec and handle

```ts
interface SpaceElementSpec {
  id?: string;                         // auto `element-N`, never colliding with existing ids
  position: Vec3;                      // world position of the element's centre
  orientation?: 'billboard' | Quat;    // default 'billboard'; quaternions are normalized, zero length throws
  width?: number; height?: number;     // CSS px, default 240 × 48, minimum 16 × 16
  scale?: number;                      // world units per CSS px, default 1, > 0
  hidden?: boolean;                    // default false
  readOnly?: boolean;
  doc?: string;
  editor?: SpaceEditorOptions;         // merged over SpaceOptions.editor
}
type SpaceEditorOptions = Omit<EditorOptions, 'doc' | 'scale' | 'sharedGl' | 'inputAnchor' | 'clientMapper'>;
interface SpaceElement {
  readonly id: string; readonly element: HTMLElement; readonly editor: EditorHandle;
  readonly position: Vec3; readonly orientation: 'billboard' | Quat; readonly width: number; readonly height: number;
  readonly scale: number; readonly hidden: boolean;
  update(patch: Partial<Pick<SpaceElementSpec, 'position' | 'orientation' | 'width' | 'height' | 'scale' | 'hidden'>>): void;
  focus(): void; remove(): void;
}
```

Handles do nothing once removed (board behavior). The space creates each editor with `sharedGl`, `inputAnchor: 'host'` and the element's `clientMapper`. As on the board, objects in `SpaceOptions.editor` are shared by all elements, so stateful plugins and languages go per element.

Local pixel `(x, y)` (origin top-left, y down) maps to world `position + R · [(x − w/2) · s, (h/2 − y) · s, 0]`, where `R` is the quaternion's rotation or, for billboards, the camera basis (right, up, toward the eye).

### 7.2 DOM and styling

```
div.emaki-space            (root: absolute inset 0, overflow hidden, touch-action none, user-select none, tabindex 0, role application)
  div.emaki-space-elements (absolute inset 0, isolation isolate)
    section.emaki-space-element  (data-element-id, role group; absolute at 0,0, transform-origin 0 0, width/height px, box-sizing border-box)
      div.emaki-space-element-body (editor host, fills the content box)
  canvas.emaki-space-overlay (created lazily, absolute inset 0, pointer-events none)
```

Styles use the CSSOM only (strict CSP, board D5). Theme tokens: `--emaki-space-bg`, `--emaki-space-element-bg`, `--emaki-space-element-border`, `--emaki-space-element-radius`, `--emaki-space-accent` (border of the active element, which also carries `data-emaki-space-active`) and `--emaki-space-text`. Hosts may style containers further (padding, borders, classes). The mapper accounts for the body's untransformed offset inside the container (border + padding), re-read when the element is resized.

The space root itself must not sit under an ancestor CSS transform (documented constraint). Element transforms are root-local, so display never depends on the root's client position. Client-space work (`project`, `ray`, `pick`, the element mappers called by editors during input events and `coordsAtPos`) reads the root's client rect fresh with `getBoundingClientRect()` once per operation; there is no cache across operations. Within one operation the read is reused for every point (all quads in one `pick`, both points of one `ray`). Each mapper call is its own operation; the four corner calls of one `coordsAtPos` run synchronously with no host code in between, so they see the same rect, and after the first read layout is clean, so the later reads do not reflow. A position-only move of the root (for example a sibling growing above it) is therefore picked up by the next operation, even within the same synchronous callback, without a resize, scroll, `pointerdown` or frame loop. Only the root size is cached (from a `ResizeObserver`), because the projection depends on it.

### 7.3 Element transform and mapper

Each displayed element gets `transform: matrix3d(M)` with `M = viewport · projection · view · model · local`. Its mapper:

- `toClient(local)` applies `M` with the perspective divide and adds the root's client origin; null when the point's view depth is outside `[near, far]`.
- `toLocal(client)` intersects `ray(client)` with the element plane and converts the hit to local px; null when the ray is parallel to the plane (|dir · n| < 1e-6) or the hit's view depth is outside `[near, far]`.

### 7.4 Depth ordering (stack order)

A single DOM stack decides both what is visible and which editor native events target, so `pick` follows the same stack (§10.2). The stack order of displayed elements (`src/space/depth.ts`) is:

1. For every pair whose projected quads (convex polygons in root-local px, after the screen-box rejection test) overlap with positive area, take the centroid of their intersection polygon and compute each element's view depth at that screen point by intersecting the camera ray with its plane. The element with the smaller depth must be above the other. Depths are compared in float64 with a tolerance based on their own magnitude, not on the clipping range: if `|dA − dB| ≤ 1e-9 · max(1, |dA|, |dB|)`, there is no constraint (a tie). Changing `near` or `far` therefore never changes the stack order of in-range elements.
2. Topologically sort the resulting "above" graph. Among the elements that are ready, the farthest centre depth is placed first (lowest); remaining ties go by insertion order (earlier lower). If a cycle remains, the farthest-centre element of the cycle is placed next, which breaks it.
3. `z-index = 1 + rank`. Only changed values are written. The order is recomputed when the camera, the root size, or any element's position, orientation, size, scale or visibility changes.

For quads that do not intersect, one is in front of the other over their whole shared projection (a flip inside the overlap would mean the planes cross there), so one sample decides the pair. Display, native targeting, `pick` and the overlay's per-pixel depth then agree. Example: in orthographic projection, A spans x = −100..100 with view depth `1000 − 0.5x` and B spans x = 70..90 at depth 980 with overlapping y. At the overlap centroid x = 80, A's depth is 960, so A is above B, although B's centre (980) is nearer than A's (1000). The result is the same for `near = 10` with `far = 100000` (default) and with `far = 1e9` (the gap of 20 is far above the tolerance of about 1e-6). Ties (coplanar overlap) fall back to centre depth and then insertion order, and `pick` returns whichever is on top. Limitation (§17): intersecting planes and cyclic overlaps cannot be represented by one DOM stack; they get the deterministic order above, and `pick` still matches what is displayed and targeted. The cost is O(n²) pair tests with screen-box rejection, paid only when the order inputs change. The active element is not raised.

### 7.5 Depth range, culling and hiding

The same whole-element rule applies in both projections and to every consumer. An element is in range when all four corners have view depth in `[near, far]`. Three states take an element off screen, and they differ only in what connectors may do:

- Depth culled (out of range, even partly, at either plane): `visibility: hidden`, `data-emaki-space-culled="depth"`, not picked, not in the overlay prepass, its mapper returns null, and connectors anchored to it are not drawn.
- Side culled (in range, but its projected box does not intersect the root): `visibility: hidden`, `data-emaki-space-culled="side"`, not picked and not in the prepass (it covers no visible pixel). Its anchors still resolve, and connectors to it are drawn and clipped at the viewport by the overlay, so a link stays visible up to the edge of the scene.
- Hidden (`hidden: true`): `visibility: hidden` (layout and editor state are kept, so a reshown element does not re-layout from 1×1), not picked, not in the prepass, and connectors anchored to it are not drawn.

`project` and the mappers use the same `[near, far]` bound (§6, §7.3), and point-anchored connector geometry is clipped per pixel by the same projection. A `visibility: hidden` element cannot keep focus (the HTML focus fixup rule), so when the active element is culled (either kind) or hidden the space calls `focus(null)`: the root keeps the keyboard and `active` becomes null. Hosts that want to keep editing call `flyTo({ element })` first.

### 7.6 Scale-aware rasterization (LOD)

During camera motion nothing is re-rasterized; the compositor scales the existing canvas. 140ms after the camera and elements stop changing, each displayed element's projected scale is computed as the largest of `f · s / depth` over its four corners (orthographic: `f · s / distance`), quantized to quarter octaves (`2^(round(4·log2 v)/4)`) and clamped to [0.25, 4]. Elements whose raster scale changed get `editor.setScale(v)`, six per frame, active element first (board constants). Because a mapper is set, this changes only the raster scale (§5 item 4). The shared atlas already keys cells by raster scale (board D1). A new or reshown element starts at its last raster scale (1 for new elements) and joins the next settle.

## 8. Connectors (`src/space/connectors.ts`, drawn by `overlay.ts`)

```ts
type SpaceAnchor = { element: string; at?: [number, number] } | { point: Vec3 };
interface SpaceConnectorSpec {
  id?: string;                                     // auto `connector-N`
  from: SpaceAnchor; to: SpaceAnchor;
  curve?: 'straight' | { tangents: [Vec3, Vec3] }; // default 'straight'
  color?: Rgba;                                    // default [0.63, 0.68, 0.75, 1] (emaki Rgba, 0..1)
  width?: number;                                  // CSS px on screen, default 2, (0, 32]
}
space.setConnectors(specs: readonly SpaceConnectorSpec[]): void; // replaces the whole set
space.connectors: readonly SpaceConnectorSpec[]                    // copies with id, curve, color and width filled
```

- `at` is the anchor in normalized element-local coordinates (`[0,0]` top-left, `[1,1]` bottom-right, default `[0.5, 0.5]`); it follows the element's orientation, so billboard anchors move with the camera.
- A cubic curve is a Bézier with control points `p0 + t0` and `p1 − t1`. There is no default tangent policy; the host supplies tangents.
- Tessellation: straight = 1 segment; cubic = 24 uniform-`t` segments.
- An element anchor referencing an unknown id throws `RangeError` from `setConnectors`. Removing an element drops the connectors that reference it. A connector with a hidden or depth-culled endpoint element is not drawn; a side-culled endpoint still resolves, and the overlay clips the connector at the viewport (§7.5).
- Rendering: each segment is a screen-space quad of the given width, extended by half the width at both ends to hide joins, premultiplied-alpha blended, depth tested, without depth writes (connectors never occlude each other). An anchor at an element's centre is hidden by that element (the prepass is pulled toward the camera with a polygon offset), so lines appear to leave the element's edge.

## 9. Overlay pass, render layers and frame hooks

### 9.1 Overlay pass (`src/space/overlay.ts`)

Created on the first connector or render layer and destroyed (canvas detached, GL resources freed) when both sets are empty, so a space without them never touches WebGL beyond its editors. It uses the space's `SharedGl` and only its public members (`gl`, `begin`, `presenter`); `shared-gl.ts` is unchanged.

Per pass: `begin(W·dpr, H·dpr)`; bind the overlay framebuffer (RGBA8 color + DEPTH_COMPONENT24, resized with the root); clear to transparent and depth 1; element prepass (color mask off, depth write on, `polygonOffset(-1, -2)`, two triangles per displayed, in-range element); connectors (depth test LESS, depth write off, blend ONE / ONE_MINUS_SRC_ALPHA); host layers in registration order, each followed by a state reset (§9.4); `blitFramebuffer` into the default framebuffer at the offset `begin` returned; `presenter(overlayCanvas)()`. The whole pass runs inside `try/finally`, and the `finally` calls `resetSharedGlState(gl)`, so the context is back at the baseline before any editor renders next, whether the pass completed or threw. If the context is lost the overlay drops its resources and redraws after `webglcontextrestored`; if `sharedGl.gl` is null, connectors and layers are not drawn and the rest of the space works.

Internal contract used by `space.ts` (not public): `createOverlay({ parent, shared, reportError })` returns `{ canvas, draw(frame), dispose() }`, where `frame` carries the camera, `view`/`projection`/`viewProjection`, root size, `dpr`, `frameMs`, the displayed elements' world-space corner quads, the tessellated connector polylines (world points + color + width, from `connectors.ts`) and the layer list; `draw` returns true when any layer asked to keep animating.

### 9.2 Render layers

```ts
interface SpaceLayerContext {
  gl: WebGL2RenderingContext; width: number; height: number; dpr: number; frameMs: number;
  camera: SpaceCamera; view: Float32Array; projection: Float32Array; viewProjection: Float32Array; // column-major 4×4
  project(world: Vec3): { x: number; y: number; depth: number } | null; // root-local CSS px
  contextGeneration: number; // increments after a context restore; rebuild GL resources when it changes
}
interface SpaceLayerSpec { draw(ctx: SpaceLayerContext): boolean | void } // true: keep animating
space.renderLayer(spec: SpaceLayerSpec): () => void;
```

On entry the overlay framebuffer is bound, the viewport covers it, the depth buffer holds the element planes, depth test LESS is on with depth writes off, and premultiplied blending is on. What a layer may and must not do is defined in §9.4. A throwing layer is reported through `window.reportError` and skipped for that pass; the state reset still runs. Layers own and free their GL resources.

### 9.3 Frame hooks, scheduling and overlay invalidation

`space.onFrame(cb: (info: { frameMs: number; deltaMs: number }) => boolean | void): () => void` runs at the start of every space frame; returning true requests another frame. `space.requestFrame()` requests one frame and marks the overlay dirty for it, so every registered layer is drawn again even with a static camera and scene (hosts call it after changing data a layer reads). The space schedules `requestAnimationFrame` (on `SpaceOptions.editor.frameHost` when given, as the board does, else the window) only while a hook or layer asked to continue, a `flyTo` or gesture is running, the settle batch is pending, or state is dirty. An idle space schedules nothing.

The overlay is dirty for a frame, and the pass runs, when any of these holds: the camera, root size, elements or connectors changed; a layer was registered (every successful `renderLayer` call, including the first layer of a space with no connectors, which also creates the overlay, schedules a frame and marks it dirty); a layer was disposed while connectors or other layers remain (this also schedules a frame); `requestFrame()` was called since the last frame; an `onFrame` hook returned true in the previous frame (a running animation may change state that layers read, so it reaches the layers in the same frame the hook runs); or a layer returned true in the previous pass. Once none holds, the pass and the frame loop stop. Disposing the last layer when there are no connectors (or clearing the last connector when there are no layers) tears the overlay down (§9.1), which removes its pixels at once.

### 9.4 Shared GL state ownership

The overlay, every space editor, and any other editor on the same `SharedGl` (for example a board given the same instance) share one context. Editor renderers set only part of the state they rely on (`src/render/renderer.ts:223-233`: framebuffer, VAO, program, viewport, scissor, blend enable and func, clear color, uniforms, texture units 0 and 1) and assume WebGL defaults for the rest. So the baseline is "WebGL defaults", and `resetSharedGlState(gl)` restores it for everything a layer is allowed to change:

- Capabilities: `BLEND`, `CULL_FACE`, `DEPTH_TEST`, `POLYGON_OFFSET_FILL`, `RASTERIZER_DISCARD`, `SAMPLE_ALPHA_TO_COVERAGE`, `SAMPLE_COVERAGE`, `SCISSOR_TEST` and `STENCIL_TEST` disabled; `DITHER` enabled.
- Masks and functions: `colorMask(true, true, true, true)`, `depthMask(true)`, `stencilMask(0xffffffff)`, `blendEquation(FUNC_ADD)`, `blendFunc(ONE, ZERO)`, `depthFunc(LESS)`, `cullFace(BACK)`, `frontFace(CCW)`, `polygonOffset(0, 0)`.
- Pixel store: `PACK_ALIGNMENT` and `UNPACK_ALIGNMENT` 4; `UNPACK_FLIP_Y_WEBGL` and `UNPACK_PREMULTIPLY_ALPHA_WEBGL` false; `UNPACK_COLORSPACE_CONVERSION_WEBGL` `BROWSER_DEFAULT_WEBGL`; all row-length, image-height and skip parameters 0.
- Bindings: framebuffers (draw and read), renderbuffer, `ARRAY_BUFFER`, `PIXEL_PACK_BUFFER`, `PIXEL_UNPACK_BUFFER`, `COPY_READ_BUFFER`, `COPY_WRITE_BUFFER`, `UNIFORM_BUFFER`, VAO and program set to null; on texture units 0 to 3, `TEXTURE_2D`, `TEXTURE_2D_ARRAY`, `TEXTURE_3D` and `TEXTURE_CUBE_MAP` and the sampler unbound; then `activeTexture(TEXTURE0)`.

Layer contract (documented in README): a layer may change any of the state above. It must not use texture units above 3, change the default VAO's attribute state, leave transform feedback or a query active, or delete or modify resources it did not create (the atlas, editor buffers, the overlay framebuffer); the reset cannot undo these. The reset runs after each layer (also when it throws) and in the pass's `finally`. A space without connectors or layers creates no overlay and makes no overlay GL calls.

## 10. Input, picking and focus

### 10.1 Gestures (decision D5)

The space listens on its root.

- Primary-button drag on the background (not inside an element): orbit at 0.25° per px.
- Secondary-button drag or Shift+primary drag on the background, or middle-button drag anywhere: pan.
- Wheel (capture phase): Ctrl/Cmd+wheel anywhere dollies (trackpad pinch). A plain wheel over the active element's body is left to its editor; any other wheel dollies. A wheel the space consumes is `preventDefault`ed and stopped, so the editor under it does not also scroll. Dolly factor: `exp(deltaY · 0.002)`, with line-mode deltas × 16.
- `contextmenu` on the background is prevented, so secondary-button pans do not open the menu; on element bodies it is left alone.
- Touch: one finger on the background orbits; one finger on an element body belongs to the editor. The space tracks every touch in the capture phase with the element it went down on (board pattern, `src/board/board.ts:275-304`). When a second touch lands anywhere (element or background, in either order), the space takes over: it ends any space gesture, dispatches a non-bubbling `pointercancel` with the touch's `pointerId` to the original target of each participating touch that is inside an element (ending the editor's pending tap, long-press timer or handle drag), captures both pointers on the root, stops the second `pointerdown`, and then pinch-dollies (distance ratio) and pans (midpoint). Touches beyond two are stopped. After takeover the participating touches produce no editor tap, long press or selection.
- A background press released within 8px focuses the root (`focus(null)`).
- Any gesture interrupts a running `flyTo`.

There is no built-in drag, move or resize of elements; hosts can build it with `pick` and `ray`.

### 10.2 Picking

`space.pick(client) → { element: SpaceElement; local: ClientPoint; world: Vec3; distance: number } | null` returns null when `client` is outside the root's client rect (read fresh, §7.2), because the root clips everything there and native events cannot reach it. Otherwise it casts `ray(client)` against every displayed (not hidden, not culled) element's rectangle, keeps hits whose view depth is in `[near, far]`, and returns the hit element with the highest stack rank (§7.4), which is the element the browser shows and targets at that point. `distance` is that element's ray distance. Native event targeting is used for pointer events on elements; `pick` serves hosts and tests and agrees with it in every case, including ties, intersecting planes, cycles and partly clipped elements. `ray()` and the element mappers are not bounded by the root, so captured drag selections that leave the scene keep mapping.

### 10.3 Caret, selection and IME under 3D

Clicking an element: the browser targets the editor canvas through the `matrix3d`, `PointerController` hit-tests through the element's mapper (§5), and the editor places the caret and focuses its textarea. Drag selection, double/triple click and long-press work unchanged in local coordinates. Touch selection handles are hit-tested at the projected point where they are drawn (§5 item 9), so both handles work on rotated elements. The textarea is positioned in the host at the local caret (`inputAnchor: 'host'`), so the browser projects it onto the caret, and the IME candidate window follows its client box.

### 10.4 Focus routing

- `space.active` is the element whose editor has focus (tracked with `focusin`/`focusout` on the root) or null.
- `space.focus(id)` focuses that element's editor; `space.focus(null)` blurs the active editor and focuses the root.
- Every change emits `{ type: 'active', element }`. The camera does not move on focus; hosts call `flyTo`.
- The space binds no keys. Keys typed into an editor go to that editor (hosts add shortcuts through `PluginHost.keymap`/`command`); keys pressed while the root is focused bubble to `space.element` for the host.

### 10.5 Events

`space.onChange(cb)` reports `{ type: 'camera'; camera }` (at most once per frame), `{ type: 'add' | 'remove' | 'update'; element }`, and `{ type: 'active'; element | null }`.

## 11. Serialization

```ts
interface SpaceElementSnapshot { id: string; position: Vec3; orientation: 'billboard' | Quat; width: number; height: number; scale: number; hidden: boolean; readOnly: boolean; doc: string }
interface SpaceSnapshot { version: 1; camera: SpaceCamera; elements: SpaceElementSnapshot[]; connectors: SpaceConnectorSpec[] /* ids and defaults filled */ }
space.snapshot(): SpaceSnapshot  // plain JSON (JSON.stringify round-trips)
```

To restore, pass a snapshot's `camera`, `elements` and `connectors` to `createSpace` (the board pattern; `version`, if present, must be 1). Validation errors (non-finite numbers, duplicate ids, unknown connector element ids, bad camera values) throw `RangeError` and roll back construction (board rollback rule). Languages and plugins are not serialized; hosts reattach them through `editor` options.

## 12. Public surface

`emaki/space` (`src/space/index.ts`): `createSpace`, `createSharedGl` (re-export, as the board does), and the types `SpaceOptions`, `SpaceHandle`, `SpaceCamera`, `SpaceElement`, `SpaceElementSpec`, `SpaceEditorOptions`, `SpaceConnectorSpec`, `SpaceAnchor`, `SpaceLayerSpec`, `SpaceLayerContext`, `SpaceEvent`, `SpaceSnapshot`, `SpaceElementSnapshot`, `SpacePick`, `Vec3`, `Quat`.

```ts
interface SpaceOptions {
  camera?: Partial<SpaceCamera>; elements?: readonly SpaceElementSpec[]; connectors?: readonly SpaceConnectorSpec[];
  minDistance?: number; maxDistance?: number;
  editor?: SpaceEditorOptions;
  sharedGl?: boolean | SharedGl; // default true; a supplied instance is not disposed by the space
}
interface SpaceHandle {
  readonly element: HTMLElement; readonly elements: readonly SpaceElement[]; readonly active: SpaceElement | null;
  readonly camera: SpaceCamera; readonly connectors: readonly SpaceConnectorSpec[];
  addElement(spec: SpaceElementSpec): SpaceElement; getElement(id: string): SpaceElement | undefined; removeElement(id: string): boolean;
  setCamera(patch: Partial<SpaceCamera>): void; orbit(dYaw: number, dPitch: number): void; pan(dx: number, dy: number): void; dolly(factor: number): void;
  flyTo(to: Partial<SpaceCamera> | { element: string; distance?: number }, options?: { duration?: number; easing?: (t: number) => number }): Promise<boolean>;
  project(world: Vec3): { x: number; y: number; depth: number } | null; ray(client: ClientPoint): { origin: Vec3; direction: Vec3 };
  pick(client: ClientPoint): SpacePick | null;
  setConnectors(specs: readonly SpaceConnectorSpec[]): void;
  renderLayer(spec: SpaceLayerSpec): () => void; onFrame(cb: (info: { frameMs: number; deltaMs: number }) => boolean | void): () => void; requestFrame(): void;
  focus(id: string | null): void; onChange(cb: (event: SpaceEvent) => void): () => void;
  snapshot(): SpaceSnapshot; destroy(): void;
}
```

`emaki` (root): the `ClientMapper` and `ClientPoint` types; `EditorOptions.clientMapper`; `EditorHandle.setClientMapper`. `package.json` exports gain `"./space"`; `scripts/bundle-size.mjs` gains the `./space` entry. README gains an `emaki/space` section (primitives, options, handle, gestures, theming, the §9.4 layer contract, limitations, example) and documents `clientMapper` under "Editors on transformed surfaces".

## 13. Example: `examples/mind-map-3d`

All mind-map code lives here and imports only package entry files (`src/index.ts`, `src/space/index.ts`, and optionally `src/language/registry.ts`), the convention the other examples follow.

| File | Content |
| --- | --- |
| `model.ts` | Pure tree model: nodes `{ id, text, parent, children, collapsed }`; `addChild`, `addSibling` (on the root it adds a child), `remove` (not the root; removes the subtree; returns the node to focus next), `toggleCollapse`, `setText`; `toJSON`/`fromJSON` (`{ version: 1, nodes, camera }`, validated). |
| `layout.ts` | Pure deterministic 3D layout: the root at the origin, depth `d` at `x = d · levelGap`, children spread on a circle around their parent's branch axis with angles weighted by visible leaf count; collapsed subtrees excluded. Returns positions and cubic link tangents (`[(Δx/2, 0, 0), (Δx/2, 0, 0)]`). |
| `scene.ts` | Binds model ↔ space: one billboard element per visible node (width from measured text, clamped to 80..360 px; height 36), connectors from the parent's `[1, 0.5]` to the child's `[0, 0.5]`, collapse via `hidden`, position tweens with `onFrame` after each relayout, a ground-grid render layer, and a per-node plugin that registers commands and key bindings (highest precedence): Tab add child, Enter add sibling, Mod-Backspace delete, Mod-. toggle collapse, Alt-Enter focus camera (`flyTo({ element })`), Alt-Arrow keys to parent/child/siblings. Node text stays single-line (newlines in input are replaced by spaces through an `extensions` transaction filter). Text changes update the model and the node width. |
| `main.ts`, `index.html` | Toolbar (add child, add sibling, delete, collapse, focus, save, load, reset view), hint text, save as a downloaded JSON file, load from a file picker, and a `window.__emakiMindMap` hook for the e2e smoke test. |

Linked from `examples/index.html` and added to `vite.config.ts` inputs.

## 14. Tests

jsdom has no layout: tests stub `getBoundingClientRect` for the space root and `offsetWidth`/`offsetHeight` for element bodies, and drive frames with an injected frame host (the pattern in `test/board/board.test.ts` and `test/examples/rich-text.test.ts`).

| File | Covers |
| --- | --- |
| `test/view/client-mapper.test.ts` | Editor with a mapper (rotation and perspective homographies): click → caret position, drag selection, `coordsAtPos` bounding box, rich element hit through the mapper. Attach after the first frame with no resize: the next frame measures `offsetWidth` (300) instead of rect/scale (450); detach: back to rect/scale, again with no resize. On a scale-2 host: attach, `setScale(4)` → raster 4, coordinates through the mapper, `scale` still 2; detach → coordinates use 2 and raster is back to 2. Touch handles on a 45° rotated element: a touch at each drawn handle point moves that endpoint and keeps the other; an unmappable handle point is not hit. The existing `scaled hosts` and touch tests stay green. |
| `test/space/camera.test.ts` | lookAt/perspective/orthographic matrices, eye position, focal length, `project`/`ray` round trip, `project` null outside `[near, far]` in both projections, clamps and validation, orbit/pan/dolly, `flyTo` interpolation (shorter-arc yaw, log distance, element target distance, interruption resolves false). |
| `test/space/depth.test.ts` | Stack order: billboard overlap ordered nearest on top; the §7.4 orthographic counterexample (A above B although B's centre is nearer) with `far = 100000` and with `far = 1e9`; an equal-depth tie (centre depth, then insertion order); a three-element cycle gets a deterministic order; non-overlapping elements order by centre depth; order reverses after a 180° orbit. Depth range: in-range, beyond far, straddling near, straddling far, in both projections. |
| `test/space/picking.test.ts` | `pick` returns the top-of-stack element in the counterexample (both `far` values), the tie and the cycle (matching the `z-index` order); background null; a quad spanning root-local x = −30..30, y = 180..220 in a 600px-wide root: `pick` at x = 10 hits it and at x = −10 returns null, while `ray()` and the element mapper still map the outside point; hidden, culled and out-of-range not picked; rotated element local coordinates; mapper `toLocal`/`toClient` round trip and null outside the depth range. Position-only root move within one synchronous callback: `project()` gives y = 200, the stubbed root rect moves down 100px with no resize or `pointerdown`, and the next `project()` in the same callback gives y = 300, while `pick` at the new centre finds the same element. |
| `test/space/space.test.ts` | Element add/update/remove, `matrix3d` matches the camera math, `z-index` matches `depth.ts`, DOM culling at near and far (with the same fixtures as `depth.test.ts`), LOD quantization and settle batching, pointer-to-caret through a 3D transform (pointerdown on the element canvas at `toClient(local)` → selection head), textarea placement, gestures (orbit/pan/dolly, wheel ownership), pinch takeover in both mixed-target orders (touch A on an element then B on the background, and the reverse): the camera pans/zooms, the editor receives `pointercancel`, and no tap, long press or selection follows; a single touch still edits. Focus routing and events; idle space schedules no frames; `onFrame` continuation. Layer refresh: with a static camera a layer draws a blue marker and returns false; after changing its captured color and calling `requestFrame()` exactly one more pass draws red, then no frames are scheduled. Layer membership: with a persistent connector and an idle camera, registering a marker layer draws it on the next frame without `requestFrame()`, and disposing it redraws without the marker while the connector stays; both return to idle. First layer only: in a settled space with no connectors or layers, registering a static marker layer (returns false) creates the overlay and draws the marker in exactly one scheduled pass with no camera change or `requestFrame()`, then no frames are scheduled; disposing it removes the overlay canvas and schedules nothing. Side culling: an element whose projected box lies at x = 650..690 in a 600px root is `data-emaki-space-culled="side"` and its connector from a visible element is still drawn; a depth-culled or hidden endpoint suppresses the connector. |
| `test/space/connectors.test.ts` | Anchor resolution for billboard and quaternion orientations, cubic endpoints and control points, segment counts, hidden or depth-culled endpoint skip, side-culled endpoint still resolved, element removal drops connectors, validation. |
| `test/space/overlay.test.ts` | With the recording GL (`test/support/recording-gl.ts`, extended additively to track framebuffer/renderbuffer/blit calls and the reset state): no overlay canvas and no overlay GL calls without connectors/layers; pass order prepass → connectors → layer → reset → blit → present → reset; out-of-range and side-culled elements absent from the prepass; a connector to a side-culled element is drawn and clipped to the viewport; depth/blend state; layer errors reported; context generation. Shared-state regression: a layer enables `RASTERIZER_DISCARD`, binds a `PIXEL_UNPACK_BUFFER` and sets `UNPACK_FLIP_Y_WEBGL`, once returning and once throwing; after the pass every state in §9.4 is at its default, and a `CanvasRenderer` render on the same shared context then issues its draws with `RASTERIZER_DISCARD` disabled and uploads atlas cells with no unpack buffer bound. |
| `test/space/serialize.test.ts` | Snapshot JSON round trip through `createSpace`; validation errors and rollback. |
| `test/examples/mind-map-3d.test.ts` | Model commands, layout determinism and sibling separation, JSON round trip, scene in jsdom (element per visible node, connector per visible link, collapse hides descendants and their links, Tab/Enter/Mod-Backspace/Mod-. through the node editors, focus camera), and a source check that example files import only package entry files. |

Optional: a Chromium step in `scripts/e2e.mjs` that loads `dist/mind-map-3d/`, clicks a node at its projected centre, types, and checks the model text and that the hidden textarea's client box is within one character of the projected caret. It reports "unavailable" instead of failing when the browser or WebGL is unavailable.

## 15. Decisions

| ID | Decision |
| --- | --- |
| D1 | DOM elements with per-element projection `matrix3d` and explicit depth-ranked `z-index`; connectors and host layers in a depth-tested overlay (§4.1). |
| D2 | A sibling entry `emaki/space`; `emaki/board` is unchanged. |
| D3 | The only core change is the generic `ClientMapper` (§5); with it, coordinate scale is ignored and `setScale` sets the raster scale only. |
| D4 | Orbit camera (target, distance, yaw, pitch) with perspective/orthographic projection and angles in degrees. |
| D5 | Built-in gestures: background orbit, pan, dolly, pinch; elements own their bodies; no element drag. |
| D6 | Billboard is the default orientation (screen-parallel planes keep the mapper exact and text upright). |
| D7 | LOD by projected scale, quarter-octave quantization, settle after 140ms, six elements per frame. |
| D8 | Connectors are geometry only: anchors plus optional host tangents; no routing policy. |
| D9 | The overlay pass renders through the existing `SharedGl` into its own framebuffer; created lazily. |
| D10 | Restore through `createSpace` options from a snapshot (board pattern); no `load` method. |
| D11 | The stack order comes from pairwise front/back depth over projected overlap, with a deterministic fallback; `pick` follows the stack (§7.4, §10.2). |
| D12 | The shared GL baseline is "WebGL defaults"; the overlay restores it after every layer and in the pass's `finally` (§9.4). |
| D13 | One whole-element `[near, far]` depth-range rule for DOM, picking, mappers, `project` and the overlay (§7.5). |

## 16. Verification

- V0 (first implementation step, before edits): record `npm run check` and `npm test` counts at a78c21f (expected 1814).
- Each plan: its own tests with `npx vitest run <files>`.
- Final: `npm run check && npm test && npm run build` pass; the test count is at least 1814 plus the new tests; `npx vitest run test/examples/mind-map-3d.test.ts` passes; `dist/mind-map-3d/index.html` exists after the build; `node scripts/bundle-size.mjs --entries core` shows no growth beyond the mapper branches.
- Optional: `npm run e2e` (or `node scripts/e2e.mjs --browser chromium`) with the smoke step; if headless WebGL is unavailable, report it as unverified rather than passed.

## 17. Risks

| Risk | Mitigation |
| --- | --- |
| Board or shared-GL regression | Board code untouched; `shared-gl.ts` untouched (overlay uses its public members); mapper paths are null-guarded; existing board and editor tests must stay green. |
| CSS `matrix3d` and WebGL overlay disagree | One matrix source (§6); tests compare `toClient`/`project` with the parsed `matrix3d`. |
| Elements straddling the near or far plane | Culled as a whole element by every consumer (§7.5). |
| Intersecting element planes or cyclic overlaps | Not representable in one DOM stack; deterministic order (§7.4) and `pick` matches what is displayed. Overlay depth stays per pixel. |
| O(n²) stack-order pair tests | Screen-box rejection; recomputed only when order inputs change; the example stays well under a few hundred elements. |
| A host layer leaves shared GL state behind | §9.4 reset after every layer and in `finally`; the regression test in `test/space/overlay.test.ts`. |
| Rotated elements: approximate client-rect round trips (PageUp/PageDown, `coordsAtPos` box) | Documented; billboards (default) are exact; caret and click mapping are exact for all orientations. |
| Translucent element backgrounds | Elements are opaque occluders for connectors (documented); no sorting artifacts. |
| Per-frame cost when unused | Separate entry; lazy overlay; idle space schedules no frames; camera moves do not re-render editors. |
| Headless WebGL unavailable for e2e | The smoke step is optional and reports unavailability. |
| Large change | Waves with disjoint write paths (§18). |

## 18. Suggested dependency order for implementation plans

| Wave | Plan | Owns |
| --- | --- | --- |
| 1 | client mapper | `src/types.ts`, `src/core/editor-core.ts`, `src/view/view-host.ts`, `src/render/frame.ts`, `src/input/pointer.ts`, `src/editor.ts`, `src/index.ts`, `test/view/client-mapper.test.ts` |
| 1 | space math and camera | `src/space/math.ts`, `src/space/camera.ts`, `test/space/camera.test.ts` |
| 1 | connector geometry | `src/space/connectors.ts`, `test/space/connectors.test.ts` |
| 2 | depth and stacking (needs math) | `src/space/depth.ts`, `test/space/depth.test.ts` |
| 2 | overlay pass (needs math, connectors) | `src/space/overlay.ts`, `src/space/gl-state.ts`, `test/space/overlay.test.ts`, `test/support/recording-gl.ts` (additive) |
| 3 | space core (needs mapper, camera, depth, overlay) | `src/space/element.ts`, `src/space/space.ts`, `src/space/index.ts`, `test/space/space.test.ts`, `test/space/picking.test.ts`, `test/space/serialize.test.ts` |
| 4 | packaging | `package.json`, `scripts/bundle-size.mjs` |
| 4 | example | `examples/mind-map-3d/*`, `examples/index.html`, `vite.config.ts`, `test/examples/mind-map-3d.test.ts` |
| 4 | e2e smoke (optional) | `scripts/e2e.mjs` |
| 5 | docs | `README.md`, this document's status |

The overlay and depth modules are sequenced before the space core because the core constructs and calls them; plans in the same wave have disjoint write paths.

Open defaults that implementation proceeds with are in `design-docs/user-qa/space-qa.md`.

## 19. Review feedback addressed (revision 2, comm-021279)

| Finding | Severity | Resolution |
| --- | --- | --- |
| SPACE-D01 centre-depth stacking disagrees with pick | high | §7.4 stack order from pairwise front/back over projected overlap, with tie and cycle fallback; §10.2 `pick` returns the top-of-stack hit; counterexample, tie and cycle in `test/space/depth.test.ts` and `test/space/picking.test.ts`; QA #3 updated; D11. |
| SPACE-D02 layers leave shared GL state | high | §9.4 baseline (WebGL defaults), the state list, the layer contract, and a reset after each layer and in the pass's `finally` (§9.1, §9.2); `src/space/gl-state.ts`; layer-then-editor regression in `test/space/overlay.test.ts`; D12. |
| SPACE-D03 no far-plane policy | mid | §7.5 whole-element `[near, far]` rule for DOM, pick, mappers, `project` (§6, §7.3), overlay prepass and connector endpoints (§8); near/far fixtures in both projections in §14; D13. |
| SPACE-D04 mapper transitions and scale retention | mid | §5 items 4 and 8: `FrameScheduler.invalidateViewport()` on attach/detach, separate coordinate and raster scale while mapped, raster reset on detach; transition tests without resize in `test/view/client-mapper.test.ts`. |
| SPACE-D05 touch handles hit-test the AABB | mid | §5 item 9 `handlePoint` at the drawn local point; §10.3; rotated two-handle test. |
| SPACE-D06 pinch takeover depends on the second target | mid | §10.1 takeover on any second touch, cancelling each participant at its original target and capturing on the root (board pattern); both orders tested; QA #6 updated. |
| SPACE-D07 `requestFrame` does not redraw idle layers | mid | §9.3: `requestFrame` marks the overlay dirty, the full dirty conditions are listed, and a continuing `onFrame` hook redraws layers; static-camera redraw-then-idle test. |
| SPACE-D08 stale root origin | mid | §7.2: fresh root origin per client-space operation (revised in §19.1); position-only move test in `test/space/picking.test.ts`. |

### 19.1 Revision 3 (review comm-021281)

| Finding | Severity | Resolution |
| --- | --- | --- |
| SPACE-D01 follow-up: tie threshold scaled with `far − near` | high | §7.4: tie tolerance `1e-9 · max(1, abs(dA), abs(dB))` from the compared depths only; the counterexample holds at `far = 1e9`; fixtures in `test/space/depth.test.ts` and `test/space/picking.test.ts`. |
| SPACE-D07 follow-up: layer registration and disposal | mid | §9.3: both mark the overlay dirty and schedule a frame while drawable work remains; the last one tears the overlay down; add/dispose fixture with a persistent connector in `test/space/space.test.ts`. |
| SPACE-D08 follow-up: task-wide origin cache | mid | §7.2: no cache across operations; one read per operation, reused only inside it; the same-callback move fixture in `test/space/picking.test.ts`. |
| SPACE-D09 side-culled endpoints removed whole connectors | mid | §7.5: depth-culled, side-culled and hidden states; §8: side-culled anchors resolve and the overlay clips the connector; fixtures in `test/space/connectors.test.ts`, `overlay.test.ts` and `space.test.ts`. |
| SPACE-D07 second follow-up (comm-021283): first layer without connectors was not drawn | mid | §9.3: every successful registration marks the overlay dirty and schedules a frame, including the first layer; the remaining-drawables condition applies only to disposal, and removing the last drawable tears the overlay down; a first-layer-only fixture is added to `test/space/space.test.ts` alongside the persistent-connector fixture. |
| SPACE-D10 pick outside the visible root | mid | §10.2: `pick` returns null outside the root's client rect; `ray()` and mappers are unbounded; inside/outside fixture on a partly clipped quad in `test/space/picking.test.ts`. |
