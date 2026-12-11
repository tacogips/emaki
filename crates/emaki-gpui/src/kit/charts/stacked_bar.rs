//! Interactive GPUI stacked bar chart view with dynamic Y-axis rescaling,
//! horizontal viewport panning, width-aware X-axis labels, interactive legend
//! toggles, and two-pass content-sized floating tooltips.

use std::sync::Arc;

use gpui::prelude::*;
use gpui::{
    Bounds, ContentMask, Context, Corners, Div, EventEmitter, Font, Hsla, MouseButton,
    MouseDownEvent, MouseMoveEvent, PaintQuad, Pixels, ScrollEvent, SharedString, Window, anchored,
    canvas, deferred, div, fill, point, px, size,
};

use crate::kit::bento::BentoTheme;
use crate::kit::charts::math::{
    LabelAnchorAlignment, Point2, Rect2, Size2, StackedBarLayout, StackedBarLayoutParams,
    compute_stacked_bar_layout, compute_x_axis_labels, hit_test_bar_column,
    sanitize_non_negative_f32,
};
use crate::kit::charts::stacked_bar_pan::{
    ViewportPan, compute_content_width, compute_max_scroll, register_drag_pan_listeners,
    shift_layout_x,
};
use crate::kit::charts::stacked_bar_tooltip::{
    TT_SWATCH, measure_text_width, prepare_tooltip_model, register_tooltip_listeners,
    render_tooltip_panel,
};
use crate::kit::charts::{ChartTheme, ValueFormatter, default_value_formatter};

const FALLBACK_PLOT_W: f32 = 240.0;

/// Metadata and color for one stacked bar series.
#[derive(Debug, Clone, PartialEq)]
pub struct ChartSeries {
    pub label: SharedString,
    pub color: Hsla,
}

/// One bucket column in a [`StackedBarChart`].
#[derive(Debug, Clone, PartialEq)]
pub struct ChartBucket {
    pub label: SharedString,
    pub values: Vec<f64>,
}

/// Events emitted by [`StackedBarChart`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StackedBarEvent {
    LegendToggled {
        series_index: usize,
        visible: bool,
    },
    HoverChanged(Option<usize>),
    /// Emitted when right-click dragging past the left (`-1`) or right (`+1`) scroll edge.
    EdgePan {
        direction: i8,
    },
}

/// Layout and display configuration for [`StackedBarChart`].
#[derive(Debug, Clone, PartialEq)]
pub struct StackedBarConfig {
    pub height: f32,
    pub y_axis_width: f32,
    pub x_axis_height: f32,
    pub target_y_ticks: usize,
    pub bar_gap_ratio: f32,
    pub max_bar_width: Option<f32>,
    pub min_bar_width: f32,
    pub min_slot_width: Option<f32>,
    pub edge_pan_threshold: f32,
    pub bar_corner_radius: f32,
    pub x_label_min_gap: f32,
    pub tooltip_margin: f32,
    pub show_legend: bool,
    pub show_gridlines: bool,
    pub empty_label: SharedString,
}

impl Default for StackedBarConfig {
    fn default() -> Self {
        Self {
            height: 180.0,
            y_axis_width: 48.0,
            x_axis_height: 22.0,
            target_y_ticks: 4,
            bar_gap_ratio: 0.28,
            max_bar_width: Some(44.0),
            min_bar_width: 2.0,
            min_slot_width: None,
            edge_pan_threshold: 80.0,
            bar_corner_radius: 3.0,
            x_label_min_gap: 6.0,
            tooltip_margin: 8.0,
            show_legend: true,
            show_gridlines: true,
            empty_label: SharedString::from("No data"),
        }
    }
}

/// Pure value-level view state for [`StackedBarChart`].
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct StackedBarState {
    visible_series: Vec<bool>,
    hovered_bucket: Option<usize>,
}

impl StackedBarState {
    #[must_use]
    pub fn new(series_count: usize) -> Self {
        Self {
            visible_series: vec![true; series_count],
            hovered_bucket: None,
        }
    }

