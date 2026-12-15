#+test
package rich_codec

// Independent tests written after the first implementation pass. They reuse
// only the fixtures and the failing allocator of codec_test.odin and check the
// package against oracles that do not share its code: core:strconv for decimal
// parsing, allocation tracking for leaks, generated documents for round trips
// and byte mutation for robustness. Hand-derived expectations are explained.

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"
import drawing "../drawing"
import rich "../rich"

// ---------------------------------------------------------------------------
// Deterministic generator

ind_next :: proc(s: ^u64) -> u64 {
	x := s^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	s^ = x
	return x
}

ind_finite_f32 :: proc(s: ^u64) -> f32 {
	for {
		bits := u32(ind_next(s) >> 24)
		if is_finite_bits(bits) {
			return transmute(f32)bits
		}
	}
}

ind_bits :: proc(f: f32) -> u32 {
	return transmute(u32)f
}

IND_STRINGS := [?]string {
	"",
	"a",
	"\xe6\xbc\xa2\xf0\x9f\x98\x80",
	"q\"b\\s/",
	"\x00\x1f\x7f",
	"\xe2\x80\xa8\xef\xbf\xbc",
	"line\nbreak\ttab",
}

ind_pick :: proc(s: ^u64) -> string {
	return IND_STRINGS[ind_next(s) % len(IND_STRINGS)]
}

ind_opt_bool :: proc(s: ^u64) -> rich.Opt(bool) {
	r := ind_next(s) % 3
	if r == 0 {
		return {}
	}
	return rich.Opt(bool){present = true, value = r == 1}
}

ind_color :: proc(s: ^u64) -> rich.Rgba {
	return rich.Rgba{ind_finite_f32(s), ind_finite_f32(s), ind_finite_f32(s), ind_finite_f32(s)}
}

ind_span :: proc(s: ^u64) -> rich.Rich_Span {
	sp: rich.Rich_Span
	sp.from = uint(ind_next(s) % 50)
	sp.to = uint(ind_next(s) % 50)
	sp.inclusive = ind_next(s) % 2 == 0
	sp.bold = ind_opt_bool(s)
	sp.italic = ind_opt_bool(s)
	sp.underline = ind_opt_bool(s)
	sp.strike = ind_opt_bool(s)
	if ind_next(s) % 2 == 0 {
		sp.font_size = rich.Opt(f32){true, ind_finite_f32(s)}
	}
	if ind_next(s) % 2 == 0 {
		sp.color = rich.Opt(rich.Rgba){true, ind_color(s)}
	}
	if ind_next(s) % 2 == 0 {
		sp.highlight = rich.Opt(rich.Rgba){true, ind_color(s)}
	}
	return sp
}

ind_block :: proc(s: ^u64, line: uint) -> rich.Block_Entry {
	b: rich.Block_Entry
	b.line = line
	b.layout.align = rich.Block_Align(ind_next(s) % 4)
	b.layout.indent = ind_finite_f32(s)
	b.layout.space_before = ind_finite_f32(s)
	b.layout.space_after = ind_finite_f32(s)
	b.layout.heading_level = u8(ind_next(s) % 256)
	if ind_next(s) % 2 == 0 {
		b.layout.background = rich.Opt(rich.Rgba){true, ind_color(s)}
	}
	return b
}

ind_element :: proc(s: ^u64, index: int) -> rich.Rich_Element {
	el: rich.Rich_Element
	el.id = u64(index) * 1000 + ind_next(s) % 1000 + 1
	el.pos = uint(ind_next(s) % 100)
	el.display = rich.Element_Display(ind_next(s) % 2)
	el.metrics = rich.Element_Metrics{ind_finite_f32(s), ind_finite_f32(s), ind_finite_f32(s)}
	switch ind_next(s) % 4 {
	case 0:
		el.media = rich.Image {
			src = ind_pick(s),
			alt = ind_pick(s),
		}
	case 1:
		video := rich.Video {
			src         = ind_pick(s),
			duration_ms = ind_next(s),
			playing     = ind_next(s) % 2 == 0,
			position_ms = ind_next(s),
		}
		if ind_next(s) % 2 == 0 {
			video.poster = rich.Opt(string){true, ind_pick(s)}
		}
		el.media = video
	case 2:
		el.media = rich.Canvas {
			canvas_id = ind_next(s),
			title     = ind_pick(s),
		}
	case:
		el.media = rich.Custom {
			kind    = ind_pick(s),
			payload = ind_pick(s),
		}
	}
	return el
}

