#+build darwin
package emaki_workspace_host

import controls "../controls"
import "core:unicode/utf8"
import "./code_ime"
import "../../vendor/gekko/ui"
import gtext "../../vendor/gekko/text"
import sw "../strip_window"
import editor "../editor"
import "../code_rows"
import "../document"
import "../heightmap"
import ce "../code_editor"
import editor_scene "../editor_scene"
import hl "../highlight"
import vim_status "../vim_status"
import vim_pkg "../vim"
import dec "./decision"
import rl "../rich_layout"
import hp "../hop"

CODE_BG :: [4]f32{0.10, 0.11, 0.14, 1}
CODE_TEXT :: [4]f32{0.88, 0.90, 0.94, 1}
CODE_CARET :: [4]f32{1.0, 0.82, 0.35, 1}
CODE_SELECTION :: [4]f32{0.25, 0.45, 0.85, 0.42}
CODE_PAD :: 8.0
CODE_GUTTER :: controls.CODE_GUTTER_W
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
	if spec.wrap {
		if code_rows.init(&b.wrap.index, editor.engine_doc(&b.eng), b.allocator) != .None {return .Allocation}
		b.wrap.on = true
	}
	return .None
}

code_shaper :: proc(b: ^Pane_Box) -> editor_scene.Shaper {
	return editor_scene.Shaper{user = b, hit_row = code_shape_hit_row}
}

// The source offset of a click: the visual row under y, then the nearest
// position of that row. A shaping failure refuses the click.
code_shape_hit_row :: proc(user: rawptr, row: uint, text: string, x, y: f32) -> (offset: uint, ok: bool) {
	b := (^Pane_Box)(user)
	if len(text) == 0 {return 0, true}
	if b.shape_fault != .None {return 0, false}
	if !code_wrap_sync(b) {return 0, false}
	e := code_engine(b)
	l, built := code_layout(b, text, row + 1 < document.document_line_count(editor.engine_doc(e)))
	if !built {return 0, false}
	lh := heightmap.line_height(editor.engine_heightmap(e))
	at, hit := code_layout_hit(l, code_rows.row_at(y, lh, code_layout_rows(l)), f64(x))
	return uint(at), hit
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

// Commit the input geometry with its publication. Pointer callbacks only
// hit-test against this geometry, including both halves of a replay.
code_layout_adapter :: proc(b: ^Pane_Box, pl: sw.Placement) -> bool {
	if !b.ui_ready || !b.code_ready || dec.rect_empty(b.body) {return false}
	if !code_wrap_sync(b) {return false}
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
		pane_note(b, "Code editor not ready")
		return .Failed
	}
	saved := c.clip
	clip_r := dec.rect_intersect(b.body, dec.Rect{pl.clip.x, pl.clip.y, pl.clip.width, pl.clip.height})
	if !dec.rect_empty(clip_r) {
		c.clip = sw.Rect{clip_r.x, clip_r.y, clip_r.w, clip_r.h}
		if !sw.canvas_fill(c, to_sw_rect(b.body), CODE_BG) {
			c.clip = saved
			pane_note(b, "Code background rejected")
			return .Failed
		}
		code_lines_begin(b)
		if !code_wrap_sync(b) {
			c.clip = saved
			pane_note(b, "Code wrap sync rejected")
			return .Failed
		}
		eng := code_engine(b) // the marked projection while composing
		if !code_visible_rows(b, eng) {
			c.clip = saved
			pane_note(b, "Code visible rows rejected")
			return .Failed
		}
		lasso_yield(b)
		proj: Lasso_Projection
		collect := lasso_wants_projection(b)
		if collect {lasso_projection_begin(&proj, b, clip_r.x, clip_r.y, clip_r.w, clip_r.h)}
		if !code_draw_rows(b, pl, c, eng, clip_r) {pane_note(b, "Code rows rejected", c.text_status); c.failed = true}
		if sw.canvas_ok(c) {
			mark := sw.canvas_mark(c)
			if !code_draw_badges(b, pl, c, eng, clip_r) {
				if overlay_withdrawn(c, mark) {
					hp.session_cancel(&b.hop)
					hop_refused(b)
				} else {
					pane_note(b, "Code badges rejected", c.text_status)
					c.failed = true
				}
			}
		}
		// A stale plan never answers, whichever route changed the engine.
		if !rl.is_current(&b.code_plan, code_layout_inputs(b)) {rl.invalidate(&b.code_plan)}
		if collect {lasso_project_code(&proj, b)}
		lasso_finish(b, &proj, collect, sw.canvas_ok(c))
		lasso_paint(b, c)
		code_lines_sweep(b)
		if b.wrap.on {
			more, ok := code_wrap_settle(b)
			if !ok {pane_note(b, "Code wrap settlement rejected"); c.failed = true}
			if more {code_damage(b)}
		}
		c.clip = saved
	}
	// Vim status band (only when present; band reserved in compute_bands).
	if snap, present := editor.engine_vim_snapshot(&b.eng); present && !dec.rect_empty(b.status_rect) {
		if sw.canvas_ok(c) {
			mark := sw.canvas_mark(c)
			paint_vim_status(b, pl, c, snap)
			if c.failed {_ = overlay_withdrawn(c, mark)}
		}
	}
	if c.failed {pane_note(b, "Code canvas rejected", c.text_status); return .Failed}
	return .Ok
}

