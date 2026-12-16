#+test
package video_pass_decisions

import "core:testing"

@(test)
axis_clipping_contract :: proc(t: ^testing.T) {
	Case :: struct { dest, parent: Axis, target: i64, want: Axis, ok: bool }
	cases := []Case{
		{{-5, 5}, {0, 10}, 10, {0, 5}, true},
		{{2, 9}, {4, 7}, 10, {4, 7}, true},
		{{0, 1}, {1, 10}, 10, {}, false},
		{{-AXIS_LIMIT, AXIS_LIMIT}, {0, 16384}, 16384, {0, 16384}, true},
		{{-AXIS_LIMIT - 1, 1}, {0, 1}, 1, {}, false},
		{{0, AXIS_LIMIT + 1}, {0, 1}, 1, {}, false},
		{{0, 1}, {0, 2}, 1, {}, false},
		{{0, 1}, {0, 1}, 16385, {}, false},
	}
	for c in cases {
		got, ok := clip_axis(c.dest, c.parent, c.target)
		testing.expect_value(t, ok, c.ok)
		testing.expect_value(t, got, c.want)
	}
}
