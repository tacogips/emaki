#+test
#+build darwin
package emaki_workspace_host

import "core:testing"
import gtext "../../vendor/gekko/text"
import "../document"
import ed "../editor"
import "../vim"
import sw "../strip_window"

// The drawn block cursor covers the whole shaped cluster under it, never a byte slice of it.
@(test)
code_block_cursor_covers_its_shaped_cluster :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Code) {return}
	b := ws.boxes[0]
	e := &b.eng
	// ASCII, a CJK character, a combining sequence and a surrogate pair emoji.
	text := "a漢e\u0301😀z"
	if !testing.expect(t, sw.host_key(&app.host, {code = 0, text = text}, 1)) {return}
	testing.expect(t, ed.engine_set_vim_enabled(e, true) == .None)
	testing.expect(t, code_layout_adapter(b, b.placement))
	line: gtext.Line
	if !testing.expect_value(t, gtext.line_init(&line, text, "", f64(ed.engine_font_size(e))), gtext.Error.None) {return}
	defer gtext.line_destroy(&line)
	testing.expect_value(t, len(line.stops), 6) // five clusters
	for i in 0 ..< len(line.stops) - 1 {
		from, to := line.stops[i], line.stops[i + 1]
		ed.engine_set_selection(e, {uint(from.byte_offset), uint(from.byte_offset)})
		if !testing.expect_value(t, ed.engine_cursor_shape(e), vim.Cursor_Shape.Block) {return}
		quad, ok := drawn_caret(t, &app, b)
		if !testing.expect(t, ok, "a block cursor is drawn") {return}
		left := b.body.x + CODE_GUTTER + min(from.primary, to.primary)
		testing.expectf(t, abs(quad.x - left) < 0.01, "cluster %d: left %v want %v", i, quad.x, left)
		testing.expectf(t, abs(quad.width - abs(to.primary - from.primary)) < 0.01, "cluster %d: width %v want %v", i, quad.width, abs(to.primary - from.primary))
	}
	// Past the last cluster the block keeps its fallback width.
	ed.engine_set_selection(e, {uint(len(text)), uint(len(text))})
	quad, ok := drawn_caret(t, &app, b)
	testing.expect(t, ok && abs(quad.width - f64(ed.engine_font_size(e)) * 0.6) < 0.01)
}

// At a bidirectional boundary the block takes each edge on the side of its own directional run.
@(test)
code_block_cursor_stays_on_its_cluster_across_directions :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Code) {return}
	b := ws.boxes[0]
	e := &b.eng
	text := "a\u05d0\u05d1\u05d2\u05d3z"
	if !testing.expect(t, sw.host_key(&app.host, {code = 0, text = text}, 1)) {return}
	testing.expect(t, ed.engine_set_vim_enabled(e, true) == .None)
	testing.expect(t, code_layout_adapter(b, b.placement))
	line: gtext.Line
	if !testing.expect_value(t, gtext.line_init(&line, text, "", f64(ed.engine_font_size(e))), gtext.Error.None) {return}
	defer gtext.line_destroy(&line)
	stops := line.stops
	if !testing.expect_value(t, len(stops), 7) {return} // bytes 0, 1, 3, 5, 7, 9 and 10
	testing.expect(t, stops[1].has_secondary && stops[5].has_secondary, "both boundaries have two positions")
	Edge :: struct {
		off:      int,
		from, to: f64,
	}
	edges := []Edge {
		{0, stops[0].primary, stops[1].primary},
		{1, stops[1].secondary, stops[2].primary}, // alef, rightmost of its run
		{3, stops[2].primary, stops[3].primary},
		{5, stops[3].primary, stops[4].primary},
		{7, stops[4].primary, stops[5].primary}, // dalet, leftmost
		{9, stops[5].secondary, stops[6].primary},
	}
	drawn: [6]sw.Rect
	for edge, i in edges {
		ed.engine_set_selection(e, {uint(edge.off), uint(edge.off)})
		quad, ok := drawn_caret(t, &app, b)
		if !testing.expect(t, ok, "a block cursor is drawn") {return}
		drawn[i] = quad
		left := b.body.x + CODE_GUTTER + min(edge.from, edge.to)
		testing.expectf(t, abs(quad.x - left) < 0.01, "byte %d: left %v want %v", edge.off, quad.x, left)
		testing.expectf(t, abs(quad.width - abs(edge.to - edge.from)) < 0.01, "byte %d: width %v want %v", edge.off, quad.width, abs(edge.to - edge.from))
	}
	for one, i in drawn {
		for other in drawn[i + 1:] {
			testing.expect(t, one.x + one.width <= other.x + 0.01 || other.x + other.width <= one.x + 0.01, "neighbouring blocks do not overlap")
		}
	}
	// With two letters each edge pair crosses no other edge, so the direction decides.
	short, short_ok := code_layout(b, "a\u05d0\u05d1z", false)
	if !testing.expect(t, short_ok) {return}
	_, alef_left, alef_width, alef_ok := code_layout_block(short, 1)
	_, bet_left, bet_width, bet_ok := code_layout_block(short, 3)
	testing.expect(t, alef_ok && bet_ok && alef_width > 0 && bet_width > 0)
	testing.expectf(t, bet_left + bet_width <= alef_left + 0.01, "bet %v+%v left of alef %v", bet_left, bet_width, alef_left)
}

