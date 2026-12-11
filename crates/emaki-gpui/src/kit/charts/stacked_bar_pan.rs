//! Horizontal viewport scrolling, right-click drag panning, and edge-pan state
//! for [`super::stacked_bar::StackedBarChart`].

use gpui::{DispatchPhase, MouseButton, MouseMoveEvent, MouseUpEvent, WeakEntity, Window};

use crate::kit::charts::math::StackedBarLayout;
use crate::kit::charts::stacked_bar::StackedBarChart;

const EDGE_EPSILON: f32 = 0.5;
const PIN_EPSILON: f32 = 1.0;

/// Active right-click drag-pan tracking state.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(super) struct DragPanState {
    pub last_x: f32,
    pub edge_accum_x: f32,
}

/// Pure horizontal viewport pan/scroll state for [`StackedBarChart`].
#[derive(Debug, Clone, Copy, PartialEq)]
pub(super) struct ViewportPan {
    pub scroll_offset_x: f32,
    pub pinned_to_end: bool,
    pub drag_pan: Option<DragPanState>,
}

impl Default for ViewportPan {
    fn default() -> Self {
        Self {
            scroll_offset_x: 0.0,
            pinned_to_end: true,
            drag_pan: None,
        }
    }
}

/// Computes the total horizontal layout width for `bucket_count` columns.
#[must_use]
pub(super) fn compute_content_width(
    bucket_count: usize,
    plot_width: f32,
    min_slot_width: Option<f32>,
) -> f32 {
    let safe_plot_w = if plot_width.is_finite() && plot_width > 0.0 {
        plot_width
    } else {
        0.0
    };
    match min_slot_width {
        Some(slot_w) if slot_w.is_finite() && slot_w > 0.0 => {
            (bucket_count as f32 * slot_w).max(safe_plot_w)
        }
        _ => safe_plot_w,
    }
}

/// Computes the maximum horizontal scroll offset for `bucket_count` columns.
#[must_use]
pub(super) fn compute_max_scroll(
    bucket_count: usize,
    plot_width: f32,
    min_slot_width: Option<f32>,
) -> f32 {
    let safe_plot_w = if plot_width.is_finite() && plot_width > 0.0 {
        plot_width
    } else {
        0.0
    };
    (compute_content_width(bucket_count, safe_plot_w, min_slot_width) - safe_plot_w).max(0.0)
}

/// Shifts a content-space [`StackedBarLayout`] into viewport-local coordinates
/// by `-scroll_offset_x` and clamps `plot_rect.width` to `viewport_width`.
pub(super) fn shift_layout_x(
    layout: &mut StackedBarLayout,
    scroll_offset_x: f32,
    viewport_width: f32,
) {
    layout.plot_rect.width = viewport_width;
    if scroll_offset_x == 0.0 || !scroll_offset_x.is_finite() {
        return;
    }
    for col in &mut layout.columns {
        col.slot_x -= scroll_offset_x;
        col.bar_x -= scroll_offset_x;
        for seg in &mut col.segments {
            seg.rect.x -= scroll_offset_x;
        }
    }
}

impl ViewportPan {
    /// Returns the effective clamped scroll offset for `max_scroll` without mutating state.
    #[must_use]
    pub(super) fn resolved_scroll_readonly(&self, max_scroll: f32) -> f32 {
        let max_s = if max_scroll.is_finite() && max_scroll > 0.0 {
            max_scroll
        } else {
            0.0
        };
        if self.pinned_to_end {
            max_s
        } else if self.scroll_offset_x.is_finite() {
            self.scroll_offset_x.clamp(0.0, max_s)
        } else {
            0.0
        }
    }

    /// Synchronizes `scroll_offset_x` to `max_scroll` and returns the effective offset.
    pub(super) fn resolve_scroll(&mut self, max_scroll: f32) -> f32 {
        let resolved = self.resolved_scroll_readonly(max_scroll);
        self.scroll_offset_x = resolved;
        resolved
    }

    /// Pins the viewport to the rightmost/latest edge.
    pub(super) fn scroll_to_latest(&mut self, max_scroll: f32) {
        self.pinned_to_end = true;
        self.resolve_scroll(max_scroll);
    }

