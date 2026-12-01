//! Scale-independent page highlight and lasso painting.
use emaki_page_core::NormRect;
use gpui::{Bounds, Hsla, PathBuilder, Pixels, Point, Window, fill, point, px};

/// Project normalized page rectangles into window coordinates.
pub fn highlight_px_rects(
    origin: Point<Pixels>,
    page_px: (u32, u32),
    rects: &[NormRect],
) -> Vec<Bounds<Pixels>> {
    rects
        .iter()
        .map(|rect| {
            let rect = rect.to_px(page_px.0, page_px.1);
            Bounds::from_corners(
                point(origin.x + px(rect.x0 as f32), origin.y + px(rect.y0 as f32)),
                point(origin.x + px(rect.x1 as f32), origin.y + px(rect.y1 as f32)),
            )
        })
        .collect()
}

/// Paint the projected highlights in the owning window.
pub fn paint_highlights(
    window: &mut Window,
    origin: Point<Pixels>,
    page_px: (u32, u32),
    rects: &[NormRect],
    color: Hsla,
) {
    for bounds in highlight_px_rects(origin, page_px, rects) {
        window.paint_quad(fill(bounds, color));
    }
}

/// Paint a lasso in window coordinates.
pub fn paint_lasso(window: &mut Window, points: &[Point<Pixels>], color: Hsla) {
    if let Some(first) = points.first() {
        let mut path = PathBuilder::stroke(px(2.0));
        path.move_to(*first);
        for point in points.iter().skip(1) {
            path.line_to(*point);
        }
        if let Ok(path) = path.build() {
            window.paint_path(path, color);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn overlay_thin_highlight_projects_to_at_least_one_pixel() {
        let rect = NormRect {
            x0: 1,
            y0: 1,
            x1: 2,
            y1: 2,
        };
        let projected = highlight_px_rects(point(px(10.0), px(20.0)), (120, 120), &[rect]);
        assert!(projected[0].size.width >= px(1.0));
        assert!(projected[0].size.height >= px(1.0));
        assert_eq!(projected[0].origin, point(px(10.0), px(20.0)));
    }
}
