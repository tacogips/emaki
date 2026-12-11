# charts-bento-04-gpui-charts-gauges

- **planId**: `charts-bento-04-gpui-charts-gauges`. **planPath**: `impl-plans/active/charts-bento-04-gpui-charts-gauges.md`.
- **Wave**: 3. **dependsOn**: `["charts-bento-02-gpui-bento", "charts-bento-03-core-charts-math"]`.
- **Design**: `design-docs/specs/design-charts-and-bento.md` §2, §4.1, §4.3, §4.4, §6.1.
- **Progress log**: `impl-plans/progress/charts-bento-04-gpui-charts-gauges.md`.
- **Evidence dir**: `tmp/charts-bento-20261211/charts-bento-04-gpui-charts-gauges/`.

## Intent & Context
Create the `emaki_gpui::kit::charts` module foundation: the public `kit::charts::math` facade over `emaki_core::charts::*`, shared chart styling (`ChartTheme` with `ChartTheme::from_bento(&BentoTheme)`, `ThresholdPalette`, `ValueFormatter`), and the two stateless GPUI gauge components (`DonutGauge` and `QuotaBar`), wired into `crates/emaki-gpui/src/kit/mod.rs`. Plan `05` builds `StackedBarChart` directly on top of `ChartTheme`, `ValueFormatter`, and `kit::charts::math` pinned here.

