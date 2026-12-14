# Diagram geometry for Bukko

Design only, targeting Odin dev-2026-12. The reference root is
`.raven/emaki-baseline/crates`. The contracts below follow
`emaki-diagram-core/src/{camera,spatial,port,routing,hit_test}.rs`, their inline
tests and the geometry in `model.rs`, `shape.rs`, `eval.rs` and `formula.rs`.
Two caller contracts come from `command.rs::rebuild` and
`emaki-gpui/src/kit/diagram_canvas/{input,render}.rs`. Keep them available as
pure helpers. No renderer, window, gesture state, formula parser, reducer,
command serialization, SVG, runtime Lean dependency or new library is required.

## Invariants reviewed against the source

| Invariant | Consequence for implementation and review |
| --- | --- |
| A valid ID has one spatial entry. Every intersecting pair of ordinary closed boxes shares a cell. | Include the high edge, floor negatives, deduplicate candidates and test exact intersection. Oversized entries and queries have separate fallback paths. |
| The spatial order is ascending bytewise (z, ID). A point hit takes the first exact match in reverse order. | Never infer priority from hash order, numeric z, insertion order or item kind. Snapping has its own tie rule. |
| Fixed ports and continuous outlines have distinct centers and trigonometry. | Odd fixed dimensions truncate before reflection. A continuous inverse need not recover a quantized port exactly. |
| The three interior orthogonal segments are axis aligned before cleanup. | Oblique stubs are legal. Avoidance is bounded and can return a blocked path. Cleanup can merge near endpoints. |
| Zoom at a screen point preserves its fixed world coordinate. | Reuse the same truncated inverse term. General fixed round trips lose precision. |
| The prepared scene and query scratch have separate lifetimes. | Repeated hits and transforms allocate nothing. Edits cannot leave stale cell references, paths or routes. |

These are source-review conclusions and future acceptance criteria. Proof and
test results are pending implementation.

## Public boundary and ownership

Keep one standalone `diagram` package. Expose value operations for points, boxes,
camera, transforms, span interpolation, segment distance and containment.
Expose index operations independently of a document. Accept borrowed ordered
views of scenes, classes, elements, connectors and a shape catalog for evaluation,
endpoint resolution and scene queries. Routing also accepts explicit obstacle
boxes. Provide caller-buffer variants for route points, arrow commands, spatial
results and marquee, with required capacity and a distinct insufficient-space
result. Straight needs two points, manual needs waypoint count plus two and
orthogonal needs at most six. Check size arithmetic before reserving.

* Preserve UTF-8 ID and z bytes including empty strings. Return tagged element or
  connector hits and (element ID, port ID, world point) snaps. Positions in arrays,
  addresses and hashes never serve as persistent IDs. ID creation belongs to the
  reducer. Preserve absence separately from explicit zero, false or empty values.
* A standalone index owns copies of ID and z. Buckets use internal handles with
  reverse memberships. Remove all memberships before recycling a slot. Borrowed
  get/query IDs expire at index mutation or destruction. A prepared scene owns
  its retained strings, evaluated geometry, obstacle lists, routes and lookup
  storage. Retained selections can request an explicit deep copy.
* Build a fresh snapshot on document or catalog change and replace only on
  success. Recompute affected scene routes even when only an unrelated obstacle
  changed. Camera changes affect tolerances and projection only. Keep the
  supplied index authoritative for standalone hits.
* Every owner records its allocator and has one destroy operation. Stage fallible
  copies and capacity growth before committing mutations. Unwind partial builds
  on failure. Distinguish allocation failure from missing geometry or no match.
  Reserve per-caller scratch for deduplication marks and sorted candidates up to
  index length. Reset marks on generation wrap. Reuse flattened contours and
  scene routes. Return warnings as a tag and borrowed IDs with optional formatting
  into caller storage. No implicit temporary allocator or global mutable cache.

## Numbers and camera

