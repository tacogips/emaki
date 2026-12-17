#+test
#+build darwin
package terminal_view

import "core:testing"
import text "../../../vendor/gekko/text"

@(test)
parity_caret_cluster_width :: proc(t: ^testing.T) {
	stops := [4]text.Stop{
		{byte_offset = 0, primary = 0},
		{byte_offset = 1, primary = 0},
		{byte_offset = 3, primary = 8},
		{byte_offset = 4, primary = 16},
	}
	left, width := caret_cluster_bounds(stops[:], 0, 0, 7)
	testing.expect_value(t, left, 0)
	testing.expect_value(t, width, 8)
	left, width = caret_cluster_bounds(stops[:], 4, 16, 7)
	testing.expect_value(t, left, 16)
	testing.expect_value(t, width, 7)
}
