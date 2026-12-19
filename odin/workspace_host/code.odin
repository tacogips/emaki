#+build darwin
package emaki_workspace_host

import "../../vendor/gekko/ui"
import gtext "../../vendor/gekko/text"
import sw "../strip_window"
import editor "../editor"
import editor_scene "../editor_scene"
import hl "../highlight"
import vim_status "../vim_status"
import vim_pkg "../vim"
import dec "./decision"

CODE_BG :: [4]f32{0.10, 0.11, 0.14, 1}
CODE_TEXT :: [4]f32{0.88, 0.90, 0.94, 1}
CODE_CARET :: [4]f32{1.0, 0.82, 0.35, 1}
CODE_SELECTION :: [4]f32{0.25, 0.45, 0.85, 0.42}
CODE_PAD :: 8.0
CODE_GUTTER :: 34.0

tag_color :: proc(tag: string) -> [4]f32 {
	switch tag {
	case hl.TAG_KEYWORD:
		return {0.75, 0.55, 1.0, 1}
	case hl.TAG_STRING, hl.TAG_JSON_STRING:
		return {0.55, 0.85, 0.55, 1}
	case hl.TAG_NUMBER, hl.TAG_JSON_NUMBER:
		return {1.0, 0.70, 0.40, 1}
	case hl.TAG_COMMENT:
		return {0.55, 0.58, 0.62, 1}
	case hl.TAG_TYPE, hl.TAG_FUNCTION:
		return {0.45, 0.80, 0.95, 1}
	case hl.TAG_HEADING:
		return {0.95, 0.75, 0.45, 1}
	}
	return CODE_TEXT
}

code_init :: proc(b: ^Pane_Box, spec: Pane_Spec) -> Error {
	cfg := editor.config_default()
	cfg.line_numbers = true
	cfg.language = spec.language
	cfg.vim_enabled = false
	if editor.engine_init(&b.eng, spec.code_text, cfg, b.allocator) != .None {
		return .Component
	}
	b.code_ready = true
	if spec.vim {
		if editor.engine_set_vim_enabled(&b.eng, true) != .None {
			editor.engine_destroy(&b.eng)
			b.code_ready = false
			return .Component
		}
	}
	ui.window_init(&b.ui_win,b.allocator)
	b.ui_ready = true
	id, ok := ui.window_allocate_id(&b.ui_win)
	if !ok {
		ui.window_close(&b.ui_win)
		b.ui_ready = false
		editor.engine_destroy(&b.eng)
		b.code_ready = false
		return .Component
	}
	st := editor_scene.style_default()
	st.caret_width = 1.5
	editor_scene.adapter_init(&b.adapter, id, st)
	b.adapter.caret_visible = false // resolved in Canvas paint from cursor_shape
	return .None
}

code_shaper :: proc(b: ^Pane_Box) -> editor_scene.Shaper {
	return editor_scene.Shaper{user = b, hit = code_shape_hit, measure = code_shape_measure}
}

code_shape_measure :: proc(user: rawptr, row: uint, text: string, offset: uint) -> (x: f32, ok: bool) {
	b := (^Pane_Box)(user)
	if offset > uint(len(text)) {
		return 0, false
	}
	size := f64(editor.engine_font_size(&b.eng))
	w := measure_text(text[:int(offset)], size)
	return f32(w), true
}

code_shape_hit :: proc(user: rawptr, row: uint, text: string, x: f32) -> (offset: uint, ok: bool) {
	b := (^Pane_Box)(user)
	size := f64(editor.engine_font_size(&b.eng))
	off := hit_byte(text, size, f64(x))
	return uint(off), true
}

