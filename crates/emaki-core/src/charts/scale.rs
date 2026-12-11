//! Nice Y-axis scaling, stacked bar layout, hit-testing, and width-aware X-axis
//! label selection.

use super::{Point2, Rect2, sanitize_non_negative, sanitize_non_negative_f32};

/// Computed Y-axis scale with 1-2-5 nice tick intervals.
#[derive(Debug, Clone, PartialEq)]
pub struct NiceScale {
    pub min: f64,
    pub max: f64,
    pub step: f64,
    pub ticks: Vec<f64>,
}

/// Computes a 1-2-5 Heckbert nice Y-axis scale covering `[0.0, max_value]`.
#[must_use]
pub fn nice_y_ticks(max_value: f64, target_ticks: usize) -> NiceScale {
    let sanitized = sanitize_non_negative(max_value);
    let effective_max = if sanitized <= 0.0 { 1.0 } else { sanitized };
    let clamped_ticks = target_ticks.clamp(2, 12);
    let intervals = (clamped_ticks - 1) as f64;
    let raw_step = effective_max / intervals;

    let exp = raw_step.log10().floor();
    let magnitude = if exp.is_finite() {
        let m = 10_f64.powf(exp);
        if m.is_finite() && m > 0.0 { m } else { 1.0 }
    } else {
        1.0
    };

    let normalized = raw_step / magnitude;
    let nice_factor = if normalized <= 1.0 {
        1.0
    } else if normalized <= 2.0 {
        2.0
    } else if normalized <= 5.0 {
        5.0
    } else {
        10.0
    };

    let mut step = nice_factor * magnitude;
    if !step.is_finite() || step <= 0.0 {
        step = effective_max;
    }

    let mut step_count = (effective_max / step).ceil().max(1.0) as usize;
    let mut max = step * step_count as f64;
    if !max.is_finite() {
        step = effective_max;
        step_count = 1;
        max = effective_max;
    } else {
        while max < effective_max {
            step_count = step_count.saturating_add(1);
            let next_max = step * step_count as f64;
            if !next_max.is_finite() {
                max = effective_max;
                break;
            }
            max = next_max;
        }
    }

    let mut ticks = Vec::with_capacity(step_count + 1);
    for i in 0..=step_count {
        let value = if i == 0 {
            0.0
        } else if i == step_count {
            max
        } else {
            let v = i as f64 * step;
            if v == 0.0 { 0.0 } else { v }
        };
        ticks.push(value);
    }

    NiceScale {
        min: 0.0,
        max,
        step,
        ticks,
    }
}

/// Configuration parameters for [`compute_stacked_bar_layout`].
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct StackedBarLayoutParams {
    pub target_y_ticks: usize,
    pub bar_gap_ratio: f32,
    pub max_bar_width: Option<f32>,
    pub min_bar_width: f32,
}

impl Default for StackedBarLayoutParams {
    fn default() -> Self {
        Self {
            target_y_ticks: 4,
            bar_gap_ratio: 0.28,
            max_bar_width: Some(44.0),
            min_bar_width: 2.0,
        }
    }
}

/// A horizontal gridline at a Y-axis tick value.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct GridlineLayout {
    pub value: f64,
    pub y: f32,
}

/// One stacked segment inside a [`BarColumn`].
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BarSegment {
    pub series_index: usize,
    pub value: f64,
    pub rect: Rect2,
    pub is_topmost: bool,
}

/// Layout geometry for a single bucket column in a stacked bar chart.
#[derive(Debug, Clone, PartialEq)]
pub struct BarColumn {
    pub bucket_index: usize,
    pub slot_x: f32,
    pub slot_width: f32,
    pub bar_x: f32,
    pub bar_width: f32,
    pub total: f64,
    pub stack_top_y: f32,
    pub segments: Vec<BarSegment>,
}

/// Complete computed layout for a stacked bar chart.
#[derive(Debug, Clone, PartialEq)]
pub struct StackedBarLayout {
    pub scale: NiceScale,
    pub plot_rect: Rect2,
    pub gridlines: Vec<GridlineLayout>,
    pub columns: Vec<BarColumn>,
}