ind_make_canvas :: proc(t: ^testing.T, c: ^drawing.Canvas_Doc, s: ^u64) {
	pts: [4][3]drawing.Pt
	shapes: [4]drawing.Shape
	count := int(ind_next(s) % 5)
	for k in 0 ..< count {
		shape := drawing.Shape {
			id           = u64(k) * 10 + ind_next(s) % 10,
			stroke       = ind_color(s),
			stroke_width = ind_finite_f32(s),
		}
		if ind_next(s) % 2 == 0 {
			shape.fill = drawing.Opt(drawing.Rgba){true, ind_color(s)}
		}
		pa := drawing.Pt{ind_finite_f32(s), ind_finite_f32(s)}
		pb := drawing.Pt{ind_finite_f32(s), ind_finite_f32(s)}
		switch ind_next(s) % 6 {
		case 0:
			npts := int(ind_next(s) % 4)
			for j in 0 ..< npts {
				pts[k][j] = drawing.Pt{ind_finite_f32(s), ind_finite_f32(s)}
			}
			shape.kind = drawing.Freehand {
				points = pts[k][:npts],
			}
		case 1:
			shape.kind = drawing.Rect{pa, pb}
		case 2:
			shape.kind = drawing.Ellipse{pa, pb}
		case 3:
			shape.kind = drawing.Line{pa, pb}
		case 4:
			shape.kind = drawing.Arrow{pa, pb}
		case:
			shape.kind = drawing.Text {
				origin = pa,
				w      = ind_finite_f32(s),
				h      = ind_finite_f32(s),
				label  = ind_pick(s),
			}
		}
		shapes[k] = shape
	}
	cam := drawing.Canvas_Camera{ind_finite_f32(s), ind_finite_f32(s), ind_finite_f32(s)}
	cerr, _ := drawing.canvas_restore(c, ind_next(s), ind_pick(s), cam, shapes[:count])
	testing.expect_value(t, cerr, drawing.Error.None)
}

// ---------------------------------------------------------------------------
// Structural comparison of two views, floats by bit pattern

ind_same_opt_bool :: proc(t: ^testing.T, a, b: rich.Opt(bool)) {
	testing.expect_value(t, a.present, b.present)
	if a.present && b.present {
		testing.expect_value(t, a.value, b.value)
	}
}

ind_same_opt_f32 :: proc(t: ^testing.T, a, b: rich.Opt(f32)) {
	testing.expect_value(t, a.present, b.present)
	if a.present && b.present {
		testing.expect_value(t, ind_bits(a.value), ind_bits(b.value))
	}
}

ind_same_opt_color :: proc(t: ^testing.T, a, b: rich.Opt(rich.Rgba)) {
	testing.expect_value(t, a.present, b.present)
	if a.present && b.present {
		for lane in 0 ..< 4 {
			testing.expect_value(t, ind_bits(a.value[lane]), ind_bits(b.value[lane]))
		}
	}
}

ind_same_element :: proc(t: ^testing.T, a, b: rich.Rich_Element) {
	testing.expect_value(t, a.id, b.id)
	testing.expect_value(t, a.pos, b.pos)
	testing.expect_value(t, a.display, b.display)
	testing.expect_value(t, ind_bits(a.metrics.width), ind_bits(b.metrics.width))
	testing.expect_value(t, ind_bits(a.metrics.height), ind_bits(b.metrics.height))
	testing.expect_value(t, ind_bits(a.metrics.ascent), ind_bits(b.metrics.ascent))
	switch av in a.media {
	case rich.Image:
		bv, bok := b.media.(rich.Image)
		testing.expect(t, bok, "image expected")
		testing.expect_value(t, av.src, bv.src)
		testing.expect_value(t, av.alt, bv.alt)
	case rich.Video:
		bv, bok := b.media.(rich.Video)
		testing.expect(t, bok, "video expected")
		testing.expect_value(t, av.src, bv.src)
		testing.expect_value(t, av.poster.present, bv.poster.present)
		if av.poster.present && bv.poster.present {
			testing.expect_value(t, av.poster.value, bv.poster.value)
		}
		testing.expect_value(t, av.duration_ms, bv.duration_ms)
		testing.expect_value(t, av.playing, bv.playing)
		testing.expect_value(t, av.position_ms, bv.position_ms)
	case rich.Canvas:
		bv, bok := b.media.(rich.Canvas)
		testing.expect(t, bok, "canvas expected")
		testing.expect_value(t, av.canvas_id, bv.canvas_id)
		testing.expect_value(t, av.title, bv.title)
	case rich.Custom:
		bv, bok := b.media.(rich.Custom)
		testing.expect(t, bok, "custom expected")
		testing.expect_value(t, av.kind, bv.kind)
		testing.expect_value(t, av.payload, bv.payload)
	case nil:
		testing.expect(t, false, "nil media in a decoded or generated view")
	}
}

ind_push :: proc(lanes: ^[16]u32, n: ^int, f: f32) {
	if n^ < len(lanes^) {
		lanes[n^] = transmute(u32)f
		n^ += 1
	}
}

// Flattens a shape's geometry into a tag, float lanes and the text label.
ind_lanes :: proc(k: drawing.Shape_Kind) -> (tag: int, lanes: [16]u32, n: int, label: string) {
	switch v in k {
	case nil:
		tag = -1
	case drawing.Freehand:
		tag = 0
		for p in v.points {
			ind_push(&lanes, &n, p.x)
			ind_push(&lanes, &n, p.y)
		}
	case drawing.Rect:
		tag = 1
		ind_push(&lanes, &n, v.a.x)
		ind_push(&lanes, &n, v.a.y)
		ind_push(&lanes, &n, v.b.x)
		ind_push(&lanes, &n, v.b.y)
	case drawing.Ellipse:
		tag = 2
		ind_push(&lanes, &n, v.a.x)
		ind_push(&lanes, &n, v.a.y)
		ind_push(&lanes, &n, v.b.x)
		ind_push(&lanes, &n, v.b.y)
	case drawing.Line:
		tag = 3
		ind_push(&lanes, &n, v.a.x)
		ind_push(&lanes, &n, v.a.y)
		ind_push(&lanes, &n, v.b.x)
		ind_push(&lanes, &n, v.b.y)
	case drawing.Arrow:
		tag = 4
		ind_push(&lanes, &n, v.a.x)
		ind_push(&lanes, &n, v.a.y)
		ind_push(&lanes, &n, v.b.x)
		ind_push(&lanes, &n, v.b.y)
	case drawing.Text:
		tag = 5
		ind_push(&lanes, &n, v.origin.x)
		ind_push(&lanes, &n, v.origin.y)
		ind_push(&lanes, &n, v.w)
		ind_push(&lanes, &n, v.h)
		label = v.label
	}
	return
}

