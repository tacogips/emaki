#+test
#+build darwin
package terminal_view

import "core:testing"
import text "../../../vendor/gekko/text"

// The selected byte hull must include every intersecting visual island,
// including a secondary bidi caret and intervals touching the crop edge.
@(test)
parity_strip_hull_bidi_and_edges :: proc(t: ^testing.T) {
	stops := []text.Stop{
		{byte_offset = 0, primary = 0},
		{byte_offset = 1, primary = 10},
		{byte_offset = 3, primary = 90, secondary = 15, has_secondary = true},
		{byte_offset = 4, primary = 100},
		{byte_offset = 5, primary = 5},
		{byte_offset = 6, primary = 0},
	}
	cases := []struct {left, right: f64, first, last: int}{
		{12, 13, 1, 4},
		{100, 100, 2, 4},
		{101, 120, -1, -1},
		{-10, -1, -1, -1},
	}
	for c in cases {
		first, last := strip_hull(stops, c.left, c.right)
		testing.expect_value(t, first, c.first)
		testing.expect_value(t, last, c.last)
	}
	first, last := strip_hull(stops[:1], 0, 100)
	testing.expect(t, first == -1 && last == -1)
}

// Crop alignment must preserve both bidi caret positions and byte offsets;
// an exactly one-pixel displacement is allowed, but a larger one is not.
@(test)
parity_strip_alignment_secondary_and_tolerance :: proc(t: ^testing.T) {
 full := []text.Stop{
  {byte_offset = 10, primary = 20, secondary = 25, has_secondary = true},
  {byte_offset = 12, primary = 30},
 }
 part := []text.Stop{
  {byte_offset = 0, primary = 5, secondary = 10, has_secondary = true},
  {byte_offset = 2, primary = 15},
 }
 testing.expect(t, aligned_strip(full, part, 0, 1, 10, 2, 0, 30))
 testing.expect(t, aligned_strip(full, part, 0, 1, 10, 2, 0, 31))
 testing.expect(t, !aligned_strip(full, part, 0, 1, 10, 2, 0, 31.01))
 part[0].secondary = 11
 testing.expect(t, !aligned_strip(full, part, 0, 1, 10, 2, 0, 30))
 part[0].secondary = 10
 part[1].byte_offset = 3
 testing.expect(t, !aligned_strip(full, part, 0, 1, 10, 2, 0, 30))
 part[1].byte_offset = 2
 part[0].has_secondary = false
 testing.expect(t, !aligned_strip(full, part, 0, 1, 10, 2, 0, 30))
}
