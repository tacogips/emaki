#+build darwin
package emaki_workspace_host

// Darwin side of the Code pane text session. Ownership and settlement live in
// ./code_ime. This file supplies the view binding, admission observations,
// NSString conversion and geometry. See code-ime.md.

import "core:unicode/utf8"
import gtext "../../vendor/gekko/text"
import ime "../../vendor/gekko/ime"
import "../document"
import ed "../editor"
import "../heightmap"
import hp "../hop"
import rl "../rich_layout"
import sw "../strip_window"
import "./code_ime"
import dec "./decision"

// The engine that draw, selection, scroll and geometry observe.
code_engine :: proc(b: ^Pane_Box) -> ^ed.Engine {
	return code_ime.visible(&b.ime, &b.eng)
}

code_composing :: proc(b: ^Pane_Box) -> bool {
	return code_ime.composing(&b.ime)
}

// Rows borrow document bytes. Drop them on every projection switch, including
// one between engines with equal revisions.
code_projected :: proc(b: ^Pane_Box, before: u64) -> bool {
	if b.ime.projection == before {return false}
	rl.invalidate(&b.code_plan)
	clear(&b.rows)
	b.adapter.redraw = true
	hp.session_cancel(&b.hop)
	return true
}

code_refresh_view :: proc(b: ^Pane_Box) {
	ws := b.ws
	if ws.app == nil || ws.closed {return}
	sw.host_damage(&ws.app.host)
	if view := rawptr(ws.app.native.view); view != nil {text_invalidate(view)}
}

// Restore the committed document. False means a delivery still owns the session.
code_rollback :: proc(b: ^Pane_Box) -> bool {
	if !code_composing(b) {return true}
	before := b.ime.projection
	if code_ime.rollback(&b.ime) != .None {return false}
	if code_projected(b,before) {code_refresh_view(b)}
	return true
}

// Hop and modal commands consume event characters. A writable Code pane leaves
// printable input to AppKit interpretation.
code_wants_chars :: proc(b: ^Pane_Box) -> bool {
	if code_hop_active(b) {return true}
	snap, enabled := ed.engine_vim_snapshot(&b.eng)
	return enabled && snap.mode != .Insert && snap.mode != .Replace
}

code_content :: proc(b: ^Pane_Box) -> dec.Rect {
	c := b.adapter.content
	return {f64(c.left), f64(c.top), f64(c.width), f64(c.height)}
}

code_text_current :: proc(ws: ^Workspace, b: ^Pane_Box) -> bool {
	if !b.code_ready || !b.ui_ready || ws.published_metrics != ws.metrics || !b.adapter.has_geometry ||
	   b.layout_gen != b.placement.generation {return false}
	c := code_content(b)
	if !finite64(c.x) || !finite64(c.y) || !finite64(c.w) || !finite64(c.h) || c.w <= 0 || c.h <= 0 {return false}
	// A resize moves the body before the next publication commits new geometry.
	if c.x != f64(f32(b.body.x + CODE_GUTTER)) || c.y != f64(f32(b.body.y)) {return false}
	return !dec.rect_empty(dec.rect_intersect(c,b.body_clip))
}

code_attach :: proc(b: ^Pane_Box) {
	ws := b.ws
	view := rawptr(ws.app.native.view)
	if !b.ime.inited {
		hooks := ime.Hooks{command=code_command, caret=code_caret, hit=code_hit}
		err := code_ime.init(&b.ime,&b.eng,b,hooks,b.allocator)
		// An oversized document keeps direct input and gets no text client.
		if err == .Too_Large {return}
		if err != .None {fail(ws,.Component);return}
	}
	_, err := code_ime.sync(&b.ime)
	if err == .Too_Large {return}
	if err != .None || !pane_route_session(b) || ime.attach(view,&b.ime.session) != .None {
		fail(ws,.Component)
		return
	}
	code_ime.publish(&b.ime)
	ws.text_client.owner, b.session_attached, ws.ime_registered = b,true,true
	text_invalidate(view)
}

// Ordinary edits, pointer selection, undo and redo reach the idle session here.
code_resync :: proc(b: ^Pane_Box) {
	if code_ime.pinned(&b.ime) {return}
	updated, err := code_ime.sync(&b.ime)
	if err == .Allocation {fail(b.ws,.Component);return}
	if updated && err == .None {
		rl.invalidate(&b.code_plan)
		text_invalidate(rawptr(b.ws.app.native.view))
	}
}