ind_same_canvas :: proc(t: ^testing.T, a, b: ^drawing.Canvas_Doc) {
	testing.expect_value(t, a.id, b.id)
	testing.expect_value(t, a.title, b.title)
	testing.expect_value(t, ind_bits(a.camera.pan_x), ind_bits(b.camera.pan_x))
	testing.expect_value(t, ind_bits(a.camera.pan_y), ind_bits(b.camera.pan_y))
	testing.expect_value(t, ind_bits(a.camera.zoom), ind_bits(b.camera.zoom))
	testing.expect_value(t, drawing.next_shape_id(a), drawing.next_shape_id(b))
	sa := drawing.shapes(a)
	sb := drawing.shapes(b)
	testing.expect_value(t, len(sa), len(sb))
	if len(sa) != len(sb) {
		return
	}
	for i in 0 ..< len(sa) {
		testing.expect_value(t, sa[i].id, sb[i].id)
		for lane in 0 ..< 4 {
			testing.expect_value(t, ind_bits(sa[i].stroke[lane]), ind_bits(sb[i].stroke[lane]))
		}
		testing.expect_value(t, sa[i].fill.present, sb[i].fill.present)
		if sa[i].fill.present && sb[i].fill.present {
			for lane in 0 ..< 4 {
				testing.expect_value(t, ind_bits(sa[i].fill.value[lane]), ind_bits(sb[i].fill.value[lane]))
			}
		}
		testing.expect_value(t, ind_bits(sa[i].stroke_width), ind_bits(sb[i].stroke_width))
		tag_a, lanes_a, n_a, label_a := ind_lanes(sa[i].kind)
		tag_b, lanes_b, n_b, label_b := ind_lanes(sb[i].kind)
		testing.expect_value(t, tag_a, tag_b)
		testing.expect_value(t, n_a, n_b)
		testing.expect_value(t, label_a, label_b)
		if n_a == n_b {
			for j in 0 ..< n_a {
				testing.expect_value(t, lanes_a[j], lanes_b[j])
			}
		}
	}
}

ind_same_view :: proc(t: ^testing.T, a, b: Doc_View) {
	testing.expect_value(t, a.doc_format, b.doc_format)
	testing.expect_value(t, a.text, b.text)
	testing.expect_value(t, a.language.present, b.language.present)
	if a.language.present && b.language.present {
		testing.expect_value(t, a.language.value, b.language.value)
	}
	if len(a.spans) != len(b.spans) || len(a.blocks) != len(b.blocks) || len(a.elements) != len(b.elements) || len(a.canvases) != len(b.canvases) {
		testing.expect(t, false, "view row counts differ")
		return
	}
	for i in 0 ..< len(a.spans) {
		sa := a.spans[i]
		sb := b.spans[i]
		testing.expect_value(t, sa.from, sb.from)
		testing.expect_value(t, sa.to, sb.to)
		testing.expect_value(t, sa.inclusive, sb.inclusive)
		ind_same_opt_bool(t, sa.bold, sb.bold)
		ind_same_opt_bool(t, sa.italic, sb.italic)
		ind_same_opt_bool(t, sa.underline, sb.underline)
		ind_same_opt_bool(t, sa.strike, sb.strike)
		ind_same_opt_f32(t, sa.font_size, sb.font_size)
		ind_same_opt_color(t, sa.color, sb.color)
		ind_same_opt_color(t, sa.highlight, sb.highlight)
	}
	for i in 0 ..< len(a.blocks) {
		ba := a.blocks[i]
		bb := b.blocks[i]
		testing.expect_value(t, ba.line, bb.line)
		testing.expect_value(t, ba.layout.align, bb.layout.align)
		testing.expect_value(t, ind_bits(ba.layout.indent), ind_bits(bb.layout.indent))
		testing.expect_value(t, ind_bits(ba.layout.space_before), ind_bits(bb.layout.space_before))
		testing.expect_value(t, ind_bits(ba.layout.space_after), ind_bits(bb.layout.space_after))
		testing.expect_value(t, ba.layout.heading_level, bb.layout.heading_level)
		ind_same_opt_color(t, ba.layout.background, bb.layout.background)
	}
	for i in 0 ..< len(a.elements) {
		ind_same_element(t, a.elements[i], b.elements[i])
	}
	for i in 0 ..< len(a.canvases) {
		ind_same_canvas(t, &a.canvases[i], &b.canvases[i])
	}
}

// ---------------------------------------------------------------------------
// Numeric differential tests against core:strconv

