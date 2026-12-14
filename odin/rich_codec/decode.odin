package rich_codec

// Schema reader and decode transaction. Field order, messages and numeric
// conversions follow rich/persist.rs and rich/persist_canvas.rs exactly (the
// "read order" in design.md). All syntax is validated before any schema check.
// The result is built privately and replaces the destination only on success.

import "base:runtime"
import "core:slice"
import drawing "../drawing"
import rich "../rich"

@(private)
Key :: struct {
	name:    string,
	missing: string,
}

@(private)
Flavor :: enum u8 {
	Rich, // rich numeric diagnostics: invalid number, non-finite number
	Canvas, // canvas diagnostics: expected unsigned integer, number out of range
}

@(private)
Reader :: struct {
	input:  string,
	tokens: []Token,
	alloc:  runtime.Allocator,
	err:    Persist_Error,
}

// ---------------------------------------------------------------------------
// Key tables. The index constants name the slot of each key in the table.

@(private)
ROOT_KEYS := [?]Key {
	{"format", "missing format"},
	{"docFormat", "missing docFormat"},
	{"language", "missing language"},
	{"text", "missing text"},
	{"spans", "missing spans"},
	{"blocks", "missing blocks"},
	{"elements", "missing elements"},
	{"canvases", "missing canvases"},
}
@(private)
R_FORMAT :: 0
@(private)
R_DOC_FORMAT :: 1
@(private)
R_LANGUAGE :: 2
@(private)
R_TEXT :: 3
@(private)
R_SPANS :: 4
@(private)
R_BLOCKS :: 5
@(private)
R_ELEMENTS :: 6
@(private)
R_CANVASES :: 7

@(private)
SPAN_KEYS := [?]Key {
	{"from", "missing from"},
	{"to", "missing to"},
	{"inclusive", "missing inclusive"},
	{"bold", "missing bold"},
	{"italic", "missing italic"},
	{"underline", "missing underline"},
	{"strike", "missing strike"},
	{"fontSize", "missing fontSize"},
	{"color", "missing color"},
	{"highlight", "missing highlight"},
}

@(private)
COLOR_KEYS := [?]Key{{"r", "missing r"}, {"g", "missing g"}, {"b", "missing b"}, {"a", "missing a"}}

@(private)
BLOCK_KEYS := [?]Key {
	{"align", "missing align"},
	{"line", "missing line"},
	{"indent", "missing indent"},
	{"spaceBefore", "missing spaceBefore"},
	{"spaceAfter", "missing spaceAfter"},
	{"headingLevel", "missing headingLevel"},
	{"background", "missing background"},
}

@(private)
ELEM_KEYS := [?]Key {
	{"media", "missing media"},
	{"display", "missing display"},
	{"metrics", "missing metrics"},
	{"id", "missing id"},
	{"anchor", "missing anchor"},
}

@(private)
MEDIA_KEYS := [?]Key {
	{"kind", "missing kind"},
	{"src", "missing src"},
	{"alt", "missing alt"},
	{"poster", "missing poster"},
	{"durationMs", "missing durationMs"},
	{"playing", "missing playing"},
	{"positionMs", "missing positionMs"},
	{"canvasId", "missing canvasId"},
	{"title", "missing title"},
	{"customKind", "missing customKind"},
	{"payload", "missing payload"},
}

@(private)
METRICS_KEYS := [?]Key{{"width", "missing width"}, {"height", "missing height"}, {"ascent", "missing ascent"}}

@(private)
CANVAS_KEYS := [?]Key {
	{"camera", "missing camera"},
	{"shapes", "missing shapes"},
	{"id", "missing id"},
	{"title", "missing title"},
}

@(private)
CAMERA_KEYS := [?]Key{{"panX", "missing panX"}, {"panY", "missing panY"}, {"zoom", "missing zoom"}}

@(private)
SHAPE_KEYS := [?]Key {
	{"kind", "missing kind"},
	{"id", "missing id"},
	{"stroke", "missing stroke"},
	{"fill", "missing fill"},
	{"strokeWidth", "missing strokeWidth"},
}

@(private)
GEOM_KEYS := [?]Key {
	{"kind", "missing kind"},
	{"points", "missing points"},
	{"a", "missing a"},
	{"b", "missing b"},
	{"origin", "missing origin"},
	{"w", "missing w"},
	{"h", "missing h"},
	{"label", "missing label"},
}

@(private)
POINT_KEYS := [?]Key{{"x", "missing x"}, {"y", "missing y"}}

// ---------------------------------------------------------------------------
// Errors and field access

@(private)
schema_fail :: proc(r: ^Reader, msg: string) -> bool {
	r.err = Persist_Error {
		code    = .Schema,
		message = msg,
	}
	return false
}

@(private)
code_fail :: proc(r: ^Reader, code: Error) -> bool {
	r.err = fail_code(code, 0)
	return false
}

