# charts-bento-03-core-charts-math

- **planId**: `charts-bento-03-core-charts-math`. **planPath**: `impl-plans/active/charts-bento-03-core-charts-math.md`.
- **Wave**: 2. **dependsOn**: `["charts-bento-01-lean-charts-spec"]`.
- **Design**: `design-docs/specs/design-charts-and-bento.md` §2, §3.1–§3.8, §6.1.
- **Progress log**: `impl-plans/progress/charts-bento-03-core-charts-math.md`.
- **Evidence dir**: `tmp/charts-bento-20261211/charts-bento-03-core-charts-math/`.

## Intent & Context
Implement all GPUI-independent pure chart algorithms and their headless unit tests in zero-dependency `crates/emaki-core/src/charts/` (exported as `pub mod charts;` from `crates/emaki-core/src/lib.rs`), staying aligned with the discrete/fixed-point invariants proved in `proofs/Emaki/Charts.lean` (plan `01`). Plans `04` and `05` re-export `emaki_core::charts::*` through `emaki_gpui::kit::charts::math` and drive all chart geometry, tooltip sizing/placement/pointer routing, width-aware X-axis layout, donut arcs, and threshold classification from these exact public signatures.

## Non-goals (Do Not Do These)
- Do **not** add any third-party dependency to `crates/emaki-core/Cargo.toml` or `Cargo.toml`; `emaki-core` must remain `std`-only.
- Do **not** edit `proofs/`, `crates/emaki-gpui/`, `design-docs/`, or any existing `crates/emaki-core/src/*.rs` module other than adding `pub mod charts;` to `crates/emaki-core/src/lib.rs`.
- Do **not** put `pub use charts::*;` at the root of `crates/emaki-core/src/lib.rs` (keep geometry names like `Point2`/`Rect2` namespaced under `emaki_core::charts`).
- Do **not** introduce `.unwrap()`/`.expect()` in production code or let any `.rs` file reach 1000 lines.

## File-level Changes
- `crates/emaki-core/src/lib.rs`
  - Add `pub mod charts;` in alphabetical order (`canvas`, `charts`, `decor`, ...). No other edits.
- `crates/emaki-core/src/charts/mod.rs` (new, `< 200` lines)
  - Declare submodules `mod arc; mod scale; mod tooltip;` and re-export all public items (`pub use arc::*; pub use scale::*; pub use tooltip::*;`) so `emaki_core::charts::*` exposes a flat public API.
  - Define geometry primitives (`#[derive(Debug, Clone, Copy, PartialEq, Default)]`):
    - `Point2 { pub x: f32, pub y: f32 }`
    - `Size2 { pub width: f32, pub height: f32 }`
    - `Rect2 { pub x: f32, pub y: f32, pub width: f32, pub height: f32 }` with `#[must_use]` methods `zero()`, `from_size(Size2)`, `left()`, `right()`, `top()`, `bottom()`, `contains(Point2)`.
  - Define sanitization & formatting helpers (`#[must_use]`):
    - `sanitize_non_negative(v: f64) -> f64` (`0.0` for non-finite or `<= 0.0`, else `v`).
    - `sanitize_non_negative_f32(v: f32) -> f32` (`0.0` for non-finite or `<= 0.0`, else `v`).
    - `sanitize_percent(v: f32) -> f32` (`0.0` for non-finite, else `v.clamp(0.0, 100.0)`).
    - `sanitize_fraction(v: f32) -> f32` (`0.0` for non-finite, else `v.clamp(0.0, 1.0)`).
    - `format_compact_value(v: f64) -> String` (compact formatting: `0`, trimmed decimals for `0 < v < 10`, integers `< 1_000`, `K`/`M`/`B` suffixes; non-finite/negative sanitized safely).
