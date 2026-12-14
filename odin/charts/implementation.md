# Charts implementation record

Implements `design.md` for package `charts` (Odin dev-2026-12, macOS). Port of
`crates/emaki-core/src/charts/{mod,scale,arc,tooltip}.rs` at 6937479.

**Verification status: nothing in this package has been compiled or run.** The
implementing session had no approved shell (`mise exec` was refused), so every
file was written with Read/Write/Edit only. Treat all of it as unverified until
the commands under "Unverified checks" pass.

## Files (all under `odin/charts`)

- `charts.odin`: `Point2`, `Size2`, `Rect2`, `OptionalF32`, `Status`, rect
  helpers, the four sanitizers, `format_compact_value`, private Rust-compatible
  numeric helpers and the libm foreign block.
- `scale.odin`: `NiceScale`, layout and label types, `Storage`,
  `init_storage`, `destroy_storage`, `default_stacked_bar_layout_params`,
  `nice_y_ticks`, `compute_stacked_bar_layout`, `hit_test_bar_column`,
  `compute_x_axis_labels`.
- `arc.odin`: ring geometry, `donut_arc_cubics`, sweep and full-circle helpers,
  `default_threshold_stops`, `classify_threshold`, `effective_health_percent`.
- `tooltip.odin`: tooltip types, `tooltip_target_width`,
  `row_needs_vertical_stack`, `estimate_wrapped_lines`,
  `place_floating_tooltip`, `compute_tooltip_layout`,
  `tooltip_bridge_corridor`, `resolve_tooltip_pointer`.
- `charts_test.odin`: native tests (see below).
- `proofs/Charts.lean`: the original `Emaki.Charts` namespace.

Public names, structs and signatures match the "Public interface" block of
`design.md` exactly, so the coordinator's oracle can import them as written.

## Decisions

- **Rust min/max/clamp.** Odin's builtin `min`/`max` differ from Rust for NaN, so
  `f32_min`, `f32_max`, `f64_max`, `clamp_f32` and `clamp_f64` reproduce Rust:
  a single NaN selects the other operand, `-0` orders below `+0`, and clamp
  applies the lower bound first then the upper bound without Rust's argument
  assertion (the asserting inputs are unreachable, see below).
- **No reassociation.** Every f32/f64 expression keeps the Rust left-to-right
  order. `4/3`, `1 - 1e-4` and the arc constants are computed from typed
  runtime variables or exact bit patterns (`TAU` = `0x40C90FDB`, `FRAC_PI_2` =
  `0x3FC90FDB`) so no constant folding can change the rounding.
- **Casts.** `float_to_u64_sat` reproduces Rust's saturating `as usize`
  (NaN and negatives give 0, values at or above 2^64 give `max(u64)`).
- **Transcendentals.** `log10`, `pow` and `tanf` call libm through `system:System`
  for the same host-libm results as Rust. Someone changed the sine/cosine
  binding on disk to `__sincosf_stret` returning `struct {sin, cos: f32}` while
  the file was being written. I left it. It matches how LLVM lowers Rust's
  `sin_cos` on Darwin, but the two-float C return ABI through Odin is
  **unverified** here and is the first thing to check if arc tests fail.
- **Formatting.** `format_fixed` is exact: it decomposes the f64, multiplies the
  53-bit mantissa by 10^prec in a fixed `[40]u32` big integer, shifts, rounds
  half to even on the discarded bits, and converts to decimal in 9-digit chunks.
  It uses only stack scratch (400 bytes), so there is no allocation. It does not
  depend on Odin `strconv` rounding behavior.
- **Storage.** `init_storage` sets each dynamic array's allocator through
  `runtime.Raw_Dynamic_Array` so initialization allocates nothing. `prepare`
  checks the byte product against `max(int)`, reserves once, then resizes. On
  `Overflow` or `Allocation_Failed` it empties that array, and the layout entry
  point clears all layout arrays and returns a zero result, leaving the owner
  reusable and destructible. Segments live in one flat array and columns slice
  it, so there is no per-bucket allocation.
- **Tick count.** `nice_y_ticks` returns `Overflow` when `step_count` would make
  `step_count + 1` ticks exceed `max(int)/8`. Rust would panic in debug or wrap
  in release there, so this case is the only deliberate deviation.
- **Line-count sum.** `compute_tooltip_layout` sums row lines in `u64`, which
  wraps modulo 2^64 like Rust release builds. Debug Rust panics on that
  overflow, so compare that case only against a release oracle.
- **`Rect2.contains`** reuses `rect_valid`, which is the same predicate the
  Rust function inlines.
- **Labels.** Output is reserved at `len(bucket_centers)` then shrunk, so there
  is one reservation per call and capacity is reused.

## Tests (`charts_test.odin`)

All 16 Rust tests are ported with their original fixtures, with the design's
extra cases added. The names drop the `charts_` prefix:

`rect2_geometry_and_contains`, `sanitizers_guard_non_finite_and_bounds`,
`format_compact_value_cases`, `nice_y_ticks_edge_and_scale_cases`,
`stacked_bar_layout_cases`, `hit_test_bar_column_boundaries`,
`x_axis_labels_compact_and_roomy_regressions`,
`donut_ring_geometry_guards_and_stroke_clamp`,
`donut_arc_cubics_counts_and_radial_accuracy`,
`threshold_classification_and_health_inversion`,
`place_floating_tooltip_right_flip_and_clamp`,
`tooltip_layout_fits_in_plot_and_fits_in_viewport`,
`tooltip_layout_width_induced_wrapping_rows_only_regression`,
`tooltip_layout_pinned_overflow_whole_panel_regression`,
`tooltip_layout_tall_12_series_rows_only_and_helpers`,
`resolve_tooltip_pointer_and_bridge_corridor_all_directions`.

