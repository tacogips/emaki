#+test
#+build darwin
package emaki_workspace_host

// The Code pane draws, hits and reports from one layout per line. Expected
// positions come from hand expanded text shaped here, never from the pane.

import "core:math"
import "core:strings"
import "core:testing"
import gtext "../../vendor/gekko/text"
import dh "../document_host"
import "../document"
import ed "../editor"
import "../heightmap"
import rl "../rich_layout"
import sw "../strip_window"
import ime "../../vendor/gekko/ime"
import "./code_ime"

// A focused Code pane holding `text`, caret at 0, drawn once, with the text band
// as its input content.
layout_pane :: proc(t: ^testing.T, ws: ^Workspace, app: ^sw.App, text: string, height: f64 = 400) -> (^Pane_Box, bool) {
	if !pointer_fixture(t, ws, app, .Code) {return nil, false}
	b := ws.boxes[0]
	if text != "" {
		_, err := ed.engine_insert_text(&b.eng, text)
		if !testing.expect_value(t, err, ed.Error.None) {return nil, false}
		ed.engine_set_selection(&b.eng, {0, 0})
		ed.engine_scroll_to(&b.eng, 0)
	}
	input_band(b, height)
	draw_pane(t, app, b)
	return b, true
}

input_band :: proc(b: ^Pane_Box, height: f64) {
	b.adapter.content = {left = f32(b.body.x + CODE_GUTTER), top = f32(b.body.y), width = f32(max(b.body.w - CODE_GUTTER, 1)), height = f32(height)}
	b.body_clip = {b.body.x, b.body.y, b.body.w, height}
}

// One frame into a list canvas. The quads are copied for the caller's inspection.
draw_quads :: proc(t: ^testing.T, app: ^sw.App, b: ^Pane_Box, color: [4]f32) -> [dynamic]sw.Rect {
	list: sw.Draw_List
	sw.draw_list_init(&list)
	defer sw.draw_list_destroy(&list)
	c := sw.Canvas{list = &list, cache = &app.host.cache, viewport = b.placement.clip, clip = b.placement.clip,
		target = {logical = {960, 600}, pixels = {960, 600}}}
	testing.expect_value(t, code_draw(b, b.placement, &c), sw.Draw_Status.Ok)
	for pin in list.pins {sw.tc_unpin(&app.host.cache, pin, 0)}
	found := make([dynamic]sw.Rect, context.temp_allocator)
	for quad in list.quads {
		if quad.rgba == color {append(&found, quad.bounds)}
	}
	return found
}

draw_pane :: proc(t: ^testing.T, app: ^sw.App, b: ^Pane_Box) {
	_ = draw_quads(t, app, b, CODE_CARET)
}

// The stops of hand written text in the pane's font.
own_line :: proc(t: ^testing.T, b: ^Pane_Box, text: string) -> (line: gtext.Line, ok: bool) {
	ok = testing.expect_value(t, gtext.line_init(&line, text, "", f64(ed.engine_font_size(&b.eng))), gtext.Error.None)
	return
}

own_x :: proc(t: ^testing.T, line: ^gtext.Line, byte_at: int) -> f64 {
	for s in line.stops {
		if s.byte_offset == byte_at {return s.primary}
	}
	testing.expectf(t, false, "no stop at byte %d", byte_at)
	return -1
}

near :: proc(a, b: f64) -> bool {
	return abs(a - b) < 0.02
}

// The caret rectangle the input method is given, in window points.
caret_at :: proc(t: ^testing.T, b: ^Pane_Box, at: int) -> (rl.Rect, bool) {
	view := ime.View{text = ed.engine_text(code_engine(b))}
	rect, _, ok := code_caret_rect(b, view, at, at)
	testing.expectf(t, ok, "a caret rectangle at %d", at)
	return rect, ok
}

line_height_of :: proc(b: ^Pane_Box) -> f64 {
	return f64(heightmap.line_height(ed.engine_heightmap(code_engine(b))))
}

