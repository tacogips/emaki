//! Content-sized two-pass tooltip layout, floating placement, bounded scroll
//! fallback, and pointer routing.

use super::{Point2, Rect2, Size2, sanitize_non_negative_f32};

/// Tiered overflow classification for a floating chart tooltip.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TooltipOverflowMode {
    FitsInPlot,
    FitsInViewport,
    ConstrainedToViewport,
}

/// Scroll strategy when a tooltip's post-wrap height exceeds available viewport height.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TooltipScrollMode {
    None,
    RowsOnly,
    WholePanel,
}

/// Pointer routing action while a chart tooltip is open.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TooltipPointerAction {
    KeepTooltip,
    TrackPlot,
    Dismiss,
}

/// Measured text and spacing metrics fed into two-pass tooltip sizing.
#[derive(Debug, Clone, PartialEq)]
pub struct TooltipContentMetrics {
    pub header_width: f32,
    pub header_lines: usize,
    pub row_widths: Vec<(f32, f32)>,
    pub row_lines: Vec<usize>,
    pub total_row_width: (f32, f32),
    pub total_lines: usize,
    pub line_height: f32,
    pub padding_x: f32,
    pub padding_y: f32,
    pub row_gap: f32,
    pub swatch_and_gap: f32,
    pub col_gap: f32,
    pub divider_height: f32,
    pub anchor_gap: f32,
}

/// Pass-1 width resolution output used to wrap text at exact final inner width.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TooltipTargetWidth {
    pub natural_width: f32,
    pub final_box_width: f32,
    pub final_inner_width: f32,
    pub is_width_constrained: bool,
}

/// Complete placement, sizing, overflow, and scroll layout for a tooltip.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TooltipLayout {
    pub origin: Point2,
    pub box_size: Size2,
    pub content_size: Size2,
    pub overflow_mode: TooltipOverflowMode,
    pub scroll_mode: TooltipScrollMode,
    pub scroll_rows: bool,
    pub rows_viewport_height: Option<f32>,
}

/// Pass-1 width calculation: determines unwrapped natural width and final box/inner width.
#[must_use]
pub fn tooltip_target_width(
    metrics: &TooltipContentMetrics,
    viewport_size: Size2,
    margin: f32,
) -> TooltipTargetWidth {
    let padding_x = sanitize_non_negative_f32(metrics.padding_x);
    let swatch_and_gap = sanitize_non_negative_f32(metrics.swatch_and_gap);
    let col_gap = sanitize_non_negative_f32(metrics.col_gap);
    let safe_margin = sanitize_non_negative_f32(margin);

    let header_w = sanitize_non_negative_f32(metrics.header_width);
    let max_row_w = metrics
        .row_widths
        .iter()
        .map(|&(label_w, value_w)| {
            swatch_and_gap
                + sanitize_non_negative_f32(label_w)
                + col_gap
                + sanitize_non_negative_f32(value_w)
        })
        .fold(0.0_f32, f32::max);
    let total_w = sanitize_non_negative_f32(metrics.total_row_width.0)
        + col_gap
        + sanitize_non_negative_f32(metrics.total_row_width.1);

    let natural_width = header_w.max(max_row_w).max(total_w) + 2.0 * padding_x;
    let avail_w = (sanitize_non_negative_f32(viewport_size.width) - 2.0 * safe_margin).max(0.0);
    let final_box_width = natural_width.min(avail_w);
    let final_inner_width = (final_box_width - 2.0 * padding_x).max(1.0);
    let is_width_constrained = natural_width > final_box_width;

    TooltipTargetWidth {
        natural_width,
        final_box_width,
        final_inner_width,
        is_width_constrained,
    }
}

/// Shared predicate between Pass-2 measurement and GPUI rendering: returns `true`
/// when a tooltip row cannot fit `[swatch + min_label + col_gap + value]` on one line
/// and must stack vertically.
#[must_use]
pub fn row_needs_vertical_stack(
    swatch_and_gap: f32,
    min_label_width: f32,
    col_gap: f32,
    value_width: f32,
    final_inner_width: f32,
) -> bool {
    let required = sanitize_non_negative_f32(swatch_and_gap)
        + sanitize_non_negative_f32(min_label_width)
        + sanitize_non_negative_f32(col_gap)
        + sanitize_non_negative_f32(value_width);
    required > sanitize_non_negative_f32(final_inner_width)
}

