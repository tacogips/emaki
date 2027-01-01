#+build darwin
#+test
package workspace_tool_band

import "core:testing"
import dec "../decision"

// Expected values by hand: horizontal inset 8 shares the pane edge; vertical inset 4, gap 4, cell height 20, so r rows are 24r + 4 high.
@(test)
rows_by_hand :: proc(t: ^testing.T) {
	cells: [3]dec.Rect
	widths := []f64{50, 50, 50}
	// 104 usable: 50 + 4 + 50 = 104 fit, the third wraps.
	testing.expect_value(t, layout_band(widths, 120, 600, cells[:]), 52)
	testing.expect_value(t, cells[0], dec.Rect{8, 4, 50, 20})
	testing.expect_value(t, cells[1], dec.Rect{62, 4, 50, 20})
	testing.expect_value(t, cells[2], dec.Rect{8, 28, 50, 20})
	// 8+50+4+50+4+50+8 = 174: all on one row.
	testing.expect_value(t, layout_band(widths, 174, 600, cells[:]), 28)
	testing.expect_value(t, cells[2], dec.Rect{116, 4, 50, 20})
}

@(test)
short_pane_has_no_band :: proc(t: ^testing.T) {
	cells: [1]dec.Rect
	widths := []f64{50}
	testing.expect_value(t, layout_band(widths, 200, 148, cells[:]), 28)
	testing.expect_value(t, layout_band(widths, 200, 147, cells[:]), 0)
	testing.expect_value(t, cells[0], dec.Rect{})
	testing.expect_value(t, layout_band(widths, 0, 600, cells[:]), 0)
}

@(test)
wide_cell_is_hidden :: proc(t: ^testing.T) {
	cells: [2]dec.Rect
	height := layout_band({200, 50}, 100, 600, cells[:])
	testing.expect(t, height > 0)
	testing.expect_value(t, cells[0], dec.Rect{})
	testing.expect(t, cells[1].w == 50 && cells[1].y > 4)
}
