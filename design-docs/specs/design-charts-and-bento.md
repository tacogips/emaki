# Design: Reusable GPUI Charts & Translucent Bento Kit (`emaki-core` + `emaki-gpui`)

- **Issue / Request**: `local-request:emaki-gpui-charts-and-bento`
- **Target Crates**:
  - `crates/emaki-core` (`emaki_core::charts`) — zero-dependency pure chart math, layout, hit-testing, tooltip sizing/placement, X-axis label layout, donut arc decomposition, threshold classification, compact value formatting, and all pure-logic headless unit tests.
  - `proofs/Emaki/Charts.lean` (imported by `proofs/Emaki.lean`) — Lean 4 specification and proofs for discrete/fixed-point stated invariants of `emaki_core::charts`.
  - `crates/emaki-gpui` (`emaki_gpui::kit::charts`, `emaki_gpui::kit::bento`) — public `kit::charts::math` facade re-exporting `emaki_core::charts::*`, GPUI chart components/view state (`StackedBarChart`, `DonutGauge`, `QuotaBar`), and translucent Bento surface primitives (`BentoTheme`, `bento_card`, `bento_section_header`, `bento_stat_tile`).
- **Baseline Checked**: `design-docs/specs/design-gpui-port.md` (§3.7 self-implemented GPUI kit architecture, §3.11 1000-line file limit, §4 workspace layout) and `AGENTS.md` (core ownership, Lean-first rule, pure-logic test placement) — `design-gpui-port.md` is preserved untouched because it covers the core editor/document/canvas/terminal port and carries pre-existing uncommitted work. No prior charts or bento design existed.
- **Dependencies**: Zero new third-party dependencies. `crates/emaki-core` remains `std`-only; `crates/emaki-gpui` already depends on `emaki-core.workspace = true`, `gpui-pre =0.3.14`, and `gpui-pre-platform =0.3.14` (Rust edition 2024, `rust-version = 1.100`, `unsafe_code = deny`, `unused_must_use = deny`, `clippy::all = deny`).

---

## 1. Goals & Scope Boundary

Provide reusable, well-tested chart and translucent Bento UI primitives for downstream GPUI applications (starting with `ai-usage-gauge`):

1. **`emaki_core::charts` + `kit::charts::math` facade** — GPUI-independent pure geometry, scaling, layout, hit-testing, tooltip sizing/placement, width-aware X-axis label selection, donut arc math, and threshold classification in `emaki-core`, re-exported through `emaki_gpui::kit::charts::math`.
2. **`kit::charts` GPUI components** — `StackedBarChart` (with GPUI view state), `DonutGauge`, and `QuotaBar`.
3. **`kit::bento`** — Translucent glass Bento surface primitives tuned for macOS vibrancy windows (`gpui::WindowBackgroundAppearance::Blurred`): `BentoTheme` (dark & light), `bento_card`, `bento_section_header`, and `bento_stat_tile`.

### Explicit Non-Goals
- No changes to existing `emaki-core` editor/document/canvas/terminal modules or existing `proofs/Emaki/*.lean` models; `emaki_core::charts` and `proofs/Emaki/Charts.lean` are additive only.
- No changes to legacy TypeScript (`src/`, `test/`, `examples/`) or other workspace crates (`emaki-diagram-core`, `emaki-page-*`, `emaki-pdf-*`).
- No animation framework, chart zoom/pan, SVG export, or speculative chart types beyond `StackedBarChart`, `DonutGauge`, and `QuotaBar`.
- No modification to pre-existing uncommitted tracked/untracked files outside appending module declarations/re-exports to `crates/emaki-gpui/src/kit/mod.rs`.

---

## 2. Module Layout, Ownership & Export Surface

```text
proofs/
├── Emaki.lean              # Add `import Emaki.Charts`
└── Emaki/
    └── Charts.lean         # Lean 4 proofs for discrete/fixed-point chart invariants (§3.8)

crates/emaki-core/src/
├── lib.rs                  # Add `pub mod charts;`
└── charts.rs               # Zero-dep pure chart math, layout, tooltip/X-axis/arc/threshold logic + headless tests

crates/emaki-gpui/src/kit/
├── mod.rs                  # Append `pub mod bento;`, `pub mod charts;`, and non-colliding `pub use` items
├── bento.rs                # BentoTheme, bento_card, bento_section_header, bento_stat_tile + GPUI theme tests
└── charts/
    ├── mod.rs              # Submodule declarations, ChartTheme, ThresholdPalette, ValueFormatter
    ├── math.rs             # Public facade: `pub use emaki_core::charts::*;`
    ├── stacked_bar.rs      # StackedBarChart (Entity view), StackedBarState, StackedBarConfig, StackedBarEvent
    ├── donut_gauge.rs      # DonutGauge (RenderOnce / IntoElement)
    └── quota_bar.rs        # QuotaBar (RenderOnce / IntoElement), QuotaBarMode
```

### Ownership Rule Alignment (`AGENTS.md`)
- Pure GPUI-independent algorithms and their headless unit tests live in `crates/emaki-core/src/charts.rs` (zero third-party dependencies, tested in sub-second L1 `mise run verify:fast`).
- `crates/emaki-gpui/src/kit/charts/math.rs` is a pure public facade (`pub use emaki_core::charts::*;`), preserving `emaki_gpui::kit::charts::math::*` imports for downstream GPUI consumers without duplicating logic or adding dependencies.
- GPUI rendering, text measurement, mouse/hover dispatch, view state (`StackedBarState`), theme palettes (`ChartTheme`, `ThresholdPalette`, `BentoTheme`), and components live in `crates/emaki-gpui`.

### File-Size Constraint
Every `.rs` file stays under the 1000-line workspace limit. If `crates/emaki-core/src/charts.rs` approaches ~750 lines including tests, split into `crates/emaki-core/src/charts/{mod.rs, scale.rs, layout.rs, arc.rs}` while keeping the `emaki_core::charts::*` public surface identical.

### Public Exports & Collision Safety
`crates/emaki-gpui/src/lib.rs` already exports `pub use kit::*;` alongside `FontCatalog`, `to_gpui_font`, `to_gpui_font_weight`, and `TerminalView`. To prevent symbol collisions with existing `kit::*` exports (`IconTheme`, `KeymapProfile`, `ListKey`, etc.):

- **`crates/emaki-core/src/lib.rs`** adds `pub mod charts;` (without wildcard re-exporting generic geometry names at `emaki_core::*`).
- **`crates/emaki-gpui/src/kit/mod.rs`** appends:
  - `pub mod bento;`
  - `pub mod charts;`
  - `pub use bento::{BentoTheme, bento_card, bento_section_header, bento_stat_tile};`
  - `pub use charts::{ChartBucket, ChartSeries, ChartTheme, DonutGauge, QuotaBar, QuotaBarMode, StackedBarChart, StackedBarConfig, StackedBarEvent, StackedBarState, ThresholdLevel, ThresholdPalette, ThresholdStops};`