@(private)
req_object :: proc(r: ^Reader, tok: int) -> bool {
	if r.tokens[tok].kind != .Object {
		return schema_fail(r, "expected object")
	}
	return true
}

@(private)
req_array :: proc(r: ^Reader, tok: int) -> bool {
	if r.tokens[tok].kind != .Array {
		return schema_fail(r, "expected array")
	}
	return true
}

@(private)
req_string :: proc(r: ^Reader, tok: int) -> bool {
	if r.tokens[tok].kind != .String {
		return schema_fail(r, "expected string")
	}
	return true
}

@(private)
need :: proc(r: ^Reader, v: int, key: Key) -> bool {
	if v < 0 {
		return schema_fail(r, key.missing)
	}
	return true
}

// Decoded string equality without allocation. Decoded bytes never exceed the
// raw length and a name of n bytes needs at most 6n raw bytes (\u00XX).
@(private)
string_equals :: proc(r: ^Reader, tok: int, name: string) -> bool {
	t := r.tokens[tok]
	raw := r.input[t.start + 1:t.end - 1]
	if len(raw) < len(name) || len(raw) > 6 * len(name) {
		return false
	}
	buf: [32]u8
	if len(name) > len(buf) {
		return false
	}
	n := unescape(raw, buf[:])
	return n == len(name) && string(buf[:n]) == name
}

// Index of the first matching name, or -1.
@(private)
tag_index :: proc(r: ^Reader, tok: int, names: []string) -> int {
	for name, i in names {
		if string_equals(r, tok, name) {
			return i
		}
	}
	return -1
}

// For each key, the value token of the last member whose decoded name equals
// it (-1 if absent). Escaped spellings count; earlier duplicates are shadowed.
@(private)
find_fields :: proc(r: ^Reader, obj: int, keys: []Key, out: []int) {
	for i in 0 ..< len(out) {
		out[i] = -1
	}
	k := obj + 1
	for _ in 0 ..< r.tokens[obj].count {
		v := k + 1
		for key, i in keys {
			if string_equals(r, k, key.name) {
				out[i] = v
			}
		}
		k = r.tokens[v].sub_end
	}
}

@(private)
lexeme_of :: proc(r: ^Reader, v: int) -> string {
	t := r.tokens[v]
	return r.input[t.start:t.end]
}

@(private)
read_u64 :: proc(r: ^Reader, v: int, fl: Flavor) -> (out: u64, ok: bool) {
	if r.tokens[v].kind != .Number {
		if fl == .Rich {
			return 0, schema_fail(r, "expected number")
		}
		return 0, schema_fail(r, "expected unsigned integer")
	}
	n, nok := parse_u64(lexeme_of(r, v))
	if !nok {
		if fl == .Rich {
			return 0, schema_fail(r, "invalid number")
		}
		return 0, schema_fail(r, "expected unsigned integer")
	}
	return n, true
}

@(private)
read_u8 :: proc(r: ^Reader, v: int) -> (out: u8, ok: bool) {
	n, nok := read_u64(r, v, .Rich)
	if !nok {
		return 0, false
	}
	if n > 255 {
		return 0, schema_fail(r, "invalid number")
	}
	return u8(n), true
}

@(private)
read_f32 :: proc(r: ^Reader, v: int, fl: Flavor) -> (out: f32, ok: bool) {
	if r.tokens[v].kind != .Number {
		return 0, schema_fail(r, "expected number")
	}
	bits, st, pok := parse_f32_bits(lexeme_of(r, v))
	if !pok {
		if fl == .Rich {
			return 0, schema_fail(r, "invalid number")
		}
		return 0, schema_fail(r, "expected number")
	}
	if st == .Overflow {
		if fl == .Rich {
			return 0, schema_fail(r, "non-finite number")
		}
		return 0, schema_fail(r, "number out of range")
	}
	return transmute(f32)bits, true
}

@(private)
read_bool :: proc(r: ^Reader, v: int) -> (out: bool, ok: bool) {
	#partial switch r.tokens[v].kind {
	case .True:
		return true, true
	case .False:
		return false, true
	}
	return false, schema_fail(r, "expected boolean")
}

// Required field helpers: missing check, then conversion.
@(private)
u64_field :: proc(r: ^Reader, vals: []int, keys: []Key, i: int, fl: Flavor) -> (out: u64, ok: bool) {
	if !need(r, vals[i], keys[i]) {
		return 0, false
	}
	return read_u64(r, vals[i], fl)
}

@(private)
f32_field :: proc(r: ^Reader, vals: []int, keys: []Key, i: int, fl: Flavor) -> (out: f32, ok: bool) {
	if !need(r, vals[i], keys[i]) {
		return 0, false
	}
	return read_f32(r, vals[i], fl)
}

