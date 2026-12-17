#+build darwin
package terminal_view

import "core:strings"
import "core:unicode/utf8"
import "../../document"
import "../../hop"
import "../../vim"
import gm "../../../vendor/gekko/gpu"
import text "../../../vendor/gekko/text"
import window "../../../vendor/gekko/window"
import term ".."

Frame_Failure :: enum {None, Allocation, Retained, Hop_Cancel, Permanent, Encode}

@(private)
reject_frame :: proc(v: ^View, cause: Frame_Failure) {
	if v.failure == .None {v.failure = cause}
}

@(private)
reject_text :: proc(v: ^View, err: text.Error) {
	reject_frame(v, .Allocation if err == .Allocation else .Permanent)
}

@(private)
can_defer :: proc(cause: Frame_Failure) -> bool {
	return cause == .Allocation || cause == .Retained || cause == .Hop_Cancel
}

HINT_TEXT :: "Output immutable | Input confined to shell line | Esc+f: Hop jump"

@(private)
quad :: proc(v: ^View, x, y, w, h: f64, clip: gm.Rect, c: Rgba) {
	if v.failure != .None {return}
	if !(w > 0) || !(h > 0) || !finite(x) || !finite(y) || !finite(w) || !finite(h) {
		return
	}
	if _, err := append(&v.quads, gm.Quad{bounds = gm.Rect{x, y, w, h}, clip = clip, rgba = c}); err != nil {
		reject_frame(v, .Allocation) // the frame is rejected before encoding
	}
}