    /// Unpins and scrolls the viewport to the leftmost/earliest edge.
    pub(super) fn scroll_to_start(&mut self) {
        self.pinned_to_end = false;
        self.scroll_offset_x = 0.0;
    }

    /// Returns whether a right-click drag pan is currently active.
    #[must_use]
    pub(super) fn is_panning(&self) -> bool {
        self.drag_pan.is_some()
    }

    /// Begins a right-click drag pan at window X coordinate `start_x`.
    pub(super) fn start_drag(&mut self, start_x: f32) {
        self.drag_pan = Some(DragPanState {
            last_x: start_x,
            edge_accum_x: 0.0,
        });
    }

    /// Ends any active drag pan. Returns `true` if a drag was active.
    pub(super) fn end_drag(&mut self) -> bool {
        self.drag_pan.take().is_some()
    }

    /// Applies a pointer move during an active right-click drag pan.
    ///
    /// Returns `(scroll_changed, edge_pan_direction)`.
    pub(super) fn drag_move(
        &mut self,
        current_x: f32,
        max_scroll: f32,
        edge_pan_threshold: f32,
    ) -> (bool, Option<i8>) {
        if !current_x.is_finite() {
            return (false, None);
        }
        let max_s = if max_scroll.is_finite() && max_scroll > 0.0 {
            max_scroll
        } else {
            0.0
        };
        let prev_scroll = self.resolve_scroll(max_s);

        let Some(mut drag) = self.drag_pan else {
            return (false, None);
        };

        let delta_x = drag.last_x - current_x;
        drag.last_x = current_x;

        let next_scroll = (prev_scroll + delta_x).clamp(0.0, max_s);
        let scroll_changed = (next_scroll - prev_scroll).abs() > f32::EPSILON;
        self.scroll_offset_x = next_scroll;
        self.pinned_to_end = (max_s - next_scroll) <= PIN_EPSILON;

        let at_left_edge = prev_scroll <= EDGE_EPSILON && delta_x < 0.0;
        let at_right_edge = prev_scroll >= max_s - EDGE_EPSILON && delta_x > 0.0;

        let mut emitted = None;
        if at_left_edge {
            if drag.edge_accum_x > 0.0 {
                drag.edge_accum_x = 0.0;
            }
            drag.edge_accum_x += delta_x;
            if edge_pan_threshold.is_finite()
                && edge_pan_threshold > 0.0
                && drag.edge_accum_x <= -edge_pan_threshold
            {
                emitted = Some(-1);
                drag.edge_accum_x = 0.0;
            }
        } else if at_right_edge {
            if drag.edge_accum_x < 0.0 {
                drag.edge_accum_x = 0.0;
            }
            drag.edge_accum_x += delta_x;
            if edge_pan_threshold.is_finite()
                && edge_pan_threshold > 0.0
                && drag.edge_accum_x >= edge_pan_threshold
            {
                emitted = Some(1);
                drag.edge_accum_x = 0.0;
            }
        } else {
            drag.edge_accum_x = 0.0;
        }

        self.drag_pan = Some(drag);
        (scroll_changed, emitted)
    }

    /// Applies a horizontal scroll wheel delta (positive `wheel_dx` moves viewport left).
    ///
    /// Returns `true` if the scroll offset changed.
    pub(super) fn wheel_scroll(&mut self, wheel_dx: f32, max_scroll: f32) -> bool {
        if !wheel_dx.is_finite() || wheel_dx == 0.0 || !max_scroll.is_finite() || max_scroll <= 0.0
        {
            return false;
        }
        let prev = self.resolve_scroll(max_scroll);
        let next = (prev - wheel_dx).clamp(0.0, max_scroll);
        self.scroll_offset_x = next;
        self.pinned_to_end = (max_scroll - next) <= PIN_EPSILON;
        (next - prev).abs() > f32::EPSILON
    }
}

