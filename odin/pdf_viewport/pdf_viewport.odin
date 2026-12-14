// Package pdf_viewport ports the pure PDF viewport math of emaki-pdf-gpui
// (`viewport.rs` and `page_lod_width` at emaki 6937479) plus the pure Bukko
// consumer helpers (`pdf_render.rs` at bukko de61b84).
//
// Contract (see design.md):
//   * Every f32 operation is evaluated in binary32 in the written order. Odin
//     does not enable fast-math or reassociation here; no fused multiply-add is
//     written explicitly.
//   * Rust f32::min/max/clamp/round/ceil and `as` casts are reproduced by the
//     private helpers below (single NaN selects the numeric operand; signed
//     zero ties follow the aarch64 fmaxnm/fminnm instructions the Rust target
//     uses: max prefers +0, min prefers -0).
//   * Nothing here allocates, retains a borrowed argument, or mutates the
//     heightmap. Heightmap queries are O(log(B+1)) for B sparse entries.
//   * Optional results are (payload, ok). On absence the payload is zero.
package pdf_viewport

import "../heightmap"

// ---------------------------------------------------------------------------
// Constants

PAGE_BASE_WIDTH: f32 : 600
PAGE_GAP: f32 : 16
MIN_ZOOM: u32 : 25
MAX_ZOOM: u32 : 400
ZOOM_STEP: u32 : 25
FIT_WIDTH_HORIZONTAL_PADDING: f32 : 32
MIN_SCALE_FACTOR: f32 : 1
MAX_SCALE_FACTOR: f32 : 3
MAX_RASTER_EDGE_PX: f32 : 4096
BASE_PDF_DPI: f32 : 72

// 2^32 as binary32: smallest value that saturates a float->u32 cast.
@(private)
U32_LIMIT :: f32(4294967296.0)

// 2^23: every binary32 of at least this magnitude is already integral.
@(private)
INTEGRAL_LIMIT :: f32(8388608.0)

// ---------------------------------------------------------------------------
// Types

ScrollbarGeometry :: struct {
	thumb_top, thumb_height: f32,
}

// Inclusive page window [first, last]. Endpoints are not required to be ordered
// when produced from arbitrary input to last_rendered_retain_window.
PageWindow :: struct {
	first, last: u32,
}

Bounds :: struct {
	x, y, width, height: f32,
}

// ---------------------------------------------------------------------------
// Rust f32 primitives

@(private)
is_finite :: #force_inline proc "contextless" (x: f32) -> bool {
	// NaN fails x == x; infinities exceed the largest finite value.
	return x == x && x - x == 0
}

// Rust f32::max.
@(private)
fmax :: #force_inline proc "contextless" (a, b: f32) -> f32 {
	if a != a {
		return b
	}
	if b != b {
		return a
	}
	if a == b {
		// Only differs for ±0: prefer +0 (aarch64 fmaxnm).
		return b if transmute(u32)a & 0x80000000 != 0 else a
	}
	return a if a > b else b
}

// Rust f32::min.
@(private)
fmin :: #force_inline proc "contextless" (a, b: f32) -> f32 {
	if a != a {
		return b
	}
	if b != b {
		return a
	}
	if a == b {
		// Only differs for ±0: prefer -0 (aarch64 fminnm).
		return a if transmute(u32)a & 0x80000000 != 0 else b
	}
	return a if a < b else b
}

// Rust f32::clamp (min <= max assumed by every caller; NaN input is preserved).
@(private)
fclamp :: #force_inline proc "contextless" (x, lo, hi: f32) -> f32 {
	r := x
	if r < lo {
		r = lo
	}
	if r > hi {
		r = hi
	}
	return r
}

// Rust `f32 as u32`: NaN and negatives (including -0) give 0, overflow saturates.
@(private)
sat_u32 :: #force_inline proc "contextless" (x: f32) -> u32 {
	if !(x > 0) {
		return 0
	}
	if x >= U32_LIMIT {
		return max(u32)
	}
	return u32(x)
}

