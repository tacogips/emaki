# odin/space implementation notes

Portable spatial scenes per the frozen contract in [design.md](design.md),
proved in part by [proofs/Space.lean](proofs/Space.lean) and modelled by
[scene.qnt](scene.qnt). Headless Odin `core:math`/`core:mem` only: no
platform, renderer, FFI, browser or runtime dependency. The native macOS
host and Gekko Metal follow-ups described in design.md are not part of this
package.

| File | Purpose |
| --- | --- |
| `space.odin` | Types, Scene/Snapshot lifecycle, validation, plane/link storage, camera edits (`set_camera`, `orbit`, `pan` is in geometry), interaction, snapshot/restore |
| `geometry.odin` | Scratch owner, camera basis, projection/rays/mapping, displayed-set classification, overlap ordering, `frame`, `pick` |
| `connector.odin` | Connector chords (24-segment cubic), camera clipping, biased-plane occlusion |
| `*_test.odin` | In-package tests (`#+test`), including independent references |
| `consumer/` | Standalone public-API consumer; prints `SPACE_CONSUMER_OK` |
| `replay/` | Quint ITF replay through the public API; prints `Replayed N traces` |
| `controls.py` | Evidence-dir controls: directed Quint replay, tamper, vectors, mutations |

## Public API

All angles are degrees, all geometry `f64`, client coordinates are logical
pixels (right/down). Procedures are free functions in package `space`:
`init`/`destroy`, `scratch_init`/`scratch_destroy`, `add`/`get`/`update`/
`set_visible`/`remove`, `set_connectors`, `set_camera`/`orbit`/`pan`/`zoom`/
`resize`, `project`/`ray`/`to_client`/`to_local`/`resolve`, `frame`/`pick`,
`snapshot`/`snapshot_destroy`/`restore`, `focus`/`blur`/`down`/`up`/`cancel`,
plus by-value queries (`issued_of`, `counts`, `camera_of`, `viewport_of`,
`slot_at`, `connector_count`, `connector_at`, `interaction_of`).

* Ownership: `Scene`, `Scratch` and `Snapshot` are noncopyable,
  single-threaded owners kept at a stable address. `init`/`scratch_init`/
  `restore` reject nil owners, zero allocators and already-initialised
  owners with `Invalid`; destroys are idempotent on nil/zeroed owners.
  Allocation rolls back completely on failure, leaving the owner zeroed and
  reusable. Frame records/paint/spans borrow scratch and expire on the next
  scratch use or scene mutation. No heap activity occurs during edits within
  capacity, `frame` or `pick` (fixed storage, caller scratch).
* Identity: handles are insertion serials from 1 in the lowest free slot;
  slot reuse never revives a handle. Queries revalidate against live entries.
* Statuses: `Ok`, `Invalid`, `Duplicate`, `Stale`, `Hidden`, `Busy`,
  `Wrong_Pointer`, `Full`, `Exhausted`, `Out_Of_Memory`, `Miss`. Failed
  edits preserve all state including the issued counter (capacity is checked
  before a serial is issued). Failed queries return no usable value.
  Interaction precedence for `down` is Stale, then Hidden, then Busy, then a
  zero pointer (`Invalid`); `up` rejects a zero pointer with `Invalid`
  before any state check, and an unmatched nonzero `up` (including while
  idle) is `Wrong_Pointer`. `pan` rejects a derived target outside
  `[-1e9, 1e9]` atomically; derived world positions in `resolve`/`to_client`/
  `to_local` outside the bound are `Miss`. All absolute input coordinates
  (including `ray`/`to_client`/`to_local`/`pick` client and local inputs)
  are bounded by `1e9`, beyond which the query is `Invalid`.
  `init`/`restore`/`scratch_init` validate every buffer size (products
  included) before the first allocation, so an overflowing capacity is
  `Exhausted` with zero allocator calls.
* Snapshots (version 1) deep-copy camera, live planes with serials (stored
  in serial order), the high-water mark and connectors. `restore` validates
  version, unique nonzero serials at most the high-water mark, geometry and
  links before publishing into a fresh owner, rebuilds slots in serial
  order, and preserves future issuance. Focus, capture and viewport are
  transient and never restored.

## Geometry and ordering