/// Estimates wrapped line count for non-shaped callers and unit tests.
#[must_use]
pub fn estimate_wrapped_lines(text_width: f32, wrap_width: f32) -> usize {
    if !text_width.is_finite() || text_width <= 0.0 || !wrap_width.is_finite() || wrap_width <= 0.0
    {
        return 1;
    }
    let lines = (text_width / wrap_width).ceil();
    if !lines.is_finite() || lines <= 1.0 {
        1
    } else {
        lines as usize
    }
}

fn sanitize_coord(v: f32) -> f32 {
    if v.is_finite() { v } else { 0.0 }
}

/// Places a floating tooltip relative to `anchor` within `bounds`, preferring right
/// placement, flipping left on overflow, and clamping inside `bounds` inset by `margin`.
///
/// Aligned with the discrete specification in `proofs/Emaki/Charts.lean:placeTooltip`.
#[must_use]
pub fn place_floating_tooltip(
    anchor: Rect2,
    tooltip_size: Size2,
    bounds: Rect2,
    margin: f32,
    gap: f32,
) -> Point2 {
    let safe_margin = sanitize_non_negative_f32(margin);
    let safe_gap = sanitize_non_negative_f32(gap);
    let tw = sanitize_non_negative_f32(tooltip_size.width);
    let th = sanitize_non_negative_f32(tooltip_size.height);

    let ax = sanitize_coord(anchor.x);
    let ay = sanitize_coord(anchor.y);
    let aw = sanitize_non_negative_f32(anchor.width);

    let bx = sanitize_coord(bounds.x);
    let by = sanitize_coord(bounds.y);
    let bw = sanitize_non_negative_f32(bounds.width);
    let bh = sanitize_non_negative_f32(bounds.height);

    let right_x = ax + aw + safe_gap;
    let raw_x = if right_x + tw > bx + bw - safe_margin {
        ax - safe_gap - tw
    } else {
        right_x
    };

    let min_x = bx + safe_margin;
    let max_x = (bx + bw - safe_margin - tw).max(min_x);
    let min_y = by + safe_margin;
    let max_y = (by + bh - safe_margin - th).max(min_y);

    Point2 {
        x: raw_x.clamp(min_x, max_x),
        y: ay.clamp(min_y, max_y),
    }
}

