# space-p04-depth: depth range, stack order and stack-consistent picking (pure geometry)

- **Wave:** 1
- **dependsOn:** none
- **Design:** §7.4 (stack order, tolerance, counterexample), §7.5 (whole-element depth range), §10.2 (pick follows the stack), D11, D13, §14 (`test/space/depth.test.ts`)
- **writePaths:**
  - `src/space/depth.ts`
  - `test/space/depth.test.ts`
  - `impl-plans/progress/space-p04-depth.md`
  - `tmp/space-3d-20261125/space-p04-depth` (artifact root)
- **sharedPaths:** none

## Intent and context

One DOM stack (`z-index`) decides what the user sees, which editor native events target, and what `pick` returns. This plan computes that stack from pairwise front/back depth where projected quads overlap, so a nearer editor is never hidden behind a farther one (design §7.4).

The space core (p06) builds a `DepthItem` for each displayed element:

- the projected corners in root-local px
- the view depth of the element's centre
- a `depthAt(x, y)` callback that intersects the camera ray with the element plane

p06 also handles the root-rect bound for `pick` (§10.2) and the culling states.

Export exactly the C4 names from `impl-plans/completed/space-00-overview.md`, with structural inputs only (no imports from `./math` or `./camera`).

## Non-goals

- No camera math, DOM or culling decisions. The callbacks provide depths.
- No plane splitting. Intersecting planes and cycles get the deterministic fallback.

## File-level changes (`src/space/depth.ts`)

- **`inDepthRange(depths, near, far)`:** true when every depth is finite and in `[near, far]` inclusive.
- **`depthsTie(a, b)`:** `|a − b| ≤ 1e-9·max(1, |a|, |b|)`. Use only these depths, never the near/far span.
- **`convexIntersection(a, b)`:** Sutherland–Hodgman clipping of convex polygon `a` against convex polygon `b`.
  - Handle both windings (clockwise and counter-clockwise); determine `b`'s orientation from its signed area.
  - Return `[]` when they do not overlap.
- **`polygonArea(p)`:** signed shoelace area.
- **`polygonCentroid(p)`:** the area-weighted centroid. For degenerate polygons (|area| < 1e-9), fall back to the vertex mean.
- **`containsPoint(screen, x, y)`:** a convex point-in-polygon test that works for either winding. Points on an edge count as inside.
- **`stackOrder(items)`:**
  1. For each pair, first reject quickly when their screen bounding boxes are disjoint.
  2. Otherwise compute `convexIntersection`. If `|area| ≤ 1e-6`, there is no constraint.
  3. Otherwise take the centroid `(cx, cy)`, compute `dA = a.depthAt(cx, cy)` and `dB = b.depthAt(cx, cy)`, skip the pair if either is not finite, and skip it if `depthsTie(dA, dB)`. Otherwise the smaller depth is above.
  4. Topologically sort (Kahn's algorithm), bottom first. Among ready nodes, pick the largest `centerDepth`; on equal `centerDepth`, the smaller `index` goes lower.
  5. If nodes remain but none is ready (a cycle), place the remaining node with the largest `centerDepth` (ties by smaller `index`), remove its incoming constraints, and continue.
  6. Return the list of `index` values, bottom to top.
- **`pickTop(items, order, x, y)`:** walk `order` from top to bottom and return the first `index` whose `screen` contains `(x, y)`, or null.

## Pitfalls

- **Tie tolerance (SPACE-D01 follow-up).** It must not depend on `far − near`. A pair at depths 960 and 980 must always produce a constraint.
- **Centre depth is a fallback only.** It orders a pair only when there is no constraint. The counterexample (B's centre is nearer, but A is in front where they overlap) must stack A above B.
- **Determinism.** The same input must always give the same order, independent of input array order. Sort the ready set by (centerDepth desc, index asc) each step.
- **Separate indices.** `order` holds item `index` values, not array positions. Keep them distinct in tests by using non-contiguous indices.

## Test cases (`test/space/depth.test.ts`, node environment)

Build items directly. `depthAt` is a plane function such as `(x) => 1000 − 0.5·(x − originX)`.

**Depth range and ties**

- `inDepthRange`:
  - `[10, 50, 100]` with `[10, 100]` → true
  - `[9.999, 50]` → false
  - `[50, 100.001]` → false
  - `[NaN]` → false
- `depthsTie(960, 980)` → false. `depthsTie(1000, 1000 + 1e-7)` → true.

**Stack order**

- **Counterexample (§7.4).** A spans x −100..100 with depth `1000 − 0.5x`; B spans x 70..90 at depth 980; overlapping y. `stackOrder` puts A above B, even though B's `centerDepth` (980) is less than A's (1000). The order is the same whether the caller used `far = 100000` or `far = 1e9`; `depth.ts` takes no far parameter, so assert that the result is identical and that a test-local `depthsTie` with those depths is false.
- **Billboards.** Two parallel, overlapping, screen-facing items at depths 500 and 800 → the 500 item is on top.
- **Tie.** Two coplanar, overlapping items (both depth 700 everywhere) with different `centerDepth` values → the larger `centerDepth` is lower. With equal `centerDepth`, the smaller `index` is lower.
- **Cycle.** Three items whose pairwise constraints form a cycle (A>B, B>C, C>A, built with sloped `depthAt` functions) → the result is deterministic, contains all three, and is identical across 3 permutations of the input.
- **No overlap.** Non-overlapping items are ordered by `centerDepth` descending.
- **Reversal.** Two overlapping items at depths 500 and 800, then the same items with the depths swapped (as after a 180° orbit) → the order reverses.

**Polygon helpers**

- `convexIntersection` of two unit squares offset by 0.5 → area 0.25, centroid (0.75, 0.75). Disjoint squares → `[]`. The same results with reversed winding.

**Picking**

- `pickTop` with the counterexample at x = 80 (inside both) → A. At x = 0 (only A) → A. Outside both → null.
- `pickTop` follows `order`, not depth: with the tie and cycle fixtures it returns the topmost item in `order` that contains the point.

## Verification

Write logs to `tmp/space-3d-20261125/space-p04-depth/`.

- `npx vitest run test/space/depth.test.ts > depth.log 2>&1` → exit 0.
- `npx tsc --noEmit > tsc.log 2>&1` → exit 0 for the owned files.
- `npx vitest run test/boundary.test.ts > boundary.log 2>&1` → exit 0.

## Done criteria

- [ ] Every C4 name is exported with the pinned signature.
- [ ] All test cases pass, including the counterexample and the order-invariance check.
- [ ] `depthsTie` has no near/far parameter.
- [ ] The progress log is complete.