Use i64 hundredths for fixed points, i64 angles in 60,000 units per degree,
u32 zoom and span scales of 10,000, and f64 world and screen values. Widen
before arithmetic to i128, divide signed integers toward zero (T below), and
retain low signed 64 bits at Rust integer casts. Float conversions round nearest
with ties away from zero before saturating casts (NaN to zero). Preserve Rust
operation order, including subtraction before division and explicit floor for
cells. Avoid fast math and reassociation.

Default pan is zero and zoom is 10,000. Clamp constructed zoom to [500,160000].
For each axis use T((world − pan) × 10000⁻¹ × zoom), evaluated as an integer
product divided by 10000, and pan + T(screen × 10000 / zoom) for the inverse.
Zoom at a screen anchor subtracts the new inverse displacement from the old
world anchor. Fit uses max(1, high − low) and max(0, viewport − 2 × margin)
per axis. Clamp the lesser integer usable-to-extent ratio scaled by 10000.
Pan is T((low + high) / 2) − T(viewport × 10000 / (2 × zoom)).
Minimum zoom can prevent a full fit.

Convert floating pan and zoom by scaling and rounding. Continuous transforms
subtract pan/100 before multiplying by zoom/10000 and reverse those operations
for the inverse. Visible bounds are the two inverse corners from zero to the
viewport, in that order.

## Model and shape evaluation

Resolve absent scenes to the first scene ID or `main`. Take the first matching
class, walk parents until missing or repeated, then overlay present fields in
parent-to-child order over shape defaults and finally apply inline overrides.
Connector styles start empty. Stroke width defaults to one.

Accept typed definitions with literal or named coordinates. Use rounded fixed
dimensions, declared adjustment defaults overridden by matching element values,
then ordered guides. Resolve prior names before the 41 Rust builtins, then zero.
Support all 17 typed guide operations from `formula.rs::eval_op`, including
zero divisors, integer square roots, table-based angles and zero-radius cases.
Keep string parsing outside this boundary. A missing definition produces a
marked, closed, stroked, unfilled box with a main text box and no ports or
adjustment handles. A known empty path stays empty.

* Scale each path axis by element extent divided by nonzero path extent, else
  0.01. Default fill is Norm and stroke is enabled. Preserve move, line,
  quadratic, cubic, arc and close. Close restores the subpath start. Infer arc
  center by subtracting the start radius vector from the current point and
  evaluate the endpoint at start plus signed sweep.
* Flatten local contours once. Move flushes an open contour, close flushes a
  closed one and trailing points stay open. Use 16 equal parameter steps for
  each Bézier and ceil(16 × absolute sweep / (π/2)) clamped to [1,4096] for
  arcs. World commands transform controls and endpoints and emit sampled lines
  for arcs. Keep local commands for reuse.
* In f64 subtract half dimensions, reflect requested axes, rotate by degrees,
  then add the world center. Invert by undoing translation, rotation and flips
  in reverse order. Element bounds use extrema of the four transformed box
  corners, falling back to the original xywh box on invalid points. Expand by
  half nonnegative stroke width. Evaluated bounds use zero stroke. Transform
  label slot centers and corners similarly, using the single main text rect
  only when slots are empty.
* Evaluate XY and polar handles in declaration order. For adjustment queries
  inverse-transform the pointer, use hundredths and angle units, choose the
  nearer polar wrap to the allowed interval (base wins ties), and solve X then Y
  or radius then angle. Reevaluate guides after each adjustment. Swap reversed
  limits, clamp endpoints and bisect monotone expressions in either direction
  for at most 20 steps, returning the low bound. Defaults are zero through
  100000 or one turn for angles. Unknown handle indices leave adjustments intact.

## Ports and snapping

Free endpoints retain the supplied point without direction or warning. Find
the first attached element by ID independently of visibility and scene. Absence
returns the origin with `missing element {el}`. Missing shape, missing port or
invalid used position returns the floating element center with
`missing shape or port {el}.{port}`. Both fallbacks lack direction.
Only use a position when the site has a span and the endpoint supplies a value.
Require finite [0,1], round after multiplying by 10000, then interpolate each
axis as a + T((b − a) × position / 10000). Otherwise use the declared site.

