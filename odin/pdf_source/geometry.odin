#+private
// geometry.odin: pure box, rotation and normalization arithmetic. No framework calls, so the
// same code is exercised by native tests and mirrored by proofs/Pdf.lean.
package pdf_source

import "core:math"
import page "../page"

// Layout-compatible with CGPoint, CGSize, CGRect and CGAffineTransform on 64-bit Darwin
// (CGFloat is f64). They cross the FFI boundary by value.
Point :: struct {
	x, y: f64,
}

Size :: struct {
	width, height: f64,
}

Rect :: struct {
	origin: Point,
	size:   Size,
}

Affine :: struct {
	a, b, c, d, tx, ty: f64,
}

// Lows and highs in the same coordinate space.
Bounds :: struct {
	x0, y0, x1, y1: f64,
}

IDENTITY :: Affine{1, 0, 0, 1, 0, 0}

finite :: proc(v: f64) -> bool {
	return page.finite_f64(v)
}

// Finite origin, positive finite size and finite, strictly ordered endpoints.
rect_valid :: proc(r: Rect) -> bool {
	if !finite(r.origin.x) || !finite(r.origin.y) || !finite(r.size.width) || !finite(r.size.height) {
		return false
	}
	if r.size.width <= 0 || r.size.height <= 0 {
		return false
	}
	x1 := r.origin.x + r.size.width
	y1 := r.origin.y + r.size.height
	return finite(x1) && finite(y1) && x1 > r.origin.x && y1 > r.origin.y
}

// Intersection by max of lows and min of highs. Absent when either input is unusable, the
// overlap has no positive extent on both axes, or the result cannot stay finite.
rect_intersect :: proc(a, b: Rect) -> (r: Rect, ok: bool) {
	if !rect_valid(a) || !rect_valid(b) {
		return {}, false
	}
	x0 := max(a.origin.x, b.origin.x)
	y0 := max(a.origin.y, b.origin.y)
	x1 := min(a.origin.x + a.size.width, b.origin.x + b.size.width)
	y1 := min(a.origin.y + a.size.height, b.origin.y + b.size.height)
	if !(x1 > x0) || !(y1 > y0) {
		return {}, false
	}
	out := Rect{Point{x0, y0}, Size{x1 - x0, y1 - y0}}
	if !rect_valid(out) {
		return {}, false
	}
	return out, true
}

Box_Kind :: enum i32 {
	Media = 0,
	Crop  = 1,
}

// CropBox limited to the MediaBox when that has positive area, else the MediaBox itself
// (which the caller still validates).
select_box :: proc(crop, media: Rect) -> (kind: Box_Kind, box: Rect) {
	if overlap, ok := rect_intersect(crop, media); ok {
		return .Crop, overlap
	}
	return .Media, media
}

// Rotation reduced modulo 360 into [0, 360). Quarter turns only.
normalize_rotation :: proc(angle: i32) -> (deg: i32, quarter: bool) {
	n := ((i64(angle) % 360) + 360) % 360
	return i32(n), n % 90 == 0
}

// Displayed size in points, promoted from the f32 metadata. Both must stay finite and
// positive after narrowing to f32.
display_size :: proc(box: Rect, rotation: i32) -> (w, h: f32, ok: bool) {
	if !rect_valid(box) {
		return 0, 0, false
	}
	deg, quarter := normalize_rotation(rotation)
	if !quarter {
		return 0, 0, false
	}
	bw, bh := box.size.width, box.size.height
	if deg == 90 || deg == 270 {
		bw, bh = bh, bw
	}
	fw, fh := f32(bw), f32(bh)
	if !page.finite_f32(fw) || !page.finite_f32(fh) || !(fw > 0) || !(fh > 0) {
		return 0, 0, false
	}
	return fw, fh, true
}

affine_apply :: proc(t: Affine, x, y: f64) -> (f64, f64) {
	return t.a * x + t.c * y + t.tx, t.b * x + t.d * y + t.ty
}

affine_finite :: proc(t: Affine) -> bool {
	return finite(t.a) && finite(t.b) && finite(t.c) && finite(t.d) && finite(t.tx) && finite(t.ty)
}

affine_det :: proc(t: Affine) -> f64 {
	return t.a * t.d - t.b * t.c
}

// Finite entries and a finite nonzero determinant.
affine_invertible :: proc(t: Affine) -> bool {
	if !affine_finite(t) {
		return false
	}
	det := affine_det(t)
	return finite(det) && det != 0
}