    #[must_use]
    pub fn is_series_visible(&self, idx: usize) -> bool {
        self.visible_series.get(idx).copied().unwrap_or(true)
    }

    pub fn toggle_series(&mut self, idx: usize) -> Option<bool> {
        let slot = self.visible_series.get_mut(idx)?;
        *slot = !*slot;
        Some(*slot)
    }

    pub fn set_series_visible(&mut self, idx: usize, visible: bool) -> bool {
        let Some(slot) = self.visible_series.get_mut(idx) else {
            return false;
        };
        let changed = *slot != visible;
        *slot = visible;
        changed
    }

    #[must_use]
    pub fn visible_series(&self) -> &[bool] {
        &self.visible_series
    }

    #[must_use]
    pub fn hovered(&self) -> Option<usize> {
        self.hovered_bucket
    }

    pub fn set_hovered(&mut self, bucket: Option<usize>) -> bool {
        let changed = self.hovered_bucket != bucket;
        self.hovered_bucket = bucket;
        changed
    }

    pub fn sync_series_count(&mut self, count: usize) {
        if self.visible_series.len() < count {
            self.visible_series.resize(count, true);
        } else {
            self.visible_series.truncate(count);
        }
    }

    pub fn sync_bucket_count(&mut self, count: usize) {
        if let Some(idx) = self.hovered_bucket
            && idx >= count
        {
            self.hovered_bucket = None;
        }
    }
}

/// Interactive stacked bar chart GPUI view.
pub struct StackedBarChart {
    series: Vec<ChartSeries>,
    buckets: Vec<ChartBucket>,
    state: StackedBarState,
    config: StackedBarConfig,
    theme: ChartTheme,
    value_formatter: ValueFormatter,
    plot_bounds: Option<Bounds<Pixels>>,
    tooltip_bounds: Option<Rect2>,
    anchor_bounds: Option<Rect2>,
    pan: ViewportPan,
}

impl EventEmitter<StackedBarEvent> for StackedBarChart {}

impl StackedBarChart {
    pub fn new(
        series: Vec<ChartSeries>,
        buckets: Vec<ChartBucket>,
        _cx: &mut Context<Self>,
    ) -> Self {
        let state = StackedBarState::new(series.len());
        Self {
            series,
            buckets,
            state,
            config: StackedBarConfig::default(),
            theme: ChartTheme::default(),
            value_formatter: default_value_formatter(),
            plot_bounds: None,
            tooltip_bounds: None,
            anchor_bounds: None,
            pan: ViewportPan::default(),
        }
    }

    #[must_use]
    pub fn with_config(mut self, config: StackedBarConfig) -> Self {
        self.config = config;
        self
    }

    #[must_use]
    pub fn with_theme(mut self, theme: ChartTheme) -> Self {
        self.theme = theme;
        self
    }

    #[must_use]
    pub fn with_bento_theme(mut self, theme: &BentoTheme) -> Self {
        self.theme = ChartTheme::from_bento(theme);
        self
    }

    #[must_use]
    pub fn with_value_formatter(
        mut self,
        formatter: impl Fn(f64) -> SharedString + Send + Sync + 'static,
    ) -> Self {
        self.value_formatter = Arc::new(formatter);
        self
    }

    /// Refreshes series and bucket data, preserving legend visibility toggles only when
    /// refreshed series labels match in order, and clearing stale hover state.
    pub fn set_data(
        &mut self,
        series: Vec<ChartSeries>,
        buckets: Vec<ChartBucket>,
        cx: &mut Context<Self>,
    ) {
        let labels_match = self.series.len() == series.len()
            && self
                .series
                .iter()
                .zip(&series)
                .all(|(old, new)| old.label == new.label);
        if labels_match {
            self.state.sync_series_count(series.len());
        } else {
            let prev_hover = self.state.hovered();
            self.state = StackedBarState::new(series.len());
            self.state.set_hovered(prev_hover);
        }
        self.series = series;
        self.buckets = buckets;
        self.state.sync_bucket_count(self.buckets.len());
        if self.state.hovered().is_none() {
            self.tooltip_bounds = None;
            self.anchor_bounds = None;
        }
        if let Some(bounds) = self.plot_bounds {
            let max_s = self.max_scroll_for_width(f32::from(bounds.size.width));
            self.pan.resolve_scroll(max_s);
        }
        cx.notify();
    }