- Low-level geometry and layout types (`Point2`, `Rect2`, `Size2`, `NiceScale`, `StackedBarLayout`, `StackedBarLayoutParams`, `BarColumn`, `BarSegment`, `GridlineLayout`, `TooltipContentMetrics`, `TooltipLayout`, `TooltipOverflowMode`, `TooltipScrollMode`, `TooltipPointerAction`, `XAxisLabelPlacement`, `CubicArcSegment`, `DonutRingGeometry`) stay namespaced under `emaki_core::charts` and its public facade `emaki_gpui::kit::charts::math`.
- `crates/emaki-gpui/src/lib.rs` requires no edit because `pub use kit::*;` automatically surfaces the new kit exports.

---

## 3. Pure Chart Math Specification (`emaki_core::charts`, re-exported as `kit::charts::math`)

`emaki_core::charts` uses `std` only (zero third-party and zero `gpui::` imports).

### 3.1 Geometry Primitives & Sanitization
- `Point2 { pub x: f32, pub y: f32 }`
- `Size2 { pub width: f32, pub height: f32 }`
- `Rect2 { pub x: f32, pub y: f32, pub width: f32, pub height: f32 }` with `left()`, `right()`, `top()`, `bottom()`, `contains(Point2)`.
- Sanitization helpers (applied at every public math boundary so `NaN`, `±Inf`, and negative inputs never panic or emit non-finite coordinates):
  - `sanitize_non_negative(v: f64) -> f64`: returns `0.0` for non-finite or `<= 0.0`, else `v`.
  - `sanitize_percent(v: f32) -> f32`: returns `0.0` for non-finite, else `v.clamp(0.0, 100.0)`.
  - `sanitize_fraction(v: f32) -> f32`: returns `0.0` for non-finite, else `v.clamp(0.0, 1.0)`.
  - `format_compact_value(v: f64) -> String`: pure compact human-readable formatter (`0`, decimals for `< 10`, integers, `K`, `M`, `B`; non-finite or negative sanitized safely).

### 3.2 Nice Y-Axis Tick Generation (`nice_y_ticks`)
- Signature: `pub fn nice_y_ticks(max_value: f64, target_ticks: usize) -> NiceScale`
- Output: `NiceScale { pub min: f64, pub max: f64, pub step: f64, pub ticks: Vec<f64> }`
- Algorithm (1-2-5 Heckbert nice-number rule):
  1. Sanitize `max_value` via `sanitize_non_negative`. If `<= 0.0`, substitute effective ceiling `1.0` so empty or all-zero datasets yield a non-degenerate `0.0..=1.0` axis.
  2. Clamp `target_ticks` to `2..=12`; `intervals = (target_ticks - 1) as f64`.
  3. `raw_step = effective_max / intervals`.
  4. `magnitude = 10f64.powf(raw_step.log10().floor())` (guarding non-finite/zero magnitude by falling back to `1.0`).
  5. `normalized = raw_step / magnitude`; select `nice_factor`: `<= 1.0 => 1.0`, `<= 2.0 => 2.0`, `<= 5.0 => 5.0`, else `10.0`.
  6. `step = nice_factor * magnitude`.
  7. `step_count = (effective_max / step).ceil().max(1.0) as usize`; `max = step * step_count as f64`.
  8. Emit `ticks = (0..=step_count).map(|i| i as f64 * step).collect()`, ensuring `ticks[0] == 0.0` (no `-0.0`).
- Guaranteed invariants (tested in `emaki-core`): `ticks.len() >= 2`, `ticks[0] == 0.0`, strictly increasing, all finite, `scale.max >= sanitize_non_negative(max_value)`.

### 3.3 Stacked Bar Layout (`compute_stacked_bar_layout`)
- Inputs:
  - `buckets: &[&[f64]]` (bucket series value slices; trailing omitted series values default to `0.0`)
  - `visible_series: &[bool]` (series visibility flags; indices beyond slice length default to `true`)
  - `plot_rect: Rect2` (local plot rectangle, `y` increasing downward)
  - `params: StackedBarLayoutParams { pub target_y_ticks: usize, pub bar_gap_ratio: f32, pub max_bar_width: Option<f32>, pub min_bar_width: f32 }`
- Output: `StackedBarLayout { pub scale: NiceScale, pub plot_rect: Rect2, pub gridlines: Vec<GridlineLayout>, pub columns: Vec<BarColumn> }`
  - `GridlineLayout { pub value: f64, pub y: f32 }` where `y = plot_rect.bottom() - (value / scale.max) as f32 * plot_rect.height`.
  - `BarColumn { pub bucket_index: usize, pub slot_x: f32, pub slot_width: f32, pub bar_x: f32, pub bar_width: f32, pub total: f64, pub stack_top_y: f32, pub segments: Vec<BarSegment> }`
  - `BarSegment { pub series_index: usize, pub value: f64, pub rect: Rect2, pub is_topmost: bool }`
- Layout & edge-case rules:
  - Non-finite or `<= 0.0` `plot_rect` dimensions return default `scale`, empty `gridlines`, empty `columns`.
  - Empty `buckets` returns default `scale` (`0..=1`), valid `gridlines`, empty `columns`.
  - Each bucket's visible total sums `sanitize_non_negative(val)` for visible series; `scale = nice_y_ticks(max_visible_total, params.target_y_ticks)` dynamically rescales when legend toggles change.
  - Partition `plot_rect.width` into `n` contiguous slots (`slot_width = plot_rect.width / n as f32`, `slot_x = plot_rect.x + i as f32 * slot_width`).
  - Bar width per slot: `desired = slot_width * (1.0 - gap_ratio)` (`gap_ratio` clamped `0.0..=0.8`, fallback `0.28`), apply `min_bar_width` floor and `max_bar_width` cap, then clamp `bar_width <= slot_width` so bars never overlap; center `bar_x = slot_x + (slot_width - bar_width) * 0.5`.
  - Stack visible non-zero segments bottom-to-top in ascending `series_index` order using cumulative totals so adjacent segments share exact edges with no rounding gaps; mark the top emitted segment `is_topmost = true`.

### 3.4 Hover Hit-Testing, Content-Sized Tooltip Layout & Oversize Fallback
- **`hit_test_bar_column(layout: &StackedBarLayout, pos: Point2) -> Option<usize>`**:
  - Returns `None` if `pos` is non-finite, `layout.columns.is_empty()`, or `!layout.plot_rect.contains(pos)`.
  - Maps `pos.x` against contiguous `[slot_x, slot_x + slot_width]` bands (clamping `pos.x == plot_rect.right()` to the final column) to prevent dead-zone hover flicker.