// Lays out the visible lines. With wrap on a measured count changes heights,
// which can move lines in or out of view, so the rows are collected again.
code_visible_rows :: proc(b: ^Pane_Box, eng: ^editor.Engine) -> bool {
	for pass in 0 ..< 3 {
		editor.engine_visible_rows(eng, &b.rows)
		if !b.wrap.on {return true}
		changed := false
		for row, i in b.rows {
			l, ok := code_layout(b, row.text, row.index + 1 < document.document_line_count(editor.engine_doc(eng)), i)
			if !ok {return false}
			rows := u32(code_layout_rows(l))
			line := int(row.index)
			if line < len(b.wrap.index.rows) && b.wrap.index.rows[line] != rows {
				changed |= code_rows.count(&b.wrap.index, line) != rows
				code_rows.set(&b.wrap.index, line, rows)
			}
		}
		if !changed {return true}
		if !code_wrap_publish(b, eng) {return false}
		code_wrap_restore(b, eng)
		b.wrap.scroll = editor.engine_scroll_top(eng)
		if pass == 2 {
			editor.engine_visible_rows(eng, &b.rows)
			code_damage(b)
		}
	}
	return true
}

// The visible lines with their styles, selection, marks, text and caret.
code_draw_rows :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas, eng: ^editor.Engine, clip: dec.Rect) -> bool {
	doc := editor.engine_doc(eng)
	lines := document.document_line_count(doc)
	hm := editor.engine_heightmap(eng)
	lh := f64(heightmap.line_height(hm))
	size := f64(editor.engine_font_size(eng))
	// The mark belongs to the same displayed engine as the rows.
	mark, marked := editor.engine_composition(eng)
	sel := editor.engine_selection(eng)
	sel_from, sel_to := min(sel.anchor, sel.head), max(sel.anchor, sel.head)
	// Highlight batch for the visible lines, discarded after paint.
	from_line, to_line: uint
	decor_from, decor_to: uint
	if len(b.rows) > 0 {
		from_line = b.rows[0].index
		to_line = b.rows[len(b.rows) - 1].index + 1
		decor_from = b.rows[0].range.from
		decor_to = b.rows[len(b.rows) - 1].range.to + 1
	}
	batch, berr := editor.engine_tokens_for_lines(eng, from_line, to_line, b.allocator)
	defer if berr == .None {
		hl.batch_destroy(&batch)
	}
	styles, styled := code_decor_collect(b, eng, decor_from, decor_to)
	if !styled {return false}
	defer code_decor_destroy(&styles)
	tokens := make([dynamic]Code_Token, b.allocator)
	defer delete(tokens)
	cuts := make([dynamic]int, b.allocator)
	defer delete(cuts)
	content_x := b.body.x + CODE_GUTTER
	for row, i in b.rows {
		l, built := code_layout(b, row.text, row.index + 1 < lines, i)
		if !built {return false}
		top := b.body.y + f64(row.top)
		visual := code_layout_rows(l)
		line := code_line_style(&styles, row.index)
		if background, has := line.background.?; has {
			color := background
			if v, set := line.opacity.?; set {color.a *= v}
			if !sw.canvas_fill(c, sw.Rect{content_x, top, max(b.body.w - CODE_GUTTER, 0), f64(visual) * lh}, color) {return false}
		}
		// Gutter (line number), on the first row.
		number := u32_str(uint(row.index + 1))
		advance := measure_text(number, 11)
		scale := [2]f64{f64(c.target.pixels.x)/c.target.logical.x, f64(c.target.pixels.y)/c.target.logical.y}
		number_box := controls.Rect{b.body.x, top, CODE_GUTTER, lh}
		placed := controls.place(number_box, {advance = advance}, {align = .End, pad = controls.EDGE}, scale)
		_, _ = sw.canvas_text(c, number, placed.pen.x, top, lh, 11, HINT_TEXT)
		clear(&tokens)
		if berr == .None {code_tokens(eng, &batch, row, &tokens)}
		mark_lo, mark_hi: int
		lo, hi, overlaps := code_ime.mark_span(marked, mark.from, mark.to, row.range.from, row.range.to)
		if overlaps {
			// Never slice a row inside a scalar or past its end.
			if !code_boundary(row.text, int(lo)) || !code_boundary(row.text, int(hi)) {return false}
			mark_lo, mark_hi = int(lo), int(hi)
		}
		selected := sel_from != sel_to && sel_from <= row.range.to && sel_to >= row.range.from
		head := pl.focused && sel.head >= row.range.from && sel.head <= row.range.to
		caret_row: int
		caret_x: f64
		if head {caret_row, caret_x = code_layout_caret(l, int(sel.head - row.range.from))}
		for v in 0 ..< visual {
			y := top + f64(v) * lh
			if y >= clip.y + clip.h || y + lh <= clip.y {continue}
			if selected {
				from := int(max(sel_from, row.range.from) - row.range.from)
				to := int(min(sel_to, row.range.to) - row.range.from)
				left, width, ok := code_layout_span(l, v, from, to)
				paint := ok && (visual == 1 || width > 0)
				if visual > 1 && v == visual - 1 && sel_to > row.range.to {
					// The selected line break: a narrow end marker.
					if !ok {
						_, left = code_layout_caret(l, len(row.text))
						width = 0
					}
					paint = true
				}
				if paint {
					_ = sw.canvas_fill(c, sw.Rect{content_x + left, y, max(width, 3), lh}, CODE_SELECTION)
				}
			}
			if !code_draw_marks(b, c, l, v, &styles, row.range.from, y, lh, true) {return false}
			if !code_draw_text(b, c, l, v, &styles, row.range.from, line, tokens[:], &cuts, y, lh, size) {return false}
			if !code_draw_marks(b, c, l, v, &styles, row.range.from, y, lh, false) {return false}
			if !code_draw_composition(b, c, l, v, mark_lo, mark_hi, y, lh) {return false}
			// Caret: block in Normal, bar in Insert (engine_cursor_shape).
			if head && v == caret_row {
				x := content_x + caret_x
				switch editor.engine_cursor_shape(eng) {
				case .Block:
					_, left, width, ok := code_layout_block(l, int(sel.head - row.range.from))
					if ok {x = content_x + left}
					if width <= 0 {width = size * 0.6}
					_ = sw.canvas_fill(c, sw.Rect{x, y, width, lh}, CODE_CARET)
				case .Underline:
					_ = sw.canvas_fill(c, sw.Rect{x, y + lh - 2, size * 0.6, 2}, CODE_CARET)
				case .Bar:
					_ = sw.canvas_fill(c, sw.Rect{x, y, 1.5, lh}, CODE_CARET)
				}
			}
		}
	}
	return !c.failed
}

