#+test
package terminal_view

// Portable tests: geometry, row layout and style projection. They need no window, no
// device and no process. Offscreen Metal tests are in gpu_test.odin (darwin).

import "core:math"
import "core:testing"

@(test)
geometry_content_and_pixels :: proc(t: ^testing.T) {
	c, ok := content_rect(400, 300)
	testing.expect(t, ok)
	testing.expect_value(t, c.x, PAD)
	testing.expect_value(t, c.y, HEADER_H + PAD)
	testing.expect_value(t, c.w, 400 - 2 * PAD)
	_, ok = content_rect(20, 300) // suspended
	testing.expect(t, !ok)
	_, ok = content_rect(math.nan_f64(), 300)
	testing.expect(t, !ok)
	_, ok = content_rect(math.inf_f64(1), 300)
	testing.expect(t, !ok)
	testing.expect(t, pixels_ok(800, 600))
	testing.expect(t, !pixels_ok(0, 600))
	testing.expect(t, !pixels_ok(1 << 20, 1 << 20))
}

@(test)
geometry_scroll_clamps :: proc(t: ^testing.T) {
	testing.expect_value(t, max_scroll_y(10, 16, 100), 60.0)
	testing.expect_value(t, max_scroll_y(2, 16, 100), 0.0) // content shorter than the view
	testing.expect_value(t, max_scroll_y(10, 0, 100), 0.0) // nonpositive pitch
	testing.expect_value(t, clamp_scroll_y(-5, 10, 16, 100), 0.0)
	testing.expect_value(t, clamp_scroll_y(1e9, 10, 16, 100), 60.0)
	testing.expect_value(t, clamp_scroll_y(math.nan_f64(), 10, 16, 100), 0.0)
	testing.expect_value(t, clamp_scroll_x(50, 120, 100), 20.0)
	testing.expect_value(t, clamp_scroll_x(50, 80, 100), 0.0)
	testing.expect(t, at_bottom(60, 10, 16, 100))
	testing.expect(t, !at_bottom(10, 10, 16, 100))
}

@(test)
geometry_visible_range_partial_rows :: proc(t: ^testing.T) {
	f, e := visible_range(0, 100, 16, 50)
	testing.expect_value(t, f, uint(0))
	testing.expect_value(t, e, uint(7)) // ceil(100/16): the partial row is included
	f, e = visible_range(20, 100, 16, 50)
	testing.expect_value(t, f, uint(1))
	testing.expect_value(t, e, uint(8))
	f, e = visible_range(1e9, 100, 16, 50)
	testing.expect(t, f <= 50 && e <= 50 && f <= e)
	f, e = visible_range(0, 100, 16, 0)
	testing.expect(t, f == 0 && e == 0)
	f, e = visible_range(0, -1, 16, 5) // zero-size recovery
	testing.expect(t, f == 0 && e == 0)
}

@(test)
geometry_reveal_and_wheel :: proc(t: ^testing.T) {
	testing.expect_value(t, reveal_row_y(0, 9, 10, 16, 100), 60.0) // clamped
	testing.expect_value(t, reveal_row_y(48, 3, 10, 16, 100), 48.0) // already visible
	testing.expect_value(t, reveal_row_y(48, 0, 10, 16, 100), 0.0)
	testing.expect_value(t, reveal_x(0, 300, 10, 500, 100), 210.0)
	sx, sy, ok := wheel_delta(2, 3, true, 16)
	testing.expect(t, ok)
	testing.expect_value(t, sx, -2.0)
	testing.expect_value(t, sy, -3.0) // precise: converted once
	_, sy, ok = wheel_delta(0, 1, false, 16)
	testing.expect(t, ok)
	testing.expect_value(t, sy, -48.0) // line wheel: 3 rows
	_, _, ok = wheel_delta(math.nan_f64(), 0, true, 16)
	testing.expect(t, !ok)
	_, _, ok = wheel_delta(0, 1, true, 0)
	testing.expect(t, !ok)
}

@(test)
layout_ascii_tab_and_cjk :: proc(t: ^testing.T) {
	l: Row_Layout
	testing.expect(t, layout_build(&l, "a\tb", "", 0, context.allocator))
	defer layout_destroy(&l)
	testing.expect_value(t, string(l.disp[:]), "a   b") // tab to the next stop
	testing.expect_value(t, len(l.pairs), 4) // a, tab, b, end
	testing.expect_value(t, l.pairs[len(l.pairs) - 1].src, 3)
	// pairs strictly increase
	for i in 1 ..< len(l.pairs) {
		testing.expect(t, l.pairs[i].src > l.pairs[i - 1].src && l.pairs[i].disp > l.pairs[i - 1].disp)
	}
	l2: Row_Layout
	testing.expect(t, layout_build(&l2, "あい", "", 0, context.allocator))
	defer layout_destroy(&l2)
	testing.expect_value(t, l2.cells, 4) // two wide cells each
	testing.expect_value(t, src_to_disp(&l2, 3), 3)
	testing.expect_value(t, disp_to_src(&l2, 4), 3) // inside the second scalar floors
}

@(test)
layout_controls_and_preedit :: proc(t: ^testing.T) {
	l: Row_Layout
	testing.expect(t, layout_build(&l, "x\ry", "", 0, context.allocator))
	testing.expect_value(t, string(l.disp[:]), "x\xEF\xBF\xBDy") // CR shows as U+FFFD
	layout_destroy(&l)
	testing.expect(t, layout_build(&l, "ab", "にほん", 1, context.allocator))
	testing.expect_value(t, string(l.disp[:]), "aにほんb")
	testing.expect_value(t, l.pre_from, 1)
	testing.expect_value(t, l.pre_to, 1 + len("にほん"))
	layout_destroy(&l)
	testing.expect(t, layout_build(&l, "ab", "z", 2, context.allocator)) // at the end
	testing.expect_value(t, string(l.disp[:]), "abz")
	layout_destroy(&l)
}

@(test)
layout_survives_corrupt_row :: proc(t: ^testing.T) {
	l: Row_Layout
	testing.expect(t, layout_build(&l, "a\xffb", "", 0, context.allocator))
	defer layout_destroy(&l)
	testing.expect(t, len(l.pairs) >= 3)
}
