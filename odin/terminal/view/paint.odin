#+build darwin
package terminal_view

import "base:runtime"
import controls "../../controls"
import measure "../../controls/measure"
import "core:strings"
import "core:unicode/utf8"
import "../../document"
import "../../hop"
import gm "../../../vendor/gekko/gpu"
import text "../../../vendor/gekko/text"
import window "../../../vendor/gekko/window"
import term ".."

HINT_TEXT :: "Output immutable | Input confined to shell line | Esc+f: Hop jump"

@(private)
quad :: proc(v: ^View, x, y, w, h: f64, clip: gm.Rect, c: Rgba) {
	if !(w > 0) || !(h > 0) || !finite(x) || !finite(y) || !finite(w) || !finite(h) {
		return
	}
	if _, err := append(&v.quads, gm.Quad{bounds = gm.Rect{x, y, w, h}, clip = clip, rgba = c}); err != nil {
		v.frame_bad = true // the frame is rejected before encoding
	}
}

// push_draw appends one draw; a storage failure marks the whole frame rejected.
@(private)
push_draw :: proc(v: ^View, d: text.Draw) {
	if _, err := append(&v.draws, d); err != nil {
		v.frame_bad = true
	}
}

@(private)
caret_x :: proc(e: ^Row_Entry, src_local: int) -> f64 {
	c, err := text.caret_at(&e.line, src_to_disp(&e.layout, src_local))
	if err != .None {
		return 0
	}
	return c.x
}

// view_draw is the window draw hook body: collect settled images, defer under
// backpressure, then encode one frame. A false return fails the session without a
// submission (the window abandons the frame).
view_draw :: proc(v: ^View, w: ^window.Window, f: window.Frame) -> bool {
	view_collect(v, window.gpu_snapshot(w))
	if view_backpressured(v) {
		return window.defer_frame(w) // coalesce damage; the host timer retries
	}
	if !v.have_metrics || v.m.revision != f.metrics.revision || v.m.width != f.metrics.width || v.m.height != f.metrics.height || v.m.scale != f.metrics.scale || v.m.pixel_w != f.metrics.pixel_w || v.m.pixel_h != f.metrics.pixel_h {
		if !view_resize(v, f.metrics) {
			return false
		}
	}
	return view_encode(v, f.command_buffer, f.pass, f.metrics.width, f.metrics.height)
}