code_detach_session :: proc(b: ^Pane_Box) -> bool {
	if text_pinned(b) {return false}
	ws := b.ws
	code_ime.revoke(&b.ime)
	if !code_rollback(b) {return false}
	view: rawptr
	if ws.app != nil {view = rawptr(ws.app.native.view)}
	session := &b.ime.session
	if view != nil && ime.bound_session(view) == session {
		err := ime.detach(view)
		if err == .Busy {return false}
		if err != .None {return rich_cleanup_failure(b)}
	}
	if session.bound || (view != nil && ime.bound_session(view) == session) {
		return rich_cleanup_failure(b)
	}
	if ws.text_client.owner == b {
		ws.text_client.owner = nil
		ws.ime_registered = false
	}
	b.session_attached = false
	code_ime.released(&b.ime)
	return true
}

code_retire :: proc(b: ^Pane_Box) -> bool {
	if text_pinned(b) {return false}
	if b.session_attached && !code_detach_session(b) {return false}
	return code_ime.destroy(&b.ime)
}

// The registration and publication captured before an outbound call still own
// the view. Never resolve a late callback onto a newer focus.
code_admitted :: proc(b: ^Pane_Box, view: rawptr, scope: code_ime.Scope) -> bool {
	ws := b.ws
	return ws.text_client.owner == b && !ws.ime_pending_detach && text_current(ws,b) &&
	       ime.bound_session(view) == &b.ime.session && b.ime.session.busy == 0 &&
	       code_ime.current(&b.ime,scope)
}

// The caller holds the pane pin and the Gekko dispatch scope.
code_client_edit :: proc(b: ^Pane_Box, self: rawptr, m: ime.Message, scope: code_ime.Scope) {
	ws := b.ws
	session := &b.ime.session
	before := b.ime.projection
	refusal: code_ime.Refusal
	switch m.kind {
	case .Mark, .Insert:
		if !code_admitted(b,self,scope) {return}
		if m.kind == .Mark {
			refusal = code_ime.mark(&b.ime,scope,m.text,m.selected,m.replacement)
		} else {
			refusal = code_ime.insert(&b.ime,scope,m.text,m.replacement)
		}
	case .Unmark:
		refusal = code_ime.unmark(&b.ime,scope)
	case .Cancel, .Command:
		cancel := m.kind == .Cancel
		if cancel && ime.has_marked_text(session) {
			refusal = code_ime.cancel(&b.ime,scope)
			break
		}
		revision := ed.engine_revision(&b.eng)
		handled := ime.command(session,m.selector,cancel)
		if ed.engine_revision(&b.eng) != revision {
			sw.host_damage(&ws.app.host)
			text_invalidate(self)
		}
		if !handled && session.last != .Busy {forward_command(self,m.selector)}
	case .Query:
		return
	}
	if refusal == .Allocation || refusal == .Native || refusal == .Overflow {
		fail(ws,.Component)
		return
	}
	lasso_yield(b)
	// A permission refusal can roll back, so follow the projection, not success.
	if code_projected(b,before) {
		sw.host_damage(&ws.app.host)
		text_invalidate(self)
	}
}

// A newline or tab that an input method passes through after committing.
code_command :: proc(user: rawptr, sel: rawptr) -> bool {
	bind := (^code_ime.Binding)(user)
	b := (^Pane_Box)(bind.owner)
	if code_composing(b) || !ed.engine_allows_text_input(&b.eng) {return false}
	text: string
	switch ime.selector_name(sel) {
	case "insertNewline:": text = "\n"
	case "insertTab:": text = "\t"
	case: return false
	}
	_, err := ed.engine_insert_text(&b.eng,text)
	if err != .None {fail(b.ws,.Component)}
	rl.invalidate(&b.code_plan)
	hp.session_cancel(&b.hop)
	return true
}

when ODIN_TEST {
	@(thread_local) code_shapes, code_shaped_bytes: int
}

// The one place the Code pane shapes a row for a geometry query.
code_shape :: proc(e: ^ed.Engine, line: ^gtext.Line, text: string) -> bool {
	when ODIN_TEST {
		code_shapes += 1
		code_shaped_bytes += len(text)
	}
	return gtext.line_init(line,text,"",f64(ed.engine_font_size(e))) == .None
}

// Shaping failure stays a failure. It must not look like column zero.
code_prefix_width :: proc(e: ^ed.Engine, text: string) -> (f64, bool) {
	if len(text) == 0 {return 0,true}
	line: gtext.Line
	if !code_shape(e,&line,text) {return 0,false}
	defer gtext.line_destroy(&line)
	width := gtext.line_metrics(&line).advance
	return width, finite64(width)
}

