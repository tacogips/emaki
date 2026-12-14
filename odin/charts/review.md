# Review: `odin/charts` (Pure Chart Math, Compact Formatting, Measured Layout & Tooltip Decisions)

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` (`crates/emaki-core/src/charts/{mod,scale,arc,tooltip}.rs` and `proofs/Emaki/Charts.lean`, inspected via `git show`)
- **Targets reviewed:** `odin/charts/charts.odin`, `odin/charts/scale.odin`, `odin/charts/arc.odin`, `odin/charts/tooltip.odin`, `odin/charts/charts_test.odin`, `odin/charts/charts_independent_test.odin`, `odin/charts/proofs/Charts.lean`, `odin/charts/design.md`, `odin/charts/implementation.md`, `odin/charts/tests.md`
- **Verdict:** **APPROVE** — Functional parity with the pinned Rust baseline, IEEE-754 `f32`/`f64` operation ordering and special-value semantics (zero FMA instructions verified in `-o:speed` disassembly; Darwin `__sincosf_stret` struct-return ABI verified bit-for-bit against Rust `f32::sin_cos`), exact `format_compact_value` rounding and tier rules, caller-owned `Storage` lifecycle and failure cleanup, Lean proofs and Raven axiom audit, and all 48 Odin tests (`20` in `charts_test.odin` + `28` in `charts_independent_test.odin`) verify cleanly. Independent foreground execution of all `design.md` verification commands plus `-vet` check, `-disable-assert`, direct `lean` typecheck, pinned Rust unit tests (`16/16`), and a `1,422`-case independent Rust vs Odin bit-for-bit differential oracle (in both `-o:none` and `-o:speed`) passes with exit code `0` and `0` mismatches. Three low-severity, non-blocking findings are recorded below.

---

## Independent verification results

All commands were executed independently in the foreground from the repository root with complete logs saved under `.raven/`. No production code, tests, Lean proofs, `mise.toml`, or repository files outside `odin/charts/review.md` were edited.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`-vet`) | `mise exec -- odin check odin/charts -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/charts-review-check.log`) |
| Odin tests (`-vet`, memory checks) | `mise exec -- odin test odin/charts -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/charts-review-test` | `0` | **48/48 passed** in 267.749ms, 0 leaks, 0 bad frees (`.raven/charts-review-test.log`) |
| Odin tests (`-vet`, `-o:speed`, memory checks) | `mise exec -- odin test odin/charts -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/charts-review-speed` | `0` | **48/48 passed** in 33.35ms, 0 leaks, 0 bad frees (`.raven/charts-review-speed.log`) |
| Odin tests (`-disable-assert`, memory checks) | `mise exec -- odin test odin/charts -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -disable-assert -out:.raven/charts-review-noassert` | `0` | **48/48 passed** in 203.515ms, 0 leaks, 0 bad frees (`.raven/charts-review-noassert.log`) |
| Lean proofs & Raven axiom audit | `mise exec -- .raven/raven lean prove odin/charts/proofs/Charts.lean` | `0` | `axiom audit ok: odin/charts/proofs/Charts.lean (241 declarations, 87 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/charts-review-proof.log`) |
| Lean direct typecheck | `mise exec -- lean odin/charts/proofs/Charts.lean` | `0` | Clean, 0 warnings/errors (`.raven/charts-review-lean-direct.log`) |
| Pinned Rust unit tests (`rustc 1.100.1 --edition 2024`) | `.raven/charts-review-oracle/rust-unit-tests` | `0` | **16/16 passed** (`.raven/charts-review-rust-unit.log`) |
| Independent Rust vs Odin differential oracle | `.raven/charts-review-oracle/{rust-oracle,odin-none,odin-speed}` on `cases.txt` | `0` | **1,422/1,422 exact bit-for-bit matches** across all public procs in both `-o:none -vet` and `-o:speed -vet` (`.raven/charts-review-oracle.log`, `.raven/charts-review-oracle/cases.txt`) |

Speed measurements recorded by `test_speed_layout_labels_hits_and_tooltips` (`.raven/charts-review-speed.log`, `-o:speed`):
- `layout 100x(2000 buckets x 8 series) = 12.46ms` (`cols=2000`, `segs=16000`), `10000 last-slot hits = 15.272ms`, `labels 100x2000 = 0.95ms` (`kept 200000`), `tooltip 100x10000 rows = 3.256ms` (`sink 21200.0 18004496.0`).

Additional static & binary checks:
- **FMA check (`objdump -d .raven/charts-review-oracle/odin-speed`):** `0` `fmadd`/`fmsub`/`fnmadd`/`fnmsub`/`fmla`/`fmls`/`fnmla`/`fnmls` instructions in the entire speed binary.
- **`__sincosf_stret` ABI check (`objdump -d .raven/charts-review-oracle/odin-none`):** Darwin ARM64 HFA return `(s0 = sin, s1 = cos)` is unpacked directly by `c_sincosf :: proc(x: f32) -> struct {sin, cos: f32}` and matches Rust `f32::sin_cos()` bit-for-bit across all `112` `ARC` oracle cases (including quarter boundaries, `1e30` start angles, negative angles, tiny sweeps, and random finite inputs).
- **Dependencies:** Package sources import only `base:runtime`, `core:math` (`floor`/`ceil`), and `foreign import libm "system:System"` (`log10`, `pow`, `__sincosf_stret`, `tanf`); zero external dependencies, no UI backend, no Lean runtime dependency.
- **`mise.toml` untouched by this package:** `odin/charts` is not yet wired into `mise.toml` (reserved for coordinator integration per `design.md:377`).

---

## Independent audit summary

### 1. Public contract & encapsulation (`design.md`, `charts.odin`, `scale.odin`, `arc.odin`, `tooltip.odin`)
- All `59` public declarations (`26` structs/enums and `33` procedures) match `design.md:24-141` in exact symbol name, struct field name/order/type, enum ordinal order, and procedure signature, with `0` missing and `0` unintended extra public symbols.
- Every internal helper, constant, global, struct, and foreign libm binding (`is_finite`, `is_neg_zero`, `f32_min`, `f32_max`, `f64_max`, `clamp_f32`, `clamp_f64`, `float_to_u64_sat`, `rect_valid`, `BIG_LIMBS`, `SCRATCH_LEN`, `format_scaled`, `trim_decimal`, `format_fixed`, `big_shl`, `big_shr_round_even`, `c_log10`, `c_pow`, `c_sincosf`, `c_tanf`, `set_array_allocator`, `prepare`, `Scale_Plan`, `plan_scale`, `series_visible`, `value_to_y`, `clear_layout_views`, `TAU_F32`, `FRAC_PI_2_F32`, `sanitize_stop`, `sanitize_coord`) is marked `@(private)`.
- Verified import path `import c "../../odin/charts"` (`design.md:19`) via `.raven/charts-review-oracle/main.odin`, compiling cleanly with `-vet` in both `-o:none` and `-o:speed`.

### 2. Functional & IEEE-754 parity (`mod.rs`, `scale.rs`, `arc.rs`, `tooltip.rs`)
- **Geometry, sanitizers & compact formatting (`charts.odin` vs `mod.rs`):** `rect_zero`, `rect_from_size`, `left`/`right`/`top`/`bottom`, `contains`, `sanitize_non_negative`, `sanitize_non_negative_f32`, `sanitize_percent`, and `sanitize_fraction` match Rust line-for-line including signed zero canonicalization to `+0.0`, `+inf -> 0.0`, and overflowing edges. `f32_min`/`f32_max`/`f64_max`/`clamp_f32`/`clamp_f64`/`float_to_u64_sat` match Rust IEEE minNum/maxNum, non-panicking clamp (`-0.0` preservation), and saturating float-to-`u64` casts. `format_compact_value` uses exact `[40]u32` mantissa arithmetic (`1280` bits covering subnormal `e = -1074` through `f64::MAX` `e = 971`) with round-nearest ties-to-even, zero allocation, no partial writes on short `dst`, and 301-byte `f64::MAX` output (`<= 320`); matched Rust across all `500+` oracle `FMT` cases including subnormals, binary midpoints, tier boundaries, and random `f64` bit patterns.
- **Scale, stacked bars, hit testing & X-axis labels (`scale.odin` vs `scale.rs`):** `default_stacked_bar_layout_params`, `nice_y_ticks`, `compute_stacked_bar_layout`, `hit_test_bar_column`, and `compute_x_axis_labels` match Rust in arithmetic order, `log10`/`pow` libm calls, saturating `step_count` loop and overflow fallback, valid-plot empty-bucket gridlines, invalid-plot fallback preserving `plot_rect` verbatim, visible-series defaulting, overflowing sums, zero-height segment retention, slot hit-test order with right-edge/crack fallback, and unsorted input-order label clamping/alignment/gap checks.
- **Donut rings, arcs & thresholds (`arc.odin` vs `arc.rs`):** `compute_donut_ring_geometry`, `donut_arc_cubics`, `progress_to_sweep_rad`, `is_full_circle`, `default_threshold_stops`, `classify_threshold`, and `effective_health_percent` match Rust bit-for-bit, including exact `TAU` (`0x40C90FDB`), `FRAC_PI_2` (`0x3FC90FDB`), `f32(4.0)/f32(3.0)` (`0x3faaaaab`), `f32(1.0) - f32(1e-4)`, `(radius * k) * cos`/`sin` left association, running-maximum stop normalization, and non-finite stop defaults.
- **Tooltip sizing, placement, scroll modes & pointer routing (`tooltip.odin` vs `tooltip.rs`):** `tooltip_target_width`, `row_needs_vertical_stack`, `estimate_wrapped_lines`, `place_floating_tooltip`, `compute_tooltip_layout`, `tooltip_bridge_corridor`, and `resolve_tooltip_pointer` match Rust in left-associated sums, separate per-field sanitization, `u64` wrap matching release Rust, plot-first vs viewport-fit vs constrained priority, `RowsOnly`/`WholePanel` cutoff and `scroll_rows`, right-prefer/left-flip/clamp, horizontal-wins diagonal bridge corridors, and pointer action precedence.

### 3. Ownership, storage reuse & overflow safety (`scale.odin`, `charts.odin`)
- `init_storage` binds all five dynamic arrays to the explicit caller allocator without allocating. `destroy_storage` frees each array once and zeroes `Storage` (idempotent).
- `compute_stacked_bar_layout` counts visible positive segments in the total scan, checks `n < 0 || n > max(int) / size_of(T)` in `prepare`, and reserves a single flat `s.segments` backing array sliced per column (zero per-bucket/per-point allocations).
- `nice_y_ticks` guards `plan.step_count >= u64(max(int)) / size_of(f64)` before `int(plan.step_count) + 1`, returning `.Overflow`.
- On allocation failure at any growth point (`ticks`, `gridlines`, `columns`, `segments`, `labels`), affected views are cleared, zero results and `.Allocation_Failed` are returned, `s.labels` survives layout calls (and vice versa), and the owner remains reusable and leak-free (`test_allocation_failure_cleans_up_and_owner_stays_reusable` and `test_storage_reuse_has_no_allocation_growth`).

### 4. Lean proofs & Raven verification (`odin/charts/proofs/Charts.lean`)
- Pure Lean core only (zero `sorry`/`admit`/`partial`/`unsafe`/custom axioms; verified by both `.raven/raven lean prove` and `lean`).
- Exact diff against `6937479572a8e8fa83aecd514469fa73a44d409d:proofs/Emaki/Charts.lean` confirms all original definitions, helper lemmas (`placeOne_spec`, `selectVisibleLabelsAux_head_ge`, `selectVisibleLabelsAux_non_overlapping`, `selectVisibleLabelsAux_mem_source`, `pairwise_to_adjacent`, `selectVisibleLabelsAux_pairwise_idx`), and all 7 public theorems (`normalizeStops_wf`, `classifyThreshold_monotone`, `effectiveHealth_bounds`, `placeTooltip_in_bounds`, `selectVisibleLabels_non_overlapping`, `selectVisibleLabels_sorted`, `selectVisibleLabels_in_bounds`) are preserved unchanged with Odin branch-link comments and explicit scope boundaries.
- Independently checked `18` concrete `rfl` exact-domain witness assertions in Lean (`.raven/charts-review-oracle/WitnessCheck.lean`, exit `0`) matching the Odin threshold, tooltip placement, and doubled-integer label test fixtures.

### 5. Native & independent tests (`charts_test.odin`, `charts_independent_test.odin`)
- All 16 Rust test suites from `design.md:333-350` are ported with original fixtures, tolerances, and additional edge cases in `charts_test.odin` (`20` tests total including warmed reuse, failure injection across 0..5 allowed allocations, non-aliasing owners, and speed measurement).
- `charts_independent_test.odin` adds `28` independent invariant, randomized sweep, boundary, integration, and tracking-allocator tests (`48` total tests, all passing under `-vet`, `-o:speed`, and `-disable-assert` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`).

