package lasso

import "core:math"

// local_point_from_window converts a window-pixel position to a local sample:
// the bounds origin is subtracted first, the result rounds to nearest with
// ties away from zero and saturates to i32. Non-finite inputs (or a
// difference that overflows to non-finite) are rejected. Nothing clips to the
// viewport.
local_point_from_window :: proc(x, y, origin_x, origin_y: f64) -> (p: Point, ok: bool) {
	px, okx := round_saturate(x - origin_x)
	py, oky := round_saturate(y - origin_y)
	if !okx || !oky {
		return {}, false
	}
	return Point{px, py}, true
}

@(private)
round_saturate :: proc(v: f64) -> (i32, bool) {
	if math.is_nan(v) || math.is_inf(v) {
		return 0, false
	}
	// Half away from zero without x+0.5 (which misrounds 0.49999999999999994
	// and large odd values): v - trunc(v) is exact for every double.
	r := math.trunc(v)
	frac := v - r
	if frac >= 0.5 {
		r += 1
	} else if frac <= -0.5 {
		r -= 1
	}
	if r >= 2147483647.0 {
		return max(i32), true
	}
	if r <= -2147483648.0 {
		return min(i32), true
	}
	return i32(r), true
}

// local_point_from_integers subtracts exactly in i128 (never through floats)
// and saturates to i32.
local_point_from_integers :: proc(x, y, origin_x, origin_y: i64) -> Point {
	return Point{saturate_i128(i128(x) - i128(origin_x)), saturate_i128(i128(y) - i128(origin_y))}
}

@(private)
saturate_i128 :: proc(v: i128) -> i32 {
	if v > i128(max(i32)) {
		return max(i32)
	}
	if v < i128(min(i32)) {
		return min(i32)
	}
	return i32(v)
}