// Nine significant digits and a decimal exponent keep every value finite and
// away from f64 double rounding, so f32(parse_f64(text)) is a valid oracle.
@(test)
ind_parse_agrees_with_core_strconv :: proc(t: ^testing.T) {
	state: u64 = 0x9E3779B97F4A7C15
	for i in 0 ..< 20000 {
		mant := ind_next(&state) % 999_999_999 + 1
		exp10 := int(ind_next(&state) % 74) - 45 // -45 ..= 28
		sign := "-" if i % 2 == 1 else ""
		text := fmt.tprintf("%s%de%d", sign, mant, exp10)
		bits, st, ok := parse_f32_bits(text)
		wide, wok := strconv.parse_f64(text)
		if !ok || !wok || st != .Ok {
			testing.expectf(t, false, "%s: parse status %v %v %v", text, ok, wok, st)
			return
		}
		want := ind_bits(f32(wide))
		if bits != want {
			testing.expectf(t, false, "%s: got %08x want %08x", text, bits, want)
			return
		}
	}
}

@(test)
ind_print_round_trips_through_core_strconv :: proc(t: ^testing.T) {
	state: u64 = 0xD1B54A32D192ED03
	buf: [64]u8
	for _ in 0 ..< 20000 {
		bits := u32(ind_next(&state) >> 32)
		if !is_finite_bits(bits) || bits & 0x7FFF_FFFF == 0 {
			continue
		}
		n := format_f32_bits(buf[:], bits)
		text := string(buf[:n])
		wide, wok := strconv.parse_f64(text)
		if !wok || ind_bits(f32(wide)) != bits {
			testing.expectf(t, false, "%s does not read back as %08x", text, bits)
			return
		}
		// Plain decimal notation: no exponent, no trailing fractional zero.
		body := text[1:] if text[0] == '-' else text
		testing.expect(t, len(body) > 0 && body[0] >= '0' && body[0] <= '9', text)
		testing.expect(t, !strings.contains_rune(body, 'e'), text)
		if strings.contains_rune(body, '.') {
			last := body[len(body) - 1]
			testing.expect(t, last >= '1' && last <= '9', text)
		}
	}
}

// Spellings derived by hand from the shortest-interval rule. 33554432 is 2^25,
// a power of two whose lower neighbour is closer, so its interval is
// asymmetric: [33554431, 33554434] with 33554432 the nearest 8 digit decimal.
@(test)
ind_known_shortest_spellings :: proc(t: ^testing.T) {
	Case :: struct {
		lexeme: string,
		want:   string,
	}
	cases := [?]Case {
		{"123456789", "123456790"},
		{"0.5", "0.5"},
		{"100", "100"},
		{"-0.0", "-0"},
		{"0.1", "0.1"},
		{"0.000001", "0.000001"},
		{"0.0000001", "0.0000001"},
		{"1e-7", "0.0000001"},
		{"1.0e0", "1"},
		{"2.5e-3", "0.0025"},
		{"8388607.5", "8388607.5"},
		{"33554432", "33554432"},
		{"33554434", "33554432"},
		{"33554436", "33554436"},
		{"3.14159265358979", "3.1415927"},
		{"1e21", "1000000000000000000000"},
		{"340282346638528859811704183484516925440", "340282350000000000000000000000000000000"},
	}
	for c in cases {
		bits, st, ok := parse_f32_bits(c.lexeme)
		testing.expect(t, ok, c.lexeme)
		testing.expect_value(t, st, F32_Status.Ok)
		buf: [64]u8
		n := format_f32_bits(buf[:], bits)
		testing.expect_value(t, string(buf[:n]), c.want)
	}
}

// ---------------------------------------------------------------------------
// Generated documents

@(test)
ind_generated_documents_round_trip_bit_exactly :: proc(t: ^testing.T) {
	state: u64 = 0x2545F4914F6CDD1D
	for _ in 0 ..< 150 {
		spans: [3]rich.Rich_Span
		nspans := int(ind_next(&state) % 4)
		for i in 0 ..< nspans {
			spans[i] = ind_span(&state)
		}
		blocks: [3]rich.Block_Entry
		nblocks := int(ind_next(&state) % 4)
		line: uint = 0
		for i in 0 ..< nblocks {
			line += 1 + uint(ind_next(&state) % 5)
			blocks[i] = ind_block(&state, line)
		}
		elements: [3]rich.Rich_Element
		nelements := int(ind_next(&state) % 4)
		for i in 0 ..< nelements {
			elements[i] = ind_element(&state, i)
		}
		canvases: [2]drawing.Canvas_Doc
		ncanvases := int(ind_next(&state) % 3)
		for i in 0 ..< ncanvases {
			ind_make_canvas(t, &canvases[i], &state)
		}
		defer for i in 0 ..< ncanvases {
			drawing.canvas_destroy(&canvases[i])
		}
		language: rich.Opt(string)
		if ind_next(&state) % 2 == 0 {
			language = rich.Opt(string){true, ind_pick(&state)}
		}
		src := Doc_View {
			doc_format = ind_pick(&state),
			language   = language,
			text       = ind_pick(&state),
			spans      = spans[:nspans],
			blocks     = blocks[:nblocks],
			elements   = elements[:nelements],
			canvases   = canvases[:ncanvases],
		}

		first: Encoded
		defer encoded_destroy(&first)
		first_err := encode(&first, src)
		testing.expect_value(t, first_err.code, Error.None)
		if first_err.code != .None {
			return
		}
		back: Doc_Envelope
		defer destroy(&back)
		back_err := decode(&back, json(&first))
		testing.expect_value(t, back_err.code, Error.None)
		if back_err.code != .None {
			return
		}
		ind_same_view(t, src, view(&back))

		second: Encoded
		defer encoded_destroy(&second)
		testing.expect_value(t, encode(&second, view(&back)).code, Error.None)
		testing.expect_value(t, json(&second), json(&first))
	}
}

