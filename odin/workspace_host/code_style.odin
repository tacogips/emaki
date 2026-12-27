#+build darwin
package emaki_workspace_host

// What one drawn line looks like: text segments cut at token, mark, row and
// direction edges, and the marks and line styles of the engine's decor store.
// Positions always come from the line's layout, so a segment edge never moves
// text. A later mark wins field by field. min_width is ignored, as the Rust
// plain text element does not read it.

import "core:slice"
import gtext "../../vendor/gekko/text"
import "../decor"
import ed "../editor"
import hl "../highlight"
import mv "../metalview"
import sw "../strip_window"
import dec "./decision"

// Longest display run one sprite holds, so no sprite passes the bitmap limit.
CODE_SEGMENT_BYTES :: 256

// Marks and line styles of the visible bytes, collected once per frame.
Code_Decor :: struct {
	marks:   [dynamic]decor.Mark,
	formats: decor.Resolved_Lines,
}

// lifetime: the caller destroys it in the frame that collected it.
code_decor_collect :: proc(b: ^Pane_Box, e: ^ed.Engine, from, to: uint) -> (out: Code_Decor, ok: bool) {
	store := ed.engine_decor(e)
	out.marks = make([dynamic]decor.Mark, b.allocator)
	it := decor.store_marks_iter(store)
	for {
		_, m, more := decor.mark_iter_next(&it)
		if !more {break}
		if m.from < to && m.to > from {
			if _, err := append(&out.marks, m); err != nil {
				code_decor_destroy(&out)
				return {}, false
			}
		}
	}
	if decor.store_line_format_count(store) > 0 {
		formats, err := decor.store_resolve_line_formats(store, ed.engine_doc(e), b.allocator)
		if err != .None {
			code_decor_destroy(&out)
			return {}, false
		}
		out.formats = formats
	}
	return out, true
}

code_decor_destroy :: proc(d: ^Code_Decor) {
	delete(d.marks)
	if d.formats.rows != nil {decor.resolved_destroy(&d.formats)}
	d^ = {}
}

// The line style of one line: a later format wins field by field.
code_line_style :: proc(d: ^Code_Decor, line: uint) -> (s: decor.Line_Format_Style) {
	for r in d.formats.rows {
		if r.line != line {continue}
		f := r.style
		if v, ok := f.background.?; ok {s.background = v}
		if v, ok := f.color.?; ok {s.color = v}
		if v, ok := f.weight.?; ok {s.weight = v}
		if v, ok := f.font_style.?; ok {s.font_style = v}
		if v, ok := f.opacity.?; ok {s.opacity = v}
	}
	return
}

// The mark style of one byte: a later mark wins field by field, opacities multiply.
code_mark_style :: proc(d: ^Code_Decor, at: uint) -> (s: decor.Mark_Style, opacity: f32) {
	opacity = 1
	for m in d.marks {
		if at < m.from || at >= m.to {continue}
		f := m.style
		if v, ok := f.color.?; ok {s.color = v}
		if v, ok := f.background.?; ok {s.background = v}
		if v, ok := f.weight.?; ok {s.weight = v}
		if v, ok := f.font_style.?; ok {s.font_style = v}
		if v, ok := f.underline.?; ok {s.underline = v}
		if v, ok := f.strike.?; ok {s.strike = v}
		if v, ok := f.opacity.?; ok {opacity = decor.combine_opacity(opacity, v)}
	}
	return
}

// A syntax token of one line, in line relative source bytes.
Code_Token :: struct {
	from, to: int,
	color:    [4]f32,
}

code_tokens :: proc(e: ^ed.Engine, batch: ^hl.Batch, row: ed.Visible_Row, out: ^[dynamic]Code_Token) {
	clear(out)
	li := int(row.index) - int(batch.first)
	if li < 0 || li + 1 >= len(batch.offsets) {return}
	pos := 0
	for ti in int(batch.offsets[li]) ..< int(batch.offsets[li + 1]) {
		tok := batch.tokens[ti]
		tf, tt, ok := ed.engine_line_token_range(e, row.index, tok)
		lf := int(tf - row.range.from) if ok else int(tok.from)
		lt := int(tt - row.range.from) if ok else int(tok.to)
		lf = clamp(lf, pos, len(row.text))
		lt = clamp(lt, lf, len(row.text))
		if lt > lf {
			append(out, Code_Token{lf, lt, tag_color(tok.tag)})
			pos = lt
		}
	}
}

