#+build darwin
package emaki_workspace_host

import "core:math"
import "core:unicode/utf8"
import "./code_ime"
import "../../vendor/gekko/ui"
import gtext "../../vendor/gekko/text"
import sw "../strip_window"
import editor "../editor"
import ce "../code_editor"
import editor_scene "../editor_scene"
import hl "../highlight"
import vim_status "../vim_status"
import vim_pkg "../vim"
import dec "./decision"
import rl "../rich_layout"

CODE_BG :: [4]f32{0.10, 0.11, 0.14, 1}
CODE_TEXT :: [4]f32{0.88, 0.90, 0.94, 1}
CODE_CARET :: [4]f32{1.0, 0.82, 0.35, 1}
CODE_SELECTION :: [4]f32{0.25, 0.45, 0.85, 0.42}
CODE_PAD :: 8.0
CODE_GUTTER :: 34.0
// The underline of uncommitted composition text.
CODE_MARK :: [4]f32{1.0, 0.45, 0.80, 1}
CODE_MARK_HEIGHT :: 1.5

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

// Test fault of the pointer shaping: each makes one Core Text step refuse.
Code_Shape_Fault :: enum u8 {
	None,
	Line,
	Hit,
}

// The pane error for an engine refusal. Exhausted arithmetic is a limit, not an allocation.
code_error :: proc(err: editor.Error) -> Error {
	switch err {
	case .None:
		return .None
	case .Invalid_Utf8, .Invalid_Config:
		return .Invalid
	case .Out_Of_Memory:
		return .Allocation
	case .Overflow:
		return .Limit
	}
	return .Component
}

