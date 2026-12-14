#+build darwin
// geometry.odin: pure geometry of the embeddable PDF reader.
//
// Port of the helpers of crates/emaki-pdf-gpui/src/reader_view.rs and overlay.rs at emaki
// 6937479 (see design.md "Reviewed state and geometry invariants"). Nothing here allocates
// except `build_map`, and nothing touches Metal. Every f32 operation is evaluated in binary32
// in source order; Rust f32::max/min semantics (a single NaN selects the numeric operand)
// are reproduced by `fmax` and `fmin`.
package pdf_reader

import "base:runtime"
import hm "../heightmap"
import page "../page"
import vp "../pdf_viewport"

// Logical page width at 100 percent, the gap that belongs to every slot, and the fixed
// thumbnail edge, all as in the Rust reader.
PAGE_BASE_WIDTH :: vp.PAGE_BASE_WIDTH
PAGE_GAP :: vp.PAGE_GAP
FALLBACK_PAGE_HEIGHT :: f32(800)
THUMBNAIL_WIDTH :: u32(120)
PIXELS_PER_LINE :: f32(40)
MAX_RASTER_EDGE :: f32(4096)
DEFAULT_ZOOM :: u32(100)

// Page rectangle in logical points, top-left origin, y down. Same layout as the viewport
// helper's Bounds so `vp.page_bounds_for` returns it directly.
Rect :: vp.Bounds

Layout :: enum u8 {
	Continuous,
	Single,
}

Tool :: enum u8 {
	Browse,
	Text_Drag,
	Lasso,
}

Scroll_Dir :: enum u8 {
	Up,
	Down,
}

Scroll_Unit :: enum u8 {
	Pixels,
	Lines,
}

Error :: enum u8 {
	None,
	Bad_Input, // invalid argument or nonfinite value
	Bad_Geometry, // derived geometry is not finite
	Released, // the reader is inert
	Allocation, // an allocator refused
	Overflow, // a count or size does not fit
	Metal, // device mismatch or a Metal object could not be created
	Paths, // gekko paths painter rejected the input
	Text, // gekko text painter rejected the input
	Cache, // the cache refused a request
	Injected, // test hook
}

error_from_resource :: proc "contextless" (r: page.Resource_Error) -> Error {
	switch r {
	case .None:
		return .None
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Allocation
	}
	return .Allocation
}

// ---------------------------------------------------------------------------
// Rust f32 primitives

@(private)
finite :: #force_inline proc "contextless" (x: f32) -> bool {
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
	return a if a > b else b
}

// Rust `f32 as u32`: NaN and negatives give 0, overflow saturates.
@(private)
trunc_u32 :: #force_inline proc "contextless" (x: f32) -> u32 {
	if !(x > 0) {
		return 0
	}
	if x >= f32(4294967296.0) {
		return max(u32)
	}
	return u32(x)
}

// ---------------------------------------------------------------------------
// Ranges

// For the input [start, end) set hi = min(end, count) and lo = min(start, hi). An empty
// result keeps lo as a sentinel (possibly count itself); it is never a current page.
normalize_range :: proc "contextless" (start, end, count: u32) -> (lo, hi: u32) {
	hi = min(end, count)
	lo = min(start, hi)
	return
}

in_range :: #force_inline proc "contextless" (p, lo, hi: u32) -> bool {
	return p >= lo && p < hi
}

// ---------------------------------------------------------------------------
// Heightmap

// Unrounded slot height before the lower bound of one: base height scaled by zoom plus the
// gap. Base is 600 * h / w, or the fallback for absent metadata and a nonpositive width.
raw_slot_height :: proc "contextless" (zoom: u32, meta: page.Page_Meta, present: bool) -> f32 {
	base := FALLBACK_PAGE_HEIGHT
	if present && meta.width > 0 {
		base = 600 * meta.height / meta.width
	}
	return base * f32(zoom) / 100 + 16
}

// Build into private storage. Even a failed prefix allocation must
// preserve the current map, zoom and scroll position.
build_map :: proc(source: page.Page_Source, count, zoom: u32, allocator: runtime.Allocator) -> (m: hm.Heightmap, err: Error) {
	updates: []f32
	if count > 0 {
		buf, aerr := make([]f32, int(count), allocator)
		if aerr != .None {
			return {}, .Allocation
		}
		updates = buf
	}
	defer delete(updates, allocator)
	for i in 0 ..< count {
		meta, present := page.page_source_page_meta(source, i)
		raw := raw_slot_height(zoom, meta, present)
		if !finite(raw) {
			return {}, .Bad_Geometry
		}
		updates[i] = fmax(raw, 1)
	}
	if !hm.try_init_heights(&m, 1, updates, allocator) {
		return {}, .Allocation
	}
	// Many large finite slots can overflow the prefix sum. Reject it before publication.
	if !finite(hm.total_height(&m)) {
		hm.destroy(&m)
		return {}, .Bad_Geometry
	}
	return m, .None
}