@(private)
bool_field :: proc(r: ^Reader, vals: []int, keys: []Key, i: int) -> (out: bool, ok: bool) {
	if !need(r, vals[i], keys[i]) {
		return false, false
	}
	return read_bool(r, vals[i])
}

// Requires the key and a string value (no allocation).
@(private)
string_token :: proc(r: ^Reader, vals: []int, keys: []Key, i: int) -> (tok: int, ok: bool) {
	if !need(r, vals[i], keys[i]) {
		return 0, false
	}
	if !req_string(r, vals[i]) {
		return 0, false
	}
	return vals[i], true
}

// Owned copy of a string token.
@(private)
dup_string :: proc(r: ^Reader, v: int) -> (out: string, ok: bool) {
	t := r.tokens[v]
	raw := r.input[t.start + 1:t.end - 1]
	n := unescape(raw, nil)
	if n == 0 {
		return "", true
	}
	buf, merr := make([]u8, n, r.alloc)
	if merr != nil {
		return "", code_fail(r, .Out_Of_Memory)
	}
	unescape(raw, buf)
	return string(buf), true
}

@(private)
is_null :: proc(r: ^Reader, v: int) -> bool {
	return r.tokens[v].kind == .Null
}

// ---------------------------------------------------------------------------
// Rich records

@(private)
read_color :: proc(r: ^Reader, tok: int, fl: Flavor) -> (c: [4]f32, ok: bool) {
	if !req_object(r, tok) {
		return {}, false
	}
	vals: [4]int
	find_fields(r, tok, COLOR_KEYS[:], vals[:])
	for i in 0 ..< 4 {
		v, vok := f32_field(r, vals[:], COLOR_KEYS[:], i, fl)
		if !vok {
			return {}, false
		}
		c[i] = v
	}
	return c, true
}

@(private)
opt_bool_field :: proc(r: ^Reader, vals: []int, keys: []Key, i: int) -> (o: rich.Opt(bool), ok: bool) {
	if !need(r, vals[i], keys[i]) {
		return {}, false
	}
	if is_null(r, vals[i]) {
		return {}, true
	}
	b, bok := read_bool(r, vals[i])
	if !bok {
		return {}, false
	}
	return rich.Opt(bool){present = true, value = b}, true
}

@(private)
opt_f32_field :: proc(r: ^Reader, vals: []int, keys: []Key, i: int) -> (o: rich.Opt(f32), ok: bool) {
	if !need(r, vals[i], keys[i]) {
		return {}, false
	}
	if is_null(r, vals[i]) {
		return {}, true
	}
	f, fok := read_f32(r, vals[i], .Rich)
	if !fok {
		return {}, false
	}
	return rich.Opt(f32){present = true, value = f}, true
}

@(private)
opt_color_field :: proc(r: ^Reader, vals: []int, keys: []Key, i: int) -> (o: rich.Opt(rich.Rgba), ok: bool) {
	if !need(r, vals[i], keys[i]) {
		return {}, false
	}
	if is_null(r, vals[i]) {
		return {}, true
	}
	c, cok := read_color(r, vals[i], .Rich)
	if !cok {
		return {}, false
	}
	return rich.Opt(rich.Rgba){present = true, value = c}, true
}

@(private)
read_span :: proc(r: ^Reader, tok: int, out: ^rich.Rich_Span) -> bool {
	if !req_object(r, tok) {
		return false
	}
	vals: [10]int
	find_fields(r, tok, SPAN_KEYS[:], vals[:])
	v: u64
	ok: bool
	if v, ok = u64_field(r, vals[:], SPAN_KEYS[:], 0, .Rich); !ok {
		return false
	}
	out.from = uint(v)
	if v, ok = u64_field(r, vals[:], SPAN_KEYS[:], 1, .Rich); !ok {
		return false
	}
	out.to = uint(v)
	if out.inclusive, ok = bool_field(r, vals[:], SPAN_KEYS[:], 2); !ok {
		return false
	}
	if out.bold, ok = opt_bool_field(r, vals[:], SPAN_KEYS[:], 3); !ok {
		return false
	}
	if out.italic, ok = opt_bool_field(r, vals[:], SPAN_KEYS[:], 4); !ok {
		return false
	}
	if out.underline, ok = opt_bool_field(r, vals[:], SPAN_KEYS[:], 5); !ok {
		return false
	}
	if out.strike, ok = opt_bool_field(r, vals[:], SPAN_KEYS[:], 6); !ok {
		return false
	}
	if out.font_size, ok = opt_f32_field(r, vals[:], SPAN_KEYS[:], 7); !ok {
		return false
	}
	if out.color, ok = opt_color_field(r, vals[:], SPAN_KEYS[:], 8); !ok {
		return false
	}
	if out.highlight, ok = opt_color_field(r, vals[:], SPAN_KEYS[:], 9); !ok {
		return false
	}
	return true
}

@(private)
ALIGN_TAGS := [?]string{"left", "center", "right", "justify"}

