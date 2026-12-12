//! Pure PDF viewport layout, zoom, DPI rasterization, prefetch windowing, and
//! scrollbar geometry math.

use emaki_core::heightmap::Heightmap;

use crate::reader_view::page_lod_width;

/// Page width in logical pixels at 100% zoom.
pub const PAGE_BASE_WIDTH: f32 = 600.0;
/// Vertical gap between consecutive pages in logical pixels.
pub const PAGE_GAP: f32 = 16.0;
/// Minimum zoom percentage.
pub const MIN_ZOOM: u32 = 25;
/// Maximum zoom percentage.
pub const MAX_ZOOM: u32 = 400;
/// Standard zoom increment percentage.
pub const ZOOM_STEP: u32 = 25;
/// Horizontal padding subtracted from viewport width when computing fit-width zoom.
pub const FIT_WIDTH_HORIZONTAL_PADDING: f32 = 32.0;
/// Minimum display scale factor considered for rasterization.
pub const MIN_SCALE_FACTOR: f32 = 1.0;
/// Maximum display scale factor considered for rasterization.
pub const MAX_SCALE_FACTOR: f32 = 3.0;
/// Maximum rasterized bitmap edge length in physical pixels.
pub const MAX_RASTER_EDGE_PX: f32 = 4096.0;
/// Standard PDF base resolution in dots per inch.
pub const BASE_PDF_DPI: f32 = 72.0;

/// Vertical scrollbar thumb placement within a viewport.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ScrollbarGeometry {
    /// Top offset of the thumb in logical pixels from the viewport top.
    pub thumb_top: f32,
    /// Height of the thumb in logical pixels.
    pub thumb_height: f32,
}

/// Clamps a zoom percentage into `MIN_ZOOM..=MAX_ZOOM`.
#[must_use]
pub fn clamp_zoom(pct: u32) -> u32 {
    pct.clamp(MIN_ZOOM, MAX_ZOOM)
}

/// Computes the effective render DPI given a base DPI (e.g. `72.0`), zoom
/// percentage, and display scale factor.
///
/// Non-finite or non-positive `base_dpi` falls back to [`BASE_PDF_DPI`],
/// `zoom_pct` is clamped to `MIN_ZOOM..=MAX_ZOOM`, and `scale_factor` is
/// clamped to `MIN_SCALE_FACTOR..=MAX_SCALE_FACTOR`.
#[must_use]
pub fn effective_render_dpi(base_dpi: f32, zoom_pct: u32, scale_factor: f32) -> f32 {
    let base = if base_dpi.is_finite() && base_dpi > 0.0 {
        base_dpi
    } else {
        BASE_PDF_DPI
    };
    let scale = if scale_factor.is_finite() {
        scale_factor.clamp(MIN_SCALE_FACTOR, MAX_SCALE_FACTOR)
    } else {
        MIN_SCALE_FACTOR
    };
    let zoom = clamp_zoom(zoom_pct) as f32 / 100.0;
    base * zoom * scale
}

/// Computes the zoom percentage that fits a page width into `viewport_w` with
/// horizontal margin, clamped to `MIN_ZOOM..=MAX_ZOOM`.
#[must_use]
pub fn fit_width_zoom(viewport_w: f32) -> u32 {
    if !viewport_w.is_finite() {
        return 100;
    }
    let usable = (viewport_w - FIT_WIDTH_HORIZONTAL_PADDING).max(1.0);
    let pct = (usable / PAGE_BASE_WIDTH * 100.0).round();
    clamp_zoom(pct.clamp(0.0, MAX_ZOOM as f32) as u32)
}

/// Computes the Retina-aware raster width in physical pixels for a page while
/// clamping the display scale to `1.0..=3.0` and keeping the longer edge within
/// `4096px`.
#[must_use]
pub fn retina_page_width_px(logical_w: f32, logical_h: f32, scale_factor: f32) -> u32 {
    let scale = if scale_factor.is_finite() {
        scale_factor.clamp(MIN_SCALE_FACTOR, MAX_SCALE_FACTOR)
    } else {
        MIN_SCALE_FACTOR
    };
    let safe_w = if logical_w.is_finite() {
        logical_w.max(1.0)
    } else {
        1.0
    };
    let safe_h = if logical_h.is_finite() {
        logical_h.max(1.0)
    } else {
        1.0
    };
    let aspect_cap = MAX_RASTER_EDGE_PX * (safe_w / safe_h).min(1.0);
    page_lod_width(safe_w, scale)
        .min(aspect_cap.max(1.0) as u32)
        .max(1)
}

