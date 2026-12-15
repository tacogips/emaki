package chart_interaction

import "core:math"

// Pure viewport arithmetic. proofs/Chart.lean states the same operations on naturals
// (resolve, window range, wheel and drag clamps); these procedures are the floating point
// versions the chart calls, kept free of chart state so tests can exercise them directly.

@(private)
finite64 :: proc "contextless" (x: f64) -> bool {
	return x - x == 0
}

// sanitize_max returns m when it is finite and positive and zero otherwise.
sanitize_max :: proc "contextless" (m: f64) -> f64 {
	if finite64(m) && m > 0 {
		return m
	}
	return 0
}

// content_width is max(W, N*m): the logical width of all buckets for a valid plot width
// W and a positive finite minimum slot width m (otherwise m counts as zero).
content_width :: proc "contextless" (n: int, plot_w: f64, min_slot: f64) -> f64 {
	w := sanitize_max(plot_w)
	if finite64(min_slot) && min_slot > 0 {
		return max(f64(n) * min_slot, w)
	}
	return w
}

// max_scroll is M = C - W, at least zero.
max_scroll_of :: proc "contextless" (n: int, plot_w: f64, min_slot: f64) -> f64 {
	w := sanitize_max(plot_w)
	return max(content_width(n, w, min_slot) - w, 0)
}

// resolve_offset: M when pinned, otherwise the offset clamped into [0, M]. A nonfinite
// unpinned offset resolves to zero.
resolve_offset :: proc "contextless" (pinned: bool, x, m: f64) -> f64 {
	mm := sanitize_max(m)
	if pinned {
		return mm
	}
	if !finite64(x) {
		return 0
	}
	return clamp(x, 0, mm)
}

// visible_range returns the global bucket interval [first, last) of slots of width s
// that intersect the viewport [x, x+w): first is the smallest i with (i+1)*s > x, last is
// the smallest i with i*s >= x+w, both clamped to [0, n]. Partial slots are included and
// touching slots excluded. The boundary comparisons are re-verified in f64 after the
// division estimate.
visible_range :: proc "contextless" (n: int, s, x, w: f64) -> (first, last: int) {
	if n <= 0 || !(s > 0) || !finite64(s) || !finite64(x) || !finite64(w) || !(w > 0) {
		return 0, 0
	}
	fe := math.floor(x / s)
	first = 0
	if fe > 0 {
		first = n if fe >= f64(n) else int(fe)
	}
	for first > 0 && f64(first) * s > x {
		first -= 1
	}
	for first < n && f64(first + 1) * s <= x {
		first += 1
	}
	end := x + w
	le := math.ceil(end / s)
	last = 0
	if le > 0 {
		last = n if le >= f64(n) else int(le)
	}
	for last > 0 && f64(last - 1) * s >= end {
		last -= 1
	}
	for last < n && f64(last) * s < end {
		last += 1
	}
	if last < first {
		last = first
	}
	return
}

// wheel_target applies a signed horizontal wheel delta: the viewport moves by -dx,
// clamped into [0, m].
wheel_target :: proc "contextless" (prev, dx, m: f64) -> f64 {
	return clamp(prev - dx, 0, sanitize_max(m))
}

// repin reports whether an unpinned offset is within PIN_EPSILON of M.
repin :: proc "contextless" (next, m: f64) -> bool {
	return sanitize_max(m) - next <= PIN_EPSILON
}

// Wheel unit conversion: lines count as 40 points, precise deltas are used directly.
wheel_units :: proc "contextless" (d: f64, lines: bool) -> f64 {
	if lines {
		return d * WHEEL_LINE
	}
	return d
}