// ---------------------------------------------------------------------------
// Syntax and schema boundaries

@(test)
ind_syntax_boundaries_and_byte_offsets :: proc(t: ^testing.T) {
	Case :: struct {
		src:     string,
		offset:  int,
		message: string,
	}
	// The prefix {"unknown": is 11 bytes, so the value starts at offset 11.
	cases := [?]Case {
		{`{"unknown":+1}`, 11, "expected JSON value"},
		{`{"unknown":.5}`, 11, "expected JSON value"},
		{`{"unknown":NaN}`, 11, "expected JSON value"},
		{`{"unknown":Infinity}`, 11, "expected JSON value"},
		{`{"unknown":-Infinity}`, 12, "expected digit"},
		{`{"unknown":'a'}`, 11, "expected JSON value"},
		{`{"unknown":/**/1}`, 11, "expected JSON value"},
		{`{"unknown":True}`, 11, "expected JSON value"},
		{`{"unknown":nan}`, 11, "invalid literal"},
		{`{"unknown":truefalse}`, 15, "expected comma or closing brace"},
		{`{"unknown":1.5.5}`, 14, "expected comma or closing brace"},
		{`{"unknown":1e5e5}`, 14, "expected comma or closing brace"},
		{`{"unknown":-}`, 12, "expected digit"},
		{`{"unknown":00}`, 12, "leading zero"},
		{`{"unknown":-01}`, 13, "leading zero"},
		{`{"unknown":1.}`, 13, "expected fractional digit"},
		{`{"unknown":1e-}`, 14, "expected exponent digit"},
		{"\x0c" + MIN_DOC, 0, "expected JSON value"},
		{"\xc2\xa0" + MIN_DOC, 0, "expected JSON value"},
		// Offsets count bytes, not characters: \xc3\xa9 is two, the emoji four.
		{"[\"\xc3\xa9\" x]", 6, "expected comma or closing bracket"},
		{"[\"\xf0\x9f\x98\x80\" x]", 8, "expected comma or closing bracket"},
		{`"\ud83d\ud83d"`, 13, "invalid low surrogate"},
		{`"\ud83d\u0041"`, 13, "invalid low surrogate"},
		{`"\uD83D\uDE0"`, 12, "invalid Unicode escape"},
		{`"\u00zz"`, 5, "invalid Unicode escape"},
		{`"\u"`, 3, "invalid Unicode escape"},
	}
	for c in cases {
		expect_error(t, c.src, .Syntax, c.offset, c.message)
	}
}

@(test)
ind_every_truncated_prefix_is_rejected_within_bounds :: proc(t: ^testing.T) {
	sources := [?]string{CANON, ALL_DOC}
	for src in sources {
		for n in 0 ..< len(src) {
			doc: Doc_Envelope
			derr := decode(&doc, src[:n])
			if derr.code != .Syntax && derr.code != .Invalid_Utf8 {
				testing.expectf(t, false, "prefix %d decoded with code %v", n, derr.code)
				destroy(&doc)
				return
			}
			testing.expect(t, !doc.ready)
			testing.expect(t, derr.offset >= 0 && derr.offset <= n)
		}
	}
}

ESC_FORMAT_KEY :: "\"" + BS + "u0066ormat\""

@(test)
ind_escaped_spellings_select_keys_and_tags :: proc(t: ^testing.T) {
	// An escaped key spelling is the same key.
	expect_round_trip(t, rep(MIN_DOC, `"format"`, ESC_FORMAT_KEY), MIN_DOC)
	// Last occurrence wins whichever spelling it uses.
	expect_error(t, rep(MIN_DOC, `"format":"emaki-doc-v1"`, `"format":"emaki-doc-v1",` + ESC_FORMAT_KEY + `:"x"`), .Schema, 0, "unsupported format")
	expect_round_trip(t, rep(MIN_DOC, `"format":"emaki-doc-v1"`, ESC_FORMAT_KEY + `:"x","format":"emaki-doc-v1"`), MIN_DOC)
	// Near misses are different keys.
	expect_error(t, `{"formats":"emaki-doc-v1"}`, .Schema, 0, "missing format")
	expect_error(t, `{"Format":"emaki-doc-v1"}`, .Schema, 0, "missing format")
	expect_error(t, `{"format ":"emaki-doc-v1"}`, .Schema, 0, "missing format")
	// Escaped tag values compare after decoding.
	expect_round_trip(t, rep(MIN_DOC, `"emaki-doc-v1"`, `"emaki-doc-v` + BS + `u0031"`), MIN_DOC)
	escaped_image := rep(elem(1, 0), `"kind":"image"`, `"kind":"` + BS + `u0069mage"`)
	expect_round_trip(t, doc_with("", "", escaped_image, ""), doc_with("", "", elem(1, 0), ""))
	escaped_align := `{"align":"` + BS + `u006ceft","background":null,"headingLevel":0,"indent":0,"line":0,"spaceAfter":0,"spaceBefore":0}`
	canonical_align := `{"align":"left","background":null,"headingLevel":0,"indent":0,"line":0,"spaceAfter":0,"spaceBefore":0}`
	expect_round_trip(t, doc_with("", escaped_align, "", ""), doc_with("", canonical_align, "", ""))
}