    pub fn set_theme(&mut self, theme: ChartTheme, cx: &mut Context<Self>) {
        self.theme = theme;
        cx.notify();
    }

    #[must_use]
    pub fn state(&self) -> &StackedBarState {
        &self.state
    }

    pub fn toggle_series(&mut self, idx: usize, cx: &mut Context<Self>) {
        if let Some(visible) = self.state.toggle_series(idx) {
            cx.emit(StackedBarEvent::LegendToggled {
                series_index: idx,
                visible,
            });
            cx.notify();
        }
    }

    /// Pins and scrolls the horizontal viewport to the rightmost/latest edge.
    pub fn scroll_to_latest(&mut self, cx: &mut Context<Self>) {
        let max_s = self.current_max_scroll();
        self.pan.scroll_to_latest(max_s);
        cx.notify();
    }

    /// Unpins and scrolls the horizontal viewport to the leftmost/earliest edge.
    pub fn scroll_to_start(&mut self, cx: &mut Context<Self>) {
        self.pan.scroll_to_start();
        cx.notify();
    }

    /// Returns `true` while a right-click drag pan is active.
    #[must_use]
    pub fn is_panning(&self) -> bool {
        self.pan.is_panning()
    }

    /// Returns the current horizontal scroll offset in pixels.
    #[must_use]
    pub fn scroll_offset_x(&self) -> f32 {
        self.pan.scroll_offset_x
    }

    pub(super) fn update_hovered(&mut self, next: Option<usize>, cx: &mut Context<Self>) {
        if self.state.set_hovered(next) {
            if next.is_none() {
                self.tooltip_bounds = None;
                self.anchor_bounds = None;
            }
            cx.emit(StackedBarEvent::HoverChanged(next));
            cx.notify();
        }
    }

    fn max_scroll_for_width(&self, plot_width: f32) -> f32 {
        compute_max_scroll(self.buckets.len(), plot_width, self.config.min_slot_width)
    }

    fn current_max_scroll(&self) -> f32 {
        let plot_w = self.plot_bounds.map_or(FALLBACK_PLOT_W, |b| {
            let w = f32::from(b.size.width);
            if w > 0.0 { w } else { FALLBACK_PLOT_W }
        });
        self.max_scroll_for_width(plot_w)
    }

    pub(super) fn handle_drag_pan_move(&mut self, current_x: f32, cx: &mut Context<Self>) {
        let max_scroll = self.current_max_scroll();
        let (changed, edge_dir) =
            self.pan
                .drag_move(current_x, max_scroll, self.config.edge_pan_threshold);
        if let Some(direction) = edge_dir {
            cx.emit(StackedBarEvent::EdgePan { direction });
        }
        if changed || edge_dir.is_some() {
            cx.notify();
        }
    }

    pub(super) fn end_drag_pan(&mut self, cx: &mut Context<Self>) {
        if self.pan.end_drag() {
            cx.notify();
        }
    }

    fn compute_local_layout(&self, width: f32, height: f32) -> StackedBarLayout {
        let content_w =
            compute_content_width(self.buckets.len(), width, self.config.min_slot_width);
        let max_scroll = (content_w - width).max(0.0);
        let scroll_x = self.pan.resolved_scroll_readonly(max_scroll);

        let slices: Vec<&[f64]> = self.buckets.iter().map(|b| b.values.as_slice()).collect();
        let rect = Rect2::from_size(Size2 {
            width: content_w,
            height,
        });
        let params = StackedBarLayoutParams {
            target_y_ticks: self.config.target_y_ticks,
            bar_gap_ratio: self.config.bar_gap_ratio,
            max_bar_width: self.config.max_bar_width,
            min_bar_width: self.config.min_bar_width,
        };
        let mut layout =
            compute_stacked_bar_layout(&slices, self.state.visible_series(), rect, params);
        shift_layout_x(&mut layout, scroll_x, width);
        layout
    }

