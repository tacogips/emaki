# odin/space tests

In-package tests live in `space_test.odin`, `geometry_test.odin`,
`connector_test.odin` and `coverage_test.odin` (all `#+test`, package
`space`). The additional file adds independent ray/scaled-mapping
references, boundary and threshold neighbours, a winding-reversal
counterexample, restore allocation failure, ownership-copy checks, a
seeded replay against an independent state model, and connector
bias/multi-occluder cases. The coordinator runs
`odin test odin/space -vet -o:none` and `-o:speed` with
`ODIN_TEST_RANDOM_SEED=12345` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, the
`consumer/` program in both modes (expecting `SPACE_CONSUMER_OK`), the
Quint replay of 100 traces at seed 12345, and `controls.py` in a fresh
evidence directory (expecting `SPACE_CONTROLS_OK`). See
[implementation.md](implementation.md) for the verification split; results
are recorded by the verify step's log, not claimed here.

| Area | Tests |
| --- | --- |
| Lifecycle | nil/zero owners, zero allocator, double init, idempotent destroy, reinit after destroy, nil snapshot/owner restore rejection |
| Storage | add/get/update, visibility preservation on update, lowest-slot reuse, serial monotonicity, capacity-before-issue, stale zero/removed/reused handles, restored slot rebuild in serial order |
| Ownership | add/get/slot_at/camera_of/connector_at return independent copies, set_connectors copies the caller list, snapshot independence in both directions, billboard identity orientation storage |
| Validation | NaN/Inf, zero and oversized dimensions, scaled-side bound, zero quaternion, atomic failed edits, Stale-before-Invalid precedence, camera FOV/near/far/distance/target bounds at and past each limit, yaw wrap half-turn spellings, pitch clamp, orbit/zoom/pan nonfinite and overflow rejection, resize, dimension and quaternion-norm boundary neighbours |
| Interaction | capture/focus independence, Busy (including same plane/pointer), Wrong_Pointer (including idle and zero), Hidden-before-Busy and idle Hidden, zero-pointer Invalid, hide/remove clearing owners independently, show restoring neither, matching-up focus preservation, update keeping capture, cancel/blur idempotence |
| Snapshot | deep-copy independence, serial/high-water preservation, future issuance, slot rebuild in serial order, empty-scene round trip, tampered version/duplicate serial/serial past high-water/zero serial/duplicate connector ID/dead link rejection with untouched fresh owner, restore-over-live rejection, undersized-capacity Full |
| Allocation | fault injection at every allocation ordinal for `init`, `scratch_init`, `snapshot` and `restore` (status, zeroed reusable owner, no leaked blocks), size-overflow Exhausted before any allocation, zero-capacity allocation-free init, restore Full before allocation, zero heap traffic across repeated frame/pick/edits with stable paint |
| Projection | independent matrix reference vs `project` (tilted/offset cameras, both projections), literal perspective vectors, near/far inclusive boundaries and just-outside point misses, orthographic offset viewport, resize/offset recomputation, independent ray vectors and ray/project inverses in both projections with offset viewports |
| Mapping | seeded round trips (`to_client`/`to_local`) in both projections for billboard and fixed planes including extrapolation, independently referenced scaled fixed-plane mapping and extrapolated/scaled anchor resolution, boundary point on a tilted plane |
| Replay model | 300 seeded operations (add/remove/visibility/update/focus/blur/down/up/cancel/set_connectors, including empty-slot zero targets and never-issued serials) predicted by an independent in-test state model; status and every observable (slots, issuance, interaction, stored links) compared after every step, final frame equals the visible live set |
| Ordering | physical witness (paint `[3,12]`, pick 12 where centre sorting picks 3), winding-reversed witness variant, Lean tilted/tied/cyclic vectors through `emit_paint`, four-cycle and chorded-cycle fallback plus diamond-DAG topological emission and degenerate n=0/n=1 self-edge cases, overlap depth tie-threshold neighbours just inside and outside the threshold, equal-depth tie priority, far-to-near disjoint order, seeded permutation/no-duplicate checks across slot reuse, hidden and removed serials, and paint/records set equality |
| Picking | foremost hit by reverse stack scan, three-plane stack fall-through, edge-on front plane fall-through, hidden fall-through, both-hidden miss, half-open viewport miss vs nonfinite invalid, edge tolerance neighbours just inside (clamped) and beyond the tolerance, recomputation after camera pan (no stale frame) |
| Classification | hidden first, whole-plane near/far straddle rejection, near/far-inclusive displayed planes, behind-camera rejection, edge-on zero-area rejection, conservative side culling at partial/wildly-outside boundaries with mapper still resolving |
| Raster | quarter-octave values, clamps, half-up boundary just above `2^(-1/8)`, frame-level orthographic ratio |
| Connectors | validation (duplicate/zero id including non-adjacent duplicates, bad colour, dead reference, stale preservation, bad stroke/tangent/anchor-kind/connector-kind shapes), anchor resolve/extrapolation including scaled planes, hide suppression with link retention, atomic link drop on remove, straight behind-billboard ranges `[-40,-10]`/`[10,40]`, two-occluder three-range split and hidden-occluder visibility, front and coplanar visibility, biased-plane threshold neighbours inside and outside the bias, cubic exact endpoints, tangent bulge and zero-tangent chord, zero-length suppression, span list-order preservation, depth crossing inside a quad (behind half suppressed, front half visible), perspective near/far clipping with the far cut located, perspective occlusion, viewport-edge clipping, outside-viewport suppression |
| Capacity | plane `Full` before issuing, link `Full` preserving the list, zero span capacity failing the whole frame with no partial result, undersized and zero-capacity scratch `Full` for frame and pick, empty-scene frames |
| Consumer | witness build, paint/pick, map-back, orbit/pan/zoom/resize, connector occlusion spans, capture/wrong-pointer, hide fall-through pick, remove/reuse stale checks, snapshot/restore independence |
| Replay | 100 seeded Quint traces (60 steps, seed 12345) through the public API; every State field and status compared after every step, including stored link endpoints |
| Controls | directed Quint witnesses replayed, tampered `st.issued` rejected with `field st.issued:` at the right step, malformed trace rejected, independent Python/Odin vectors, and baseline/mutation/restored runs for ordering, picking and clipping on an isolated copy |

The Lean file proves the discrete ordering/picking rules (permutation,
cycle progress, foremost eligible hit) for arbitrary samples; it does not
prove floating-point geometry or Odin equivalence. The Quint model covers
the two-slot lifetime/capture state machine; geometry, capacity overflow,
allocator failure and persistence are covered by the native tests above.