@(test)
ind_surrogate_pairs_decode_to_the_exact_scalar :: proc(t: ^testing.T) {
	Case :: struct {
		escaped: string,
		utf8:    string,
	}
	cases := [?]Case {
		{BS + "ud800" + BS + "udc00", "\xf0\x90\x80\x80"}, // U+10000
		{BS + "ud83d" + BS + "ude00", "\xf0\x9f\x98\x80"}, // U+1F600
		{BS + "uD83D" + BS + "uDE00", "\xf0\x9f\x98\x80"}, // upper case hex
		{BS + "udbff" + BS + "udfff", "\xf4\x8f\xbf\xbf"}, // U+10FFFF
		{BS + "ud7ff", "\xed\x9f\xbf"}, // last scalar before the surrogates
		{BS + "ue000", "\xee\x80\x80"}, // first scalar after them
	}
	for c in cases {
		src := rep(MIN_DOC, `"docFormat":"rich"`, fmt.tprintf(`"docFormat":"%s"`, c.escaped))
		want := rep(MIN_DOC, `"docFormat":"rich"`, fmt.tprintf(`"docFormat":"%s"`, c.utf8))
		expect_round_trip(t, src, want)
		doc: Doc_Envelope
		testing.expect_value(t, decode(&doc, src).code, Error.None)
		testing.expect_value(t, view(&doc).doc_format, c.utf8)
		destroy(&doc)
	}
}

@(test)
ind_unsigned_conversion_failures_use_the_flavor_of_their_record :: proc(t: ^testing.T) {
	too_big := "18446744073709551616"
	// Canvas shapes report integers as `expected unsigned integer`.
	expect_schema(t, "", "", "", canvas_with(shape_id(too_big)), "expected unsigned integer")
	expect_schema(t, "", "", "", canvas_with(shape_id("-0")), "expected unsigned integer")
	expect_schema(t, "", "", "", canvas_with(shape_id("1e2")), "expected unsigned integer")
	// Rich records report conversion failures as `invalid number`.
	expect_schema(t, "", "", `{"media":{"kind":"canvas","canvasId":-1,"title":"t"}}`, "", "invalid number")
	expect_schema(t, "", "", `{"media":{"kind":"video","src":"s","poster":null,"durationMs":1.5}}`, "", "invalid number")
	expect_schema(t, "", "", `{"media":{"kind":"video","src":"s","poster":null,"durationMs":0,"playing":false,"positionMs":18446744073709551616}}`, "", "invalid number")
	expect_schema(t, "", "", rep(ELEM_OK, `"anchor":0`, `"anchor":18446744073709551616`), "", "invalid number")
}

@(test)
ind_whitespace_between_tokens_is_insignificant :: proc(t: ^testing.T) {
	spread :: proc(s: string) -> string {
		a, _ := strings.replace_all(s, ",", " \t\r\n, \n", context.temp_allocator)
		b, _ := strings.replace_all(a, ":", "\t:\r ", context.temp_allocator)
		c, _ := strings.replace_all(b, "{", "{ \n", context.temp_allocator)
		d, _ := strings.replace_all(c, "[", "[\t", context.temp_allocator)
		e, _ := strings.replace_all(d, "]", " ]", context.temp_allocator)
		f, _ := strings.replace_all(e, "}", "\r}", context.temp_allocator)
		return f
	}
	// None of the fixture strings contain a comma, colon or bracket.
	expect_round_trip(t, spread(CANON), CANON)
	expect_round_trip(t, spread(ALL_DOC), ALL_DOC)
	expect_round_trip(t, fmt.tprintf("\r\n\t %s \r\n\t", spread(MIN_DOC)), MIN_DOC)
}

// ---------------------------------------------------------------------------
// Bulk identity and line handling

@(test)
ind_many_block_rows_keep_the_last_row_per_line :: proc(t: ^testing.T) {
	rows: strings.Builder
	strings.builder_init(&rows)
	defer strings.builder_destroy(&rows)
	last: [5]int
	for i in 0 ..< 300 {
		line := (i * 7) % 5
		last[line] = i
		if i > 0 {
			strings.write_byte(&rows, ',')
		}
		_ = fmt.sbprintf(
			&rows,
			`{{"align":"left","background":null,"headingLevel":0,"indent":%d,"line":%d,"spaceAfter":0,"spaceBefore":0}}`,
			i,
			line,
		)
	}
	wanted: strings.Builder
	strings.builder_init(&wanted)
	defer strings.builder_destroy(&wanted)
	for line in 0 ..< 5 {
		if line > 0 {
			strings.write_byte(&wanted, ',')
		}
		_ = fmt.sbprintf(
			&wanted,
			`{{"align":"left","background":null,"headingLevel":0,"indent":%d,"line":%d,"spaceAfter":0,"spaceBefore":0}}`,
			last[line],
			line,
		)
	}
	expect_round_trip(t, doc_with("", strings.to_string(rows), "", ""), doc_with("", strings.to_string(wanted), "", ""))
}

