# charts-bento-05-gpui-stacked-bar

- **planId**: `charts-bento-05-gpui-stacked-bar`. **planPath**: `impl-plans/active/charts-bento-05-gpui-stacked-bar.md`.
- **Wave**: 4. **dependsOn**: `["charts-bento-04-gpui-charts-gauges"]`.
- **Design**: `design-docs/specs/design-charts-and-bento.md` §2, §3.4, §3.5, §4.2, §6.1.
- **Progress log**: `impl-plans/progress/charts-bento-05-gpui-stacked-bar.md`.
- **Evidence dir**: `tmp/charts-bento-20261211/charts-bento-05-gpui-stacked-bar/`.

## Intent & Context
Implement the interactive `StackedBarChart` GPUI view (`Entity<StackedBarChart>`), its pure value-level view state (`StackedBarState`), config (`StackedBarConfig`), events (`StackedBarEvent`), data structs (`ChartSeries`, `ChartBucket`), and exports in `kit/charts/mod.rs` and `kit/mod.rs`. Builds directly on `emaki_core::charts` (re-exported via `kit::charts::math`) and `ChartTheme` / `ValueFormatter` from plan `04`.

## Non-goals (Do Not Do These)
- Do **not** duplicate pure math in `stacked_bar.rs`; call `super::math::*` (`compute_stacked_bar_layout`, `hit_test_bar_column`, `compute_x_axis_labels`, `tooltip_target_width`, `row_needs_vertical_stack`, `compute_tooltip_layout`, `resolve_tooltip_pointer`).
- Do **not** register `window.on_mouse_event` inside `canvas` prepaint (GPUI `debug_assert_paint()` rejects prepaint registration in debug builds).
- Do **not** clear `hovered_bucket` inside the plot div's own `.on_hover(false)` (would dismiss a deferred scrollable tooltip outside the plot before the pointer can enter or scroll it).
- Do **not** edit `crates/emaki-core/`, `proofs/`, `crates/emaki-gpui/src/lib.rs`, `bento.rs`, `donut_gauge.rs`, `quota_bar.rs`, `Cargo.toml`, `Cargo.lock`, or any pre-existing uncommitted files (`code_editor.rs`, `input.rs`, `icon_button.rs`, `list_nav.rs`, `crates/emaki-pdf-gpui/`).

