# odin/space tests

In-package tests live in `space_test.odin`, `geometry_test.odin`,
`connector_test.odin` and `coverage_test.odin` (all `#+test`, package
`space`). The additional file adds independent ray/scaled-mapping
references, boundary and threshold neighbours, a winding-reversal
counterexample, restore allocation failure, ownership-copy checks, a
seeded replay against an independent state model, and connector
bias/multi-occluder cases, tilted-camera ray references, grazing
ray/plane denominator threshold neighbours, viewport resize boundaries,
serial-exhaustion precedence, restore viewport/camera/capacity
validation, copied-owner rejection, billboard-to-fixed update switching,
cubic mid-span occlusion, and scratch reuse after a `Full` failure. It
also adds default-camera literals with init rejection atomicity and
scratch double-init rejection, a nil/zero-owner query sweep, interaction
precedence mirrors (Busy/Hidden before zero pointer, cancel preserving
focus, hiding the focused non-owner), perspective raster by minimum
corner depth, a pitch-clamp boundary projection reference, restore of a
reordered snapshot plane list, resolve/connector 1e9 boundary neighbours
with derived-overflow `Miss`, depth-rejected behind-eye pick fall-through
and non-occlusion, allocation-free empty snapshots, and zero heap traffic
on hidden-only miss frames/picks. Regression: the shuffled-permutation
test drives the `distinct_seq` loop (`for sp, si in specs`) whose reversed
variable order previously failed compilation of the whole test package. It
also adds record serial-order/value checks after slot reuse, tight
overlap tie-threshold neighbours, derived pan/zoom bound clamps,
outside-viewport ray validity, tampered restore geometry/dead-link and
destroyed-snapshot rejection, a fault-allocator full-lifecycle leak
check, and perspective connector world-fraction endpoint values. The coordinator runs
`odin test odin/space -vet -o:none` and `-o:speed` with
`ODIN_TEST_RANDOM_SEED=12345` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, the
`consumer/` program in both modes (expecting `SPACE_CONSUMER_OK`), the
Quint replay of 100 traces at seed 12345, and `controls.py` in a fresh
evidence directory (expecting `SPACE_CONTROLS_OK`). See
[implementation.md](implementation.md) for the verification split; results
are recorded by the verify step's log, not claimed here.

