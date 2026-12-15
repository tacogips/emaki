#+build darwin
package emaki_strip_window_example

// An editable text pane over odin/editor.Engine: insertion, deletion, selection, undo,
// caret movement and scrolling. Visible rows and the caret are drawn from engine state
// through the host's typed canvas; text shaping (including Japanese fallback) is the host's
// cached CoreText path. Edits survive stacking, hiding and virtualization because the engine
// lives in the pane, not in the host.

import "base:runtime"
import "../../document"
import "../../editor"
import sw ".."
import gtext "../../../vendor/gekko/text"

EDITOR_BG :: [4]f32{0.11, 0.12, 0.15, 1}
EDITOR_TEXT :: [4]f32{0.92, 0.93, 0.95, 1}
EDITOR_CARET :: [4]f32{1.0, 0.85, 0.40, 1}
EDITOR_SELECTION :: [4]f32{0.30, 0.50, 0.90, 0.40}
EDITOR_PAD :: 10.0
EDITOR_CARET_W :: 1.5

Editor_Pane :: struct {
	allocator:  runtime.Allocator,
	eng:        editor.Engine,
	rows:       [dynamic]editor.Visible_Row,
	tier:       sw.Tier,
	focused:    bool,
	paused:     bool, // Offscreen: derived work paused, edits kept
	bounds:     sw.Rect,
	anchor_set: bool,
	visibility: int,
	layouts:    int,
	draws:      int,
	events:     int,
	synthetic:  int,
	cancels:    int,
}

editor_pane_new :: proc(initial: string, allocator := context.allocator) -> ^Editor_Pane {
	p := new(Editor_Pane, allocator)
	if p == nil {
		return nil
	}
	p.allocator = allocator
	cfg := editor.config_default()
	cfg.line_numbers = false
	if editor.engine_init(&p.eng, initial, cfg, allocator) != .None {
		free(p, allocator)
		return nil
	}
	p.rows = make([dynamic]editor.Visible_Row, 0, 32, allocator)
	return p
}

editor_ops :: proc() -> sw.Pane_Ops {
	return sw.Pane_Ops {
		visibility = editor_visibility,
		layout = editor_layout,
		draw = editor_draw,
		focus = editor_focus,
		event = editor_event,
		destroy = editor_destroy,
	}
}

editor_text :: proc(p: ^Editor_Pane) -> string {
	return editor.engine_text(&p.eng)
}

editor_visibility :: proc(id: sw.Pane_Id, user: rawptr, tier: sw.Tier) {
	p := (^Editor_Pane)(user)
	p.tier = tier
	p.paused = tier == .Offscreen
	p.visibility += 1
	if p.paused {
		clear(&p.rows) // derived data may be discarded; the document is kept
	}
}

editor_layout :: proc(id: sw.Pane_Id, user: rawptr, pl: sw.Placement) {
	p := (^Editor_Pane)(user)
	p.layouts += 1
	p.bounds = pl.bounds
	editor.engine_set_viewport_height(&p.eng, f32(pl.bounds.height))
}

editor_focus :: proc(id: sw.Pane_Id, user: rawptr, active: bool) {
	p := (^Editor_Pane)(user)
	p.focused = active
	if !active {
		editor.engine_on_blur(&p.eng)
	}
}

// Width of `text` in points at `size`.
measure :: proc(text: string, size: f64) -> f64 {
	if len(text) == 0 {
		return 0
	}
	line: gtext.Line
	if gtext.line_init(&line, text, "", size) != .None {
		return 0
	}
	defer gtext.line_destroy(&line)
	return gtext.line_metrics(&line).advance
}

// Byte offset within `text` nearest to x points from the line origin.
hit_byte :: proc(text: string, size, x: f64) -> int {
	if len(text) == 0 {
		return 0
	}
	line: gtext.Line
	if gtext.line_init(&line, text, "", size) != .None {
		return 0
	}
	defer gtext.line_destroy(&line)
	caret, err := gtext.hit_test(&line, x)
	if err != .None {
		return 0
	}
	return caret.byte_offset
}

editor_draw :: proc(id: sw.Pane_Id, user: rawptr, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	p := (^Editor_Pane)(user)
	p.draws += 1
	b := pl.bounds
	_ = sw.canvas_fill(c, b, EDITOR_BG)
	editor.engine_visible_rows(&p.eng, &p.rows)
	size := f64(editor.engine_font_size(&p.eng))
	sel := editor.engine_selection(&p.eng)
	sel_from, sel_to := min(sel.anchor, sel.head), max(sel.anchor, sel.head)
	for row in p.rows {
		top := b.y + f64(row.top)
		h := f64(row.height)
		if sel_from != sel_to && sel_from <= row.range.to && sel_to >= row.range.from {
			a := max(sel_from, row.range.from) - row.range.from
			e := min(sel_to, row.range.to) - row.range.from
			x0 := measure(row.text[:int(a)], size)
			x1 := measure(row.text[:int(e)], size)
			_ = sw.canvas_fill(c, sw.Rect{b.x + EDITOR_PAD + x0, top, max(x1 - x0, 3), h}, EDITOR_SELECTION)
		}
		if len(row.text) > 0 {
			_, _ = sw.canvas_text(c, row.text, b.x + EDITOR_PAD, top, h, size, EDITOR_TEXT)
		}
		if p.focused && sel.head >= row.range.from && sel.head <= row.range.to {
			x := measure(row.text[:int(sel.head - row.range.from)], size)
			_ = sw.canvas_fill(c, sw.Rect{b.x + EDITOR_PAD + x, top, EDITOR_CARET_W, h}, EDITOR_CARET)
		}
	}
	return .Ok
}

