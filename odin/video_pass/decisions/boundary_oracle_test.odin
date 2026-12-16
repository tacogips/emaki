#+test
package video_pass_decisions

import "core:testing"

// Fixed expectations include rejected inputs that the small pixel oracle cannot enumerate.
@(test)
axis_extreme_boundaries :: proc(t: ^testing.T) {
	Case :: struct { destination, parent: Axis, target: i64, expected: Axis, accepted: bool }
	cases := []Case{
		{{-4503599627370496, 1}, {0, 1}, 1, {0, 1}, true},
		{{16383, 4503599627370496}, {0, 16384}, 16384, {16383, 16384}, true},
		{{-4503599627370497, 1}, {0, 1}, 1, {}, false},
		{{0, 4503599627370497}, {0, 1}, 1, {}, false},
		{{-9223372036854775807 - 1, 1}, {0, 1}, 1, {}, false},
		{{0, 9223372036854775807}, {0, 1}, 1, {}, false},
		{{0, 1}, {-1, 1}, 1, {}, false},
		{{0, 1}, {1, 0}, 1, {}, false},
		{{0, 1}, {0, 1}, -1, {}, false},
		{{0, 1}, {0, 1}, 16385, {}, false},
		{{0, 1}, {0, 2}, 1, {}, false},
		{{0, 1}, {0, 16384}, 16384, {0, 1}, true},
		{{0, 1}, {0, 0}, 0, {}, false},
		{{1, 1}, {0, 2}, 2, {}, false},
		{{2, 1}, {0, 2}, 2, {}, false},
		{{0, 1}, {1, 2}, 2, {}, false},
	}
	for c in cases {
		actual, accepted := clip_axis(c.destination, c.parent, c.target)
		testing.expect_value(t, accepted, c.accepted)
		testing.expect_value(t, actual, c.expected)
	}
}

// Translating both intervals within the target must translate the result,
// including empty intersections and touching half-open endpoints.
@(test)
axis_translation_invariance :: proc(t: ^testing.T) {
	for dlo in -2 ..= 4 {
		for dhi in -2 ..= 4 {
			for plo in 0 ..= 4 {
				for phi in plo ..= 4 {
					original, ok := clip_axis({i64(dlo), i64(dhi)}, {i64(plo), i64(phi)}, 4)
					shifted, shifted_ok := clip_axis({i64(dlo + 3), i64(dhi + 3)}, {i64(plo + 3), i64(phi + 3)}, 7)
					testing.expect_value(t, shifted_ok, ok)
					if ok {
						testing.expect_value(t, shifted, Axis{original.lo + 3, original.hi + 3})
					} else {
						testing.expect_value(t, shifted, Axis{})
					}
				}
			}
		}
	}
}

// Enlarging the target alone cannot change clipping against the same parent.
@(test)
axis_target_extension :: proc(t: ^testing.T) {
	for dlo in -3 ..= 6 {
		for dhi in -3 ..= 6 {
			for plo in 0 ..= 4 {
				for phi in plo ..= 4 {
					original, ok := clip_axis({i64(dlo), i64(dhi)}, {i64(plo), i64(phi)}, 4)
					extended, extended_ok := clip_axis({i64(dlo), i64(dhi)}, {i64(plo), i64(phi)}, 16384)
					testing.expect_value(t, extended_ok, ok)
					testing.expect_value(t, extended, original)
				}
			}
		}
	}
}

// Intersection of valid in-target intervals is symmetric, including empty intervals.
@(test)
axis_intersection_symmetry :: proc(t: ^testing.T) {
	for a_lo in 0 ..= 5 {
		for a_hi in a_lo ..= 5 {
			for b_lo in 0 ..= 5 {
				for b_hi in b_lo ..= 5 {
					a, a_ok := clip_axis({i64(a_lo), i64(a_hi)}, {i64(b_lo), i64(b_hi)}, 5)
					b, b_ok := clip_axis({i64(b_lo), i64(b_hi)}, {i64(a_lo), i64(a_hi)}, 5)
					testing.expect_value(t, a_ok, b_ok)
					testing.expect_value(t, a, b)
				}
			}
		}
	}
}

// Applying nested parent clips sequentially must match their direct intersection.
@(test)
axis_nested_clips :: proc(t: ^testing.T) {
	for dlo in -1 ..= 5 {
		for dhi in -1 ..= 5 {
			for outer_lo in 0 ..= 4 {
				for outer_hi in outer_lo ..= 4 {
					for inner_lo in outer_lo ..= outer_hi {
						for inner_hi in inner_lo ..= outer_hi {
							destination := Axis{i64(dlo), i64(dhi)}
							outer := Axis{i64(outer_lo), i64(outer_hi)}
							inner := Axis{i64(inner_lo), i64(inner_hi)}
							first, first_ok := clip_axis(destination, outer, 4)
							direct, direct_ok := clip_axis(destination, inner, 4)
							sequential, sequential_ok := Axis{}, false
							if first_ok {sequential, sequential_ok = clip_axis(first, inner, 4)}
							testing.expect_value(t, sequential_ok, direct_ok)
							testing.expect_value(t, sequential, direct)
						}
					}
				}
			}
		}
	}
}
