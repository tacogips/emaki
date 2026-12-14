package rich_codec

// Canonical encoder. Output is compact UTF-8 JSON in the exact key order of
// rich/persist.rs (root fields in listed order, nested objects in BTreeMap
// lexical order). Encoding is two passes over the same traversal: the first
// counts bytes and values against the budgets, the second fills an exact
// allocation. Nothing in the source is read after return or mutated.

import "base:runtime"
import "core:slice"
import "core:unicode/utf8"
import drawing "../drawing"
import rich "../rich"

@(private)
Writer :: struct {
	buf:      []u8, // nil while counting
	n:        int,
	counting: bool,
	over:     bool, // output budget exceeded (or a defensive overrun)
	values:   int, // JSON values plus keys emitted so far
}

@(private)
w_raw :: proc(w: ^Writer, s: string) {
	if w.over {
		return
	}
	if len(s) > MAX_OUTPUT - w.n {
		w.over = true
		return
	}
	if !w.counting {
		if w.n + len(s) > len(w.buf) {
			w.over = true
			return
		}
		copy(w.buf[w.n:], s)
	}
	w.n += len(s)
}

@(private)
w_value :: proc(w: ^Writer) {
	if w.values <= MAX_VALUES {
		w.values += 1
	}
}

@(private)
w_null :: proc(w: ^Writer) {
	w_value(w)
	w_raw(w, "null")
}

@(private)
w_bool :: proc(w: ^Writer, b: bool) {
	w_value(w)
	w_raw(w, "true" if b else "false")
}

@(private)
w_u64 :: proc(w: ^Writer, v: u64) {
	w_value(w)
	tmp: [20]u8
	n := format_u64(tmp[:], v)
	w_raw(w, string(tmp[:n]))
}

// Finite lanes print as shortest decimals; NaN and infinities print as 0.
@(private)
w_f32 :: proc(w: ^Writer, f: f32) {
	w_value(w)
	bits := transmute(u32)f
	if !is_finite_bits(bits) {
		w_raw(w, "0")
		return
	}
	tmp: [64]u8
	n := format_f32_bits(tmp[:], bits)
	w_raw(w, string(tmp[:n]))
}

@(private)
HEX_DIGITS := [16]u8{'0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f'}

@(private)
w_string :: proc(w: ^Writer, s: string) {
	w_value(w)
	w_raw(w, "\"")
	start := 0
	for i in 0 ..< len(s) {
		if w.over {
			return
		}
		c := s[i]
		if c >= 0x20 && c != '"' && c != '\\' {
			continue
		}
		w_raw(w, s[start:i])
		start = i + 1
		switch c {
		case '"':
			w_raw(w, "\\\"")
		case '\\':
			w_raw(w, "\\\\")
		case 0x08:
			w_raw(w, "\\b")
		case 0x0C:
			w_raw(w, "\\f")
		case '\n':
			w_raw(w, "\\n")
		case '\r':
			w_raw(w, "\\r")
		case '\t':
			w_raw(w, "\\t")
		case:
			esc := [6]u8{'\\', 'u', '0', '0', HEX_DIGITS[c >> 4], HEX_DIGITS[c & 0xF]}
			w_raw(w, string(esc[:]))
		}
	}
	w_raw(w, s[start:])
	w_raw(w, "\"")
}

@(private)
w_key :: proc(w: ^Writer, name: string, first: bool) {
	w_value(w)
	if !first {
		w_raw(w, ",")
	}
	w_raw(w, "\"")
	w_raw(w, name)
	w_raw(w, "\":")
}

@(private)
w_open :: proc(w: ^Writer, open: string) {
	w_value(w)
	w_raw(w, open)
}

@(private)
w_opt_bool :: proc(w: ^Writer, o: rich.Opt(bool)) {
	if o.present {
		w_bool(w, o.value)
	} else {
		w_null(w)
	}
}

@(private)
w_color :: proc(w: ^Writer, c: [4]f32) {
	w_open(w, "{")
	w_key(w, "a", true)
	w_f32(w, c[3])
	w_key(w, "b", false)
	w_f32(w, c[2])
	w_key(w, "g", false)
	w_f32(w, c[1])
	w_key(w, "r", false)
	w_f32(w, c[0])
	w_raw(w, "}")
}

@(private)
w_opt_color :: proc(w: ^Writer, present: bool, c: [4]f32) {
	if present {
		w_color(w, c)
	} else {
		w_null(w)
	}
}