Extra native tests:

- `storage_reuse_has_no_allocation_growth`: tracking allocator, warmed
  capacity, 50 repeated layouts plus label runs, allocation count must not
  change, and labels survive a layout call.
- `allocation_failure_cleans_up_and_owner_stays_reusable`: failing allocator
  allowing 0..5 growth requests, checks the zero result, recovery on the same
  owner, label failure and no leaks.
- `independent_owners_do_not_alias`.
- `speed_layout_labels_hits_and_tooltips`: logs timings and sizes for a 2000 by
  8 layout, last-slot hits, 2000 labels and a 10000-row tooltip. It records but
  never fails on timing.

Expected values were derived by hand from the Rust arithmetic. They have not
been confirmed by a run, so a failing expectation may be a wrong expectation
rather than a port defect. Compare with the Rust oracle before changing
production code.

## Proofs

`proofs/Charts.lean` is the original `proofs/Emaki/Charts.lean` unchanged apart
from the header and comments. Definitions, helper lemmas and all seven public
theorems are kept (`normalizeStops_wf`, `classifyThreshold_monotone`,
`effectiveHealth_bounds`, `placeTooltip_in_bounds`,
`selectVisibleLabels_non_overlapping`, `selectVisibleLabels_sorted`,
`selectVisibleLabels_in_bounds`). Each theorem has a comment naming the Odin
procedure and branch it corresponds to. No `sorry`, `admit` or axioms were
added. The proof still needs a Raven run to confirm it compiles on the pinned
Lean 4.36.0, since the source was last checked there before the migration.

Proof scope matches design.md: these are exact-domain models. IEEE rounding,
invalid data, allocation, libm, formatting, scroll modes and routing are covered
only by native and oracle tests.

## Unverified checks

Run from the repository root in the foreground, recording each exit status next
to its log. I did not run any of them.

```sh
mkdir -p .raven
mise exec -- odin test odin/charts -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/charts-test >.raven/charts-test.log 2>&1
mise exec -- odin test odin/charts -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/charts-speed >.raven/charts-speed.log 2>&1
mise exec -- .raven/raven lean prove odin/charts/proofs/Charts.lean >.raven/charts-proof.log 2>&1
```

Likeliest first-compile problems, since nothing was built:

1. `-vet` shadowing or unused-variable complaints in the tests.
2. The `__sincosf_stret` struct return binding in `charts.odin`.
3. `@(private)` on globals and the `foreign import libm` placement.
4. Expectation errors in hand-computed test values (see above).

## Not done

- No task wiring: `mise.toml` is untouched and `mise run test` does not yet know
  about this package. The coordinator adds `test:charts`, the independent Rust
  oracle and the inventory entries.
- No `tests.md` or `review.md`; those belong to the coordinator after a real run.

## Round 2 (closes the three Low notes in `review.md`)

The first review (`review.md`, APPROVE) ran every check in a real shell. The
"nothing compiled" text above is historical; the round 1 results are in
`review.md`. Round 2 changed only `odin/charts`.

1. **Lean link and witnesses.** `compute_x_axis_labels` (`scale.odin`) now
   carries a doc comment naming `selectVisibleLabels`, `placeOne` and
   `canPlace`. `proofs/Charts.lean` gained section 4: closed `rfl` examples
   with the same fixtures as the Odin tests. They cover default threshold
   edges and stop normalization, `effectiveHealth`, the five
   `placeTooltip` cases and wide, narrow, gap-equality (accept), gap-minus-one
   (reject) and skipped-index label cases. The seven public theorems and
   helper lemmas are untouched.
2. **Allocator and counter guards.** `prepare` now fails with
   `Allocation_Failed` when growth is needed and the array has no allocator
   (zero `Storage`, or `init_storage` with a zero `runtime.Allocator`), instead
   of Odin falling back to `context.allocator`. No-growth calls still return
   `Ok`. `compute_stacked_bar_layout` checks `segment_total == max(int)` before
   incrementing and returns `Overflow`. `design.md` documents both.
   Rust-equivalent behavior, the Darwin `__sincosf_stret` ABI binding and the
   public signatures are unchanged.
3. **Test gaps and notes.** Added `sanitize_fraction` assertions for `-0.0` and
   `1.0 +- 1 ULP`, `test_prepare_overflow_and_missing_allocator_guards`
   (white-box `Overflow`, zero allocator through `nice_y_ticks`, layout and
   labels with a tracked `context.allocator` that must stay empty) and
   `test_x_axis_labels_gap_boundary_matches_lean_witnesses`. Test count is now
   `22` in `charts_test.odin` plus `28` in `charts_independent_test.odin`, `50`
   in total. `tests.md` status is refreshed.

Verification status for round 2: the implementing session's shell refused
`mise run test:charts` (approval required), so the new code, tests and Lean
examples are **not yet compiled or run**. See `review-r2.md` and `tests.md`.