/// Computes Pass-2 post-wrap heights, overflow tier, scroll mode, and clamped origin.
#[must_use]
pub fn compute_tooltip_layout(
    metrics: &TooltipContentMetrics,
    anchor_in_viewport: Rect2,
    plot_in_viewport: Rect2,
    viewport_size: Size2,
    margin: f32,
) -> TooltipLayout {
    let safe_margin = sanitize_non_negative_f32(margin);
    let line_height = sanitize_non_negative_f32(metrics.line_height);
    let padding_y = sanitize_non_negative_f32(metrics.padding_y);
    let row_gap = sanitize_non_negative_f32(metrics.row_gap);
    let divider_height = sanitize_non_negative_f32(metrics.divider_height);
    let anchor_gap = sanitize_non_negative_f32(metrics.anchor_gap);

    let width_info = tooltip_target_width(metrics, viewport_size, safe_margin);
    let natural_width = width_info.natural_width;

    // Pass 2: compute post-wrap block heights before deciding overflow tier or scroll mode.
    let header_block_h = metrics.header_lines.max(1) as f32 * line_height + row_gap;
    let rows_count = metrics.row_widths.len();
    let rows_block_h = if rows_count == 0 {
        0.0
    } else {
        let total_row_lines: usize = (0..rows_count)
            .map(|i| metrics.row_lines.get(i).copied().unwrap_or(1).max(1))
            .sum();
        total_row_lines as f32 * line_height + rows_count.saturating_sub(1) as f32 * row_gap
    };
    let footer_block_h = divider_height + metrics.total_lines.max(1) as f32 * line_height;
    let measured_height = 2.0 * padding_y + header_block_h + rows_block_h + footer_block_h;

    let content_size = Size2 {
        width: natural_width,
        height: measured_height,
    };

    let vp_w = sanitize_non_negative_f32(viewport_size.width);
    let vp_h = sanitize_non_negative_f32(viewport_size.height);
    let avail_w = (vp_w - 2.0 * safe_margin).max(0.0);
    let avail_h = (vp_h - 2.0 * safe_margin).max(0.0);
    let plot_inner_w =
        (sanitize_non_negative_f32(plot_in_viewport.width) - 2.0 * safe_margin).max(0.0);
    let plot_inner_h =
        (sanitize_non_negative_f32(plot_in_viewport.height) - 2.0 * safe_margin).max(0.0);

    let viewport_bounds = Rect2::from_size(Size2 {
        width: vp_w,
        height: vp_h,
    });

    if natural_width <= plot_inner_w && measured_height <= plot_inner_h {
        let origin = place_floating_tooltip(
            anchor_in_viewport,
            content_size,
            plot_in_viewport,
            safe_margin,
            anchor_gap,
        );
        return TooltipLayout {
            origin,
            box_size: content_size,
            content_size,
            overflow_mode: TooltipOverflowMode::FitsInPlot,
            scroll_mode: TooltipScrollMode::None,
            scroll_rows: false,
            rows_viewport_height: None,
        };
    }

    if natural_width <= avail_w && measured_height <= avail_h {
        let origin = place_floating_tooltip(
            anchor_in_viewport,
            content_size,
            viewport_bounds,
            safe_margin,
            anchor_gap,
        );
        return TooltipLayout {
            origin,
            box_size: content_size,
            content_size,
            overflow_mode: TooltipOverflowMode::FitsInViewport,
            scroll_mode: TooltipScrollMode::None,
            scroll_rows: false,
            rows_viewport_height: None,
        };
    }

    let box_size = Size2 {
        width: width_info.final_box_width,
        height: measured_height.min(avail_h),
    };
    let origin = place_floating_tooltip(
        anchor_in_viewport,
        box_size,
        viewport_bounds,
        safe_margin,
        anchor_gap,
    );

    let inner_avail_h = (box_size.height - 2.0 * padding_y).max(0.0);
    let pinned_h = header_block_h + footer_block_h;
    let min_rows_h = if rows_count == 0 { 0.0 } else { line_height };

    let (scroll_mode, rows_viewport_height) = if measured_height <= avail_h {
        (TooltipScrollMode::None, None)
    } else if pinned_h + min_rows_h <= inner_avail_h {
        (TooltipScrollMode::RowsOnly, Some(inner_avail_h - pinned_h))
    } else {
        (TooltipScrollMode::WholePanel, Some(inner_avail_h))
    };

    TooltipLayout {
        origin,
        box_size,
        content_size,
        overflow_mode: TooltipOverflowMode::ConstrainedToViewport,
        scroll_mode,
        scroll_rows: scroll_mode != TooltipScrollMode::None,
        rows_viewport_height,
    }
}

fn rect_is_valid(r: Rect2) -> bool {
    r.x.is_finite()
        && r.y.is_finite()
        && r.width.is_finite()
        && r.height.is_finite()
        && r.width > 0.0
        && r.height > 0.0
}

