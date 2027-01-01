#+build darwin
package emaki_workspace_host

// Soft wrap. odin/code_rows keeps the row count of every line, odin/heightmap
// publishes the heights and the pane keeps the top line in place while counts
// change. Lines outside the view are measured a few per frame.

import gtext "../../vendor/gekko/text"
import "../code_rows"
import "../document"
import ed "../editor"
import "../heightmap"
import hp "../hop"
import mv "../metalview"
import rl "../rich_layout"
import sw "../strip_window"
import "./code_ime"

// Lines outside the view measured per drawn frame, at least one.
CODE_SETTLE_LINES :: 128
CODE_SETTLE_BYTES :: 64 * 1024

// lifetime: owned by Pane_Box; index exists only while on.
Code_Wrap :: struct {
	on:                   bool,
	index:                code_rows.Index,
	width, size:          f64,
	projection, revision: u64, // what the displayed heightmap last received
	published:            bool,
	anchor_line:          int, // top line
	anchor_y:             f32, // offset inside it
	head:                 uint,
	scroll:               f32,
}

// Takes the anchor from the current scroll position of e.
code_wrap_anchor :: proc(b: ^Pane_Box, e: ^ed.Engine) {
	hm := ed.engine_heightmap(e)
	scroll := ed.engine_scroll_top(e)
	line, _ := heightmap.line_at_height(hm, scroll)
	b.wrap.anchor_line = int(line)
	b.wrap.anchor_y = max(scroll - heightmap.line_top(hm, line), 0)
}

code_wrap_restore :: proc(b: ^Pane_Box, e: ^ed.Engine) {
	hm := ed.engine_heightmap(e)
	lines := int(heightmap.line_count(hm))
	line := uint(clamp(b.wrap.anchor_line, 0, max(lines - 1, 0)))
	height := heightmap.text_height(hm, line)
	ed.engine_scroll_to(e, heightmap.line_top(hm, line) + clamp(b.wrap.anchor_y, 0, max(height - 1, 0)))
}

// The height of every line with more than one row. Counts are 1 while pending.
code_wrap_publish :: proc(b: ^Pane_Box, e: ^ed.Engine) -> bool {
	hm := ed.engine_heightmap_mut(e)
	lh := heightmap.line_height(hm)
	updates := make([dynamic]heightmap.Text_Update, b.allocator)
	defer delete(updates)
	for rows, i in b.wrap.index.rows {
		if rows <= 1 {continue}
		if _, err := append(&updates, heightmap.Text_Update{uint(i), f32(rows) * lh}); err != nil {return false}
	}
	heightmap.set_text_heights(hm, updates[:])
	return true
}

// Moves the scroll by the smallest amount that shows the visual row of the caret.
code_wrap_reveal :: proc(b: ^Pane_Box, e: ^ed.Engine) -> bool {
	doc := ed.engine_doc(e)
	head := ed.engine_selection(e).head
	line := document.document_line_at_offset(doc, head)
	range := document.document_line_range(doc, line)
	text := document.document_line_text(doc, line)
	l, ok := code_layout(b, text, line + 1 < document.document_line_count(doc))
	if !ok {return false}
	rows := u32(code_layout_rows(l))
	if b.wrap.index.rows[line] != rows {
		changed := code_rows.count(&b.wrap.index, int(line)) != rows
		code_rows.set(&b.wrap.index, int(line), rows)
		if changed && !code_wrap_publish(b, e) {return false}
	}
	row, _ := code_layout_caret(l, int(min(head, range.to) - range.from))
	hm := ed.engine_heightmap(e)
	lh := heightmap.line_height(hm)
	top := heightmap.line_top(hm, line) + f32(row) * lh
	view := ed.engine_viewport_height(e)
	scroll := ed.engine_scroll_top(e)
	if top < scroll {
		ed.engine_scroll_to(e, top)
	} else if top + lh > scroll + view {
		ed.engine_scroll_to(e, top + lh - view)
	}
	return true
}

// Brings the displayed engine's heights up to date with its text. No-op with wrap off.
code_wrap_sync :: proc(b: ^Pane_Box) -> bool {
	w := &b.wrap
	if !w.on {return true}
	e := code_engine(b)
	doc := ed.engine_doc(e)
	width := code_wrap_width(b)
	size := code_font_size(b)
	revision, projection := ed.engine_revision(e), b.ime.projection
	head := ed.engine_selection(e).head
	scroll := ed.engine_scroll_top(e)
	text_changed := !w.published || w.projection != projection || w.revision != revision
	dims_changed := w.width != width || w.size != size
	ok := true
	switch {
	case text_changed || dims_changed:
		if dims_changed {code_rows.reset(&w.index)}
		if text_changed {
			change, err := code_rows.sync(&w.index, doc)
			if err != .None {ok = false; break}
			// The first publication takes the anchor from the unwrapped view.
			w.anchor_line = code_rows.map_line(change, w.anchor_line)
		}
		if !code_wrap_publish(b, e) {ok = false; break}
		code_wrap_restore(b, e)
		if text_changed && w.published {ok = code_wrap_reveal(b, e)}
	case scroll != w.scroll && head == w.head:
		code_wrap_anchor(b, e) // the user's scroll
	case scroll != w.scroll:
		// The engine moved by a logical line.
		code_wrap_restore(b, e)
		ok = code_wrap_reveal(b, e)
	}
	if !ok {
		fail(b.ws, .Allocation)
		return false
	}
	w.width, w.size, w.revision, w.projection, w.published = width, size, revision, projection, true
	w.head, w.scroll = head, ed.engine_scroll_top(e)
	code_wrap_anchor(b, e)
	return true
}