@(test)
tab_stops_agree :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	// Byte offsets: 猫 0, 😀 3, tab 7, 犬 8, tab 11, X 12, end 13.
	text := "猫😀\t犬\tX"
	b, ok := layout_pane(t, &ws, &app, text)
	if !ok {return}
	// Each scalar is one column and a tab reaches the next multiple of four.
	line, shaped := own_line(t, b, "猫😀  犬   X")
	if !shaped {return}
	defer gtext.line_destroy(&line)
	source := [?]int{0, 3, 7, 8, 11, 12, 13}
	display := [?]int{0, 3, 7, 9, 12, 15, 16}
	content_x := b.body.x + CODE_GUTTER
	for at, i in source {
		want := own_x(t, &line, display[i])
		if rect, got := caret_at(t, b, at); got {
			testing.expectf(t, near(f64(rect.x), content_x + want), "caret %d at %v, want %v", at, rect.x, content_x + want)
		}
		offset, hit := code_shape_hit_row(b, 0, text, f32(want + 0.05), 1)
		testing.expectf(t, hit && offset == uint(at), "hit for %d gives %d", at, offset)
		x, dy, _, placed := code_badge_place(b, 0, at)
		testing.expectf(t, placed && near(x, want) && dy == 0, "badge %d at %v, want %v", at, x, want)
	}
	// Selection of 犬.
	ed.engine_set_selection(&b.eng, {8, 11})
	quads := draw_quads(t, &app, b, CODE_SELECTION)
	if testing.expect_value(t, len(quads), 1) {
		from, to := own_x(t, &line, 9), own_x(t, &line, 12)
		testing.expectf(t, near(quads[0].x, content_x + from) && near(quads[0].width, to - from), "selection %v", quads[0])
	}
	// The lasso box of 犬, with wrap off (the plan) and on (the pane's rows).
	for wrap in ([2]bool{false, true}) {
		if !testing.expect_value(t, set_code_wrap(&ws, ws.dec_keys[b.spec_index], wrap), Error.None) {return}
		draw_pane(t, &app, b)
		proj: Lasso_Projection
		lasso_projection_begin(&proj, b, b.body.x, b.body.y, b.body.w, b.body.h)
		lasso_project_code(&proj, b)
		defer {delete(proj.targets); delete(proj.blocks)}
		testing.expect(t, !proj.failed)
		found := false
		for target in proj.targets {
			x0 := CODE_GUTTER + own_x(t, &line, 9)
			if abs(f64(target.box.x0) - math.floor(x0)) <= 1 {found = true}
		}
		testing.expectf(t, found, "a lasso box starts at the drawn 犬 (wrap %v)", wrap)
	}
}

@(test)
one_key_shapes_one_line :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	LINE :: "let a = f(b);"
	text := strings.repeat(LINE + "\n", 100_000)
	defer delete(text)
	b, ok := layout_pane(t, &ws, &app, text)
	if !ok {return}
	ed.engine_set_selection(&b.eng, {3, 3})
	draw_pane(t, &app, b)
	code_shapes, code_shaped_bytes = 0, 0
	draw_pane(t, &app, b)
	testing.expect_value(t, code_shapes, 0)
	// A key that keeps the line count.
	testing.expect(t, sw.host_key(&app.host, {text = "x"}, 2))
	draw_pane(t, &app, b)
	testing.expectf(t, code_shapes <= 1 && code_shaped_bytes <= len(LINE) + 1, "typing shaped %d lines, %d bytes", code_shapes, code_shaped_bytes)
	code_shapes, code_shaped_bytes = 0, 0
	testing.expect(t, sw.host_key(&app.host, {code = 36, text = "\r"}, 3))
	draw_pane(t, &app, b)
	testing.expectf(t, code_shapes <= 2, "a line break shaped %d lines", code_shapes)
	testing.expect_value(t, document.document_line_count(ed.engine_doc(&b.eng)), 100_002)
	code_shapes = 0
	draw_pane(t, &app, b)
	testing.expect_value(t, code_shapes, 0)
}

// Whether a visual row may start at this byte of the line.
row_start_keeps_clusters :: proc(text: string, at: int) -> bool {
	if at <= 0 || at >= len(text) {return true}
	for bad in ([?]string{"\u0301", "\u200d"}) {
		if strings.has_prefix(text[at:], bad) {return false}
	}
	return !strings.has_suffix(text[:at], "\u200d")
}