- `crates/emaki-core/src/charts/scale.rs` (new, `< 450` lines including tests)
  - **Nice Y-axis ticks**:
    - `NiceScale { pub min: f64, pub max: f64, pub step: f64, pub ticks: Vec<f64> }`
    - `pub fn nice_y_ticks(max_value: f64, target_ticks: usize) -> NiceScale` — 1-2-5 Heckbert rule (design §3.2): sanitize `max_value` (fallback ceiling `1.0` when `<= 0.0`), clamp `target_ticks` to `2..=12`, guard underflowed `magnitude`, guarantee `ticks[0] == 0.0` (no `-0.0`), strictly increasing, `scale.max >= sanitize_non_negative(max_value)`.
  - **Stacked bar layout & hit-testing**:
    - `StackedBarLayoutParams { pub target_y_ticks: usize, pub bar_gap_ratio: f32, pub max_bar_width: Option<f32>, pub min_bar_width: f32 }` (`Default`: `4`, `0.28`, `Some(44.0)`, `2.0`).
    - `GridlineLayout { pub value: f64, pub y: f32 }`
    - `BarSegment { pub series_index: usize, pub value: f64, pub rect: Rect2, pub is_topmost: bool }`
    - `BarColumn { pub bucket_index: usize, pub slot_x: f32, pub slot_width: f32, pub bar_x: f32, pub bar_width: f32, pub total: f64, pub stack_top_y: f32, pub segments: Vec<BarSegment> }`
    - `StackedBarLayout { pub scale: NiceScale, pub plot_rect: Rect2, pub gridlines: Vec<GridlineLayout>, pub columns: Vec<BarColumn> }`
    - `pub fn compute_stacked_bar_layout(buckets: &[&[f64]], visible_series: &[bool], plot_rect: Rect2, params: StackedBarLayoutParams) -> StackedBarLayout` (design §3.3).
    - `pub fn hit_test_bar_column(layout: &StackedBarLayout, pos: Point2) -> Option<usize>` (design §3.4: contiguous `[slot_x, slot_x + slot_width]` bands; clamp exact right edge `pos.x == plot_rect.right()` to final column).
  - **Width-aware X-axis label layout**:
    - `LabelAnchorAlignment { Left, Center, Right }` (`Debug, Clone, Copy, PartialEq, Eq`).
    - `XAxisLabelPlacement { pub bucket_index: usize, pub center_x: f32, pub left_x: f32, pub max_width: f32, pub alignment: LabelAnchorAlignment }`.
    - `pub fn compute_x_axis_labels(bucket_centers: &[f32], label_widths: &[f32], plot_left: f32, plot_width: f32, min_gap: f32) -> Vec<XAxisLabelPlacement>` (design §3.5: skip `eff_w <= 0.0`, bound `eff_w = w.min(plot_width)`, clamp `left_x` inside `[plot_left, plot_left + plot_width - eff_w]`, greedy acceptance `left_x >= prev_right + gap`, aligned with `proofs/Emaki/Charts.lean:selectVisibleLabels`).