// Labels of a live Hop session over the rows just painted. The shared gate
// cancels a stale, blurred or composing session instead of painting it.
code_draw_badges :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas, eng: ^editor.Engine, clip: dec.Rect) -> bool {
	if !code_hop_active(b) {return true}
	badges := make([dynamic]ce.Badge, b.allocator)
	defer delete(badges)
	style := ce.hop_style_default()
	if !ce.hop_place_badges(&b.hop, eng, b.rows[:], {b.body.x, b.body.y, b.body.w, b.body.h}, CODE_GUTTER,
	   {clip.x, clip.y, clip.w, clip.h}, pl.focused, code_composing(b), style, code_badge_measure, b, &badges,
	   code_badge_place) {
		return false
	}
	return ce.hop_paint_badges(badges[:], f64(editor.engine_font_size(eng)), style,
		{user = c, fill = code_badge_fill, text = code_badge_text})
}

// The width of a label at the pane's font size. False reports a shaping failure.
code_badge_measure :: proc(user: rawptr, text: string, _: f64) -> (f64, bool) {
	b := (^Pane_Box)(user)
	if len(text) == 0 {return 0, true}
	line: gtext.Line
	if gtext.line_init(&line, text, "", code_font_size(b)) != .None {return 0, false}
	defer gtext.line_destroy(&line)
	width := gtext.line_metrics(&line).advance
	return width, finite64(width)
}

