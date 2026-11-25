# space-p02-math-camera: vector/matrix math and the orbit camera

- **Wave:** 1
- **dependsOn:** none
- **Design:** §6 (world, camera state, matrices, camera API math), §7.3 (projection used by mappers), D4, §14 (`test/space/camera.test.ts`)
- **writePaths:**
  - `src/space/math.ts`
  - `src/space/camera.ts`
  - `test/space/camera.test.ts`
  - `impl-plans/progress/space-p02-math-camera.md`
  - `tmp/space-3d-20261125/space-p02-math-camera` (artifact root)
- **sharedPaths:** none

## Intent and context

This plan provides pure math for `emaki/space`. The CSS `matrix3d` per element, the overlay's WebGL matrices, `project`, `ray` and the element mappers all come from these functions, so DOM and WebGL line up exactly (design §4.1, §17).

The functions do no DOM access and hold no state. Export exactly the C2 names in `impl-plans/completed/space-00-overview.md`.

## Non-goals

- No element, connector, depth-sorting or DOM code.
- No `flyTo` timing or promises; p06 drives time and calls `interpolateCamera`.
- No general math library beyond the C2 list.

## File-level changes

### `src/space/math.ts`

- Use float64 everywhere (`Float64Array(16)` matrices, column-major, as WebGL expects).
- `lookAt` builds a right-handed view matrix (camera looks down −Z in view space).
- `perspective` uses the WebGL convention (NDC z in −1..1). The `fovYDeg` argument is in degrees.
- `orthographic(halfW, halfH, near, far)` is symmetric.
- `invert` returns null when the determinant magnitude is below `1e-12`.
- `quatNormalize` throws `RangeError('Invalid quaternion')` for zero or non-finite input.
- `toFloat32` copies into a new `Float32Array`.

### `src/space/camera.ts`

- **`DEFAULT_CAMERA`:** perspective, target `[0,0,0]`, distance 1200, yaw 0, pitch 0, fov 45, near 10, far 100000.
- **`normalizeCamera(patch, base, limits)`:**
  - Merge the patch over `base`.
  - Validate: every number finite; `projection` is one of the two strings; `fov` in [1, 170]; `0 < near < far`; target length 3. On failure, throw `RangeError` with the field name in the message, for example `'Invalid camera.near'`.
  - Clamp `distance` to `[limits.minDistance, limits.maxDistance]` and `pitch` to [−89, 89].
  - Normalize `yaw` to (−180, 180].
  - Return a fresh object with a copied target array.
- **`cameraEye(c)`:** `target + distance·(cos p·sin y, sin p, cos p·cos y)`, with angles converted to radians.
- **`cameraBasis(c)`:** the right, up and back unit vectors of the view (back points from target to eye). Billboards use this basis in p06.
- **`viewMatrix(c)`:** `lookAt(cameraEye(c), c.target, [0,1,0])`.
- **`projectionMatrix(c, w, h)`:**
  - Perspective: `perspective(fov, w/h, near, far)`.
  - Orthographic: `halfHeight = distance·tan(fov/2)` and `halfWidth = halfHeight·w/h`.
- **`viewportMatrix(w, h)`:** maps NDC to root-local CSS px: `x = (ndcX+1)/2·w`, `y = (1−ndcY)/2·h`. Pass z through unchanged.
- **`focalLength(c, h)`:** `(h/2)/tan(fov/2)`.
- **`viewDepth(c, world)`:** the positive distance along the camera axis, i.e. −z in view space.
- **`projectPoint(c, w, h, world)`:**
  - Return null when `viewDepth` is outside `[near, far]` (inclusive), in both projections.
  - Otherwise return `{ x, y, depth }` in root-local px after the perspective divide.
- **`rayAt(c, w, h, local)`:**
  - Perspective: origin = eye; direction = the normalized vector through the unprojected point on the near plane.
  - Orthographic: origin on the near plane at the unprojected point; direction = the camera forward axis (−back).
