#+test
package editor_video_decisions

import "core:testing"

@(test)
caption_rows_fit :: proc(t: ^testing.T) {
	// Content heights around one and two rows of 18 points.
	Case :: struct {
		h:             f64,
		title, reason: Control_Rect,
	}
	cases := [5]Case {
		{17, {}, {}},
		{18, {}, {10, 20, 50, 18}},
		{35, {}, {10, 37, 50, 18}},
		{36, {10, 20, 50, 18}, {10, 38, 50, 18}},
		{100, {10, 84, 50, 18}, {10, 102, 50, 18}},
	}
	for c in cases {
		title, reason := caption_rows({10, 20, 50, c.h}, true, true)
		testing.expect_value(t, title, c.title)
		testing.expect_value(t, reason, c.reason)
	}
	title, reason := caption_rows({0, 0, 50, 18}, true, false)
	testing.expect_value(t, title, Control_Rect{0, 0, 50, 18})
	testing.expect_value(t, reason, Control_Rect{})
}