- **Content-driven two-pass tooltip sizing (`TooltipContentMetrics` → `tooltip_target_width` → `compute_tooltip_layout`)**:
  - `TooltipContentMetrics`:
    - `header_width: f32` (measured unwrapped width of bucket label) and `header_lines: usize` (`>= 1`, post-wrap line count at final width)
    - `row_widths: Vec<(f32, f32)>` (measured unwrapped `(series_label_width, formatted_value_width)` per visible series) and `row_lines: Vec<usize>` (`>= 1` each, post-wrap line count at final width)
    - `total_row_width: (f32, f32)` (measured unwrapped `("Total", formatted_total_width)`) and `total_lines: usize` (`>= 1`, post-wrap line count at final width)
    - `line_height: f32`, `padding_x: f32`, `padding_y: f32`, `row_gap: f32`, `swatch_and_gap: f32`, `col_gap: f32`, `divider_height: f32`, `anchor_gap: f32`.
  - **Pass 1 — Final width & exact wrap widths (`tooltip_target_width`)**:
    - `natural_width = max(header_width, max_row_width, total_width) + 2.0 * padding_x` where each single-line row width is `swatch_and_gap + label_width + col_gap + value_width`.
    - `avail_w = (viewport_size.width - 2.0 * margin).max(0.0)`; `final_box_width = natural_width.min(avail_w)`.
    - `final_inner_width = (final_box_width - 2.0 * padding_x).max(1.0)`.
    - For each row (series or `Total`), define the exact constrained row layout rule shared by Pass 2 measurement and GPUI rendering:
      - If `swatch_and_gap + min_label_width + col_gap + value_width <= final_inner_width` (with `min_label_width` e.g. `24.0 px` for series rows and `total_label_width` for `Total`): single horizontal row (`label` truncates cleanly, `value` stays on 1 line, `row_lines = 1`).
      - Otherwise (value cannot share a line with the label at `final_inner_width`): stack the row vertically (`flex_col`: line 1 is `[swatch + label (truncate)]`, lines 2+ are `formatted_value` wrapped at exact `final_inner_width`), so `row_lines = 1 + value_lines_at(final_inner_width)`.
    - Whenever `natural_width > final_box_width` (width-constrained), GPUI measures actual wrapped line counts at exact `final_inner_width` using `LineWrapper::wrap_line` **before** calling `compute_tooltip_layout`. Pure core also provides `estimate_wrapped_lines(text_width: f32, wrap_width: f32) -> usize` (`(text_width / wrap_width).ceil().max(1.0) as usize`) for non-shaped callers and unit tests.
  - **Pass 2 — Post-wrap heights BEFORE overflow decision**:
    - `header_block_h = header_lines.max(1) as f32 * line_height + row_gap`
    - `rows_block_h = sum(row_lines[i].max(1) as f32 * line_height) + rows.len().saturating_sub(1) as f32 * row_gap`
    - `footer_block_h = divider_height + total_lines.max(1) as f32 * line_height`
    - `measured_height = 2.0 * padding_y + header_block_h + rows_block_h + footer_block_h` (always reflects post-wrap text height, never single-line pre-wrap height).
- **Two-tier placement + oversize fallback (`compute_tooltip_layout` / `place_floating_tooltip`)**:
  - Signature:
    `pub fn compute_tooltip_layout(metrics: &TooltipContentMetrics, anchor_in_viewport: Rect2, plot_in_viewport: Rect2, viewport_size: Size2, margin: f32) -> TooltipLayout`
  - Output:
    `TooltipLayout { pub origin: Point2, pub box_size: Size2, pub content_size: Size2, pub overflow_mode: TooltipOverflowMode, pub scroll_mode: TooltipScrollMode, pub scroll_rows: bool, pub rows_viewport_height: Option<f32> }`
    where `content_size = Size2 { width: natural_width, height: measured_height }`, `TooltipOverflowMode` is `FitsInPlot | FitsInViewport | ConstrainedToViewport`, and `TooltipScrollMode` is `None | RowsOnly | WholePanel` (`scroll_rows` is true iff `scroll_mode != TooltipScrollMode::None`).
  - Placement helper `place_floating_tooltip(anchor: Rect2, tooltip_size: Size2, bounds: Rect2, margin: f32, gap: f32) -> Point2`:
    - Prefers right of `anchor` (`anchor.right() + gap`); flips to left (`anchor.left() - gap - tooltip_size.width`) if right placement exceeds `bounds.right() - margin`.
    - Aligns top near `anchor.top()`, then clamps `x` into `[bounds.left() + margin, (bounds.right() - margin - tooltip_size.width).max(bounds.left() + margin)]` and `y` into `[bounds.top() + margin, (bounds.bottom() - margin - tooltip_size.height).max(bounds.top() + margin)]`.
    - **Position-only containment guarantee scope**: `origin` is strictly contained within `[bounds.min + margin, bounds.max - margin]` **when** `tooltip_size.width <= bounds.width - 2 * margin` and `tooltip_size.height <= bounds.height - 2 * margin` (proved in `proofs/Emaki/Charts.lean`).
  - **Escalation and oversize fallback rules** (evaluated on `(natural_width, measured_height)` after wrapping at `final_inner_width`):
    1. **Tier 1 (`FitsInPlot`)**: If `natural_width <= plot_inner_w && measured_height <= plot_inner_h`, place via `place_floating_tooltip` against `plot_in_viewport` (`box_size = (natural_width, measured_height)`, `scroll_mode = TooltipScrollMode::None`, `scroll_rows = false`, `rows_viewport_height = None`).
    2. **Tier 2 (`FitsInViewport`)**: If content exceeds `plot_in_viewport` inner bounds (e.g., `120×158 px` plot, `8 px` margin, `180×210 px` tooltip in a roomy window) but `natural_width <= avail_w && measured_height <= avail_h`, place via `place_floating_tooltip` against `Rect2::from_size(viewport_size)` (`box_size = (natural_width, measured_height)`, `scroll_mode = TooltipScrollMode::None`, `scroll_rows = false`, `rows_viewport_height = None`). Rendered in a GPUI `deferred(...)` overlay layer so the compact plot card does not clip the tooltip; every visible series row, long formatted value, and `Total` remain completely visible.
    3. **Tier 3 (`ConstrainedToViewport`)**: If `natural_width > avail_w || measured_height > avail_h` (including when single-line natural height fit `avail_h` but width-constrained wrapping pushed `measured_height > avail_h`):
       - Cap `box_size = Size2 { width: final_box_width, height: measured_height.min(avail_h) }`.
       - Compute `inner_avail_h = (box_size.height - 2.0 * padding_y).max(0.0)`, `pinned_h = header_block_h + footer_block_h`, and `min_rows_h = if metrics.row_widths.is_empty() { 0.0 } else { line_height }`.
       - Height scroll mode decision (ensuring allocated inner height NEVER exceeds `inner_avail_h`):
         - If `measured_height <= avail_h`: `scroll_mode = TooltipScrollMode::None`, `scroll_rows = false`, `rows_viewport_height = None`.
         - Else if `pinned_h + min_rows_h <= inner_avail_h`: `scroll_mode = TooltipScrollMode::RowsOnly`, `scroll_rows = true`, `rows_viewport_height = Some(inner_avail_h - pinned_h)`. Header (`header_block_h`) and divider + `Total` (`footer_block_h`) stay pinned (`flex_none()`), and the middle visible-series list scrolls inside `.max_h(px(rows_viewport_height)).overflow_y_scroll()`. Total height = `2 * padding_y + pinned_h + rows_viewport_height == box_size.height <= avail_h`.
         - Else (`pinned_h + min_rows_h > inner_avail_h`, e.g. a multi-line wrapped `Total` exceeding the panel height): `scroll_mode = TooltipScrollMode::WholePanel`, `scroll_rows = true`, `rows_viewport_height = Some(inner_avail_h)`. Do NOT pin header/footer outside the scroll container; instead place the entire inner stack (header + all visible-series rows + divider + `Total`) inside one bounded scroll region `.max_h(px(inner_avail_h)).overflow_y_scroll()` so total panel height stays `2 * padding_y + inner_avail_h == box_size.height <= avail_h` while keeping header, every visible row, and the full `Total` accessible via scroll.
       - Width allocation in GPUI keeps formatted values readable (wrapping within `final_inner_width` when needed, already accounted for in `row_lines` / `total_lines`) while truncating long series labels (`min_w_0().flex_1().truncate()`).