---

## Actionable findings

### High / Medium (blocking)

None.

### Low (non-blocking)

1. **Missing Lean-link comment on `compute_x_axis_labels` and no in-file Lean witness checks (`odin/charts/scale.odin:401-403`, `odin/charts/proofs/Charts.lean`, `odin/charts/design.md:303-304, 316-320`)**
   - **Detail:** `arc.odin:144,163` and `tooltip.odin:115` include source comments linking `classify_threshold`, `effective_health_percent`, and `place_floating_tooltip` to their Lean models in `proofs/Charts.lean`, whereas `scale.odin:401-403` omits the corresponding link comment on `compute_x_axis_labels` (`selectVisibleLabels` / `placeOne` / `canPlace`). In addition, `design.md:303-304` calls to test both sides on shared exact-domain witnesses; while the Odin tests exercise those exact-domain fixtures, `proofs/Charts.lean` has no concrete `example ... := rfl` witness checks on the Lean side (verified externally in this review via `.raven/charts-review-oracle/WitnessCheck.lean`).
   - **Action:** Add a doc comment linking `compute_x_axis_labels` to `selectVisibleLabels (proofs/Charts.lean)` in `scale.odin`, and optionally add `example ... := rfl` shared exact-domain witness checks to `proofs/Charts.lean`.