// Slot start including the one past the last page. Pages are bounded by u32, so the
// successor never wraps in uint.
slot_start :: #force_inline proc(m: ^hm.Heightmap, p: u32) -> f32 {
	return hm.line_start(m, uint(p))
}

// The pages [first, end) whose slot meets [scroll, scroll + height). Empty map or a
// nonpositive height give [0, 0). End is N when the window reaches the total height, else
// the line at the window end (excluded when its slot starts at or after that end).
visible_pages :: proc(m: ^hm.Heightmap, scroll_y, viewport_h: f32) -> (first, end: u32) {
	n := hm.line_count(m)
	if n == 0 || viewport_h <= 0 {
		return 0, 0
	}
	y := fmax(scroll_y, 0)
	total := hm.total_height(m)
	t := y + viewport_h
	if total < t || t != t {
		t = total
	}
	line0, _ := hm.line_at_height(m, y)
	end_line: uint
	if t >= total {
		end_line = n
	} else {
		j, _ := hm.line_at_height(m, t)
		end_line = j if hm.line_start(m, j) >= t else j + 1
	}
	end_line = max(end_line, line0)
	end_line = min(end_line, n)
	return u32(line0), u32(end_line)
}

// Page rectangle inside the reader rectangle `view`: width 600 * zoom / 100, height of the
// slot without its gap, centered horizontally, top at view.y + (S(p) - scroll_y).
page_rect :: proc(m: ^hm.Heightmap, zoom: u32, scroll_y: f32, p: u32, view: Rect) -> Rect {
	return vp.page_bounds_for(m, zoom, 0, scroll_y, p, view)
}

rect_contains :: #force_inline proc "contextless" (r: Rect, p: [2]f32) -> bool {
	return p.x >= r.x && p.x < r.x + r.width && p.y >= r.y && p.y < r.y + r.height
}

// Full-page width in device pixels: min(page_lod_width(w, scale), trunc(max(cap, 1))) where
// cap is 4096 * w / h for a portrait page and 4096 otherwise. The reader multiplies before
// dividing, unlike retina_page_width_px.
lod_pixels :: proc "contextless" (w, h, scale: f32) -> u32 {
	cap_px := MAX_RASTER_EDGE
	if h > w {
		cap_px = MAX_RASTER_EDGE * w / h
	}
	return min(vp.page_lod_width(w, scale), trunc_u32(fmax(cap_px, 1)))
}

// ---------------------------------------------------------------------------
// Selection polygon and colors

// min/min, max/min, max/max, min/max, independent of the order of the endpoints.
drag_rect_polygon :: proc "contextless" (a, b: page.Norm_Pt) -> [4]page.Norm_Pt {
	x0, x1 := min(a.x, b.x), max(a.x, b.x)
	y0, y1 := min(a.y, b.y), max(a.y, b.y)
	return {{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}}
}

// Straight RGBA from HSLA with the gpui formula (hue in turns).
hsla_to_rgba :: proc "contextless" (h, s, l, a: f32) -> [4]f32 {
	h6 := h * 6
	c := (1 - abs(2 * l - 1)) * s
	k := h6 - 2 * f32(i32(h6 / 2))
	x := c * (1 - abs(k - 1))
	m := l - c / 2
	cm := c + m
	xm := x + m
	switch i32(h6) {
	case 0:
		return {cm, xm, m, a}
	case 1:
		return {xm, cm, m, a}
	case 2:
		return {m, cm, xm, a}
	case 3:
		return {m, xm, cm, a}
	case 4:
		return {xm, m, cm, a}
	}
	return {cm, m, xm, a}
}

SELECTION_FILL :: proc "contextless" () -> [4]f32 {
	return hsla_to_rgba(0.58, 0.8, 0.5, 0.3)
}

SELECTION_STROKE :: proc "contextless" () -> [4]f32 {
	return hsla_to_rgba(0.58, 0.8, 0.5, 0.9)
}

// Truncate 255 * component and divide again, as gpui's rgba(u32) does.
quantize_color :: proc "contextless" (c: [4]f32) -> [4]f32 {
	return {f32(u32(c[0] * 255)) / 255, f32(u32(c[1] * 255)) / 255, f32(u32(c[2] * 255)) / 255, f32(u32(c[3] * 255)) / 255}
}

color_valid :: proc "contextless" (c: [4]f32) -> bool {
	for v in c {
		if !(v >= 0 && v <= 1) {
			return false
		}
	}
	return true
}