- **`orbit`:** adds to yaw and pitch, then normalizes and clamps.
- **`pan(c, dx, dy, h)`:**
  - The target moves by `−dx·k·right + dy·k·up`, where `k = 2·distance·tan(fov/2)/h` world units per px.
  - The sign must make content follow the pointer: dragging right moves the scene right, so the target moves left.
  - Document the sign in a one-line comment.
- **`dolly(c, factor, limits)`:** `distance·factor`, clamped.
- **`interpolateCamera(from, to, t)`:**
  - target and fov: linear
  - distance: logarithmic, `exp(lerp(ln a, ln b, t))`
  - yaw: along the shorter arc (the delta normalized to (−180, 180])
  - pitch, near and far: linear
  - projection: `to.projection` for any `t > 0`, and `from.projection` at `t = 0`
- **`easeInOutCubic(t)`:** the standard formula, with t clamped to [0, 1].

## Pitfalls

- **Column-major order.** Element `m[12..14]` is the translation. A transposed matrix makes the CSS `matrix3d` (p06) and WebGL disagree.
- **Clipping range.** Projection checks use `[near, far]` on view depth, not NDC z, so the perspective and orthographic results are consistent (design §7.5, D13).
- **Yaw shorter arc.** Interpolating from yaw 170 to −170 must pass through 180, not 0.
- **Angle units.** Degrees in the state, radians inside the math. Never store radians.
- **Imports.** Import nothing from DOM types or from `src/` outside `src/space/`.

## Test cases (`test/space/camera.test.ts`)

Use `// @vitest-environment node` if no DOM is needed.

**Matrices**

- `lookAt([0,0,10],[0,0,0],[0,1,0])` applied to `[0,0,0,1]` → `[0,0,−10,1]`.
- `perspective(90, 1, 1, 100)` → a point at view z = −1, x = 1 maps to NDC x = 1, z = −1. A point at view z = −100 maps to NDC z = 1.
- `invert(multiply(a, invert(a)))` is the identity within 1e-9 for a random non-singular matrix. A singular matrix → `invert` returns null.

**Camera geometry**

- Default camera with w = 800, h = 600: `projectPoint` of the target → (400, 300), depth 1200.
- `focalLength(DEFAULT_CAMERA, 600)` is approximately 724.26.
- `projectPoint` then `rayAt` round trip for 5 random visible points, in both projections: the ray passes within 1e-6 of the world point.
- `projectPoint` returns null at depth `near − 1e-6` and at `far + 1e-6`, and returns a point at depth exactly `near` and exactly `far`, in both projections.

**Validation**

- `normalizeCamera({ near: 0 })` → throws a `RangeError` whose message contains `near`. The same for `fov: 0`, `fov: 171`, `distance: NaN` and `far <= near`.
- `distance` is clamped to `[50, 50000]`, `pitch` 120 becomes 89, and `yaw` 190 becomes −170.

**Camera operations**

- `orbit` by (90, 0) from the default → the eye is at approximately (1200, 0, 0).
- `pan` by (100, 0) with h = 600 → the target moves by −100·k along `right`, and the world point at the target projects 100 px further right than before the pan.
- `dolly(c, 2)` → the distance doubles, clamped at the max.
- `interpolateCamera` at t = 0.5:
  - distance 100 → 400 gives 200 (log)
  - yaw 170 → −170 gives 180
  - the target interpolates linearly
  - the projection switches to the destination's for t > 0.

**Easing**

- `easeInOutCubic(0) = 0`, `(1) = 1`, `(0.5) = 0.5`.

## Verification

Write logs to `tmp/space-3d-20261125/space-p02-math-camera/`.

- `npx vitest run test/space/camera.test.ts > camera.log 2>&1` → exit 0.
- `npx tsc --noEmit > tsc.log 2>&1` → exit 0 for the owned files.
- `npx vitest run test/boundary.test.ts > boundary.log 2>&1` → exit 0.

## Done criteria

- [ ] Every C2 name is exported with the pinned signature.
- [ ] All test cases pass.
- [ ] No DOM access in either file.
- [ ] The progress log is complete.