// Row count of one line at the wrap width, the way a layout counts it.
code_wrap_measure :: proc(b: ^Pane_Box, text: string, has_lf: bool, width, size: f64) -> (rows: u32, ok: bool) {
	if len(text) == 0 {return 1, true}
	m: mv.Display_Map
	if mv.display_map_init(&m, text, has_lf, b.allocator) != .None {return 0, false}
	defer mv.display_map_destroy(&m)
	if len(m.display) == 0 {return 1, true}
	if !code_font(b, size) {return 0, false}
	metrics, err := gtext.font_measure(&b.lines.font.font, m.display)
	if err != .None || !finite64(metrics.advance) {return 0, false}
	if metrics.advance <= width {return 1, true}
	l, built := code_layout_build(b, text, has_lf, size, width)
	if !built {return 0, false}
	defer code_layout_free(b, l)
	return u32(code_layout_rows(l)), true
}

// Measures pending lines within the frame budget. more asks for another frame.
code_wrap_settle :: proc(b: ^Pane_Box) -> (more: bool, ok: bool) {
	w := &b.wrap
	if !w.on || w.index.pending == 0 {return false, true}
	e := code_engine(b)
	doc := ed.engine_doc(e)
	count := document.document_line_count(doc)
	lines, bytes, changed := 0, 0, false
	for lines < CODE_SETTLE_LINES && bytes < CODE_SETTLE_BYTES {
		line, any := code_rows.next_pending(&w.index)
		if !any {break}
		text := document.document_line_text(doc, uint(line))
		rows, measured := code_wrap_measure(b, text, uint(line) + 1 < count, w.width, w.size)
		if !measured {return false, false}
		if rows > 1 {changed = true}
		code_rows.set(&w.index, line, rows)
		lines += 1
		bytes += len(text)
	}
	if changed {
		if !code_wrap_publish(b, e) {return false, false}
		code_wrap_restore(b, e)
		w.scroll = ed.engine_scroll_top(e)
	}
	return w.index.pending > 0, true
}

// A public change of a Code pane. The pane refuses while it retires, while the
// strip holds a capture of it or while a text delivery owns the session.
code_pane_of :: proc(ws: ^Workspace, key: u64) -> (^Pane_Box, Error) {
	b := box_of_key(ws, key)
	if b == nil {return nil, .No_Pane}
	if b.kind != .Code || !b.code_ready {return nil, .Invalid}
	if b.retiring || b.dead || b.destroyed || b.capture_token != 0 || ws.st.held == key ||
	   text_pinned(b) || code_ime.pinned(&b.ime) {return nil, .Busy}
	return b, .None
}

code_damage :: proc(b: ^Pane_Box) {
	ws := b.ws
	if ws.app != nil && !ws.closed {sw.host_damage(&ws.app.host)}
}

set_code_wrap :: proc(ws: ^Workspace, key: u64, on: bool) -> Error {
	b := code_pane_of(ws, key) or_return
	if b.wrap.on == on {return .None}
	if !code_settle(b) {return .Busy}
	e := code_engine(b)
	if on {
		if code_rows.init(&b.wrap.index, ed.engine_doc(e), b.allocator) != .None {return .Allocation}
		code_wrap_anchor(b, e)
		b.wrap.on, b.wrap.published, b.wrap.width, b.wrap.size = true, false, 0, 0
		b.wrap.head, b.wrap.scroll = ed.engine_selection(e).head, ed.engine_scroll_top(e)
		if !code_wrap_sync(b) {return .Allocation}
	} else {
		code_wrap_anchor(b, e)
		b.wrap.on = false
		heightmap.set_text_heights(ed.engine_heightmap_mut(&b.eng), nil)
		if b.ime.preview.ready {heightmap.set_text_heights(ed.engine_heightmap_mut(&b.ime.preview), nil)}
		code_wrap_restore(b, e)
		code_rows.destroy(&b.wrap.index)
		b.wrap = {}
	}
	rl.invalidate(&b.code_plan)
	b.adapter.redraw = true
	code_damage(b)
	return .None
}

set_code_vim :: proc(ws: ^Workspace, key: u64, on: bool) -> Error {
	b := code_pane_of(ws, key) or_return
	if ed.engine_vim_enabled(&b.eng) == on {return .None}
	if !code_settle(b) {return .Busy}
	hp.session_cancel(&b.hop)
	if err := ed.engine_set_vim_enabled(&b.eng, on); err != .None {return code_error(err)}
	if b.has_placement {
		compute_bands(b, b.placement)
		height := f32(max(b.body.h, 1))
		ed.engine_set_viewport_height(&b.eng, height)
		if b.ime.preview.ready {ed.engine_set_viewport_height(&b.ime.preview, height)}
	}
	rl.invalidate(&b.code_plan)
	b.adapter.redraw = true
	code_damage(b)
	return .None
}