code_init :: proc(b: ^Pane_Box, spec: Pane_Spec) -> Error {
	cfg := editor.config_default()
	cfg.line_numbers = true
	cfg.language = spec.language
	cfg.vim_enabled = false
	if err := editor.engine_init(&b.eng, spec.code_text, cfg, b.allocator); err != .None {
		return code_error(err)
	}
	b.code_ready = true
	if spec.vim {
		if err := editor.engine_set_vim_enabled(&b.eng, true); err != .None {
			editor.engine_destroy(&b.eng)
			b.code_ready = false
			return code_error(err)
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
		return .Limit // the window has no identity left to give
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
	at := f64(x)
	switch b.shape_fault {
	case .Line:
		size = -1
	case .Hit:
		at = math.nan_f64()
	case .None:
	}
	off, hok := hit_byte(text, size, at)
	return uint(off), hok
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

// An empty row answers column zero without shaping. False reports a shaping failure.
hit_byte :: proc(text: string, size, x: f64) -> (offset: int, ok: bool) {
	if len(text) == 0 {
		return 0, true
	}
	line: gtext.Line
	if gtext.line_init(&line, text, "", size) != .None {
		return 0, false
	}
	defer gtext.line_destroy(&line)
	caret, err := gtext.hit_test(&line, x)
	if err != .None {
		return 0, false
	}
	return caret.byte_offset, true
}

// The direction a cluster's first scalar imposes on its edges. Neutral scalars impose none.
Code_Direction :: enum u8 {
	Any,
	Left_To_Right,
	Right_To_Left,
}

code_cluster_direction :: proc(cluster: string) -> Code_Direction {
	r, _ := utf8.decode_rune_in_string(cluster)
	switch r {
	case 0x0660 ..= 0x0669, 0x06F0 ..= 0x06F9: // Arabic digits run left to right
		return .Left_To_Right
	case 0x0590 ..= 0x08FF, 0xFB1D ..= 0xFDFF, 0xFE70 ..= 0xFEFF, 0x10800 ..= 0x10FFF, 0x1E800 ..= 0x1EFFF:
		return .Right_To_Left
	case '0' ..= '9', 'A' ..= 'Z', 'a' ..= 'z':
		return .Left_To_Right
	case 0 ..< 0x80, 0x2000 ..= 0x206F, 0x2600 ..= 0x27BF, 0x1F000 ..= 0x1FAFF:
		return .Any
	}
	return .Left_To_Right
}

// The visual edges of the shaped cluster that holds `off`, so a block cursor never measures part
// of a scalar. A boundary between directions has two positions: the edges are the pair that runs
// the cluster's way and crosses no other cluster edge. False when `off` is past the last cluster.
code_cursor_span :: proc(stops: []gtext.Stop, off: int, direction := Code_Direction.Any) -> (left, width: f64, ok: bool) {
	for i in 0 ..< len(stops) - 1 {
		from, to := stops[i], stops[i + 1]
		if off < from.byte_offset || off >= to.byte_offset {continue}
		from_x := [2]f64{from.primary, from.secondary if from.has_secondary else from.primary}
		to_x := [2]f64{to.primary, to.secondary if to.has_secondary else to.primary}
		found := false
		for x in from_x {
			for y in to_x {
				if (direction == .Left_To_Right && y < x) || (direction == .Right_To_Left && y > x) {continue}
				span := abs(y - x)
				if span <= CODE_EDGE_EPSILON || (found && span >= width) {continue}
				if code_edge_inside(stops, min(x, y), max(x, y)) {continue}
				left, width, found = min(x, y), span, true
			}
		}
		if !found {
			return min(from.primary, to.primary), abs(to.primary - from.primary), true
		}
		return left, width, true
	}
	return 0, 0, false
}

@(private = "file")
CODE_EDGE_EPSILON :: 1e-6

@(private = "file")
code_edge_inside :: proc(stops: []gtext.Stop, lo, hi: f64) -> bool {
	inside :: proc(x, lo, hi: f64) -> bool {
		return x > lo + CODE_EDGE_EPSILON && x < hi - CODE_EDGE_EPSILON
	}
	for s in stops {
		if inside(s.primary, lo, hi) || (s.has_secondary && inside(s.secondary, lo, hi)) {
			return true
		}
	}
	return false
}

code_block_cursor :: proc(text: string, off: int, size: f64) -> (left, width: f64, ok: bool) {
	if off >= len(text) {
		return 0, 0, false
	}
	line: gtext.Line
	if gtext.line_init(&line, text, "", size) != .None {
		return 0, 0, false
	}
	defer gtext.line_destroy(&line)
	// The direction is that of the whole cluster, found at its first byte.
	start := 0
	for stop in line.stops {
		if stop.byte_offset > off {break}
		start = stop.byte_offset
	}
	return code_cursor_span(line.stops, off, code_cluster_direction(text[start:]))
}

// Commit the input geometry with its publication. Pointer callbacks only
// hit-test against this geometry, including both halves of a replay.
code_layout_adapter :: proc(b: ^Pane_Box, pl: sw.Placement) -> bool {
	if !b.ui_ready || !b.code_ready || dec.rect_empty(b.body) {return false}
	viewport := ui.Rect{0, 0, f32(pl.logical[0]), f32(pl.logical[1])}
	content := ui.Rect{f32(b.body.x + CODE_GUTTER), f32(b.body.y), f32(max(b.body.w - CODE_GUTTER, 0)), f32(b.body.h)}
	if b.adapter.has_geometry && b.adapter.content == content && b.input_viewport == viewport {return true}
	if editor_scene.adapter_build(&b.adapter, code_engine(b), &b.ui_win, viewport, content, code_shaper(b)) != .None {
		editor_scene.adapter_discard(&b.adapter)
		return false
	}
	if editor_scene.adapter_commit(&b.adapter, code_engine(b),code_shaper(b), &b.ui_win) != .None {return false}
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
		eng := code_engine(b) // the marked projection while composing
		editor.engine_visible_rows(eng, &b.rows)
		size := f64(editor.engine_font_size(eng))
		// The mark belongs to the same displayed engine as the rows.
		mark, marked := editor.engine_composition(eng)
		lasso_yield(b)
		proj: Lasso_Projection
		collect := lasso_wants_projection(b)
		if collect {lasso_projection_begin(&proj, b, clip_r.x, clip_r.y, clip_r.w, clip_r.h)}
		sel := editor.engine_selection(eng)
		sel_from, sel_to := min(sel.anchor, sel.head), max(sel.anchor, sel.head)
		// Highlight batch for the visible lines, discarded after paint.
		var_from, var_to: uint
		if len(b.rows) > 0 {
			var_from = b.rows[0].index
			var_to = b.rows[len(b.rows) - 1].index + 1
		}
		batch, berr := editor.engine_tokens_for_lines(eng,var_from, var_to, b.allocator)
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
			run := Code_Row{top = top, height = h, size = size}
			lo, hi, overlaps := code_ime.mark_span(marked, mark.from, mark.to, row.range.from, row.range.to)
			if overlaps {
				// Never slice a row inside a scalar or past its end.
				if !code_boundary(row.text, int(lo)) || !code_boundary(row.text, int(hi)) {
					c.failed = true
					break
				}
				run.mark_lo, run.mark_hi = int(lo), int(hi)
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
							x += code_run(b, c, run, pos, row.text[pos:seg_end], x, CODE_TEXT)
							pos = seg_end
						}
						tf, tt, tok_ok := editor.engine_line_token_range(eng, row.index, tok)
						lf := int(tf - row.range.from) if tok_ok else int(tok.from)
						lt := int(tt - row.range.from) if tok_ok else int(tok.to)
						lf = clamp(lf, pos, len(row.text))
						lt = clamp(lt, lf, len(row.text))
						if lt > lf {
							x += code_run(b, c, run, lf, row.text[lf:lt], x, tag_color(tok.tag))
							pos = lt
						}
					}
					if pos < len(row.text) {
						_ = code_run(b, c, run, pos, row.text[pos:], x, CODE_TEXT)
					}
				} else if len(row.text) > 0 {
					_ = code_run(b, c, run, 0, row.text, b.body.x + CODE_GUTTER, CODE_TEXT)
				}
			} else if len(row.text) > 0 {
				_ = code_run(b, c, run, 0, row.text, b.body.x + CODE_GUTTER, CODE_TEXT)
			}
			// Caret: block in Normal, bar in Insert (engine_cursor_shape).
			if pl.focused && sel.head >= row.range.from && sel.head <= row.range.to {
				off := int(sel.head - row.range.from)
				x := b.body.x + CODE_GUTTER + measure_text(row.text[:off], size)
				shape := editor.engine_cursor_shape(eng)
				if shape == .Block {
					left, w, shaped := code_block_cursor(row.text, off, size)
					if shaped {
						x = b.body.x + CODE_GUTTER + left
					}
					if w <= 0 {
						w = size * 0.6
					}
					_ = sw.canvas_fill(c, sw.Rect{x, top, w, h}, CODE_CARET)
				} else {
					_ = sw.canvas_fill(c, sw.Rect{x, top, 1.5, h}, CODE_CARET)
				}
			}
		}
		if !code_draw_badges(b, pl, c, eng, clip_r) {c.failed = true}
		// A stale plan never answers, whichever route changed the engine.
		if !rl.is_current(&b.code_plan, code_layout_inputs(b)) {rl.invalidate(&b.code_plan)}
		if collect {lasso_project_code(&proj, b)}
		lasso_finish(b, &proj, collect, sw.canvas_ok(c))
		lasso_paint(b, c)
		c.clip = saved
	}
	// Vim status band (only when present; band reserved in compute_bands).
	if snap, present := editor.engine_vim_snapshot(&b.eng); present && b.ws.specs[b.spec_index].vim && !dec.rect_empty(b.status_rect) {
		paint_vim_status(b, pl, c, snap)
	}
	return .Ok if !c.failed else .Failed
}