// view_encode builds the quads and sprites of one frame and encodes them in a single
// Clear/Store pass: backgrounds, selection, carets and decorations first, then ink,
// then opaque Hop and header labels. `w`,`h` are the logical size of the target.
view_encode :: proc(v: ^View, cmd: ^gm.Command, rpd: ^gm.Pass, w, h: f64) -> bool {
	if !v.font_ok || .Painter not_in v.up || !finite(w) || !finite(h) || !(w > 0) || !(h > 0) {
		return false
	}
	s := v.s
	view_sync(v)
	view_trim_labels(v)
	clear(&v.quads)
	clear(&v.draws)
	v.frame_bad = false
	full := gm.Rect{0, 0, w, h}
	clear_color := gm.Clear_Color{f64(BG.r), f64(BG.g), f64(BG.b), 1}
	quad(v, 0, 0, w, h, full, BG)
	if v.frame_bad {
		v.stats.frames_rejected += 1
		clear(&v.quads)
		clear(&v.draws)
		return false
	}

	c, cok := content_rect(w, h)
	if !cok {
		v.stats.zero_size_frames += 1
		return encode_now(v, cmd, rpd, w, h, clear_color)
	}
	content := gm.Rect{c.x, c.y, c.w, c.h}
	doc := term.session_document(s)
	rows := view_rows(v)
	v.scroll_y = clamp_scroll_y(v.scroll_y, rows, v.row_h, c.h)
	v.first, v.end = visible_range(v.scroll_y, c.h, v.row_h, rows)

	// Measure and shape the visible rows once; paint and Hop share this range.
	entries, eerr := make([dynamic]^Row_Entry, 0, int(v.end - v.first), context.temp_allocator)
	if eerr != nil {
		v.stats.frames_rejected += 1
		clear(&v.quads)
		clear(&v.draws)
		return false
	}
	widest := 0.0
	for r in v.first ..< v.end {
		e := view_row_entry(v, r)
		if e == nil || !entry_ensure_sprites(v, e) {
			v.stats.frames_rejected += 1
			clear(&v.draws)
			clear(&v.quads)
			return false
		}
		widest = max(widest, e.line.metrics.advance + v.char_w)
		if _, err := append(&entries, e); err != nil {
			v.stats.frames_rejected += 1
			clear(&v.draws)
			clear(&v.quads)
			return false
		}
	}
	v.widest = widest
	v.scroll_x = clamp_scroll_x(v.scroll_x, widest, c.w)

	sel := term.session_selection(s)
	prompt := term.session_prompt_start(s)
	focused := term.session_focused(s)
	composing := v.proj.composing
	head := sel.head
	sel_from, sel_to := document.selection_from(sel), document.selection_to(sel)
	if composing {
		head = prompt + uint(v.proj.live_sel[1])
		sel_from, sel_to = head, head
	}
	prompt_row := document.document_line_at_offset(doc, prompt)
	// While composing, `head` addresses the spliced display source of the prompt row, not
	// the core document, so the document is never indexed with it.
	head_row := prompt_row if composing else document.document_line_at_offset(doc, head)
	shape := term.session_cursor_shape(s)

	// Horizontal reveal of the caret column after an explicit move.
	if v.reveal_x {
		v.reveal_x = false
		if head_row >= v.first && head_row < v.end {
			e := entries[int(head_row - v.first)]
			cx := caret_x(e, int(head - e.from))
			v.scroll_x = reveal_x(v.scroll_x, cx, v.char_w, widest, c.w)
		}
	}

	x0 := c.x - v.scroll_x
	for e, i in entries {
		r := v.first + uint(i)
		top := c.y + f64(r) * v.row_h - v.scroll_y
		base_y := text.baseline_y(e.line.metrics, top, v.row_h)
		row_len := uint(len(e.src))
		row_end := e.from + row_len
		has_lf := r + 1 < rows

		// Row backgrounds: the prompt row and the caret row.
		if r == prompt_row {
			quad(v, c.x, top, c.w, v.row_h, content, SHELL_BG)
		}
		if focused && r == head_row {
			quad(v, c.x, top, c.w, v.row_h, content, CURRENT_ROW)
		}
		// ANSI backgrounds.
		for p in e.pieces {
			if p.style.has_bg {
				xa, xb := caret_x_disp(e, p.from), caret_x_disp(e, p.to)
				quad(v, x0 + xa, top, xb - xa, v.row_h, content, p.style.bg)
			}
		}
		// Selection, including the LF it crosses.
		if !composing && sel_from < sel_to && sel_from <= row_end && sel_to >= e.from {
			lo, hi := max(sel_from, e.from), min(sel_to, row_end)
			include_lf := has_lf && sel_to > row_end
			if lo < hi || include_lf {
				xa := caret_x(e, int(lo - e.from))
				xb := caret_x(e, int(hi - e.from))
				if include_lf {
					xb = max(xb, e.line.metrics.advance) + v.char_w
				}
				quad(v, x0 + xa, top, xb - xa, v.row_h, content, SELECTION)
			}
		}
		// Decorations under the ink.
		for p in e.pieces {
			if p.style.hidden {
				continue
			}
			xa, xb := caret_x_disp(e, p.from), caret_x_disp(e, p.to)
			if p.style.underline {
				quad(v, x0 + xa, base_y + 1.5, xb - xa, 1, content, p.style.ink)
			}
			if p.style.strike {
				quad(v, x0 + xa, base_y - e.line.metrics.ascent * 0.32, xb - xa, 1, content, p.style.ink)
			}
		}
		// IME mark: an underline under the provisional text.
		if composing && e.mark_from >= 0 && e.mark_to > e.mark_from {
			xa, xb := caret_x_disp(e, e.mark_from), caret_x_disp(e, e.mark_to)
			quad(v, x0 + xa, base_y + 2, xb - xa, 2, content, PREEDIT_UL)
		}
		// Caret: a focused block, bar or underline, never a glyph in the text.
		if focused && r == head_row {
			local := int(head - e.from)
			cx := x0 + caret_x(e, local)
			cw := v.char_w
			if head < row_end {
				nx: uint
				if composing {
					_, width := utf8.decode_rune_in_string(e.src[local:])
					nx = head + uint(max(width, 1))
				} else {
					nx = document.document_next_char_boundary(doc, head)
				}
				if nx <= row_end {
					cw = max(caret_x(e, int(nx - e.from)) - caret_x(e, local), 1)
				}
			}
			switch shape {
			case .Bar:
				quad(v, cx, top, 2, v.row_h - ROW_GAP, content, CARET)
			case .Block:
				quad(v, cx, top, cw, v.row_h - ROW_GAP, content, CARET)
			case .Underline:
				quad(v, cx, top + v.row_h - ROW_GAP - 2, cw, 2, content, CARET)
			}
		}
		// Ink: one complete sprite carries color, weight and slant.
		if e.sprite.texture != nil {
			if _, err := append(&v.draws, text.Draw{&e.sprite, {x0, base_y}, content}); err != nil {
				v.stats.frames_rejected += 1
				clear(&v.draws)
				clear(&v.quads)
				return false
			}
		}
	}

	paint_hop_labels(v, entries[:], c, content)
	paint_header(v, w, full)
	if v.frame_bad {
		v.stats.frames_rejected += 1 // storage failed while building the frame: encode nothing
		clear(&v.draws)
		clear(&v.quads)
		return false
	}
	return encode_now(v, cmd, rpd, w, h, clear_color)
}