Reflect local coordinates about T(size / 2), then rotate the centered vector
using the Rust 91-entry quarter sine table, quadrant reflection and linear
integer interpolation. Cosine shifts by a quarter turn. Divide each combined
matrix numerator by 1000000 before adding center and origin. Return world
hundredths divided by 100. For the direction default to zero, reflect X by
10800000 − angle, then Y by negation, add rotation and take Euclidean remainder
modulo 21600000. Convert to a floating unit normal. Preserve the evaluated
port list's i64 to f64 to i64 local conversion where endpoint lookup uses i64
directly.

The canvas connect helper scans visible default-scene elements and declared
ports in source order. Accept distance ≤ 12 / zoom, replacing on equality so
the last tied site wins. Snap to the evaluated site, including for spans, with
absent position. A miss keeps the free point. Rotation uses original degrees
plus current center-relative atan2 angle minus the starting angle. Shift rounds
the result to the nearest 15 degrees, including negative half steps.

## Connector output

1. Straight keeps both endpoints even if equal. Manual retains all waypoints.
   Let F and G be element centers or free points, using resolved points for
   missing elements. For D = G − F and length L, map (u,v) to
   F + uD + v(−Dy,Dx)/L. Below L = 1e−9 use F + (u,v). Keep the actual resolved
   endpoints around these points.
2. Orthogonal extends both ends outward by 20 along available normals to A and B.
   Auto chooses horizontal on |Δx| ≥ |Δy| between A and B. Use the specified
   axis otherwise. Interpolate its coordinate with bend (default 0.5, clamp
   [0,1]) and add 12 × lane (default zero, clamp [0,8]). Horizontal inserts
   (mid, Ay), (mid, By) between A and B. Vertical exchanges axes.
3. Avoid defaults off. When enabled, test only the three interior segments
   against closed obstacles. Check vertical first when |Δx| < 1e−9, then
   horizontal when |Δy| < 1e−9, using the first point's constant coordinate.
   Try base, +12, −12, …, +192, −192, then repeat with the other axis and
   recomputed base. Accept the first clear route. Total failure keeps the
   last **primary** candidate. Only then collapse consecutive orthogonal
   points differing by less than 1e−9 on both axes, retaining the first.
4. Use first and last exactly unequal pairs for outward normalized directions.
   Fall back to negative and positive endpoint direction respectively, with
   (1,0) for a zero vector. Place labels by cumulative Euclidean length at
   clamped fraction (default half), skipping zero lengths, falling back to
   the last point, then add offset. Bounds cover route points alone or the
   zero box on invalid points. Prefer the start warning.
5. Arrowheads use normalized direction and left normal, scaled by
   max(8, 4 × max(1, stroke width)). Preserve command order from
   `routing.rs::arrowhead_geometry`. Arrow and Triangle share a filled triangle,
   Open is a V, Diamond and DiamondOpen share a closed rhombus, Dot and Circle
   share a closed 16-sample ring. Fill Diamond and Dot only within those pairs.
   Bar spans the tip and CrowFoot adds a separate stem to the V. None is absent.

## Spatial queries and hit priority

Normalize signed xywh by extrema. Nonfinite arguments yield an invalid box.
Point bounds require nonempty finite input. Use closed containment, intersection,
componentwise union, signed expansion and extent differences. Ignore invalid
upserts before removing old data. Invalid queries and negative or nonfinite point
padding yield empty results. Support get, length, emptiness, remove with presence,
clear, ordered rebuild by successive upserts and optional union of all entries.

Floor each endpoint divided by 256. Enumerate inclusive i32 cells only when
both ranges fit and their widened product is at most 4096. Guard the product
against overflow and advance counters past i32 maxima in wider storage.
For ordinary queries include all oversized entries. For oversized queries scan
all entries. Filter and sort as above.

* Session indexing uses every element's zero-stroke bounds and routes against
  all elements. Exact connector hits use only visible requested-scene element
  obstacles, including attached elements. Keep these routes distinct. Query
  the index with 6 / max(zoom, 1e−6) world padding even for thick strokes.
