// port.odin: fixed-point port geometry (port.rs). Pure value operations, no allocation.
package diagram

import "core:math"

// a + T((b - a) * pos / 10000) for each axis; pos is the quantized position 0..=10000 (or any
// u32, matching Rust).
lerp_span :: proc "contextless" (x1, y1, x2, y2: i64, pos_fp: u32) -> Fp_Pt {
	axis :: proc "contextless" (a, b: i64, pos: u32) -> i64 {
		return i64(i128(a) + (i128(b) - i128(a)) * i128(pos) / POS_SCALE)
	}
	return Fp_Pt{axis(x1, x2, pos_fp), axis(y1, y2, pos_fp)}
}

// Reflect about T(size / 2): 2 * T(size / 2) - value. Odd sizes truncate before reflection.
flip_local :: proc "contextless" (w, h: i64, flip_x, flip_y: bool, lx, ly: i64) -> Fp_Pt {
	axis :: proc "contextless" (size, value: i64, flip: bool) -> i64 {
		if flip {return i64(2 * i128(size / 2) - i128(value))}
		return value
	}
	return Fp_Pt{axis(w, lx, flip_x), axis(h, ly, flip_y)}
}

transform_port :: proc "contextless" (
	ex, ey, w, h, rot: i64,
	flip_x, flip_y: bool,
	lx, ly: i64,
) -> Fp_Pt {
	p := flip_local(w, h, flip_x, flip_y, lx, ly)
	cx := w / 2
	cy := h / 2
	dx := i128(p.x) - i128(cx)
	dy := i128(p.y) - i128(cy)
	c := i128(cos_fixed(rot))
	s := i128(sin_fixed(rot))
	return Fp_Pt {
		i64(i128(ex) + i128(cx) + (dx * c - dy * s) / TRIG_SCALE),
		i64(i128(ey) + i128(cy) + (dx * s + dy * c) / TRIG_SCALE),
	}
}

transform_dir :: proc "contextless" (dir, rot: i64, flip_x, flip_y: bool) -> i64 {
	d := i128(dir)
	if flip_x {d = 10_800_000 - d}
	if flip_y {d = -d}
	return i64(rem_euclid(d + i128(rot), FULL_CIRCLE))
}

// Local point for a world point, in f64: undo translation, rotation and flips in reverse order.
inverse_transform_f64 :: proc "contextless" (
	ex, ey, w, h, rot_deg: f64,
	flip_x, flip_y: bool,
	wx, wy: f64,
) -> (
	f64,
	f64,
) {
	cx := w / 2.0
	cy := h / 2.0
	rad := to_radians(rot_deg)
	s := math.sin(rad)
	c := math.cos(rad)
	x := wx - ex - cx
	y := wy - ey - cy
	dx := x * c + y * s
	dy := -x * s + y * c
	if flip_x {dx = -dx}
	if flip_y {dy = -dy}
	return cx + dx, cy + dy
}
