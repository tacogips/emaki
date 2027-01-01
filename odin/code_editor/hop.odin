// Rust key_down gives the Hop session precedence over every other key, starts a
// word hop on Command-J and submits on Command-Enter. The session generation is
// the engine revision, so any edit between a start and a key cancels without a
// jump. A jump only moves the selection.
package emaki_code_editor

import controls "../controls"
import "core:math"
import "core:unicode/utf8"
import ci "../code_input"
import "../document"
import ed "../editor"
import hp "../hop/session"
import ui "../../vendor/gekko/ui"

HOP_CHORD_KEY :: "j"

// Encoded bytes of one badge label.
HOP_LABEL_BYTES :: 16

Rect :: struct {
	x, y, w, h: f64,
}

Hop_Style :: struct {
	fill, text:   [4]f32,
	pad_x, pad_y: f64,
}

// Amber with dark ink, distinct from every code pane color.
hop_style_default :: proc() -> Hop_Style {
	return {fill = {0.98, 0.78, 0.16, 1}, text = {0.08, 0.09, 0.12, 1}, pad_x = controls.BADGE_PAD}
}

// Advance of a row prefix or a label. False reports a shaping failure.
Measure_Proc :: proc(user: rawptr, text: string, size: f64) -> (advance: f64, ok: bool)

Overlay_Sink :: struct {
	user: rawptr,
	fill: proc(user: rawptr, r: Rect, rgba: [4]f32) -> bool,
	text: proc(user: rawptr, s: string, x, y, h, size: f64, rgba: [4]f32) -> (f64, bool),
}

Badge :: struct {
	rect:      Rect, // clipped to the text band
	x, y, h:   f64, // unclipped pen origin
	label:     [HOP_LABEL_BYTES]u8,
	label_len: int,
}

badge_label :: proc(badge: ^Badge) -> string {
	return string(badge.label[:badge.label_len])
}

@(private)
from_hop :: proc(err: hp.Error) -> ed.Error {
	#partial switch err {
	case .None: return .None
	case .Allocation: return .Out_Of_Memory
	case .Overflow: return .Overflow
	}
	return .Invalid_Config
}

// A live session owns every key. Escape cancels it. Other keys are not handled,
// so a later committed scalar still reaches hop_text. Both chords need exactly
// the Command modifier.
hop_key :: proc(r: Host_Refs, key: string, mods: ci.Key_Mods) -> Key_Outcome {
	if hp.session_active(r.hop) {
		if key == ci.KEY_ESCAPE_NAME {
			hp.session_cancel(r.hop)
			return {owned = true, handled = true, damage = true}
		}
		return {owned = true}
	}
	if mods != (ci.Key_Mods{cmd = true}) {return {}}
	switch key {
	case ci.KEY_ENTER_NAME: return {owned = true, handled = true, submitted = true}
	case HOP_CHORD_KEY: return hop_start(r)
	}
	return {}
}

hop_start :: proc(r: Host_Refs) -> Key_Outcome {
	if !r.hop.ready {
		if err := hp.session_init(r.hop, hp.DEFAULT_KEYS, r.allocator, .Rust); err != .None {
			return {owned = true, handled = true, err = from_hop(err)}
		}
	}
	from, to := ed.engine_visible_lines(r.engine)
	res, err := hp.session_start(r.hop, ed.engine_doc(r.engine), .Word,
		{head = ed.engine_selection(r.engine).head, row_from = from, row_to = to},
		ed.engine_revision(r.engine))
	if err != .None {
		hp.session_cancel(r.hop)
		return {owned = true, handled = true, err = from_hop(err)}
	}
	return hop_apply(r.engine, res)
}

// The first scalar of committed text is the label key. A malformed scalar
// cancels as invalid input.
hop_text :: proc(r: Host_Refs, text: string) -> Key_Outcome {
	if !hp.session_active(r.hop) || len(text) == 0 {return {}}
	scalar, width := utf8.decode_rune_in_string(text)
	if scalar == utf8.RUNE_ERROR && width <= 1 {scalar = -1}
	res, err := hp.session_feed(r.hop, ed.engine_doc(r.engine), scalar, ed.engine_revision(r.engine))
	if err != .None {
		hp.session_cancel(r.hop)
		return {owned = true, handled = true, damage = true, err = from_hop(err)}
	}
	return hop_apply(r.engine, res)
}