fn is_series_visible(visible_series: &[bool], series_index: usize) -> bool {
    visible_series.get(series_index).copied().unwrap_or(true)
}

fn value_to_y(value: f64, scale_max: f64, plot_rect: Rect2) -> f32 {
    let ratio = if scale_max > 0.0 && value.is_finite() {
        (value / scale_max).clamp(0.0, 1.0)
    } else {
        0.0
    };
    plot_rect.bottom() - ratio as f32 * plot_rect.height
}

/// Computes stacked bar columns, cumulative segment rectangles, and Y-axis gridlines.
#[must_use]
pub fn compute_stacked_bar_layout(
    buckets: &[&[f64]],
    visible_series: &[bool],
    plot_rect: Rect2,
    params: StackedBarLayoutParams,
) -> StackedBarLayout {
    let rect_valid = plot_rect.x.is_finite()
        && plot_rect.y.is_finite()
        && plot_rect.width.is_finite()
        && plot_rect.height.is_finite()
        && plot_rect.width > 0.0
        && plot_rect.height > 0.0;

    if !rect_valid {
        return StackedBarLayout {
            scale: nice_y_ticks(0.0, params.target_y_ticks),
            plot_rect,
            gridlines: Vec::new(),
            columns: Vec::new(),
        };
    }

    let mut max_visible_total = 0.0_f64;
    for bucket in buckets {
        let mut total = 0.0_f64;
        for (series_index, &raw_val) in bucket.iter().enumerate() {
            if is_series_visible(visible_series, series_index) {
                total += sanitize_non_negative(raw_val);
            }
        }
        if total > max_visible_total {
            max_visible_total = total;
        }
    }

    let scale = nice_y_ticks(max_visible_total, params.target_y_ticks);
    let gridlines = scale
        .ticks
        .iter()
        .map(|&value| GridlineLayout {
            value,
            y: value_to_y(value, scale.max, plot_rect),
        })
        .collect();

    if buckets.is_empty() {
        return StackedBarLayout {
            scale,
            plot_rect,
            gridlines,
            columns: Vec::new(),
        };
    }

    let slot_width = plot_rect.width / buckets.len() as f32;
    let gap_ratio = if params.bar_gap_ratio.is_finite() {
        params.bar_gap_ratio.clamp(0.0, 0.8)
    } else {
        0.28
    };
    let min_bar_w = sanitize_non_negative_f32(params.min_bar_width);
    let mut bar_width = (slot_width * (1.0 - gap_ratio)).max(min_bar_w);
    if let Some(max_w) = params.max_bar_width
        && max_w.is_finite()
        && max_w > 0.0
    {
        bar_width = bar_width.min(max_w);
    }
    bar_width = bar_width.min(slot_width);

    let mut columns = Vec::with_capacity(buckets.len());
    for (bucket_index, bucket) in buckets.iter().enumerate() {
        let slot_x = plot_rect.x + bucket_index as f32 * slot_width;
        let bar_x = slot_x + (slot_width - bar_width) * 0.5;

        let mut cumulative = 0.0_f64;
        let mut segments = Vec::new();
        for (series_index, &raw_val) in bucket.iter().enumerate() {
            if !is_series_visible(visible_series, series_index) {
                continue;
            }
            let value = sanitize_non_negative(raw_val);
            if value <= 0.0 {
                continue;
            }
            let y_bottom = value_to_y(cumulative, scale.max, plot_rect);
            cumulative += value;
            let y_top = value_to_y(cumulative, scale.max, plot_rect);
            let height = (y_bottom - y_top).max(0.0);
            segments.push(BarSegment {
                series_index,
                value,
                rect: Rect2 {
                    x: bar_x,
                    y: y_top,
                    width: bar_width,
                    height,
                },
                is_topmost: false,
            });
        }
        if let Some(last) = segments.last_mut() {
            last.is_topmost = true;
        }
        let stack_top_y = segments
            .last()
            .map_or(plot_rect.bottom(), |seg| seg.rect.top());

        columns.push(BarColumn {
            bucket_index,
            slot_x,
            slot_width,
            bar_x,
            bar_width,
            total: cumulative,
            stack_top_y,
            segments,
        });
    }

    StackedBarLayout {
        scale,
        plot_rect,
        gridlines,
        columns,
    }
}

