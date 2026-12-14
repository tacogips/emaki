# Charts tests

## Status: nothing was compiled or run

This session could not execute any command that builds or runs code.
`mise exec -- odin ...` required approval and was refused. `python3`, `grep`,
and even read-only `git show <commit>:<path>` were refused too. No Odin test,
speed test, Lean proof or Rust comparison ran. I could not read the pinned Rust
source, so no parity claim here is checked against it.

I did not skip or weaken anything to get a green result. The work was static:
I read `charts.odin`, `scale.odin`, `arc.odin` and `tooltip.odin` against
`design.md`, and hand-derived every new expectation. Treat every test as
**unverified** until the commands below pass. Per `design.md`, a failing
assertion may be a wrong expectation rather than a port defect. Triage it
against the Rust oracle before changing production code.

Commands to run, from the repository root, in the foreground. Record each exit
status next to its log:

```sh
mkdir -p .raven
mise exec -- odin test odin/charts -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/charts-test >.raven/charts-test.log 2>&1
mise exec -- odin test odin/charts -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/charts-speed >.raven/charts-speed.log 2>&1
mise exec -- .raven/raven lean prove odin/charts/proofs/Charts.lean >.raven/charts-proof.log 2>&1
```

`mise.toml` is untouched, so `mise run test` does not include this package.
The coordinator wires that and runs the full suite.

## Files

| File | Role |
| --- | --- |
| `charts_test.odin` | 16 ported Rust tests plus the extra allocation, failure-cleanup, owner and speed tests from `design.md`. Written by the implementer. I did not change it. |
| `charts_independent_test.odin` | New in this step. All test names start with `test_ind_`. Helpers start with `ind_`. It reuses `begin_guard`, `end_guard`, `near`, `bits32`, `expect_fmt`, `base_metrics` and the NaN/Inf constants from `charts_test.odin`. |

## Independent tests (`charts_independent_test.odin`)

These check structural invariants against small reference computations such
as sums, linear scans and sweeps. They also check a few hand-derived values
whose arithmetic is exact in binary floating point. They are meant to fail
independently of the ported fixtures.

| Test | What it checks |
| --- | --- |
| `format_tier_boundaries` | NaN, Inf, negative, -0 and subnormal inputs give "0". Four-decimal, two-decimal and zero-decimal tiers. Ties to even (12.5, 13.5). 999.5 gives "1000" and 999999 gives "1000K" (no tier promotion). K, M and B suffixes. |
| `format_destination_fit` | An exact-fit buffer works. A short or nil buffer gives `("", false)` with no partial write. The result borrows `dst`. |
| `format_max_f64_fits_320_bytes` | f64::MAX formats into 320 bytes as digits plus "B". |
| `format_sweep_shape_properties` | 200 geometric values. No exponent, sign or space. No trailing dot. No trailing fractional zero. |
| `nice_ticks_known_values` | Exact tick lists. Targets clamp to 2..12. NaN and negative maximums act as zero. |
| `nice_ticks_invariants_sweep` | Targets 0..14 against 13 magnitudes (1e-300 to 1e300). First tick is 0. Last tick is the max. Ticks strictly increase. Max covers the input. Tick count is bounded by the clamped target. |
| `layout_empty_and_invalid_plot` | A valid plot with no buckets still gets gridlines. Invalid plots (zero, negative, NaN, Inf) give scale max 1, empty gridlines and columns, and the plot preserved verbatim. |
| `layout_hand_checkable_stack` | Exact gridline y values, slot, bar, segment and total values, dropped zero values, `is_topmost` and `stack_top_y`. |
| `layout_hidden_and_empty_stacks_keep_columns` | Hidden series (flags shorter than the series), NaN, Inf, negative and empty buckets all keep their column. |
| `layout_random_invariants_and_hit_oracle` | 60 seeded ragged layouts with NaN, Inf, negative and zero values and partial visibility flags. Totals, segment counts, series order, topmost, bar and slot containment and the `stack_top_y` rule are checked against a reference sum. Height telescoping is checked. Hit tests are compared against a floor-division oracle, plus edges, outside points and NaN or Inf positions. |
| `layout_param_boundaries` | Gap ratio clamps (>0.8, <0, NaN). Minimum bar width (raise, slot cap, NaN). Maximum bar width (absent, NaN and negative ignored, small). |
| `labels_random_postconditions` | 80 seeded runs with NaN centers and widths. The first valid label is kept. Indices increase. Bounds, alignment semantics and the gap rule hold exactly. |
| `labels_boundaries` | Empty input. Invalid plot left or width. Missing widths. Edge clamping with Left and Right alignment. Over-wide label. Touching with gap 0, 1 and negative. Unsorted centers are processed in input order and the later overlapping one is dropped. |
| `donut_geometry_values` | Exact center, stroke and radius. NaN, tiny and huge stroke. Side below 1 (upper bound wins). Invalid bounds. |
| `arc_cubics_counts_start_and_continuity` | Cubic counts for sweeps 0.1 to 1000. 12 o'clock start is exact. Radial accuracy. Segment-to-segment continuity. Full circle closes. |
| `arc_cubics_invalid_inputs_give_zero_count` | NaN or Inf center, non-positive radius, non-finite start, non-positive or non-finite sweep. |
| `progress_and_full_circle` | Sweep sanitization. +Inf maps to zero. `is_full_circle` threshold. |
| `threshold_sweep_and_boundaries` | Inclusive boundaries at 15, 35 and 65. Monotone classification over a 0..100 sweep for six stop sets, including unsorted, out-of-range, NaN and Inf stops. Running-maximum normalization. |
| `effective_health_percent` | Inversion, clamping, NaN. Range 0..100 for every integer percent. |
| `estimate_wrapped_lines` | Ceil. Invalid inputs give 1. A huge ratio saturates to `max(u64)`. |
| `row_needs_vertical_stack_boundary` | Strict greater-than at equality. Negative and NaN inputs. |
| `tooltip_target_width_values` | Natural, box and inner widths. Constrained flag. The minimum inner width of 1. Empty rows. NaN fields. |
| `place_floating_tooltip_values_and_bounds_sweep` | Right placement, left flip, clamps, NaN anchor. A 72 by 52 grid sweep stays inside the margins. An oversized tooltip pins to the minimum corner. |
| `compute_tooltip_layout_modes` | `FitsInPlot`, `FitsInViewport`, `ConstrainedToViewport` with `RowsOnly` and `WholePanel`. Boundary exactly at `avail_h == measured`. Width-constrained case. |
| `compute_tooltip_layout_row_lines_edges` | Zero, missing and extra `row_lines`. Header and total wraps. No rows. A `max(u64)` line count must not crash (wrap behavior itself is a release-oracle comparison). |
| `bridge_corridor_directions_and_pointer_actions` | Corridors in all four directions, touching, overlapping, invalid and diagonal. Keep, Track and Dismiss, including inclusive corners, NaN, Inf and an invalid plot. |
| `integration_layout_hits_labels_and_tooltip` | Layout, then hit test at each bar center, then labels. Layout views survive the label call. Tooltip placement stays in the viewport and the pointer on it keeps it. |
| `tracking_balanced_after_mixed_use` | A tracking allocator shows no leaks or bad frees after 20 rounds of layout, ticks and labels. A second `destroy_storage` on the zeroed owner is harmless. |