/// Computes the inclusive `+-1` prefetch window `(keep_start, keep_end)` around
/// the currently visible pages, bounded by `page_count`.
#[must_use]
pub fn keep_window(visible_pages: &[u32], page_count: u32) -> Option<(u32, u32)> {
    if visible_pages.is_empty() || page_count == 0 {
        return None;
    }
    let max_page = page_count.saturating_sub(1);
    let first_visible = visible_pages.iter().copied().min()?.min(max_page);
    let last_visible = visible_pages.iter().copied().max()?.min(max_page);
    let keep_start = first_visible.saturating_sub(1);
    let keep_end = last_visible.saturating_add(1).min(max_page);
    Some((keep_start, keep_end))
}

/// Computes the inclusive retention window for fallback bitmaps around `keep`.
#[must_use]
pub fn last_rendered_retain_window(keep: Option<(u32, u32)>) -> Option<(u32, u32)> {
    keep.map(|(start, end)| (start.saturating_sub(2), end.saturating_add(2)))
}

/// Lowest and highest scroll offsets for the pages `start..end`.
#[must_use]
pub fn scroll_limits(map: &Heightmap, start: u32, end: u32, viewport_h: f32) -> (f32, f32) {
    let low = map.line_start(start as usize);
    let high = (map.line_start(end as usize) - viewport_h).max(low);
    (low, high)
}

/// Applies a wheel delta (positive scrolls up). Scrolling down never moves
/// backwards, even when a page jump left the offset past `high`.
#[must_use]
pub fn scrolled(scroll_y: f32, delta: f32, low: f32, high: f32) -> f32 {
    if delta > 0.0 {
        (scroll_y - delta).max(low)
    } else {
        (scroll_y - delta).min(high).max(scroll_y)
    }
}

/// Clamps horizontal scroll offset, resetting to `0.0` when the page fits horizontally.
#[must_use]
pub fn clamp_scroll_x(scroll_x: f32, page_width: f32, viewport_w: f32) -> f32 {
    let limit = ((page_width - viewport_w) / 2.0).max(0.0);
    if limit == 0.0 {
        0.0
    } else {
        scroll_x.clamp(-limit, limit)
    }
}

/// Vertical scroll delta (positive scrolls up) for keyboard navigation.
#[must_use]
pub fn key_scroll_delta(key: &str, shift: bool, viewport_h: f32) -> Option<f32> {
    let page_step = (viewport_h * 0.85).max(80.0);
    match key {
        "pagedown" => Some(-page_step),
        "pageup" => Some(page_step),
        "space" => Some(if shift { page_step } else { -page_step }),
        "down" => Some(-80.0),
        "up" => Some(80.0),
        _ => None,
    }
}

/// Vertical scrollbar thumb geometry within the viewport, or `None` if all content fits.
#[must_use]
pub fn scrollbar_geometry(
    scroll_y: f32,
    low: f32,
    high: f32,
    viewport_h: f32,
) -> Option<ScrollbarGeometry> {
    let span = high - low;
    if span <= 0.0 || viewport_h <= 0.0 {
        return None;
    }
    let track_h = (viewport_h - 8.0).max(1.0);
    let thumb_height =
        ((viewport_h / (span + viewport_h)) * track_h).clamp(24.0_f32.min(track_h), track_h);
    let progress = ((scroll_y - low) / span).clamp(0.0, 1.0);
    Some(ScrollbarGeometry {
        thumb_top: 4.0 + progress * (track_h - thumb_height),
        thumb_height,
    })
}