// Right to left clusters place the later stop on the left.
@(test)
code_cursor_span_orders_reversed_edges :: proc(t: ^testing.T) {
	stops := []gtext.Stop{{byte_offset = 0, primary = 20}, {byte_offset = 2, primary = 12}, {byte_offset = 4, primary = 0}}
	left, width, ok := code_cursor_span(stops, 2)
	testing.expect(t, ok && left == 0 && width == 12)
	left, width, ok = code_cursor_span(stops, 1)
	testing.expect(t, ok && left == 12 && width == 8)
	_, _, ok = code_cursor_span(stops, 4)
	testing.expect(t, !ok)
	_, _, ok = code_cursor_span(nil, 0)
	testing.expect(t, !ok)
}

// Draws the pane into a fresh canvas and returns the caret colored quad.
@(private = "file")
drawn_caret :: proc(t: ^testing.T, app: ^sw.App, b: ^Pane_Box) -> (sw.Rect, bool) {
	list: sw.Draw_List
	sw.draw_list_init(&list)
	defer sw.draw_list_destroy(&list)
	pl := b.placement
	c := sw.Canvas {
		list     = &list,
		cache    = &app.host.cache,
		viewport = pl.clip,
		clip     = pl.clip,
		target   = {logical = {960, 600}, pixels = {960, 600}},
	}
	status := code_draw(b, pl, &c)
	testing.expect_value(t, status, sw.Draw_Status.Ok)
	for pin in list.pins {
		sw.tc_unpin(&app.host.cache, pin, 0)
	}
	for quad in list.quads {
		if quad.rgba == CODE_CARET {
			return quad.bounds, true
		}
	}
	return {}, false
}

// A failed shaping step refuses the pointer event instead of reporting column zero.
@(test)
code_pointer_keeps_the_selection_when_shaping_fails :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Code) {return}
	b := ws.boxes[0]
	e := &b.eng
	if !testing.expect(t, sw.host_key(&app.host, {code = 0, text = "hello world\n\nsecond line"}, 1)) {return}
	testing.expect(t, code_layout_adapter(b, b.placement))
	ed.engine_visible_rows(e, &b.rows)
	if !testing.expect(t, len(b.rows) >= 3) {return}
	at :: proc(b: ^Pane_Box, row: int, x: f64) -> [2]f64 {
		return {b.body.x + CODE_GUTTER + x, b.body.y + f64(b.rows[row].top) + f64(b.rows[row].height) / 2}
	}
	click :: proc(ws: ^Workspace, pos: [2]f64, now: u64) {
		_ = route_pointer(ws, {phase = .Down, pos = pos, token = now, click_count = 1}, now)
		_ = route_pointer(ws, {phase = .Up, pos = pos, token = now}, now + 1)
	}
	x := measure_text("hello", f64(ed.engine_font_size(e)))
	click(&ws, at(b, 0, x), 10)
	if !testing.expect_value(t, ed.engine_selection(e).head, uint(5)) {return}

	for fault, i in ([]Code_Shape_Fault{.Line, .Hit}) {
		now := u64(100 * (i + 1))
		b.shape_fault = fault
		click(&ws, at(b, 0, x * 2), now)
		testing.expect_value(t, ed.engine_selection(e), document.Selection{5, 5})
		b.shape_fault = .None
		// A drag that loses shaping keeps what the press selected.
		_ = route_pointer(&ws, {phase = .Down, pos = at(b, 0, x), token = now + 10, click_count = 1}, now + 10)
		b.shape_fault = fault
		_ = route_pointer(&ws, {phase = .Move, pos = at(b, 0, x * 2), any_button = true, token = now + 10}, now + 11)
		testing.expect_value(t, ed.engine_selection(e), document.Selection{5, 5})
		b.shape_fault = .None
		_ = route_pointer(&ws, {phase = .Up, pos = at(b, 0, x), token = now + 10}, now + 12)
		ed.engine_set_selection(e, {5, 5})
	}

	// Column zero is a real answer, a gutter press stays outside the text target and an empty
	// row needs no shaping.
	click(&ws, at(b, 0, 0), 500)
	testing.expect_value(t, ed.engine_selection(e).head, uint(0))
	ed.engine_set_selection(e, {5, 5})
	click(&ws, at(b, 0, -CODE_GUTTER / 2), 600)
	testing.expect_value(t, ed.engine_selection(e).head, uint(5))
	b.shape_fault = .Line
	click(&ws, at(b, 1, x), 700)
	testing.expect_value(t, ed.engine_selection(e).head, uint(12))
	b.shape_fault = .None
}