@(private)
read_block :: proc(r: ^Reader, tok: int, out: ^rich.Block_Entry) -> bool {
	if !req_object(r, tok) {
		return false
	}
	vals: [7]int
	find_fields(r, tok, BLOCK_KEYS[:], vals[:])
	atok, aok := string_token(r, vals[:], BLOCK_KEYS[:], 0)
	if !aok {
		return false
	}
	ai := tag_index(r, atok, ALIGN_TAGS[:])
	if ai < 0 {
		return schema_fail(r, "invalid alignment")
	}
	out.layout.align = rich.Block_Align(ai)
	line, lok := u64_field(r, vals[:], BLOCK_KEYS[:], 1, .Rich)
	if !lok {
		return false
	}
	out.line = uint(line)
	f: f32
	fok: bool
	if f, fok = f32_field(r, vals[:], BLOCK_KEYS[:], 2, .Rich); !fok {
		return false
	}
	out.layout.indent = f
	if f, fok = f32_field(r, vals[:], BLOCK_KEYS[:], 3, .Rich); !fok {
		return false
	}
	out.layout.space_before = f
	if f, fok = f32_field(r, vals[:], BLOCK_KEYS[:], 4, .Rich); !fok {
		return false
	}
	out.layout.space_after = f
	if !need(r, vals[5], BLOCK_KEYS[5]) {
		return false
	}
	level, lvok := read_u8(r, vals[5])
	if !lvok {
		return false
	}
	out.layout.heading_level = level
	bg, bgok := opt_color_field(r, vals[:], BLOCK_KEYS[:], 6)
	if !bgok {
		return false
	}
	out.layout.background = bg
	return true
}

@(private)
MEDIA_TAGS := [?]string{"image", "video", "canvas", "custom"}

// Reads and allocates one media value. All validation precedes allocation so
// only the last allocation can fail with earlier ones to release.
@(private)
read_media :: proc(r: ^Reader, tok: int) -> (m: rich.Media_Kind, ok: bool) {
	if !req_object(r, tok) {
		return nil, false
	}
	vals: [11]int
	find_fields(r, tok, MEDIA_KEYS[:], vals[:])
	ktok, kok := string_token(r, vals[:], MEDIA_KEYS[:], 0)
	if !kok {
		return nil, false
	}
	switch tag_index(r, ktok, MEDIA_TAGS[:]) {
	case 0:
		src_tok, sok := string_token(r, vals[:], MEDIA_KEYS[:], 1)
		if !sok {
			return nil, false
		}
		alt_tok, aok := string_token(r, vals[:], MEDIA_KEYS[:], 2)
		if !aok {
			return nil, false
		}
		src, s2ok := dup_string(r, src_tok)
		if !s2ok {
			return nil, false
		}
		alt, a2ok := dup_string(r, alt_tok)
		if !a2ok {
			free_string(src, r.alloc)
			return nil, false
		}
		return rich.Image{src = src, alt = alt}, true
	case 1:
		src_tok, sok := string_token(r, vals[:], MEDIA_KEYS[:], 1)
		if !sok {
			return nil, false
		}
		poster_tok := -1
		if !need(r, vals[3], MEDIA_KEYS[3]) {
			return nil, false
		}
		if !is_null(r, vals[3]) {
			if !req_string(r, vals[3]) {
				return nil, false
			}
			poster_tok = vals[3]
		}
		duration, dok := u64_field(r, vals[:], MEDIA_KEYS[:], 4, .Rich)
		if !dok {
			return nil, false
		}
		playing, pok := bool_field(r, vals[:], MEDIA_KEYS[:], 5)
		if !pok {
			return nil, false
		}
		position, qok := u64_field(r, vals[:], MEDIA_KEYS[:], 6, .Rich)
		if !qok {
			return nil, false
		}
		src, s2ok := dup_string(r, src_tok)
		if !s2ok {
			return nil, false
		}
		video := rich.Video {
			src         = src,
			duration_ms = duration,
			playing     = playing,
			position_ms = position,
		}
		if poster_tok >= 0 {
			poster, p2ok := dup_string(r, poster_tok)
			if !p2ok {
				free_string(src, r.alloc)
				return nil, false
			}
			video.poster = rich.Opt(string){present = true, value = poster}
		}
		return video, true
	case 2:
		id, iok := u64_field(r, vals[:], MEDIA_KEYS[:], 7, .Rich)
		if !iok {
			return nil, false
		}
		title_tok, tok2 := string_token(r, vals[:], MEDIA_KEYS[:], 8)
		if !tok2 {
			return nil, false
		}
		title, t2ok := dup_string(r, title_tok)
		if !t2ok {
			return nil, false
		}
		return rich.Canvas{canvas_id = id, title = title}, true
	case 3:
		kind_tok, k2ok := string_token(r, vals[:], MEDIA_KEYS[:], 9)
		if !k2ok {
			return nil, false
		}
		payload_tok, p3ok := string_token(r, vals[:], MEDIA_KEYS[:], 10)
		if !p3ok {
			return nil, false
		}
		kind, k3ok := dup_string(r, kind_tok)
		if !k3ok {
			return nil, false
		}
		payload, p4ok := dup_string(r, payload_tok)
		if !p4ok {
			free_string(kind, r.alloc)
			return nil, false
		}
		return rich.Custom{kind = kind, payload = payload}, true
	}
	return nil, schema_fail(r, "invalid media kind")
}