- `crates/emaki-core/src/charts/tooltip.rs` (new, `< 450` lines including tests)
  - **Content-sized 2-pass tooltip layout & bounded scroll fallback**:
    - `TooltipOverflowMode { FitsInPlot, FitsInViewport, ConstrainedToViewport }`
    - `TooltipScrollMode { None, RowsOnly, WholePanel }`
    - `TooltipPointerAction { KeepTooltip, TrackPlot, Dismiss }`
    - `TooltipContentMetrics { pub header_width: f32, pub header_lines: usize, pub row_widths: Vec<(f32, f32)>, pub row_lines: Vec<usize>, pub total_row_width: (f32, f32), pub total_lines: usize, pub line_height: f32, pub padding_x: f32, pub padding_y: f32, pub row_gap: f32, pub swatch_and_gap: f32, pub col_gap: f32, pub divider_height: f32, pub anchor_gap: f32 }`
    - `TooltipTargetWidth { pub natural_width: f32, pub final_box_width: f32, pub final_inner_width: f32, pub is_width_constrained: bool }`
    - `TooltipLayout { pub origin: Point2, pub box_size: Size2, pub content_size: Size2, pub overflow_mode: TooltipOverflowMode, pub scroll_mode: TooltipScrollMode, pub scroll_rows: bool, pub rows_viewport_height: Option<f32> }`
    - `pub fn tooltip_target_width(metrics: &TooltipContentMetrics, viewport_size: Size2, margin: f32) -> TooltipTargetWidth`
    - `pub fn row_needs_vertical_stack(swatch_and_gap: f32, min_label_width: f32, col_gap: f32, value_width: f32, final_inner_width: f32) -> bool` (exact shared predicate between Pass 2 measurement and GPUI rendering).
    - `pub fn estimate_wrapped_lines(text_width: f32, wrap_width: f32) -> usize` (`(text_width / wrap_width).ceil().max(1.0) as usize` with non-finite/non-positive guards).
    - `pub fn place_floating_tooltip(anchor: Rect2, tooltip_size: Size2, bounds: Rect2, margin: f32, gap: f32) -> Point2` (prefer right, flip left on overflow, clamp inside `[bounds.min + margin, bounds.max - margin - size]`, aligned with `proofs/Emaki/Charts.lean:placeTooltip`).
    - `pub fn compute_tooltip_layout(metrics: &TooltipContentMetrics, anchor_in_viewport: Rect2, plot_in_viewport: Rect2, viewport_size: Size2, margin: f32) -> TooltipLayout` (design §3.4: evaluates post-wrap `measured_height` before tier & scroll decisions; `RowsOnly` iff `pinned_h + min_rows_h <= inner_avail_h`, else `WholePanel` with `rows_viewport_height = Some(inner_avail_h)` so allocated height never exceeds `box_size.height <= avail_h`).
    - `pub fn tooltip_bridge_corridor(anchor: Rect2, tooltip: Rect2) -> Rect2` (4-direction facing-edge gap bridge; `Rect2::zero()` if touching/overlapping).
    - `pub fn resolve_tooltip_pointer(pos: Point2, plot_bounds: Rect2, anchor_bounds: Rect2, tooltip_bounds: Rect2) -> TooltipPointerAction` (design §3.4 priority: non-finite -> `Dismiss`, tooltip -> `KeepTooltip`, bridge -> `KeepTooltip`, plot -> `TrackPlot`, else `Dismiss`).
