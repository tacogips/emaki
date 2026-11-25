# space-3d-20261125: generic 3D spatial scene (`emaki/space`) and a 3D mind map example (design revision 4)

**Source of truth:** `design-docs/specs/design-space.md` (revision 4, accepted in comm-021285), together with the defaults in `design-docs/user-qa/space-qa.md` (#1–#7). Section numbers (§) below refer to the design.

**Base:** local `main` at `a78c21f6ce4b5f1b60c2eb917003555dd19c4f7d`. Do not integrate `origin/main`. Do not push. Serial finalization makes one local commit.

**User intent.** A host must be able to build an interactive 3D mind map on emaki using only public APIs. emaki gains only generic primitives:

- `ClientMapper`, an editor option for non-scale transforms
- `emaki/space`: a camera, world-space editor elements, depth ordering, LOD, connectors, an overlay for render layers, frame hooks, picking, focus and snapshots

All mind-map logic (tree model, layout, commands, styling, save format) lives in `examples/mind-map-3d` and `test/examples`. `emaki/board` and `src/render/shared-gl.ts` do not change.

## Plans, waves and the DAG

| Wave | planId | dependsOn | Owns (summary) |
| --- | --- | --- | --- |
| 1 | `space-p01-client-mapper` | – | `src/types.ts`, `src/core/editor-core.ts`, `src/view/view-host.ts`, `src/render/frame.ts`, `src/input/pointer.ts`, `src/editor.ts`, `src/index.ts`, `test/view/client-mapper.test.ts` |
| 1 | `space-p02-math-camera` | – | `src/space/math.ts`, `src/space/camera.ts`, `test/space/camera.test.ts` |
| 1 | `space-p03-connectors` | – | `src/space/connectors.ts`, `test/space/connectors.test.ts` |
| 1 | `space-p04-depth` | – | `src/space/depth.ts`, `test/space/depth.test.ts` |
| 2 | `space-p05-overlay` | p02, p03 | `src/space/overlay.ts`, `src/space/gl-state.ts`, `test/space/overlay.test.ts`, `test/support/recording-gl.ts` (additive) |
| 3 | `space-p06-space-core` | p01–p05 | `src/space/element.ts`, `src/space/space.ts`, `src/space/index.ts`, `test/space/space.test.ts`, `test/space/picking.test.ts`, `test/space/serialize.test.ts` |
| 4 | `space-p07-packaging` | p06 | `package.json`, `scripts/bundle-size.mjs` |
| 4 | `space-p08-example` | p06 | `examples/mind-map-3d`, `examples/index.html`, `vite.config.ts`, `test/examples/mind-map-3d.test.ts` |
| 4 | `space-p10-readme` | p01, p06 | `README.md` |
| 5 | `space-p09-e2e` (optional smoke) | p08 | `scripts/e2e.mjs` |

Each plan also owns `impl-plans/progress/<planId>.md` and the artifact root `tmp/space-3d-20261125/<planId>`.

Wave 1 modules have no compile-time dependency on each other. p03 and p04 take plain structural inputs (tuples and callbacks), not p02 types. The overlay (p05) imports types from p02 and p03. The core (p06) composes everything.

## Pinned cross-plan contracts

These are signatures and data shapes. Owners must export exactly these names. Dependents must use only these names.

### C1 (owner p01; additive)

- `src/types.ts`:
  - `export interface ClientPoint { x: number; y: number }`
  - `export interface ClientMapper { toLocal(client: ClientPoint): ClientPoint | null; toClient(local: ClientPoint): ClientPoint | null }`
- `src/editor.ts`:
  - `EditorOptions.clientMapper?: ClientMapper`
  - `EditorHandle.setClientMapper(mapper: ClientMapper | null): void`
  - `EditorHandle.scale` keeps returning the coordinate scale.
- `src/core/editor-core.ts`:
  - `SurfaceBridge.handlePoint?(pos: number, end: boolean): ClientPoint | null`
  - `EditorCore.handlePoint(pos: number, end: boolean): ClientPoint | null`. It falls back to today's arithmetic from `coordsAtPos`: `{ x: r.left, y: end ? r.bottom : r.top }`.
- `src/render/frame.ts`:
  - `FrameScheduler.invalidateViewport(): void`
  - New constructor option `mapped?: () => boolean`
- `src/index.ts`: `export type { ClientMapper, ClientPoint }`

### C2 (owner p02)

`src/space/math.ts` holds CPU math in float64 and column-major matrices:

- `export type Vec3 = [number, number, number]`
- `export type Quat = [number, number, number, number]` (x, y, z, w)
- `export type Mat4 = Float64Array` (length 16)
- Functions:
  - `add`, `sub`, `scale`, `dot`, `cross`, `length`, `normalize`
  - `quatNormalize(q): Quat` (throws `RangeError` for zero length)
  - `quatRotate(q, v): Vec3`
  - `multiply(a, b): Mat4`
  - `invert(m): Mat4 | null`
  - `lookAt(eye, target, up): Mat4`
  - `perspective(fovYDeg, aspect, near, far): Mat4`
  - `orthographic(halfW, halfH, near, far): Mat4`
  - `transform4(m, [x, y, z, w]): [number, number, number, number]`
  - `rayPlane(origin, dir, point, normal): number | null` (null when `|dir·n| < 1e-6`)
  - `toFloat32(m): Float32Array`

`src/space/camera.ts`:

- `export interface SpaceCamera { projection: 'perspective' | 'orthographic'; target: Vec3; distance: number; yaw: number; pitch: number; fov: number; near: number; far: number }`
- `export const DEFAULT_CAMERA: SpaceCamera`. Values are from §6.
- `export interface CameraLimits { minDistance: number; maxDistance: number }`
- `normalizeCamera(patch: Partial<SpaceCamera>, base: SpaceCamera, limits: CameraLimits): SpaceCamera`. Throws `RangeError` naming the field.
- `cameraEye(c): Vec3`
- `cameraBasis(c): { right: Vec3; up: Vec3; back: Vec3 }`
- `viewMatrix(c): Mat4`
- `projectionMatrix(c, width, height): Mat4`
- `viewportMatrix(width, height): Mat4`
- `focalLength(c, height): number`
- `viewDepth(c, world): number`
- `projectPoint(c, width, height, world): { x: number; y: number; depth: number } | null`. Root-local CSS px; null outside `[near, far]`.
- `rayAt(c, width, height, local: { x: number; y: number }): { origin: Vec3; direction: Vec3 }`. Root-local.
- `orbit(c, dYaw, dPitch): SpaceCamera`
- `pan(c, dx, dy, height): SpaceCamera`
- `dolly(c, factor, limits): SpaceCamera`
- `interpolateCamera(from, to, t): SpaceCamera`. `t` is already eased.
- `easeInOutCubic(t): number`

### C3 (owner p03)

`src/space/connectors.ts`. It uses structural tuples, so there is no import from `math.ts`. Inline tiny vector helpers.

- Vector types:
  - `export type Point3 = readonly [number, number, number]`
  - `export type Rgba4 = readonly [number, number, number, number]` (structurally the emaki `Rgba`; import `Rgba` from `../types` as a type)
- `export type SpaceAnchor = { element: string; at?: [number, number] } | { point: [number, number, number] }`
- `export interface SpaceConnectorSpec { id?: string; from: SpaceAnchor; to: SpaceAnchor; curve?: 'straight' | { tangents: [[number, number, number], [number, number, number]] }; color?: Rgba; width?: number }`
- `export interface ElementFrame { center: Point3; right: Point3; up: Point3; width: number; height: number; scale: number }`. `right` and `up` are unit vectors.
- `export const DEFAULT_CONNECTOR_COLOR: Rgba = [0.63, 0.68, 0.75, 1]`
- `export const CUBIC_SEGMENTS = 24`
- `normalizeConnectors(specs, hasElement: (id: string) => boolean, nextId: () => string): Required<SpaceConnectorSpec>[]`. Throws `RangeError`.
- `anchorPoint(frame: ElementFrame, at: readonly [number, number]): [number, number, number]`
- `tessellate(p0: Point3, p1: Point3, curve: Required<SpaceConnectorSpec>['curve']): [number, number, number][]`. Returns 2 points for a straight curve and 25 for a cubic.

### C4 (owner p04)

`src/space/depth.ts`. Pure; uses structural inputs only.

- `export interface DepthItem { index: number; screen: readonly (readonly [number, number])[]; centerDepth: number; depthAt(x: number, y: number): number }`
  - `index` is the insertion order.
  - `screen` holds the 4 root-local px corners in order.
- `inDepthRange(cornerDepths: readonly number[], near: number, far: number): boolean`
- `depthsTie(a: number, b: number): boolean`. True when `|a−b| ≤ 1e-9·max(1,|a|,|b|)`.
- `convexIntersection(a, b): [number, number][]`. A Sutherland–Hodgman clip of convex quads.
- `polygonArea(p): number`
- `polygonCentroid(p): [number, number]`
- `containsPoint(screen, x, y): boolean`
- `stackOrder(items: readonly DepthItem[]): number[]`. Returns item `index` values from bottom to top (§7.4).
- `pickTop(items: readonly DepthItem[], order: readonly number[], x: number, y: number): number | null`. Returns the topmost index whose `screen` contains the point.

### C5 (owner p05)

`src/space/overlay.ts`:

- `export interface SpaceLayerContext { gl: WebGL2RenderingContext; width: number; height: number; dpr: number; frameMs: number; camera: SpaceCamera; view: Float32Array; projection: Float32Array; viewProjection: Float32Array; project(world: Vec3): { x: number; y: number; depth: number } | null; contextGeneration: number }`
- `export interface SpaceLayerSpec { draw(ctx: SpaceLayerContext): boolean | void }`
- `export interface OverlayPolyline { points: readonly Vec3[]; color: Rgba; width: number }`
- `export interface OverlayFrame { width: number; height: number; dpr: number; frameMs: number; camera: SpaceCamera; view: Float32Array; projection: Float32Array; viewProjection: Float32Array; project: SpaceLayerContext['project']; planes: readonly (readonly [Vec3, Vec3, Vec3, Vec3])[]; polylines: readonly OverlayPolyline[]; layers: readonly SpaceLayerSpec[] }`
- `export interface Overlay { readonly canvas: HTMLCanvasElement; readonly contextGeneration: number; draw(frame: OverlayFrame): boolean; dispose(): void }`. `draw` returns true when any layer returned true.
- `export function createOverlay(options: { parent: HTMLElement; shared: SharedGl; reportError: (error: unknown) => void }): Overlay`

`src/space/gl-state.ts`: `export function resetSharedGlState(gl: WebGL2RenderingContext): void`. The full list of state it resets is in §9.4.

### C6 (owner p06)

The public `emaki/space` surface is exactly §12 (`SpaceOptions`, `SpaceHandle`, …), plus re-exports of `SpaceCamera`, `SpaceConnectorSpec`, `SpaceAnchor`, `SpaceLayerSpec`, `SpaceLayerContext`, `Vec3`, `Quat` and `createSharedGl`/`SharedGl`.

## Global invariants (every plan)

- **No change without opt-in.**
  - Without `clientMapper`, every editor path behaves as at `a78c21f`.
  - Without `emaki/space`, nothing new is imported or scheduled.
  - Every existing test passes unmodified. The only existing test file that may change is `test/support/recording-gl.ts` (additive only, owned by p05).
- **Board unchanged.** Never edit `src/board/**` or `src/render/shared-gl.ts`.
- **Boundary.** Files under `src/` import only relative paths, `@codemirror/state` and `@codemirror/commands`. No `.ts`, `.mjs` or `.html` file may contain the strings `solid` + `-js`, `vac` + `tr` or `/` + `editor/` (`test/boundary.test.ts`). Check new file names and paths too.
- **Generic only.** No mind-map terms, tree model, layout or commands in `src/`. `examples/mind-map-3d/**` imports only package entry files: `src/index.ts`, `src/space/index.ts` and, optionally, `src/language/registry.ts`.
- **No new dependencies.** `package.json` changes only in p07, and only by adding the `"./space"` export.
- **Styling** uses inline styles through the CSSOM only (strict CSP; board D5).
- **Evidence** goes under `tmp/space-3d-20261125/<planId>/` as `.log`, `.txt` or `.json` files only.
- **No git operations by workers.** No branches, worktrees, stashes, commits or pushes.
- **Never edit** `design-docs/**`, `impl-plans/active/**` or other plans' progress files.

## Edit discipline (shared working directory)

- Before each edit, read the file fresh and record `shasum -a 256 <file>` in your progress log. After the edit, record the new hash. Write an intent note before editing (what changes, and why) into `tmp/space-3d-20261125/<planId>/intent-<n>.txt`.
- **Drift.** If a file you own changed since your last read and the change is not yours, stop. Log the drift and do not overwrite it.
- **Stay in your paths.** Never edit outside your `writePaths`. A defect in another plan's file goes into your progress log as a blocker, with a failing test case, for serial repair after the join.
- **Sibling typecheck failures.** If `npx tsc --noEmit` fails only in files owned by an in-flight sibling, record the output and rerun after that wave completes. Your own files must typecheck.

## Progress log (every plan)

`impl-plans/progress/<planId>.md` contains:

- the files edited, with before and after SHA-256
- every verification command, with its exit code and log path
- the completion-criteria checklist
- blockers and drift

## Serial preflight (before wave 1; not a worker plan)

This is design V0. On untouched `a78c21f`, write each log and exit status to `tmp/space-3d-20261125/preflight/`:

- `npm run check > check.log 2>&1`
- `npx vitest run > test.log 2>&1`. Record the total test count (the expected baseline is 1814).
- `node scripts/bundle-size.mjs --entries core --out bundle-before.json`

If preflight could not run before dispatch, p02 runs `npx vitest run` as its first action, before editing, and labels it "possibly concurrent".

## Serial reconciliation (after the last wave; not a worker plan)

1. `npm run check && npx vitest run && npm run build`. All must exit 0. The test count must be at least the preflight count, with every preflight test still present.
2. `npx vitest run test/space test/view/client-mapper.test.ts test/examples/mind-map-3d.test.ts test/board test/editor.test.ts`
3. `test -f dist/mind-map-3d/index.html`
4. `node scripts/bundle-size.mjs --entries core --out tmp/space-3d-20261125/reconcile/bundle-after.json`. The core gzip delta must be explained by the mapper branches only.
5. `git diff --name-only a78c21f -- src/board src/render/shared-gl.ts` prints nothing.
6. `git diff --name-only a78c21f -- test` lists only new files plus `test/support/recording-gl.ts`.
7. Optional: `npm run e2e -- --browser chromium`. If the browser or WebGL is unavailable, report "unverified", not passed.
8. Make one local commit. Do not push.