@(private)
DISPLAY_TAGS := [?]string{"inline", "block"}

@(private)
read_element :: proc(r: ^Reader, tok: int, out: ^rich.Rich_Element) -> bool {
	if !req_object(r, tok) {
		return false
	}
	vals: [5]int
	find_fields(r, tok, ELEM_KEYS[:], vals[:])
	if !need(r, vals[0], ELEM_KEYS[0]) {
		return false
	}
	media, mok := read_media(r, vals[0])
	if !mok {
		return false
	}
	out.media = media // owned by the slot from here on
	dtok, dok := string_token(r, vals[:], ELEM_KEYS[:], 1)
	if !dok {
		return false
	}
	di := tag_index(r, dtok, DISPLAY_TAGS[:])
	if di < 0 {
		return schema_fail(r, "invalid display")
	}
	out.display = rich.Element_Display(di)
	if !need(r, vals[2], ELEM_KEYS[2]) {
		return false
	}
	id, iok := u64_field(r, vals[:], ELEM_KEYS[:], 3, .Rich)
	if !iok {
		return false
	}
	out.id = id
	anchor, aok := u64_field(r, vals[:], ELEM_KEYS[:], 4, .Rich)
	if !aok {
		return false
	}
	out.pos = uint(anchor)
	mt := vals[2]
	if !req_object(r, mt) {
		return false
	}
	mv: [3]int
	find_fields(r, mt, METRICS_KEYS[:], mv[:])
	f: f32
	fok: bool
	if f, fok = f32_field(r, mv[:], METRICS_KEYS[:], 0, .Rich); !fok {
		return false
	}
	out.metrics.width = f
	if f, fok = f32_field(r, mv[:], METRICS_KEYS[:], 1, .Rich); !fok {
		return false
	}
	out.metrics.height = f
	if f, fok = f32_field(r, mv[:], METRICS_KEYS[:], 2, .Rich); !fok {
		return false
	}
	out.metrics.ascent = f
	return true
}

@(private)
Id_Index :: struct {
	id:  u64,
	idx: int,
}

// The earliest identity failure among completed elements in sequence order:
// a repeat of an earlier ID, else an ID of u64 max (no successor).
@(private)
identity_error :: proc(r: ^Reader, els: []rich.Rich_Element) -> (err: Persist_Error, found: bool) {
	n := len(els)
	first_max := n
	for i in 0 ..< n {
		if els[i].id == max(u64) {
			first_max = i
			break
		}
	}
	first_dup := n
	if n >= 2 {
		pairs, perr := make_slice(Id_Index, n, r.alloc)
		if perr != .None {
			return fail_code(perr, 0), true
		}
		defer delete(pairs, r.alloc)
		for i in 0 ..< n {
			pairs[i] = Id_Index{els[i].id, i}
		}
		slice.sort_by(pairs, proc(x, y: Id_Index) -> bool {
			return x.id < y.id || (x.id == y.id && x.idx < y.idx)
		})
		for i in 1 ..< n {
			if pairs[i].id == pairs[i - 1].id && pairs[i].idx < first_dup {
				first_dup = pairs[i].idx
			}
		}
	}
	if first_dup < first_max {
		return Persist_Error{code = .Schema, message = "duplicate element id"}, true
	}
	if first_max < n {
		return Persist_Error{code = .Schema, message = "element id space exhausted"}, true
	}
	return {}, false
}

@(private)
read_spans :: proc(r: ^Reader, arr: int, tmp: ^Doc_Store) -> bool {
	n := r.tokens[arr].count
	rows, e := make_slice(rich.Rich_Span, n, r.alloc)
	if e != .None {
		return code_fail(r, e)
	}
	tmp.spans = rows
	child := arr + 1
	for i in 0 ..< n {
		if !read_span(r, child, &rows[i]) {
			return false
		}
		child = r.tokens[child].sub_end
	}
	return true
}

@(private)
Line_Index :: struct {
	line: uint,
	idx:  int,
}