- `crates/emaki-core/src/charts/arc.rs` (new, `< 380` lines including tests)
  - **Donut arc geometry**:
    - `DonutRingGeometry { pub center: Point2, pub radius: f32, pub stroke_width: f32 }`
    - `CubicArcSegment { pub p0: Point2, pub c1: Point2, pub c2: Point2, pub p1: Point2 }`
    - `pub fn compute_donut_ring_geometry(bounds: Rect2, stroke_width: f32) -> Option<DonutRingGeometry>` (clamp `effective_stroke` to `1.0..=(side * 0.48)`, `None` if `radius <= 0.0` or non-finite).
    - `pub fn donut_arc_cubics(center: Point2, radius: f32, start_angle_rad: f32, sweep_rad: f32) -> Vec<CubicArcSegment>` (12-o'clock clockwise `x = cx + r * sin(a), y = cy - r * cos(a)`, tangent `(cos(a), sin(a))`, split into `1..=4` sub-arcs `<= π/2`, `k = (4/3) * tan(dtheta / 4)`).
    - `pub fn progress_to_sweep_rad(fraction: f32) -> f32` and `pub fn is_full_circle(fraction: f32) -> bool` (`sanitize_fraction(fraction) >= 1.0 - 1e-4`).
  - **Threshold classification**:
    - `ThresholdLevel { Critical, Warning, Caution, Healthy }` (`Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord`).
    - `ThresholdStops { pub critical_max: f32, pub warning_max: f32, pub caution_max: f32 }` (`Default`: `15.0, 35.0, 65.0`).
    - `pub fn classify_threshold(percent: f32, stops: ThresholdStops) -> ThresholdLevel` (sanitize `percent`, monotonically normalize stops replacing non-finite stops with defaults, aligned with `proofs/Emaki/Charts.lean:classifyThreshold`).
    - `pub fn effective_health_percent(percent: f32, invert_for_used: bool) -> f32`.

## Patterns to Imitate
- `crates/emaki-core/src/typography.rs` — zero-dependency pure core algorithms with comprehensive `#[cfg(test)]` headless tests.
- `crates/emaki-core/src/justify.rs` — submodule layout (`mod ...; pub use ...::*;`) keeping every `.rs` file well under 1000 lines.

## Pitfalls
- **Cumulative bar heights**: compute each segment from `(value_to_y(cum_before), value_to_y(cum_after))`, never by summing independently rounded heights, so adjacent segments share exact boundaries with zero pixel gaps and stay within `[plot_rect.top(), plot_rect.bottom()]`.
- **Single-line vs post-wrap height**: `compute_tooltip_layout` MUST compute `header_block_h`, `rows_block_h`, and `footer_block_h` from `header_lines` / `row_lines` / `total_lines` (defaulting missing `row_lines` entries to `1`, clamping each `>= 1`) BEFORE deciding `overflow_mode` and `scroll_mode`.
- **Pinned overflow floor bug**: never floor `rows_viewport_height` to `line_height` when `pinned_h + min_rows_h > inner_avail_h` — switch to `TooltipScrollMode::WholePanel` with `rows_viewport_height = Some(inner_avail_h)` so total height stays `<= avail_h`.
- **Dense bar width clamp**: when `slot_width < min_bar_width`, clamp `bar_width` to `slot_width` so adjacent bars never overlap.
- **No `-0.0` ticks**: explicitly normalize `ticks[0] = 0.0` (and near-zero values) in `nice_y_ticks`.

## Tests (input -> expected; headless in `emaki-core`, test names include `charts`)
- `nice_y_ticks`: `0.0`, `-5.0`, `NaN`, `+Inf` -> `[0.0, ..., 1.0]` finite & strictly increasing; `0.003`, `1.0`, `7.0`, `42.0`, `1_234_567.0` -> `ticks[0] == 0.0`, `scale.max >= input`, `target_ticks` clamped for `0`, `1`, `50`.
- `compute_stacked_bar_layout`: empty buckets -> empty columns + default scale; single bucket -> respects `max_bar_width` & centered; multi-series -> exact contiguous `seg[k].rect.bottom() == seg[k-1].rect.top()` and exactly one `is_topmost`; hidden series -> rescales Y-axis; all series hidden / all-zero / negative / `NaN` -> zero-segment columns with valid hit slots; dense slots (`slot_width < min_bar_width`) -> `bar_width <= slot_width`; non-positive `plot_rect` -> empty columns/gridlines.
- `hit_test_bar_column`: interior of each slot, boundary between slots, exact `plot_rect.right()` -> last column, outside left/right/top/bottom -> `None`, `NaN` -> `None`, empty layout -> `None`.
- `compute_tooltip_layout` & `place_floating_tooltip`:
  - `FitsInPlot`: right placement, flip-to-left near right edge, top/bottom clamp.
  - `FitsInViewport` regression: `120×158 px` plot, `8 px` margin, `180×210 px` tooltip in `480×360 px` viewport -> `FitsInViewport`, `scroll_mode == None`, `origin` strictly inside `[8, 472] × [8, 352]`.
  - **Width-induced wrapping regression (`RowsOnly`)**: `120×158 px` viewport, `8 px` margin (`avail = 104×142 px`), five `14 px` rows, `4 px` gaps, `8 px` vertical padding, `1 px` divider, one stacked row with `row_lines = 3` (1-line label + 2-line value -> `measured_height = 163 px > 142 px`, vs `135 px` single-line) -> `ConstrainedToViewport`, `scroll_mode == RowsOnly`, `scroll_rows == true`, `box_size == (104, 142)`, `rows_viewport_height == Some(93.0)`.
  - **Pinned-content overflow regression (`WholePanel`)**: `120×158 px` viewport, `8 px` margin (`inner_avail_h = 126 px`), `18 px` header, 8-line wrapped `Total` (`113 px` footer -> `pinned_h = 131 px > 126 px`) -> `ConstrainedToViewport`, `scroll_mode == WholePanel`, `scroll_rows == true`, `box_size == (104, 142)`, `rows_viewport_height == Some(126.0)` (`16 + 126 == 142`, never `161`).
  - Tall 12-series regression -> `ConstrainedToViewport`, `RowsOnly`, `scroll_rows == true`.
- `resolve_tooltip_pointer` & `tooltip_bridge_corridor`: compact `120×158 px` plot with tooltip placed outside `plot_bounds` (right, left, below, above) -> `KeepTooltip` inside bridge corridor, `KeepTooltip` inside `tooltip_bounds` outside plot, `TrackPlot` inside `plot_bounds` outside tooltip, `Dismiss` outside all three and on `NaN`.
- `compute_x_axis_labels`:
  - Compact 5-bucket date regression (`100 px` plot, `56 px` labels, `6 px` gap) -> non-overlapping retained labels strictly inside `[0, 100]` (`[0]` only, `left = 0, max_width = 56`).
  - Compact 5-bucket short-label regression (`100 px` plot, `14 px` labels, `4 px` gap) -> all 5 labels `[0, 1, 2, 3, 4]` centered at `[10, 30, 50, 70, 90]`.
  - Roomy 5-bucket date regression (`340 px` plot, `56 px` labels, `6 px` gap) -> all 5 labels retained without overlap.
  - Single oversized label (`120 px` in `80 px` plot) -> `[0]` with `left = 0, max_width = 80`.
  - Empty label (`0 px` width) skipped without blocking next label.
- `compute_donut_ring_geometry` & `donut_arc_cubics`: zero/negative/`NaN` bounds -> `None`; stroke wider than half side clamped to `0.48 * side`; `0%` -> empty, `25%` -> 1 cubic, `50%` -> 2 cubics, `75%` -> 3 cubics, `100%` -> 4 cubics & `is_full_circle == true`; over-100%/negative/`NaN` clamped; midpoint (`t = 0.5`) radial error `< 0.001 * radius`.
- `classify_threshold` & `effective_health_percent`: boundaries `0.0`, `15.0`, `15.01`, `35.0`, `35.01`, `65.0`, `65.01`, `100.0`; negative/`NaN`/`>100`; misordered custom stops normalized monotonically; remaining vs used inversion.
- `format_compact_value`: `0.0`, `0.5`, `42.0`, `1_250.0`, `3_500_000.0`, `2_100_000_000.0`, `-3.0`, `NaN`.

## Verification (each exit 0; full logs under evidence dir)
1. `mise x -- rustfmt --edition 2024 --check crates/emaki-core/src/lib.rs crates/emaki-core/src/charts/mod.rs crates/emaki-core/src/charts/scale.rs crates/emaki-core/src/charts/tooltip.rs crates/emaki-core/src/charts/arc.rs` exits 0.
2. `mise run check` exits 0.
3. `mise run clippy-core` exits 0 (zero warnings under `-D warnings`).
4. `mise x -- cargo nextest run -p emaki-core -E 'test(/charts/)'` exits 0 with all chart tests passing.
5. `mise run test-core` exits 0.
6. `wc -l crates/emaki-core/src/charts/*.rs` — every file `< 1000`.
7. `shasum -a 256 Cargo.toml Cargo.lock crates/emaki-core/src/vim.rs` matches your pre-run hashes recorded in the progress log (pre-existing dirty files untouched).

## Done Criteria (Mechanical)
- All specified `emaki_core::charts` types/functions exist, compile with zero warnings, stay under 1000 lines per file, and pass the scoped Verification commands above (`mise x -- rustfmt --edition 2024 --check` on Plan 03's owned core files, `mise run check`, `mise run clippy-core`, and `mise run test-core`). Workspace-wide `mise run verify:fast` runs in the final serial reconciliation gate (`charts-bento-00-overview.md`), not per-plan.
- Only owned `writePaths` changed; progress log contains mode check, intent snapshot, pre/post SHA-256 hashes, and complete command/exit/log evidence.