@(test)
wrapped_rows_agree :: proc(t: ^testing.T) {
	long := strings.repeat("abcd efgh ij ", 1540) // 20,020 bytes
	defer delete(long)
	texts := [?]string{
		"the quick brown fox jumps over the lazy dog and then keeps running for a while longer",
		"日本語の折り返しを確かめるための長い文章です。改行はありません。これで終わりです。",
		"e\u0301e\u0301e\u0301e\u0301e\u0301 e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301 e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301 e\u0301e\u0301e\u0301e\u0301e\u0301 e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301e\u0301",
		"👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦",
		long,
	}
	for text, which in texts {
		for width in ([?]f64{97, 180, 301}) {
			ws: Workspace
			app: sw.App
			defer drop_pointer_fixture(t, &ws, &app)
			b, ok := layout_pane(t, &ws, &app, text, 1_000_000)
			if !ok {return}
			b.body.w = CODE_GUTTER + width
			input_band(b, 1_000_000)
			if !testing.expect_value(t, set_code_wrap(&ws, ws.dec_keys[b.spec_index], true), Error.None) {return}
			draw_pane(t, &app, b)
			l, built := code_layout(b, text, false)
			if !testing.expect(t, built) {return}
			rows := code_layout_rows(l)
			testing.expectf(t, rows > 1, "text %d wraps at %v", which, width)
			lh := line_height_of(b)
			testing.expect_value(t, f64(heightmap.text_height(ed.engine_heightmap(&b.eng), 0)), f64(rows) * lh)
			for v in 0 ..< rows {
				start := int(l.line.stops[l.breaks[v]].byte_offset)
				testing.expectf(t, row_start_keeps_clusters(text, start), "text %d row %d starts inside a cluster at %d", which, v, start)
			}
			// Every source boundary: the caret, a hit at that caret and the input
			// method name one row and offset. A position that hangs past the edge
			// is clamped there and is not its own hit.
			checked := 0
			for stop, i in l.line.stops {
				at := int(stop.byte_offset)
				row, x := code_layout_caret(l, at)
				if x >= width - 0.01 || i == len(l.line.stops) - 1 && row != rows - 1 {continue}
				rect, got := caret_at(t, b, at)
				if !got {return}
				top := b.body.y + f64(row) * lh - f64(ed.engine_scroll_top(&b.eng))
				same := near(f64(rect.x), b.body.x + CODE_GUTTER + x) && abs(f64(rect.y) - top) < 0.1
				if !testing.expectf(t, same, "text %d width %v offset %d: caret %v, row %d x %v", which, width, at, rect, row, x) {return}
				offset, hit := code_shape_hit_row(b, 0, text, f32(x + 0.05), f32((f64(row) + 0.5) * lh))
				if !testing.expectf(t, hit && offset == uint(at), "text %d width %v: hit at the caret of %d gives %d", which, width, at, offset) {return}
				checked += 1
			}
			testing.expectf(t, checked > rows, "text %d has positions", which)
		}
	}
}

@(test)
caret_at_a_break_is_on_the_next_row :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	text := "aaaa bbbb"
	b, ok := layout_pane(t, &ws, &app, text)
	if !ok {return}
	line, shaped := own_line(t, b, text)
	if !shaped {return}
	defer gtext.line_destroy(&line)
	// "aaaa " and two b fit, the whole second word does not.
	b.body.w = CODE_GUTTER + own_x(t, &line, 7) + 0.5
	input_band(b, 400)
	if !testing.expect_value(t, set_code_wrap(&ws, ws.dec_keys[b.spec_index], true), Error.None) {return}
	draw_pane(t, &app, b)
	lh := line_height_of(b)
	if rect, got := caret_at(t, b, 5); got {
		testing.expectf(t, near(f64(rect.x), b.body.x + CODE_GUTTER) && abs(f64(rect.y) - (b.body.y + lh)) < 0.1, "offset 5 at %v", rect)
	}
	// Far to the right of the first row: the caret stays on that row.
	offset, hit := code_shape_hit_row(b, 0, text, 10_000, f32(lh * 0.5))
	testing.expect(t, hit)
	testing.expect_value(t, offset, 4)
	offset, hit = code_shape_hit_row(b, 0, text, 10_000, f32(lh * 1.5))
	testing.expect(t, hit)
	testing.expect_value(t, offset, 9)
}