// Reads and validates every block, then keeps the last row per line in
// ascending line order.
@(private)
read_blocks :: proc(r: ^Reader, arr: int, tmp: ^Doc_Store) -> bool {
	n := r.tokens[arr].count
	raw, e := make_slice(rich.Block_Entry, n, r.alloc)
	if e != .None {
		return code_fail(r, e)
	}
	defer if len(raw) > 0 {
		delete(raw, r.alloc)
	}
	child := arr + 1
	for i in 0 ..< n {
		if !read_block(r, child, &raw[i]) {
			return false
		}
		child = r.tokens[child].sub_end
	}
	if n == 0 {
		return true
	}
	keys, ke := make_slice(Line_Index, n, r.alloc)
	if ke != .None {
		return code_fail(r, ke)
	}
	defer delete(keys, r.alloc)
	for i in 0 ..< n {
		keys[i] = Line_Index{raw[i].line, i}
	}
	slice.sort_by(keys, proc(x, y: Line_Index) -> bool {
		return x.line < y.line || (x.line == y.line && x.idx < y.idx)
	})
	kept := 0
	for i in 0 ..< n {
		if i + 1 == n || keys[i + 1].line != keys[i].line {
			kept += 1
		}
	}
	out, oe := make_slice(rich.Block_Entry, kept, r.alloc)
	if oe != .None {
		return code_fail(r, oe)
	}
	w := 0
	for i in 0 ..< n {
		if i + 1 == n || keys[i + 1].line != keys[i].line {
			out[w] = raw[keys[i].idx]
			w += 1
		}
	}
	tmp.blocks = out
	return true
}

@(private)
read_elements :: proc(r: ^Reader, arr: int, tmp: ^Doc_Store) -> bool {
	n := r.tokens[arr].count
	els, e := make_slice(rich.Rich_Element, n, r.alloc)
	if e != .None {
		return code_fail(r, e)
	}
	tmp.elements = els
	child := arr + 1
	for i in 0 ..< n {
		if !read_element(r, child, &els[i]) {
			// An identity failure among the completed prefix happens first.
			if ie, found := identity_error(r, els[:i]); found {
				r.err = ie
			}
			return false
		}
		child = r.tokens[child].sub_end
	}
	if ie, found := identity_error(r, els); found {
		r.err = ie
		return false
	}
	return true
}

// ---------------------------------------------------------------------------
// Canvas records. Shape payloads here are scratch: canvas_restore deep-copies.

@(private)
free_scratch_shapes :: proc(items: []drawing.Shape, a: runtime.Allocator) {
	for it in items {
		#partial switch k in it.kind {
		case drawing.Freehand:
			if len(k.points) > 0 {
				delete(k.points, a)
			}
		case drawing.Text:
			free_string(k.label, a)
		}
	}
	if len(items) > 0 {
		delete(items, a)
	}
}

@(private)
read_point :: proc(r: ^Reader, tok: int, out: ^drawing.Pt) -> bool {
	if !req_object(r, tok) {
		return false
	}
	vals: [2]int
	find_fields(r, tok, POINT_KEYS[:], vals[:])
	x, xok := f32_field(r, vals[:], POINT_KEYS[:], 0, .Canvas)
	if !xok {
		return false
	}
	y, yok := f32_field(r, vals[:], POINT_KEYS[:], 1, .Canvas)
	if !yok {
		return false
	}
	out^ = drawing.Pt{x, y}
	return true
}

@(private)
read_point_field :: proc(r: ^Reader, vals: []int, keys: []Key, i: int) -> (p: drawing.Pt, ok: bool) {
	if !need(r, vals[i], keys[i]) {
		return {}, false
	}
	if !read_point(r, vals[i], &p) {
		return {}, false
	}
	return p, true
}

@(private)
GEOM_TAGS := [?]string{"freehand", "rect", "ellipse", "line", "arrow", "text"}

@(private)
read_geometry :: proc(r: ^Reader, tok: int, out: ^drawing.Shape) -> bool {
	if !req_object(r, tok) {
		return false
	}
	vals: [8]int
	find_fields(r, tok, GEOM_KEYS[:], vals[:])
	ktok, kok := string_token(r, vals[:], GEOM_KEYS[:], 0)
	if !kok {
		return false
	}
	tag := tag_index(r, ktok, GEOM_TAGS[:])
	switch tag {
	case 0:
		if !need(r, vals[1], GEOM_KEYS[1]) {
			return false
		}
		if !req_array(r, vals[1]) {
			return false
		}
		n := r.tokens[vals[1]].count
		pts, e := make_slice(drawing.Pt, n, r.alloc)
		if e != .None {
			return code_fail(r, e)
		}
		out.kind = drawing.Freehand {
			points = pts,
		}
		child := vals[1] + 1
		for i in 0 ..< n {
			if !read_point(r, child, &pts[i]) {
				return false
			}
			child = r.tokens[child].sub_end
		}
		return true
	case 1, 2, 3, 4:
		a, aok := read_point_field(r, vals[:], GEOM_KEYS[:], 2)
		if !aok {
			return false
		}
		b, bok := read_point_field(r, vals[:], GEOM_KEYS[:], 3)
		if !bok {
			return false
		}
		switch tag {
		case 1:
			out.kind = drawing.Rect{a, b}
		case 2:
			out.kind = drawing.Ellipse{a, b}
		case 3:
			out.kind = drawing.Line{a, b}
		case:
			out.kind = drawing.Arrow{a, b}
		}
		return true
	case 5:
		origin, ook := read_point_field(r, vals[:], GEOM_KEYS[:], 4)
		if !ook {
			return false
		}
		w, wok := f32_field(r, vals[:], GEOM_KEYS[:], 5, .Canvas)
		if !wok {
			return false
		}
		h, hok := f32_field(r, vals[:], GEOM_KEYS[:], 6, .Canvas)
		if !hok {
			return false
		}
		ltok, lok := string_token(r, vals[:], GEOM_KEYS[:], 7)
		if !lok {
			return false
		}
		label, l2ok := dup_string(r, ltok)
		if !l2ok {
			return false
		}
		out.kind = drawing.Text {
			origin = origin,
			w      = w,
			h      = h,
			label  = label,
		}
		return true
	}
	return schema_fail(r, "unknown shape kind")
}