Right-handed world, `worldUp = (0,1,0)`, basis `B/R/U` and focal length as
in design.md; perspective divides by depth, orthographic by camera distance;
near/far are inclusive on corner depth. Classification is hidden first, then
whole-plane depth rejection, then edge-on area `<= 1e-6`, then conservative
side culling. `frame().records` holds every live plane in serial order with
its `Plane_Classification` (`Hidden`, `Depth_Rejected`, `Degenerate`,
`Side_Culled`, `Displayed`); scratch `records` capacity must cover all live
planes. Only `Displayed` planes paint, pick, or occlude connectors.
Hidden, depth-rejected or degenerate planes have no mapper
(`to_client`/`to_local` return `Hidden`/`Miss`) and suppress the whole
connector when they are an endpoint; side-culled planes still map and
resolve. Raster scale uses `floor(4*log2(v) + 0.5)` (half toward
+infinity) clamped to `[0.25, 4]`, not Odin's round-half-away; the exact
tie `v = 2^(-5/8)` (which gives `2^(-1/2)`, not `2^(-3/4)`) is tested.

Paint order is one stack for drawing and picking: displayed pairs are
sampled in ascending serial order by clipping projected quads (either
winding), taking the shoelace centroid, and casting one ray into both
planes; the larger overlap depth edges to the smaller. Priority is exact
descending centre depth then ascending serial; emission takes the first
zero-indegree plane in priority order, falling back to the priority head on
cycles (the Lean-proved rule). Picking scans that stack backwards and treats
the ray-plane hit plus closed local bounds with `1e-8` tolerance (clamped)
as authoritative — there is no zero-tolerance screen prefilter, so exact
boundary round trips on tilted planes still pick.

Connectors use oriented fractional element anchors (extrapolation allowed)
and 24 cubic chords with exact endpoints. Each chord is clipped against
near, far and the four viewport inequalities in camera coordinates, then
screen intervals inside each displayed quad are converted back to world
fractions (`s*D0/((1-s)*D1 + s*D0)` in perspective). Coverage is decided
from those enter/exit intervals, and the biased-plane split uses strict
opposite-sign testing of `dot(N', P-Cp) + bias` at `t = d0/(d0-d1)`, with a
per-plane/chord bias `1e-9 * max(1, clipped depths, corner depths)` in signed
perpendicular world distance, normals oriented toward the eye. Splitting and
midpoint testing share the bias, so they agree; coplanar strokes stay
visible. At most `3n+2` breakpoints per chord; scratch overflow is checked
before writing and fails the whole frame with `Full`.

## Replay and controls

`replay/` uses relative imports (`".."`, `"../../../vendor/raven/quint-odin"`)
because the Raven Quint runner builds it without collection flags. It
decodes only `op`, `id`, `arg`, creates the Scene with capacity 2 planes /
1 link, default camera and 800x600 viewport, uses default visible
unit-scale 20x20 billboards, link id 1 with centre anchors (actual stored
endpoints verified through `connector_at`), and compares status plus every
State field (`issued`, both slots with visibility, high-water mark, focus,
owner, pointer, link presence) after init and every step. Unused action
fields are validated per operation (`add`/`blur`/`cancel`/`unlink` carry
neither `id` nor `arg`, `remove`/`hide`/`show`/`focus` only `id`, `up` only
`arg`); a non-zero unused field is rejected. It prints exactly
`Replayed N traces` with the actual count.

`controls.py <fresh-evidence-dir>` runs the three directed Quint tests with
`--backend rust`, replays every witness, rejects a tampered `st.issued`
with its precise field mismatch, a trace with a non-zero unused action
field, and a malformed trace, compares independent Python reference values
(camera basis, projection, ray, witness hit/depth, raster tie) numerically
against an Odin harness built and run inside the evidence directory (and
the Odin vector tests), and runs baseline/mutation/
restored tests on an isolated copy for ordering (reversed overlap edge),
picking (forward scan) and clipping (omitted occlusion), requiring the
intended diagnostic from a compiled, running test. It prints
`SPACE_CONTROLS_OK` only after all stages pass.

## Verification status

Executable verification is owned by the separate Riela verify step
(`.riela/workflows/space-core/verify.py`, logging to
`.raven/space-core-verify.log`): Lean proof and axiom audit, Quint check,
package-closure check, `odin test` in `none` and `speed` with `-vet`, seed
12345 and bad-memory detection, the consumer in both modes, 100 replayed
traces at seed 12345, and `controls.py` in a fresh evidence directory.
Results from that run, not this note, are the passing evidence.
