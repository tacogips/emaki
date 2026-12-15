# odin/diagram implementation (geometry stage)

Port of Rust `emaki-diagram-core` (`.raven/emaki-baseline/crates/emaki-diagram-core`):
camera, spatial, routing, port, hit_test, and the model/shape geometry they need.
Formula parser, reducer, command serialization and SVG are out of scope. There is
no drawing backend.

## Verification

Run `mise run test:diagram` to exercise the native geometry suite and
audit Geometry.lean with Raven. The repository-wide test task includes
both checks. See [test coverage](tests.md) for the remaining gaps.

## Files

- `fixed.odin`: `Status`, Rust-compatible numeric helpers (saturating casts,
  half-away rounding, `rem_euclid`), `hypot`, integer sqrt, sine/atan tables,
  guide ops, builtin variables.
- `camera.odin`: fixed-point and f64 camera transforms, zoom-at, fit-to-bounds, visible rect.
- `port.odin`: span interpolation, flips, port and direction transforms.
- `model.odin`, `shape.odin`: borrowed document, element, connector, style, shape and catalog types.
- `eval.odin`: guide/path evaluation, flattening, fallback shape, adjust-handle drag.
- `spatial.odin`: grid spatial index and query scratch.
- `routing.odin`: endpoint resolution, straight, manual and orthogonal routing, arrowheads.
- `hit_testing.odin`: prepared scene, point hit, marquee, selection handles, rotate, port snap.
- `diagram_test.odin`, `oracle_test.odin`, `alloc_test.odin`: tests (see below).
- `proofs/Geometry.lean`: Lean model and proofs.

## Decisions

- **Ownership.** Documents and catalogs are borrowed, not copied. `Spatial_Index`
  and `Prepared_Scene` store their `mem.Allocator` and own everything they
  allocate. `*_destroy` releases it.
- **Allocation discipline.** Hit tests, transforms and snapping allocate nothing.
  Query scratch is caller-owned and reusable. Caller-buffer queries return the
  required count with `.Insufficient_Space`. Index mutations stage all fallible
  allocations before the first write, so a failure leaves the index unchanged.
  Removal and clear never allocate (pre-reserved free arrays).
- **Own hash tables** (open addressing with tombstones) instead of `map`, so
  failure is reported as `Status` rather than a panic.
- **Fixed point.** i64 hundredths, 60000 angle units per degree, u32 scales of
  10000. Products widen to i128, divide truncating toward zero, and narrow with
  low-64-bit wrap, matching Rust `as` semantics. f64 to int saturates, NaN gives 0.
- **Candidate order.** Spatial queries return candidates ordered by bytewise (z, id).
  Hit tests walk descending order and try element before connector. Selection
  handles are tested adjust, rotate, then resize clockwise from NW.
- **Routing.** The orthogonal avoidance search tries the 33 offsets (0, ±12 … ±192)
  on the primary axis, then on the alternate axis. If all fail it keeps the last
  primary candidate. Cleanup dedups at 1e-9.
- **Style.** `Visual_Style` holds only `stroke_width`, which is all this stage needs.
  Style resolution is allocation-free with a 256-deep chain bound.
- **Catalog lookup** is a linear scan.
- **`Path_Def.no_stroke`** has inverted polarity from Rust's `stroke` flag, so the
  zero value keeps strokes on.
- **Scenes** are built per `scene_id`.
- **`hypot`** uses scaled sqrt and may differ from libm by one ulp. Tests use tolerances.
- A connector sharing an ID with an element replaces the element's index entry, as in Rust.
- A missing shape definition uses the fallback shape.

## Tests

- `diagram_test.odin`: transcriptions of the Rust test fixtures (camera, port, model,
  spatial incl. seed-7 brute force, routing, arrowheads, hit, eval, scene order,
  marquee, handles, snapping).
- `oracle_test.odin`: independent oracles. Sign-magnitude u128 arithmetic for the
  camera and port seeded rows plus extremes, brute-force spatial mutation (3000 steps),
  Liang-Barsky for orthogonal routing, and polygon and stroked-line hit oracles.
- `alloc_test.odin`: tracking-allocator leak checks, fail-Nth-allocation injection,
  slot recycling, zero allocation in repeated hit, snap and transform calls.
- Deviation: Rust-produced output rows could not be extracted (no shell). The tests
  regenerate the same seeded inputs and compare against the independent oracle.

## Lean (`proofs/Geometry.lean`)

Exact Int model. Covers interval and box overlap, union and expansion enclosure,
cell floor monotonicity, candidate filtering and oversized inclusion, axis-aligned
segment collision, route alignment and bend bounds, the first-clear search
(soundness, minimality, none, concat), offset injectivity and bounds, span
interpolation, flip involution, direction range and periodicity, zoom clamp and
zoom-at anchor preservation. It was written without `sorry`, axioms, `if_pos` or
`if_neg`. Case splits use `by_cases` and `simp`. The review run
(`.raven/review-lean-prove.log`, exit 0) audited it as 113 declarations and 95
theorems with only the standard axioms. R2 changed only a docstring (`truncDiv`
requires a positive divisor); re-run `.raven/raven lean prove` to confirm.
f64 behavior is covered by the numerical tests, not by proof.

## R2 corrections (review findings 1-4)

Not compiled or run in this session: the shell needed approval that was not
available, so every R2 change below is unverified until the commands at the end run.

- Finding 1: `hit_testing.odin` now has standalone `hit_test_point` and `marquee_select`
  over a caller-owned `Spatial_Index`, matching `hit_test.rs`. The supplied index decides
  candidates and order; the document decides visibility, scene and geometry (first visible
  scene element with the ID, then first scene connector with the ID, as Rust `find`).
  `marquee_select` allocates nothing. `hit_test_point` takes a caller-owned `Hit_Scratch`
  (eval scratch, obstacle and route buffers that only grow). Obstacles and route are built
  lazily on the first connector candidate. The only allocation per call is the transient
  `Evaluated_Shape` of each candidate element, freed within the call on the scratch
  allocator (use an arena or temp allocator to avoid heap churn). `Prepared_Scene`,
  `scene_hit_point` and `scene_marquee` are unchanged and remain the zero-allocation path.
- Finding 3: `cells_for` rejects reversed rectangles; `cells_stage` reports `.Overflow`
  (propagated by `index_upsert`) instead of `.Out_Of_Memory`/unchecked bucket counts;
  `scene_build` documents that `ps` must be zero or destroyed; `hit_selection_handles` and
  `snap_port` document the `zoom > 0` precondition (Rust divides unclamped too).
  Not changed: `rem_euclid_f64` still uses `x - m*trunc(x/m)`; it differs from fmod only
  for `|x/m| > 2^52`, outside realistic rotation angles. Deferred, because the stdlib
  `math.mod` semantics could not be inspected here.
- Finding 4: `truncDiv` docstring now states the positive-divisor precondition.
- Finding 2 (test gaps): `standalone_test.odin` adds tests for the standalone procedures
  (including a manually populated index whose bounds differ from the document) and for
  `index_rebuild` and reversed `cells_for`. Still open: `index_rebuild` OOM rollback,
  multi-contour hole and curved-path hit tests, `.Full`-mode OOM injection, and the
  966-row formula rows. These were not in the requested R2 scope.
- Test count: previously 46 (verified by the reviewer); two tests were added and are
  not yet counted as passing. The 94/95 theorem figure is unchanged.

Commands to run (unverified): `mise exec -- odin test odin/diagram -vet -out:.raven/diagram-test`,
`.raven/raven lean prove odin/diagram/proofs/Geometry.lean`, `mise run test:diagram`.
