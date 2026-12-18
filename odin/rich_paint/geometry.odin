#+build darwin
package rich_paint

// Pure geometry shared by prepare, encode and the tests: half-open rectangle and pixel
// box intersection, the logical-edge to pixel mapping and the operation spans. Nothing
// here touches Metal or CoreText. Paint.lean proves the interval and span facts.

import "core:math"
import rl "../rich_layout"
import gpu "../../vendor/gekko/gpu"

finite64 :: proc "contextless" (v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

finite32 :: proc "contextless" (v: f32) -> bool {
	return finite64(f64(v))
}

// rect_valid_finite: every component and the far edges are finite (zero size allowed).
rect_finite :: proc(r: gpu.Rect) -> bool {
	return finite64(r.x) && finite64(r.y) && finite64(r.width) && finite64(r.height) && finite64(r.x + r.width) && finite64(r.y + r.height)
}

rect_empty :: proc(r: gpu.Rect) -> bool {
	return !(r.width > 0) || !(r.height > 0)
}

// rect_intersect is the half-open intersection; an empty result has zero size.
rect_intersect :: proc(a, b: gpu.Rect) -> gpu.Rect {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.width, b.x + b.width)
	y1 := min(a.y + a.height, b.y + b.height)
	if !(x1 > x0) || !(y1 > y0) {
		return gpu.Rect{x0, y0, 0, 0}
	}
	return gpu.Rect{x0, y0, x1 - x0, y1 - y0}
}

irect_to_rect :: proc(r: rl.IRect, origin: [2]f64) -> gpu.Rect {
	return gpu.Rect{f64(r.x) + origin.x, f64(r.y) + origin.y, f64(r.w), f64(r.h)}
}

// media_placement preserves the full slot while clipping its visible pixels.
// Invalid raw/published pairs are distinct from valid but invisible placements.
// The mask is already in window coordinates and includes the viewport and panel clips.
media_placement :: proc(raw, published: rl.IRect, origin: [2]f64, mask: gpu.Rect, logical: [2]f64, pixels: [2]int) -> (slot, clip: gpu.Rect, box: gpu.Pixel_Box, valid, visible: bool) {
	slot = irect_to_rect(raw, origin)
	p := irect_to_rect(published, origin)
	if !rect_finite(slot) || !rect_finite(p) || rect_empty(slot) || rect_empty(p) ||
	   p.x < slot.x || p.y < slot.y || p.x + p.width > slot.x + slot.width || p.y + p.height > slot.y + slot.height {
		return {}, {}, {}, false, false
	}
	if !rect_finite(mask) {
		return {}, {}, {}, false, false
	}
	clip = rect_intersect(rect_intersect(slot, p), mask)
	box, visible = rect_pixel_box(clip, logical.x, logical.y, pixels.x, pixels.y)
	return slot, clip, box, true, visible
}

view_rect_to_rect :: proc(r: rl.Rect, origin: [2]f64) -> gpu.Rect {
	return gpu.Rect{f64(r.x) + origin.x, f64(r.y) + origin.y, f64(r.w), f64(r.h)}
}

// box_empty: reversed or empty intervals never reach Metal.
box_empty :: proc(b: gpu.Pixel_Box) -> bool {
	return b.left >= b.right || b.top >= b.bottom
}

box_intersect :: proc(a, b: gpu.Pixel_Box) -> gpu.Pixel_Box {
	return gpu.Pixel_Box{max(a.left, b.left), max(a.top, b.top), min(a.right, b.right), min(a.bottom, b.bottom)}
}

// rect_pixel_box maps a logical rectangle to the half-open pixel box of its pixel
// centers inside the logical target {0, 0, lw, lh} using gpu.edge_to_pixel on each
// edge independently per axis, the exact rule of gpu.quad_pixel_box and of the
// Gekko sprite scissor. ok is false when the box is empty.
rect_pixel_box :: proc(r: gpu.Rect, lw, lh: f64, w, h: int) -> (box: gpu.Pixel_Box, ok: bool) {
	if !finite64(lw) || !finite64(lh) || !(lw > 0) || !(lh > 0) || w <= 0 || h <= 0 || !rect_finite(r) {
		return {}, false
	}
	if rect_empty(r) {
		return {}, false
	}
	left := max(r.x, 0.0)
	top := max(r.y, 0.0)
	right := min(r.x + r.width, lw)
	bottom := min(r.y + r.height, lh)
	if left >= right || top >= bottom {
		return {}, false
	}
	box = gpu.Pixel_Box {
		left   = gpu.edge_to_pixel(left, lw, w),
		top    = gpu.edge_to_pixel(top, lh, h),
		right  = gpu.edge_to_pixel(right, lw, w),
		bottom = gpu.edge_to_pixel(bottom, lh, h),
	}
	if box_empty(box) {
		return {}, false
	}
	return box, true
}

// Fractional pen phases per device pixel and axis. A glyph raster is keyed by phase so
// a pen at x.37 px is not drawn at x.0.
PHASES :: 4

// quantize_pen splits a device-pixel pen coordinate into the whole pixel the sprite is
// placed on and the phase the glyph is rasterized with. Phase PHASES rounds up into the
// next whole pixel.
quantize_pen :: proc(pen: f64) -> (whole: i64, phase: int) {
	base := math.floor(pen)
	q := int(math.floor((pen - base) * f64(PHASES) + 0.5))
	whole = i64(base)
	if q >= PHASES {
		whole += 1
		q = 0
	}
	return whole, q
}

// ---------------------------------------------------------------------------
// Operation spans

Op_Kind :: enum u8 {
	Quad,
	Sprite,
	Media,
}

// Span is a run of adjacent operations of one kind over contiguous per-kind slab indices.
Span :: struct {
	kind:         Op_Kind,
	first, count: int,
}

Op_Ref :: struct {
	kind:  Op_Kind,
	index: int,
}

// span_append records operation number `index` of `kind`. It extends the last span of
// this panel (index >= floor) only when that span has the same kind, ends exactly at
// `index` and holds fewer than `limit` operations; otherwise it starts a new span. The
// expansion of the spans is therefore the previous expansion followed by this operation.
span_append :: proc(spans: ^[dynamic]Span, floor: int, kind: Op_Kind, index: int, limit: int) -> bool {
	n := len(spans)
	if n > floor {
		last := &spans[n - 1]
		if last.kind == kind && last.first + last.count == index && last.count < limit {
			last.count += 1
			return true
		}
	}
	_, err := append(spans, Span{kind, index, 1})
	return err == nil
}

// span_expand appends the original operation sequence of spans[from:] to out.
span_expand :: proc(spans: []Span, out: ^[dynamic]Op_Ref) -> bool {
	for s in spans {
		for k in 0 ..< s.count {
			if _, err := append(out, Op_Ref{s.kind, s.first + k}); err != nil {
				return false
			}
		}
	}
	return true
}

// color_ok: straight normalized RGBA with NaN rejected.
color_ok :: proc(c: Color) -> bool {
	for v in c {
		if !(v >= 0 && v <= 1) {
			return false
		}
	}
	return true
}
