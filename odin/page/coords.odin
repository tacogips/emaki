// Package page: page-space geometry, embed specs, the page-source contract, text
// search and lasso selection for Bukko (PDF and image pages).
//
// coords.odin: normalized page coordinates.
//
// A page is addressed in a 10000 x 10000 integer space (NORM_SCALE) whose origin is the
// top-left corner. Integer scale and overflow rules:
//   * Norm_Pt / Norm_Rect fields are u16, Px_Rect fields are u32.
//   * All pixel projections widen to u64 first. 65535 * (2^32-1) + 9999 < 2^48, so the
//     intermediate never overflows (proved in proofs/Verified.lean).
//   * For a well-formed rectangle (ordered, highs <= NORM_SCALE) both projected edges are
//     <= the pixel extent. For a malformed raw input the low edge keeps the low 32 bits of the
//     quotient (an explicit truncating cast), and only the high edge is clamped to the extent.
package page

import "core:math"
import "core:strconv"

NORM_SCALE :: u32(10_000)

Norm_Pt :: struct {
	x, y: u16,
}

Norm_Rect :: struct {
	x0, y0, x1, y1: u16,
}

Px_Rect :: struct {
	x0, y0, x1, y1: u32,
}

Coord_Error :: enum u8 {
	None,
	Non_Finite,
	Out_Of_Unit,
	Reversed,
}

// Ordered endpoints with both highs at most NORM_SCALE. Equality is allowed.
norm_rect_is_well_formed :: proc(r: Norm_Rect) -> bool {
	return r.x0 <= r.x1 && r.y0 <= r.y1 && u32(r.x1) <= NORM_SCALE && u32(r.y1) <= NORM_SCALE
}

// Well-formed with both comparisons strict (positive area).
norm_rect_has_area :: proc(r: Norm_Rect) -> bool {
	return r.x0 < r.x1 && r.y0 < r.y1 && u32(r.x1) <= NORM_SCALE && u32(r.y1) <= NORM_SCALE
}

// Componentwise extrema without clamping. Absent only for empty input.
norm_bounding_box :: proc(pts: []Norm_Pt) -> (box: Norm_Rect, ok: bool) {
	if len(pts) == 0 {
		return {}, false
	}
	box = Norm_Rect{pts[0].x, pts[0].y, pts[0].x, pts[0].y}
	for i in 1 ..< len(pts) {
		box.x0 = min(box.x0, pts[i].x)
		box.y0 = min(box.y0, pts[i].y)
		box.x1 = max(box.x1, pts[i].x)
		box.y1 = max(box.y1, pts[i].y)
	}
	return box, true
}

// floor(a * d / 10000). The cast to u32 truncates (low 32 bits) and only matters for raw
// inputs with a > 10000.
px_axis_low :: proc(a: u16, d: u32) -> u32 {
	return u32(u64(a) * u64(d) / u64(NORM_SCALE))
}

// min(d, ceil(b * d / 10000)).
px_axis_high :: proc(b: u16, d: u32) -> u32 {
	q := (u64(b) * u64(d) + u64(NORM_SCALE) - 1) / u64(NORM_SCALE)
	return u32(min(q, u64(d)))
}

// Project onto a width x height pixel surface. A zero extent maps to zero. A rectangle with
// positive area projects to at least one pixel on each positive axis.
norm_rect_to_px :: proc(r: Norm_Rect, width, height: u32) -> Px_Rect {
	return Px_Rect{px_axis_low(r.x0, width), px_axis_low(r.y0, height), px_axis_high(r.x1, width), px_axis_high(r.y1, height)}
}

finite_f32 :: proc(x: f32) -> bool {
	return x - x == 0
}

finite_f64 :: proc(x: f64) -> bool {
	return x - x == 0
}