// Rust f32::ceil. Exact: for |x| < 2^23 the truncation fits i32.
@(private)
fceil :: proc "contextless" (x: f32) -> f32 {
	if !(abs(x) < INTEGRAL_LIMIT) {
		return x // NaN, ±inf, already integral
	}
	if x == 0 {
		return x // preserves -0
	}
	t := f32(i32(x))
	if x > t {
		return t + 1
	}
	if t == 0 && x < 0 {
		return transmute(f32)u32(0x80000000) // ceil(-0.x) == -0
	}
	return t
}

// Rust f32::round: halfway cases away from zero. x - trunc(x) is exact.
@(private)
fround :: proc "contextless" (x: f32) -> f32 {
	if !(abs(x) < INTEGRAL_LIMIT) {
		return x
	}
	t := f32(i32(x))
	d := x - t
	if d >= 0.5 {
		return t + 1
	}
	if d <= -0.5 {
		return t - 1
	}
	if t == 0 {
		// Rust round keeps the sign: round(-0.3) == -0.
		return transmute(f32)(transmute(u32)x & 0x80000000)
	}
	return t
}

@(private)
sanitize_scale :: #force_inline proc "contextless" (scale_factor: f32) -> f32 {
	if is_finite(scale_factor) {
		return fclamp(scale_factor, MIN_SCALE_FACTOR, MAX_SCALE_FACTOR)
	}
	return MIN_SCALE_FACTOR
}

// ---------------------------------------------------------------------------
// Zoom and rasterization

clamp_zoom :: proc "contextless" (pct: u32) -> u32 {
	return min(max(pct, MIN_ZOOM), MAX_ZOOM)
}

effective_render_dpi :: proc "contextless" (base_dpi: f32, zoom_pct: u32, scale_factor: f32) -> f32 {
	base := base_dpi if is_finite(base_dpi) && base_dpi > 0 else BASE_PDF_DPI
	scale := sanitize_scale(scale_factor)
	zoom := f32(clamp_zoom(zoom_pct)) / 100
	return (base * zoom) * scale
}

fit_width_zoom :: proc "contextless" (viewport_w: f32) -> u32 {
	if !is_finite(viewport_w) {
		return 100
	}
	usable := fmax(viewport_w - FIT_WIDTH_HORIZONTAL_PADDING, 1)
	pct := fround((usable / PAGE_BASE_WIDTH) * 100)
	return clamp_zoom(sat_u32(fclamp(pct, 0, f32(MAX_ZOOM))))
}

// page_lod_width mirrors reader_view.rs: raw inputs are not sanitized.
page_lod_width :: proc "contextless" (display_w, scale: f32) -> u32 {
	return sat_u32(fclamp(fceil(display_w * scale), 1, 4096))
}

retina_page_width_px :: proc "contextless" (logical_w, logical_h, scale_factor: f32) -> u32 {
	scale := sanitize_scale(scale_factor)
	safe_w := fmax(logical_w, 1) if is_finite(logical_w) else 1
	safe_h := fmax(logical_h, 1) if is_finite(logical_h) else 1
	aspect_cap := MAX_RASTER_EDGE_PX * fmin(safe_w / safe_h, 1)
	return max(min(page_lod_width(safe_w, scale), sat_u32(fmax(aspect_cap, 1))), 1)
}

// ---------------------------------------------------------------------------
// Page windows

// keep_window returns the inclusive +-1 prefetch window around visible_pages,
// bounded by page_count. Single pass, no allocation. Absent when the slice is
// empty or page_count is zero.
keep_window :: proc "contextless" (visible_pages: []u32, page_count: u32) -> (window: PageWindow, ok: bool) {
	if len(visible_pages) == 0 || page_count == 0 {
		return {}, false
	}
	m := page_count - 1
	lo := min(visible_pages[0], m)
	hi := lo
	for p in visible_pages[1:] {
		c := min(p, m)
		lo = min(lo, c)
		hi = max(hi, c)
	}
	first := lo - 1 if lo > 0 else 0
	last := m if hi >= m else hi + 1 // hi <= m < max(u32), so hi+1 cannot wrap
	return PageWindow{first, last}, true
}

