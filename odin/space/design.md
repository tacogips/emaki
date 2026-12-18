# Portable spatial scenes

## Scope and historical decisions

At 6937479 the space spec and Q&A chose a sibling of board, editable
billboards by default, one displayed stack even for intersections, and
host-defined layout and movement. Keep those decisions. The following
maps the completed plans and src/space to the new boundary. Test names
refer to the corresponding historical test/space suites.

| Plans and source | Portable behavior and destination |
| --- | --- |
| 01 mapper, 02 math and camera | Replace CSS matrices and DOM rect reads with explicit viewport and analytic forward/inverse maps. Camera and picking tests motivate singularity, offset, resize and outside-drag cases. |
| 03 connectors, 04 depth | Keep oriented fractional anchors, 24 cubic chords, winding-independent overlap, relative depth ties and deterministic cycle breaking from connectors and depth tests. |
| 05 overlay and gl-state | CPU produces clipped visible centre lines and plane corners. Overlay tests for pass ordering, exceptions, context restoration and idle resource disposal transfer to Gekko. |
| 06 element and space, 07 index | A single headless Odin package owns scene values. Replace automatic string IDs, promises, DOM styles, editor creation and shared GL ownership with lifetime handles and explicit host composition. Preserve space and serialize tests for edits, culling, link cleanup and round trips. |
| 08 mind map, 09 e2e, 10 README | Move tree layout, commands, transitions, persistence and real input smoke tests to a documented native consumer. The standalone consumer exercises the portable subset. |

Use only Odin base/core math, memory and value operations in space. Keep
helpers private, tests under #+test, consumer and replay as separate
importers. Only replay needs the pinned Raven Quint reader. No platform,
editor, renderer, FFI or runtime proof dependency.

## API and ownership contract

The following operation names describe public procedures. Use value
parameters for specs and handles, pointers for owners and explicit
(value, Status) or Status results. No exceptions or implicit allocation.

* init(scene, allocator, plane_capacity, link_capacity, camera, viewport)
  creates fixed storage. destroy releases it and zeros the owner, including
  after partial init. Treat Scene, Scratch and Snapshot as noncopyable,
  single-threaded owners. Use defer with matching destroy procedures.
  scratch_init reserves projected records, order, pair graph, counts,
  clipping workspace and output spans at caller-selected capacities.
  scratch_destroy releases them. Check all sizes, products, offsets and
  conversions before allocation. Roll back every prior allocation on failure.
* add(Plane) returns Handle, get(handle) returns a copy, update(handle,
  geometry) preserves identity and visibility. set_visible and remove are
  separate. Plane contains centre, orientation, width, height, uniform
  scale and visibility. Use the lowest free slot and a strictly increasing
  u64 insertion serial starting at 1. Handle identifies this serial within
  one scene lifetime, zero is absent. Validate against live entries on
  every access. Slot reuse never revives a handle. Caller must keep scene
  lifetimes separate. Expose slot inspection, last issued serial, camera,
  viewport, links and interaction state by value for consumers and replay.
* set_connectors copies a complete validated list of Connector values
  with unique positive IDs, two tagged anchors, straight or cubic kind,
  two world tangent vectors, positive logical stroke width and RGBA in
  [0,1]. Reject duplicate IDs and dead references before replacing anything.
  Empty clears. Removing a plane atomically drops every incident link.
  Hiding retains links and suppresses their output until shown.
* set_camera, orbit, pan, zoom and resize replace validated values.
  project(world), ray(client), to_client(handle, local), to_local(handle,
  client) and resolve(anchor) use current values even between frames.
  frame(scene,scratch) returns borrowed plane records with corners, depths,
  classification and raster scale, displayed paint handles and visible
  connector spans with IDs and world and client endpoints. pick(scene,
  scratch,client) computes current order by the same routine and returns
  handle, local, world and ray distance. Never reuse stale frame data.
  Borrows expire on scene mutation, next scratch use including failure,
  or destruction of either owner. No aliasing mutable inputs with outputs.
  No heap activity during edits within capacity, frame or pick.
