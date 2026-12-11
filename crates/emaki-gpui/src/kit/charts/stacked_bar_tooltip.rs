//! Two-pass content-sized floating tooltip measurement, rendering, and pointer
//! listeners for [`super::stacked_bar::StackedBarChart`].

use gpui::prelude::*;
use gpui::{
    Bounds, DispatchPhase, Div, EntityId, Font, FontWeight, Hsla, IndentAdjustment, LineFragment,
    MouseExitEvent, MouseMoveEvent, Pixels, SharedString, TextRun, WeakEntity, Window, div, hsla,
    px,
};

use crate::kit::charts::math::{
    Point2, Rect2, Size2, StackedBarLayout, TooltipContentMetrics, TooltipLayout,
    TooltipOverflowMode, TooltipPointerAction, TooltipScrollMode, compute_tooltip_layout,
    resolve_tooltip_pointer, row_needs_vertical_stack, sanitize_non_negative, tooltip_target_width,
};
use crate::kit::charts::stacked_bar::{
    ChartBucket, ChartSeries, StackedBarChart, StackedBarState, bounds_to_rect2, h_flex, pt2,
    v_flex,
};
use crate::kit::charts::{ChartTheme, ValueFormatter};

pub(super) const TT_FONT_SIZE: f32 = 12.0;
pub(super) const TT_LINE_H: f32 = 16.0;
pub(super) const TT_PAD_X: f32 = 10.0;
pub(super) const TT_PAD_Y: f32 = 8.0;
pub(super) const TT_ROW_GAP: f32 = 4.0;
pub(super) const TT_SWATCH: f32 = 8.0;
pub(super) const TT_SWATCH_GAP: f32 = 6.0;
pub(super) const TT_SWATCH_TOTAL: f32 = TT_SWATCH + TT_SWATCH_GAP;
pub(super) const TT_COL_GAP: f32 = 10.0;
pub(super) const TT_DIVIDER_H: f32 = 1.0;
pub(super) const TT_ANCHOR_GAP: f32 = 8.0;
pub(super) const TT_MIN_LABEL_W: f32 = 24.0;

pub(super) struct TooltipRowModel {
    pub label: SharedString,
    pub color: Hsla,
    pub value_text: SharedString,
    pub stacked: bool,
}

pub(super) struct TooltipRenderModel {
    pub header: SharedString,
    pub rows: Vec<TooltipRowModel>,
    pub total_text: SharedString,
    pub total_stacked: bool,
    pub layout: TooltipLayout,
}

pub(super) struct PreparedTooltip {
    pub model: TooltipRenderModel,
    pub tooltip_bounds: Rect2,
    pub anchor_bounds: Rect2,
}

pub(super) fn measure_text_width(text: &str, font: &Font, window: &Window) -> f32 {
    if text.is_empty() {
        return 0.0;
    }
    let run = TextRun {
        len: text.len(),
        font: font.clone(),
        color: hsla(0.0, 0.0, 1.0, 1.0),
        ..Default::default()
    };
    let shaped = window.text_system().shape_line(
        SharedString::from(text.to_owned()),
        px(TT_FONT_SIZE),
        &[run],
        None,
    );
    f32::from(shaped.width)
}

pub(super) fn measure_wrapped_lines(
    text: &str,
    wrap_width: f32,
    font: &Font,
    window: &Window,
) -> usize {
    if text.is_empty() || !wrap_width.is_finite() || wrap_width <= 0.0 {
        return 1;
    }
    let mut wrapper = window
        .text_system()
        .line_wrapper(font.clone(), px(TT_FONT_SIZE));
    let fragments = [LineFragment::text(text)];
    1 + wrapper
        .wrap_line(&fragments, px(wrap_width), IndentAdjustment::NoIndent)
        .count()
}