@(private)
caret_x_disp :: proc(e: ^Row_Entry, disp: int) -> f64 {
	c, err := text.caret_at(&e.line, disp)
	if err != .None {
		return 0
	}
	return c.x
}

@(private)
encode_now :: proc(v: ^View, cmd: ^gm.Command, rpd: ^gm.Pass, w, h: f64, clear_color: gm.Clear_Color) -> bool {
	if err := text.encode_composite(&v.painter, cmd, rpd, {w, h}, v.quads[:], v.draws[:], clear_color); err != .None {
		v.stats.frames_rejected += 1
		return false
	}
	v.stats.frames_encoded += 1
	view_evict(v)
	return true
}

// Opaque badges above ink. Each live target shows only the untyped suffix of its label.
@(private)
paint_hop_labels :: proc(v: ^View, entries: []^Row_Entry, c: Content, content: gm.Rect) {
	if !v.hop_active {
		return
	}
	n := hop.session_count(&v.hop)
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< n {
		t, ok := hop.session_target(&v.hop, i)
		if !ok || t.row < v.first || t.row >= v.end {
			continue
		}
		strings.builder_reset(&sb)
		for r in hop.session_suffix(&v.hop, i) {
			strings.write_rune(&sb, r)
		}
		str := strings.to_string(sb)
		if len(str) == 0 {
			continue
		}
		l := view_label(v, str, .Hop)
		if l == nil || !l.ok || l.sprite.texture == nil {
			continue
		}
		top := c.y + f64(t.row) * v.row_h - v.scroll_y
		bx := c.x - v.scroll_x + f64(t.x)
		by := top + (v.row_h - l.h) / 2 + l.pad + l.asc
		push_draw(v, text.Draw{&l.sprite, {bx + l.pad, by}, content})
	}
}

HOP_BUTTON_LABEL :: "Hop Jump (f)"

