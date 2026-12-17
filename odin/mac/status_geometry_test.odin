#+build darwin
#+test
package main

import "core:testing"
import vs "../vim_status"

@(test)
test_status_bar_window_boundaries :: proc(t: ^testing.T) {
	// The seam may narrow to zero for a tiny valid logical target.
	layout := vs.Split_Result{present = true, logical = {100, 100}}
	testing.expect(t, status_bar_hit(layout, 0, 0))
	testing.expect(t, !status_bar_hit(layout, 0, -1e-300))
	testing.expect(t, !status_bar_hit(layout, -1e-300, 0))
	testing.expect(t, !status_bar_hit(layout, 100, 0))
	testing.expect(t, !status_bar_hit(layout, 0, 100))
	// A point just inside the lower edge can round up in f32 and remains inside.
	testing.expect(t, status_bar_hit(layout, 1, 99.999999999))
	// Both values narrow to the same f32 seam; both are in the bar, because the
	// editor handlers only ever see the narrowed f32 coordinate.
	layout.editor.height = 75
	testing.expect(t, f32(74.999999999) == f32(layout.editor.height))
	testing.expect(t, status_bar_hit(layout, 1, 74.999999999))
	testing.expect(t, status_bar_hit(layout, 1, 75))
	// A point whose narrowed value stays below the seam remains in the editor.
	testing.expect(t, f32(74.99999) < f32(layout.editor.height))
	testing.expect(t, !status_bar_hit(layout, 1, 74.99999))
	testing.expect(t, !status_bar_hit(layout, 1, 0))
	layout.present = false
	testing.expect(t, !status_bar_hit(layout, 0, 0))
}