@(private)
w_point :: proc(w: ^Writer, p: drawing.Pt) {
	w_open(w, "{")
	w_key(w, "x", true)
	w_f32(w, p.x)
	w_key(w, "y", false)
	w_f32(w, p.y)
	w_raw(w, "}")
}

@(private)
w_span :: proc(w: ^Writer, s: rich.Rich_Span) {
	w_open(w, "{")
	w_key(w, "bold", true)
	w_opt_bool(w, s.bold)
	w_key(w, "color", false)
	w_opt_color(w, s.color.present, s.color.value)
	w_key(w, "fontSize", false)
	if s.font_size.present {
		w_f32(w, s.font_size.value)
	} else {
		w_null(w)
	}
	w_key(w, "from", false)
	w_u64(w, u64(s.from))
	w_key(w, "highlight", false)
	w_opt_color(w, s.highlight.present, s.highlight.value)
	w_key(w, "inclusive", false)
	w_bool(w, s.inclusive)
	w_key(w, "italic", false)
	w_opt_bool(w, s.italic)
	w_key(w, "strike", false)
	w_opt_bool(w, s.strike)
	w_key(w, "to", false)
	w_u64(w, u64(s.to))
	w_key(w, "underline", false)
	w_opt_bool(w, s.underline)
	w_raw(w, "}")
}

@(private)
w_block :: proc(w: ^Writer, b: rich.Block_Entry) {
	w_open(w, "{")
	w_key(w, "align", true)
	switch b.layout.align {
	case .Left:
		w_string(w, "left")
	case .Center:
		w_string(w, "center")
	case .Right:
		w_string(w, "right")
	case .Justify:
		w_string(w, "justify")
	}
	w_key(w, "background", false)
	w_opt_color(w, b.layout.background.present, b.layout.background.value)
	w_key(w, "headingLevel", false)
	w_u64(w, u64(b.layout.heading_level))
	w_key(w, "indent", false)
	w_f32(w, b.layout.indent)
	w_key(w, "line", false)
	w_u64(w, u64(b.line))
	w_key(w, "spaceAfter", false)
	w_f32(w, b.layout.space_after)
	w_key(w, "spaceBefore", false)
	w_f32(w, b.layout.space_before)
	w_raw(w, "}")
}

@(private)
w_media :: proc(w: ^Writer, m: rich.Media_Kind) {
	w_open(w, "{")
	switch v in m {
	case nil:
	// Rejected by validation before any writing.
	case rich.Image:
		w_key(w, "alt", true)
		w_string(w, v.alt)
		w_key(w, "kind", false)
		w_string(w, "image")
		w_key(w, "src", false)
		w_string(w, v.src)
	case rich.Video:
		w_key(w, "durationMs", true)
		w_u64(w, v.duration_ms)
		w_key(w, "kind", false)
		w_string(w, "video")
		w_key(w, "playing", false)
		w_bool(w, v.playing)
		w_key(w, "positionMs", false)
		w_u64(w, v.position_ms)
		w_key(w, "poster", false)
		if v.poster.present {
			w_string(w, v.poster.value)
		} else {
			w_null(w)
		}
		w_key(w, "src", false)
		w_string(w, v.src)
	case rich.Canvas:
		w_key(w, "canvasId", true)
		w_u64(w, v.canvas_id)
		w_key(w, "kind", false)
		w_string(w, "canvas")
		w_key(w, "title", false)
		w_string(w, v.title)
	case rich.Custom:
		w_key(w, "customKind", true)
		w_string(w, v.kind)
		w_key(w, "kind", false)
		w_string(w, "custom")
		w_key(w, "payload", false)
		w_string(w, v.payload)
	}
	w_raw(w, "}")
}

@(private)
w_element :: proc(w: ^Writer, e: rich.Rich_Element) {
	w_open(w, "{")
	w_key(w, "anchor", true)
	w_u64(w, u64(e.pos))
	w_key(w, "display", false)
	if e.display == .Inline {
		w_string(w, "inline")
	} else {
		w_string(w, "block")
	}
	w_key(w, "id", false)
	w_u64(w, e.id)
	w_key(w, "media", false)
	w_media(w, e.media)
	w_key(w, "metrics", false)
	w_open(w, "{")
	w_key(w, "ascent", true)
	w_f32(w, e.metrics.ascent)
	w_key(w, "height", false)
	w_f32(w, e.metrics.height)
	w_key(w, "width", false)
	w_f32(w, e.metrics.width)
	w_raw(w, "}")
	w_raw(w, "}")
}

