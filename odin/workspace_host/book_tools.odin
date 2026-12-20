#+build darwin
package emaki_workspace_host

import dec "./decision"
import rd "../pdf_reader"
import pg "../page"
import sw "../strip_window"

// Drawing and hit testing use the same logical bounds. Clipped buttons cannot
// acquire a pointer outside the published pane.
book_button :: proc(b: ^Pane_Box, i: int) -> dec.Rect {
	c := b.chrome
	return {c.x+78+f64(i)*64,c.y+2,60,max(c.h-4,0)}
}

book_tool_at :: proc(b: ^Pane_Box, point: [2]f64) -> int {
	if b.kind != .Reader || b.chrome.w < 270 {return -1}
	clip := b.placement.clip
	for i in 0..<3 {
		r := dec.rect_intersect(book_button(b,i),{clip.x,clip.y,clip.width,clip.height})
		if point.x >= r.x && point.x < r.x+r.w && point.y >= r.y && point.y < r.y+r.h {return i}
	}
	return -1
}

book_toolbar :: proc(b: ^Pane_Box, c: ^sw.Canvas) -> bool {
	if b.chrome.w < 270 {return true}
	p := &b.ws.book
	for label,i in ([3]string{"Browse","Text","Lasso"}) {
		r := book_button(b,i)
		bg := [4]f32{0.18,0.22,0.29,1}
		if int(p.pages.reader.tool) == i {bg = {0.04,0.24,0.51,1}}
		if p.pressed == i+1 {bg = {0.04,0.12,0.24,1}}
		if !sw.canvas_fill(c,to_sw_rect(r),bg) {return false}
		_,ok := sw.canvas_text(c,label,r.x+8,r.y,r.h,11,CHROME_TEXT)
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
	sel := &event.selection
	rects := sel.rects[:]
	crop,has_crop := sel.crop_rect.(pg.Norm_Rect)
	fallback := [1]pg.Norm_Rect{crop}
	if has_crop && len(rects)==0 {rects = fallback[:]}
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
