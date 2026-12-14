# Diagram geometry checks

The integration run passed 46 native tests with Odin vet enabled.
Raven audited 94 theorems in Geometry.lean. The axiom report contains
only propext, Classical.choice and Quot.sound. Run `mise run test:diagram`
for both checks.

## Test inventory

- `diagram_test.odin`: tests transcribed by hand from the Rust fixtures.
- `oracle_test.odin`: seeded randomized tests against independent oracles.
- `standalone_test.odin` (R2, not yet compiled or run): standalone `hit_test_point` and
  `marquee_select` against a caller-owned index with custom bounds, `index_rebuild`,
  and reversed-rectangle `cells_for`.
- `alloc_test.odin`:
  - Tracking-allocator leak and bad-free checks on build and destroy.
  - Fail-the-Nth-allocation injection for `scene_build` and `index_upsert`, which checks that state is unchanged after a failure.
  - Slot recycling in the spatial index.
  - Zero allocations in 2000 iterations of hit, marquee, snap and camera/port transforms.
  - Known-geometry hits.

## Review done by reading only

I read `fixed.odin`, `camera.odin` and `alloc_test.odin` in full and found no defects by inspection. This is not a substitute for compiling.

- The camera arithmetic widens to i128 and truncates toward zero, as the Rust code does.
- Table bounds are guarded in `sin_quarter` and `atan_octant`.
- `alloc_test.odin` ends each failure-injection iteration by destroying its tracker, so a leak shows up as a failed expectation and not as an abort.

I did not read `port.odin`, `model.odin`, `shape.odin`, `eval.odin`, `spatial.odin`, `routing.odin`, `hit_test.odin`, `diagram_test.odin`, `oracle_test.odin` or `proofs/Geometry.lean` in this stage.

## Coverage limits

The floating-point tests use tolerances for libm rounding. The geometry
oracles are hand-written. Direct comparison with exported Rust fixture
rows remains outstanding.

## Regression

The spatial mutation oracle exposed an invalid bucket lookup on replacement.
When an ID was the sole occupant of a cell shared by its old and new bounds,
detaching the old entry removed the previously reserved bucket. Detach
now preserves those cells through the insertion. The minimal example in
`spatial_boundaries_updates_invalid` shrinks a three-cell rectangle into
its middle cell and checks that the same ID is still returned exactly once.