@(private)
read_shape :: proc(r: ^Reader, tok: int, out: ^drawing.Shape) -> bool {
	if !req_object(r, tok) {
		return false
	}
	vals: [5]int
	find_fields(r, tok, SHAPE_KEYS[:], vals[:])
	if !need(r, vals[0], SHAPE_KEYS[0]) {
		return false
	}
	if !read_geometry(r, vals[0], out) {
		return false
	}
	id, iok := u64_field(r, vals[:], SHAPE_KEYS[:], 1, .Canvas)
	if !iok {
		return false
	}
	out.id = id
	if !need(r, vals[2], SHAPE_KEYS[2]) {
		return false
	}
	stroke, sok := read_color(r, vals[2], .Canvas)
	if !sok {
		return false
	}
	out.stroke = stroke
	if !need(r, vals[3], SHAPE_KEYS[3]) {
		return false
	}
	if !is_null(r, vals[3]) {
		fill, fok := read_color(r, vals[3], .Canvas)
		if !fok {
			return false
		}
		out.fill = drawing.Opt(drawing.Rgba){present = true, value = fill}
	}
	width, wok := f32_field(r, vals[:], SHAPE_KEYS[:], 4, .Canvas)
	if !wok {
		return false
	}
	out.stroke_width = width
	return true
}

@(private)
read_canvas :: proc(r: ^Reader, tok: int, out: ^drawing.Canvas_Doc) -> bool {
	if !req_object(r, tok) {
		return false
	}
	vals: [4]int
	find_fields(r, tok, CANVAS_KEYS[:], vals[:])
	if !need(r, vals[0], CANVAS_KEYS[0]) {
		return false
	}
	cam_tok := vals[0]
	if !req_object(r, cam_tok) {
		return false
	}
	cv: [3]int
	find_fields(r, cam_tok, CAMERA_KEYS[:], cv[:])
	camera: drawing.Canvas_Camera
	pan_x, pxok := f32_field(r, cv[:], CAMERA_KEYS[:], 0, .Canvas)
	if !pxok {
		return false
	}
	pan_y, pyok := f32_field(r, cv[:], CAMERA_KEYS[:], 1, .Canvas)
	if !pyok {
		return false
	}
	zoom, zok := f32_field(r, cv[:], CAMERA_KEYS[:], 2, .Canvas)
	if !zok {
		return false
	}
	camera = drawing.Canvas_Camera{pan_x, pan_y, zoom}

	if !need(r, vals[1], CANVAS_KEYS[1]) {
		return false
	}
	if !req_array(r, vals[1]) {
		return false
	}
	n := r.tokens[vals[1]].count
	items, ie := make_slice(drawing.Shape, n, r.alloc)
	if ie != .None {
		return code_fail(r, ie)
	}
	defer free_scratch_shapes(items, r.alloc)
	child := vals[1] + 1
	for i in 0 ..< n {
		if !read_shape(r, child, &items[i]) {
			return false
		}
		child = r.tokens[child].sub_end
	}
	canvas_id, cok := u64_field(r, vals[:], CANVAS_KEYS[:], 2, .Canvas)
	if !cok {
		return false
	}
	title_tok, ttok := string_token(r, vals[:], CANVAS_KEYS[:], 3)
	if !ttok {
		return false
	}
	title, tok2 := dup_string(r, title_tok)
	if !tok2 {
		return false
	}
	defer free_string(title, r.alloc)

	cerr, dup_id := drawing.canvas_restore(out, canvas_id, title, camera, items, r.alloc)
	switch cerr {
	case .None:
		return true
	case .Duplicate_Id:
		r.err = Persist_Error {
			code         = .Schema,
			message      = DUPLICATE_PREFIX,
			duplicate_id = dup_id,
		}
	case .Id_Exhausted:
		r.err = Persist_Error {
			code    = .Schema,
			message = EXHAUSTED_MESSAGE,
		}
	case .Invalid_Utf8, .Invalid_Data:
		r.err = fail_code(.Invalid_Data, 0)
	case .Overflow:
		r.err = fail_code(.Overflow, 0)
	case .Out_Of_Memory:
		r.err = fail_code(.Out_Of_Memory, 0)
	}
	return false
}