## Gaps and limitations

- **Never run.** There is no compile result, so `-vet` complaints are
  possible. The likeliest are shadowing and unused names. I avoided
  nested-proc parameter shadowing and unused loop variables by construction,
  but I did not confirm it.
- **No Rust differential.** `design.md` requires the coordinator to supply an
  independent pinned Rust oracle comparison. None exists here. The "independent"
  tests above are Odin-only invariants and hand-derived values. They do not
  prove bit-for-bit f32 or f64 parity, same-host libm agreement or the
  `__sincosf_stret` ABI behavior in `charts.odin`.
- **Highest-risk code, from a read-through:**
  1. The `__sincosf_stret` struct-return foreign binding in `charts.odin` and
     the arc tests that depend on it.
  2. Numeric edge cases: tick count at the `max(int)/8` overflow limit,
     `format_fixed` limb arithmetic for subnormals and huge values, and
     saturating casts. The sweeps cover magnitudes but not the Overflow branch,
     which is not reachable with ordinary inputs.
  3. Hand-derived expectations of any test. See the rule above.
- **Not covered:** the `Overflow` status path, a deliberate `Allocation_Failed`
  on ticks, gridline or column growth beyond what `charts_test.odin` already
  injects, and release-versus-checked differences in the tooltip line-count
  wrap. Timing is recorded by the existing speed test and never asserted.
- **Proofs:** `proofs/Charts.lean` was not checked by Raven. It makes no claim
  about floating-point rounding, formatting, allocation or the tooltip scroll
  modes. The threshold sweep and tooltip bounds tests above are executable
  counterparts to the Lean theorems, not substitutes.
- **Sandbox note:** the test file also changed on disk while I was working. I
  re-read it and kept those changes. That includes the added `core:mem` import
  and the corrected tooltip and label expectations. The checked-in text is the
  current state.

## Round 2 status

The "nothing was compiled or run" status above is historical. `review.md`
records a full real run of the round 1 suite (48 of 48 tests, Lean proofs,
Rust differential oracle).

Round 2 added two tests and extra assertions (`50` tests now: `22` in
`charts_test.odin`, `28` in `charts_independent_test.odin`):

| Test | Purpose |
| --- | --- |
| `sanitizers_guard_non_finite_and_bounds` (extended) | `sanitize_fraction` of `-0.0` is `+0.0` bits; `1.0 - 1 ULP` is kept; `1.0 + 1 ULP` saturates to `1.0`. |
| `prepare_overflow_and_missing_allocator_guards` | `prepare` returns `Overflow` for `max(int)`, `max(int)/8 + 1` and `-1`, leaves an empty reusable array. A zero allocator makes `nice_y_ticks`, layout and labels return `Allocation_Failed` with nothing allocated from `context.allocator`; empty label input still returns `Ok`. |
| `x_axis_labels_gap_boundary_matches_lean_witnesses` | Equality at `prev_right + gap` is accepted, one half unit closer is rejected, skipped zero-width inputs keep source indices. Mirrors the `rfl` examples in `proofs/Charts.lean` section 4. |

Not run in round 2: the shell refused `mise run test:charts`. Command for the
coordinator, from the repository root:

```sh
mise run test:charts
```

Expected: parity oracle, Raven proof with axiom audit (new `example`s must pass
by `rfl`), Odin tests under `-vet` with bad-memory failure, and the `-o:speed`
run, all exit `0`. If a Lean `rfl` example fails, the fixture arithmetic is
wrong, not the theorem; recheck against `placeOne`.