measure_text :: proc(text: string, size: f64) -> f64 {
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

// Commit the input geometry with its publication. Pointer callbacks only
// hit-test against this geometry, including both halves of a replay.
code_layout_adapter :: proc(b: ^Pane_Box, pl: sw.Placement) -> bool {
	if !b.ui_ready || !b.code_ready || dec.rect_empty(b.body) {return false}
	viewport := ui.Rect{0, 0, f32(pl.logical[0]), f32(pl.logical[1])}
	content := ui.Rect{f32(b.body.x + CODE_GUTTER), f32(b.body.y), f32(max(b.body.w - CODE_GUTTER, 0)), f32(b.body.h)}
	if b.adapter.has_geometry && b.adapter.content == content && b.input_viewport == viewport {return true}
	if editor_scene.adapter_build(&b.adapter, &b.eng, &b.ui_win, viewport, content, code_shaper(b)) != .None {
		editor_scene.adapter_discard(&b.adapter)
		return false
	}
	if editor_scene.adapter_commit(&b.adapter, &b.eng, code_shaper(b), &b.ui_win) != .None {return false}
	b.input_viewport = viewport
	b.adapter.caret_visible = false
	return true
}

// code_draw paints the body (syntax, selection, gutter, caret) inside the
// body clip, plus the Vim status band when a snapshot is present.
code_draw :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	if !b.code_ready {
		return .Failed
	}
	saved := c.clip
	clip_r := dec.rect_intersect(b.body, dec.Rect{pl.clip.x, pl.clip.y, pl.clip.width, pl.clip.height})
	if !dec.rect_empty(clip_r) {
		c.clip = sw.Rect{clip_r.x, clip_r.y, clip_r.w, clip_r.h}
		if !sw.canvas_fill(c, to_sw_rect(b.body), CODE_BG) {
			c.clip = saved
			return .Failed
		}
		editor.engine_visible_rows(&b.eng, &b.rows)
		size := f64(editor.engine_font_size(&b.eng))
		sel := editor.engine_selection(&b.eng)
		sel_from, sel_to := min(sel.anchor, sel.head), max(sel.anchor, sel.head)
		// Highlight batch for the visible lines, discarded after paint.
		var_from, var_to: uint
		if len(b.rows) > 0 {
			var_from = b.rows[0].index
			var_to = b.rows[len(b.rows) - 1].index + 1
		}
		batch, berr := editor.engine_tokens_for_lines(&b.eng, var_from, var_to, b.allocator)
		defer if berr == .None {
			hl.batch_destroy(&batch)
		}
		for row in b.rows {
			top := b.body.y + f64(row.top)
			h := f64(row.height)
			// Gutter (line number).
			_, _ = sw.canvas_text(c, u32_str(uint(row.index + 1)), b.body.x + 8, top, h, 11, HINT_TEXT)
			if sel_from != sel_to && sel_from <= row.range.to && sel_to >= row.range.from {
				a := max(sel_from, row.range.from) - row.range.from
				e := min(sel_to, row.range.to) - row.range.from
				x0 := measure_text(row.text[:int(a)], size)
				x1 := measure_text(row.text[:int(e)], size)
				_ = sw.canvas_fill(c, sw.Rect{b.body.x + CODE_GUTTER + x0, top, max(x1 - x0, 3), h}, CODE_SELECTION)
			}
			// Syntax runs.
			if berr == .None && len(b.rows) > 0 {
				li := int(row.index - batch.first)
				if li >= 0 && li + 1 < len(batch.offsets) {
					o0, o1 := int(batch.offsets[li]), int(batch.offsets[li + 1])
					x := b.body.x + CODE_GUTTER
					pos := 0
					for ti in o0 ..< o1 {
						tok := batch.tokens[ti]
						if int(tok.from) > pos && pos < len(row.text) {
							seg_end := min(int(tok.from), len(row.text))
							adv, _ := sw.canvas_text(c, row.text[pos:seg_end], x, top, h, size, CODE_TEXT)
							x += adv
							pos = seg_end
						}
						tf, tt, tok_ok := editor.engine_line_token_range(&b.eng, row.index, tok)
						lf := int(tf - row.range.from) if tok_ok else int(tok.from)
						lt := int(tt - row.range.from) if tok_ok else int(tok.to)
						lf = clamp(lf, pos, len(row.text))
						lt = clamp(lt, lf, len(row.text))
						if lt > lf {
							adv, _ := sw.canvas_text(c, row.text[lf:lt], x, top, h, size, tag_color(tok.tag))
							x += adv
							pos = lt
						}
					}
					if pos < len(row.text) {
						_, _ = sw.canvas_text(c, row.text[pos:], x, top, h, size, CODE_TEXT)
					}
				} else if len(row.text) > 0 {
					_, _ = sw.canvas_text(c, row.text, b.body.x + CODE_GUTTER, top, h, size, CODE_TEXT)
				}
			} else if len(row.text) > 0 {
				_, _ = sw.canvas_text(c, row.text, b.body.x + CODE_GUTTER, top, h, size, CODE_TEXT)
			}
			// Caret: block in Normal, bar in Insert (engine_cursor_shape).
			if pl.focused && sel.head >= row.range.from && sel.head <= row.range.to {
				off := int(sel.head - row.range.from)
				x := b.body.x + CODE_GUTTER + measure_text(row.text[:off], size)
				shape := editor.engine_cursor_shape(&b.eng)
				if shape == .Block {
					ch := string(row.text[off:min(off + 1, len(row.text))])
					w := measure_text(ch, size)
					if w <= 0 {
						w = size * 0.6
					}
					_ = sw.canvas_fill(c, sw.Rect{x, top, w, h}, CODE_CARET)
				} else {
					_ = sw.canvas_fill(c, sw.Rect{x, top, 1.5, h}, CODE_CARET)
				}
			}
		}
		c.clip = saved
	}
	// Vim status band (only when present; band reserved in compute_bands).
	if snap, present := editor.engine_vim_snapshot(&b.eng); present && b.ws.specs[b.spec_index].vim && !dec.rect_empty(b.status_rect) {
		paint_vim_status(b, pl, c, snap)
	}
	return .Ok if !c.failed else .Failed
}