#[allow(clippy::too_many_arguments)]
pub(super) fn prepare_tooltip_model(
    series: &[ChartSeries],
    buckets: &[ChartBucket],
    state: &StackedBarState,
    value_formatter: &ValueFormatter,
    tooltip_margin: f32,
    plot_bounds: Option<Bounds<Pixels>>,
    bar_layout: &StackedBarLayout,
    font: &Font,
    window: &Window,
) -> Option<PreparedTooltip> {
    let hovered_idx = state.hovered()?;
    let plot_bounds = plot_bounds?;
    let bucket = buckets.get(hovered_idx)?;
    let col = bar_layout.columns.get(hovered_idx)?;

    let plot_rect = bounds_to_rect2(plot_bounds);
    if col.slot_x + col.slot_width <= 0.0 || col.slot_x >= plot_rect.width {
        return None;
    }

    let top_y = plot_rect.y
        + if col.segments.is_empty() {
            0.0
        } else {
            col.stack_top_y
        };
    let anchor = Rect2 {
        x: plot_rect.x + col.bar_x,
        y: top_y,
        width: col.bar_width.max(1.0),
        height: (plot_rect.bottom() - top_y).max(1.0),
    };

    let measure_w = |s: &str| measure_text_width(s, font, window);
    let header_width = measure_w(bucket.label.as_ref());
    let mut rows = Vec::new();
    let mut row_widths = Vec::new();

    for (i, item) in series.iter().enumerate() {
        if !state.is_series_visible(i) {
            continue;
        }
        let val = sanitize_non_negative(bucket.values.get(i).copied().unwrap_or(0.0));
        if val <= 0.0 {
            continue;
        }
        let value_text = (value_formatter)(val);
        let lw = measure_w(item.label.as_ref());
        let vw = measure_w(value_text.as_ref());
        row_widths.push((lw, vw));
        rows.push(TooltipRowModel {
            label: item.label.clone(),
            color: item.color,
            value_text,
            stacked: false,
        });
    }

    let total_text = (value_formatter)(col.total);
    let (total_lw, total_vw) = (measure_w("Total"), measure_w(total_text.as_ref()));

    let mut metrics = TooltipContentMetrics {
        header_width,
        header_lines: 1,
        row_widths,
        row_lines: vec![1; rows.len()],
        total_row_width: (total_lw, total_vw),
        total_lines: 1,
        line_height: TT_LINE_H,
        padding_x: TT_PAD_X,
        padding_y: TT_PAD_Y,
        row_gap: TT_ROW_GAP,
        swatch_and_gap: TT_SWATCH_TOTAL,
        col_gap: TT_COL_GAP,
        divider_height: TT_DIVIDER_H,
        anchor_gap: TT_ANCHOR_GAP,
    };

    let vp = window.viewport_size();
    let vp_size = Size2 {
        width: f32::from(vp.width),
        height: f32::from(vp.height),
    };
    let target = tooltip_target_width(&metrics, vp_size, tooltip_margin);
    let mut total_stacked = false;

    if target.is_width_constrained {
        let wrap_w = target.final_inner_width;
        let wrap_lines = |s: &str| measure_wrapped_lines(s, wrap_w, font, window);
        metrics.header_lines = wrap_lines(bucket.label.as_ref());
        for (idx, row) in rows.iter_mut().enumerate() {
            let vw = metrics.row_widths.get(idx).map_or(0.0, |&(_, v)| v);
            row.stacked =
                row_needs_vertical_stack(TT_SWATCH_TOTAL, TT_MIN_LABEL_W, TT_COL_GAP, vw, wrap_w);
            if let Some(slot) = metrics.row_lines.get_mut(idx) {
                *slot = if row.stacked {
                    1 + wrap_lines(row.value_text.as_ref())
                } else {
                    1
                };
            }
        }
        total_stacked = row_needs_vertical_stack(0.0, total_lw, TT_COL_GAP, total_vw, wrap_w);
        metrics.total_lines = if total_stacked {
            1 + wrap_lines(total_text.as_ref())
        } else {
            1
        };
    }

    let layout = compute_tooltip_layout(&metrics, anchor, plot_rect, vp_size, tooltip_margin);
    let tooltip_bounds = Rect2 {
        x: layout.origin.x,
        y: layout.origin.y,
        width: layout.box_size.width,
        height: layout.box_size.height,
    };

    Some(PreparedTooltip {
        model: TooltipRenderModel {
            header: bucket.label.clone(),
            rows,
            total_text,
            total_stacked,
            layout,
        },
        tooltip_bounds,
        anchor_bounds: anchor,
    })
}