    pub(super) fn hit_test_local(
        &self,
        local_pos: Point2,
        width: f32,
        height: f32,
    ) -> Option<usize> {
        let layout = self.compute_local_layout(width, height);
        hit_test_bar_column(&layout, local_pos)
    }
}

impl Render for StackedBarChart {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let plot_h = (sanitize_non_negative_f32(self.config.height)
            - sanitize_non_negative_f32(self.config.x_axis_height))
        .max(40.0);
        let (plot_w, layout_h) = self.plot_bounds.map_or((FALLBACK_PLOT_W, plot_h), |b| {
            let (w, h) = (f32::from(b.size.width), f32::from(b.size.height));
            (
                if w > 0.0 { w } else { FALLBACK_PLOT_W },
                if h > 0.0 { h } else { plot_h },
            )
        });

        let max_scroll = self.max_scroll_for_width(plot_w);
        self.pan.resolve_scroll(max_scroll);

        let bar_layout = self.compute_local_layout(plot_w, layout_h);
        let font = window.text_style().font();

        // Update/clear tooltip bounds BEFORE building the plot canvas so the first hovered
        // frame and bar-to-bar transitions always paint with current-frame rects.
        let tooltip_model = if self.is_panning() {
            None
        } else {
            prepare_tooltip_model(
                &self.series,
                &self.buckets,
                &self.state,
                &self.value_formatter,
                self.config.tooltip_margin,
                self.plot_bounds,
                &bar_layout,
                &font,
                window,
            )
        };
        let tooltip_model = match tooltip_model {
            Some(prepared) => {
                self.tooltip_bounds = Some(prepared.tooltip_bounds);
                self.anchor_bounds = Some(prepared.anchor_bounds);
                Some(prepared.model)
            }
            None => {
                self.tooltip_bounds = None;
                self.anchor_bounds = None;
                None
            }
        };

        let entity_id = cx.entity_id();
        let prepaint_entity = cx.entity().clone();
        let paint_entity = cx.entity().clone();
        let weak_entity = cx.entity().downgrade();

        let plot_canvas = canvas(
            move |bounds, _window, cx| {
                prepaint_entity.update(cx, |this, _| {
                    this.plot_bounds = Some(bounds);
                    let max_s = this.max_scroll_for_width(f32::from(bounds.size.width));
                    this.pan.resolve_scroll(max_s);
                });
                bounds
            },
            move |bounds, _, window, cx| {
                let (hovered, t_bounds, a_bounds, is_panning) = {
                    let chart = paint_entity.read(cx);
                    let layout = chart.compute_local_layout(
                        f32::from(bounds.size.width),
                        f32::from(bounds.size.height),
                    );
                    paint_plot(chart, bounds, &layout, window);
                    (
                        chart.state.hovered(),
                        chart.tooltip_bounds,
                        chart.anchor_bounds,
                        chart.is_panning(),
                    )
                };
                // Register per-frame Bubble-phase pointer listeners in the PAINT phase only.
                if is_panning {
                    register_drag_pan_listeners(weak_entity.clone(), window);
                } else if hovered.is_some()
                    && let (Some(t_rect), Some(a_rect)) = (t_bounds, a_bounds)
                {
                    let plot_rect = bounds_to_rect2(bounds);
                    register_tooltip_listeners(
                        weak_entity.clone(),
                        plot_rect,
                        a_rect,
                        t_rect,
                        window,
                    );
                }
            },
        )
        .absolute()
        .inset_0()
        .size_full();

        let y_axis_w = sanitize_non_negative_f32(self.config.y_axis_width);
        let y_axis = v_flex()
            .w(px(y_axis_w))
            .h_full()
            .pr(px(6.0))
            .justify_between()
            .items_end()
            .children(bar_layout.scale.ticks.iter().rev().map(|&tick| {
                div()
                    .text_xs()
                    .line_height(px(12.0))
                    .text_color(self.theme.axis_text)
                    .child((self.value_formatter)(tick))
            }));