paint_vim_status :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas, snap: vim_pkg.Snapshot) {
	theme := vim_status.default_theme()
	line := vim_status.line(snap)
	saved := c.clip
	band := dec.rect_intersect(b.status_rect, dec.Rect{pl.clip.x, pl.clip.y, pl.clip.width, pl.clip.height})
	if dec.rect_empty(band) {
		return
	}
	c.clip = sw.Rect{band.x, band.y, band.w, band.h}
	_ = sw.canvas_fill(c, sw.Rect{band.x, band.y, band.w, band.h}, theme.background)
	_ = sw.canvas_fill(c, sw.Rect{band.x, band.y, band.w, 1}, theme.border)
	x := band.x + 6
	// Badge: write_left into a bounded buffer; fall back to first span.
	buf: [128]u8
	if n, ok := vim_status.write_left(line, buf[:]); ok && n > 0 {
		adv, _ := sw.canvas_text(c, string(buf[:n]), x, band.y, band.h, 12, theme.badge_text)
		x += adv
	} else if len(line.left[1]) > 0 {
		adv, _ := sw.canvas_text(c, bounded_tail(line.left[1], 128), x, band.y, band.h, 12, theme.badge_text)
		x += adv
	}
	if len(line.message) > 0 {
		adv, _ := sw.canvas_text(c, bounded_tail(line.message, 512), x + 8, band.y, band.h, 12, theme.message_text)
		x += adv + 8
	}
	if len(line.pending) > 0 {
		// Preserve the pending tail at a scalar boundary.
		_, _ = sw.canvas_text(c, bounded_tail(line.pending, 512), x + 8, band.y, band.h, 12, theme.pending_text)
	}
	c.clip = saved
}

// bounded_tail returns at most max_bytes bytes ending at a scalar boundary.
bounded_tail :: proc(s: string, max_bytes: int) -> string {
	if len(s) <= max_bytes {
		return s
	}
	start := len(s) - max_bytes
	// Advance to a scalar boundary (continuation bytes are 10xxxxxx).
	for start < len(s) && s[start] & 0xC0 == 0x80 {
		start += 1
	}
	return s[start:]
}

u32_str :: proc(v: uint) -> string {
	// Small stack buffer via temp allocator is forbidden in paint (may
	// allocate); use a static ring.
	return u32_str_buf(v)
}

@(private)
u32_ring: [4][16]u8
@(private)
u32_ring_i: int

u32_str_buf :: proc(value: uint) -> string {
	v := value
	i := u32_ring_i % 4
	u32_ring_i += 1
	buf := u32_ring[i][:]
	n := 0
	if v == 0 {
		buf[0] = '0'
		return string(buf[:1])
	}
	tmp: [16]u8
	for v > 0 && n < len(tmp) {
		tmp[n] = byte('0' + v % 10)
		v /= 10
		n += 1
	}
	for j in 0 ..< n {
		buf[j] = tmp[n - 1 - j]
	}
	return string(buf[:n])
}