// Where a target byte of a line is drawn: x from the gutter, y from the line top.
code_badge_place :: proc(user: rawptr, line: uint, at: int) -> (x, dy, h: f64, ok: bool) {
	b := (^Pane_Box)(user)
	e := code_engine(b)
	doc := editor.engine_doc(e)
	l, built := code_layout(b, document.document_line_text(doc, line), line + 1 < document.document_line_count(doc))
	if !built {return}
	row, cx := code_layout_caret(l, at)
	lh := f64(heightmap.line_height(editor.engine_heightmap(e)))
	return cx, f64(row) * lh, lh, true
}

code_badge_fill :: proc(user: rawptr, r: ce.Rect, rgba: [4]f32) -> bool {
	return sw.canvas_fill((^sw.Canvas)(user), sw.Rect{r.x, r.y, r.w, r.h}, rgba)
}

code_badge_text :: proc(user: rawptr, s: string, x, y, h, size: f64, rgba: [4]f32) -> (f64, bool) {
	return sw.canvas_badge((^sw.Canvas)(user), s, x, y, h, size, rgba)
}

code_boundary :: proc(text: string, at: int) -> bool {
	return at >= 0 && (at == len(text) || at < len(text) && utf8.rune_start(text[at]))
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
	frame := b.status_rect
	x, right := frame.x + controls.EDGE, frame.x + frame.w - controls.EDGE
	start := controls.Spec{align = .Start}
	buf: [128]u8
	badge := bounded_tail(line.left[1], len(buf))
	if n, ok := vim_status.write_left(line, buf[:]); ok && n > 0 {
		badge = string(buf[:n])
	}
	pending := bounded_tail(line.pending, 512)
	badge_w := min(measure_text(badge, 12), max(right - x, 0))
	_, _ = sw.canvas_label(c, badge, {x, frame.y, badge_w, frame.h}, start, 12, theme.badge_text)
	x += badge_w + controls.EDGE
	pending_w := min(measure_text(pending, 12), max(right - x, 0))
	message_w := max(right - x - pending_w - (controls.EDGE if pending_w > 0 else 0), 0)
	_, _ = sw.canvas_label(c, line.message, {x, frame.y, message_w, frame.h}, start, 12, theme.message_text)
	if pending_w > 0 {
		pending_x := min(x + min(measure_text(line.message, 12), message_w) + (controls.EDGE if message_w > 0 else 0), right - pending_w)
		_, _ = sw.canvas_label(c, pending, {pending_x, frame.y, pending_w, frame.h}, start, 12, theme.pending_text)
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