// Draws the text of one visual row in segments.
code_draw_text :: proc(b: ^Pane_Box, c: ^sw.Canvas, l: ^Code_Layout, v: int, d: ^Code_Decor, line_from: uint,
                       line: decor.Line_Format_Style, tokens: []Code_Token, cuts: ^[dynamic]int,
                       top, row_h, size: f64) -> bool {
	if len(l.cells) == 0 {return true}
	first, last := l.breaks[v], l.breaks[v + 1]
	stops := l.line.stops
	origin := code_row_origin(l, v)
	content_x := b.body.x + CODE_GUTTER
	bidi := false
	for s in stops[first:last + 1] {bidi ||= s.has_secondary}
	// A long line is cut only where the clip can show it. Positions rise with the
	// clusters unless a right to left run is on the row.
	lo, hi := first, last
	if !bidi {
		lo = max(code_stop_before(stops[first:last + 1], c.clip.x - content_x + origin - row_h) + first, first)
		hi = min(code_stop_before(stops[first:last + 1], c.clip.x + c.clip.width - content_x + origin) + first + 1, last)
	}
	from, to := stops[lo].byte_offset, stops[hi].byte_offset
	if from >= to {return true}
	source_from, source_to := mv.source_of_display(&l.m, from), mv.source_of_display(&l.m, to)
	clear(cuts)
	cut :: proc(l: ^Code_Layout, cuts: ^[dynamic]int, at, from, to: int) {
		// The next stop, so no segment splits a cluster.
		stops := l.line.stops
		i := code_stop_at(l, at)
		if stops[i].byte_offset < at && i + 1 < len(stops) {i += 1}
		v := clamp(stops[i].byte_offset, from, to)
		append(cuts, v)
	}
	append(cuts, from, to)
	for t in tokens {
		if t.to <= source_from || t.from >= source_to {continue}
		cut(l, cuts, mv.display_of_source(&l.m, t.from), from, to)
		cut(l, cuts, mv.display_of_source(&l.m, t.to), from, to)
	}
	line_to := line_from + uint(len(l.source))
	for m in d.marks {
		if m.from >= line_to || m.to <= line_from {continue}
		cut(l, cuts, mv.display_of_source(&l.m, int(max(m.from, line_from) - line_from)), from, to)
		cut(l, cuts, mv.display_of_source(&l.m, int(min(m.to, line_to) - line_from)), from, to)
	}
	for s in stops[first:last + 1] {
		if s.has_secondary {append(cuts, s.byte_offset)}
	}
	for at := from + CODE_SEGMENT_BYTES; at < to; at += CODE_SEGMENT_BYTES {
		cut(l, cuts, at, from, to)
	}
	slice.sort(cuts[:])
	token := 0 // tokens and cuts both rise
	for k in 0 ..< len(cuts) - 1 {
		s, e := cuts[k], cuts[k + 1]
		if e <= s {continue}
		text := l.m.display[s:e]
		blank := true
		for i in 0 ..< len(text) {blank &&= text[i] == ' '}
		if blank {continue}
		i, j := code_stop_at(l, s), code_stop_at(l, e)
		left := min(stops[i].primary, stops[j].primary)
		width := abs(stops[j].primary - stops[i].primary)
		if bidi && j > i {
			a, aw, aok := code_cursor_span(stops, stops[i].byte_offset, code_cluster_direction(l.m.display[stops[i].byte_offset:]))
			z, zw, zok := code_cursor_span(stops, stops[j - 1].byte_offset, code_cluster_direction(l.m.display[stops[j - 1].byte_offset:]))
			if aok && zok {
				left = min(a, z)
				width = max(a + aw, z + zw) - left
			}
		}
		x := content_x + left - origin
		if x > c.clip.x + c.clip.width || x + width < c.clip.x - row_h {continue}
		source := mv.source_of_display(&l.m, s)
		for token < len(tokens) && tokens[token].to <= source {token += 1}
		color := CODE_TEXT
		if token < len(tokens) && source >= tokens[token].from {color = tokens[token].color}
		mark, opacity := code_mark_style(d, line_from + uint(source))
		syntax: Maybe(decor.Rgba)
		if color != CODE_TEXT {syntax = color}
		ink := decor.resolve_plain_color(CODE_TEXT, syntax, line.color, mark.color)
		if v, has := line.opacity.?; has {opacity = decor.combine_opacity(opacity, v)}
		ink.a *= opacity
		weight := decor.resolve_plain_font_weight(.Normal, line.weight, mark.weight)
		style := line.font_style
		if v, has := mark.font_style.?; has {style = v}
		flags: gtext.Emphasis_Flags
		if weight == .Bold {flags += {.Bold}}
		if v, has := style.?; has && v == .Italic {flags += {.Oblique}}
		if _, ok := sw.canvas_text(c, text, x, top, row_h, size, ink, flags); !ok {return false}
	}
	return true
}