* snapshot(scene, allocator) deep-copies version 1, camera, live planes
  with serials, high water mark and connectors. snapshot_destroy frees
  independent storage. restore into a fresh owner with supplied viewport,
  allocator and capacities validates version, unique nonzero serials at
  most the high water mark, all geometry and links before publishing.
  Preserve insertion priority and future issuance. Rebuild slots in serial
  order. Focus, capture, viewport, scratch, editor documents and resources
  are transient or host-owned. Never restore over a live owner.
* focus(handle), blur(), down(handle,pointer), up(pointer), cancel()
  operate on one editor capture. Host calls down on the picked handle.
  Down focuses and captures a live explicitly visible plane. A second
  down fails Busy even for the same pointer. Only matching up releases,
  cancel always releases, both preserve focus. Blur and refocus leave
  capture alone. Hide or removal clears each matching owner independently.
  Showing restores neither. Camera culling alone never steals ownership.
  Positive pointer IDs only. Host cancels before teardown.

Status Ok includes idempotent edits. Use Invalid for malformed tags,
numbers, dimensions, pointer zero and snapshot structure, Duplicate for
duplicate IDs, Stale for absent handles including zero, Hidden for hidden
interaction targets, Wrong_Pointer for unmatched up including idle,
Full for exhausted storage or scratch, Exhausted for serial or size
overflow, Out_Of_Memory for allocator failure. Check handle before visibility
before Busy, and slot capacity before issuing. Failed edits preserve all
state including counters. Failed queries return no usable value or partial
frame. Miss covers geometric absence, clipping and singular inverse queries.
An empty successful frame is valid. Distinguish invalid input from a miss.

## Coordinates and numerical policy

Use f64 throughout. Reject nonfinite inputs before normalization and
nonfinite derived results before publication. For reproducibility bound
absolute input coordinates, angles, offsets, extents, scales, distances,
tangents and camera deltas by 1e9. Require viewport and plane dimensions, scale,
distance, zoom factor and near each at least 1e-6, far strictly greater than
near, vertical FOV in [1,170] degrees. Require scaled sides in [1e-6,1e9].
Reject invalid quaternion components or norm below 1e-12, normalize xyzw.
Check derived world positions within the coordinate bound when consumed.
Reject invalid updates atomically. Zoom multiplies distance then clamps
to [1e-6,1e9]. Wrap yaw to (-180,180], clamp pitch to [-89,89] on camera
construction and additive orbit. Defaults are perspective, origin target,
distance 1200, zero angles, FOV 45, near 10, far 100000. Small planes are
allowed independently of historical editor minimums.

Use right-handed world, client logical pixels right and down with viewport
origin O, size W,H and midpoint M=O+(W,H)/2. With yaw y and pitch p in
radians, B=(cos p sin y,sin p,cos p cos y), R=unit(worldUp cross B),
U=B cross R, E=target+distance B. Let X,Y,D be dot products of world-E
with R,U,-B. F=H/(2 tan(FOV radians/2)). Project to M+F(X,-Y)/L
where L=D in perspective and camera distance in orthographic. Accept
inclusive near through far before division. Pan adds
distance/F times (-dx R + dy U) to target. Recompute on every resize.
For q=((client.x-M.x)R-(client.y-M.y)U)/F the perspective ray is
(E,unit(q-B)), orthographic (E-near B+distance q,-B). Outside rays are
valid. Only pick requires the half-open viewport.

Plane axes A,C are R,U for billboards or quaternion-rotated +X,+Y for
fixed planes. Local (x,y) maps to centre + scale times
((x-width/2)A+(height/2-y)C). No body inset. Intersect with N=A cross C
at t=dot(centre-origin,N)/dot(direction,N). Reject absolute denominator
<=1e-12, negative t or out-of-depth result. Recover local by dotting
hit-centre with A,-C, dividing by scale and adding half size. This excludes
singular transforms without general matrix inversion. Mapping permits
outside local coordinates for drags. Hidden, depth-rejected or degenerate
planes have no mapper. Project all four corners in perimeter order.
Classify hidden first, then reject the entire plane if any corner fails
depth, then reject edge-on projected area <=1e-6 square pixels in magnitude.
Side-cull when the projected bounding box lies wholly outside the viewport
(conservative). Only remaining planes display. Raster recommendation is
F times scale divided by minimum corner depth or orthographic distance,
rounded to nearest quarter octave (half up), clamped to [0.25,4].