// Labels of a live Hop session over the rows just painted. The shared gate
// cancels a stale, blurred or composing session instead of painting it.
code_draw_badges :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas, eng: ^editor.Engine, clip: dec.Rect) -> bool {
	if !code_hop_active(b) {return true}
	badges := make([dynamic]ce.Badge, b.allocator)
	defer delete(badges)
	style := ce.hop_style_default()
	if !ce.hop_place_badges(&b.hop, eng, b.rows[:], {b.body.x, b.body.y, b.body.w, b.body.h}, CODE_GUTTER,
	   {clip.x, clip.y, clip.w, clip.h}, pl.focused, code_composing(b), style, code_badge_measure, eng, &badges) {
		return false
	}
	return ce.hop_paint_badges(badges[:], f64(editor.engine_font_size(eng)), style,
		{user = c, fill = code_badge_fill, text = code_badge_text})
}

// The user pointer is the displayed engine, whose font size shapes the rows.
code_badge_measure :: proc(user: rawptr, text: string, _: f64) -> (f64, bool) {
	return code_prefix_width((^editor.Engine)(user), text)
}

code_badge_fill :: proc(user: rawptr, r: ce.Rect, rgba: [4]f32) -> bool {
	return sw.canvas_fill((^sw.Canvas)(user), sw.Rect{r.x, r.y, r.w, r.h}, rgba)
}

code_badge_text :: proc(user: rawptr, s: string, x, y, h, size: f64, rgba: [4]f32) -> (f64, bool) {
	return sw.canvas_text((^sw.Canvas)(user), s, x, y, h, size, rgba)
}

// One painted syntax or plain slice of a visible row.
Code_Row :: struct {
	top, height, size: f64,
	mark_lo, mark_hi:  int, // row relative marked bytes, empty when equal
}

// Paint one slice and underline its marked clusters from the same pen origin.
// Returns the advance.
code_run :: proc(b: ^Pane_Box, c: ^sw.Canvas, row: Code_Row, base: int, text: string, x: f64, color: [4]f32) -> f64 {
	advance, _ := sw.canvas_text(c, text, x, row.top, row.height, row.size, color)
	if !code_underline(b, c, row, base, text, x) {c.failed = true}
	return advance
}

code_boundary :: proc(text: string, at: int) -> bool {
	return at >= 0 && (at == len(text) || at < len(text) && utf8.rune_start(text[at]))
}

// Each shaped cluster that holds a marked byte is underlined over its own
// advance. False reports a shaping failure.
code_underline :: proc(b: ^Pane_Box, c: ^sw.Canvas, row: Code_Row, base: int, text: string, x: f64) -> bool {
	from := max(row.mark_lo - base, 0)
	to := min(row.mark_hi - base, len(text))
	if from >= to {return true}
	line: gtext.Line
	if gtext.line_init(&line, text, "", row.size) != .None {return false}
	defer gtext.line_destroy(&line)
	if len(line.stops) < 2 {return false}
	band := dec.Rect{b.body.x + CODE_GUTTER, b.body.y, max(b.body.w - CODE_GUTTER, 0), b.body.h}
	for i in 0 ..< len(line.stops) - 1 {
		start, end := line.stops[i], line.stops[i + 1]
		if end.byte_offset <= from || start.byte_offset >= to {continue}
		left := x + min(start.primary, end.primary)
		width := abs(end.primary - start.primary)
		if !finite64(left) || !finite64(width) {return false}
		rule := dec.rect_intersect({left, row.top + row.height - CODE_MARK_HEIGHT, width, CODE_MARK_HEIGHT}, band)
		if !dec.rect_empty(rule) && !sw.canvas_fill(c, to_sw_rect(rule), CODE_MARK) {return false}
	}
	return true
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