2. **Uninitialized / nil-procedure allocator silently falls back to `context.allocator`, and unguarded `segment_total` increment (`odin/charts/scale.odin:69-112, 268-277`)**
   - **Detail:** `design.md:147` requires initializing `Storage` with an explicit allocator, but if a caller passes a zero-value `runtime.Allocator{}` (or omits `init_storage`), Odin's `reserve`/`resize` in `prepare` silently defaults `arr.allocator` to `context.allocator` instead of failing. Also, `segment_total += 1` (`scale.odin:276`) lacks an explicit overflow check before `prepare` (physically unreachable to wrap 64-bit `int` via iteration, though an explicit `segment_total == max(int)` check matches `design.md:155-156` defense-in-depth).
   - **Action:** Optionally check `s.allocator.procedure == nil` in `prepare` (or assert in `init_storage`) and guard `segment_total == max(int)` -> `.Overflow` in `compute_stacked_bar_layout`.

3. **Minor test-case gaps and stale `NOT RUN` / test-count notes in documentation (`odin/charts/charts_test.odin:183-188`, `odin/charts/implementation.md:6-9, 127-151`, `odin/charts/tests.md:3-26, 76-106`)**
   - **Detail:**
     - `test_sanitizers_guard_non_finite_and_bounds` tests `NEG_ZERO_F32` and `100.0 + 1 ULP` for `sanitize_percent`, but omits `NEG_ZERO_F32` and `1.0 ± 1 ULP` (`0x3f7fffff` / `0x3f800001`) for `sanitize_fraction` (both verified bit-for-bit against Rust in this review's oracle).
     - Neither test file exercises the `.Overflow` return path (e.g., via a white-box call to `prepare(&s.ticks, max(int))`).
     - `implementation.md` and `tests.md` still state that nothing was compiled or run (written during earlier sandboxed steps), and the `test` handoff summary reported `29` tests in `charts_independent_test.odin` whereas the file defines `28` `@(test)` procedures (`20` in `charts_test.odin` + `28` in `charts_independent_test.odin` = `48` total).
   - **Action:** Add `NEG_ZERO_F32` and `1.0 ± 1 ULP` assertions for `sanitize_fraction` and a white-box `prepare` `.Overflow` test, and refresh the verification status in `implementation.md` and `tests.md` once coordinator integration completes.