// The index of the last stop left of x, 0 if none. The stops must rise in x.
code_stop_before :: proc(stops: []gtext.Stop, x: f64) -> int {
	lo, hi := 0, len(stops)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if stops[mid].primary < x {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return max(lo - 1, 0)
}

// Mark backgrounds (before the text), or underlines and strikes (after it).
code_draw_marks :: proc(b: ^Pane_Box, c: ^sw.Canvas, l: ^Code_Layout, v: int, d: ^Code_Decor, line_from: uint,
                        top, row_h: f64, backgrounds: bool) -> bool {
	line_to := line_from + uint(len(l.source))
	content_x := b.body.x + CODE_GUTTER
	for m in d.marks {
		if m.from >= line_to || m.to <= line_from {continue}
		from := int(max(m.from, line_from) - line_from)
		to := int(min(m.to, line_to) - line_from)
		left, width, ok := code_layout_span(l, v, from, to)
		if !ok || width <= 0 {continue}
		x := content_x + left
		style := m.style
		if backgrounds {
			if color, has := style.background.?; has && !sw.canvas_fill(c, sw.Rect{x, top, width, row_h}, color) {return false}
			continue
		}
		if u, has := style.underline.?; has {
			h := f64(max(u.thickness, 1))
			if !sw.canvas_fill(c, sw.Rect{x, top + row_h - h - 1, width, h}, u.color) {return false}
		}
		if color, has := style.strike.?; has && !sw.canvas_fill(c, sw.Rect{x, top + row_h * 0.55, width, 1}, color) {return false}
	}
	return true
}

// Each shaped cluster of the row that holds a marked (composing) byte is
// underlined over its own advance.
code_draw_composition :: proc(b: ^Pane_Box, c: ^sw.Canvas, l: ^Code_Layout, v, mark_lo, mark_hi: int, top, row_h: f64) -> bool {
	if mark_hi <= mark_lo || len(l.cells) == 0 {return true}
	from, to := mv.display_of_source(&l.m, mark_lo), mv.display_of_source(&l.m, mark_hi)
	band := dec.Rect{b.body.x + CODE_GUTTER, b.body.y, max(b.body.w - CODE_GUTTER, 0), b.body.h}
	origin := code_row_origin(l, v)
	stops := l.line.stops
	for i in l.breaks[v] ..< l.breaks[v + 1] {
		start, end := stops[i], stops[i + 1]
		if end.byte_offset <= from || start.byte_offset >= to {continue}
		left := b.body.x + CODE_GUTTER + min(start.primary, end.primary) - origin
		width := abs(end.primary - start.primary)
		if !finite64(left) || !finite64(width) {return false}
		rule := dec.rect_intersect({left, top + row_h - CODE_MARK_HEIGHT, width, CODE_MARK_HEIGHT}, band)
		if !dec.rect_empty(rule) && !sw.canvas_fill(c, to_sw_rect(rule), CODE_MARK) {return false}
	}
	return true
}

// --- public styling -----------------------------------------------------------

// Applies to the committed engine first and then to a live preview. A refused
// call changes nothing.
@(private = "file")
code_style_apply :: proc(ws: ^Workspace, key: u64, call: proc(e: ^ed.Engine, data: rawptr) -> ed.Error, data: rawptr) -> Error {
	b := code_pane_of(ws, key) or_return
	if err := call(&b.eng, data); err != .None {return code_error(err)}
	if b.ime.preview.ready {
		if err := call(&b.ime.preview, data); err != .None {
			fail(ws, .Allocation)
			return code_error(err)
		}
	}
	b.adapter.redraw = true
	code_damage(b)
	return .None
}

@(private = "file")
Code_Style_Call :: struct {
	owner:   string,
	marks:   []decor.Mark,
	formats: []decor.Line_Format,
}

set_code_marks :: proc(ws: ^Workspace, key: u64, owner: string, marks: []decor.Mark) -> Error {
	call := Code_Style_Call{owner = owner, marks = marks}
	return code_style_apply(ws, key, proc(e: ^ed.Engine, data: rawptr) -> ed.Error {
		c := (^Code_Style_Call)(data)
		return ed.engine_set_marks(e, c.owner, c.marks)
	}, &call)
}

clear_code_marks :: proc(ws: ^Workspace, key: u64, owner: string) -> Error {
	call := Code_Style_Call{owner = owner}
	return code_style_apply(ws, key, proc(e: ^ed.Engine, data: rawptr) -> ed.Error {
		return ed.engine_clear_marks(e, (^Code_Style_Call)(data).owner)
	}, &call)
}

set_code_line_formats :: proc(ws: ^Workspace, key: u64, owner: string, formats: []decor.Line_Format) -> Error {
	call := Code_Style_Call{owner = owner, formats = formats}
	return code_style_apply(ws, key, proc(e: ^ed.Engine, data: rawptr) -> ed.Error {
		c := (^Code_Style_Call)(data)
		return ed.engine_set_line_formats(e, c.owner, c.formats)
	}, &call)
}

clear_code_line_formats :: proc(ws: ^Workspace, key: u64, owner: string) -> Error {
	call := Code_Style_Call{owner = owner}
	return code_style_apply(ws, key, proc(e: ^ed.Engine, data: rawptr) -> ed.Error {
		return ed.engine_clear_line_formats(e, (^Code_Style_Call)(data).owner)
	}, &call)
}