## One stack for drawing and input

For each displayed pair in serial order intersect full projected quads
by successive convex half-plane clipping, accepting either winding and
including boundaries. Deduplicate coincident successive vertices. Compute
signed area and area centroid by shoelace sums relative to a nearby vertex
(sum of endpoint pairs weighted by cross products divided by six times
signed area, then restore origin). Ignore absolute area <=1e-6. Cast one
ray through that centroid into both planes. A missed intersection or
|Da-Db| <= 1e-9 max(1,|Da|,|Db|) contributes no edge. Otherwise add exactly
one edge from larger view depth to smaller. Use exact descending centre
depth then ascending serial for priority, including disjoint pairs.
Repeatedly take the first remaining zero-indegree plane in priority order,
or the first remaining plane if all blocked. Append and delete it and its
incident edges. Counts with a dense adjacency table give quadratic time
and storage including priority insertion sort. Cycles can sacrifice edges.
Intersections have a single stack even where physical depth reverses.
Scan that stack backwards for the first displayed live plane containing
the client in its closed quad with a valid ray hit in closed local bounds.
Use 1e-8 logical units of local tolerance at edges and clamp accepted
fringe hits. Continue after a miss. Never sort hits by distance.

A physical witness uses orthographic distance 1000, H=W=2000, FOV 90,
zero target and angles. In midpoint-relative pixels plane 12 spans
[-100,100] by [-10,10], centre at world origin, A=(2,0,1)/sqrt(5),
C=+Y, width 100 sqrt(5), height 20, scale one. Plane 3 faces +Z at
(80,0,20), size 20 square. At overlap centroid (80,0) depths are 960
and 980. Paint [3,12] and pick 12. Centre sorting alone gives [12,3]
and picks 3. Serials can be relabelled preserving priority.

## Connector output

World anchors use their coordinates. Element fractions (u,v), default
(0.5,0.5), map local (u width,v height), allowing extrapolation. Side
culling permits resolution. Missing, hidden, depth-rejected or degenerate
endpoints suppress the entire connector. For a cubic use Bernstein controls
P, P+tangent0, Q-tangent1, Q at i/24 for i=0..24 with exact endpoints.
Straight uses one chord. Clip each chord parametrically against near, far
and four viewport inequalities in camera coordinates before dividing
(-W L/2 <= F X <= W L/2 and similarly H,Y). Parallel outside rejects.
Skip zero screen length. Preserve original connector and chord order.

For each displayed opaque rectangle, clip the projected chord to its
closed convex quad. Inside that interval split at the world chord's
intersection with the biased plane defined below, if any. Convert screen fractions s to world
fractions s D0 / ((1-s) D1 + s D0) in perspective using clipped depths,
or s in orthographic. Sort all breakpoints including endpoints and test
each open interval at its interior midpoint against every covering plane
using the signed distance test below. Suppress if any covering plane
is nearer by more than the bias. Treat coplanar
strokes as visible. For numerical stability use a constant bias per
plane and chord of 1e-9 times max(1, both clipped depths, plane corner
depths) in **signed perpendicular world distance**, orienting the normal
toward the eye (positive dot with B for orthographic). The split is at
signed distance equal to minus bias. Classify behind below minus
bias. This replaces an exact zero depth difference consistently for
splitting and testing. No whole-chord midpoint shortcut. Emit surviving
intervals with shared boundary points, allowing adjacent spans to merge.
At most 3n+2 breakpoints per chord for n displayed planes. Check scratch
before writing. This models centre lines and opaque coverage only.

## Executable contract and evidence

Space.lean imports Std. Nat serials encode insertion order. Centre ranks
preserve strict order and equality. Sample represents the two depths
after geometric sampling and tie classification, with absent edges encoded
by none or equal values. The same pair reversed swaps its depths.
No discretization of production coordinates is required. rank and place
feed paint via ranked and placed. edge, ready and choose recompute incoming
edges on the remaining list. member and progress justify one deletion
even on cycles, fallback fixes the blocked choice. complete proves length
fuel suffices, permutation transfers through ranking and unique requires
distinct input IDs. foremost equates reverse search to last forward
eligible, noMiss relates failure to original membership. eligible combines
visibility, containment and valid hit. Hidden example exercises defensive
filtering even on a supplied order containing a hidden entry. Production
also filters before graph construction. Compare tilted, tied, cyclic and
hidden theorem vectors in Odin through the actual ordering and scan routines.
Ring labels 0,1,2 are abstract ranks, edges 0→1→2→0, with 2 farthest.
Lean proves discrete results for arbitrary samples and predicates. It
does not prove floating geometry, sample construction, memory safety or
implementation equivalence.