/// Builds the tight axis-aligned corridor spanning the gap between facing edges of
/// `anchor` and `tooltip` (right, left, below, or above). Returns [`Rect2::zero()`]
/// if they touch, overlap, or have invalid bounds.
#[must_use]
pub fn tooltip_bridge_corridor(anchor: Rect2, tooltip: Rect2) -> Rect2 {
    if !rect_is_valid(anchor) || !rect_is_valid(tooltip) {
        return Rect2::zero();
    }

    if tooltip.left() > anchor.right() {
        let top = anchor.top().min(tooltip.top());
        let bottom = anchor.bottom().max(tooltip.bottom());
        return Rect2 {
            x: anchor.right(),
            y: top,
            width: tooltip.left() - anchor.right(),
            height: bottom - top,
        };
    }

    if anchor.left() > tooltip.right() {
        let top = anchor.top().min(tooltip.top());
        let bottom = anchor.bottom().max(tooltip.bottom());
        return Rect2 {
            x: tooltip.right(),
            y: top,
            width: anchor.left() - tooltip.right(),
            height: bottom - top,
        };
    }

    if tooltip.top() > anchor.bottom() {
        let left = anchor.left().min(tooltip.left());
        let right = anchor.right().max(tooltip.right());
        return Rect2 {
            x: left,
            y: anchor.bottom(),
            width: right - left,
            height: tooltip.top() - anchor.bottom(),
        };
    }

    if anchor.top() > tooltip.bottom() {
        let left = anchor.left().min(tooltip.left());
        let right = anchor.right().max(tooltip.right());
        return Rect2 {
            x: left,
            y: tooltip.bottom(),
            width: right - left,
            height: anchor.top() - tooltip.bottom(),
        };
    }

    Rect2::zero()
}

/// Resolves pointer movement while a tooltip is open:
/// non-finite -> `Dismiss`, inside tooltip -> `KeepTooltip`, inside bridge corridor ->
/// `KeepTooltip`, inside plot -> `TrackPlot`, else -> `Dismiss`.
#[must_use]
pub fn resolve_tooltip_pointer(
    pos: Point2,
    plot_bounds: Rect2,
    anchor_bounds: Rect2,
    tooltip_bounds: Rect2,
) -> TooltipPointerAction {
    if !pos.x.is_finite() || !pos.y.is_finite() {
        return TooltipPointerAction::Dismiss;
    }
    if tooltip_bounds.contains(pos) {
        return TooltipPointerAction::KeepTooltip;
    }
    if tooltip_bridge_corridor(anchor_bounds, tooltip_bounds).contains(pos) {
        return TooltipPointerAction::KeepTooltip;
    }
    if plot_bounds.contains(pos) {
        return TooltipPointerAction::TrackPlot;
    }
    TooltipPointerAction::Dismiss
}

#[cfg(test)]
mod tests {
    use super::*;

    fn base_metrics(rows: usize) -> TooltipContentMetrics {
        TooltipContentMetrics {
            header_width: 60.0,
            header_lines: 1,
            row_widths: vec![(40.0, 30.0); rows],
            row_lines: vec![1; rows],
            total_row_width: (32.0, 36.0),
            total_lines: 1,
            line_height: 14.0,
            padding_x: 10.0,
            padding_y: 8.0,
            row_gap: 4.0,
            swatch_and_gap: 12.0,
            col_gap: 8.0,
            divider_height: 1.0,
            anchor_gap: 8.0,
        }
    }

    #[test]
    fn charts_place_floating_tooltip_right_flip_and_clamp() {
        let bounds = Rect2 {
            x: 0.0,
            y: 0.0,
            width: 300.0,
            height: 200.0,
        };
        let size = Size2 {
            width: 80.0,
            height: 60.0,
        };

        // Prefers right of anchor
        let left_anchor = Rect2 {
            x: 40.0,
            y: 50.0,
            width: 20.0,
            height: 40.0,
        };
        let p_right = place_floating_tooltip(left_anchor, size, bounds, 8.0, 6.0);
        assert_eq!(p_right, Point2 { x: 66.0, y: 50.0 });

        // Flips left near right edge
        let right_anchor = Rect2 {
            x: 240.0,
            y: 50.0,
            width: 20.0,
            height: 40.0,
        };
        let p_left = place_floating_tooltip(right_anchor, size, bounds, 8.0, 6.0);
        assert_eq!(p_left, Point2 { x: 154.0, y: 50.0 });

        // Clamps top and bottom
        let low_anchor = Rect2 {
            x: 40.0,
            y: 180.0,
            width: 20.0,
            height: 10.0,
        };
        let p_low = place_floating_tooltip(low_anchor, size, bounds, 8.0, 6.0);
        assert_eq!(p_low.y, 132.0);
    }