@(private)
w_corners :: proc(w: ^Writer, kind: string, a, b: drawing.Pt) {
	w_key(w, "a", true)
	w_point(w, a)
	w_key(w, "b", false)
	w_point(w, b)
	w_key(w, "kind", false)
	w_string(w, kind)
}

@(private)
w_shape :: proc(w: ^Writer, s: drawing.Shape) {
	w_open(w, "{")
	w_key(w, "fill", true)
	w_opt_color(w, s.fill.present, s.fill.value)
	w_key(w, "id", false)
	w_u64(w, s.id)
	w_key(w, "kind", false)
	w_open(w, "{")
	switch k in s.kind {
	case nil:
	// Rejected by validation before any writing.
	case drawing.Freehand:
		w_key(w, "kind", true)
		w_string(w, "freehand")
		w_key(w, "points", false)
		w_open(w, "[")
		for p, i in k.points {
			if i > 0 {
				w_raw(w, ",")
			}
			w_point(w, p)
		}
		w_raw(w, "]")
	case drawing.Rect:
		w_corners(w, "rect", k.a, k.b)
	case drawing.Ellipse:
		w_corners(w, "ellipse", k.a, k.b)
	case drawing.Line:
		w_corners(w, "line", k.a, k.b)
	case drawing.Arrow:
		w_corners(w, "arrow", k.a, k.b)
	case drawing.Text:
		w_key(w, "h", true)
		w_f32(w, k.h)
		w_key(w, "kind", false)
		w_string(w, "text")
		w_key(w, "label", false)
		w_string(w, k.label)
		w_key(w, "origin", false)
		w_point(w, k.origin)
		w_key(w, "w", false)
		w_f32(w, k.w)
	}
	w_raw(w, "}")
	w_key(w, "stroke", false)
	w_color(w, s.stroke)
	w_key(w, "strokeWidth", false)
	w_f32(w, s.stroke_width)
	w_raw(w, "}")
}

@(private)
w_canvas :: proc(w: ^Writer, c: ^drawing.Canvas_Doc) {
	w_open(w, "{")
	w_key(w, "camera", true)
	w_open(w, "{")
	w_key(w, "panX", true)
	w_f32(w, c.camera.pan_x)
	w_key(w, "panY", false)
	w_f32(w, c.camera.pan_y)
	w_key(w, "zoom", false)
	w_f32(w, c.camera.zoom)
	w_raw(w, "}")
	w_key(w, "id", false)
	w_u64(w, c.id)
	w_key(w, "shapes", false)
	w_open(w, "[")
	for s, i in drawing.shapes(c) {
		if i > 0 {
			w_raw(w, ",")
		}
		w_shape(w, s)
	}
	w_raw(w, "]")
	w_key(w, "title", false)
	w_string(w, c.title)
	w_raw(w, "}")
}

@(private)
emit_doc :: proc(w: ^Writer, v: Doc_View) {
	w_open(w, "{")
	w_key(w, "format", true)
	w_string(w, FORMAT_TAG)
	w_key(w, "docFormat", false)
	w_string(w, v.doc_format)
	w_key(w, "language", false)
	if v.language.present {
		w_string(w, v.language.value)
	} else {
		w_null(w)
	}
	w_key(w, "text", false)
	w_string(w, v.text)
	w_key(w, "spans", false)
	w_open(w, "[")
	for s, i in v.spans {
		if i > 0 {
			w_raw(w, ",")
		}
		w_span(w, s)
	}
	w_raw(w, "]")
	w_key(w, "blocks", false)
	w_open(w, "[")
	for b, i in v.blocks {
		if i > 0 {
			w_raw(w, ",")
		}
		w_block(w, b)
	}
	w_raw(w, "]")
	w_key(w, "elements", false)
	w_open(w, "[")
	for e, i in v.elements {
		if i > 0 {
			w_raw(w, ",")
		}
		w_element(w, e)
	}
	w_raw(w, "]")
	w_key(w, "canvases", false)
	w_open(w, "[")
	for i in 0 ..< len(v.canvases) {
		if i > 0 {
			w_raw(w, ",")
		}
		w_canvas(w, &v.canvases[i])
	}
	w_raw(w, "]")
	w_raw(w, "}")
}

// ---------------------------------------------------------------------------
// Source validation