scene.qnt abstracts two slots, one replaceable A-to-B link and pointers
1,2. Replay init with capacity 2 and one link, default camera, 800 by 600
viewport and default visible unit-scale 20 square billboards at origin
for adds. Use link ID 1 and centre anchors. Decode only op,id,arg as
inputs, arg is second serial for link or pointer for down/up. Validate
operation, types and unused fields. Zero target IDs from empty slots
are valid trace inputs that must reach the API and yield Stale. Compare
Ok, Full, Stale, Hidden, Busy and Wrong_Pointer as ok, full, stale,
hidden, busy and wrongPointer respectively. Compare status and every State field
including vacancies, visibility, high water, both owners and link presence
after init and every step through public queries. Validate actual endpoints.
Reject malformed, empty or divergent ITF with trace, step and field.
Bounded simulation covers lifetime reuse and contention, leaving arbitrary
capacity, overflow, geometry and persistence to native tests.

1. Command node runs Raven Lean proof and axiom audit and Raven Quint
   check. Require explicit positive review of the same three inputs before
   implementation. Preserve command exits and full logs in Raven home.
2. Test with vet in none and speed, seed 12345 and bad-memory detection.
   Include independent matrix and ray references, seeded round trips in
   both projections, resize and offset, both windings, grazing, NaN/Inf,
   threshold neighbors, stale reuse, wrong pointer, storage exhaustion,
   allocator failure at each allocation, deep-copy mutation and leak checks.
   Measure stable allocation counts over repeated frames. Check shuffled
   permutations, the physical witness, true cycles, hidden hits, near and
   side crossings, cubic endpoints and partial occlusion including a
   depth crossing inside a quad. For a horizontal stroke spanning x=-40
   to 40 behind a centred width-20 billboard at unit projection expect
   visible x ranges [-40,-10] and [10,40].
3. Check portable imports and consumer compiler closure excluding tests.
   consumer/ imports only public space and standard facilities. Build the
   witness, pick, map back, move camera, resize, clip links, capture, hide,
   remove, reuse, reject stale access, snapshot and restore independently,
   release everything. Fail on mismatch before printing SPACE_CONSUMER_OK.
4. replay/ reads all filename arguments and reports Replayed N traces
   using actual successes. Run safe with 100 traces of 60 steps at seed
   12345. controls.py takes one fresh evidence directory, runs all named
   Test witnesses with Quint Rust backend, replays each, tampers one
   observable and requires its precise mismatch. Compare independent
   vectors and run baseline, reversed edge, forward pick and omitted clip
   mutations separately on isolated copies with restored passes. Require
   intended assertion failures and successful compilation. Keep complete
   logs, exits, seeds and traces there. Print SPACE_CONTROLS_OK only on
   success. Coordinator owns aggregate mise run test and integration.

## Native handoff

The macOS host binds handles to real Emaki editors, adds body offsets
before mapping caret, selection corners and IME candidate bounds, routes
captured moves through unrestricted inverse mapping and ends composition
or gestures on invalidation. Background drag orbits or pans, editor taps
stay with the editor, second touch cancels capture before pinch and pan,
extra touches are ignored. Route plain focused wheel to the editor.
Host schedules interruptible flights, prioritizes active raster updates,
persists documents and read-only state keyed by snapshot serial, and tests
mind-map layout, collapse, relink, save/load, resize and teardown on device.

Gekko consumes a frame before borrow expiry or copies it for in-flight
work. Preserve stack order for editable textures, define premultiplied
alpha and depth prepass coverage, test connector depth without depth
writes, isolate custom passes, and check pixel readbacks including
intersections and transparent margins. Bound and retire buffers and
textures after completion, including resize and device loss. Neither
native integration nor GPU behavior is established by this portable gate.