        let mut plot_box = div()
            .id(("stacked-bar-plot", entity_id))
            .relative()
            .flex_1()
            .h_full()
            .on_mouse_down(
                MouseButton::Right,
                cx.listener(|this, event: &MouseDownEvent, _window, cx| {
                    this.pan.start_drag(f32::from(event.position.x));
                    this.update_hovered(None, cx);
                    cx.stop_propagation();
                    cx.notify();
                }),
            )
            .on_mouse_move(cx.listener(|this, event: &MouseMoveEvent, _window, cx| {
                if this.is_panning() || this.state.hovered().is_some() {
                    return;
                }
                let Some(b) = this.plot_bounds else { return };
                let local = pt2(event.position.x - b.origin.x, event.position.y - b.origin.y);
                let hit =
                    this.hit_test_local(local, f32::from(b.size.width), f32::from(b.size.height));
                this.update_hovered(hit, cx);
            }))
            .on_scroll(cx.listener(|this, event: &ScrollEvent, _window, cx| {
                if this.is_panning() {
                    return;
                }
                let max_scroll = this.current_max_scroll();
                if max_scroll <= 0.0 {
                    return;
                }
                let delta = event.delta.pixel_delta(px(40.0));
                let raw_dx = f32::from(delta.x);
                let dx = if raw_dx.abs() > f32::EPSILON {
                    raw_dx
                } else if event.modifiers.shift {
                    f32::from(delta.y)
                } else {
                    0.0
                };
                if dx.abs() <= f32::EPSILON {
                    return;
                }
                if this.pan.wheel_scroll(dx, max_scroll) {
                    this.update_hovered(None, cx);
                    cx.stop_propagation();
                    cx.notify();
                }
            }))
            .child(plot_canvas);

        if self.buckets.is_empty() {
            let empty = h_flex()
                .absolute()
                .inset_0()
                .items_center()
                .justify_center();
            plot_box = plot_box.child(
                empty
                    .text_xs()
                    .text_color(self.theme.axis_text)
                    .child(self.config.empty_label.clone()),
            );
        }

        let plot_row = h_flex()
            .h(px(plot_h))
            .w_full()
            .child(y_axis)
            .child(plot_box);
        let x_axis_row = render_x_axis_row(self, &bar_layout, plot_w, y_axis_w, &font, window);

        let mut root = v_flex().w_full().child(plot_row).child(x_axis_row);
        if self.config.show_legend && !self.series.is_empty() {
            root = root.child(render_legend_row(self, cx));
        }
        if let Some(model) = tooltip_model {
            let origin = point(px(model.layout.origin.x), px(model.layout.origin.y));
            let panel = render_tooltip_panel(model, entity_id, self.theme).on_mouse_down(
                MouseButton::Right,
                cx.listener(|this, event: &MouseDownEvent, _window, cx| {
                    this.pan.start_drag(f32::from(event.position.x));
                    this.update_hovered(None, cx);
                    cx.stop_propagation();
                    cx.notify();
                }),
            );
            root = root.child(deferred(anchored().position(origin).child(panel)));
        }
        root
    }
}

pub(super) fn h_flex() -> Div {
    div().flex().flex_row()
}

pub(super) fn v_flex() -> Div {
    div().flex().flex_col()
}

pub(super) fn pt2(x: Pixels, y: Pixels) -> Point2 {
    Point2 {
        x: f32::from(x),
        y: f32::from(y),
    }
}

pub(super) fn bounds_to_rect2(b: Bounds<Pixels>) -> Rect2 {
    Rect2 {
        x: f32::from(b.origin.x),
        y: f32::from(b.origin.y),
        width: f32::from(b.size.width),
        height: f32::from(b.size.height),
    }
}

fn quad_at(x: Pixels, y: Pixels, w: Pixels, h: Pixels, color: Hsla) -> PaintQuad {
    fill(Bounds::new(point(x, y), size(w, h)), color)
}