## Non-goals (Do Not Do These)
- Do **not** implement `StackedBarChart` (owned by plan `05`).
- Do **not** duplicate pure math logic in `emaki-gpui`; `kit::charts::math` MUST be a pure re-export facade over `emaki_core::charts::*`.
- Do **not** edit `crates/emaki-core/`, `proofs/`, `crates/emaki-gpui/src/lib.rs`, `crates/emaki-gpui/src/kit/bento.rs`, `Cargo.toml`, `Cargo.lock`, or any pre-existing uncommitted files (`code_editor.rs`, `input.rs`, `icon_button.rs`, `list_nav.rs`, `crates/emaki-pdf-gpui/`).
- Do **not** revert or alter pre-existing lines (including plan `02`'s `bento` exports) in `crates/emaki-gpui/src/kit/mod.rs`.

## File-level Changes
- `crates/emaki-gpui/src/kit/charts/math.rs` (new, `< 20` lines)
  - Public facade: `//! Pure GPUI-independent chart geometry and layout math (re-exported from `emaki_core::charts`).` followed by `pub use emaki_core::charts::*;`.
- `crates/emaki-gpui/src/kit/charts/mod.rs` (shared path — created here; extended by plan `05` with `stacked_bar`)
  - Declare `pub mod donut_gauge; pub mod math; pub mod quota_bar;` and re-export `pub use donut_gauge::DonutGauge; pub use quota_bar::{QuotaBar, QuotaBarMode}; pub use math::{ThresholdLevel, ThresholdStops};`.
  - Pin `ThresholdPalette` (`#[derive(Debug, Clone, Copy, PartialEq)]`):
    - Fields (`gpui::Hsla`): `pub critical`, `pub warning`, `pub caution`, `pub healthy`.
    - `Default`: red (`critical`), yellow/amber (`warning`), green-yellow/lime (`caution`), green (`healthy`).
    - `#[must_use] pub fn color_for(&self, level: ThresholdLevel) -> Hsla`.
  - Pin `ChartTheme` (`#[derive(Debug, Clone, Copy, PartialEq)]`) — contract for plan `05`:
    - Fields (`gpui::Hsla` / `ThresholdPalette`): `pub gridline`, `pub axis_text`, `pub tooltip_bg`, `pub tooltip_border`, `pub tooltip_text`, `pub tooltip_muted_text`, `pub hover_column_bg`, `pub legend_text`, `pub legend_muted_text`, `pub track_bg`, `pub value_text`, `pub label_text`, `pub thresholds: ThresholdPalette`.
    - Constructors: `Default` (`Self::dark()`), `#[must_use] pub fn dark() -> Self`, `#[must_use] pub fn light() -> Self`, `#[must_use] pub fn from_bento(theme: &BentoTheme) -> Self`.
  - Pin `pub type ValueFormatter = Arc<dyn Fn(f64) -> SharedString + Send + Sync>;` and `#[must_use] pub fn default_value_formatter() -> ValueFormatter` wrapping `emaki_core::charts::format_compact_value`.
- `crates/emaki-gpui/src/kit/charts/quota_bar.rs` (new, `< 260` lines including tests)
  - `#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)] pub enum QuotaBarMode { #[default] Remaining, Used }`
  - `#[derive(IntoElement)] pub struct QuotaBar` implementing `RenderOnce`:
    - Constructor: `#[must_use] pub fn new(percent: f32) -> Self` (sanitizes via `math::sanitize_percent`).
    - Fluent builders (`#[must_use]`): `.mode(QuotaBarMode)`, `.thresholds(ThresholdStops)`, `.palette(ThresholdPalette)`, `.fill_color(Hsla)`, `.bar_height(f32)` (default `8.0`, clamped `>= 2.0`), `.track_color(Hsla)`, `.text_color(Hsla)`, `.muted_color(Hsla)`, `.label(impl Into<SharedString>)`, `.percent_label(impl Into<SharedString>)`, `.reset_subtitle(impl Into<SharedString>)`, `.theme(&ChartTheme)`, `.bento_theme(&BentoTheme)`.
    - Pure helper `#[must_use] pub fn resolved_fill_color(&self) -> Hsla` (explicit `fill_color` overrides threshold lookup; otherwise `palette.color_for(classify_threshold(effective_health_percent(percent, mode == Used), thresholds))`) and `#[must_use] pub fn resolved_percent_label(&self) -> SharedString` (explicit override or `format!("{:.0}%", self.percent).into()`).
    - `render_once`: outer `div().flex().flex_col().gap(px(4.0)).w_full()`, optional top label row, middle row with rounded pill track (`flex_1()`, `h(px(bar_height))`, `rounded(px(bar_height * 0.5))`, `overflow_hidden()`, `bg(track_color)`) + inner fill pill (`h_full()`, `w(gpui::relative(fill_fraction))`, `rounded(px(bar_height * 0.5))`, `bg(fill_color)` — omitted when `fill_fraction <= 0.0`) + right-aligned percentage label (`min_w(px(38.0))`, right-aligned `text_xs()`, `FontWeight::MEDIUM`), and optional `reset_subtitle` (`text_xs()`, `muted_color`).
- `crates/emaki-gpui/src/kit/charts/donut_gauge.rs` (new, `< 280` lines including tests)
  - `#[derive(IntoElement)] pub struct DonutGauge` implementing `RenderOnce`:
    - Constructors: `#[must_use] pub fn new(fraction: f32) -> Self` (sanitizes via `math::sanitize_fraction`), `#[must_use] pub fn from_percent(percent: f32) -> Self`.
    - Fluent builders (`#[must_use]`): `.size(f32)` (default `88.0`), `.stroke_width(f32)` (default `8.0`), `.line_cap(gpui::LineCap)` (default `LineCap::Round`), `.track_color(Hsla)`, `.fill_color(Hsla)`, `.thresholds(ThresholdStops)`, `.threshold_palette(ThresholdPalette)`, `.with_threshold_colors()`, `.mode(QuotaBarMode)`, `.value_text(impl Into<SharedString>)`, `.label(impl Into<SharedString>)`, `.value_color(Hsla)`, `.label_color(Hsla)`, `.theme(&ChartTheme)`, `.bento_theme(&BentoTheme)`.
    - Pure helper `#[must_use] pub fn resolved_arc_color(&self) -> Hsla` (explicit `fill_color` wins; else if threshold colors enabled, evaluates `classify_threshold(effective_health_percent(fraction * 100.0, mode == Used), thresholds)`; else theme/default accent).
    - Anti-aliased `canvas` painting (verified `gpui-pre =0.3.14` API):
      - Compute `compute_donut_ring_geometry(local_rect, stroke_width)`.
      - Helper `paint_arc_cubics(window, segments, stroke_width, line_cap, close_path, color)`: builds `PathBuilder::stroke(px(stroke_width)).with_style(PathStyle::Stroke(StrokeOptions { line_width: stroke_width, line_cap, line_join: LineJoin::Round, miter_limit: 4.0 }))`, calls `move_to(p0)` and `cubic_bezier_to(p1, c1, c2)` for each segment, calls `close()` iff `close_path`, and paints via `if let Ok(path) = b.build() { window.paint_path(path, color); }`.
      - Track: full-circle `donut_arc_cubics(center, radius, 0.0, TAU)` with `LineCap::Butt`, `close_path = true`, `track_color`.
      - Progress arc: `sweep = progress_to_sweep_rad(fraction)`; skipped when `sweep <= 0.0`; if `is_full_circle(fraction)` paint closed with `LineCap::Butt` (no 12-o'clock overlap blob); else open with configured `line_cap`.
      - Centered overlay: `.relative().w(px(size)).h(px(size)).flex().items_center().justify_center().flex_none()` containing `.absolute().inset_0()` canvas plus centered vertical flex column with `value_text` and optional `label`.
- `crates/emaki-gpui/src/kit/mod.rs` (shared path — additive lines only)
  - Add `pub mod charts;` in alphabetical order and `pub use charts::{ChartTheme, DonutGauge, QuotaBar, QuotaBarMode, ThresholdLevel, ThresholdPalette, ThresholdStops};`. Preserve all pre-existing lines (including `bento` exports) verbatim.

## Patterns to Imitate
- `crates/emaki-gpui/src/kit/icon_button.rs:render_icon` and `CanvasPen` — `gpui::canvas` + `PathBuilder` + `window.paint_path` + `Hsla` theme.
- `crates/emaki-gpui/src/kit/diagram_canvas/render.rs:224-232,526` — verified compiling in-repo pattern for `PathBuilder::stroke(...).with_style(PathStyle::Stroke(StrokeOptions { line_width, line_cap, line_join, miter_limit }))` and `cubic_bezier_to(p1, c1, c2)`.

## Pitfalls
- **100% full-circle round-cap seam**: when `is_full_circle(fraction)` is true, you MUST close the path (`close()`) and use `LineCap::Butt` so two round caps do not stack at 12 o'clock.
- **0% empty fill pill**: in `QuotaBar`, skip rendering the inner fill `div` when `fill_fraction <= 0.0` so a rounded pill stub is not drawn at 0%.
- **Coordinate origin in `canvas` paint**: `bounds` passed to the `canvas` paint callback are in **window coordinates** (`bounds.origin.x`, `bounds.origin.y`), so construct `Rect2 { x: f32::from(bounds.origin.x), y: f32::from(bounds.origin.y), width: f32::from(bounds.size.width), height: f32::from(bounds.size.height) }` before calling `compute_donut_ring_geometry` (do NOT assume `(0, 0)` origin!).
- **Top-level re-export collisions**: verify `crates/emaki-gpui/src/lib.rs` (`pub use kit::*;`) compiles cleanly with zero ambiguous glob re-exports.

## Tests (input -> expected; headless in `emaki-gpui`, test names include `charts`)
- `ThresholdPalette::default().color_for(...)` returns distinct colors for `Critical`, `Warning`, `Caution`, `Healthy`.
- `ChartTheme::dark() != ChartTheme::light()`, `ChartTheme::from_bento(&BentoTheme::dark())` and `from_bento(&BentoTheme::light())` inherit `BentoTheme` surface/border/text/status tokens cleanly.
- `default_value_formatter()` formats `0.0 -> "0"`, `1_500.0 -> "1.5K"`.
- `QuotaBar::resolved_fill_color`:
  - `Remaining` mode: `10.0 -> critical`, `15.0 -> critical`, `25.0 -> warning`, `50.0 -> caution`, `80.0 -> healthy`.
  - `Used` mode: `90.0` (10% remaining) `-> critical`, `70.0` (30% remaining) `-> warning`, `45.0` (55% remaining) `-> caution`, `10.0` (90% remaining) `-> healthy`.
  - Explicit `.fill_color(custom)` overrides threshold palette.
  - Out-of-range/`NaN` inputs sanitize cleanly (`-5.0 -> "0%"`, `150.0 -> "100%"`, `NaN -> "0%"`).
- `DonutGauge::resolved_arc_color`: explicit `.fill_color(c)` wins; `.with_threshold_colors()` maps `Remaining` and `Used` fractions to the expected `ThresholdPalette` colors; `from_percent(120.0)` and `new(f32::NAN)` clamp cleanly.

## Verification (each exit 0; full logs under evidence dir)
1. `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/charts/mod.rs crates/emaki-gpui/src/kit/charts/math.rs crates/emaki-gpui/src/kit/charts/donut_gauge.rs crates/emaki-gpui/src/kit/charts/quota_bar.rs` exits 0.
2. `mise run check-gpui` exits 0.
3. `mise x -- cargo nextest run -p emaki-gpui -E 'test(/charts/)'` exits 0 with all chart gauge/theme tests passing.
4. `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` exits 0.
5. `wc -l crates/emaki-gpui/src/kit/charts/*.rs` — every file `< 1000`.
6. `git diff --stat -- crates/emaki-gpui/src/lib.rs` is empty and `shasum -a 256 crates/emaki-gpui/src/kit/bento.rs` matches your pre-run hash.

## Done Criteria (Mechanical)
- `kit::charts::math`, `ChartTheme`, `ThresholdPalette`, `ValueFormatter`, `DonutGauge`, and `QuotaBar` compile cleanly, export through `kit::mod` without collisions, and pass all headless tests and clippy `-D warnings`.
- Only owned `writePaths` and declared `sharedPaths` changed; progress log contains mode check, intent snapshot, pre/post SHA-256 hashes, and complete command/exit/log evidence.