@(test)
ind_many_elements_keep_order_and_find_the_earliest_identity_error :: proc(t: ^testing.T) {
	list: strings.Builder
	strings.builder_init(&list)
	defer strings.builder_destroy(&list)
	for i in 0 ..< 1000 {
		if i > 0 {
			strings.write_byte(&list, ',')
		}
		strings.write_string(&list, elem(u64(5000 - 3 * i), u64(i)))
	}
	base := strings.to_string(list)
	both := doc_with("", "", base, "")
	expect_round_trip(t, both, both)
	expect_schema(t, "", "", fmt.tprintf("%s,%s", base, elem(5000, 77)), "", "duplicate element id")
	expect_schema(t, "", "", fmt.tprintf("%s,%s,%s", base, elem(5000, 77), `{}`), "", "duplicate element id")
	expect_schema(t, "", "", fmt.tprintf("%s,%s", base, `{}`), "", "missing media")
	expect_schema(t, "", "", fmt.tprintf("%s,%s,%s", base, elem(max(u64), 77), elem(5000, 78)), "", "element id space exhausted")
}

// ---------------------------------------------------------------------------
// Budgets not covered by the first suite

// Every object key is a JSON value for the budget. An object of m members has
// 1 + 2m tokens: m = 499,999 is 999,999 and m = 500,000 is 1,000,001, which
// fails at the value of the last member (token index 1,000,000).
@(test)
ind_object_keys_count_toward_the_value_budget :: proc(t: ^testing.T) {
	build :: proc(members: int) -> []u8 {
		b := make([]u8, 6 * members + 1)
		b[0] = '{'
		for j in 0 ..< members {
			base := 1 + 6 * j
			b[base] = '"'
			b[base + 1] = 'k'
			b[base + 2] = '"'
			b[base + 3] = ':'
			b[base + 4] = '0'
			b[base + 5] = ','
		}
		b[6 * members] = '}'
		return b
	}
	ok_doc := build(499_999)
	defer delete(ok_doc)
	expect_error(t, string(ok_doc), .Schema, 0, "missing format")
	over := build(500_000)
	defer delete(over)
	expect_error(t, string(over), .Limit_Exceeded, 5 + 6 * 499_999, "limit exceeded")
}

@(test)
ind_large_escaped_text_round_trips :: proc(t: ^testing.T) {
	text := make([]u8, 1 << 20)
	defer delete(text)
	for i in 0 ..< len(text) {
		switch i % 3 {
		case 0:
			text[i] = '"'
		case 1:
			text[i] = '\n'
		case:
			text[i] = 'x'
		}
	}
	enc: Encoded
	defer encoded_destroy(&enc)
	testing.expect_value(t, encode(&enc, Doc_View{doc_format = "rich", text = string(text)}).code, Error.None)
	// Two thirds of the bytes take two bytes each: 1 << 20 + 2/3 of 1 << 20.
	testing.expect(t, len(json(&enc)) > 1 << 20)
	back: Doc_Envelope
	defer destroy(&back)
	testing.expect_value(t, decode(&back, json(&enc)).code, Error.None)
	testing.expect(t, view(&back).text == string(text), "text differs after the round trip")
}

// ---------------------------------------------------------------------------
// Ownership with tracked allocators

@(test)
ind_failed_decode_and_encode_leak_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fs := Fail_State {
		backing = mem.tracking_allocator(&track),
	}
	failing := fail_allocator(&fs)

	decoded := false
	for n in 1 ..= 900 {
		doc: Doc_Envelope
		arm(&fs, n)
		derr := decode(&doc, ALL_DOC, failing)
		disarm(&fs)
		if derr.code == .None {
			decoded = true
			destroy(&doc)
		} else {
			testing.expect_value(t, derr.code, Error.Out_Of_Memory)
			testing.expect(t, !doc.ready)
		}
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		if decoded {
			break
		}
	}
	testing.expect(t, decoded, "decode never completed within the sweep")

	source: Doc_Envelope
	defer destroy(&source)
	testing.expect_value(t, decode(&source, ALL_DOC).code, Error.None)
	encoded := false
	for n in 1 ..= 20 {
		out: Encoded
		arm(&fs, n)
		eerr := encode(&out, view(&source), failing)
		disarm(&fs)
		if eerr.code == .None {
			encoded = true
			testing.expect_value(t, json(&out), ALL_DOC)
			encoded_destroy(&out)
		} else {
			testing.expect_value(t, eerr.code, Error.Out_Of_Memory)
			testing.expect(t, !out.ready)
		}
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		if encoded {
			break
		}
	}
	testing.expect(t, encoded, "encode never completed within the sweep")
}