* In descending candidate order try the first visible matching scene element,
  then a matching scene connector for that same ID. Locked items remain hittable.
  Inverse-transform element points and reject outside the local size box padded
  by max(query padding, half nonnegative stroke width). Toggle even-odd parity
  across closed contours within each filled path using strict ray crossings.
  Fewer than three points contribute no fill. Test enabled strokes including
  closing edges. Any accepting path wins.
* Segment distance uses clamped projection and point distance for zero length.
  Compare inclusively to tolerance. Connectors test consecutive route segments
  only with the larger of padding and half stroke width. A singleton has no
  segment. Marquee keeps ascending intersecting visible element IDs only.
* For Bukko selection with one unlocked selected element, test adjustment handles
  first, then rotate, then resize clockwise from NW, before ordinary point hits.
  Use radius 8 / zoom. Rotate box handles around the center without flips.
  Rotation handle is 24 screen pixels beyond top center.

## Proof and verification plan

Use `odin/diagram/proofs/Geometry.lean` with toolchain Lean only. Use
`ite_eq_right` and `ite_eq_left`, no deprecated conditional lemmas, placeholders
or new axioms. Inspect theorem dependencies. Model exact signed truncation
separately from floor. State representability hypotheses for machine results.

* Prove normalized extrema contain endpoints, union encloses operands and
  closed intersection is equivalent to a common point. Use monotonicity of
  floor on a common point to prove shared-cell coverage, then prove filtered
  candidate membership equivalent to brute force including both fallback cases.
* For exact scaled integers or rationals prove interior bend connectivity,
  axis alignment, closed axis-segment collision equivalence to interval overlap
  and route bounds containment. Prove ordered search returns the first clear
  candidate if one exists and the specified fallback otherwise. Scope these
  claims to pre-cleanup geometry with supplied stub endpoints.
* Prove span endpoints and boundedness, flip involution, normalized direction
  range and fixed camera anchor cancellation. Test floating trigonometry,
  thresholds, casts, memory handling and correspondence to Odin separately.

### Acceptance evidence for implementation

1. Transcribe inline Rust fixtures as typed cases. Reproduce the 300 camera
   and 300 port rows in `tests/lean_oracle_math.rs` (seeds 1234567 and 7654321)
   and the seed-7 spatial test with 300 ordinary entries, one huge entry and
   100 queries. Check the rotated quarter-span (75,100), stub (75,120),
   manual waypoint (100,60), missing center (50,50), diamond, open stroke,
   hidden top item and marquee order. Compare complete routes and arrow commands.
2. Use an independent seeded toolchain-only oracle with arbitrary-precision
   integer arithmetic, exhaustive rectangle scans, separately enumerated bend
   candidates, parametric segment clipping and direct transformed polygons
   for simple hit cases. Generate mixed mutations and queries, odd dimensions,
   negative cells, 4096/4097 cells, extreme casts, fractional angles, coincident
   ends, blocked axes, cyclic styles, holes, equal z and equal snap distances.
   Compare exact IDs, ordering, branch choices, fixed outputs and warnings.
   For finite f64 coordinates start with absolute 1e−9 plus relative 1e−12
   times the larger magnitude. Test both sides of every decision threshold
   without relaxing discrete outcomes. Record seeds and minimize failures.
3. Inject allocator failures at each build and update allocation. Check rollback,
   source release, removal, reinsert, scratch exhaustion and destruction with a
   tracking allocator. Require zero allocations during repeated prepared hits,
   snapping and transforms. Keep minimized regression inputs under
   `odin/diagram/tests` and generated traces, binaries and logs under `.raven`.
4. Run foreground `mise exec -- odin test odin/diagram -out:.raven/diagram-test`,
   `.raven/raven lean prove odin/diagram/proofs/Geometry.lean`, the independent
   oracle comparison and `mise run test` for repository regression coverage.
   The current aggregate task does not include diagram. Record each command's
   terminal exit status and complete log path separately. A partial log or a
   skipped comparison cannot establish parity.