@(test)
crlf_draws_and_keeps_bytes :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	text := "ab\r\n\tcd\r\nlone\ry 日本\r\n"
	b, ok := layout_pane(t, &ws, &app, text)
	if !ok {return}
	key := ws.dec_keys[b.spec_index]
	same :: proc(t: ^testing.T, b: ^Pane_Box, text: string, step: string) {
		testing.expectf(t, ed.engine_text(&b.eng) == text, "bytes changed after %s", step)
	}
	same(t, b, text, "draw")
	testing.expect_value(t, set_code_wrap(&ws, key, true), Error.None)
	draw_pane(t, &app, b)
	same(t, b, text, "wrap on")
	testing.expect_value(t, set_code_marks(&ws, key, "test", {{from = 0, to = 6, style = {background = [4]f32{1, 0, 0, 1}}}}), Error.None)
	draw_pane(t, &app, b)
	same(t, b, text, "a mark")
	ed.engine_scroll_to(&b.eng, 10)
	b.body.w = CODE_GUTTER + 40
	draw_pane(t, &app, b)
	same(t, b, text, "scroll and resize")
	testing.expect_value(t, set_code_wrap(&ws, key, false), Error.None)
	draw_pane(t, &app, b)
	same(t, b, text, "wrap off")
}

top_offset :: proc(b: ^Pane_Box) -> uint {
	e := code_engine(b)
	line, _ := heightmap.line_at_height(ed.engine_heightmap(e), ed.engine_scroll_top(e))
	return document.document_line_range(ed.engine_doc(e), line).from
}

settle :: proc(t: ^testing.T, app: ^sw.App, b: ^Pane_Box) -> (frames: int) {
	for b.wrap.index.pending > 0 && frames < 1000 {
		draw_pane(t, app, b)
		frames += 1
	}
	return
}

@(test)
wrap_keeps_the_top_line :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	text := strings.repeat("wwwwwwwwww wwwwwwwwww wwwwwwwwww wwwwwwwwww\nshort\n", 2500)
	defer delete(text)
	b, ok := layout_pane(t, &ws, &app, text)
	if !ok {return}
	key := ws.dec_keys[b.spec_index]
	hm := ed.engine_heightmap(&b.eng)
	ed.engine_scroll_to(&b.eng, heightmap.line_top(hm, 2001))
	draw_pane(t, &app, b)
	want := top_offset(b)
	testing.expect_value(t, document.document_line_at_offset(ed.engine_doc(&b.eng), want), 2001)
	b.body.w = CODE_GUTTER + 150
	if !testing.expect_value(t, set_code_wrap(&ws, key, true), Error.None) {return}
	draw_pane(t, &app, b)
	testing.expect_value(t, top_offset(b), want)
	settle(t, &app, b)
	testing.expect_value(t, top_offset(b), want)
	b.body.w = CODE_GUTTER + 260
	draw_pane(t, &app, b)
	testing.expect_value(t, top_offset(b), want)
	settle(t, &app, b)
	testing.expect_value(t, top_offset(b), want)
	testing.expect_value(t, set_code_wrap(&ws, key, false), Error.None)
	draw_pane(t, &app, b)
	testing.expect_value(t, top_offset(b), want)
}

@(test)
wrap_settles_to_exact_heights :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	WORD :: "wwwwwwwwww "
	text := strings.repeat(WORD + WORD + "wwwwwwwwww\nx\n", 2500)
	defer delete(text)
	b, ok := layout_pane(t, &ws, &app, text)
	if !ok {return}
	line, shaped := own_line(t, b, WORD + "w")
	if !shaped {return}
	defer gtext.line_destroy(&line)
	// One word with its space fits, the next letter does not: three rows.
	b.body.w = CODE_GUTTER + own_x(t, &line, len(WORD)) + 0.5
	if !testing.expect_value(t, set_code_wrap(&ws, ws.dec_keys[b.spec_index], true), Error.None) {return}
	frames := settle(t, &app, b) + 1
	lines := int(document.document_line_count(ed.engine_doc(&b.eng)))
	testing.expect_value(t, b.wrap.index.pending, 0)
	testing.expectf(t, frames <= (lines + CODE_SETTLE_LINES - 1) / CODE_SETTLE_LINES + 1, "%d frames for %d lines", frames, lines)
	hm := ed.engine_heightmap(&b.eng)
	lh := heightmap.line_height(hm)
	wrong := 0
	for i in 0 ..< lines {
		rows: f32 = 3 if i % 2 == 0 && i < 5000 else 1
		if heightmap.text_height(hm, uint(i)) != rows * lh {wrong += 1}
	}
	testing.expect_value(t, wrong, 0)
}

