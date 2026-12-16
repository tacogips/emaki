#+test
package video_pass_decisions

import "core:testing"

// Enumerate individual pixels independently of the interval implementation.
@(test)
axis_pixel_oracle :: proc(t: ^testing.T) {
	for target in i64(0)..=8 {
		for parent_lo in i64(0)..=target {
			for parent_hi in parent_lo..=target {
				for dest_lo in i64(-2)..=10 {
					for dest_hi in i64(-2)..=10 {
						first, last := i64(-1), i64(-1)
						for pixel in i64(0)..<target {
							if pixel >= parent_lo && pixel < parent_hi && pixel >= dest_lo && pixel < dest_hi {
								if first < 0 {first = pixel}
								last = pixel + 1
							}
						}
						got, ok := clip_axis({dest_lo, dest_hi}, {parent_lo, parent_hi}, target)
						want_ok := first >= 0
						testing.expect_value(t, ok, want_ok)
						if want_ok {
							testing.expect_value(t, got, Axis{first, last})
						} else {
							testing.expect_value(t, got, Axis{})
						}
					}
				}
			}
		}
	}
}
