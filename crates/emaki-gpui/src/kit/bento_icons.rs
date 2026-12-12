//! Crisp monochrome vector canvas icons tuned for Bento 26x26 header controls and inline badges.

use std::f32::consts::{FRAC_PI_4, PI, TAU};

use gpui::prelude::*;
use gpui::{Hsla, PathBuilder, canvas, point, px};

/// Renders a 16x16 8-tooth vector settings gear icon.
#[must_use]
pub fn render_settings_gear_icon(color: Hsla) -> impl IntoElement {
    canvas(
        |bounds, _, _| bounds,
        move |bounds, _, window, _| {
            let cx = f32::from(bounds.origin.x) + f32::from(bounds.size.width) * 0.5;
            let cy = f32::from(bounds.origin.y) + f32::from(bounds.size.height) * 0.5;
            let inner_r = 2.4_f32;
            let outer_r = 5.0_f32;
            let tooth_r = 6.8_f32;

            let mut inner = PathBuilder::stroke(px(1.5));
            let segs = 16_usize;
            for i in 0..=segs {
                let a = TAU * (i as f32 / segs as f32);
                let p = point(px(cx + inner_r * a.cos()), px(cy + inner_r * a.sin()));
                if i == 0 {
                    inner.move_to(p);
                } else {
                    inner.line_to(p);
                }
            }
            if let Ok(path) = inner.build() {
                window.paint_path(path, color);
            }

            let mut outer = PathBuilder::stroke(px(1.5));
            for i in 0..=segs {
                let a = TAU * (i as f32 / segs as f32);
                let p = point(px(cx + outer_r * a.cos()), px(cy + outer_r * a.sin()));
                if i == 0 {
                    outer.move_to(p);
                } else {
                    outer.line_to(p);
                }
            }
            if let Ok(path) = outer.build() {
                window.paint_path(path, color);
            }

            let mut teeth = PathBuilder::stroke(px(1.8));
            for i in 0..8_usize {
                let a = TAU * (i as f32 / 8.0);
                teeth.move_to(point(
                    px(cx + outer_r * a.cos()),
                    px(cy + outer_r * a.sin()),
                ));
                teeth.line_to(point(
                    px(cx + tooth_r * a.cos()),
                    px(cy + tooth_r * a.sin()),
                ));
            }
            if let Ok(path) = teeth.build() {
                window.paint_path(path, color);
            }
        },
    )
    .size(px(16.0))
}

/// Renders a 15x15 diagonal `X` icon for closing modals or hiding panels.
#[must_use]
pub fn render_close_x_icon(color: Hsla) -> impl IntoElement {
    canvas(
        |bounds, _, _| bounds,
        move |bounds, _, window, _| {
            let x0 = f32::from(bounds.origin.x) + 3.5;
            let y0 = f32::from(bounds.origin.y) + 3.5;
            let x1 = f32::from(bounds.origin.x) + f32::from(bounds.size.width) - 3.5;
            let y1 = f32::from(bounds.origin.y) + f32::from(bounds.size.height) - 3.5;
            let mut cross = PathBuilder::stroke(px(1.5));
            cross.move_to(point(px(x0), px(y0)));
            cross.line_to(point(px(x1), px(y1)));
            cross.move_to(point(px(x1), px(y0)));
            cross.line_to(point(px(x0), px(y1)));
            if let Ok(path) = cross.build() {
                window.paint_path(path, color);
            }
        },
    )
    .size(px(15.0))
}