@(test)
wrap_off_leaves_heights_alone :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	text := strings.repeat("a line that is rather long and would wrap in a narrow pane for sure\n", 50)
	defer delete(text)
	b, ok := layout_pane(t, &ws, &app, text)
	if !ok {return}
	b.body.w = CODE_GUTTER + 60
	before := ed.engine_heightmap(&b.eng).rev
	draw_pane(t, &app, b)
	testing.expect(t, sw.host_key(&app.host, {text = "z"}, 2))
	draw_pane(t, &app, b)
	hm := ed.engine_heightmap(&b.eng)
	testing.expect_value(t, hm.rev, before)
	testing.expect_value(t, heightmap.text_height(hm, 0), heightmap.line_height(hm))
	testing.expect(t, !b.wrap.on && len(b.wrap.index.rows) == 0 && raw_data(b.wrap.index.rows) == nil)
}

// Composing in the Code pane without a native view.
compose_fixture :: proc(t: ^testing.T, b: ^Pane_Box) -> bool {
	if !testing.expect(t, code_ime.init(&b.ime, &b.eng, b, {}, b.allocator) == .None) {return false}
	code_ime.publish(&b.ime)
	return true
}

compose :: proc(t: ^testing.T, b: ^Pane_Box, text: string) -> bool {
	got := code_ime.mark(&b.ime, code_ime.capture(&b.ime), text, ime.MISSING, {ime.NOT_FOUND, 0})
	return testing.expect_value(t, got, code_ime.Refusal.None)
}

@(test)
preview_and_commit_share_the_index :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	text := "aaaa bbbb"
	b, ok := layout_pane(t, &ws, &app, text)
	if !ok {return}
	line, shaped := own_line(t, b, text)
	if !shaped {return}
	defer gtext.line_destroy(&line)
	b.body.w = CODE_GUTTER + own_x(t, &line, 9) + 0.5
	if !testing.expect_value(t, set_code_wrap(&ws, ws.dec_keys[b.spec_index], true), Error.None) {return}
	draw_pane(t, &app, b)
	ed.engine_set_selection(&b.eng, {9, 9})
	if !compose_fixture(t, b) {return}
	height :: proc(b: ^Pane_Box) -> f32 {
		return heightmap.text_height(ed.engine_heightmap(code_engine(b)), 0)
	}
	lh := f32(line_height_of(b))
	testing.expect_value(t, height(b), lh)
	if !compose(t, b, "かん") {return}
	draw_pane(t, &app, b)
	testing.expect_value(t, height(b), 2 * lh)
	testing.expect_value(t, code_ime.cancel(&b.ime, code_ime.capture(&b.ime)), code_ime.Refusal.None)
	draw_pane(t, &app, b)
	testing.expect_value(t, height(b), lh)
	testing.expect_value(t, ed.engine_text(&b.eng), text)
	if !compose(t, b, "かん") {return}
	draw_pane(t, &app, b)
	testing.expect_value(t, code_ime.unmark(&b.ime, code_ime.capture(&b.ime)), code_ime.Refusal.None)
	draw_pane(t, &app, b)
	testing.expect_value(t, height(b), 2 * lh)
	testing.expect_value(t, ed.engine_text(&b.eng), "aaaa bbbbかん")
}

@(test)
vim_switch_changes_the_band :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	text := strings.repeat("one two\n", 200)
	defer delete(text)
	b, ok := layout_pane(t, &ws, &app, text)
	if !ok {return}
	key := ws.dec_keys[b.spec_index]
	ed.engine_set_selection(&b.eng, {4, 7})
	ed.engine_scroll_to(&b.eng, 120)
	draw_pane(t, &app, b)
	sel, scroll := ed.engine_selection(&b.eng), ed.engine_scroll_top(&b.eng)
	depth := document.history_undo_depth(ed.engine_history(&b.eng))
	testing.expect(t, b.status_rect.h == 0)
	for on in ([2]bool{true, false}) {
		testing.expect_value(t, set_code_vim(&ws, key, on), Error.None)
		draw_pane(t, &app, b)
		testing.expect_value(t, ed.engine_vim_enabled(&b.eng), on)
		testing.expect_value(t, b.status_rect.h > 0, on)
		testing.expect_value(t, ed.engine_text(&b.eng), text)
		testing.expect_value(t, ed.engine_selection(&b.eng), sel)
		testing.expect_value(t, ed.engine_scroll_top(&b.eng), scroll)
		testing.expect_value(t, document.history_undo_depth(ed.engine_history(&b.eng)), depth)
	}
}

