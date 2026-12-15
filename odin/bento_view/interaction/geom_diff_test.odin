#+test
package bento_interaction

// Independent differential tests for the device clip and scroll clamp. The oracle is the
// pixel-center predicate itself (pixel i is inside iff x0 <= (i+0.5)/scale < x1), written
// without device_edge, so a wrong rounding rule, a doubled scale or a missing clamp fails.
// Edges are dyadic so a + (b - a) == b exactly in f32.

import "core:testing"

@(private = "file")
center_inside :: proc(i: int, scale: f64, e0, e1: f32) -> bool {
	c := (f64(i) + 0.5) / scale
	return c >= f64(e0) && c < f64(e1)
}

@(test)
test_device_box_matches_pixel_center_predicate :: proc(t: ^testing.T) {
	edges := [?]f32{-3.25, -0.25, 0, 0.125, 0.25, 0.375, 0.5, 0.75, 1, 1.5, 2.5, 3.75, 7, 9.875, 20}
	scales := [?]f64{1, 2}
	W :: 12
	H :: 9
	for scale in scales {
		for a in edges {
			for b in edges {
				if !(b > a) {
					continue
				}
				r := Rect{a, a, b - a, b - a}
				box, ok := device_box(r, scale, W, H)
				// A nonempty x interval can still miss the entire target in y.
				any_pixel := false
				for j in 0 ..< H {
					for i in 0 ..< W {
						want := center_inside(i, scale, a, b) && center_inside(j, scale, a, b)
						any_pixel = any_pixel || want
						got := ok && i >= box.x0 && i < box.x1 && j >= box.y0 && j < box.y1
						testing.expectf(t, want == got, "scale=%v [%v,%v) pixel=(%d,%d)", scale, a, b, i, j)
					}
				}
				testing.expect_value(t, ok, any_pixel)
			}
		}
	}
}

@(test)
test_device_box_rejects_empty_and_degenerate :: proc(t: ^testing.T) {
	_, ok := device_box(Rect{1, 1, 0, 5}, 1, 10, 10)
	testing.expect(t, !ok)
	_, ok = device_box(Rect{1, 1, 5, -1}, 2, 10, 10)
	testing.expect(t, !ok)
	_, ok = device_box(Rect{1, 1, 5, 5}, 1, 0, 10)
	testing.expect(t, !ok)
	_, ok = device_box(Rect{50, 0, 5, 5}, 1, 10, 10)
	testing.expect(t, !ok)
	// Sliver [0.625, 0.875) at 1x contains no pixel center (0.5, 1.5).
	_, ok = device_box(Rect{0.625, 0, 0.25, 5}, 1, 10, 10)
	testing.expect(t, !ok)
}

@(test)
test_device_box_adjacent_clips_meet_without_overlap :: proc(t: ^testing.T) {
	scales := [?]f64{1, 2}
	splits := [?]f32{0.25, 1.25, 2.5, 4.125}
	for scale in scales {
		for split in splits {
			l, lok := device_box(Rect{0, 0, split, 4}, scale, 16, 16)
			r, rok := device_box(Rect{split, 0, 8 - split, 4}, scale, 16, 16)
			if lok && rok {
				testing.expect_value(t, l.x1, r.x0)
			}
		}
	}
}

@(test)
test_scroll_clamp_bounds_and_idempotence :: proc(t: ^testing.T) {
	testing.expect_value(t, scroll_clamp(-5, 100, 40), f32(0))
	testing.expect_value(t, scroll_clamp(30, 100, 40), f32(30))
	testing.expect_value(t, scroll_clamp(80, 100, 40), f32(60))
	testing.expect_value(t, scroll_clamp(10, 30, 40), f32(0))
	offs := [?]f32{-1, 0, 12.5, 60, 61, 1e9}
	for off in offs {
		c := scroll_clamp(off, 100, 40)
		testing.expect(t, c >= 0 && c <= 60)
		testing.expect_value(t, scroll_clamp(c, 100, 40), c)
	}
}