/// Hit-tests a pointer position against contiguous column slots in `layout`.
///
/// Returns `None` if `pos` is non-finite, outside `layout.plot_rect`, or if
/// `layout.columns` is empty. Exact right edge (`pos.x == plot_rect.right()`)
/// maps to the final column.
#[must_use]
pub fn hit_test_bar_column(layout: &StackedBarLayout, pos: Point2) -> Option<usize> {
    if !pos.x.is_finite()
        || !pos.y.is_finite()
        || layout.columns.is_empty()
        || !layout.plot_rect.contains(pos)
    {
        return None;
    }

    for col in &layout.columns {
        if pos.x >= col.slot_x && pos.x < col.slot_x + col.slot_width {
            return Some(col.bucket_index);
        }
    }

    if pos.x <= layout.plot_rect.right() {
        return layout.columns.last().map(|col| col.bucket_index);
    }

    None
}

/// Horizontal anchor alignment for a placed X-axis label.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LabelAnchorAlignment {
    Left,
    Center,
    Right,
}

/// Placement result for one retained X-axis label.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct XAxisLabelPlacement {
    pub bucket_index: usize,
    pub center_x: f32,
    pub left_x: f32,
    pub max_width: f32,
    pub alignment: LabelAnchorAlignment,
}

/// Selects and positions non-overlapping X-axis labels strictly inside
/// `[plot_left, plot_left + plot_width]`.
///
/// Aligned with the discrete specification in `proofs/Emaki/Charts.lean:selectVisibleLabels`.
#[must_use]
pub fn compute_x_axis_labels(
    bucket_centers: &[f32],
    label_widths: &[f32],
    plot_left: f32,
    plot_width: f32,
    min_gap: f32,
) -> Vec<XAxisLabelPlacement> {
    if bucket_centers.is_empty()
        || !plot_left.is_finite()
        || !plot_width.is_finite()
        || plot_width <= 0.0
    {
        return Vec::new();
    }

    let gap = sanitize_non_negative_f32(min_gap);
    let plot_right = plot_left + plot_width;
    let mut placed = Vec::new();
    let mut prev_right: Option<f32> = None;

    for (bucket_index, &center_x) in bucket_centers.iter().enumerate() {
        if !center_x.is_finite() {
            continue;
        }
        let raw_width = label_widths.get(bucket_index).copied().unwrap_or(0.0);
        let eff_w = sanitize_non_negative_f32(raw_width).min(plot_width);
        if eff_w <= 0.0 {
            continue;
        }

        let raw_left = center_x - eff_w * 0.5;
        let max_left = (plot_right - eff_w).max(plot_left);
        let left_x = raw_left.clamp(plot_left, max_left);
        let alignment = if raw_left < plot_left {
            LabelAnchorAlignment::Left
        } else if raw_left > max_left {
            LabelAnchorAlignment::Right
        } else {
            LabelAnchorAlignment::Center
        };

        if let Some(prev) = prev_right
            && left_x < prev + gap
        {
            continue;
        }

        placed.push(XAxisLabelPlacement {
            bucket_index,
            center_x,
            left_x,
            max_width: eff_w,
            alignment,
        });
        prev_right = Some(left_x + eff_w);
    }

    placed
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn charts_nice_y_ticks_edge_and_scale_cases() {
        for bad in [0.0, -5.0, f64::NAN, f64::INFINITY] {
            let scale = nice_y_ticks(bad, 4);
            assert!(scale.ticks.len() >= 2);
            assert_eq!(scale.ticks[0], 0.0);
            assert!(scale.ticks[0].is_sign_positive());
            assert_eq!(scale.max, 1.0);
            assert!(scale.ticks.iter().all(|v| v.is_finite()));
            assert!(scale.ticks.windows(2).all(|w| w[0] < w[1]));
        }

        for input in [0.003, 1.0, 7.0, 42.0, 1_234_567.0] {
            let scale = nice_y_ticks(input, 4);
            assert!(scale.ticks.len() >= 2);
            assert_eq!(scale.ticks[0], 0.0);
            assert!(scale.max >= input);
            assert!(scale.ticks.windows(2).all(|w| w[0] < w[1]));
        }

        for target in [0, 1, 50] {
            let scale = nice_y_ticks(42.0, target);
            assert!(scale.ticks.len() >= 2);
            assert!(scale.max >= 42.0);
        }
    }

    #[test]
    fn charts_stacked_bar_layout_cases() {
        let plot = Rect2 {
            x: 0.0,
            y: 0.0,
            width: 200.0,
            height: 100.0,
        };
        let params = StackedBarLayoutParams::default();

        // Empty buckets
        let empty = compute_stacked_bar_layout(&[], &[], plot, params);
        assert!(empty.columns.is_empty());
        assert_eq!(empty.scale.max, 1.0);
        assert!(!empty.gridlines.is_empty());

        // Single bucket respects max_bar_width and centers
        let single = compute_stacked_bar_layout(&[&[10.0, 20.0]], &[true, true], plot, params);
        assert_eq!(single.columns.len(), 1);
        let col = &single.columns[0];
        assert_eq!(col.bar_width, 44.0);
        assert_eq!(col.bar_x, (200.0 - 44.0) * 0.5);
        assert_eq!(col.segments.len(), 2);
        assert!((col.segments[1].rect.bottom() - col.segments[0].rect.top()).abs() < 1e-4);
        assert!(!col.segments[0].is_topmost);
        assert!(col.segments[1].is_topmost);

        // Hidden series rescales Y-axis
        let full = compute_stacked_bar_layout(&[&[10.0, 90.0]], &[true, true], plot, params);
        let hidden = compute_stacked_bar_layout(&[&[10.0, 90.0]], &[true, false], plot, params);
        assert!(hidden.scale.max < full.scale.max);
        assert_eq!(hidden.columns[0].segments.len(), 1);
        assert!(hidden.columns[0].segments[0].is_topmost);

        // All hidden / zero / negative / NaN produce zero-segment columns with valid slots
        let bad = compute_stacked_bar_layout(
            &[&[0.0, -5.0, f64::NAN], &[10.0, 20.0]],
            &[false, false, false],
            plot,
            params,
        );
        assert_eq!(bad.columns.len(), 2);
        assert!(bad.columns.iter().all(|c| c.segments.is_empty()));
        assert!(bad.columns.iter().all(|c| c.slot_width == 100.0));

        // Dense slots clamp bar_width <= slot_width
        let many: Vec<&[f64]> = vec![&[5.0]; 150];
        let dense = compute_stacked_bar_layout(&many, &[true], plot, params);
        assert!(
            dense
                .columns
                .iter()
                .all(|c| c.bar_width <= c.slot_width + 1e-6)
        );

        // Non-positive plot_rect returns empty columns and gridlines
        let invalid = compute_stacked_bar_layout(
            &[&[10.0]],
            &[true],
            Rect2 {
                x: 0.0,
                y: 0.0,
                width: 0.0,
                height: 100.0,
            },
            params,
        );
        assert!(invalid.columns.is_empty());
        assert!(invalid.gridlines.is_empty());
    }

    #[test]
    fn charts_hit_test_bar_column_boundaries() {
        let plot = Rect2 {
            x: 10.0,
            y: 20.0,
            width: 120.0,
            height: 80.0,
        };
        let layout = compute_stacked_bar_layout(
            &[&[1.0], &[2.0], &[3.0]],
            &[true],
            plot,
            StackedBarLayoutParams::default(),
        );
        assert_eq!(
            hit_test_bar_column(&layout, Point2 { x: 10.0, y: 50.0 }),
            Some(0)
        );
        assert_eq!(
            hit_test_bar_column(&layout, Point2 { x: 49.9, y: 50.0 }),
            Some(0)
        );
        assert_eq!(
            hit_test_bar_column(&layout, Point2 { x: 50.0, y: 50.0 }),
            Some(1)
        );
        assert_eq!(
            hit_test_bar_column(&layout, Point2 { x: 130.0, y: 50.0 }),
            Some(2)
        );
        assert_eq!(
            hit_test_bar_column(&layout, Point2 { x: 9.9, y: 50.0 }),
            None
        );
        assert_eq!(
            hit_test_bar_column(&layout, Point2 { x: 130.1, y: 50.0 }),
            None
        );
        assert_eq!(
            hit_test_bar_column(&layout, Point2 { x: 50.0, y: 19.9 }),
            None
        );
        assert_eq!(
            hit_test_bar_column(&layout, Point2 { x: 50.0, y: 100.1 }),
            None
        );
        assert_eq!(
            hit_test_bar_column(
                &layout,
                Point2 {
                    x: f32::NAN,
                    y: 50.0
                }
            ),
            None
        );

        let empty = compute_stacked_bar_layout(&[], &[], plot, StackedBarLayoutParams::default());
        assert_eq!(
            hit_test_bar_column(&empty, Point2 { x: 50.0, y: 50.0 }),
            None
        );
    }

    #[test]
    fn charts_x_axis_labels_compact_and_roomy_regressions() {
        // Compact 5-bucket date regression: 100 px plot, 56 px labels, 6 px gap -> [0] only
        let compact_centers = [10.0, 30.0, 50.0, 70.0, 90.0];
        let compact_dates = compute_x_axis_labels(&compact_centers, &[56.0; 5], 0.0, 100.0, 6.0);
        assert_eq!(compact_dates.len(), 1);
        assert_eq!(compact_dates[0].bucket_index, 0);
        assert_eq!(compact_dates[0].left_x, 0.0);
        assert_eq!(compact_dates[0].max_width, 56.0);
        assert_eq!(compact_dates[0].alignment, LabelAnchorAlignment::Left);

        // Compact 5-bucket short-label regression: 100 px plot, 14 px labels, 4 px gap -> all 5
        let compact_short = compute_x_axis_labels(&compact_centers, &[14.0; 5], 0.0, 100.0, 4.0);
        let idxs: Vec<usize> = compact_short.iter().map(|p| p.bucket_index).collect();
        assert_eq!(idxs, vec![0, 1, 2, 3, 4]);
        assert!(
            compact_short
                .iter()
                .all(|p| p.alignment == LabelAnchorAlignment::Center)
        );
        assert!(
            compact_short
                .windows(2)
                .all(|w| w[0].left_x + w[0].max_width + 4.0 <= w[1].left_x)
        );

        // Roomy 5-bucket date regression: 340 px plot, 56 px labels, 6 px gap -> all 5
        let roomy_centers = [34.0, 102.0, 170.0, 238.0, 306.0];
        let roomy = compute_x_axis_labels(&roomy_centers, &[56.0; 5], 0.0, 340.0, 6.0);
        assert_eq!(roomy.len(), 5);
        assert!(
            roomy
                .windows(2)
                .all(|w| w[0].left_x + w[0].max_width + 6.0 <= w[1].left_x)
        );

        // Single oversized label (120 px in 80 px plot)
        let oversized = compute_x_axis_labels(&[40.0], &[120.0], 0.0, 80.0, 6.0);
        assert_eq!(oversized.len(), 1);
        assert_eq!(oversized[0].left_x, 0.0);
        assert_eq!(oversized[0].max_width, 80.0);

        // Empty label (0 px width) skipped without blocking next label
        let skipped = compute_x_axis_labels(&[10.0, 50.0], &[0.0, 20.0], 0.0, 100.0, 6.0);
        assert_eq!(skipped.len(), 1);
        assert_eq!(skipped[0].bucket_index, 1);
    }
}