- **Interactive Tooltip Pointer Lifetime (`tooltip_bridge_corridor`, `resolve_tooltip_pointer`)**:
  - `#[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum TooltipPointerAction { KeepTooltip, TrackPlot, Dismiss }`
  - `tooltip_bridge_corridor(anchor: Rect2, tooltip: Rect2) -> Rect2`: constructs the tight axis-aligned corridor spanning the `anchor_gap` between the facing edges of `anchor` and `tooltip` (right: `[anchor.right(), tooltip.left()] × [min_top, max_bottom]`; left: `[tooltip.right(), anchor.left()] × [min_top, max_bottom]`; below: `[min_left, max_right] × [anchor.bottom(), tooltip.top()]`; above: `[min_left, max_right] × [tooltip.bottom(), anchor.top()]`; empty if touching/overlapping), so moving directly from the hovered bar across the gap into the tooltip never drops hover.
  - `resolve_tooltip_pointer(pos: Point2, plot_bounds: Rect2, anchor_bounds: Rect2, tooltip_bounds: Rect2) -> TooltipPointerAction`:
    1. If `!pos.x.is_finite() || !pos.y.is_finite()` → `Dismiss`.
    2. If `tooltip_bounds.contains(pos)` → `KeepTooltip` (keeps active `hovered_bucket` locked while pointer is inside the tooltip—even when the tooltip extends outside `plot_bounds` or overlaps another bar—so vertical wheel scrolling reaches the final row cleanly).
    3. Else if `tooltip_bridge_corridor(anchor_bounds, tooltip_bounds).contains(pos)` → `KeepTooltip` (preserves active tooltip while crossing the gap from hovered bar to tooltip).
    4. Else if `plot_bounds.contains(pos)` → `TrackPlot` (re-run `hit_test_bar_column` to update hovered bucket within the plot).
    5. Else → `Dismiss` (pointer left plot, bridge, and tooltip; dismiss tooltip).

### 3.5 Width-Aware X-Axis Label Layout (`compute_x_axis_labels`)
- Signature:
  `pub fn compute_x_axis_labels(bucket_centers: &[f32], label_widths: &[f32], plot_left: f32, plot_width: f32, min_gap: f32) -> Vec<XAxisLabelPlacement>`
- Output:
  `XAxisLabelPlacement { pub bucket_index: usize, pub center_x: f32, pub left_x: f32, pub max_width: f32, pub alignment: LabelAnchorAlignment }`
  where `LabelAnchorAlignment` is `Left | Center | Right` (indicating whether the label was edge-clamped to `plot_left`, centered directly on `bucket_centers[i]`, or edge-clamped to `plot_left + plot_width`).
- Algorithm:
  1. Guard: if `bucket_centers.is_empty()` or `!plot_width.is_finite() || plot_width <= 0.0`, return empty `Vec`.
  2. Sanitize `gap = sanitize_non_negative_f32(min_gap)` (default `6.0 px`).
  3. For each bucket `i` with center `c_i = bucket_centers[i]` and measured width `w_i` (from GPUI `TextSystem::shape_line`, defaulting to `0.0` if omitted):
     - Bound width to available plot width: `eff_w = sanitize_non_negative_f32(w_i).min(plot_width)`. Skip buckets with `eff_w <= 0.0` (empty labels).
     - Compute centered position `raw_left = c_i - eff_w * 0.5`.
     - Clamp inside `[plot_left, plot_left + plot_width - eff_w]`:
       - `left_x = raw_left.clamp(plot_left, plot_left + plot_width - eff_w)`.
       - `alignment`: `Left` if `raw_left < plot_left`, `Right` if `raw_left > plot_left + plot_width - eff_w`, else `Center`.
     - Accept bucket `i` iff no prior label has been placed OR `left_x >= prev_right + gap`, then set `prev_right = left_x + eff_w`.
- Guaranteed invariants (non-overlap, containment, and ordering proved in `proofs/Emaki/Charts.lean`):
  - Every retained label stays strictly within `[plot_left, plot_left + plot_width]`.
  - Every consecutive pair `(a, b)` satisfies `a.bucket_index < b.bucket_index` and `a.left_x + a.max_width + gap <= b.left_x` (zero overlap, even for realistic `56 px` date labels in a `100 px` 5-bucket plot).
  - Interior labels stay centered at their exact bucket anchor `center_x`; short labels that fit (e.g., 5 × `14 px` labels in a `100 px` plot with `4 px` gap) all render; single labels wider than `plot_width` clamp to `max_width = plot_width` and truncate cleanly with ellipsis.
  - Bucket bar positions are untouched and full untruncated bucket labels always appear in the hover tooltip.

### 3.6 Donut Arc Geometry (`compute_donut_ring_geometry`, `donut_arc_cubics`)
- Coordinate system: GPUI screen space (`+x` right, `+y` down), angle `0.0` at 12 o'clock, increasing clockwise (`x = cx + r * a.sin()`, `y = cy - r * a.cos()`, unit clockwise tangent `(a.cos(), a.sin())`).
- `compute_donut_ring_geometry(bounds: Rect2, stroke_width: f32) -> Option<DonutRingGeometry>`:
  - Guards non-finite / non-positive dimensions; `side = bounds.width.min(bounds.height)`.
  - `effective_stroke = stroke_width.max(1.0).min(side * 0.48)` (non-finite falls back to `1.0`).
  - `radius = (side - effective_stroke) * 0.5`; returns `None` if `radius <= 0.0`.
  - `center = Point2 { x: bounds.x + bounds.width * 0.5, y: bounds.y + bounds.height * 0.5 }`.