@(test)
ind_replacement_releases_old_storage_with_its_own_allocator :: proc(t: ^testing.T) {
	track_a: mem.Tracking_Allocator
	track_b: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_a, context.allocator)
	defer mem.tracking_allocator_destroy(&track_a)
	mem.tracking_allocator_init(&track_b, context.allocator)
	defer mem.tracking_allocator_destroy(&track_b)
	alloc_a := mem.tracking_allocator(&track_a)
	alloc_b := mem.tracking_allocator(&track_b)

	doc: Doc_Envelope
	defer destroy(&doc)
	enc: Encoded
	defer encoded_destroy(&enc)

	testing.expect_value(t, decode(&doc, CANON, alloc_a).code, Error.None)
	testing.expect(t, len(track_a.allocation_map) > 0)
	// Replacing with a document from another allocator frees the old one in A.
	testing.expect_value(t, decode(&doc, ALL_DOC, alloc_b).code, Error.None)
	testing.expect_value(t, len(track_a.allocation_map), 0)
	live_b := len(track_b.allocation_map)
	testing.expect(t, live_b > 0)
	// A failed decode with allocator A leaves B's document and A's heap alone.
	testing.expect(t, decode(&doc, "{", alloc_a).code != .None)
	testing.expect_value(t, len(track_a.allocation_map), 0)
	testing.expect_value(t, len(track_b.allocation_map), live_b)
	testing.expect_value(t, view(&doc).text, "abc")
	// The output belongs to its own allocator: one block, no scratch left over.
	testing.expect_value(t, encode(&enc, view(&doc), alloc_a).code, Error.None)
	testing.expect_value(t, len(track_a.allocation_map), 1)
	// Destroying the document first leaves the saved bytes intact.
	destroy(&doc)
	testing.expect_value(t, len(track_b.allocation_map), 0)
	testing.expect_value(t, json(&enc), ALL_DOC)
	// Replacing the output with another allocator's block frees A's block.
	testing.expect_value(t, decode(&doc, MIN_DOC, alloc_b).code, Error.None)
	testing.expect_value(t, encode(&enc, view(&doc), alloc_b).code, Error.None)
	testing.expect_value(t, len(track_a.allocation_map), 0)
	testing.expect_value(t, json(&enc), MIN_DOC)
	encoded_destroy(&enc)
	destroy(&doc)
	testing.expect_value(t, len(track_b.allocation_map), 0)
	testing.expect_value(t, len(track_a.bad_free_array), 0)
	testing.expect_value(t, len(track_b.bad_free_array), 0)
}

// ---------------------------------------------------------------------------
// Integration with the live rich store

@(test)
ind_live_store_export_reproduces_the_document :: proc(t: ^testing.T) {
	doc: Doc_Envelope
	defer destroy(&doc)
	testing.expect_value(t, decode(&doc, CANON).code, Error.None)
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	testing.expect_value(t, restore_store(&store, &doc), rich.Error.None)

	dv := view(&doc)
	live := Doc_View {
		doc_format = dv.doc_format,
		language   = dv.language,
		text       = dv.text,
		spans      = rich.spans(&store),
		blocks     = rich.blocks(&store),
		elements   = rich.elements(&store),
		canvases   = dv.canvases,
	}
	enc: Encoded
	defer encoded_destroy(&enc)
	testing.expect_value(t, encode(&enc, live).code, Error.None)
	testing.expect_value(t, json(&enc), CANON)

	// The store owns its media: it exports after the envelope is gone.
	text_copy := strings.clone(dv.text)
	defer delete(text_copy)
	destroy(&doc)
	without_canvases := Doc_View {
		doc_format = "rich",
		text       = text_copy,
		spans      = rich.spans(&store),
		blocks     = rich.blocks(&store),
		elements   = rich.elements(&store),
	}
	enc2: Encoded
	defer encoded_destroy(&enc2)
	testing.expect_value(t, encode(&enc2, without_canvases).code, Error.None)
	back: Doc_Envelope
	defer destroy(&back)
	testing.expect_value(t, decode(&back, json(&enc2)).code, Error.None)
	testing.expect_value(t, len(view(&back).elements), 3)
	video, is_video := view(&back).elements[1].media.(rich.Video)
	testing.expect(t, is_video)
	testing.expect_value(t, video.src, "v")
	testing.expect_value(t, len(view(&back).canvases), 0)
}

// ---------------------------------------------------------------------------
// Robustness

// Replaces each byte of two fixtures with hostile values. Every outcome must
// be either a rejection with an in-bounds offset and a zero destination, or a
// document whose encoding reads back to the same canonical bytes.
@(test)
ind_single_byte_mutations_never_break_invariants :: proc(t: ^testing.T) {
	replacements := [?]u8{0x00, '"', '\\', '{', ']', ',', '9', '-', 0xff}
	sources := [?]string{CANON, ALL_DOC}
	for src in sources {
		buf := make([]u8, len(src))
		defer delete(buf)
		for pos in 0 ..< len(src) {
			for r in replacements {
				copy(buf, src)
				buf[pos] = r
				text := string(buf)
				doc: Doc_Envelope
				derr := decode(&doc, text)
				if derr.code != .None {
					testing.expect(t, !doc.ready)
					testing.expect(t, derr.offset >= 0 && derr.offset <= len(text))
					continue
				}
				enc: Encoded
				eerr := encode(&enc, view(&doc))
				testing.expect_value(t, eerr.code, Error.None)
				if eerr.code == .None {
					again: Doc_Envelope
					aerr := decode(&again, json(&enc))
					testing.expect_value(t, aerr.code, Error.None)
					if aerr.code == .None {
						enc2: Encoded
						testing.expect_value(t, encode(&enc2, view(&again)).code, Error.None)
						testing.expect_value(t, json(&enc2), json(&enc))
						encoded_destroy(&enc2)
					}
					destroy(&again)
				}
				encoded_destroy(&enc)
				destroy(&doc)
			}
		}
	}
}
