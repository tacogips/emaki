#+test
package widgets

import "core:testing"

// A pixel center exactly on the upper edge is excluded. This checks that the
// independent center oracle distinguishes the intended rule from an inclusive
// upper-edge mutation, while also checking the real conversion for the witness.
@(test)
pixel_center_oracle_rejects_inclusive_upper_edge :: proc(t: ^testing.T) {
	for scale in 1..=2 {
		lo, hi: i64 = 0, 32/i64(scale)
		center: i64 = 32
		want := i64(scale)*lo <= center && center < i64(scale)*hi
		mutated := i64(scale)*lo <= center && center <= i64(scale)*hi
		actual := edge_to_pixel(lo, scale, 2) <= 0 && 0 < edge_to_pixel(hi, scale, 2)
		testing.expect(t, !want && mutated)
		testing.expect_value(t, actual, want)
	}
}

@(test)
pixel_edge_center_membership :: proc(t: ^testing.T) {
	// Compare against the pixel-center inequality, including negative edges,
	// exact half-pixel ties, target clipping, and both supported scales.
	for scale in 1..=2 {
		for tick in i64(-160)..=i64(800) {
			edge := edge_to_pixel(tick, scale, 8)
			for k in 0..<8 {
				got := edge <= k
				want := i64(scale)*tick <= 64*i64(k)+32
				testing.expect_value(t, got, want)
			}
		}
	}
}

@(test)
pixel_edge_extreme_bounds :: proc(t: ^testing.T) {
	for scale in 1..=2 {
		testing.expect_value(t, edge_to_pixel(-(1 << 23), scale, 16384), 0)
		testing.expect_value(t, edge_to_pixel(1 << 23, scale, 16384), 16384)
	}
}

@(test)
pixel_interval_matches_independent_center_test :: proc(t: ^testing.T) {
	// Include intervals touching or straddling both target boundaries, ties,
	// empty intervals, and a target much larger than the small exhaustive test.
	for scale in 1..=2 {
		for extent in ([?]int{1, 8, 16384}) {
			for boundary in ([?]i64{0, i64(extent)*64/i64(scale)}) {
				for lo_delta in i64(-65)..=i64(65) {
					lo := boundary + lo_delta
					for width in ([?]i64{0, 1, 31, 32, 63, 64, 65, 129}) {
						hi := lo + width
						left := edge_to_pixel(lo, scale, extent)
						right := edge_to_pixel(hi, scale, extent)
						testing.expect(t, left <= right)
						for k in ([?]int{0, 1, extent/2, extent-1}) {
							if k < 0 || k >= extent do continue
							center := 64*i64(k) + 32
							want := i64(scale)*lo <= center && center < i64(scale)*hi
							got := left <= k && k < right
							testing.expect_value(t, got, want)
						}
					}
				}
			}
		}
	}
}

@(test)
pixel_boxes_match_centers_and_preserve_separation :: proc(t: ^testing.T) {
	// Independent two-axis center inequalities, including empty and touching
	// boxes and boundaries that coincide only after conversion to pixels.
	for scale in 1..=2 {
		for x in i64(-33)..=i64(65) {
			for y in ([?]i64{-65, -32, 0, 31, 32, 63, 64, 129}) {
				for width in ([?]i64{0, 1, 32, 64, 129}) {
					for height in ([?]i64{0, 1, 32, 64, 129}) {
						left := edge_to_pixel(x, scale, 4)
						right := edge_to_pixel(x+width, scale, 4)
						top := edge_to_pixel(y, scale, 4)
						bottom := edge_to_pixel(y+height, scale, 4)
						for py in 0..<4 {
							for px in 0..<4 {
								cx, cy := 64*i64(px)+32, 64*i64(py)+32
								want := i64(scale)*x <= cx && cx < i64(scale)*(x+width) &&
									i64(scale)*y <= cy && cy < i64(scale)*(y+height)
								got := left <= px && px < right && top <= py && py < bottom
								testing.expect_value(t, got, want)
							}
						}
						// A second box beginning at or after this box's right edge
						// cannot share a pixel column with it.
						for gap in ([?]i64{0, 1, 31, 64}) {
							next_left := edge_to_pixel(x+width+gap, scale, 4)
							testing.expect(t, right <= next_left)
						}
					}
				}
			}
		}
	}
}