- `CubicArcSegment { pub p0: Point2, pub c1: Point2, pub c2: Point2, pub p1: Point2 }`
- `donut_arc_cubics(center: Point2, radius: f32, start_angle_rad: f32, sweep_rad: f32) -> Vec<CubicArcSegment>`:
  - Returns empty `Vec` if inputs are non-finite, `radius <= 0.0`, or `sweep_rad <= 0.0`.
  - Clamps `sweep = sweep_rad.min(TAU)`, splits into `n = (sweep / FRAC_PI_2).ceil().max(1.0) as usize` equal sub-arcs (`1..=4`, each `dtheta <= π/2`), using `k = (4.0 / 3.0) * (dtheta / 4.0).tan()` (max radial error `< 0.027%` of radius, avoiding SVG `arc_to` start==end degeneracy at 360°).
- `progress_to_sweep_rad(fraction: f32) -> f32` and `is_full_circle(fraction: f32) -> bool` (`sanitize_fraction(fraction) >= 1.0 - 1e-4`).

### 3.7 Threshold Classification (`classify_threshold`)
- `#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)] pub enum ThresholdLevel { Critical, Warning, Caution, Healthy }`
- `#[derive(Debug, Clone, Copy, PartialEq)] pub struct ThresholdStops { pub critical_max: f32, pub warning_max: f32, pub caution_max: f32 }`
  - `Default`: `critical_max: 15.0`, `warning_max: 35.0`, `caution_max: 65.0`.
- `classify_threshold(percent: f32, stops: ThresholdStops) -> ThresholdLevel`:
  - Sanitizes `p = sanitize_percent(percent)` into `[0.0, 100.0]`.
  - Normalizes stops monotonically (`0.0 <= c <= w <= m <= 100.0`, replacing non-finite stops with defaults).
  - Classification: `<= c => Critical`, `<= w => Warning`, `<= m => Caution`, `> m => Healthy`.
- `effective_health_percent(percent: f32, invert_for_used: bool) -> f32`:
  - Remaining mode (`invert_for_used = false`): `sanitize_percent(percent)`.
  - Used mode (`invert_for_used = true`): `100.0 - sanitize_percent(percent)`.

### 3.8 Formal Verification Boundary (Proved in Lean vs Tested-Only in Rust)
Per `AGENTS.md` ("Pure logic goes in `emaki-core` (with a Lean spec when it is a stated invariant)... State plainly what is proved versus only tested"):

| Category | Module | Status | Invariants covered |
| --- | --- | --- | --- |
| **Proved in Lean 4** | `proofs/Emaki/Charts.lean` (imported by `proofs/Emaki.lean`) | Proved (zero `sorry`/`admit`/`native_decide`/custom `axiom`, checked by `mise run formal:verify`) | Fixed-point/integer models of stated invariants: (1) `normalizeStops_wf` (`0 ≤ c ≤ w ≤ m ≤ 10000`), `classifyThreshold_monotone` (`p₁ ≤ p₂ → level(p₁) ≤ level(p₂)`), and `effectiveHealth_bounds`; (2) `placeTooltip_in_bounds` (whenever `w + 2·m ≤ bw` and `h + 2·m ≤ bh`, placed origin stays inside `[left+m, right-m-w] × [top+m, bottom-m-h]`); (3) `selectVisibleLabels_non_overlapping`, `selectVisibleLabels_sorted`, and `selectVisibleLabels_in_bounds` (strict non-overlap `prev.right + gap ≤ next.left`, strictly increasing indices, containment in `[plotLeft, plotLeft + plotWidth]`). |
| **Tested-only in `emaki-core`** | `crates/emaki-core/src/charts.rs` | Headless unit tests (`mise run verify:fast`) | IEEE-754 floating-point & trig algorithms ported from/extending the Lean models: `nice_y_ticks`, `compute_stacked_bar_layout`, `hit_test_bar_column`, `tooltip_target_width`, `estimate_wrapped_lines`, `compute_tooltip_layout` (all 3 tiers + post-wrap overflow + pinned Header/Total), `tooltip_bridge_corridor` & `resolve_tooltip_pointer`, `compute_x_axis_labels` (f32 clamping & alignment), `compute_donut_ring_geometry`, `donut_arc_cubics` radial accuracy, `format_compact_value`, and `NaN`/`±Inf`/negative guards. |
| **Tested-only in `emaki-gpui`** | `crates/emaki-gpui/src/kit/{charts/*,bento.rs}` | Headless unit tests (`mise x -- cargo test -p emaki-gpui`) | `StackedBarState` transitions, `DonutGauge`/`QuotaBar` color resolution, `ChartTheme::from_bento`, `BentoTheme` dark/light tokens, alpha bounds, and `WindowAppearance` mapping. |

---

## 4. GPUI Chart Components (`kit::charts`)

### 4.1 Shared Styling & Threshold Palette (`kit::charts::mod.rs`)
- `ThresholdPalette { pub critical: Hsla, pub warning: Hsla, pub caution: Hsla, pub healthy: Hsla }`
  - Default colors: `critical` = red, `warning` = yellow/amber, `caution` = green-yellow/lime, `healthy` = green; `color_for(&self, level: ThresholdLevel) -> Hsla`.
- `ChartTheme`:
  - Tokens: `gridline`, `axis_text`, `tooltip_bg`, `tooltip_border`, `tooltip_text`, `tooltip_muted_text`, `hover_column_bg`, `legend_text`, `legend_muted_text`, `track_bg`, `value_text`, `label_text`, `thresholds: ThresholdPalette`.
  - Constructors: `ChartTheme::dark()` (`Default`), `ChartTheme::light()`, and `ChartTheme::from_bento(theme: &BentoTheme)`.
- `ValueFormatter = Arc<dyn Fn(f64) -> SharedString + Send + Sync>`, defaulting to `|v| emaki_core::charts::format_compact_value(v).into()`.

### 4.2 `StackedBarChart` (`kit::charts::stacked_bar`)
- **View & State Ownership**: `StackedBarChart` is a self-contained GPUI view (`impl Render for StackedBarChart`, `impl EventEmitter<StackedBarEvent> for StackedBarChart`) owning a public `StackedBarState` (`visible_series: Vec<bool>`, `hovered_bucket: Option<usize>`).
  - Downstream apps embed `Entity<StackedBarChart>` inside a `bento_card` and call `set_data(series, buckets, cx)` on refresh (preserving legend visibility flags when series count/labels match; clearing stale hover indices).
