#+test
#+build darwin
package terminal_view

import "core:testing"

// A row touching the viewport edge alone must not be included.
@(test)
parity_visible_row_half_open_edges :: proc(t: ^testing.T) {
	cases := []struct {y, height: f64, first, end: uint}{
		{16, 16, 1, 2},
		{15.5, 16, 0, 2},
		{16, 16.5, 1, 3},
		{64, 16, 4, 4},
		{48, 32, 3, 4},
	}
	for c in cases {
		first, end := visible_range(c.y, c.height, 16, 4)
		testing.expect_value(t, first, c.first)
		testing.expect_value(t, end, c.end)
	}
}