local_axis :: proc(pos, size: f32) -> u16 {
	if !finite_f32(pos) || !finite_f32(size) || size <= 0 {
		return 0
	}
	// f32 division, then f32 multiplication, in this order. Division can overflow to +-inf.
	v := math.floor_f32((pos / size) * f32(NORM_SCALE))
	if v <= 0 {
		return 0
	}
	if v >= f32(NORM_SCALE) {
		return u16(NORM_SCALE)
	}
	return u16(v)
}

// Local surface point (in the same units as width and height) to a normalized point. Per
// axis: nonfinite position, nonfinite size or size <= 0 gives zero; the rest is clamped.
norm_pt_from_local :: proc(x, y, width, height: f32) -> Norm_Pt {
	return Norm_Pt{local_axis(x, width), local_axis(y, height)}
}

quantize_unit :: proc(v: f64, high: bool) -> u16 {
	s := v * f64(NORM_SCALE)
	n := math.round_f64(s)
	if abs(s - n) <= 1e-6 {
		return u16(n)
	}
	if high {
		return u16(math.ceil_f64(s))
	}
	return u16(math.floor_f64(s))
}

// Unit rectangle (f64 in [0,1]) to a normalized rectangle. Nonfinite, out-of-unit and
// reversed inputs are rejected. Lows are floored and highs ceiled unless within 1e-6 of an
// integer in scaled units, so equal fractional edges can widen to one unit.
norm_rect_from_unit :: proc(x0, y0, x1, y1: f64) -> (r: Norm_Rect, err: Coord_Error) {
	vals := [4]f64{x0, y0, x1, y1}
	for v in vals {
		if !finite_f64(v) {
			return {}, .Non_Finite
		}
	}
	for v in vals {
		if v < 0 || v > 1 {
			return {}, .Out_Of_Unit
		}
	}
	if x0 > x1 || y0 > y1 {
		return {}, .Reversed
	}
	return Norm_Rect{quantize_unit(x0, false), quantize_unit(y0, false), quantize_unit(x1, true), quantize_unit(y1, true)}, .None
}

// Format any u16 as `Q.RRRR` (quotient, dot, four zero-padded remainder digits) into a
// caller buffer of six bytes. The result borrows buf.
norm_format :: proc(v: u16, buf: ^[6]u8) -> string {
	q := v / 10000
	r := v % 10000
	buf[0] = '0' + u8(q)
	buf[1] = '.'
	buf[2] = '0' + u8(r / 1000)
	buf[3] = '0' + u8((r / 100) % 10)
	buf[4] = '0' + u8((r / 10) % 10)
	buf[5] = '0' + u8(r % 10)
	return string(buf[:])
}

// Rust f64 decimal syntax: [+-] (digits [. digits*] | . digits) [(e|E) [+-] digits], fully
// consumed. Rejects hex, underscores, whitespace and inf/nan spellings, and rejects any
// result that overflows to infinity. Underflow gives a (signed) zero.
parse_decimal_f64 :: proc(s: string) -> (v: f64, ok: bool) {
	n := len(s)
	i := 0
	if i < n && (s[i] == '+' || s[i] == '-') {
		i += 1
	}
	int_digits := 0
	for i < n && s[i] >= '0' && s[i] <= '9' {
		i += 1
		int_digits += 1
	}
	frac_digits := 0
	if i < n && s[i] == '.' {
		i += 1
		for i < n && s[i] >= '0' && s[i] <= '9' {
			i += 1
			frac_digits += 1
		}
	}
	if int_digits + frac_digits == 0 {
		return 0, false
	}
	if i < n && (s[i] == 'e' || s[i] == 'E') {
		i += 1
		if i < n && (s[i] == '+' || s[i] == '-') {
			i += 1
		}
		exp_digits := 0
		for i < n && s[i] >= '0' && s[i] <= '9' {
			i += 1
			exp_digits += 1
		}
		if exp_digits == 0 {
			return 0, false
		}
	}
	if i != n {
		return 0, false
	}
	parsed, parsed_ok := strconv.parse_f64(s)
	if !parsed_ok || !finite_f64(parsed) {
		return 0, false
	}
	return parsed, true
}