hop_apply :: proc(e: ^ed.Engine, res: hp.Result) -> Key_Outcome {
	if res.kind == .Jump {
		ed.engine_set_selection(e, document.selection_cursor(res.byte))
	}
	return {owned = true, handled = true, damage = true}
}

// The single visibility gate. proofs/Keymap.lean states the same conjunction.
hop_badges_visible :: proc(s: ^hp.Session, e: ^ed.Engine, focused, composing: bool) -> bool {
	return hp.session_active(s) &&
		hp.session_phase(s) == .Choosing &&
		s.generation == ed.engine_revision(e) &&
		focused && !composing
}

// Where a target byte of a line is drawn, for a host that wraps or expands
// text: x from the gutter, y from the line top and the height of its row.
Place_Proc :: #type proc(user: rawptr, line: uint, at: int) -> (x, dy, h: f64, ok: bool)

// Replaces `out` with the badges of the live targets, farthest first, so the
// nearest rank paints last. A session that may not show badges is cancelled
// here, so no stale label survives a paint. False reports a measure or
// allocation failure.
hop_place_badges :: proc(
	s: ^hp.Session,
	e: ^ed.Engine,
	rows: []ed.Visible_Row,
	body: Rect,
	gutter: f64,
	clip: Rect,
	focused, composing: bool,
	style: Hop_Style,
	measure: Measure_Proc,
	user: rawptr,
	out: ^[dynamic]Badge,
	place: Place_Proc = nil,
) -> bool {
	clear(out)
	if !hop_badges_visible(s, e, focused, composing) {
		hp.session_cancel(s)
		return true
	}
	size := f64(ed.engine_font_size(e))
	band := Rect{body.x + gutter, body.y, max(body.w - gutter, 0), body.h}
	for i := int(hp.session_count(s)) - 1; i >= 0; i -= 1 {
		target, ok := hp.session_target(s, uint(i))
		if !ok {continue}
		for row in rows {
			if target.row != row.index || target.byte < row.range.from || target.byte > row.range.to {continue}
			at := int(target.byte - row.range.from)
			if at > len(row.text) || at < len(row.text) && !utf8.rune_start(row.text[at]) {return false}
			badge: Badge
			badge.label_len = hp.label_write(badge.label[:], hp.session_suffix(s, uint(i)))
			offset, dy, height: f64
			offset_ok: bool
			if place != nil {
				offset, dy, height, offset_ok = place(user, row.index, at)
			} else {
				offset, offset_ok = measure(user, row.text[:at], size)
				height = f64(row.height)
			}
			width, width_ok := measure(user, badge_label(&badge), size)
			if !offset_ok || !width_ok || !finite(offset) || !finite(width) {return false}
			badge.x, badge.y, badge.h = body.x + gutter + offset, body.y + f64(row.top) + dy, height
			full := Rect{badge.x, badge.y, width + 2 * style.pad_x, badge.h}
			badge.rect = intersect(intersect(full, band), clip)
			if !(badge.rect.w > 0 && badge.rect.h > 0) {break}
			if _, err := append(out, badge); err != nil {return false}
			break
		}
	}
	return true
}

hop_paint_badges :: proc(badges: []Badge, font_size: f64, style: Hop_Style, sink: Overlay_Sink) -> bool {
	for &badge in badges {
		if !sink.fill(sink.user, badge.rect, style.fill) {return false}
		label := badge_label(&badge)
		x := badge.x + style.pad_x
		for len(label) > 0 {
			n := hp.label_run(label)
			advance, ok := sink.text(sink.user, label[:n], x, badge.y, badge.h, font_size, style.text)
			if !ok {return false}
			x += advance
			label = label[n:]
		}
	}
	return true
}

@(private)
finite :: proc(v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

// Half-open overlap; the zero rectangle when it is empty.
@(private)
intersect :: proc(a, b: Rect) -> Rect {
	r, _ := ui.area_intersect(a, b)
	return r
}