@(private)
invalid_data :: proc() -> Persist_Error {
	return fail_code(.Invalid_Data, 0)
}

@(private)
bad_utf8 :: proc() -> Persist_Error {
	return fail_code(.Invalid_Utf8, 0)
}

@(private)
media_error :: proc(m: rich.Media_Kind) -> Persist_Error {
	switch v in m {
	case nil:
		return invalid_data()
	case rich.Image:
		if !utf8.valid_string(v.src) || !utf8.valid_string(v.alt) {
			return bad_utf8()
		}
	case rich.Video:
		if !utf8.valid_string(v.src) || (v.poster.present && !utf8.valid_string(v.poster.value)) {
			return bad_utf8()
		}
	case rich.Canvas:
		if !utf8.valid_string(v.title) {
			return bad_utf8()
		}
	case rich.Custom:
		if !utf8.valid_string(v.kind) || !utf8.valid_string(v.payload) {
			return bad_utf8()
		}
	}
	return {}
}

@(private)
shape_error :: proc(s: drawing.Shape) -> Persist_Error {
	switch k in s.kind {
	case nil:
		return invalid_data()
	case drawing.Text:
		if !utf8.valid_string(k.label) {
			return bad_utf8()
		}
	case drawing.Freehand, drawing.Rect, drawing.Ellipse, drawing.Line, drawing.Arrow:
	}
	return {}
}

// Checks everything the writer cannot express: invalid tags, nil variants,
// invalid UTF-8, disordered block lines, impossible element identities and
// uninitialized canvases. Raw span and anchor ranges stay unrestricted.
@(private)
validate_view :: proc(v: Doc_View, a: runtime.Allocator) -> Persist_Error {
	if !utf8.valid_string(v.doc_format) || !utf8.valid_string(v.text) {
		return bad_utf8()
	}
	if v.language.present && !utf8.valid_string(v.language.value) {
		return bad_utf8()
	}
	for b, i in v.blocks {
		if u8(b.layout.align) > u8(rich.Block_Align.Justify) {
			return invalid_data()
		}
		if i > 0 && v.blocks[i - 1].line >= b.line {
			return invalid_data()
		}
	}
	for e in v.elements {
		if u8(e.display) > u8(rich.Element_Display.Block) || e.id == max(u64) {
			return invalid_data()
		}
		if err := media_error(e.media); err.code != .None {
			return err
		}
	}
	if len(v.elements) >= 2 {
		pairs, perr := make_slice(u64, len(v.elements), a)
		if perr != .None {
			return fail_code(perr, 0)
		}
		defer delete(pairs, a)
		for e, i in v.elements {
			pairs[i] = e.id
		}
		slice.sort(pairs)
		for i in 1 ..< len(pairs) {
			if pairs[i] == pairs[i - 1] {
				return invalid_data()
			}
		}
	}
	for i in 0 ..< len(v.canvases) {
		c := &v.canvases[i]
		if drawing.next_shape_id(c) == 0 {
			return invalid_data() // not initialized
		}
		if !utf8.valid_string(c.title) {
			return bad_utf8()
		}
		for s in drawing.shapes(c) {
			if err := shape_error(s); err.code != .None {
				return err
			}
		}
	}
	return {}
}

// encode writes src as an emaki-doc-v1 document. On .None dst is replaced
// (zero or live) and the old bytes are released with their own allocator; on
// any other code dst is untouched. src is only read during the call.
encode :: proc(dst: ^Encoded, src: Doc_View, allocator := context.allocator) -> Persist_Error {
	if err := validate_view(src, allocator); err.code != .None {
		return err
	}
	counter := Writer {
		counting = true,
	}
	emit_doc(&counter, src)
	if counter.over || counter.values > MAX_VALUES {
		return fail_code(.Limit_Exceeded, 0)
	}
	size := counter.n
	if size <= 0 {
		return fail_code(.Overflow, 0)
	}
	buf, merr := make([]u8, size, allocator)
	if merr != nil {
		return fail_code(.Out_Of_Memory, 0)
	}
	w := Writer {
		buf = buf,
	}
	emit_doc(&w, src)
	if w.over || w.n != size {
		delete(buf, allocator)
		return invalid_data() // the passes disagree: cannot happen
	}
	old := dst^
	dst^ = Encoded {
		bytes     = buf,
		allocator = allocator,
		ready     = true,
	}
	encoded_destroy(&old)
	return {}
}