// last_rendered_retain_window widens both endpoints by two with saturation.
// No document cap and no endpoint reordering is applied.
last_rendered_retain_window :: proc "contextless" (keep: PageWindow, has_keep: bool) -> (window: PageWindow, ok: bool) {
	if !has_keep {
		return {}, false
	}
	return PageWindow{sat_sub(keep.first, 2), sat_add(keep.last, 2)}, true
}

// should_prune_last_rendered: true iff the page lies outside the retention
// window derived from keep (or there is none). keep is the original window.
should_prune_last_rendered :: proc "contextless" (page: u32, keep: PageWindow, has_keep: bool) -> bool {
	w, ok := last_rendered_retain_window(keep, has_keep)
	if !ok {
		return true
	}
	return page < w.first || page > w.last
}

@(private)
sat_sub :: #force_inline proc "contextless" (a, b: u32) -> u32 {
	return a - b if a > b else 0
}

@(private)
sat_add :: #force_inline proc "contextless" (a, b: u32) -> u32 {
	return a + b if a <= max(u32) - b else max(u32)
}

key_page :: proc "contextless" (key: string, page, page_count: u32) -> (target: u32, ok: bool) {
	switch key {
	case "pageup":
		if page > 0 {
			return page - 1, true
		}
	case "pagedown":
		if page < max(u32) && page + 1 < page_count {
			return page + 1, true
		}
	}
	return 0, false
}

// ---------------------------------------------------------------------------
// Scrolling

// scroll_limits for the half-open page range [start, end). hm must be an
// initialized heightmap; it is only read.
scroll_limits :: proc(hm: ^heightmap.Heightmap, start, end: u32, viewport_h: f32) -> (low, high: f32) {
	low = heightmap.line_start(hm, uint(start))
	high = fmax(heightmap.line_start(hm, uint(end)) - viewport_h, low)
	return
}

scrolled :: proc "contextless" (scroll_y, delta, low, high: f32) -> f32 {
	if delta > 0 {
		return fmax(scroll_y - delta, low)
	}
	return fmax(fmin(scroll_y - delta, high), scroll_y)
}

clamp_scroll_x :: proc "contextless" (scroll_x, page_width, viewport_w: f32) -> f32 {
	limit := fmax((page_width - viewport_w) / 2, 0)
	if limit == 0 {
		return 0
	}
	return fclamp(scroll_x, -limit, limit)
}

key_scroll_delta :: proc "contextless" (key: string, shift: bool, viewport_h: f32) -> (delta: f32, ok: bool) {
	page_step := fmax(viewport_h * 0.85, 80)
	switch key {
	case "pagedown":
		return -page_step, true
	case "pageup":
		return page_step, true
	case "space":
		return page_step if shift else -page_step, true
	case "down":
		return -80, true
	case "up":
		return 80, true
	}
	return 0, false
}

scrollbar_geometry :: proc "contextless" (scroll_y, low, high, viewport_h: f32) -> (geometry: ScrollbarGeometry, ok: bool) {
	span := high - low
	if span <= 0 || viewport_h <= 0 {
		return {}, false
	}
	track_h := fmax(viewport_h - 8, 1)
	thumb_height := fclamp((viewport_h / (span + viewport_h)) * track_h, fmin(24, track_h), track_h)
	progress := fclamp((scroll_y - low) / span, 0, 1)
	return ScrollbarGeometry{4 + progress * (track_h - thumb_height), thumb_height}, true
}

// ---------------------------------------------------------------------------
// Bukko consumer helper

// page_bounds_for returns the page rectangle inside view for a page slot that
// includes the PAGE_GAP, at the given zoom percentage (not normalized).
page_bounds_for :: proc(
	hm: ^heightmap.Heightmap,
	zoom: u32,
	scroll_x, scroll_y: f32,
	page: u32,
	view: Bounds,
) -> Bounds {
	w := (PAGE_BASE_WIDTH * f32(zoom)) / 100
	h := fmax(heightmap.text_height(hm, uint(page)) - PAGE_GAP, 1)
	top := heightmap.line_start(hm, uint(page)) - scroll_y
	x := (view.x + (view.width - w) / 2) - clamp_scroll_x(scroll_x, w, view.width)
	return Bounds{x, view.y + top, w, h}
}