// The horizontal extent of the caret positions from start toward limit that stay within
// [from, to], for a row whose pen origin is at origin, and the byte offset they reach. A limit
// inside a cluster takes the whole cluster. False when the row cannot be shaped or the start
// position itself is clipped.
code_fragment :: proc(e: ^ed.Engine, text: string, start, limit: int, origin, from, to: f64) -> (left, right: f64, end: int, ok: bool) {
	end = start
	if len(text) == 0 {
		return origin, origin, end, origin >= from && origin <= to
	}
	line: gtext.Line
	if !code_shape(e,&line,text) {return}
	defer gtext.line_destroy(&line)
	caret, err := gtext.caret_at(&line,start)
	x := origin + caret.x
	if err != .None || !finite64(x) || x < from || x > to {return}
	left, right = x, x
	for stop in gtext.line_stops(&line) {
		if end >= limit {break}
		if stop.byte_offset <= start {continue}
		x = origin + stop.primary
		if !finite64(x) || x < from || x > to {break}
		left, right = min(left,x), max(right,x)
		end = min(stop.byte_offset,limit)
	}
	return left, right, end, true
}

// The caret or the first visible fragment that begins at the requested start,
// with the exact byte end that the returned rectangle covers.
code_caret :: proc(user: rawptr, v: ime.View, lo, hi: int) -> (ime.Rect, int, bool) {
	bind := (^code_ime.Binding)(user)
	b := (^Pane_Box)(bind.owner)
	rect, end, ok := code_caret_rect(b,v,lo,hi)
	if !ok {return {},0,false}
	screen, converted := text_screen(b.ws,rect)
	return screen, end, converted
}

// code_caret in window points, before the conversion to the screen.
code_caret_rect :: proc(b: ^Pane_Box, v: ime.View, lo, hi: int) -> (rl.Rect, int, bool) {
	e := code_engine(b)
	if v.text != ed.engine_text(e) {return {},0,false}
	doc := ed.engine_doc(e)
	line := document.document_line_at_offset(doc,uint(lo))
	row := document.document_line_range(doc,line)
	text := document.document_line_text(doc,line)
	if uint(lo) < row.from || uint(lo) > row.to {return {},0,false}
	content := code_content(b)
	clip := dec.rect_intersect(content,b.body_clip)
	if dec.rect_empty(clip) {return {},0,false}
	hm := ed.engine_heightmap(e)
	top := content.y + f64(heightmap.line_top(hm,line) - ed.engine_scroll_top(e))
	y0 := max(top,clip.y)
	y1 := min(top + f64(heightmap.text_height(hm,line)),clip.y + clip.h)
	if !(y1 > y0) {return {},0,false}
	start := int(uint(lo) - row.from)
	limit := start
	if hi > lo {limit = int(min(uint(hi),row.to) - row.from)}
	// The row is shaped once; every position is one of its caret stops.
	left, right, end, ok := code_fragment(e,text,start,limit,content.x,clip.x,clip.x+clip.w)
	if !ok || (hi > lo && end == start) {return {},0,false}
	rect := rl.Rect{f32(left),f32(y0),f32(right-left),f32(y1-y0)}
	return rect, int(row.from) + end, true
}

// Gutter, out of content and past the last row are misses, never clamped hits.
code_hit :: proc(user: rawptr, v: ime.View, p: ime.Point) -> (int, bool) {
	bind := (^code_ime.Binding)(user)
	b := (^Pane_Box)(bind.owner)
	e := code_engine(b)
	if v.text != ed.engine_text(e) {return 0,false}
	at, ok := text_local(b.ws,p)
	if !ok {return 0,false}
	x,y := f64(at.x),f64(at.y)
	if !finite64(x) || !finite64(y) {return 0,false}
	content := code_content(b)
	clip := dec.rect_intersect(content,b.body_clip)
	if x < clip.x || x >= clip.x+clip.w || y < clip.y || y >= clip.y+clip.h {return 0,false}
	doc := ed.engine_doc(e)
	hm := ed.engine_heightmap(e)
	offset := f32(y - content.y) + ed.engine_scroll_top(e)
	line, _ := heightmap.line_at_height(hm,offset)
	if line >= document.document_line_count(doc) {return 0,false}
	top := heightmap.line_top(hm,line)
	if offset < top || offset >= top + heightmap.text_height(hm,line) {return 0,false}
	row := document.document_line_range(doc,line)
	text := document.document_line_text(doc,line)
	if len(text) == 0 {return int(row.from),true}
	shaped: gtext.Line
	if gtext.line_init(&shaped,text,"",f64(ed.engine_font_size(e))) != .None {return 0,false}
	defer gtext.line_destroy(&shaped)
	caret, err := gtext.hit_test(&shaped,x - content.x)
	if err != .None || caret.byte_offset < 0 || caret.byte_offset > len(text) {return 0,false}
	local := caret.byte_offset
	if local < len(text) && !utf8.rune_start(text[local]) {return 0,false}
	return int(row.from) + local, true
}
