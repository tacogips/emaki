#+build darwin
#+test
package emaki_diagram_view

// Contract values copied from the Rust render.rs unit test
// diagram_canvas_handles_rotate_with_element. The expectations are literal numbers.

import "core:testing"
import dg "../diagram"

@(test)
handles_rotate_with_the_element_at_the_rust_values :: proc(t: ^testing.T) {
	el := dg.Element {
		id    = "a",
		shape = "x",
		w     = 100,
		h     = 40,
	}
	hs := dg.selection_handles_world(&el, 2)
	testing.expect_value(t, hs.resize[0], [2]f64{0, 0})
	testing.expect_value(t, hs.rotate, [2]f64{50, -12})

	el.rot = 90
	hs = dg.selection_handles_world(&el, 2)
	testing.expectf(t, abs(hs.rotate.x - 82) < 1e-9, "rotate x %v", hs.rotate.x)
	testing.expectf(t, abs(hs.rotate.y - 20) < 1e-9, "rotate y %v", hs.rotate.y)
}
