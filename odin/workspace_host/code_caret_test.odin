#+test
#+build darwin
package emaki_workspace_host

// The Code pane's clipped caret and range rectangles, against stops the test shapes itself.

import "core:mem"
import "core:strings"
import "core:testing"
import gtext "../../vendor/gekko/text"
import ime "../../vendor/gekko/ime"
import ed "../editor"
import sw "../strip_window"
import dec "./decision"

@(private = "file")
Want :: struct {
	left, width: f64,
	end:         int,
	ok:          bool,
}

// The fragment from start to limit whose every caret position stays inside [0, edge].
@(private = "file")
expected :: proc(t: ^testing.T, row: string, size: f64, start, limit: int, edge: f64) -> (w: Want) {
	line: gtext.Line
	if !testing.expect_value(t, gtext.line_init(&line, row, "", size), gtext.Error.None) {return}
	defer gtext.line_destroy(&line)
	at, err := gtext.caret_at(&line, start)
	if !testing.expect_value(t, err, gtext.Error.None) || at.x < 0 || at.x > edge {return}
	lo, hi := at.x, at.x
	end := start
	for s in gtext.line_stops(&line) {
		if s.byte_offset <= start || end >= limit {continue}
		if s.primary < 0 || s.primary > edge {break}
		lo, hi = min(lo, s.primary), max(hi, s.primary)
		end = min(s.byte_offset, limit)
	}
	return {lo, hi - lo, end, end > start || limit <= start}
}

@(private = "file")
caret_fixture :: proc(t: ^testing.T, ws: ^Workspace, app: ^sw.App, text: string, width: f64) -> (^Pane_Box, ime.View, bool) {
	if !pointer_fixture(t, ws, app, .Code) {return nil, {}, false}
	b := ws.boxes[0]
	if _, err := ed.engine_insert_text(&b.eng, text); !testing.expect_value(t, err, ed.Error.None) {return nil, {}, false}
	b.adapter.content = {left = 10, top = 20, width = f32(width), height = 400}
	b.body_clip = dec.Rect{0, 0, 1_000_000, 2000}
	return b, ime.View{text = ed.engine_text(&b.eng)}, true
}

@(private = "file")
refuse_all :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	return nil, .Out_Of_Memory
}

@(private = "file")
LONG := "abcdef ghij "

@(test)
code_caret_shapes_a_long_row_once :: proc(t: ^testing.T) {
	row := strings.repeat(LONG, 60, context.temp_allocator)
	for width in ([?]f64{40, 137, 512, 100000}) {
		for start in ([?]int{0, 7}) {
			ws: Workspace
			app: sw.App
			defer drop_pointer_fixture(t, &ws, &app)
			b, view, ok := caret_fixture(t, &ws, &app, row, width)
			if !ok {return}
			size := f64(ed.engine_font_size(&b.eng))
			want := expected(t, row, size, start, len(row), width)
			code_shapes, code_shaped_bytes = 0, 0
			rect, end, got := code_caret_rect(b, view, start, len(row))
			testing.expectf(t, code_shapes <= 1 && code_shaped_bytes <= len(row), "width %v start %d: %d shapes of %d bytes", width, start, code_shapes, code_shaped_bytes)
			testing.expect_value(t, got, want.ok)
			if !want.ok {continue}
			testing.expectf(t, end == want.end, "width %v start %d: end %d, want %d", width, start, end, want.end)
			testing.expectf(t, abs(f64(rect.x) - 10 - want.left) < 0.01 && abs(f64(rect.w) - want.width) < 0.01,
				"width %v start %d: x %v w %v, want %v %v", width, start, rect.x, rect.w, want.left + 10, want.width)
			testing.expect_value(t, rect.y, 20)
			// The caret alone.
			code_shapes = 0
			caret, caret_end, caret_ok := code_caret_rect(b, view, start, start)
			point := expected(t, row, size, start, start, width)
			testing.expect(t, caret_ok && code_shapes <= 1 && caret.w == 0 && caret_end == start && abs(f64(caret.x) - 10 - point.left) < 0.01)
		}
	}
}

@(test)
code_caret_follows_clusters_and_directions :: proc(t: ^testing.T) {
	// Combining marks, Hebrew inside Latin and a surrogate pair.
	row := "ae\u0301o\u0308 abc \u05D0\u05D1\u05D2 def 😀 tail"
	for width in ([?]f64{3, 14, 30, 60, 90, 130, 2000}) {
		for start in ([?]int{0, 1, 9, 13}) {
			ws: Workspace
			app: sw.App
			defer drop_pointer_fixture(t, &ws, &app)
			b, view, ok := caret_fixture(t, &ws, &app, row, width)
			if !ok {return}
			size := f64(ed.engine_font_size(&b.eng))
			want := expected(t, row, size, start, len(row), width)
			code_shapes = 0
			rect, end, got := code_caret_rect(b, view, start, len(row))
			testing.expect(t, code_shapes <= 1)
			testing.expectf(t, got == want.ok, "width %v start %d: ok %v", width, start, got)
			if !got || !want.ok {continue}
			testing.expectf(t, end == want.end, "width %v start %d: end %d, want %d", width, start, end, want.end)
			testing.expectf(t, abs(f64(rect.x) - 10 - want.left) < 0.01 && abs(f64(rect.w) - want.width) < 0.01,
				"width %v start %d: x %v w %v, want %v %v", width, start, rect.x, rect.w, want.left + 10, want.width)
		}
	}
}

@(test)
code_caret_reports_shaping_failure :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	b, view, ok := caret_fixture(t, &ws, &app, "some text", 400)
	if !ok {return}
	_, _, before := code_caret_rect(b, view, 2, 6)
	testing.expect(t, before)
	// Without the cached layout the row has to be shaped again, from the box's allocator.
	code_lines_destroy(b)
	saved := b.allocator
	defer b.allocator = saved
	b.allocator = {refuse_all, nil}
	_, end, got := code_caret_rect(b, view, 2, 6)
	testing.expect(t, !got && end == 0)
}