/// Target of a PageUp/PageDown key, or `None` for other keys and at the ends.
#[must_use]
pub fn key_page(key: &str, page: u32, page_count: u32) -> Option<u32> {
    match key {
        "pageup" => page.checked_sub(1),
        "pagedown" => page.checked_add(1).filter(|&p| p < page_count),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn zoom_is_clamped_and_keys_step_pages() {
        assert_eq!(
            (clamp_zoom(0), clamp_zoom(100), clamp_zoom(999)),
            (MIN_ZOOM, 100, MAX_ZOOM)
        );
        assert_eq!(key_page("pageup", 0, 3), None);
        assert_eq!(key_page("pageup", 2, 3), Some(1));
        assert_eq!(key_page("pagedown", 1, 3), Some(2));
        assert_eq!(key_page("pagedown", 2, 3), None);
        assert_eq!(key_page("pagedown", 0, 0), None);
        assert_eq!(key_page("a", 1, 3), None);
    }

    #[test]
    fn effective_render_dpi_scales_and_clamps() {
        assert!((effective_render_dpi(72.0, 100, 1.0) - 72.0).abs() < 0.01);
        assert!((effective_render_dpi(72.0, 100, 2.0) - 144.0).abs() < 0.01);
        assert!((effective_render_dpi(72.0, 150, 2.0) - 216.0).abs() < 0.01);
        assert!((effective_render_dpi(72.0, 100, 0.5) - 72.0).abs() < 0.01);
        assert!((effective_render_dpi(72.0, 100, 5.0) - 216.0).abs() < 0.01);
        assert!((effective_render_dpi(72.0, 100, f32::NAN) - 72.0).abs() < 0.01);
        assert!((effective_render_dpi(0.0, 100, 2.0) - 144.0).abs() < 0.01);
        assert!((effective_render_dpi(f32::NAN, 100, 2.0) - 144.0).abs() < 0.01);
        assert!((effective_render_dpi(72.0, 0, 1.0) - 18.0).abs() < 0.01);
        assert!((effective_render_dpi(72.0, 999, 1.0) - 288.0).abs() < 0.01);
    }

    #[test]
    fn fit_width_zoom_computes_and_clamps_correctly() {
        assert_eq!(fit_width_zoom(632.0), 100);
        assert_eq!(fit_width_zoom(932.0), 150);
        assert_eq!(fit_width_zoom(40.0), MIN_ZOOM);
        assert_eq!(fit_width_zoom(0.0), MIN_ZOOM);
        assert_eq!(fit_width_zoom(4000.0), MAX_ZOOM);
        assert_eq!(fit_width_zoom(f32::NAN), 100);
    }

    #[test]
    fn retina_page_width_clamps_scale_and_max_edge() {
        assert_eq!(retina_page_width_px(600.0, 800.0, 2.0), 1200);
        assert_eq!(retina_page_width_px(600.0, 800.0, 0.5), 600);
        assert_eq!(retina_page_width_px(600.0, 800.0, 5.0), 1800);
        assert_eq!(retina_page_width_px(600.0, 800.0, f32::NAN), 600);
        assert_eq!(retina_page_width_px(2400.0, 3200.0, 2.0), 3072);
        assert_eq!(retina_page_width_px(3200.0, 2400.0, 3.0), 4096);
    }

    #[test]
    fn keep_window_and_eviction_bounds() {
        assert_eq!(keep_window(&[], 10), None);
        assert_eq!(keep_window(&[0], 0), None);
        assert_eq!(keep_window(&[0], 1), Some((0, 0)));
        assert_eq!(keep_window(&[0], 10), Some((0, 1)));
        assert_eq!(keep_window(&[5, 6], 10), Some((4, 7)));
        assert_eq!(keep_window(&[9], 10), Some((8, 9)));
        assert_eq!(keep_window(&[20], 10), Some((8, 9)));
        assert_eq!(last_rendered_retain_window(None), None);
        assert_eq!(last_rendered_retain_window(Some((0, 1))), Some((0, 3)));
        assert_eq!(last_rendered_retain_window(Some((4, 7))), Some((2, 9)));
    }

    #[test]
    fn scrolling_respects_limits() {
        let mut map = Heightmap::new(100.0);
        map.set_line_count(4);
        assert_eq!(scroll_limits(&map, 0, 4, 150.0), (0.0, 250.0));
        assert_eq!(scroll_limits(&map, 2, 3, 150.0), (200.0, 200.0));
        assert_eq!(scrolled(10.0, 40.0, 0.0, 250.0), 0.0);
        assert_eq!(scrolled(240.0, -40.0, 0.0, 250.0), 250.0);
        assert_eq!(scrolled(100.0, -40.0, 0.0, 250.0), 140.0);
        assert_eq!(scrolled(300.0, -40.0, 0.0, 250.0), 300.0);
        assert_eq!(scrolled(300.0, 40.0, 0.0, 250.0), 260.0);
    }

    #[test]
    fn horizontal_scroll_and_scrollbar_geometry() {
        assert_eq!(clamp_scroll_x(50.0, 600.0, 800.0), 0.0);
        assert_eq!(clamp_scroll_x(120.0, 1000.0, 800.0), 100.0);
        assert_eq!(clamp_scroll_x(-120.0, 1000.0, 800.0), -100.0);
        assert_eq!(scrollbar_geometry(0.0, 0.0, 0.0, 600.0), None);
        let geom = scrollbar_geometry(0.0, 0.0, 1200.0, 600.0);
        assert!(geom.is_some());
        if let Some(ScrollbarGeometry {
            thumb_top,
            thumb_height,
        }) = geom
        {
            assert!((thumb_top - 4.0).abs() < 0.01);
            assert!((24.0..600.0).contains(&thumb_height));
        }
        assert_eq!(key_scroll_delta("down", false, 600.0), Some(-80.0));
        assert_eq!(key_scroll_delta("up", false, 600.0), Some(80.0));
        assert_eq!(key_scroll_delta("space", false, 600.0), Some(-510.0));
        assert_eq!(key_scroll_delta("space", true, 600.0), Some(510.0));
    }
}