/// Renders a 16x16 circular refresh arrow icon.
#[must_use]
pub fn render_refresh_icon(color: Hsla) -> impl IntoElement {
    canvas(
        |bounds, _, _| bounds,
        move |bounds, _, window, _| {
            let cx = f32::from(bounds.origin.x) + f32::from(bounds.size.width) * 0.5;
            let cy = f32::from(bounds.origin.y) + f32::from(bounds.size.height) * 0.5;
            let r = (f32::from(bounds.size.width).min(f32::from(bounds.size.height)) * 0.5 - 2.0)
                .max(3.0);

            let start_angle: f32 = -FRAC_PI_4;
            let sweep: f32 = PI * 1.55;
            let segments = 24_usize;
            let mut arc = PathBuilder::stroke(px(1.6));
            for i in 0..=segments {
                let t = i as f32 / segments as f32;
                let a = start_angle + sweep * t;
                let p = point(px(cx + r * a.cos()), px(cy + r * a.sin()));
                if i == 0 {
                    arc.move_to(p);
                } else {
                    arc.line_to(p);
                }
            }
            if let Ok(path) = arc.build() {
                window.paint_path(path, color);
            }

            let tip_x = cx + r * start_angle.cos();
            let tip_y = cy + r * start_angle.sin();
            let mut head = PathBuilder::stroke(px(1.6));
            head.move_to(point(px(tip_x - 3.8), px(tip_y - 0.6)));
            head.line_to(point(px(tip_x + 0.3), px(tip_y + 0.3)));
            head.line_to(point(px(tip_x - 0.5), px(tip_y - 3.8)));
            if let Ok(path) = head.build() {
                window.paint_path(path, color);
            }
        },
    )
    .size(px(16.0))
}

/// Renders a 15x15 3-track horizontal sliders icon for filter/options popups.
#[must_use]
pub fn render_sliders_icon(color: Hsla) -> impl IntoElement {
    canvas(
        |bounds, _, _| bounds,
        move |bounds, _, window, _| {
            let x0 = f32::from(bounds.origin.x) + 2.0;
            let x1 = f32::from(bounds.origin.x) + f32::from(bounds.size.width) - 2.0;
            let y0 = f32::from(bounds.origin.y) + 3.5;
            let y1 = f32::from(bounds.origin.y) + f32::from(bounds.size.height) * 0.5;
            let y2 = f32::from(bounds.origin.y) + f32::from(bounds.size.height) - 3.5;
            let w = (x1 - x0).max(4.0);

            let mut lines = PathBuilder::stroke(px(1.4));
            for (y, knob_t) in [(y0, 0.30_f32), (y1, 0.72), (y2, 0.42)] {
                let kx = x0 + w * knob_t;
                lines.move_to(point(px(x0), px(y)));
                lines.line_to(point(px(x1), px(y)));
                lines.move_to(point(px(kx), px(y - 2.0)));
                lines.line_to(point(px(kx), px(y + 2.0)));
            }
            if let Ok(path) = lines.build() {
                window.paint_path(path, color);
            }
        },
    )
    .size(px(15.0))
}

/// Renders a 15x15 monochrome warning triangle with an exclamation mark.
#[must_use]
pub fn render_warning_triangle_icon(color: Hsla) -> impl IntoElement {
    canvas(
        |bounds, _, _| bounds,
        move |bounds, _, window, _| {
            let x = f32::from(bounds.origin.x);
            let y = f32::from(bounds.origin.y);
            let w = f32::from(bounds.size.width);
            let h = f32::from(bounds.size.height);

            let top = point(px(x + w * 0.5), px(y + 1.8));
            let br = point(px(x + w - 1.5), px(y + h - 2.0));
            let bl = point(px(x + 1.5), px(y + h - 2.0));

            let mut tri = PathBuilder::stroke(px(1.5));
            tri.move_to(top);
            tri.line_to(br);
            tri.line_to(bl);
            tri.line_to(top);
            if let Ok(path) = tri.build() {
                window.paint_path(path, color);
            }

            let mut excl = PathBuilder::stroke(px(1.5));
            excl.move_to(point(px(x + w * 0.5), px(y + h * 0.40)));
            excl.line_to(point(px(x + w * 0.5), px(y + h * 0.64)));
            excl.move_to(point(px(x + w * 0.5), px(y + h * 0.77)));
            excl.line_to(point(px(x + w * 0.5), px(y + h * 0.81)));
            if let Ok(path) = excl.build() {
                window.paint_path(path, color);
            }
        },
    )
    .size(px(15.0))
}

#[cfg(test)]
mod tests {
    use gpui::hsla;

    use super::*;

    #[test]
    fn bento_icons_construct_headless() {
        let c = hsla(0.58, 0.75, 0.55, 1.0);
        let _ = render_settings_gear_icon(c).into_any_element();
        let _ = render_close_x_icon(c).into_any_element();
        let _ = render_refresh_icon(c).into_any_element();
        let _ = render_sliders_icon(c).into_any_element();
        let _ = render_warning_triangle_icon(c).into_any_element();
    }
}