- **Data Types**:
  - `ChartSeries { pub label: SharedString, pub color: Hsla }`
  - `ChartBucket { pub label: SharedString, pub values: Vec<f64> }`
  - `StackedBarConfig`: `height` (`180.0`), `y_axis_width` (`48.0`), `x_axis_height` (`22.0`), `target_y_ticks` (`4`), `bar_gap_ratio` (`0.28`), `max_bar_width` (`Some(44.0)`), `min_bar_width` (`2.0`), `bar_corner_radius` (`3.0`), `x_label_min_gap` (`6.0`), `tooltip_margin` (`8.0`), `show_legend` (`true`), `show_gridlines` (`true`), `empty_label` (`"No data"`).
  - `StackedBarEvent`: `LegendToggled { series_index: usize, visible: bool }`, `HoverChanged(Option<usize>)`.
- **GPUI Rendering & Interaction (verified against `gpui-pre =0.3.14`)**:
  1. **Plot row** (`flex_row`, height `(config.height - config.x_axis_height).max(40.0)`):
     - Left Y-axis column (`w(px(config.y_axis_width))`): right-aligned tick labels formatted with `value_formatter`, evenly distributed from `scale.max` (top) to `0` (bottom) to align with horizontal gridlines.
     - Right plot container (`id(("stacked-bar-plot", cx.entity_id()))`, `.relative().flex_1().h_full()`):
       - `gpui::canvas` prepaint captures geometry (`plot_bounds`) only on the entity (matching `DrawCanvasPart`, with no `cx.notify()` and no listener registration in prepaint).
       - `gpui::canvas` paint calls `emaki_core::charts::compute_stacked_bar_layout(...)`, paints `1px` horizontal gridlines (`window.paint_quad`), subtle hover highlight behind `hovered_bucket`, and stacked segments bottom-to-top via `window.paint_quad` (applying `PaintQuad::corner_radii` top-left/top-right corners only when `seg.is_topmost`, clamped to `min(bar_width * 0.5, seg.rect.height)`).
       - `.on_mouse_move` inside the plot (when no tooltip is active) converts pointer coordinates via cached `plot_bounds`, calls `hit_test_bar_column`, and calls `cx.notify()` + `cx.emit(HoverChanged)` only when `hovered_bucket` changes.
       - **Pointer lifetime while tooltip is open (paint-phase per-frame listeners; no premature `on_hover` dismissal)**: Because `gpui-pre =0.3.14` `Div::on_hover` evaluates only that element's own hitbox (`src/elements/div.rs:3242–3283`), clearing `hovered_bucket` on the plot's `on_hover(false)` would destroy a deferred tooltip extending outside the plot before the pointer can enter or scroll it. Furthermore, `Window::on_mouse_event` calls `self.invalidator.debug_assert_paint()` (`gpui-pre-0.3.14/src/window.rs:5943–5961`) and clears listeners automatically on the next frame. Therefore, while `hovered_bucket.is_some()`, the `canvas` **paint phase** (never prepaint) registers per-frame Bubble-phase `window.on_mouse_event::<MouseMoveEvent>` and `window.on_mouse_event::<MouseExitEvent>` handlers:
         - On `MouseMoveEvent`: runs `emaki_core::charts::resolve_tooltip_pointer(e.position, plot_bounds, anchor_bounds, tooltip_bounds)`:
           - `KeepTooltip` (pointer inside `tooltip_bounds` or `tooltip_bridge_corridor`) → keeps `hovered_bucket` open and lets wheel scrolling reach the final row of the tooltip.
           - `TrackPlot` (pointer returned inside `plot_bounds` outside tooltip) → updates `hovered_bucket` via `hit_test_bar_column`.
           - `Dismiss` (pointer exited plot, bridge, and tooltip) → sets `hovered_bucket = None`, emits `HoverChanged(None)`, calls `cx.notify()`.
         - On `MouseExitEvent`: immediately dismisses (`hovered_bucket = None`) when the pointer leaves the window.
  2. **Floating hover tooltip** (when `hovered_bucket == Some(idx)` and `plot_bounds` is cached):
     - Formats `bucket.label`, every visible series `(label, formatted_value)`, and `("Total", formatted_total)`.
     - **Pass 1**: measures single-line widths via `window.text_system().shape_line(...)` at `text_xs`, then calls `tooltip_target_width(...)` to determine `final_box_width` and `final_inner_width`.
     - **Pass 2**: when width-constrained (`natural_width > final_box_width`), measures exact wrapped line counts at `final_inner_width` via `window.text_system().line_wrapper(font, font_size).wrap_line(&[LineFragment::text(s)], px(wrap_w), IndentAdjustment::NoIndent)` (`1 + boundaries.count()`) for header, each visible series value, and `Total` value, populates `header_lines` / `row_lines` / `total_lines`, and then calls `compute_tooltip_layout(&metrics, anchor_in_viewport, plot_bounds, window.viewport_size(), config.tooltip_margin)`.
     - Caches `tooltip_bounds = Rect2 { x: layout.origin.x, y: layout.origin.y, width: layout.box_size.width, height: layout.box_size.height }` and `anchor_bounds = anchor_in_viewport` for `resolve_tooltip_pointer`.
     - Renders inside `gpui::deferred(...)` at `layout.origin` (in window coordinates, unconstrained by plot clipping) with `.occlude()` so pointer and wheel scroll events over the panel stay on the tooltip:
       - Translucent panel (`bg(theme.tooltip_bg)`, `border_1()`, `border_color(theme.tooltip_border)`, `rounded(px(8.0))`, `px(10.0)`, `py(8.0)`).
       - In `ConstrainedToViewport` mode, caps container to `layout.box_size` and renders rows using the exact Pass 1/Pass 2 rule (horizontal `[swatch + label.truncate(), value]` when it fits, or stacked `flex_col` with `value` wrapped at `final_inner_width` so rendered height matches measured post-wrap height):
         - `TooltipScrollMode::RowsOnly`: pins header and divider + `Total` (`flex_none()`), and wraps visible-series rows in a `Stateful<Div>` (`id(("stacked-bar-tooltip-rows", cx.entity_id()))`) with `.max_h(px(rows_h)).overflow_y_scroll()`.
         - `TooltipScrollMode::WholePanel`: wraps the entire inner stack (header + visible-series rows + divider + `Total`) in a single bounded `Stateful<Div>` (`id(("stacked-bar-tooltip-body", cx.entity_id()))`) with `.max_h(px(inner_avail_h)).overflow_y_scroll()` so no content exceeds `layout.box_size.height` and all rows plus `Total` stay reachable by scroll.
  3. **X-axis row** (`h(px(config.x_axis_height))`):
     - Left spacer `w(px(config.y_axis_width))` + right `.relative().flex_1().h_full()` label strip.
     - Measures each bucket label via `window.text_system().shape_line(...)` at `text_xs`, calls `compute_x_axis_labels(&centers, &widths, 0.0, plot_width, config.x_label_min_gap)`, and renders each returned `XAxisLabelPlacement` at `.absolute().left(px(p.left_x)).w(px(p.max_width)).truncate()` with text alignment matching `p.alignment`.
  4. **Interactive legend row** (when `config.show_legend && !series.is_empty()`):
     - Wrapping horizontal row of clickable items (`id(("stacked-bar-legend", idx))`, `cursor_pointer()`, `on_click`), displaying color dot + label; toggled-off series dim (`opacity(0.42)` / `theme.legend_muted_text`) and are excluded from bars, Y-axis scale, and tooltip breakdown.

