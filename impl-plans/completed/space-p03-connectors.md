# space-p03-connectors: connector specs, anchor resolution and tessellation (pure geometry)

- **Wave:** 1
- **dependsOn:** none
- **Design:** §8, §7.5 (endpoint eligibility rules are applied by p06; this plan provides geometry), D8, §14 (`test/space/connectors.test.ts`)
- **writePaths:**
  - `src/space/connectors.ts`
  - `test/space/connectors.test.ts`
  - `impl-plans/progress/space-p03-connectors.md`
  - `tmp/space-3d-20261125/space-p03-connectors` (artifact root)
- **sharedPaths:** none

## Intent and context

Connectors are host-styled edges between elements or world points. This plan owns:

- the public spec type
- validation and default filling
- anchor resolution from an element frame
- tessellation into world-space polylines

The overlay (p05) draws the polylines. The space core (p06):

- builds each element's `ElementFrame`, with the billboard basis taken from the camera
- decides which connectors are eligible: a hidden or depth-culled endpoint suppresses the connector, while a side-culled endpoint still resolves

Export exactly the C3 names from `impl-plans/completed/space-00-overview.md`. To stay independent of p02 in wave 1, use structural tuples and small local vector helpers, with no import from `./math`. Import only `type Rgba` from `../types`.

## Non-goals

- No routing policy and no default tangents.
- No dashes, arrows or caps beyond the design.
- No GL code and no eligibility decisions.

## File-level changes (`src/space/connectors.ts`)

- **Constants and types.** `DEFAULT_CONNECTOR_COLOR = [0.63, 0.68, 0.75, 1]`, `CUBIC_SEGMENTS = 24`, and the C3 types.
- **`normalizeConnectors(specs, hasElement, nextId)`** returns new objects. It never mutates the input.
  - **Ids.** Fill `id` with `nextId()` when absent. A duplicate id within the list throws `RangeError('Duplicate connector id: <id>')`.
  - **Element anchors.** Validate `element` with `hasElement`. An unknown id throws `RangeError('Unknown connector element: <id>')`.
  - **`at`.** Default `[0.5, 0.5]`. Each value must be finite; values outside 0..1 are allowed (an anchor may sit outside the element).
  - **Point anchors.** The point must have 3 finite numbers.
  - **Curve.** Default `'straight'`. Otherwise `{ tangents }` with 2 vectors of 3 finite numbers each.
  - **Color.** Default `DEFAULT_CONNECTOR_COLOR`. It must have 4 finite components.
  - **Width.** Default 2. It must be in (0, 32], otherwise `RangeError`.
  - **Copies.** Copy every array, so later mutation of the input does not affect the stored spec.
- **`anchorPoint(frame, [u, v])`** returns `center + right·((u − 0.5)·width·scale) + up·((0.5 − v)·height·scale)`. `v` grows downward in element-local coordinates, like CSS.
- **`tessellate(p0, p1, curve)`:**
  - `'straight'` → `[p0, p1]` (copies).
  - Cubic → `CUBIC_SEGMENTS + 1` points of the Bézier with control points `c1 = p0 + t0` and `c2 = p1 − t1`, sampled at uniform `t = i/24`.

## Pitfalls

- **Anchor sign.** `at = [0, 0]` is the top-left corner, so it goes *up* along `up`. A sign error mirrors every vertical anchor.
- **Control points.** `c2 = p1 − t1`, not `p1 + t1`. The design defines the tangent at the end as pointing in the direction of travel.
- **Exact endpoints.** Return fresh arrays, and make the first and last points exactly `p0` and `p1`, without floating-point drift from the polynomial.
- **No DOM types.** Do not import DOM types or anything from `./math`.

## Test cases (`test/space/connectors.test.ts`, node environment)

**Defaults and validation**

- One spec with no options → id `connector-1` (from a counter `nextId`), curve `'straight'`, the default color, width 2 and `at` `[0.5, 0.5]` on element anchors.
- Unknown element id → `RangeError` mentioning the id.
- Duplicate ids → `RangeError`.
- Width 0 or 33 → `RangeError`. A non-finite tangent → `RangeError`.
- Mutating the input arrays after normalization does not change the result.

**Anchor resolution**

- Frame with center `[0,0,0]`, right `[1,0,0]`, up `[0,1,0]`, width 200, height 40, scale 1:
  - `at [1, 0.5]` → `[100, 0, 0]`
  - `at [0, 0]` → `[−100, 20, 0]`
- Rotated frame (right `[0,0,−1]`, up `[0,1,0]`, as for an element rotated 90° about Y), width 100, `at [1, 0.5]` → `[0, 0, −50]`.
- Scale 2 doubles the offsets.

**Tessellation**

- Straight → exactly 2 points equal to the endpoints.
- Cubic with tangents `[[100,0,0],[100,0,0]]` from `[0,0,0]` to `[300,100,0]`:
  - 25 points; the first and last equal the endpoints exactly
  - the midpoint equals the cubic Bézier at t = 0.5 with control points (100,0,0) and (200,100,0), which is (150, 50, 0), within 1e-9

## Verification

Write logs to `tmp/space-3d-20261125/space-p03-connectors/`.

- `npx vitest run test/space/connectors.test.ts > connectors.log 2>&1` → exit 0.
- `npx tsc --noEmit > tsc.log 2>&1` → exit 0 for the owned files.
- `npx vitest run test/boundary.test.ts > boundary.log 2>&1` → exit 0.

## Done criteria

- [ ] Every C3 name is exported with the pinned signature.
- [ ] All test cases pass.
- [ ] No import from `./math` or from DOM types.
- [ ] The progress log is complete.
