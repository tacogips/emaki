#+build darwin
package emaki_workspace_host

import controls "../controls"
import dec "./decision"

Chrome_Boxes :: struct {
	title, lasso, hint: dec.Rect,
	tools: [3]dec.Rect,
	has_tools: bool,
}

CHROME_TOOL_PAD :: controls.EDGE
CHROME_TOOL_GAP :: controls.COMPACT_GAP

// lifetime: the workspace owns b and its title for this call.
chrome_boxes :: proc(b: ^Pane_Box) -> Chrome_Boxes {
	c := b.chrome
	left, right := c.x + controls.EDGE, c.x + c.w - controls.EDGE
	room := max(right - left, 0)
	title := b.ws.specs[b.spec_index].title
	title_width := measure_text(shortcut_label(b), CHROME_SIZE) + measure_text(title, CHROME_SIZE)
	spec := controls.Spec{pad = CHROME_TOOL_PAD}
	lasso := lasso_offered(b)
	reader := book_is_reader(b)
	widths: [3]f64
	reserved := 0.0
	if lasso {
		widths[0] = controls.natural_width(measure_text(LASSO_LABEL, TOOL_SIZE), spec)
		reserved = CHROME_GAP + widths[0]
	}
	if reader {
		for label, i in BOOK_TOOL_LABELS {
			widths[i] = controls.natural_width(measure_text(label, TOOL_SIZE), spec)
		}
		reserved = CHROME_GAP + widths[0] + widths[1] + widths[2] + 2 * CHROME_TOOL_GAP
		if room < reserved + min(title_width, 40) {
			reader, reserved = false, 0
		}
	}
	title_width = min(title_width, max(room-reserved, min(40, room)))
	boxes := Chrome_Boxes{title = {left, c.y, title_width, c.h}, has_tools = reader}
	inset := controls.CHROME_BUTTON_INSET
	y, height := c.y + inset, max(c.h - 2 * inset, 0)
	x := left + title_width + CHROME_GAP
	if lasso {
		boxes.lasso = {x, y, widths[0], height}
		x += widths[0] + CHROME_GAP
	}
	if reader {
		for width, i in widths {
			boxes.tools[i] = {x, y, width, height}
			x += width + CHROME_TOOL_GAP
		}
		x += CHROME_GAP - CHROME_TOOL_GAP
	}
	boxes.hint = {x, c.y, max(right - x, 0), c.h}
	return boxes
}