### 4.3 `DonutGauge` (`kit::charts::donut_gauge`)
- Stateless GPUI component (`#[derive(IntoElement)]`, `impl RenderOnce for DonutGauge`).
- Builder API:
  - `DonutGauge::new(fraction: f32)` and `DonutGauge::from_percent(percent: f32)`.
  - `.size(f32)` (`88.0`), `.stroke_width(f32)` (`8.0`), `.line_cap(LineCap)` (`LineCap::Round`).
  - `.track_color(Hsla)`, `.fill_color(Hsla)` (explicit fixed arc color), `.thresholds(ThresholdStops)` + `.threshold_palette(ThresholdPalette)` + `.with_threshold_colors()` + `.mode(QuotaBarMode)`.
  - `.value_text(impl Into<SharedString>)`, `.label(impl Into<SharedString>)`, `.value_color(Hsla)`, `.label_color(Hsla)`, `.theme(&ChartTheme)`, `.bento_theme(&BentoTheme)`.
- Anti-Aliased Painting (`gpui-pre =0.3.14` verified):
  - `gpui::PathBuilder::with_style(PathStyle::Stroke(StrokeOptions { line_width, line_cap, line_join: LineJoin::Round, ..Default::default() }))` + `cubic_bezier_to` + `window.paint_path`.
  - Background track: full-circle `donut_arc_cubics(center, radius, 0.0, TAU)`, closed via `b.close()`, `LineCap::Butt`, painted in `track_color`.
  - Progress arc: computed from `progress_to_sweep_rad(fraction)`. Skipped at `0.0`; closed with `LineCap::Butt` when `is_full_circle(fraction)` to prevent a 12-o'clock overlap seam; otherwise open path with configured `line_cap`.
  - Centered overlay: `.relative()` container with `.absolute().inset_0()` canvas + centered vertical flex column for `value_text` and optional `label`.

### 4.4 `QuotaBar` (`kit::charts::quota_bar`)
- Stateless GPUI component (`#[derive(IntoElement)]`, `impl RenderOnce for QuotaBar`).
- `#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)] pub enum QuotaBarMode { #[default] Remaining, Used }`.
- Builder API:
  - `QuotaBar::new(percent: f32)` (sanitized `[0.0, 100.0]`), `.mode(QuotaBarMode)`.
  - `.thresholds(ThresholdStops)` (default `<=15%` red, `<=35%` yellow, `<=65%` green-yellow, `>65%` green), `.palette(ThresholdPalette)`, `.fill_color(Hsla)` (explicit override).
  - `.bar_height(f32)` (`8.0`), `.track_color(Hsla)`, `.text_color(Hsla)`, `.muted_color(Hsla)`.
  - `.label(impl Into<SharedString>)`, `.percent_label(impl Into<SharedString>)` (defaults to `format!("{:.0}%", sanitized_percent)`), `.reset_subtitle(impl Into<SharedString>)`.
  - `.theme(&ChartTheme)`, `.bento_theme(&BentoTheme)`.
- Rendering contract:
  - Fill fraction = `sanitized_percent / 100.0`; fill pill uses `gpui::relative(fill_fraction)` (omitted when `0.0`) inside rounded pill track (`rounded(px(bar_height * 0.5))`, `overflow_hidden()`).
  - Resolved fill color: explicit `fill_color` if set; otherwise `palette.color_for(classify_threshold(effective_health_percent(sanitized_percent, mode == Used), thresholds))`.
  - Right-aligned percentage label (`min_w(px(38.0))`, `text_xs`, `FontWeight::MEDIUM`) aligned with the bar; optional `label` above and `reset_subtitle` below.

---

## 5. Translucent Bento Design System (`kit::bento`)

Tuned for macOS vibrancy windows configured with `gpui::WindowBackgroundAppearance::Blurred` (and usable on opaque windows).

### 5.1 `BentoTheme`
`#[derive(Debug, Clone, Copy, PartialEq)] pub struct BentoTheme`

| Token group | Fields (`gpui::Hsla` / `f32`) | Translucent vibrancy design intent |
| --- | --- | --- |
| Surfaces | `window_tint`, `surface`, `surface_elevated`, `surface_subtle` | Layered translucent alpha (`0.0 < a < 1.0`) for macOS blurred backdrop in dark and light modes |
| Borders | `border`, `border_subtle` | Hairline `1px` translucent specular edge (light-alpha in dark mode, dark-alpha in light mode) |
| Text | `text_primary`, `text_secondary`, `text_muted` | High-legibility contrast over blurred backgrounds |
| Accents | `accent`, `accent_muted`, `positive`, `warning`, `critical` | Semantic status and highlight accents aligned with `ThresholdPalette` |
| Geometry | `card_radius` (`12.0`), `tile_radius` (`8.0`), `card_padding` (`14.0`) | Consistent Bento card/tile radii and padding |

Constructors: `BentoTheme::dark()` (`Default`), `BentoTheme::light()`, and `BentoTheme::from_window_appearance(gpui::WindowAppearance)` (`Dark | VibrantDark => dark()`, `Light | VibrantLight => light()`).

### 5.2 Surface Primitives
All helpers return `gpui::Div` for fluent GPUI composition:
- `#[must_use] pub fn bento_card(theme: &BentoTheme) -> Div`: translucent glass pane (`flex_col`, `gap(px(10.0))`, `p(px(theme.card_padding))`, `rounded(px(theme.card_radius))`, `bg(theme.surface)`, `border_1()`, `border_color(theme.border)`).
- `#[must_use] pub fn bento_section_header(title: impl Into<SharedString>, subtitle: Option<SharedString>, theme: &BentoTheme) -> Div`: horizontal header row (`justify_between`, `items_center`) with semibold `theme.text_secondary` title and optional muted `theme.text_muted` subtitle.
- `#[must_use] pub fn bento_stat_tile(label: impl Into<SharedString>, value: impl Into<SharedString>, detail: Option<SharedString>, theme: &BentoTheme) -> Div`: inset translucent KPI tile (`bg(theme.surface_subtle)`, `rounded(px(theme.tile_radius))`, `border_1()`, `border_color(theme.border_subtle)`) with muted label, prominent semibold value, and optional secondary detail.

---

## 6. Validation Rules, Edge Cases & Verification

### 6.1 Required Headless Verification Coverage (No Display Server Required)
1. **Lean 4 proofs (`proofs/Emaki/Charts.lean`)**:
   - `normalizeStops_wf`, `classifyThreshold_monotone`, `effectiveHealth_bounds`.
   - `placeTooltip_in_bounds` (for fitting tooltips).
   - `selectVisibleLabels_non_overlapping`, `selectVisibleLabels_sorted`, `selectVisibleLabels_in_bounds`.