// Row under a pane-local y, or false.
row_at :: proc(p: ^Editor_Pane, y: f64) -> (row: editor.Visible_Row, ok: bool) {
	editor.engine_visible_rows(&p.eng, &p.rows)
	for r in p.rows {
		if y >= f64(r.top) && y < f64(r.top) + f64(r.height) {
			return r, true
		}
	}
	return {}, false
}

place_caret :: proc(p: ^Editor_Pane, local: [2]f64, extend: bool) -> bool {
	row, ok := row_at(p, local[1])
	if !ok {
		return false
	}
	size := f64(editor.engine_font_size(&p.eng))
	off := row.range.from + uint(hit_byte(row.text, size, local[0] - EDITOR_PAD))
	cur := editor.engine_selection(&p.eng)
	if extend {
		editor.engine_set_selection(&p.eng, document.selection_make(cur.anchor, off))
	} else {
		editor.engine_set_selection(&p.eng, document.selection_cursor(off))
	}
	return true
}

edited :: proc(p: ^Editor_Pane, applied: bool, err: editor.Error) -> sw.Reply {
	if err != .None || !applied {
		return {}
	}
	editor.engine_scroll_to_caret(&p.eng)
	return sw.Reply{handled = true, damage = true}
}

editor_event :: proc(id: sw.Pane_Id, user: rawptr, e: sw.Event) -> sw.Reply {
	p := (^Editor_Pane)(user)
	p.events += 1
	switch ev in e {
	case sw.Pointer_Event:
		if ev.source == .Synthetic {
			p.synthetic += 1
			return {}
		}
		if ev.button != .Left {
			return {}
		}
		switch ev.phase {
		case .Down:
			if place_caret(p, ev.local, .Shift in ev.mods) {
				return sw.Reply{handled = true, damage = true, capture = .Acquire}
			}
			return sw.Reply{handled = true, capture = .Acquire}
		case .Move:
			if place_caret(p, ev.local, true) {
				return sw.Reply{handled = true, damage = true}
			}
		case .Up:
			return sw.Reply{handled = true, capture = .Release}
		}
	case sw.Key_Event:
		return editor_key(p, ev)
	case sw.Text_Event:
		applied, err := editor.engine_insert_text(&p.eng, ev.text)
		return edited(p, applied, err)
	case sw.Wheel_Event:
		dy := ev.dy * (20 if ev.lines else 1)
		editor.engine_scroll_by(&p.eng, f32(-dy))
		return sw.Reply{handled = true, damage = true}
	case sw.Cancel_Event:
		p.cancels += 1
	}
	return {}
}

moved :: proc() -> sw.Reply {
	return sw.Reply{handled = true, damage = true}
}

editor_key :: proc(p: ^Editor_Pane, k: sw.Key_Event) -> sw.Reply {
	extend := .Shift in k.mods
	if .Command in k.mods {
		switch k.code {
		case 0: // A
			editor.engine_select_all(&p.eng)
			return moved()
		case 6: // Z
			if extend {
				applied, err := editor.engine_redo(&p.eng)
				return edited(p, applied, err)
			}
			applied, err := editor.engine_undo(&p.eng)
			return edited(p, applied, err)
		}
		return {}
	}
	switch k.code {
	case 51: // Backspace
		applied, err := editor.engine_delete_backward(&p.eng)
		return edited(p, applied, err)
	case 117: // Forward delete
		applied, err := editor.engine_delete_forward(&p.eng)
		return edited(p, applied, err)
	case 36, 76: // Return, Enter
		applied, err := editor.engine_insert_text(&p.eng, "\n")
		return edited(p, applied, err)
	case 123:
		editor.engine_move_left(&p.eng, extend)
		return moved()
	case 124:
		editor.engine_move_right(&p.eng, extend)
		return moved()
	case 126:
		editor.engine_move_up(&p.eng, extend)
		return moved()
	case 125:
		editor.engine_move_down(&p.eng, extend)
		return moved()
	case 115:
		editor.engine_move_line_start(&p.eng, extend)
		return moved()
	case 119:
		editor.engine_move_line_end(&p.eng, extend)
		return moved()
	}
	return {}
}

editor_destroy :: proc(id: sw.Pane_Id, user: rawptr) {
	p := (^Editor_Pane)(user)
	delete(p.rows)
	editor.engine_destroy(&p.eng)
	a := p.allocator
	free(p, a)
}
