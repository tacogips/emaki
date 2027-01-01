#+build darwin
#+test
package emaki_source_editor

import "core:testing"
import gpu "../../vendor/gekko/gpu"

@(test)
gutter_fits_the_last_number :: proc(t: ^testing.T) {
	for tc in ([?]struct{lines: int, width: f64}{{1, 39}, {999, 39}, {1000, 48}, {100000, 66}}) {
		testing.expect_value(t, gutter_width(tc.lines, 9), tc.width)
	}
}

@(test)
place_by_hand :: proc(t: ^testing.T) {
	f := place({10, 20, 300, 200}, 30, 40, 500, 100, 2, false)
	testing.expect_value(t, f.strip, gpu.Rect{10, 20, 300, 30})
	testing.expect_value(t, f.gutter, gpu.Rect{10, 50, 40, 170})
	testing.expect_value(t, f.text, gpu.Rect{50, 50, 260, 170})
	testing.expect_value(t, f.max_x, 266.0)
	testing.expect_value(t, f.bounds, gpu.Rect{-48, 50, 770, 170})
}

@(test)
offset_stays_in_range :: proc(t: ^testing.T) {
	for tc in ([?]struct{offset, want: f64}{{-5, 0}, {900, 266}, {10.3, 10.5}}) {
		f := place({10, 20, 300, 200}, 30, 40, 500, tc.offset, 2, false)
		testing.expect_value(t, f.scroll_x, tc.want)
	}
	f := place({10, 20, 300, 200}, 30, 40, 500, 100, 2, true)
	testing.expect_value(t, f.scroll_x, 0.0)
	testing.expect_value(t, f.bounds, gpu.Rect{52, 50, 258, 170})
	fractional := place({0, 0, 260, 50}, 0, 0, 500.3, 900, 2, false)
	testing.expect_value(t, fractional.scroll_x, 266.0)
	empty := place({0, 0, 6, 5}, 7, 40, 500, 100, 1, false)
	testing.expect_value(t, empty.text, gpu.Rect{6, 5, 0, 0})
	testing.expect_value(t, empty.max_x, 0.0)
}

@(test)
reveal_moves_only_as_needed :: proc(t: ^testing.T) {
	testing.expect_value(t, reveal_x(500, 260, 0, 24), 264.0)
	testing.expect_value(t, reveal_x(100, 260, 90, 24), 76.0)
	testing.expect_value(t, reveal_x(200, 260, 90, 24), 90.0)
}

@(test)
press_keeps_its_owner :: proc(t: ^testing.T) {
	for started_in_strip in ([2]bool{true, false}) {
		owner: Press_Owner
		testing.expect_value(t, press_route(&owner, .Down, started_in_strip), started_in_strip)
		testing.expect(t, press_route(&owner, .Drag, !started_in_strip) == started_in_strip,
		               "drag keeps the original press owner")
		testing.expect_value(t, press_route(&owner, .Up, !started_in_strip), started_in_strip)
		testing.expect_value(t, owner, Press_Owner.None)
		testing.expect(t, !press_route(&owner, .Drag, true))
	}
}
