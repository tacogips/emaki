#+build darwin
#+test
package stream_composer

import "core:testing"

// Expected positions are calculated in quarter points, independently of the
// implementation's integer/fraction split. Include both sides of 2^63.
@(test)
scroll_points_wide_integer_quarters :: proc(t: ^testing.T) {
	Case :: struct {top: u64, fraction, delta: f64, expected: u64, remainder: f64}
	high :: u64(1) << 63
	cases := [?]Case{
		{high - 1, 0.25, 1.5, high, 0.75},
		{high, 0.25, -1.5, high - 2, 0.75},
		{high + 1, 0.75, -0.75, high + 1, 0},
		{high + 1, 0, -0.25, high, 0.75},
		{max(u64) - 1, 0.75, 0.25, max(u64), 0},
		{max(u64), 0.75, 0.5, max(u64), 0},
		{0, 0.25, -0.5, 0, 0},
	}
	for c in cases {
		position, fraction := scroll_points(c.top, c.fraction, c.delta)
		testing.expect_value(t, position, c.expected)
		testing.expect_value(t, fraction, c.remainder)
	}
}
