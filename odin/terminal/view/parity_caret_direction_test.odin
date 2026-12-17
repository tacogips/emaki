#+test
#+build darwin
package terminal_view

import "core:testing"
import text "../../../vendor/gekko/text"

// Byte offsets advance even when the shaped caret positions move left.
@(test)
parity_caret_width_reversed_and_fractional :: proc(t: ^testing.T) {
	stops := []text.Stop{
		{byte_offset = 0, primary = 20.5},
		{byte_offset = 2, primary = 20.5},
		{byte_offset = 4, primary = 14.25},
		{byte_offset = 6, primary = 13.75},
	}
	left, width := caret_cluster_bounds(stops, 0, 20.5, 7)
	testing.expect_value(t, left, 14.25)
	testing.expect_value(t, width, 6.25)
	left, width = caret_cluster_bounds(stops, 4, 14.25, 7)
	testing.expect_value(t, left, 13.75)
	testing.expect_value(t, width, 1)
	left, width = caret_cluster_bounds(stops, 6, 13.75, 7)
	testing.expect_value(t, left, 13.75)
	testing.expect_value(t, width, 7)
}