affine_invert_point :: proc(t: Affine, x, y: f64) -> (f64, f64, bool) {
	if !affine_invertible(t) {
		return 0, 0, false
	}
	det := affine_det(t)
	px, py := x - t.tx, y - t.ty
	ox := (t.d * px - t.c * py) / det
	oy := (t.a * py - t.b * px) / det
	if !finite(ox) || !finite(oy) {
		return 0, 0, false
	}
	return ox, oy, true
}

// Apply m first, then c (PDF `cm`: the new CTM is M x CTM).
affine_concat :: proc(m, c: Affine) -> Affine {
	return Affine {
		a = m.a * c.a + m.b * c.c,
		b = m.a * c.b + m.b * c.d,
		c = m.c * c.a + m.d * c.c,
		d = m.c * c.b + m.d * c.d,
		tx = m.tx * c.a + m.ty * c.c + c.tx,
		ty = m.tx * c.b + m.ty * c.d + c.ty,
	}
}

// Bounds of the four corners of b mapped through t. All results must be finite.
bounds_through :: proc(t: Affine, b: Bounds) -> (out: Bounds, ok: bool) {
	xs := [4]f64{b.x0, b.x1, b.x1, b.x0}
	ys := [4]f64{b.y0, b.y0, b.y1, b.y1}
	for i in 0 ..< 4 {
		px, py := affine_apply(t, xs[i], ys[i])
		if !finite(px) || !finite(py) {
			return {}, false
		}
		if i == 0 {
			out = Bounds{px, py, px, py}
		} else {
			out.x0 = min(out.x0, px)
			out.y0 = min(out.y0, py)
			out.x1 = max(out.x1, px)
			out.y1 = max(out.y1, py)
		}
	}
	return out, true
}

// Scale to the 10000 grid: clamp, floor lows and ceil highs before the u16 conversion.
norm_axis :: proc(v, extent: f64, high: bool) -> u16 {
	scale := f64(page.NORM_SCALE)
	u := v / extent * scale
	if !finite(u) {
		return 0
	}
	u = clamp(u, 0, scale)
	if high {
		return u16(math.ceil(u))
	}
	return u16(math.floor(u))
}

// A page-space rectangle to the top-left-origin normalized rectangle of a w x h display.
// Transform the corners, take their bounds, flip y once, clip to the display and reject
// empty intersections.
norm_from_page :: proc(t: Affine, b: Bounds, w, h: f64) -> (r: page.Norm_Rect, ok: bool) {
	if !(w > 0) || !(h > 0) {
		return {}, false
	}
	mapped, mok := bounds_through(t, b)
	if !mok {
		return {}, false
	}
	x0 := max(mapped.x0, 0)
	x1 := min(mapped.x1, w)
	y0 := max(h - mapped.y1, 0)
	y1 := min(h - mapped.y0, h)
	if !(x1 > x0) || !(y1 > y0) {
		return {}, false
	}
	out := page.Norm_Rect{norm_axis(x0, w, false), norm_axis(y0, h, false), norm_axis(x1, w, true), norm_axis(y1, h, true)}
	if !page.norm_rect_has_area(out) {
		return {}, false
	}
	return out, true
}

// Inverse of the above for region selection: undo the normalization and the y flip, apply the
// inverse transform to all corners and clip the bounds to the effective PDF box.
page_from_norm :: proc(t: Affine, r: page.Norm_Rect, w, h: f64, box: Rect) -> (b: Bounds, ok: bool) {
	if !page.norm_rect_has_area(r) || !(w > 0) || !(h > 0) || !rect_valid(box) || !affine_invertible(t) {
		return {}, false
	}
	scale := f64(page.NORM_SCALE)
	dx0 := f64(r.x0) / scale * w
	dx1 := f64(r.x1) / scale * w
	// Top-left rows to bottom-left display coordinates.
	dy0 := h - f64(r.y1) / scale * h
	dy1 := h - f64(r.y0) / scale * h
	xs := [4]f64{dx0, dx1, dx1, dx0}
	ys := [4]f64{dy0, dy0, dy1, dy1}
	out: Bounds
	for i in 0 ..< 4 {
		px, py, iok := affine_invert_point(t, xs[i], ys[i])
		if !iok {
			return {}, false
		}
		if i == 0 {
			out = Bounds{px, py, px, py}
		} else {
			out.x0 = min(out.x0, px)
			out.y0 = min(out.y0, py)
			out.x1 = max(out.x1, px)
			out.y1 = max(out.y1, py)
		}
	}
	out.x0 = max(out.x0, box.origin.x)
	out.y0 = max(out.y0, box.origin.y)
	out.x1 = min(out.x1, box.origin.x + box.size.width)
	out.y1 = min(out.y1, box.origin.y + box.size.height)
	if !(out.x1 > out.x0) || !(out.y1 > out.y0) {
		return {}, false
	}
	return out, true
}