// push_draw appends one draw; a storage failure marks the whole frame rejected.
@(private)
push_draw :: proc(v: ^View, d: text.Draw) {
	if v.failure != .None {return}
	if _, err := append(&v.draws, d); err != nil {
		reject_frame(v, .Allocation)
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

// The shaping engine may expose several byte stops at the same position (for
// example a base character and its combining mark). Skip those stops so the
// caret covers the shaped cluster rather than a one-point sliver.
@(private)
caret_cluster_bounds :: proc(stops: []text.Stop, offset: int, x, fallback: f64) -> (left, width: f64) {
	lo, hi := 0, len(stops)
	for lo < hi {
		mid := lo + (hi-lo)/2
		if stops[mid].byte_offset <= offset {lo = mid+1} else {hi = mid}
	}
	for stop in stops[lo:] {
		if stop.primary != x {
			return min(x, stop.primary), max(abs(stop.primary - x), 1)
		}
	}
	return x, fallback
}

// view_draw is the window draw hook body: collect settled images, defer under
// backpressure, then encode one frame. A false return fails the session without a
// submission (the window abandons the frame).
view_draw :: proc(v: ^View, w: ^window.Window, f: window.Frame) -> bool {
	view_collect(v, window.gpu_snapshot(w))
	if view_backpressured(v) {
		return defer_draw(v, w)
	}
	if !v.have_metrics || v.m.revision != f.metrics.revision || v.m.width != f.metrics.width || v.m.height != f.metrics.height || v.m.scale != f.metrics.scale || v.m.pixel_w != f.metrics.pixel_w || v.m.pixel_h != f.metrics.pixel_h {
		if !view_resize(v, f.metrics) {
			v.pending_retry = false
			return false
		}
	}
	ok := view_encode(v, f.command_buffer, f.pass, f.metrics.width, f.metrics.height)
	if !ok && can_defer(v.failure) {
		return defer_draw(v, w)
	}
	v.pending_retry = false
	v.deferrals = 0
	return ok
}

@(private)
defer_draw :: proc(v: ^View, w: ^window.Window) -> bool {
	v.pending_retry = v.deferrals < 64 && window.defer_frame(w)
	if v.pending_retry {
		v.deferrals += 1
	}
	return v.pending_retry
}

// view_encode builds the quads and sprites of one frame and encodes them in a single
// Clear/Store pass: backgrounds, selection, carets and decorations first, then ink,
// then opaque Hop and header labels. `w`,`h` are the logical size of the target.
view_encode :: proc(v: ^View, cmd: ^gm.Command, rpd: ^gm.Pass, w, h: f64) -> bool {
	v.hop_rejected = false
	clear(&v.quads)
	clear(&v.draws)
	v.failure = .None
	ok := build_frame(v, cmd, rpd, w, h)
	if v.hop_rejected {
		view_hop_cancel(v)
	}
	if !ok {
		reject_frame(v, .Permanent)
		v.stats.frames_rejected += 1
		clear(&v.draws)
		clear(&v.quads)
	}
	return ok
}

@(private)
build_frame :: proc(v: ^View, cmd: ^gm.Command, rpd: ^gm.Pass, w, h: f64) -> bool {
	if !v.font_ok || .Painter not_in v.up || !finite(w) || !finite(h) || !(w > 0) || !(h > 0) {
		return false
	}
	pixels := gm.target_size(gm.color_target(rpd))
	scale, valid := text.scale_for_target(w, h, pixels.x, pixels.y)
	if !valid || !pixels_ok(pixels.x, pixels.y) {return false}
	if scale != v.scale {
		view_retire_sprites(v, 0)
		v.scale = scale
	}
	s := v.s
	view_sync(v)
	view_trim_labels(v)
	full := gm.Rect{0, 0, w, h}
	clear_color := gm.Clear_Color{f64(BG.r), f64(BG.g), f64(BG.b), 1}
	quad(v, 0, 0, w, h, full, BG)
	if v.failure != .None {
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
		reject_frame(v, .Allocation)
		return false
	}
	widest := 0.0
	for r in v.first ..< v.end {
		e := view_row_entry(v, r)
		if e == nil {
			return false
		}
		widest = max(widest, e.line.metrics.advance + v.char_w)
		if _, err := append(&entries, e); err != nil {
			reject_frame(v, .Allocation)
			return false
		}
	}
	v.widest = widest
	v.scroll_x = clamp_scroll_x(v.scroll_x, widest, c.w)

	sel := term.session_selection(s)
	prompt := term.session_prompt_start(s)
	focused := term.session_focused(s)
	composing := v.proj.composing && view_proj_valid(v)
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

	// Prepare only after the caret reveal has selected the final viewport.
	target := Strip_Coverage{v.scroll_x, c, {w, h}, pixels}
	for e in entries {
		if !entry_ensure_sprites(v, e, target) {return false}
	}

	digits: Hop_Digits
	if v.hop_active {
		need := len(entries) + 8 + 3 * int(view_hop_count(v))
		if v.hop_pixels != pixels || !hop_snapshot_live(v) || reserve(&v.draws, need) != nil || !hop_prepare(v, c, &digits) {
			v.hop_rejected = true
			reject_frame(v, .Hop_Cancel)
			return false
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
			offset := src_to_disp(&e.layout, local)
			cluster_x, cw := f64(0), v.char_w
			if head < row_end && shape != .Bar {
				a, b, known := text.cluster_edges(&e.line, offset)
				if known && a != b {
					cluster_x, cw = min(a, b), max(abs(a-b), 1)
				} else {
					cluster_x, cw = caret_cluster_bounds(text.line_stops(&e.line), offset, caret_x_disp(e, offset), v.char_w)
				}
			} else {
				cluster_x = caret_x_disp(e, offset)
			}
			switch shape {
			case .Bar:
				quad(v, x0 + cluster_x, top, 2, v.row_h - ROW_GAP, content, CARET)
			case .Block:
				quad(v, x0 + cluster_x, top, cw, v.row_h - ROW_GAP, content, BLOCK_CARET)
			case .Underline:
				quad(v, x0 + cluster_x, top + v.row_h - ROW_GAP - 2, cw, 2, content, CARET)
			}
		}
		if e.sprite.texture != nil {
			push_draw(v, text.Draw{&e.sprite, {x0, base_y}, content})
		}
		for &slot in e.strips {
			if slot.sprite.texture != nil {
				push_draw(v, text.Draw{&slot.sprite, {slot.pen_x, base_y}, slot.clip})
			}
		}
		if v.failure != .None {return false}
	}

	paint_hop_labels(v, &digits, c, content)
	if v.failure != .None || !paint_header(v, w, full) {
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
		reject_frame(v, .Encode)
		return false
	}
	v.stats.frames_encoded += 1
	view_evict(v)
	return true
}

// Opaque badges above ink. Each live target shows only the untyped suffix of its label.
@(private)
paint_hop_labels :: proc(v: ^View, digits: ^Hop_Digits, c: Content, content: gm.Rect) {
	for i in 0 ..< view_hop_count(v) {
		t, _ := hop.session_target(&v.hop, i)
		suffix := hop.session_suffix(&v.hop, i)
		p, _ := hop_place(v, c, t.row, t.x, len(suffix))
		for r in suffix {
			s := &digits[r].sprite
			baseline := [2]f64{f64(p.x - s.left) / v.scale.x, f64(p.y - s.top) / v.scale.y}
			push_draw(v, text.Draw{s, baseline, content})
			p.x += v.hop_cells.w
		}
	}
}

@(private)
paint_header :: proc(v: ^View, w: f64, full: gm.Rect) -> bool {
	s := v.s
	quad(v, 0, 0, w, HEADER_H, full, HEADER_BG)
	snap := term.session_vim_snapshot(s)
	gap := " " if len(snap.pending) > 0 else ""
	mode, mode_err := strings.concatenate({"TERM: ", snap.label, gap, snap.pending}, context.temp_allocator)
	if mode_err != nil {reject_frame(v, .Allocation); return false}
	bx, by, bw, bh := button_rect(w)
	ty := HEADER_H / 2
	// Reserve the button and transient process status before clipping the mode and hint.
	right := bx - 8 if button_visible(w) else w - PAD
	phase := term.session_phase(s)
	if right > 0 && (phase == .Running || phase == .Cancelling) {
		str := "running…" if phase == .Running else "cancelling…"
		// Measure before building a GPU sprite: a positive right edge alone does
		// not imply that the entire status fits inside the header.
		// Accent is slot 2; use the same key format as view_label without
		// allocating or shaping a line for an already cached label.
		key := "running…\x002" if phase == .Running else "cancelling…\x002"
		status, cached := v.labels[key]
		if !cached || !status.ok || status.sprite.texture == nil || status.scale != v.scale {
			status = nil
			ln: text.Line
			if err := text.line_init(&ln, str, FONT_FAMILY, HINT_SIZE, v.allocator); err == .None {
				defer text.line_destroy(&ln)
				_, _, pad, _ := slot_style(.Accent)
				if text.line_metrics(&ln).advance + 2 * pad <= right {
					status = view_label(v, str, .Accent)
					if status == nil || !status.ok || status.sprite.texture == nil {return false}
				}
			} else {reject_text(v, err); return false}
		}
		if status != nil && status.w <= right && status.ok && status.sprite.texture != nil {
			right -= status.w
			push_draw(v, text.Draw{&status.sprite, {right, ty + status.asc / 2 - 1}, full})
			right -= 8
		}
	}
	x := PAD
	clip := gm.Rect{0, 0, max(right, 0), HEADER_H}
	if right > x {
		if l := view_label(v, mode, .Mode); l != nil && l.ok && l.sprite.texture != nil {
			push_draw(v, text.Draw{&l.sprite, {x + l.pad, ty - l.h / 2 + l.pad + l.asc}, clip})
			x += l.w + 10
		} else {return false}
	}
	hint := HINT_TEXT
	prompt_buf: [1 + 128*4]u8
	if snap.has_prompt {
		hint = vim_prompt_suffix(&prompt_buf, snap)
	} else if v.hop_active {
		count := itoa(view_hop_count(v))
		if count == "" {reject_frame(v, .Allocation); return false}
		active, err := strings.concatenate({"HOP ACTIVE (", count, " targets) — type label to jump, Esc to cancel"}, context.temp_allocator)
		if err != nil {reject_frame(v, .Allocation); return false}
		hint = active
	}
	if right > x {
		if l := view_label(v, hint, .Muted); l != nil && l.ok && l.sprite.texture != nil {
			if snap.has_prompt && l.w > right - x && len(hint) > 1 {
				// Keep the command sigil fixed. Scroll only the prompt ink, leaving
				// the status and button outside both scissors.
				prefix := view_label(v, hint[:1], .Muted)
				if prefix == nil || prefix.sprite.texture == nil {return false}
				push_draw(v, text.Draw{&prefix.sprite, {x, ty + prefix.asc / 2 - 1}, clip})
				left := x + prefix.w + 2
				if left < right {
					tail := gm.Rect{left, 0, right - left, HEADER_H}
					push_draw(v, text.Draw{&l.sprite, {right - l.w, ty + l.asc / 2 - 1}, tail})
				}
			} else {
				push_draw(v, text.Draw{&l.sprite, {x, ty + l.asc / 2 - 1}, clip})
			}
		} else {return false}
	}
	if button_visible(w) {
		if l := view_label(v, "Hop Jump (f)", .Button); l != nil && l.ok && l.sprite.texture != nil {
			px := bx + (bw - l.w) / 2 + l.pad
			py := by + (bh - l.h) / 2 + l.pad + l.asc
			push_draw(v, text.Draw{&l.sprite, {px, py}, full})
		} else {return false}
	}
	return v.failure == .None
}

@(private)
vim_prompt_suffix :: proc(buf: ^[1 + 128*4]u8, snap: vim.Snapshot) -> string {
	buf[0] = u8(vim.prompt_prefix(snap.prompt_kind))
	start := len(snap.prompt_text)
	for n := 0; n < 128 && start > 0; n += 1 {
		start -= 1
		for start > 0 && !utf8.rune_start(snap.prompt_text[start]) {start -= 1}
	}
	size := copy(buf[1:], snap.prompt_text[start:])
	return string(buf[:1+size])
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