@(private)
measure_button_width :: proc(allocator: runtime.Allocator) -> f64 {
	font: text.Font
	if text.font_init(&font, FONT_FAMILY, HINT_SIZE, allocator) != .None do return BUTTON_W
	defer text.font_destroy(&font)
	m, err := text.font_measure(&font, HOP_BUTTON_LABEL)
	if err != .None do return BUTTON_W
	return controls.natural_width(m.advance, {pad = controls.EDGE}, BUTTON_W)
}

// lifetime: v owns the label cache; view_label copies the fitted text into its key.
@(private)
header_label :: proc(v: ^View, str: string, slot: Label_Slot, room: f64) -> ^Label {
	if room <= 0 do return nil
	_, _, pad, size := slot_style(slot)
	font: text.Font
	if text.font_init(&font, FONT_FAMILY, size, v.allocator) != .None do return nil
	defer text.font_destroy(&font)
	buf: [512]u8
	label, _, ok := measure.shorten(buf[:], &font, str, room - 2 * pad, v.allocator, len(buf))
	if !ok do return nil
	return view_label(v, label, slot)
}

@(private)
paint_header :: proc(v: ^View, w: f64, full: gm.Rect) {
	s := v.s
	quad(v, 0, 0, w, HEADER_H, full, HEADER_BG)
	snap := term.session_vim_snapshot(s)
	gap := " " if len(snap.pending) > 0 else ""
	mode := strings.concatenate({"TERM: ", snap.label, gap, snap.pending}, context.temp_allocator)
	bx, by, bw, bh := button_rect(w, v.button_w)
	right := bx - controls.EDGE
	scale := v.scale
	phase := term.session_phase(s)
	if phase == .Running || phase == .Cancelling {
		str := "running…" if phase == .Running else "cancelling…"
		if status := header_label(v, str, .Accent, right - PAD); status != nil && status.ok && status.sprite.texture != nil {
			right -= status.w
			p := controls.place({right, 0, status.w, HEADER_H}, status.text, {align = .Start}, scale)
			push_draw(v, text.Draw{&status.sprite, p.pen, full})
			right -= controls.EDGE
		}
	}
	x := PAD
	clip := gm.Rect{x, 0, max(right - x, 0), HEADER_H}
	if l := header_label(v, mode, .Mode, right - x); l != nil && l.ok && l.sprite.texture != nil {
		p := controls.place({x, 0, l.w, HEADER_H}, l.text, {pad = l.pad}, scale)
		push_draw(v, text.Draw{&l.sprite, p.pen, clip})
		x += l.w + controls.EDGE
	}
	hint := HINT_TEXT
	if v.hop_active {
		hint = strings.concatenate({"HOP ACTIVE (", itoa(view_hop_count(v)), " targets) — type label to jump, Esc to cancel"}, context.temp_allocator)
	}
	if l := header_label(v, hint, .Muted, right - x); l != nil && l.ok && l.sprite.texture != nil {
		p := controls.place({x, 0, right-x, HEADER_H}, l.text, {align = .Start}, scale)
		push_draw(v, text.Draw{&l.sprite, p.pen, {x, 0, right-x, HEADER_H}})
	}
	quad(v, bx, by, bw, bh, full, ACCENT)
	if l := header_label(v, HOP_BUTTON_LABEL, .Button, bw); l != nil && l.ok && l.sprite.texture != nil {
		p := controls.place({bx, by, bw, bh}, l.text, {pad = l.pad}, scale)
		push_draw(v, text.Draw{&l.sprite, p.pen, {bx, by, bw, bh}})
	}
}

@(private)
itoa :: proc(n: uint) -> string {
	buf: [20]u8
	i := len(buf)
	x := n
	if x == 0 {
		i -= 1
		buf[i] = '0'
	}
	for x > 0 {
		i -= 1
		buf[i] = u8('0' + x % 10)
		x /= 10
	}
	s, _ := strings.clone(string(buf[i:]), context.temp_allocator)
	return s
}