fn paint_plot(
    chart: &StackedBarChart,
    bounds: Bounds<Pixels>,
    layout: &StackedBarLayout,
    window: &mut Window,
) {
    let (o, sz, theme) = (bounds.origin, bounds.size, chart.theme);
    let plot_w = f32::from(sz.width);
    let corner_radius = sanitize_non_negative_f32(chart.config.bar_corner_radius);

    window.with_content_mask(Some(ContentMask { bounds }), |window| {
        if chart.config.show_gridlines {
            let max_y = (bounds.bottom() - px(1.0)).max(o.y);
            for grid in &layout.gridlines {
                let y = (o.y + px(grid.y)).max(o.y).min(max_y);
                window.paint_quad(quad_at(o.x, y, sz.width, px(1.0), theme.gridline));
            }
        }
        if let Some(h_idx) = chart.state.hovered()
            && let Some(col) = layout.columns.get(h_idx)
            && col.slot_x + col.slot_width > 0.0
            && col.slot_x < plot_w
        {
            window.paint_quad(quad_at(
                o.x + px(col.slot_x),
                o.y,
                px(col.slot_width),
                sz.height,
                theme.hover_column_bg,
            ));
        }
        for col in &layout.columns {
            if col.slot_x + col.slot_width <= 0.0 || col.slot_x >= plot_w {
                continue;
            }
            for seg in &col.segments {
                if seg.rect.width <= 0.0 || seg.rect.height <= 0.0 {
                    continue;
                }
                let color = chart
                    .series
                    .get(seg.series_index)
                    .map_or(theme.value_text, |s| s.color);
                let mut quad = quad_at(
                    o.x + px(seg.rect.x),
                    o.y + px(seg.rect.y),
                    px(seg.rect.width),
                    px(seg.rect.height),
                    color,
                );
                if seg.is_topmost && corner_radius > 0.0 {
                    let r = px(corner_radius.min(seg.rect.width * 0.5).min(seg.rect.height));
                    quad.corner_radii = Corners {
                        top_left: r,
                        top_right: r,
                        ..Corners::default()
                    };
                }
                window.paint_quad(quad);
            }
        }
    });
}

fn render_x_axis_row(
    chart: &StackedBarChart,
    bar_layout: &StackedBarLayout,
    plot_width: f32,
    y_axis_width: f32,
    font: &Font,
    window: &Window,
) -> Div {
    let mut visible_indices = Vec::new();
    let mut centers = Vec::new();
    let mut widths = Vec::new();

    for col in &bar_layout.columns {
        let center_x = col.slot_x + col.slot_width * 0.5;
        if center_x < 0.0 || center_x > plot_width {
            continue;
        }
        let Some(bucket) = chart.buckets.get(col.bucket_index) else {
            continue;
        };
        visible_indices.push(col.bucket_index);
        centers.push(center_x);
        widths.push(measure_text_width(bucket.label.as_ref(), font, window));
    }

    let placements = compute_x_axis_labels(
        &centers,
        &widths,
        0.0,
        plot_width,
        chart.config.x_label_min_gap,
    );
    let strip = div()
        .relative()
        .flex_1()
        .h_full()
        .overflow_hidden()
        .children(placements.into_iter().filter_map(|p| {
            let bucket_idx = *visible_indices.get(p.bucket_index)?;
            let bucket = chart.buckets.get(bucket_idx)?;
            let label = div()
                .absolute()
                .top(px(4.0))
                .left(px(p.left_x))
                .w(px(p.max_width))
                .text_xs()
                .text_color(chart.theme.axis_text)
                .truncate();
            let aligned = match p.alignment {
                LabelAnchorAlignment::Left => label.text_left(),
                LabelAnchorAlignment::Center => label.text_center(),
                LabelAnchorAlignment::Right => label.text_right(),
            };
            Some(aligned.child(bucket.label.clone()))
        }));
    let x_h = sanitize_non_negative_f32(chart.config.x_axis_height);
    h_flex()
        .h(px(x_h))
        .w_full()
        .child(div().w(px(y_axis_width)).h_full())
        .child(strip)
}