    #[test]
    fn charts_tooltip_layout_fits_in_plot_and_fits_in_viewport() {
        // Tier 1: FitsInPlot
        let metrics = base_metrics(2);
        let plot = Rect2 {
            x: 20.0,
            y: 20.0,
            width: 300.0,
            height: 200.0,
        };
        let anchor = Rect2 {
            x: 60.0,
            y: 40.0,
            width: 24.0,
            height: 100.0,
        };
        let t1 = compute_tooltip_layout(
            &metrics,
            anchor,
            plot,
            Size2 {
                width: 480.0,
                height: 360.0,
            },
            8.0,
        );
        assert_eq!(t1.overflow_mode, TooltipOverflowMode::FitsInPlot);
        assert_eq!(t1.scroll_mode, TooltipScrollMode::None);
        assert!(!t1.scroll_rows);
        assert_eq!(t1.rows_viewport_height, None);

        // Tier 2: FitsInViewport regression (120x158 plot, 8px margin, ~180x210 tooltip in 480x360 viewport)
        let mut big = base_metrics(9);
        big.header_width = 160.0; // natural_width = 180
        let compact_plot = Rect2 {
            x: 10.0,
            y: 10.0,
            width: 120.0,
            height: 158.0,
        };
        let compact_anchor = Rect2 {
            x: 80.0,
            y: 30.0,
            width: 20.0,
            height: 100.0,
        };
        let t2 = compute_tooltip_layout(
            &big,
            compact_anchor,
            compact_plot,
            Size2 {
                width: 480.0,
                height: 360.0,
            },
            8.0,
        );
        assert_eq!(t2.overflow_mode, TooltipOverflowMode::FitsInViewport);
        assert_eq!(t2.scroll_mode, TooltipScrollMode::None);
        assert!(t2.origin.x >= 8.0 && t2.origin.x + t2.box_size.width <= 472.0);
        assert!(t2.origin.y >= 8.0 && t2.origin.y + t2.box_size.height <= 352.0);
    }

    #[test]
    fn charts_tooltip_layout_width_induced_wrapping_rows_only_regression() {
        let mut metrics = base_metrics(5);
        metrics.row_widths[2] = (40.0, 96.0); // forces natural_width > 104
        metrics.row_lines = vec![1, 1, 3, 1, 1]; // +28 px => measured_height = 163 > 142

        let viewport = Size2 {
            width: 120.0,
            height: 158.0,
        };
        let plot = Rect2::from_size(viewport);
        let anchor = Rect2 {
            x: 20.0,
            y: 20.0,
            width: 16.0,
            height: 80.0,
        };

        let layout = compute_tooltip_layout(&metrics, anchor, plot, viewport, 8.0);
        assert_eq!(layout.content_size.height, 163.0);
        assert_eq!(
            layout.overflow_mode,
            TooltipOverflowMode::ConstrainedToViewport
        );
        assert_eq!(layout.scroll_mode, TooltipScrollMode::RowsOnly);
        assert!(layout.scroll_rows);
        assert_eq!(
            layout.box_size,
            Size2 {
                width: 104.0,
                height: 142.0
            }
        );
        assert_eq!(layout.rows_viewport_height, Some(93.0));
    }

    #[test]
    fn charts_tooltip_layout_pinned_overflow_whole_panel_regression() {
        let mut metrics = base_metrics(2);
        metrics.header_width = 120.0; // forces width >= 104
        metrics.total_lines = 8; // footer = 1 + 8 * 14 = 113; header = 18; pinned = 131 > 126

        let viewport = Size2 {
            width: 120.0,
            height: 158.0,
        };
        let plot = Rect2::from_size(viewport);
        let anchor = Rect2 {
            x: 20.0,
            y: 20.0,
            width: 16.0,
            height: 80.0,
        };

        let layout = compute_tooltip_layout(&metrics, anchor, plot, viewport, 8.0);
        assert_eq!(
            layout.overflow_mode,
            TooltipOverflowMode::ConstrainedToViewport
        );
        assert_eq!(layout.scroll_mode, TooltipScrollMode::WholePanel);
        assert!(layout.scroll_rows);
        assert_eq!(
            layout.box_size,
            Size2 {
                width: 104.0,
                height: 142.0
            }
        );
        assert_eq!(layout.rows_viewport_height, Some(126.0));
    }