## File-level Changes
- `crates/emaki-gpui/src/kit/charts/stacked_bar.rs` (new, `< 650` lines including tests)
  - **Public data & state types**:
    - `ChartSeries { pub label: SharedString, pub color: Hsla }`
    - `ChartBucket { pub label: SharedString, pub values: Vec<f64> }`
    - `StackedBarEvent { LegendToggled { series_index: usize, visible: bool }, HoverChanged(Option<usize>) }` (`Debug, Clone, Copy, PartialEq, Eq`).
    - `StackedBarConfig`: `height: f32` (`180.0`), `y_axis_width: f32` (`48.0`), `x_axis_height: f32` (`22.0`), `target_y_ticks: usize` (`4`), `bar_gap_ratio: f32` (`0.28`), `max_bar_width: Option<f32>` (`Some(44.0)`), `min_bar_width: f32` (`2.0`), `bar_corner_radius: f32` (`3.0`), `x_label_min_gap: f32` (`6.0`), `tooltip_margin: f32` (`8.0`), `show_legend: bool` (`true`), `show_gridlines: bool` (`true`), `empty_label: SharedString` (`"No data".into()`), with `Default`.
    - `StackedBarState` (`#[derive(Debug, Clone, PartialEq, Eq, Default)]`):
      - Methods: `new(series_count)`, `is_series_visible(idx) -> bool`, `toggle_series(idx) -> Option<bool>`, `set_series_visible(idx, visible) -> bool`, `visible_series() -> &[bool]`, `hovered() -> Option<usize>`, `set_hovered(Option<usize>) -> bool`, `sync_series_count(count)` (preserves existing toggles when count stays/grows; truncates if shorter), `sync_bucket_count(count)` (clears `hovered_bucket` if out of range).
  - **`StackedBarChart` view (`impl Render for StackedBarChart`, `impl EventEmitter<StackedBarEvent> for StackedBarChart`)**:
    - Fields: `series: Vec<ChartSeries>`, `buckets: Vec<ChartBucket>`, `state: StackedBarState`, `config: StackedBarConfig`, `theme: ChartTheme`, `value_formatter: ValueFormatter`, `plot_bounds: Option<Bounds<Pixels>>`, `tooltip_bounds: Option<Rect2>`, `anchor_bounds: Option<Rect2>`.
    - Constructors & mutators: `new(series, buckets, cx: &mut Context<Self>)`, `.with_config(StackedBarConfig)`, `.with_theme(ChartTheme)`, `.with_bento_theme(&BentoTheme)`, `.with_value_formatter(impl Fn(f64) -> SharedString + Send + Sync + 'static)`, `set_data(series, buckets, cx)` (preserves existing `visible_series` toggles only when refreshed series labels match in order; resets `visible_series` to all `true` whenever refreshed series labels differ even if `series.len()` is unchanged; then calls `sync_bucket_count` and `cx.notify()`), `set_theme(ChartTheme, cx)`, `state(&self) -> &StackedBarState`, `toggle_series(idx, cx)`.
  - **Rendering & interaction (exact `design-charts-and-bento.md` §4.2 contract)**:
    1. **Same-frame tooltip layout & bounds update BEFORE building the plot canvas**:
       - At the top of `StackedBarChart::render`, when `hovered_bucket == Some(idx)` and `plot_bounds` is cached, compute the stacked bar layout + tooltip layout **before** constructing the plot canvas (and when `hovered_bucket.is_none()` or `plot_bounds.is_none()`, clear `self.tooltip_bounds = None` and `self.anchor_bounds = None` immediately):
         - Format bucket header, all visible series `(label, formatted_value)`, and `("Total", formatted_total)`.
         - **Pass 1**: measure single-line widths via `window.text_system().shape_line(...)` at `text_xs` font style, call `tooltip_target_width(&metrics, viewport_size, config.tooltip_margin)`.
         - **Pass 2**: when `target.is_width_constrained`, measure exact wrapped line counts at `target.final_inner_width` via `window.text_system().line_wrapper(font, font_size).wrap_line(&[LineFragment::text(s)], px(wrap_w), IndentAdjustment::NoIndent)` (`1 + boundaries.count()`) using `row_needs_vertical_stack(...)` (1-line label + wrapped value lines when stacked, or 1 line when horizontal), fill `header_lines` / `row_lines` / `total_lines`, and call `compute_tooltip_layout(&metrics, anchor_in_viewport, plot_in_viewport, viewport_size, config.tooltip_margin)`.
         - Immediately update `self.tooltip_bounds = Some(Rect2 { x: layout.origin.x, y: layout.origin.y, width: layout.box_size.width, height: layout.box_size.height })` and `self.anchor_bounds = Some(anchor_in_viewport)` BEFORE building the plot canvas so the first hovered frame and every bar-to-bar switch have current-frame bounds ready (and inside the canvas paint closure, read live `entity.read(cx)` bounds as well).
    2. **Plot row** (`flex_row`, height `(config.height - config.x_axis_height).max(40.0)`):
       - Left Y-axis column (`w(px(config.y_axis_width))`): right-aligned tick labels formatted with `value_formatter`, ordered from `scale.max` (top) to `0.0` (bottom) with `justify_between()` to align with horizontal gridlines.
       - Right plot container (`id(("stacked-bar-plot", cx.entity_id()))`, `.relative().flex_1().h_full()`):
         - `gpui::canvas` **prepaint**: stores `plot_bounds = Some(bounds)` on entity (`entity.update(cx, |this, _| this.plot_bounds = Some(bounds))`) — NO `cx.notify()` and NO `window.on_mouse_event` here!
         - `gpui::canvas` **paint**:
           - Computes `compute_stacked_bar_layout` in local `(0, 0, w, h)` coordinates (converting painted quads to window coordinates by adding `bounds.origin`).
           - Paints subtle `1px` horizontal gridlines (`window.paint_quad(fill(..., theme.gridline))`), subtle hover column highlight (`theme.hover_column_bg`) behind `hovered_bucket`, and stacked bar segments bottom-to-top via `window.paint_quad` with `PaintQuad::corner_radii(Corners { top_left: r, top_right: r, bottom_right: px(0.0), bottom_left: px(0.0) })` ONLY when `seg.is_topmost` (`r` clamped to `min(bar_width * 0.5, seg_height)`).
           - **Paint-phase per-frame tooltip pointer listeners**: read live `(hovered_bucket, tooltip_bounds, anchor_bounds)` from `entity.read(cx)`; when `hovered_bucket.is_some()` and both rects are `Some`, register per-frame `window.on_mouse_event::<MouseMoveEvent>` and `window.on_mouse_event::<MouseExitEvent>` during this **paint** callback (filtering `phase == DispatchPhase::Bubble`, verified `gpui-pre-0.3.14/src/window.rs:5943–5961` `debug_assert_paint()`, auto-cleared next frame):
             - `MouseMoveEvent` (`phase == DispatchPhase::Bubble`): calls `resolve_tooltip_pointer(pos, plot_rect_win, anchor_rect, tooltip_rect)`:
               - `KeepTooltip` -> leave `hovered_bucket` unchanged.
               - `TrackPlot` -> compute local `Point2`, call `hit_test_bar_column`, update `hovered_bucket` + emit `HoverChanged` + `cx.notify()` only if changed.
               - `Dismiss` -> set `hovered_bucket = None`, clear cached `tooltip_bounds`/`anchor_bounds`, emit `HoverChanged(None)`, `cx.notify()`.
             - `MouseExitEvent` (`phase == DispatchPhase::Bubble`): set `hovered_bucket = None`, clear cached `tooltip_bounds`/`anchor_bounds`, emit `HoverChanged(None)`, `cx.notify()`.
         - `.on_mouse_move` on plot container (activates initial hover when `hovered_bucket.is_none()`): converts `e.position` via cached `plot_bounds`, runs `hit_test_bar_column`, updates `hovered_bucket` + emits `HoverChanged` + `cx.notify()` only on change.
         - Empty state: centered muted `config.empty_label` when `buckets.is_empty()`.
    3. **Floating translucent hover tooltip overlay** (from the layout computed in step 1):
       - Render in **window coordinates** using `gpui::deferred(gpui::anchored().position(point(px(layout.origin.x), px(layout.origin.y))).child(tooltip_panel))` (or explicitly subtract the containing `.relative()` container's cached window origin when using `.absolute().left().top()`) so the rendered tooltip rect matches `self.tooltip_bounds` pixel-for-pixel even when `StackedBarChart` is embedded inside a `bento_card` at non-zero window coordinates.
       - Apply `.occlude()`, translucent `theme.tooltip_bg`, `border_1()`, `border_color(theme.tooltip_border)`, `rounded(px(8.0))`, `px(10.0)`, `py(8.0)`:
         - Render rows matching the Pass 1/Pass 2 rule (`row_needs_vertical_stack`: horizontal `[swatch + label.truncate(), value]` or stacked `flex_col` with `value` wrapped at `final_inner_width`).
         - `TooltipScrollMode::None`: natural stack (header + rows + divider + Total).
         - `TooltipScrollMode::RowsOnly`: cap panel to `layout.box_size`, pin header and divider + `Total` (`flex_none()`), wrap visible-series rows in `Stateful<Div>` (`id(("stacked-bar-tooltip-rows", cx.entity_id()))`) with `.max_h(px(rows_h)).overflow_y_scroll()`.
         - `TooltipScrollMode::WholePanel`: cap panel to `layout.box_size` and wrap entire inner stack (header + rows + divider + `Total`) in `Stateful<Div>` (`id(("stacked-bar-tooltip-body", cx.entity_id()))`) with `.max_h(px(inner_h)).overflow_y_scroll()`.
    4. **Width-aware X-axis row** (`h(px(config.x_axis_height))`):
       - Left spacer `w(px(config.y_axis_width))` + right `.relative().flex_1().h_full()`.
       - Measures each bucket label via `window.text_system().shape_line(...)` at `text_xs`, calls `compute_x_axis_labels(&centers, &widths, 0.0, plot_width, config.x_label_min_gap)`, renders each `XAxisLabelPlacement` at `.absolute().left(px(p.left_x)).w(px(p.max_width)).truncate()` aligned per `p.alignment` (`Left`/`Center`/`Right`).
    5. **Interactive legend row** (when `config.show_legend && !series.is_empty()`):
       - Wrapping horizontal row of clickable items (`id(("stacked-bar-legend", idx))`, `cursor_pointer()`, `on_click(cx.listener(...))`) displaying colored swatch dot + series label; toggled-off series dim (`opacity(0.42)` + `theme.legend_muted_text`) and exclude that series from bars, Y-axis rescale, and tooltip breakdown.
- `crates/emaki-gpui/src/kit/charts/mod.rs` (shared path — additive lines only)
  - Add `pub mod stacked_bar;` and `pub use stacked_bar::{ChartBucket, ChartSeries, StackedBarChart, StackedBarConfig, StackedBarEvent, StackedBarState};`.
- `crates/emaki-gpui/src/kit/mod.rs` (shared path — additive lines only)
  - Extend `pub use charts::{...}` to include `ChartBucket, ChartSeries, StackedBarChart, StackedBarConfig, StackedBarEvent, StackedBarState`. Preserve all pre-existing lines verbatim.

## Patterns to Imitate
- `crates/emaki-gpui/src/kit/draw_canvas.rs:DrawCanvasPart` — `Entity` view (`Render` + `EventEmitter`), `canvas` prepaint caching `Bounds<Pixels>` via `entity.update(cx, |this, _| this.plot_bounds = Some(bounds))`, `window.paint_quad`.
- `crates/emaki-gpui/src/kit/carousel_strip/view/pan.rs:103-210` — verified in-repo pattern for paint-phase `window.on_mouse_event` registration with explicit `DispatchPhase` filtering (`phase == DispatchPhase::Bubble` for `StackedBarChart`).
- `gpui-pre-0.3.14/src/window.rs:5943–5961` (`Window::on_mouse_event`) — paint-phase per-frame Bubble-phase mouse listener registration.
- `gpui-pre-0.3.14/src/text_system/line_wrapper.rs` (`LineWrapper::wrap_line`, `LineFragment::text`, `IndentAdjustment::NoIndent`) — exact text wrap measurement.

## Pitfalls
- **NEVER call `window.on_mouse_event` in prepaint**: GPUI panics on `debug_assert_paint()` in debug builds. Always register inside the `canvas` paint closure.
- **Window-coordinate offset pitfall inside `bento_card`**: `gpui::deferred(...)` defers paint z-order without resetting the containing block origin to window `(0, 0)`. Never use bare `.absolute().left(px(layout.origin.x)).top(px(layout.origin.y))` inside a nested `.relative()` card without subtracting the container's window origin; prefer `gpui::deferred(gpui::anchored().position(point(px(layout.origin.x), px(layout.origin.y))).child(...))` so rendered tooltip coordinates match `self.tooltip_bounds` pixel-for-pixel.
- **Same-frame bounds ordering pitfall**: compute tooltip layout and update/clear `self.tooltip_bounds` and `self.anchor_bounds` BEFORE building the plot canvas (and read live fields via `entity.read(cx)` inside the canvas paint closure) so the first hovered frame never misses listener registration and bar-to-bar transitions never hit-test stale rects.
- **Zero-repaint mouse moves**: only call `cx.notify()` and `cx.emit(HoverChanged(..))` when `hovered_bucket` actually changes (avoid repainting on every pixel inside the same bar column).
- **Consistent bucket label alignment**: `compute_x_axis_labels` uses `plot_width` from cached `plot_bounds` (fallback to a sensible estimate before first prepaint); once `plot_bounds` is cached on frame 1, labels align pixel-accurately to bar centers.
- **Legend toggle preservation on `set_data`**: if refreshed `series` has the same series labels in the same order, preserve existing `visible_series` booleans so live data refreshes do not reset user legend toggles.
- **File size < 1000 lines**: keep `stacked_bar.rs` concise (~450–650 lines) by extracting tooltip and legend rendering into focused private helper functions inside `crates/emaki-gpui/src/kit/charts/stacked_bar.rs` (do not create undeclared extra files outside `writePaths`).

## Tests (input -> expected; headless in `emaki-gpui`, test names include `stacked_bar`)
- `StackedBarState::new(3)` -> all 3 series visible, `hovered() == None`.
- `toggle_series(1)` -> returns `Some(false)`, `is_series_visible(1) == false`; toggling again -> `Some(true)`; out-of-range `toggle_series(9)` -> `None`.
- `set_hovered(Some(2))` -> returns `true`; repeating `set_hovered(Some(2))` -> returns `false` (no redundant notify); `set_hovered(None)` -> returns `true`.
- `sync_series_count`: growing from 2 to 4 preserves existing flags for `0..2` and defaults `2..4` to `true`; shrinking from 4 to 2 truncates cleanly.
- `sync_bucket_count`: `hovered == Some(4)` with `count = 3` -> clears to `None`; `hovered == Some(1)` with `count = 3` -> stays `Some(1)`.
- `StackedBarConfig::default()` has positive dimensions, valid `bar_gap_ratio` in `(0.0, 0.8)`, `show_legend == true`, `show_gridlines == true`.
- Re-export smoke test: `crate::StackedBarChart`, `crate::DonutGauge`, `crate::QuotaBar`, `crate::BentoTheme`, `crate::bento_card`, `crate::bento_section_header`, `crate::bento_stat_tile`, and `crate::kit::charts::math::nice_y_ticks` are all resolvable with zero naming ambiguity.

## Verification (each exit 0; full logs under evidence dir)
1. `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/charts/stacked_bar.rs crates/emaki-gpui/src/kit/charts/mod.rs` exits 0.
2. `mise x -- cargo check -p emaki-gpui` exits 0.
3. `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` exits 0.
4. `mise x -- cargo nextest run -p emaki-gpui -E 'test(/stacked_bar/) | test(/charts/) | test(/bento/)'` exits 0.
5. `mise x -- cargo test -p emaki-gpui` exits 0.
6. `wc -l crates/emaki-gpui/src/kit/charts/stacked_bar.rs` is `< 1000`.
7. `git diff --stat -- crates/emaki-gpui/src/lib.rs` is empty and `shasum -a 256 Cargo.toml Cargo.lock crates/emaki-gpui/src/kit/bento.rs crates/emaki-gpui/src/kit/charts/donut_gauge.rs crates/emaki-gpui/src/kit/charts/quota_bar.rs` matches your pre-run hashes.

## Done Criteria (Mechanical)
- `StackedBarChart`, `StackedBarState`, `StackedBarConfig`, `StackedBarEvent`, `ChartSeries`, and `ChartBucket` compile cleanly, export via `kit::charts` and `kit::mod` (and crate root `emaki_gpui::*`) with zero collisions, and pass all tests and clippy `-D warnings`.
- Only owned `writePaths` and declared `sharedPaths` changed; progress log contains mode check, intent snapshot, pre/post SHA-256 hashes, and complete command/exit/log evidence.
