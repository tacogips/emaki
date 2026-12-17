#+test
#+build darwin
package terminal_view

import "core:testing"
import text "../../../vendor/gekko/text"

// A caret at or beyond the last distinct stop uses the supplied cell width;
// earlier coincident stops must not hide the next distinct visual position.
@(test)
parity_caret_boundary_fallback_and_coincident :: proc(t: ^testing.T) {
	stops := []text.Stop{
		{byte_offset = 0, primary = 8},
		{byte_offset = 1, primary = 8},
		{byte_offset = 3, primary = 3},
		{byte_offset = 5, primary = 3},
	}
	left, width := caret_cluster_bounds(stops, 1, 8, 9)
	testing.expect_value(t, left, 3)
	testing.expect_value(t, width, 5)
	left, width = caret_cluster_bounds(stops, 3, 3, 9)
	testing.expect_value(t, left, 3)
	testing.expect_value(t, width, 9)
	left, width = caret_cluster_bounds(stops, 6, 3, 9)
	testing.expect_value(t, left, 3)
	testing.expect_value(t, width, 9)
	left, width = caret_cluster_bounds(nil, 0, 4, 9)
	testing.expect_value(t, left, 4)
	testing.expect_value(t, width, 9)
}