2. **Core headless unit tests (`crates/emaki-core/src/charts.rs`, run via `mise run verify:fast`)**:
   - `nice_y_ticks`: zero, negative, `NaN`, `+Inf`, tiny decimals, small integers, millions, `target_ticks` clamping, monotonicity, `ticks[0] == 0.0`, `scale.max >= max_value`.
   - `compute_stacked_bar_layout`: empty buckets, single bucket (`max_bar_width` & centering), multi-series contiguity, single `is_topmost`, all-zero/negative/`NaN`, hidden series Y-axis rescale, all series hidden, dense slots (`slot_width < min_bar_width`, no overlap), non-positive `plot_rect`.
   - `hit_test_bar_column`: interior slots, boundaries, exact right edge, outside bounds, `NaN`, empty layout.
   - `compute_tooltip_layout`, `place_floating_tooltip`, & `resolve_tooltip_pointer`:
     - Fitting tooltip (`FitsInPlot`): right placement, flip-to-left near right edge, top/bottom edge clamping.
     - Compact plot + roomy viewport regression (`FitsInViewport`): `120×158 px` plot, `8 px` margin, `180×210 px` tooltip (long formatted values + multi-series) placed cleanly inside viewport without clipping.
     - **Width-induced wrapping overflow regression (`ConstrainedToViewport` / `RowsOnly`)**: `120×158 px` viewport, `8 px` margin (`avail = 104×142 px`), five `14 px` rows, `4 px` row gaps, `8 px` vertical padding, `1 px` divider (single-line natural height `135 px <= 142 px`), with one constrained stacked row having a 1-line label plus a 2-line wrapped formatted value (`3` lines = `+28 px`, `measured_height = 163 px > 142 px`) — asserts `overflow_mode == ConstrainedToViewport`, `scroll_mode == TooltipScrollMode::RowsOnly`, `scroll_rows == true`, `box_size == (104, 142)`, and `rows_viewport_height == Some(93.0)` with pinned header (`18 px`) and `Total` (`15 px`).
     - **Pinned-content overflow regression (`ConstrainedToViewport` / `WholePanel`)**: `120×158 px` viewport, `8 px` margin (`avail = 104×142 px`), `8 px` vertical padding (`inner_avail_h = 126 px`), `18 px` header, and an 8-line wrapped `Total` (`113 px` footer + divider → `pinned_h = 131 px > 126 px`) — asserts `overflow_mode == ConstrainedToViewport`, `scroll_mode == TooltipScrollMode::WholePanel`, `scroll_rows == true`, `box_size == (104, 142)`, and `rows_viewport_height == Some(126.0)` (total panel height stays `142 px`, never overflowing to `161 px`, with all rows and `Total` reachable in one bounded scroll region).
     - Tall multi-series viewport overflow regression (`ConstrainedToViewport` / `RowsOnly`): 12 visible series exceeding a `120×158 px` viewport — verifies `scroll_mode == TooltipScrollMode::RowsOnly`, `scroll_rows == true`, and pinned header + `Total` budget preserved.
     - **Outside-plot pointer transition & scroll reachability regression (`resolve_tooltip_pointer`)**: hovered bucket in a compact `120×158 px` plot with a scrollable tooltip placed outside `plot_bounds` — verifies pointer traversal from hovered bar → `anchor_gap` bridge corridor (`KeepTooltip`) → interior of `tooltip_bounds` outside `plot_bounds` (`KeepTooltip`, preserving active bucket for scrolling to the final row) → return to plot (`TrackPlot`) → exit beyond plot/bridge/tooltip (`Dismiss`).
   - `compute_x_axis_labels`:
     - Compact date regression: 5 buckets, `100 px` plot, `56 px` labels, `6 px` gap — retains non-overlapping labels strictly within `[0, 100]` (`prev.left + prev.max_width + 6 <= next.left`).
     - Compact short-label regression: 5 buckets, `100 px` plot, `14 px` labels, `4 px` gap — retains all 5 labels `[0, 1, 2, 3, 4]` centered on each bucket without overlap.
     - Roomy date regression: 5 buckets, `340 px` plot, `56 px` labels, `6 px` gap — retains all 5 labels centered under each bucket.
     - Single oversized label (`120 px` in `80 px` plot) — clamps `max_width = 80.0` inside `[0, 80]`.
   - `compute_donut_ring_geometry` & `donut_arc_cubics`: zero/negative/non-finite bounds, stroke clamping, 0%/25%/50%/75%/100%, `is_full_circle`, over-100%/negative/`NaN`, radial midpoint accuracy within `0.001 * radius`.
   - `classify_threshold` & `effective_health_percent`: exact boundaries (`0`, `15`, `15.01`, `35`, `35.01`, `65`, `65.01`, `100`), out-of-range/`NaN`, misordered custom stops, remaining vs used mode.
   - `format_compact_value`: `0`, decimals, integers, `K`, `M`, `B`, negative/`NaN`.
3. **GPUI adapter & Bento tests (`crates/emaki-gpui`, run via `mise x -- cargo test -p emaki-gpui`)**:
   - `StackedBarState`: initialization, toggling series, hover updates, `sync_series_count` preserving toggles, `sync_bucket_count` clearing stale hover.
   - `DonutGauge` / `QuotaBar` color resolution helpers (explicit override vs threshold lookup in `Remaining` and `Used` modes).
   - `BentoTheme`: `dark()` vs `light()` distinctness, `from_window_appearance` across all 4 `WindowAppearance` variants, translucent alpha bounds (`0.0 < alpha < 1.0`), and `ChartTheme::from_bento`.

### 6.2 Rollout & Preservation Constraints
- Preserve all pre-existing uncommitted tracked and untracked files in `/Users/taco/gits/tacogips/emaki` untouched (including `design-docs/specs/design-gpui-port.md`, `design-docs/user-qa/gpui-port-qa.md`, and pre-existing edits in `crates/emaki-gpui/src/kit/mod.rs`).
- Local-only git mode (`gitPush: false`): do not push or merge/integrate base branch; never add AI attribution or co-author trailers.

### 6.3 Verification Commands (via `mise`)
1. `mise run formal:verify` (builds `Emaki` including `Emaki.Charts` and confirms zero `sorry`/`admit`/`native_decide`/custom `axiom`)
2. `mise run verify:fast` (L1: `fmt-check` + `clippy-core` + `test-core` covering `emaki_core::charts`)
3. `mise x -- cargo check -p emaki-gpui`
4. `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings`
5. `mise x -- cargo test -p emaki-gpui`
6. `mise run verify` (L3: full workspace `fmt-check` + `clippy --workspace --all-targets -D warnings` + all nextest)