| Area | Tests |
| --- | --- |
| Lifecycle | nil/zero owners, zero allocator, double init, idempotent destroy, reinit after destroy, nil snapshot/owner restore rejection, nil/zero-owner query sweep (every operation Invalid/zero, owner reusable afterwards), default-camera literals, init rejection before any allocation, scratch double-init rejection with the live scratch still usable |
| Storage | add/get/update, visibility preservation on update, lowest-slot reuse, serial monotonicity, capacity-before-issue, stale zero/removed/reused handles, restored slot rebuild in serial order |
| Ownership | add/get/slot_at/camera_of/connector_at return independent copies, set_connectors copies the caller list, snapshot independence in both directions, billboard identity orientation storage, shallow-copied Scene/Scratch owners rejected by add/get/frame and copy destroy frees nothing |
| Validation | NaN/Inf, zero and oversized dimensions, scaled-side bound, zero quaternion, atomic failed edits, Stale-before-Invalid precedence, camera FOV/near/far/distance/target bounds at and past each limit, yaw wrap half-turn spellings, pitch clamp, orbit/zoom/pan nonfinite and overflow rejection, zoom derived-distance clamp at the 1e-6 floor, pan derived-target rejection past 1e9 with preserved target (just-inside pan succeeds), resize, dimension and quaternion-norm boundary neighbours, viewport width/height/origin boundaries at and past 1e-6/1e9 with preserved state, grazing ray/plane denominator neighbours (cosine 1e-9 hits, 1e-13 and exact edge-on miss), centre y/z and height bound neighbours, `resolve` world/fraction bounds with derived-overflow Miss and malformed anchor kind |
| Interaction | capture/focus independence, Busy (including same plane/pointer), Wrong_Pointer (including idle), Hidden-before-Busy and idle Hidden, zero-pointer Invalid on both up and down (capture preserved), hide/remove clearing owners independently, show restoring neither, matching-up focus preservation, update keeping capture, cancel/blur idempotence, Busy-before-zero-pointer and Hidden-before-Busy/zero precedence on `down`, idle `up(0)` Invalid vs nonzero Wrong_Pointer, cancel preserving focus, hiding the focused non-owner clearing focus only |
| Snapshot | deep-copy independence, serial/high-water preservation, future issuance, slot rebuild in serial order, empty-scene round trip, tampered version/duplicate serial/serial past high-water/zero serial/duplicate connector ID/dead link rejection with untouched fresh owner, tampered non-finite plane geometry and dead connector endpoint (Stale) rejection, zero and destroyed snapshot rejection, exact-fit capacity restore with stored endpoints intact, restore-over-live rejection, undersized-capacity Full, invalid restore viewport/camera and negative capacities leaving the fresh owner untouched, serial exhaustion at the u64 high-water mark (Exhausted after restore and after removal, Full before Exhausted, Invalid before Full), reordered snapshot plane list rebuilding slots in serial order |
| Allocation | fault injection at every allocation ordinal for `init`, `scratch_init`, `snapshot` and `restore` (status, zeroed reusable owner, no leaked blocks), one tracking allocator across the full init/scratch/snapshot/restore/frame lifecycle (allocs == frees, double destroy and zero owners free nothing, owner reusable), size-overflow Exhausted before any allocation, zero-capacity allocation-free init, restore Full before allocation, zero heap traffic across repeated frame/pick/edits with stable paint, zero heap traffic on hidden-only miss frames/picks, allocation-free empty snapshot succeeding under a fail-first allocator |
| Projection | independent matrix reference vs `project` (tilted/offset cameras, both projections), literal perspective vectors, near/far inclusive boundaries and just-outside point misses, orthographic offset viewport, resize/offset recomputation, independent ray vectors and ray/project inverses in both projections with offset viewports, hand-expanded tilted-camera (yaw/pitch/target) ray origin/direction reference in both projections with ray/project inverse at three client points, literal outside-viewport ray origin/direction in both projections while pick at the same client point misses, pitch-clamp boundary (stored pitch 89, yaw 180) independent projection reference |
| Mapping | seeded round trips (`to_client`/`to_local`) in both projections for billboard and fixed planes including extrapolation, independently referenced scaled fixed-plane mapping and extrapolated/scaled anchor resolution, boundary point on a tilted plane, billboard-to-fixed update under the same handle (yaw-90 billboard right edge -Z resolves; the edge-on fixed plane after update has no mapper and does not resolve) |
| Replay model | 300 seeded operations (add/remove/visibility/update/focus/blur/down/up/cancel/set_connectors, including empty-slot zero targets and never-issued serials) predicted by an independent in-test state model; status and every observable (slots, issuance, interaction, stored links) compared after every step, final frame equals the visible live set |
| Ordering | physical witness (paint `[3,12]`, pick 12 where centre sorting picks 3), winding-reversed witness variant, Lean tilted/tied/cyclic vectors through `emit_paint`, four-cycle and chorded-cycle fallback plus diamond-DAG topological emission and degenerate n=0/n=1 self-edge cases, a true 3D geometric cycle (three tilted strips, overlap-centroid cycle A->C->B->A, paint `[A,C,B]` with pick agreement at every pairwise overlap), overlap depth tie-threshold neighbours just inside and outside the threshold (9e-7 inside vs 1.2e-6 outside at threshold 9.6e-7), records in serial order with independent corner/depth/raster values after slot reuse, equal-depth tie priority, far-to-near disjoint order, seeded permutation/no-duplicate checks across slot reuse, hidden and removed serials, shuffled-insertion paint invariance (distinct-depth identity order invariant, ties by ascending serial, over slot reuse), and records covering every live plane with paint exactly the Displayed subset |
| Picking | foremost hit by reverse stack scan, three-plane stack fall-through, edge-on front plane fall-through, hidden fall-through, both-hidden miss, half-open viewport miss vs nonfinite invalid, edge tolerance neighbours just inside (clamped) and beyond the tolerance, recomputation after camera pan (no stale frame), depth-rejected behind-eye plane fall-through to the displayed plane beneath |
| Classification | precedence Hidden > Depth_Rejected > Degenerate > Side_Culled > Displayed (including hidden-behind, edge-on-behind and edge-on-side planes), whole-plane near/far straddle rejection, near/far-inclusive displayed planes, behind-camera rejection, edge-on zero-area rejection, conservative side culling at partial/wildly-outside boundaries with mapper still resolving, depth-rejected/degenerate planes failing `to_client`/`to_local`/`resolve` with Miss and suppressing whole connectors while side-culled endpoints still emit spans, `1e9` input-coordinate bounds on `ray`/`to_client`/`to_local`/`pick` (Invalid) with bounded-input derived overflow as Miss |
| Raster | quarter-octave values, clamps, exact half-up tie at `2^(-5/8)` giving `2^(-1/2)`, frame-level orthographic ratio, perspective raster from minimum corner depth on a 45-degree tilted plane where centre depth alone would give a different octave |
| Connectors | validation (duplicate/zero id including non-adjacent duplicates, bad colour, dead reference, stale preservation, bad stroke/tangent/anchor-kind/connector-kind shapes), anchor resolve/extrapolation including scaled planes, hide suppression with link retention, atomic link drop on remove, straight behind-billboard ranges `[-40,-10]`/`[10,40]`, two-occluder three-range split and hidden-occluder visibility, front and coplanar visibility, biased-plane threshold neighbours inside and outside the bias, cubic exact endpoints, tangent bulge and zero-tangent chord, zero-length suppression, span list-order preservation, depth crossing inside a quad (behind half suppressed, front half visible), zero-tangent cubic behind a billboard with the occluded middle suppressed on every chord, perspective near/far clipping with the far cut located, perspective occlusion, varying-depth perspective span endpoints at the screen-edge world fractions `t = s*D0/((1-s)*D1 + s*D0)` (client 990/1010), viewport-edge clipping, outside-viewport suppression, depth-rejected behind-eye occluder not occluding, tangent and stroke-width 1e9 inclusive boundary neighbours |
| Capacity | plane `Full` before issuing, link `Full` preserving the list, zero span capacity failing the whole frame with no partial result, undersized and zero-capacity scratch `Full` for frame and pick with no partial result, same scratch succeeding after a `Full` failure once the scene fits, empty-scene frames |
| Consumer | witness build, paint/pick, map-back, orbit/pan/zoom/resize, connector occlusion spans, capture/wrong-pointer, hide fall-through pick, remove/reuse stale checks, snapshot/restore independence; regression: every consumer plane literal sets `visible = true` (the Odin default `false` previously hid the witness planes and failed paint order in the prior verify log) |
| Replay | 100 seeded Quint traces (60 steps, seed 12345) through the public API; every State field and status compared after every step, including stored link endpoints |
| Controls | directed Quint witnesses replayed, tampered `st.issued` rejected with `field st.issued:` at the right step, non-zero unused action field rejected with `ACTION_REJECTED`, malformed trace rejected, independent Python reference values compared numerically against an Odin harness run in the evidence directory, and baseline/mutation/restored runs for ordering, picking and clipping on an isolated copy |