@(test)
vim_switch_during_composition :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	b, ok := layout_pane(t, &ws, &app, "abc")
	if !ok {return}
	key := ws.dec_keys[b.spec_index]
	depth := document.history_undo_depth(ed.engine_history(&b.eng))
	if !compose_fixture(t, b) || !compose(t, b, "かな") {return}
	testing.expect(t, code_composing(b))
	testing.expect_value(t, set_code_vim(&ws, key, true), Error.None)
	testing.expect(t, !code_composing(b))
	testing.expect_value(t, ed.engine_text(&b.eng), "かなabc")
	testing.expect_value(t, document.history_undo_depth(ed.engine_history(&b.eng)), depth + 1)
	testing.expect(t, ed.engine_vim_enabled(&b.eng))
	ws.st.held = key
	testing.expect_value(t, set_code_vim(&ws, key, false), Error.Busy)
	testing.expect_value(t, set_code_wrap(&ws, key, true), Error.Busy)
	testing.expect(t, ed.engine_vim_enabled(&b.eng) && !b.wrap.on)
	ws.st.held = 0
}

@(test)
refused_mark_never_blocks_a_failed_close :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	b, ok := layout_pane(t, &ws, &app, "abc")
	if !ok {return}
	if !compose_fixture(t, b) || !compose(t, b, "かな") {return}
	ws.text_client.owner = b
	ed.engine_set_read_only(&b.eng, true)
	close(&ws)
	testing.expect(t, !ws.closed && code_composing(b), "a refused commit keeps the window and the mark")
	sw.host_fail(&app.host)
	close(&ws)
	testing.expect(t, ws.closed, "a failed host still closes")
}

@(test)
document_vim_motions :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Document) {return}
	b := ws.boxes[0]
	if !testing.expect(t, document_prepare(b)) {return}
	// The document is the single line "select this document text".
	head :: proc(t: ^testing.T, b: ^Pane_Box) -> int {
		sel, ok := dh.selection_bytes(&b.doc_host)
		testing.expect(t, ok)
		return int(sel.head)
	}
	anchor :: proc(t: ^testing.T, b: ^Pane_Box) -> int {
		sel, ok := dh.selection_bytes(&b.doc_host)
		testing.expect(t, ok)
		return int(sel.anchor)
	}
	press :: proc(t: ^testing.T, app: ^sw.App, text: string) {
		testing.expectf(t, sw.host_key(&app.host, {text = text}, 2), "%q is consumed", text)
	}
	shown :: proc(t: ^testing.T, b: ^Pane_Box) -> string {
		v, ok := dh.text(&b.doc_host)
		testing.expect(t, ok)
		return v
	}
	before := strings.clone(shown(t, b), context.temp_allocator)
	start := head(t, b)
	testing.expect_value(t, start, 0)
	press(t, &app, "w")
	testing.expect_value(t, head(t, b), 7)
	press(t, &app, "$")
	testing.expect_value(t, head(t, b), 25) // the end of the line
	press(t, &app, "0")
	testing.expect_value(t, head(t, b), 0)
	press(t, &app, "3")
	press(t, &app, "l")
	testing.expect_value(t, head(t, b), 3)
	press(t, &app, "v")
	press(t, &app, "l")
	press(t, &app, "l")
	testing.expect_value(t, anchor(t, b), 3)
	testing.expect_value(t, head(t, b), 5)
	testing.expect(t, sw.host_key(&app.host, {code = 53}, 3))
	for key in ([?]string{"x", "i", "d"}) {
		press(t, &app, key)
		testing.expect_value(t, shown(t, b), before)
	}
	testing.expect(t, sw.host_key(&app.host, {code = 15, shortcut = 'r', mods = {.Control}}, 4))
	testing.expect_value(t, shown(t, b), before)
	// A Hop label wins over the motion of the same letter.
	if !testing.expect(t, document_prepare(b)) {return}
	// The strip keeps Command-J for itself in this pane, so Hop starts at the pane.
	testing.expect(t, document_key(b, {code = 38, shortcut = 'j', mods = {.Command}}).handled)
	targets, live := dh.hop_targets(&b.doc_host)
	if !testing.expect(t, live && len(targets) > 0) {return}
	first := targets[0]
	label := [1]rune{first.label[0]}
	press(t, &app, strings.clone(string_of_rune(label[0]), context.temp_allocator))
	testing.expect_value(t, head(t, b), int(first.byte))
}

string_of_rune :: proc(r: rune) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_rune(&b, r)
	return strings.to_string(b)
}