@(private)
read_canvases :: proc(r: ^Reader, arr: int, tmp: ^Doc_Store) -> bool {
	n := r.tokens[arr].count
	docs, e := make_slice(drawing.Canvas_Doc, n, r.alloc)
	if e != .None {
		return code_fail(r, e)
	}
	tmp.canvases = docs
	child := arr + 1
	for i in 0 ..< n {
		if !read_canvas(r, child, &docs[i]) {
			return false
		}
		child = r.tokens[child].sub_end
	}
	return true
}

// ---------------------------------------------------------------------------
// Root

@(private)
read_root :: proc(r: ^Reader, tmp: ^Doc_Store) -> bool {
	root := 0
	if !req_object(r, root) {
		return false
	}
	vals: [8]int
	find_fields(r, root, ROOT_KEYS[:], vals[:])

	ftok, fok := string_token(r, vals[:], ROOT_KEYS[:], R_FORMAT)
	if !fok {
		return false
	}
	if !string_equals(r, ftok, FORMAT_TAG) {
		return schema_fail(r, "unsupported format")
	}
	if !need(r, vals[R_SPANS], ROOT_KEYS[R_SPANS]) || !req_array(r, vals[R_SPANS]) {
		return false
	}
	if !read_spans(r, vals[R_SPANS], tmp) {
		return false
	}
	if !need(r, vals[R_BLOCKS], ROOT_KEYS[R_BLOCKS]) || !req_array(r, vals[R_BLOCKS]) {
		return false
	}
	if !read_blocks(r, vals[R_BLOCKS], tmp) {
		return false
	}
	if !need(r, vals[R_ELEMENTS], ROOT_KEYS[R_ELEMENTS]) || !req_array(r, vals[R_ELEMENTS]) {
		return false
	}
	if !read_elements(r, vals[R_ELEMENTS], tmp) {
		return false
	}

	dtok, dok := string_token(r, vals[:], ROOT_KEYS[:], R_DOC_FORMAT)
	if !dok {
		return false
	}
	doc_format, d2ok := dup_string(r, dtok)
	if !d2ok {
		return false
	}
	tmp.doc_format = doc_format

	if !need(r, vals[R_LANGUAGE], ROOT_KEYS[R_LANGUAGE]) {
		return false
	}
	if !is_null(r, vals[R_LANGUAGE]) {
		if !req_string(r, vals[R_LANGUAGE]) {
			return false
		}
		language, lok := dup_string(r, vals[R_LANGUAGE])
		if !lok {
			return false
		}
		tmp.language = rich.Opt(string){present = true, value = language}
	}

	ttok, tok2 := string_token(r, vals[:], ROOT_KEYS[:], R_TEXT)
	if !tok2 {
		return false
	}
	text, t2ok := dup_string(r, ttok)
	if !t2ok {
		return false
	}
	tmp.text = text

	if !need(r, vals[R_CANVASES], ROOT_KEYS[R_CANVASES]) || !req_array(r, vals[R_CANVASES]) {
		return false
	}
	return read_canvases(r, vals[R_CANVASES], tmp)
}

// decode parses input as an emaki-doc-v1 envelope. Input is borrowed for the
// call only (it may even point into dst's own text). On .None dst is replaced
// and the previous contents are released with their own allocator; on any
// other code dst and everything it owns are unchanged.
decode :: proc(dst: ^Doc_Envelope, input: string, allocator := context.allocator) -> Persist_Error {
	if len(input) > MAX_INPUT {
		return fail_code(.Limit_Exceeded, 0)
	}
	if off := first_invalid_utf8(input); off >= 0 {
		return fail_code(.Invalid_Utf8, off)
	}
	p := Parser {
		input = input,
	}
	toks, merr := make([dynamic]Token, 0, 64, allocator)
	if merr != nil {
		return fail_code(.Out_Of_Memory, 0)
	}
	p.tokens = toks
	defer delete(p.tokens)
	if !parse_document(&p) {
		return p.err
	}
	r := Reader {
		input  = input,
		tokens = p.tokens[:],
		alloc  = allocator,
	}
	tmp: Doc_Store
	if !read_root(&r, &tmp) {
		free_store(&tmp, allocator)
		return r.err
	}
	old := dst^
	dst^ = Doc_Envelope {
		store     = tmp,
		allocator = allocator,
		ready     = true,
	}
	destroy(&old)
	return {}
}
