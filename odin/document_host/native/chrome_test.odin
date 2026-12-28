#+build darwin
#+test
package document_host_native

import "core:testing"

@(test)
chrome_table :: proc(t: ^testing.T) {
	input := Chrome_Input{width = 900, height = 600, strip = 40, pane_shown = true,
	                      pane = 300, pane_min = 220, pane_max = 520, content_min = 240}
	c := chrome_layout(input)
	testing.expect_value(t, c, Chrome{{0, 0, 595, 40}, {0, 40, 595, 560}, {595, 0, 5, 600}, {600, 0, 300, 600}, false})
	testing.expect_value(t, chrome_at(c, 594.99, 39), Chrome_Part.Strip)
	testing.expect_value(t, chrome_at(c, 595, 39), Chrome_Part.Divider)
	testing.expect_value(t, chrome_at(c, 600, 39), Chrome_Part.Pane)
	testing.expect_value(t, chrome_at(c, 594, 40), Chrome_Part.Document)
	for row in ([4]struct{w, x, pane, content: f64, drawer: bool}{
		{500, 245, 255, 240, false}, {465, 245, 220, 240, false},
		{464, 164, 300, 464, true}, {200, 0, 200, 200, true},
	}) {
		input.width = row.w
		got := chrome_layout(input)
		testing.expect_value(t, got.pane.x, row.x)
		testing.expect_value(t, got.pane.width, row.pane)
		testing.expect_value(t, got.content.width, row.content)
		testing.expect_value(t, got.drawer, row.drawer)
		testing.expect_value(t, chrome_at(got, row.x, 10), Chrome_Part.Pane)
	}
	input.width, input.strip, input.pane_shown = 900, 700, false
	testing.expect_value(t, chrome_layout(input), Chrome{strip = {0, 0, 900, 599}, content = {0, 599, 900, 1}})
	input.strip = 0
	testing.expect_value(t, chrome_layout(input), Chrome{content = {0, 0, 900, 600}})
}

@(test)
drag_table :: proc(t: ^testing.T) {
	i := Chrome_Input{width = 900, height = 600, pane_shown = true,
	                  pane = 300, pane_min = 220, pane_max = 520, content_min = 240}
	// The divider starts at 595, so a press at 597 grabs it two points in.
	testing.expect_value(t, drag_width(i, 500, 2), 397.0)
	testing.expect_value(t, drag_width(i, 500, 3), 398.0)
	testing.expect_value(t, drag_width(i, 100, 3), 520.0)
	testing.expect_value(t, drag_width(i, 890, 3), 220.0)
}