    #[test]
    fn charts_tooltip_layout_tall_12_series_rows_only_and_helpers() {
        let metrics = base_metrics(12);
        let viewport = Size2 {
            width: 120.0,
            height: 158.0,
        };
        let layout = compute_tooltip_layout(
            &metrics,
            Rect2 {
                x: 10.0,
                y: 10.0,
                width: 16.0,
                height: 100.0,
            },
            Rect2::from_size(viewport),
            viewport,
            8.0,
        );
        assert_eq!(
            layout.overflow_mode,
            TooltipOverflowMode::ConstrainedToViewport
        );
        assert_eq!(layout.scroll_mode, TooltipScrollMode::RowsOnly);
        assert!(layout.scroll_rows);
        assert!(layout.rows_viewport_height.is_some());

        assert!(row_needs_vertical_stack(12.0, 24.0, 8.0, 60.0, 84.0));
        assert!(!row_needs_vertical_stack(12.0, 24.0, 8.0, 40.0, 84.0));
        assert_eq!(estimate_wrapped_lines(150.0, 80.0), 2);
        assert_eq!(estimate_wrapped_lines(f32::NAN, 80.0), 1);
        assert_eq!(estimate_wrapped_lines(50.0, 0.0), 1);
    }

    #[test]
    fn charts_resolve_tooltip_pointer_and_bridge_corridor_all_directions() {
        let plot = Rect2 {
            x: 0.0,
            y: 0.0,
            width: 120.0,
            height: 158.0,
        };
        let anchor = Rect2 {
            x: 90.0,
            y: 30.0,
            width: 20.0,
            height: 80.0,
        };
        // Tooltip placed outside plot to the right
        let tooltip_right = Rect2 {
            x: 126.0,
            y: 20.0,
            width: 140.0,
            height: 120.0,
        };
        let bridge = tooltip_bridge_corridor(anchor, tooltip_right);
        assert_eq!(bridge.left(), 110.0);
        assert_eq!(bridge.right(), 126.0);
        assert_eq!(
            resolve_tooltip_pointer(Point2 { x: 118.0, y: 60.0 }, plot, anchor, tooltip_right),
            TooltipPointerAction::KeepTooltip
        );
        assert_eq!(
            resolve_tooltip_pointer(Point2 { x: 200.0, y: 80.0 }, plot, anchor, tooltip_right),
            TooltipPointerAction::KeepTooltip
        );
        assert_eq!(
            resolve_tooltip_pointer(Point2 { x: 40.0, y: 80.0 }, plot, anchor, tooltip_right),
            TooltipPointerAction::TrackPlot
        );
        assert_eq!(
            resolve_tooltip_pointer(Point2 { x: 300.0, y: 200.0 }, plot, anchor, tooltip_right),
            TooltipPointerAction::Dismiss
        );
        assert_eq!(
            resolve_tooltip_pointer(
                Point2 {
                    x: f32::NAN,
                    y: 50.0
                },
                plot,
                anchor,
                tooltip_right
            ),
            TooltipPointerAction::Dismiss
        );

        // Left, below, above, and overlapping corridors
        let tooltip_left = Rect2 {
            x: 10.0,
            y: 30.0,
            width: 60.0,
            height: 80.0,
        };
        assert!(
            tooltip_bridge_corridor(anchor, tooltip_left).contains(Point2 { x: 80.0, y: 60.0 })
        );

        let tooltip_below = Rect2 {
            x: 80.0,
            y: 120.0,
            width: 40.0,
            height: 50.0,
        };
        assert!(
            tooltip_bridge_corridor(anchor, tooltip_below).contains(Point2 { x: 100.0, y: 115.0 })
        );

        let tooltip_above = Rect2 {
            x: 80.0,
            y: 0.0,
            width: 40.0,
            height: 20.0,
        };
        assert!(
            tooltip_bridge_corridor(anchor, tooltip_above).contains(Point2 { x: 100.0, y: 25.0 })
        );

        let overlapping = Rect2 {
            x: 95.0,
            y: 40.0,
            width: 40.0,
            height: 40.0,
        };
        assert_eq!(tooltip_bridge_corridor(anchor, overlapping), Rect2::zero());
    }
}