pub(super) fn register_tooltip_listeners(
    weak: WeakEntity<StackedBarChart>,
    plot_rect: Rect2,
    anchor_rect: Rect2,
    tooltip_rect: Rect2,
    window: &mut Window,
) {
    let move_entity = weak.clone();
    window.on_mouse_event::<MouseMoveEvent>(move |event, phase, _window, cx| {
        if phase != DispatchPhase::Bubble {
            return;
        }
        let _ = move_entity.update(cx, |this, cx| {
            let pos = pt2(event.position.x, event.position.y);
            match resolve_tooltip_pointer(pos, plot_rect, anchor_rect, tooltip_rect) {
                TooltipPointerAction::KeepTooltip => {}
                TooltipPointerAction::TrackPlot => {
                    let local = Point2 {
                        x: pos.x - plot_rect.x,
                        y: pos.y - plot_rect.y,
                    };
                    let next = this.hit_test_local(local, plot_rect.width, plot_rect.height);
                    this.update_hovered(next, cx);
                }
                TooltipPointerAction::Dismiss => this.update_hovered(None, cx),
            }
        });
    });

    window.on_mouse_event::<MouseExitEvent>(move |_event, phase, _window, cx| {
        if phase != DispatchPhase::Bubble {
            return;
        }
        let _ = weak.update(cx, |this, cx| this.update_hovered(None, cx));
    });
}

fn tt_text(color: Hsla, text: SharedString) -> Div {
    div()
        .text_size(px(TT_FONT_SIZE))
        .line_height(px(TT_LINE_H))
        .text_color(color)
        .child(text)
}

fn render_tooltip_pair(left: Div, right: Div, stacked: bool) -> Div {
    if stacked {
        v_flex().w_full().child(left).child(right)
    } else {
        h_flex()
            .items_center()
            .justify_between()
            .gap(px(TT_COL_GAP))
            .w_full()
            .child(left)
            .child(right.flex_none())
    }
}

fn render_tooltip_row(row: TooltipRowModel, theme: ChartTheme) -> Div {
    let swatch = div()
        .flex_none()
        .size(px(TT_SWATCH))
        .rounded_full()
        .bg(row.color);
    let label = tt_text(theme.tooltip_muted_text, row.label)
        .min_w_0()
        .flex_1()
        .truncate();
    let left = h_flex()
        .items_center()
        .gap(px(TT_SWATCH_GAP))
        .min_w_0()
        .flex_1()
        .child(swatch)
        .child(label);
    let right = tt_text(theme.tooltip_text, row.value_text).font_weight(FontWeight::MEDIUM);
    render_tooltip_pair(
        left,
        if row.stacked { right.w_full() } else { right },
        row.stacked,
    )
}

pub(super) fn render_tooltip_panel(
    model: TooltipRenderModel,
    entity_id: EntityId,
    theme: ChartTheme,
) -> Div {
    let layout = model.layout;
    let header = tt_text(theme.tooltip_text, model.header)
        .flex_none()
        .w_full()
        .pb(px(TT_ROW_GAP))
        .font_weight(FontWeight::SEMIBOLD);
    let t_left =
        tt_text(theme.tooltip_text, SharedString::from("Total")).font_weight(FontWeight::SEMIBOLD);
    let t_right = tt_text(theme.tooltip_text, model.total_text).font_weight(FontWeight::SEMIBOLD);
    let t_right = if model.total_stacked {
        t_right.w_full()
    } else {
        t_right
    };
    let divider = div().w_full().h(px(TT_DIVIDER_H)).bg(theme.tooltip_border);
    let footer = v_flex()
        .flex_none()
        .child(divider)
        .child(render_tooltip_pair(t_left, t_right, model.total_stacked));

    let mut panel = v_flex()
        .occlude()
        .bg(theme.tooltip_bg)
        .border_1()
        .border_color(theme.tooltip_border)
        .rounded(px(8.0))
        .px(px(TT_PAD_X))
        .py(px(TT_PAD_Y))
        .w(px(layout.box_size.width));
    if layout.overflow_mode == TooltipOverflowMode::ConstrainedToViewport {
        panel = panel.h(px(layout.box_size.height));
    }

    let scroll_h = layout
        .rows_viewport_height
        .unwrap_or_else(|| (layout.box_size.height - 2.0 * TT_PAD_Y).max(0.0));
    let rows_col = v_flex()
        .gap(px(TT_ROW_GAP))
        .children(model.rows.into_iter().map(|r| render_tooltip_row(r, theme)));

    match layout.scroll_mode {
        TooltipScrollMode::None => panel.child(header).child(rows_col).child(footer),
        TooltipScrollMode::RowsOnly => panel
            .child(header)
            .child(
                rows_col
                    .id(("stacked-bar-tooltip-rows", entity_id))
                    .max_h(px(scroll_h))
                    .overflow_y_scroll(),
            )
            .child(footer),
        TooltipScrollMode::WholePanel => panel.child(
            v_flex()
                .id(("stacked-bar-tooltip-body", entity_id))
                .max_h(px(scroll_h))
                .overflow_y_scroll()
                .child(header)
                .child(rows_col)
                .child(footer),
        ),
    }
}
