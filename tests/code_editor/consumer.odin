// A standalone public consumer of odin/code_input and odin/code_editor. It has
// its own clipboard, text measure and overlay sink and no workspace host.
package code_editor_consumer

import ci "../../odin/code_input"
import ce "../../odin/code_editor"
import ed "../../odin/editor"

ADVANCE :: 8.0
GUTTER :: 30.0
BODY :: ce.Rect{0, 0, 400, 200}

Board :: struct {
	data: [128]u8,
	n:    int,
}

clipboard :: proc(board: ^Board) -> ci.Clipboard {
	return {
		user = board,
		read = proc(user: rawptr) -> (string, bool, bool) {
			b := (^Board)(user)
			return string(b.data[:b.n]), b.n > 0, true
		},
		write = proc(user: rawptr, value: string) -> bool {
			b := (^Board)(user)
			if len(value) > len(b.data) {return false}
			b.n = copy(b.data[:], value)
			return true
		},
	}
}

// What one paint of the overlay reached the sink with.
Frame :: struct {
	fills, texts: int,
	labels:       [16]u8,
	label_len:    int,
}

sink :: proc(frame: ^Frame) -> ce.Overlay_Sink {
	return {
		user = frame,
		fill = proc(user: rawptr, _: ce.Rect, _: [4]f32) -> bool {
			(^Frame)(user).fills += 1
			return true
		},
		text = proc(user: rawptr, s: string, _, _, _, _: f64, _: [4]f32) -> (f64, bool) {
			f := (^Frame)(user)
			f.texts += 1
			f.label_len += copy(f.labels[f.label_len:], s)
			return f64(len(s)) * ADVANCE, true
		},
	}
}

measure :: proc(_: rawptr, text: string, _: f64) -> (f64, bool) {
	return f64(len(text)) * ADVANCE, true
}

// Places and paints the overlay as a host would after painting its rows.
paint_overlay :: proc(editor: ^ce.Editor, focused: bool) -> (frame: Frame, ok: bool) {
	engine := ce.visible_engine(editor)
	rows: [dynamic]ed.Visible_Row
	defer delete(rows)
	ed.engine_visible_rows(engine, &rows)
	badges: [dynamic]ce.Badge
	defer delete(badges)
	style := ce.hop_style_default()
	ce.hop_place_badges(&editor.hop, engine, rows[:], BODY, GUTTER, BODY,
		focused, ce.composing(editor), style, measure, nil, &badges) or_return
	ok = ce.hop_paint_badges(badges[:], f64(ed.engine_font_size(engine)), style, sink(&frame))
	return
}
