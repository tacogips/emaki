#+build darwin
package rich_layout

import dec "../decor"
import h "../highlight"
import r "../rich"
import t "../typography"

// A boundary between logical lines. Heights, line offsets and measure line
// refs use the line number. Row offsets and measure rows use the row count.
// Piece glyph ranges and piece/glyph y values parallel their respective slabs.
// The scalar tables share one index. The final boundary excludes the sentinel
// scalar at end of text, which has no following character.
// Visible rows, clipped runs, visible offsets and IME rows are assembled at
// publication. Faces, face details and ascents are shared by the whole plan.
@(private)
Line_Start :: struct {
	rows, pieces, glyphs, positions, runs, ime_stops, ime_glyphs: int,
	stops, bounds, row_glyphs, row_runs, boxes, scalars: int,
}

// Keep only the element inputs that affect layout. Media payloads and runtime
// playback state belong to the command store and are never borrowed here.
@(private)
Edit_Element :: struct {
	id: u64,
	pos: uint,
	display: r.Element_Display,
	kind: typeid,
	metrics: r.Element_Metrics,
}

@(private)
edit_element :: proc(element: r.Rich_Element) -> Edit_Element {
	kind: typeid
	switch value in element.media {
	case r.Image:  kind = typeid_of(type_of(value))
	case r.Video:  kind = typeid_of(type_of(value))
	case r.Canvas: kind = typeid_of(type_of(value))
	case r.Custom: kind = typeid_of(type_of(value))
	case:          kind = nil
	}
	return {element.id, element.pos, element.display, kind, element.metrics}
}

// lifetime: Measures owns the arrays and name bytes. Token tags are static.
@(private)
Edit_Inputs :: struct {
	enabled: bool,
	starts: [dynamic]Line_Start,
	spans: [dynamic]r.Rich_Span,
	marks: [dynamic]dec.Mark,
	tokens: [dynamic]h.Line_Token,
	token_lines: [dynamic][2]int,
	formats: [dynamic]dec.Resolved_Line_Format,
	blocks: [dynamic]r.Block_Entry,
	elements: [dynamic]Edit_Element,
	previews: [dynamic]Line_Preview,
	names: [dynamic]u8,
	palette: Maybe(dec.Palette),
	font: t.Text_Style_Spec,
	cursor: Cursor,
	foreground: Color,
	lead: f32,
}

@(private)
edit_inputs_init :: proc(e: ^Edit_Inputs, a: A) {
	e.starts.allocator = a
	e.spans.allocator = a
	e.marks.allocator = a
	e.tokens.allocator = a
	e.token_lines.allocator = a
	e.formats.allocator = a
	e.blocks.allocator = a
	e.elements.allocator = a
	e.previews.allocator = a
	e.names.allocator = a
}

@(private)
edit_inputs_destroy :: proc(e: ^Edit_Inputs) {
	if p, has := e.palette.?; has {delete(p.tokens)}
	delete(e.names)
	delete(e.previews)
	delete(e.elements)
	delete(e.blocks)
	delete(e.formats)
	delete(e.token_lines)
	delete(e.tokens)
	delete(e.marks)
	delete(e.spans)
	delete(e.starts)
	e^ = {}
}

@(private)
edit_scope :: proc(data: Content) -> bool {
	return len(data.shifts) == 0 && len(data.pads) == 0 && len(data.columns) == 0
}

@(private)
line_start :: proc(s: ^Plan_Data, scalar: int) -> Line_Start {
	m := &s.measures
	return {len(s.rows), len(s.pieces), len(s.glyphs), len(s.positions),
		len(s.runs), len(s.ime_stops), len(s.ime_glyphs),
		len(m.stops),
		len(m.bounds), len(m.row_glyphs), len(m.row_runs), len(m.boxes), scalar}
}

// Capture the values before the command, decor, and highlight owners can
// change. Reserve all name bytes first so their slices survive every append.
@(private)
capture_edit_inputs :: proc(e: ^Edit_Inputs, data: Content, options: Options) -> bool {
	e.enabled = edit_scope(data)
	if !e.enabled {return true}
	e.font, e.cursor, e.foreground, e.lead = options.font, options.cursor, options.foreground, data.lead

	name_bytes := 0
	for format in options.formats {
		if marker, has := format.style.gutter_marker.?; has {
			if len(marker.text) > max(int) - name_bytes {return false}
			name_bytes += len(marker.text)
		}
	}
	if p := options.palette; p != nil {
		for token in p.tokens {
			if len(token.key) > max(int) - name_bytes {return false}
			name_bytes += len(token.key)
		}
	}
	if !reserve_slab(&e.names, name_bytes, name_bytes) ||
	   !append_all(&e.spans, data.spans) || !append_all(&e.marks, options.marks) ||
	   !append_all(&e.blocks, data.blocks) || !append_all(&e.formats, options.formats) ||
	   !append_all(&e.previews, options.previews) {
		return false
	}
	if !reserve_slab(&e.elements, len(data.elements), len(data.elements)) {return false}
	for element in data.elements {
		if !push(&e.elements, edit_element(element)) {return false}
	}
	for &format in e.formats {
		if marker, has := format.style.gutter_marker.?; has {
			start := len(e.names)
			if !append_all(&e.names, transmute([]u8)marker.text) {return false}
			format.style.gutter_marker = dec.Gutter_Marker{string(e.names[start:]), marker.color}
		}
	}
	if p := options.palette; p != nil {
		value := p^
		value.tokens = {}
		value.tokens.allocator = e.names.allocator
		value.allocator = e.names.allocator
		if !reserve_slab(&value.tokens, len(p.tokens), len(p.tokens)) {return false}
		for token in p.tokens {
			start := len(e.names)
			if !append_all(&e.names, token.key) {delete(value.tokens); return false}
			if !push(&value.tokens, dec.Token_Entry{e.names[start:], token.color}) {
				delete(value.tokens)
				return false
			}
		}
		e.palette = value
	}
	for line in options.tokens {
		start := len(e.tokens)
		if !append_all(&e.tokens, line) || !push(&e.token_lines, [2]int{start, len(e.tokens)}) {
			return false
		}
	}
	return true
}