fn render_legend_row(chart: &StackedBarChart, cx: &mut Context<StackedBarChart>) -> Div {
    h_flex()
        .flex_wrap()
        .items_center()
        .gap_x(px(12.0))
        .gap_y(px(4.0))
        .pt(px(6.0))
        .children(chart.series.iter().enumerate().map(|(idx, item)| {
            let visible = chart.state.is_series_visible(idx);
            let color = if visible {
                chart.theme.legend_text
            } else {
                chart.theme.legend_muted_text
            };
            let btn = h_flex()
                .id(("stacked-bar-legend", idx))
                .items_center()
                .gap(px(5.0))
                .cursor_pointer()
                .on_click(cx.listener(move |this, _, _, cx| this.toggle_series(idx, cx)))
                .child(div().size(px(TT_SWATCH)).rounded_full().bg(item.color))
                .child(div().text_xs().text_color(color).child(item.label.clone()));
            if visible { btn } else { btn.opacity(0.42) }
        }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stacked_bar_state_new_and_toggle_series() {
        let mut s = StackedBarState::new(3);
        assert_eq!(
            (s.visible_series(), s.hovered()),
            (&[true, true, true][..], None)
        );
        assert!(s.is_series_visible(0) && s.is_series_visible(1) && s.is_series_visible(2));
        assert_eq!(s.toggle_series(1), Some(false));
        assert!(!s.is_series_visible(1));
        assert_eq!(s.toggle_series(1), Some(true));
        assert!(s.is_series_visible(1));
        assert_eq!(s.toggle_series(9), None);
        assert!(s.set_series_visible(2, false) && !s.set_series_visible(2, false));
        assert!(!s.is_series_visible(2) && !s.set_series_visible(99, false));
    }

    #[test]
    fn stacked_bar_state_hover_dedup_and_clear() {
        let mut s = StackedBarState::new(2);
        assert!(s.set_hovered(Some(2)) && s.hovered() == Some(2));
        assert!(!s.set_hovered(Some(2)));
        assert!(s.set_hovered(None) && s.hovered().is_none() && !s.set_hovered(None));
    }

    #[test]
    fn stacked_bar_state_sync_series_and_bucket_counts() {
        let mut s = StackedBarState::new(2);
        assert_eq!(s.toggle_series(0), Some(false));
        s.sync_series_count(4);
        assert_eq!(s.visible_series(), &[false, true, true, true]);
        s.sync_series_count(2);
        assert_eq!(s.visible_series(), &[false, true]);
        s.set_hovered(Some(4));
        s.sync_bucket_count(3);
        assert_eq!(s.hovered(), None);
        s.set_hovered(Some(1));
        s.sync_bucket_count(3);
        assert_eq!(s.hovered(), Some(1));
    }

    #[test]
    fn stacked_bar_config_defaults_are_valid() {
        let c = StackedBarConfig::default();
        assert!(c.height > 0.0 && c.y_axis_width > 0.0 && c.x_axis_height > 0.0);
        assert!(c.bar_gap_ratio > 0.0 && c.bar_gap_ratio < 0.8 && c.min_bar_width > 0.0);
        assert_eq!(c.min_slot_width, None);
        assert_eq!(c.edge_pan_threshold, 80.0);
        assert!(c.show_legend && c.show_gridlines && c.empty_label.as_ref() == "No data");
    }

    #[test]
    fn stacked_bar_reexport_smoke() {
        let _ = (
            std::any::type_name::<crate::StackedBarChart>(),
            std::any::type_name::<crate::DonutGauge>(),
            std::any::type_name::<crate::QuotaBar>(),
        );
        let theme = crate::BentoTheme::dark();
        let _ = (
            crate::bento_card(&theme),
            crate::bento_section_header("Usage", None, &theme),
            crate::bento_stat_tile("Total", "42", None, &theme),
        );
        assert!(crate::kit::charts::math::nice_y_ticks(100.0, 4).max >= 100.0);
    }
}
