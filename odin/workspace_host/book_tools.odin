#+build darwin
package emaki_workspace_host

import controls "../controls"
import dec "./decision"
import rd "../pdf_reader"
import pg "../page"
import sw "../strip_window"
import ui "../../vendor/gekko/ui"

BOOK_TOOL_LABELS :: [3]string{"Browse", "Text", "Lasso"}

// Drawing and hit testing use the same logical bounds. Clipped buttons cannot
// acquire a pointer outside the published pane.
book_button :: proc(b: ^Pane_Box, i: int) -> dec.Rect {
	return chrome_boxes(b).tools[i]
}

book_tool_at :: proc(b: ^Pane_Box, point: [2]f64) -> int {
	if !book_is_reader(b) || !chrome_boxes(b).has_tools {return -1}
	clip := b.placement.clip
	for i in 0..<3 {
		r := dec.rect_intersect(book_button(b,i),{clip.x,clip.y,clip.width,clip.height})
		if ui.area_contains(r, point.x, point.y) {return i}
	}
	return -1
}

book_toolbar :: proc(b: ^Pane_Box, c: ^sw.Canvas, boxes: Chrome_Boxes) -> bool {
	p := book_of(b)
	for label, i in BOOK_TOOL_LABELS {
		r := boxes.tools[i]
		bg := TOOL_BG
		if int(p.pages.reader.tool) == i {bg = TOOL_SELECTED}
		if p.pressed == i+1 {bg = TOOL_PRESSED}
		if !sw.canvas_fill(c,to_sw_rect(r),bg) {return false}
		_,ok := sw.canvas_label(c, label, to_sw_rect(r), {align = controls.Align.Center, pad = CHROME_TOOL_PAD}, TOOL_SIZE, CHROME_TEXT)
		if !ok {return false}
	}
	return true
}

book_clear_selection :: proc(p: ^Book) -> bool {
	if p.selection.kind == .None {return true}
	if rd.reader_set_highlights(&p.pages.reader,nil) != .None {return false}
	rd.event_destroy(&p.selection)
	return true
}

book_select :: proc(p: ^Book, event: ^rd.Event) -> bool {
	if event.kind != .Selection_Extracted {return book_clear_selection(p)}
	fallback: [1]pg.Norm_Rect
	rects := rd.selection_rects(event,&fallback)
	highlights := [1]pg.Page_Highlight{{id=1,page=event.pageno,rects=rects,rgba={0.22,0.55,0.96,0.32}}}
	if rd.reader_set_highlights(&p.pages.reader,highlights[:]) != .None {return false}
	rd.event_destroy(&p.selection)
	p.selection = event^
	event^ = {}
	return true
}

book_choose :: proc(p: ^Book, tool: rd.Tool) -> bool {
	return rd.reader_set_tool(&p.pages.reader,tool) == .None && book_clear_selection(p)
}