/// Registers per-frame window-level mouse listeners while right-click drag pan is active
/// so dragging continues smoothly even if the pointer leaves the plot bounds.
pub(super) fn register_drag_pan_listeners(weak: WeakEntity<StackedBarChart>, window: &mut Window) {
    let move_entity = weak.clone();
    window.on_mouse_event::<MouseMoveEvent>(move |event, phase, _window, cx| {
        if phase != DispatchPhase::Bubble {
            return;
        }
        let _ = move_entity.update(cx, |this, cx| {
            if event.pressed_button != Some(MouseButton::Left) {
                this.end_drag_pan(cx);
                return;
            }
            this.handle_drag_pan_move(f32::from(event.position.x), cx);
        });
    });

    window.on_mouse_event::<MouseUpEvent>(move |event, phase, _window, cx| {
        if phase != DispatchPhase::Bubble || event.button != MouseButton::Left {
            return;
        }
        let _ = weak.update(cx, |this, cx| {
            this.end_drag_pan(cx);
        });
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::kit::charts::math::{
        Rect2, Size2, StackedBarLayoutParams, compute_stacked_bar_layout,
    };

    #[test]
    fn content_width_and_max_scroll_respect_min_slot_width() {
        assert_eq!(compute_content_width(20, 300.0, None), 300.0);
        assert_eq!(compute_max_scroll(20, 300.0, None), 0.0);

        assert_eq!(compute_content_width(20, 300.0, Some(0.0)), 300.0);
        assert_eq!(compute_content_width(20, 300.0, Some(-10.0)), 300.0);
        assert_eq!(compute_content_width(20, 300.0, Some(f32::NAN)), 300.0);

        // Fewer buckets than viewport -> clamped to plot_width.
        assert_eq!(compute_content_width(5, 300.0, Some(40.0)), 300.0);
        assert_eq!(compute_max_scroll(5, 300.0, Some(40.0)), 0.0);

        // More buckets than viewport -> expands beyond plot_width.
        assert_eq!(compute_content_width(20, 300.0, Some(40.0)), 800.0);
        assert_eq!(compute_max_scroll(20, 300.0, Some(40.0)), 500.0);
    }

    #[test]
    fn viewport_pan_pinned_to_end_and_clamping() {
        let mut pan = ViewportPan::default();
        assert!(pan.pinned_to_end);
        assert!(!pan.is_panning());

        // Starts pinned to rightmost edge.
        assert_eq!(pan.resolve_scroll(500.0), 500.0);
        assert_eq!(pan.scroll_offset_x, 500.0);

        // Growing content stays pinned to end.
        assert_eq!(pan.resolve_scroll(700.0), 700.0);

        // scroll_to_start unpins and jumps to 0.0.
        pan.scroll_to_start();
        assert!(!pan.pinned_to_end);
        assert_eq!(pan.scroll_offset_x, 0.0);
        assert_eq!(pan.resolve_scroll(700.0), 0.0);

        // Unpinned offset clamps when max_scroll shrinks.
        pan.scroll_offset_x = 400.0;
        assert_eq!(pan.resolve_scroll(250.0), 250.0);
        assert_eq!(pan.scroll_offset_x, 250.0);
        assert!(!pan.pinned_to_end);

        // scroll_to_latest re-pins and jumps to max_scroll.
        pan.scroll_to_latest(600.0);
        assert!(pan.pinned_to_end);
        assert_eq!(pan.scroll_offset_x, 600.0);
    }

    #[test]
    fn drag_move_grab_pans_clamps_and_updates_pin() {
        let mut pan = ViewportPan::default();
        pan.resolve_scroll(400.0);
        pan.start_drag(200.0);
        assert!(pan.is_panning());

        // Dragging right (current_x increases) produces negative delta_x -> moves viewport left.
        let (changed, edge) = pan.drag_move(250.0, 400.0, 80.0);
        assert!(changed);
        assert_eq!(edge, None);
        assert_eq!(pan.scroll_offset_x, 350.0);
        assert!(!pan.pinned_to_end);

        // Dragging further right past 0 clamps to 0.0 without immediately emitting EdgePan
        // because prev_scroll was 350.0 (not yet at the left edge).
        let (changed, edge) = pan.drag_move(700.0, 400.0, 80.0);
        assert!(changed);
        assert_eq!(edge, None);
        assert_eq!(pan.scroll_offset_x, 0.0);

        // Dragging left back to max_scroll re-pins within 1.0 px.
        let (changed, edge) = pan.drag_move(300.5, 400.0, 80.0);
        assert!(changed);
        assert_eq!(edge, None);
        assert!((pan.scroll_offset_x - 399.5).abs() < 0.01);
        assert!(pan.pinned_to_end);

        assert!(pan.end_drag());
        assert!(!pan.is_panning());
        assert!(!pan.end_drag());
    }

    #[test]
    fn drag_move_edge_pan_threshold_accumulation_left_and_right() {
        let mut pan = ViewportPan::default();
        pan.scroll_to_start();
        pan.start_drag(100.0);

        // Already at left edge (0.0). Dragging right accumulates negative delta_x.
        let (changed, edge) = pan.drag_move(140.0, 400.0, 80.0);
        assert!(!changed);
        assert_eq!(edge, None);
        assert_eq!(pan.drag_pan.unwrap().edge_accum_x, -40.0);

        // Another 40 px hits threshold -80.0 -> emits EdgePan(-1) and resets accumulator.
        let (changed, edge) = pan.drag_move(180.0, 400.0, 80.0);
        assert!(!changed);
        assert_eq!(edge, Some(-1));
        assert_eq!(pan.drag_pan.unwrap().edge_accum_x, 0.0);

        // Now test right edge.
        pan.scroll_to_latest(400.0);
        pan.start_drag(300.0);

        // Dragging left (current_x decreases) accumulates positive delta_x.
        let (_, edge) = pan.drag_move(250.0, 400.0, 80.0);
        assert_eq!(edge, None);
        assert_eq!(pan.drag_pan.unwrap().edge_accum_x, 50.0);

        // Moving back away from edge clears accumulator.
        let (changed, edge) = pan.drag_move(260.0, 400.0, 80.0);
        assert!(changed);
        assert_eq!(edge, None);
        assert_eq!(pan.drag_pan.unwrap().edge_accum_x, 0.0);

        // Return to right edge and cross threshold +80.0 -> emits EdgePan(+1).
        pan.scroll_to_latest(400.0);
        pan.start_drag(300.0);
        let (_, edge) = pan.drag_move(215.0, 400.0, 80.0);
        assert_eq!(edge, Some(1));
        assert_eq!(pan.drag_pan.unwrap().edge_accum_x, 0.0);
    }

    #[test]
    fn wheel_scroll_pans_clamps_and_updates_pin() {
        let mut pan = ViewportPan::default();
        pan.resolve_scroll(300.0);

        // No-op when max_scroll == 0.
        assert!(!pan.wheel_scroll(40.0, 0.0));

        // Positive wheel_dx pans left (reduces scroll_offset_x) and unpins.
        assert!(pan.wheel_scroll(60.0, 300.0));
        assert_eq!(pan.scroll_offset_x, 240.0);
        assert!(!pan.pinned_to_end);

        // Negative wheel_dx pans right and re-pins at max_scroll.
        assert!(pan.wheel_scroll(-100.0, 300.0));
        assert_eq!(pan.scroll_offset_x, 300.0);
        assert!(pan.pinned_to_end);
    }

    #[test]
    fn shift_layout_x_translates_columns_and_segments() {
        let b0 = [10.0];
        let b1 = [20.0];
        let mut layout = compute_stacked_bar_layout(
            &[&b0[..], &b1[..]],
            &[true],
            Rect2::from_size(Size2 {
                width: 200.0,
                height: 100.0,
            }),
            StackedBarLayoutParams::default(),
        );
        let orig_slot_x = layout.columns[1].slot_x;
        let orig_bar_x = layout.columns[1].bar_x;
        let orig_seg_x = layout.columns[1].segments[0].rect.x;

        shift_layout_x(&mut layout, 50.0, 120.0);
        assert_eq!(layout.plot_rect.width, 120.0);
        assert_eq!(layout.columns[1].slot_x, orig_slot_x - 50.0);
        assert_eq!(layout.columns[1].bar_x, orig_bar_x - 50.0);
        assert_eq!(layout.columns[1].segments[0].rect.x, orig_seg_x - 50.0);
    }
}