Reproduce from the checkout root (the verify step owns the recorded run):

```sh
ODIN_TEST_RANDOM_SEED=12345 ODIN_TEST_FAIL_ON_BAD_MEMORY=true \
  mise exec -- odin test odin/space -vet -o:none
ODIN_TEST_RANDOM_SEED=12345 ODIN_TEST_FAIL_ON_BAD_MEMORY=true \
  mise exec -- odin test odin/space -vet -o:speed
mise exec -- odin run odin/space/consumer -vet -o:none # expect SPACE_CONSUMER_OK
mise exec -- python -B odin/space/controls.py <fresh-evidence-dir> # expect SPACE_CONTROLS_OK
```

Results are pending the separate Riela verify step in this node; the
coordinator log `.raven/space-core-verify.log` is the passing evidence
once that step completes. The prior log showed all package tests passing
under `-o:none` and the consumer failing its witness paint order; the
consumer literals now set `visible = true`, and that fix is rechecked by
the consumer run above, not by the in-package tests.

The Lean file proves the discrete ordering/picking rules (permutation,
cycle progress, foremost eligible hit) for arbitrary samples; it does not
prove floating-point geometry or Odin equivalence. The Quint model covers
the two-slot lifetime/capture state machine; geometry, capacity overflow,
allocator failure and persistence are covered by the native tests above.
