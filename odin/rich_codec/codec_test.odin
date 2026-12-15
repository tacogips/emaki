#+test
package rich_codec

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import drawing "../drawing"
import rich "../rich"

// ---------------------------------------------------------------------------
// Helpers

Fail_State :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int, // 0 = never fail; else the allocation ordinal that fails
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	fs := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		fs.count += 1
		if fs.fail_at != 0 && fs.count == fs.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return fs.backing.procedure(fs.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(fs: ^Fail_State) -> runtime.Allocator {
	return runtime.Allocator{fail_proc, fs}
}

arm :: proc(fs: ^Fail_State, ordinal: int) {
	fs.fail_at = fs.count + ordinal
}

disarm :: proc(fs: ^Fail_State) {
	fs.fail_at = 0
}

MIN_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"","spans":[],"blocks":[],"elements":[],"canvases":[]}`

P :: "\xef\xbf\xbc" // U+FFFC OBJECT REPLACEMENT CHARACTER
BS :: "\x5c" // a backslash, for building JSON escapes without tool-layer decoding

ELEM_METRICS :: `"metrics":{"ascent":10,"height":20,"width":40}`

// The canonical document of Rust's persist_round_trip_rich_and_canvas shape.
CANON :: `{"format":"emaki-doc-v1","docFormat":"rich","language":"rust","text":"漢😀` +
P +
P +
P +
`","spans":[{"bold":true,"color":{"a":1,"b":0.2,"g":0,"r":1},"fontSize":14.5,"from":0,"highlight":null,"inclusive":true,"italic":null,"strike":null,"to":3,"underline":false}],"blocks":[{"align":"center","background":null,"headingLevel":0,"indent":3,"line":0,"spaceAfter":0,"spaceBefore":0}],"elements":[{"anchor":7,"display":"block","id":1,"media":{"alt":"image","kind":"image","src":"図.png"},` +
ELEM_METRICS +
`},{"anchor":10,"display":"block","id":2,"media":{"durationMs":1000,"kind":"video","playing":true,"positionMs":30,"poster":"p","src":"v"},` +
ELEM_METRICS +
`},{"anchor":13,"display":"block","id":3,"media":{"customKind":"widget","kind":"custom","payload":"😀"},` +
ELEM_METRICS +
`}],"canvases":[{"camera":{"panX":2,"panY":-4,"zoom":1.5},"id":8,"shapes":[{"fill":null,"id":3,"kind":{"a":{"x":1,"y":2},"b":{"x":3,"y":4},"kind":"rect"},"stroke":{"a":1,"b":0.5,"g":0.5,"r":0.5},"strokeWidth":2.5},{"fill":{"a":1,"b":0,"g":0,"r":1},"id":7,"kind":{"a":{"x":1,"y":2},"b":{"x":3,"y":4},"kind":"rect"},"stroke":{"a":1,"b":0.5,"g":0.5,"r":0.5},"strokeWidth":2.5}],"title":"絵"}]}`

DOC_FMT :: `{{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"","spans":[%s],"blocks":[%s],"elements":[%s],"canvases":[%s]}}`

SPAN_OK :: `{"from":0,"to":1,"inclusive":false,"bold":null,"italic":null,"underline":null,"strike":null,"fontSize":null,"color":null,"highlight":null}`
BLOCK_OK :: `{"align":"left","line":0,"indent":0,"spaceBefore":0,"spaceAfter":0,"headingLevel":0,"background":null}`
ELEM_OK :: `{"id":1,"anchor":0,"display":"inline","metrics":{"width":1,"height":1,"ascent":0},"media":{"kind":"image","src":"a","alt":"b"}}`
SHAPE_OK :: `{"id":1,"kind":{"kind":"rect","a":{"x":0,"y":0},"b":{"x":1,"y":1}},"stroke":{"r":0,"g":0,"b":0,"a":1},"fill":null,"strokeWidth":1}`

U64_MAX :: "18446744073709551615"

rep :: proc(s, old, new: string) -> string {
	out, _ := strings.replace(s, old, new, 1, context.temp_allocator)
	return out
}

doc_with :: proc(spans, blocks, elements, canvases: string) -> string {
	return fmt.tprintf(DOC_FMT, spans, blocks, elements, canvases)
}

elem :: proc(id: u64, anchor: u64) -> string {
	return fmt.tprintf(
		`{{"anchor":%d,"display":"inline","id":%d,"media":{{"alt":"","kind":"image","src":""}},"metrics":{{"ascent":0,"height":0,"width":0}}}}`,
		anchor,
		id,
	)
}

canvas_with :: proc(shapes: string) -> string {
	return fmt.tprintf(`{{"id":1,"title":"t","camera":{{"panX":0,"panY":0,"zoom":1}},"shapes":[%s]}}`, shapes)
}

shape_id :: proc(id: string) -> string {
	return rep(SHAPE_OK, `"id":1`, fmt.tprintf(`"id":%s`, id))
}

expect_error :: proc(t: ^testing.T, src: string, code: Error, offset: int, message: string, loc := #caller_location) {
	doc: Doc_Envelope
	defer destroy(&doc)
	err := decode(&doc, src)
	buf: [64]u8
	testing.expect_value(t, err.code, code, loc)
	testing.expect_value(t, err.offset, offset, loc)
	testing.expect_value(t, error_message(err, &buf), message, loc)
	testing.expect(t, !doc.ready, "failed decode must leave a zero destination", loc = loc)
}

expect_schema :: proc(t: ^testing.T, spans, blocks, elements, canvases, message: string, loc := #caller_location) {
	expect_error(t, doc_with(spans, blocks, elements, canvases), .Schema, 0, message, loc)
}

expect_round_trip :: proc(t: ^testing.T, src, want: string, loc := #caller_location) {
	doc: Doc_Envelope
	defer destroy(&doc)
	enc: Encoded
	defer encoded_destroy(&enc)
	derr := decode(&doc, src)
	testing.expect_value(t, derr.code, Error.None, loc)
	if derr.code != .None {
		return
	}
	eerr := encode(&enc, view(&doc))
	testing.expect_value(t, eerr.code, Error.None, loc)
	testing.expect_value(t, json(&enc), want, loc)
}

// ---------------------------------------------------------------------------
// Numeric primitives

@(test)
unsigned_conversion_is_exact_and_checked :: proc(t: ^testing.T) {
	ok_cases := [?]struct {
		s: string,
		v: u64,
	}{{"0", 0}, {"1", 1}, {"9007199254740993", 9007199254740993}, {"18446744073709551614", max(u64) - 1}, {U64_MAX, max(u64)}}
	for c in ok_cases {
		v, ok := parse_u64(c.s)
		testing.expect(t, ok, c.s)
		testing.expect_value(t, v, c.v)
	}
	bad := [?]string {
		"",
		"-0",
		"-1",
		"1.0",
		"1e2",
		"1E2",
		"18446744073709551616",
		"18446744073709551620",
		"99999999999999999999",
		"184467440737095516150",
		"+1",
		"a",
		" 1",
	}
	for s in bad {
		_, ok := parse_u64(s)
		testing.expect(t, !ok, s)
	}
}

@(test)
signed_conversion_handles_extrema :: proc(t: ^testing.T) {
	cases := [?]struct {
		s:  string,
		v:  i64,
		ok: bool,
	} {
		{"0", 0, true},
		{"-0", 0, true},
		{"9223372036854775807", max(i64), true},
		{"-9223372036854775808", min(i64), true},
		{"-9223372036854775807", min(i64) + 1, true},
		{"9223372036854775808", 0, false},
		{"-9223372036854775809", 0, false},
		{"-", 0, false},
		{"", 0, false},
		{"1.5", 0, false},
	}
	for c in cases {
		v, ok := parse_i64(c.s)
		testing.expect_value(t, ok, c.ok)
		testing.expect_value(t, v, c.v)
	}
	buf: [24]u8
	n := format_i64(buf[:], min(i64))
	testing.expect_value(t, string(buf[:n]), "-9223372036854775808")
	n = format_i64(buf[:], max(i64))
	testing.expect_value(t, string(buf[:n]), "9223372036854775807")
	n = format_u64(buf[:], max(u64))
	testing.expect_value(t, string(buf[:n]), U64_MAX)
	n = format_u64(buf[:], 0)
	testing.expect_value(t, string(buf[:n]), "0")
}

expect_bits :: proc(t: ^testing.T, s: string, bits: u32, loc := #caller_location) {
	got, st, ok := parse_f32_bits(s)
	testing.expect(t, ok, s, loc = loc)
	testing.expect_value(t, st, F32_Status.Ok, loc)
	testing.expect_value(t, got, bits, loc)
}

@(test)
binary32_parse_rounds_to_nearest_even :: proc(t: ^testing.T) {
	expect_bits(t, "0", 0)
	expect_bits(t, "-0", 0x8000_0000)
	expect_bits(t, "0.0", 0)
	expect_bits(t, "-0e10", 0x8000_0000)
	expect_bits(t, "1", 0x3F80_0000)
	expect_bits(t, "-1.5", 0xBFC0_0000)
	expect_bits(t, "0.1", 0x3DCC_CCCD)
	expect_bits(t, "0.1000000000000000055511151231257827", 0x3DCC_CCCD)
	expect_bits(t, "0.3", 0x3E99_999A)
	expect_bits(t, "1E2", 0x42C8_0000)
	expect_bits(t, "1e+2", 0x42C8_0000)
	expect_bits(t, "10e-1", 0x3F80_0000)
	expect_bits(t, "1e10", 0x5015_02F9)
	expect_bits(t, "10000000000", 0x5015_02F9)
	// Ties to even and the double rounding trap.
	expect_bits(t, "16777216", 0x4B80_0000)
	expect_bits(t, "16777217", 0x4B80_0000)
	expect_bits(t, "16777218", 0x4B80_0001)
	expect_bits(t, "16777219", 0x4B80_0002)
	expect_bits(t, "16777217.000000001", 0x4B80_0001)
	expect_bits(t, "16777216.999999999", 0x4B80_0000)
	// Extremes.
	expect_bits(t, "3.4028234663852886e38", 0x7F7F_FFFF)
	expect_bits(t, "3.4028235e38", 0x7F7F_FFFF)
	expect_bits(t, "1e-45", 1)
	expect_bits(t, "-1e-45", 0x8000_0001)
	expect_bits(t, "1e-46", 0)
	expect_bits(t, "-1e-46", 0x8000_0000)
	expect_bits(t, "7.006492321624085e-46", 0) // just below half the smallest subnormal
	expect_bits(t, "7.0064923216240854e-46", 1) // just above it
	expect_bits(t, "1.1754942e-38", 0x007F_FFFF) // largest subnormal
	expect_bits(t, "1.17549435e-38", 0x0080_0000) // smallest normal
	// Saturated exponents never convert.
	expect_bits(t, "0e999999999999999999999999", 0)
	expect_bits(t, "1e-99999999999999999999999", 0)
	expect_bits(t, "123e-99999999999999999999999", 0)

	over := [?]string{"3.4028236e38", "1e39", "1e1000000000000000000000", "9e38", "-3.4028236e38"}
	for s in over {
		_, st, ok := parse_f32_bits(s)
		testing.expect(t, ok, s)
		testing.expect_value(t, st, F32_Status.Overflow)
	}
	malformed := [?]string{"", "-", "1.", ".5", "1e", "1e+", "01x", "+1", "1 "}
	for s in malformed {
		_, _, ok := parse_f32_bits(s)
		testing.expect(t, !ok, s)
	}
}

expect_text :: proc(t: ^testing.T, bits: u32, want: string, loc := #caller_location) {
	buf: [64]u8
	n := format_f32_bits(buf[:], bits)
	testing.expect_value(t, string(buf[:n]), want, loc)
}

@(test)
binary32_print_matches_rust_display :: proc(t: ^testing.T) {
	expect_text(t, 0, "0")
	expect_text(t, 0x8000_0000, "-0")
	expect_text(t, 0x3F80_0000, "1")
	expect_text(t, 0xBF80_0000, "-1")
	expect_text(t, 0x3FC0_0000, "1.5")
	expect_text(t, 0x3DCC_CCCD, "0.1")
	expect_text(t, 0x3E99_999A, "0.3")
	expect_text(t, 0x4B80_0000, "16777216")
	expect_text(t, 0x5015_02F9, "10000000000")
	expect_text(t, 0x4161_0000 + 0x0000_0000, "14.0625")
	expect_text(t, 0x7F7F_FFFF, "340282350000000000000000000000000000000")
	expect_text(t, 1, "0.000000000000000000000000000000000000000000001")
	expect_text(t, 0x0080_0000, "0.000000000000000000000000000000000000011754944")
	expect_text(t, 0x007F_FFFF, "0.000000000000000000000000000000000000011754942")
	// Non-finite lanes are mapped to zero by the writer, not the formatter.
	testing.expect(t, !is_finite_bits(0x7F80_0000))
	testing.expect(t, !is_finite_bits(0xFF80_0001))
	testing.expect(t, is_finite_bits(0x7F7F_FFFF))
}

@(test)
binary32_print_parse_round_trip_is_shortest :: proc(t: ^testing.T) {
	state: u64 = 0x0123456789abcdef
	buf: [64]u8
	for _ in 0 ..< 20000 {
		state ~= state << 13
		state ~= state >> 7
		state ~= state << 17
		bits := u32(state >> 16)
		if !is_finite_bits(bits) {
			continue
		}
		n := format_f32_bits(buf[:], bits)
		text := string(buf[:n])
		back, st, ok := parse_f32_bits(text)
		if !ok || st != .Ok || back != bits {
			testing.expectf(t, false, "round trip failed for %08x: %s -> %08x", bits, text, back)
			return
		}
		// No shorter decimal lies in the rounding interval: the neighbouring
		// decimals with one digit fewer must not parse back to the same bits.
		body := text
		if body[0] == '-' {
			body = body[1:]
		}
		digits: [64]u8
		nd := 0
		frac := 0
		seen_dot := false
		for i in 0 ..< len(body) {
			if body[i] == '.' {
				seen_dot = true
				continue
			}
			digits[nd] = body[i]
			nd += 1
			if seen_dot {
				frac += 1
			}
		}
		lead := 0
		for lead < nd && digits[lead] == '0' {
			lead += 1
		}
		end := nd
		exp10 := -frac
		for end > lead && digits[end - 1] == '0' {
			end -= 1
			exp10 += 1
		}
		if end - lead < 2 {
			continue
		}
		value: u64 = 0
		for i in lead ..< end {
			value = value * 10 + u64(digits[i] - '0')
		}
		low := value / 10
		for cand in ([2]u64{low, low + 1}) {
			lex := fmt.tprintf("%de%d", cand, exp10 + 1)
			other, ost, ook := parse_f32_bits(lex)
			if ook && ost == .Ok && other == (bits & 0x7FFF_FFFF) {
				testing.expectf(t, false, "%s is not shortest for %08x (%s also round trips)", text, bits, lex)
				return
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Syntax

@(test)
minimal_document_round_trips :: proc(t: ^testing.T) {
	expect_round_trip(t, MIN_DOC, MIN_DOC)
	expect_round_trip(t, "  \t\r\n" + MIN_DOC + "\n ", MIN_DOC)
}

@(test)
json_syntax_errors_have_exact_messages_and_offsets :: proc(t: ^testing.T) {
	Case :: struct {
		src:     string,
		offset:  int,
		message: string,
	}
	cases := [?]Case {
		{"[1,]", 3, "expected JSON value"},
		{`{"a":1,}`, 7, "expected string"},
		{"01", 1, "leading zero"},
		{"1.", 2, "expected fractional digit"},
		{"true false", 5, "trailing input"},
		{`{"format": `, 11, "expected JSON value"},
		{"", 0, "expected JSON value"},
		{"  ", 2, "expected JSON value"},
		{"x", 0, "expected JSON value"},
		{"nul", 0, "invalid literal"},
		{"tru", 0, "invalid literal"},
		{"nulL", 0, "invalid literal"},
		{"-", 1, "expected digit"},
		{"-a", 1, "expected digit"},
		{"1e", 2, "expected exponent digit"},
		{"1e+", 3, "expected exponent digit"},
		{"1.e1", 2, "expected fractional digit"},
		{"[1 2]", 3, "expected comma or closing bracket"},
		{"[1", 2, "expected comma or closing bracket"},
		{`{"a" 1}`, 5, "expected colon"},
		{`{"a":1 "b"}`, 7, "expected comma or closing brace"},
		{`{"a":1`, 6, "expected comma or closing brace"},
		{`{1:2}`, 1, "expected string"},
		{`{`, 1, "expected string"},
		{`"abc`, 4, "unterminated string"},
		{`"\`, 2, "unterminated escape"},
		{`"\x"`, 3, "invalid escape"},
		{"\"a\x01\"", 2, "unescaped control character"},
		{"\"a\n\"", 2, "unescaped control character"},
		{`"\u12`, 5, "incomplete Unicode escape"},
		{`"\u12G4"`, 5, "invalid Unicode escape"},
		{`"\ud83dX"`, 7, "expected low surrogate"},
		{`"\ud83d\n"`, 8, "expected low surrogate"},
		{`"\ud83dA"`, 7, "expected low surrogate"},
		{`"\ude00"`, 7, "unexpected low surrogate"},
		{`[1,2]x`, 5, "trailing input"},
		{`{"a":[1,{"b":}]}`, 13, "expected JSON value"},
	}
	for c in cases {
		expect_error(t, c.src, .Syntax, c.offset, c.message)
	}
}

@(test)
syntax_is_validated_everywhere_before_schema :: proc(t: ^testing.T) {
	// Unknown, shadowed and ignored values still must be valid JSON.
	bad := fmt.tprintf(`{{"zzz":01,%s`, MIN_DOC[1:])
	expect_error(t, bad, .Syntax, 8, "leading zero")
	// Schema errors are never reported when the syntax is bad later on.
	expect_error(t, `{"format":"x",}`, .Syntax, 14, "expected string")
	expect_error(t, `{"format":"x"} 1`, .Syntax, 15, "trailing input")
}

@(test)
invalid_utf8_reports_first_bad_sequence :: proc(t: ^testing.T) {
	expect_error(t, "[\"\xff\"]", .Invalid_Utf8, 2, "invalid UTF-8")
	expect_error(t, "[\"\xe2\x82\"]", .Invalid_Utf8, 2, "invalid UTF-8")
	expect_error(t, "[\"\xc0\x80\"]", .Invalid_Utf8, 2, "invalid UTF-8")
	expect_error(t, "[\"\xed\xa0\x80\"]", .Invalid_Utf8, 2, "invalid UTF-8")
	expect_error(t, "[\"\xf4\x90\x80\x80\"]", .Invalid_Utf8, 2, "invalid UTF-8")
	expect_error(t, "\x80", .Invalid_Utf8, 0, "invalid UTF-8")
	// UTF-8 is validated before syntax, even for earlier syntax errors.
	expect_error(t, "{,\xff", .Invalid_Utf8, 2, "invalid UTF-8")
	// A byte order mark is not skipped.
	expect_error(t, "\xef\xbb\xbf" + MIN_DOC, .Syntax, 0, "expected JSON value")
	// U+FFFD and U+FFFF are valid scalars, written as escapes and as bytes.
	escaped := `{"format":"emaki-doc-v1","docFormat":"` + BS + "uFFFD" + BS + `uffff","language":null,"text":"","spans":[],"blocks":[],"elements":[],"canvases":[]}`
	literal := `{"format":"emaki-doc-v1","docFormat":"` + "\xef\xbf\xbd\xef\xbf\xbf" + `","language":null,"text":"","spans":[],"blocks":[],"elements":[],"canvases":[]}`
	expect_round_trip(t, escaped, literal)
	expect_round_trip(t, literal, literal)
}

@(test)
strings_unescape_and_escape_exactly :: proc(t: ^testing.T) {
	// Input spelling: a surrogate pair, every short escape, the solidus escape,
	// C0 and DEL as \u escapes, U+2028, U+FFFC and a Latin-1 letter.
	escaped :: BS + "ud83d" + BS + "ude00" + BS + "/" + BS + "\"" + BS + BS + BS + "b" + BS + "f" + BS + "n" + BS + "r" + BS + "t" + BS + "u0000" + BS + "u001f" + BS + "u007f" + BS + "u2028" + BS + "ufffc" + BS + "u00e9"
	src :: `{"format":"emaki-doc-v1","docFormat":"` + escaped + `","language":"` + BS + `u0041","text":"","spans":[],"blocks":[],"elements":[],"canvases":[]}`
	// Canonical spelling: literal UTF-8 except quote, backslash and C0.
	canonical :: "\xf0\x9f\x98\x80/" + BS + "\"" + BS + BS + BS + "b" + BS + "f" + BS + "n" + BS + "r" + BS + "t" + BS + "u0000" + BS + "u001f" + "\x7f\xe2\x80\xa8\xef\xbf\xbc\xc3\xa9"
	want :: `{"format":"emaki-doc-v1","docFormat":"` + canonical + `","language":"A","text":"","spans":[],"blocks":[],"elements":[],"canvases":[]}`
	expect_round_trip(t, src, want)
	doc: Doc_Envelope
	defer destroy(&doc)
	derr := decode(&doc, src)
	testing.expect_value(t, derr.code, Error.None)
	v := view(&doc)
	testing.expect_value(t, v.doc_format, "\xf0\x9f\x98\x80/\"\\\x08\x0c\n\r\t\x00\x1f\x7f\xe2\x80\xa8\xef\xbf\xbc\xc3\xa9")
	testing.expect(t, v.language.present)
	testing.expect_value(t, v.language.value, "A")
}

@(test)
every_c0_control_is_escaped :: proc(t: ^testing.T) {
	text: [32]u8
	for i in 0 ..< 32 {
		text[i] = u8(i)
	}
	v := Doc_View {
		doc_format = "rich",
		text       = string(text[:]),
	}
	enc: Encoded
	defer encoded_destroy(&enc)
	err := encode(&enc, v)
	testing.expect_value(t, err.code, Error.None)
	want := `\u0000\u0001\u0002\u0003\u0004\u0005\u0006\u0007\b\t\n\u000b\f\r\u000e\u000f` + `\u0010\u0011\u0012\u0013\u0014\u0015\u0016\u0017\u0018\u0019\u001a\u001b\u001c\u001d\u001e\u001f`
	testing.expect(t, strings.contains(json(&enc), want), json(&enc))
	back: Doc_Envelope
	defer destroy(&back)
	derr := decode(&back, json(&enc))
	testing.expect_value(t, derr.code, Error.None)
	testing.expect_value(t, view(&back).text, string(text[:]))
}

// ---------------------------------------------------------------------------
// Whole documents

@(test)
persist_round_trip_rich_and_canvas :: proc(t: ^testing.T) {
	doc: Doc_Envelope
	defer destroy(&doc)
	enc: Encoded
	defer encoded_destroy(&enc)
	derr := decode(&doc, CANON)
	testing.expect_value(t, derr.code, Error.None)
	v := view(&doc)
	testing.expect_value(t, v.doc_format, "rich")
	testing.expect(t, v.language.present)
	testing.expect_value(t, v.language.value, "rust")
	testing.expect_value(t, v.text, "漢😀" + P + P + P)
	testing.expect_value(t, len(v.spans), 1)
	testing.expect_value(t, len(v.blocks), 1)
	testing.expect_value(t, len(v.elements), 3)
	testing.expect_value(t, len(v.canvases), 1)
	testing.expect(t, v.spans[0].bold.present && v.spans[0].bold.value)
	testing.expect(t, !v.spans[0].italic.present)
	testing.expect(t, v.spans[0].underline.present && !v.spans[0].underline.value)
	testing.expect_value(t, v.spans[0].font_size.value, f32(14.5))
	testing.expect_value(t, v.blocks[0].layout.align, rich.Block_Align.Center)
	testing.expect_value(t, v.blocks[0].layout.indent, f32(3))
	video, is_video := v.elements[1].media.(rich.Video)
	testing.expect(t, is_video)
	testing.expect_value(t, video.duration_ms, u64(1000))
	testing.expect(t, video.playing)
	testing.expect_value(t, video.position_ms, u64(30))
	testing.expect(t, video.poster.present)
	c := &v.canvases[0]
	testing.expect_value(t, c.id, u64(8))
	testing.expect_value(t, c.camera, drawing.Canvas_Camera{2, -4, 1.5})
	shapes := drawing.shapes(c)
	testing.expect_value(t, len(shapes), 2)
	testing.expect_value(t, shapes[0].id, u64(3))
	testing.expect_value(t, shapes[1].id, u64(7))
	testing.expect_value(t, drawing.next_shape_id(c), u64(8))
	testing.expect(t, !shapes[0].fill.present)
	testing.expect(t, shapes[1].fill.present)

	eerr := encode(&enc, v)
	testing.expect_value(t, eerr.code, Error.None)
	testing.expect_value(t, json(&enc), CANON)

	canon := CANON
	unknown := fmt.tprintf(`{{"unknown":{{"a":[1,true,null]}},%s`, canon[1:])
	expect_round_trip(t, unknown, CANON)
	expect_error(t, rep(CANON, "emaki-doc-v1", "wrong"), .Schema, 0, "unsupported format")
	expect_error(t, `{"format": `, .Syntax, 11, "expected JSON value")
}

@(test)
key_order_whitespace_unknown_and_shadowed_fields :: proc(t: ^testing.T) {
	// Reversed root order, whitespace, escaped key spellings, shadowed values.
	src := `{ "canvases" : [ ] , "elements":[],"blocks":[],"spans":[],"text":"",
		"language":"x","language":null,"docFormat":"rich","format":"bad",
		"unknown":[{"a":[1,2,{"b":null}]},1e5,"s"],"format":"emaki-doc-v1","format":"emaki-doc-v1"}`
	expect_round_trip(t, src, MIN_DOC)
	// The last occurrence wins even when it is the bad one.
	expect_error(t, rep(MIN_DOC, `"format":"emaki-doc-v1"`, `"format":"emaki-doc-v1","format":"x"`), .Schema, 0, "unsupported format")
}

@(test)
original_schema_failures :: proc(t: ^testing.T) {
	expect_error(t, `[]`, .Schema, 0, "expected object")
	expect_error(t, `{}`, .Schema, 0, "missing format")
	expect_error(t, `{"format":1}`, .Schema, 0, "expected string")
	expect_error(t, `{"format":"x"}`, .Schema, 0, "unsupported format")
	expect_error(t, `{"format":"emaki-doc-v1"}`, .Schema, 0, "missing spans")
	expect_error(t, `{"format":"emaki-doc-v1","spans":{}}`, .Schema, 0, "expected array")
	expect_error(t, `{"format":"emaki-doc-v1","spans":[]}`, .Schema, 0, "missing blocks")
	expect_error(t, `{"format":"emaki-doc-v1","spans":[],"blocks":[]}`, .Schema, 0, "missing elements")
	expect_error(t, `{"format":"emaki-doc-v1","spans":[],"blocks":[],"elements":[]}`, .Schema, 0, "missing docFormat")
	expect_error(t, `{"format":"emaki-doc-v1","spans":[],"blocks":[],"elements":[],"docFormat":"r"}`, .Schema, 0, "missing language")
	expect_error(t, `{"format":"emaki-doc-v1","spans":[],"blocks":[],"elements":[],"docFormat":"r","language":null}`, .Schema, 0, "missing text")
	expect_error(t, `{"format":"emaki-doc-v1","spans":[],"blocks":[],"elements":[],"docFormat":"r","language":null,"text":""}`, .Schema, 0, "missing canvases")
	expect_error(t, `{"format":"emaki-doc-v1","spans":[],"blocks":[],"elements":[],"docFormat":"r","language":null,"text":"","canvases":{}}`, .Schema, 0, "expected array")
	expect_error(t, `{"format":"emaki-doc-v1","spans":[],"blocks":[],"elements":[],"docFormat":1,"language":null,"text":"","canvases":[]}`, .Schema, 0, "expected string")
	expect_error(t, `{"format":"emaki-doc-v1","spans":[],"blocks":[],"elements":[],"docFormat":"r","language":1,"text":"","canvases":[]}`, .Schema, 0, "expected string")
	expect_error(t, `{"format":"emaki-doc-v1","spans":[],"blocks":[],"elements":[],"docFormat":"r","language":null,"text":null,"canvases":[]}`, .Schema, 0, "expected string")
	// Precedence: spans before blocks before elements before the strings.
	expect_error(t, `{"format":"emaki-doc-v1","spans":[1],"blocks":[2],"elements":[3],"canvases":5}`, .Schema, 0, "expected object")
	expect_error(t, `{"format":"emaki-doc-v1","spans":[],"blocks":[],"elements":[],"canvases":5}`, .Schema, 0, "missing docFormat")
}

@(test)
span_and_color_failures :: proc(t: ^testing.T) {
	expect_schema(t, `{}`, "", "", "", "missing from")
	expect_schema(t, `1`, "", "", "", "expected object")
	expect_schema(t, rep(SPAN_OK, `"from":0`, `"from":-1`), "", "", "", "invalid number")
	expect_schema(t, rep(SPAN_OK, `"from":0`, `"from":-0`), "", "", "", "invalid number")
	expect_schema(t, rep(SPAN_OK, `"from":0`, `"from":1.5`), "", "", "", "invalid number")
	expect_schema(t, rep(SPAN_OK, `"from":0`, `"from":1.0`), "", "", "", "invalid number")
	expect_schema(t, rep(SPAN_OK, `"from":0`, `"from":1e2`), "", "", "", "invalid number")
	expect_schema(t, rep(SPAN_OK, `"from":0`, `"from":"0"`), "", "", "", "expected number")
	expect_schema(t, rep(SPAN_OK, `"from":0`, `"from":null`), "", "", "", "expected number")
	expect_schema(t, rep(SPAN_OK, `"from":0`, `"from":18446744073709551616`), "", "", "", "invalid number")
	expect_schema(t, rep(SPAN_OK, `"to":1`, `"to":true`), "", "", "", "expected number")
	expect_schema(t, rep(SPAN_OK, `"inclusive":false,`, ``), "", "", "", "missing inclusive")
	expect_schema(t, rep(SPAN_OK, `"inclusive":false`, `"inclusive":0`), "", "", "", "expected boolean")
	expect_schema(t, rep(SPAN_OK, `"bold":null,`, ``), "", "", "", "missing bold")
	expect_schema(t, rep(SPAN_OK, `"bold":null`, `"bold":"x"`), "", "", "", "expected boolean")
	expect_schema(t, rep(SPAN_OK, `"fontSize":null`, `"fontSize":1e999`), "", "", "", "non-finite number")
	expect_schema(t, rep(SPAN_OK, `"fontSize":null`, `"fontSize":"a"`), "", "", "", "expected number")
	expect_schema(t, rep(SPAN_OK, `"color":null`, `"color":{}`), "", "", "", "missing r")
	expect_schema(t, rep(SPAN_OK, `"color":null`, `"color":[]`), "", "", "", "expected object")
	expect_schema(t, rep(SPAN_OK, `"color":null`, `"color":{"r":1,"g":1,"b":1,"a":-1e999}`), "", "", "", "non-finite number")
	expect_schema(t, rep(SPAN_OK, `"highlight":null`, `"highlight":{"r":0}`), "", "", "", "missing g")
	expect_schema(t, `{"from":0,"highlight":{}}`, "", "", "", "missing to")
	// The earliest failing span wins.
	expect_schema(t, SPAN_OK + "," + `{"from":"x"}` + "," + `{}`, "", "", "", "expected number")
}

@(test)
block_failures_and_collapse :: proc(t: ^testing.T) {
	expect_schema(t, "", `{}`, "", "", "missing align")
	expect_schema(t, "", `{"align":1}`, "", "", "expected string")
	expect_schema(t, "", rep(BLOCK_OK, `"align":"left"`, `"align":"x"`), "", "", "invalid alignment")
	expect_schema(t, "", `{"align":"left"}`, "", "", "missing line")
	expect_schema(t, "", `{"align":"bad","line":"x"}`, "", "", "invalid alignment")
	expect_schema(t, "", rep(BLOCK_OK, `"headingLevel":0`, `"headingLevel":256`), "", "", "invalid number")
	expect_schema(t, "", rep(BLOCK_OK, `"headingLevel":0`, `"headingLevel":-1`), "", "", "invalid number")
	expect_schema(t, "", rep(BLOCK_OK, `"indent":0`, `"indent":null`), "", "", "expected number")
	expect_schema(t, "", rep(BLOCK_OK, `"background":null`, `"background":{}`), "", "", "missing r")
	expect_schema(t, "", rep(BLOCK_OK, `,"background":null`, ``), "", "", "missing background")
}

@(test)
block_duplicates_keep_the_last_row_in_ascending_order :: proc(t: ^testing.T) {
	line5a := `{"align":"left","background":null,"headingLevel":1,"indent":0,"line":5,"spaceAfter":0,"spaceBefore":0}`
	line5b := `{"align":"justify","background":null,"headingLevel":255,"indent":-1.5,"line":5,"spaceAfter":0,"spaceBefore":2}`
	line2 := `{"align":"right","background":{"a":1,"b":1,"g":1,"r":1},"headingLevel":0,"indent":0,"line":2,"spaceAfter":0,"spaceBefore":0}`
	line_max := `{"align":"left","background":null,"headingLevel":0,"indent":0,"line":` + U64_MAX + `,"spaceAfter":0,"spaceBefore":0}`
	src := doc_with("", fmt.tprintf("%s,%s,%s,%s", line5a, line2, line_max, line5b), "", "")
	want := doc_with("", fmt.tprintf("%s,%s,%s", line2, line5b, line_max), "", "")
	expect_round_trip(t, src, want)
	// Every row is validated before rows collapse.
	expect_schema(t, "", fmt.tprintf("%s,%s,%s", line5a, line5b, `{"align":"nope"}`), "", "", "invalid alignment")
}

@(test)
element_and_media_failures :: proc(t: ^testing.T) {
	expect_schema(t, "", "", `{}`, "", "missing media")
	expect_schema(t, "", "", `{"media":1}`, "", "expected object")
	expect_schema(t, "", "", `{"media":{}}`, "", "missing kind")
	expect_schema(t, "", "", `{"media":{"kind":1}}`, "", "expected string")
	expect_schema(t, "", "", `{"media":{"kind":"x"}}`, "", "invalid media kind")
	expect_schema(t, "", "", `{"media":{"kind":"image"}}`, "", "missing src")
	expect_schema(t, "", "", `{"media":{"kind":"image","src":"a"}}`, "", "missing alt")
	expect_schema(t, "", "", `{"media":{"kind":"image","src":1,"alt":2}}`, "", "expected string")
	expect_schema(t, "", "", `{"media":{"kind":"video","src":"s"}}`, "", "missing poster")
	expect_schema(t, "", "", `{"media":{"kind":"video","src":"s","poster":1}}`, "", "expected string")
	expect_schema(t, "", "", `{"media":{"kind":"video","src":"s","poster":null}}`, "", "missing durationMs")
	expect_schema(t, "", "", `{"media":{"kind":"video","src":"s","poster":null,"durationMs":1}}`, "", "missing playing")
	expect_schema(t, "", "", `{"media":{"kind":"video","src":"s","poster":null,"durationMs":1,"playing":true}}`, "", "missing positionMs")
	expect_schema(t, "", "", `{"media":{"kind":"video","src":"s","poster":null,"durationMs":-1}}`, "", "invalid number")
	expect_schema(t, "", "", `{"media":{"kind":"canvas"}}`, "", "missing canvasId")
	expect_schema(t, "", "", `{"media":{"kind":"canvas","canvasId":1}}`, "", "missing title")
	expect_schema(t, "", "", `{"media":{"kind":"custom"}}`, "", "missing customKind")
	expect_schema(t, "", "", `{"media":{"kind":"custom","customKind":"k"}}`, "", "missing payload")
	expect_schema(t, "", "", rep(ELEM_OK, `"display":"inline",`, ``), "", "missing display")
	expect_schema(t, "", "", rep(ELEM_OK, `"display":"inline"`, `"display":"x"`), "", "invalid display")
	expect_schema(t, "", "", rep(ELEM_OK, `"display":"inline"`, `"display":1`), "", "expected string")
	expect_schema(t, "", "", rep(ELEM_OK, `"metrics":{"width":1,"height":1,"ascent":0},`, ``), "", "missing metrics")
	expect_schema(t, "", "", rep(ELEM_OK, `"id":1,`, ``), "", "missing id")
	expect_schema(t, "", "", rep(ELEM_OK, `"anchor":0,`, ``), "", "missing anchor")
	expect_schema(t, "", "", rep(ELEM_OK, `"metrics":{"width":1,"height":1,"ascent":0}`, `"metrics":5`), "", "expected object")
	expect_schema(t, "", "", rep(ELEM_OK, `"metrics":{"width":1,"height":1,"ascent":0}`, `"metrics":{}`), "", "missing width")
	expect_schema(t, "", "", rep(ELEM_OK, `"width":1`, `"width":1e99`), "", "non-finite number")
	// Metrics shape is checked after id and anchor, display after media.
	expect_schema(t, "", "", `{"media":{"kind":"image","src":"","alt":""},"display":"x","metrics":5}`, "", "invalid display")
	expect_schema(t, "", "", `{"media":{"kind":"image","src":"","alt":""},"display":"inline","metrics":5}`, "", "missing id")
	expect_schema(t, "", "", `{"media":{"kind":"zzz"},"display":"x"}`, "", "invalid media kind")
}

@(test)
element_identity_precedence :: proc(t: ^testing.T) {
	m := max(u64)
	expect_schema(t, "", "", fmt.tprintf("%s,%s", elem(1, 0), elem(1, 0)), "", "duplicate element id")
	expect_schema(t, "", "", elem(m, 0), "", "element id space exhausted")
	expect_schema(t, "", "", fmt.tprintf("%s,%s,%s,%s", elem(1, 0), elem(2, 0), elem(1, 1), `{}`), "", "duplicate element id")
	expect_schema(t, "", "", fmt.tprintf("%s,%s", elem(1, 0), `{}`), "", "missing media")
	expect_schema(t, "", "", fmt.tprintf("%s,%s", elem(m, 0), elem(m, 0)), "", "element id space exhausted")
	expect_schema(t, "", "", fmt.tprintf("%s,%s,%s", elem(2, 0), elem(m, 1), elem(2, 2)), "", "element id space exhausted")
	expect_schema(t, "", "", fmt.tprintf("%s,%s,%s", elem(3, 0), elem(3, 1), elem(m, 2)), "", "duplicate element id")
	expect_schema(t, "", "", fmt.tprintf("%s,%s,%s", elem(3, 0), elem(4, 1), `{"media":1}`), "", "expected object")
	// Anchors and spans are wire data: repeated anchors are legal, M - 1 too.
	ok := fmt.tprintf("%s,%s,%s", elem(m - 1, 5), elem(0, 5), elem(9007199254740993, 9007199254740992))
	src := doc_with("", "", ok, "")
	expect_round_trip(t, src, src)
}

@(test)
canvas_failures_and_identity :: proc(t: ^testing.T) {
	cam := `"camera":{"panX":0,"panY":0,"zoom":1}`
	expect_schema(t, "", "", "", `1`, "expected object")
	expect_schema(t, "", "", "", `{}`, "missing camera")
	expect_schema(t, "", "", "", `{"camera":5}`, "expected object")
	expect_schema(t, "", "", "", `{"camera":{}}`, "missing panX")
	expect_schema(t, "", "", "", `{"camera":{"panX":0}}`, "missing panY")
	expect_schema(t, "", "", "", `{"camera":{"panX":0,"panY":0}}`, "missing zoom")
	expect_schema(t, "", "", "", `{"camera":{"panX":"a","panY":0,"zoom":1}}`, "expected number")
	expect_schema(t, "", "", "", `{"camera":{"panX":1e999,"panY":0,"zoom":1}}`, "number out of range")
	expect_schema(t, "", "", "", fmt.tprintf(`{{%s}}`, cam), "missing shapes")
	expect_schema(t, "", "", "", fmt.tprintf(`{{%s,"shapes":{{}}}}`, cam), "expected array")
	expect_schema(t, "", "", "", fmt.tprintf(`{{%s,"shapes":[]}}`, cam), "missing id")
	expect_schema(t, "", "", "", fmt.tprintf(`{{%s,"shapes":[],"id":1.5}}`, cam), "expected unsigned integer")
	expect_schema(t, "", "", "", fmt.tprintf(`{{%s,"shapes":[],"id":-1}}`, cam), "expected unsigned integer")
	expect_schema(t, "", "", "", fmt.tprintf(`{{%s,"shapes":[],"id":"x"}}`, cam), "expected unsigned integer")
	expect_schema(t, "", "", "", fmt.tprintf(`{{%s,"shapes":[],"id":1}}`, cam), "missing title")
	expect_schema(t, "", "", "", fmt.tprintf(`{{%s,"shapes":[],"id":1,"title":1}}`, cam), "expected string")
	// Shapes are read before the canvas id and title.
	expect_schema(t, "", "", "", fmt.tprintf(`{{%s,"shapes":[{{}}]}}`, cam), "missing kind")
	expect_schema(t, "", "", "", canvas_with(`{"kind":1}`), "expected object")
}

@(test)
shape_failures :: proc(t: ^testing.T) {
	cs :: proc(shape: string) -> string {
		return canvas_with(shape)
	}
	expect_schema(t, "", "", "", cs(`{}`), "missing kind")
	expect_schema(t, "", "", "", cs(`{"kind":1}`), "expected object")
	expect_schema(t, "", "", "", cs(`{"kind":{}}`), "missing kind")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":3}}`), "expected string")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"zzz"}}`), "unknown shape kind")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"rect"}}`), "missing a")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"rect","a":{"x":0,"y":0}}}`), "missing b")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"line","a":{"x":0}}}`), "missing y")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"arrow","a":{"x":"s","y":0}}}`), "expected number")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"ellipse","a":1}}`), "expected object")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"freehand"}}`), "missing points")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"freehand","points":{}}}`), "expected array")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"freehand","points":[{"x":0,"y":0},{"x":1}]}}`), "missing y")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"text"}}`), "missing origin")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"text","origin":{"x":0,"y":0}}}`), "missing w")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"text","origin":{"x":0,"y":0},"w":1}}`), "missing h")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"text","origin":{"x":0,"y":0},"w":1,"h":1}}`), "missing label")
	expect_schema(t, "", "", "", cs(`{"kind":{"kind":"text","origin":{"x":0,"y":0},"w":1,"h":1,"label":5}}`), "expected string")
	expect_schema(t, "", "", "", cs(rep(SHAPE_OK, `"id":1,`, ``)), "missing id")
	expect_schema(t, "", "", "", cs(rep(SHAPE_OK, `"id":1`, `"id":1.5`)), "expected unsigned integer")
	expect_schema(t, "", "", "", cs(rep(SHAPE_OK, `"stroke":{"r":0,"g":0,"b":0,"a":1},`, ``)), "missing stroke")
	expect_schema(t, "", "", "", cs(rep(SHAPE_OK, `"fill":null,`, ``)), "missing fill")
	expect_schema(t, "", "", "", cs(rep(SHAPE_OK, `"fill":null`, `"fill":{}`)), "missing r")
	expect_schema(t, "", "", "", cs(rep(SHAPE_OK, `"fill":null`, `"fill":5`)), "expected object")
	expect_schema(t, "", "", "", cs(rep(SHAPE_OK, `,"strokeWidth":1`, ``)), "missing strokeWidth")
	expect_schema(t, "", "", "", cs(rep(SHAPE_OK, `"r":0,"g":0`, `"r":-1e999,"g":0`)), "number out of range")
	// Shape failures are reported before a bad canvas id.
	expect_schema(t, "", "", "", `{"camera":{"panX":0,"panY":0,"zoom":1},"shapes":[{"kind":{"kind":"zzz"}}],"id":"x"}`, "unknown shape kind")
}

@(test)
canvas_ids_follow_restore_rules :: proc(t: ^testing.T) {
	m := U64_MAX
	dup3 := fmt.tprintf("%s,%s,%s,%s", shape_id("3"), shape_id("7"), shape_id("3"), shape_id("7"))
	expect_error(t, doc_with("", "", "", canvas_with(dup3)), .Schema, 0, "invalid canvas: DuplicateId(3)")
	dup_after_max := fmt.tprintf("%s,%s,%s", shape_id(m), shape_id("3"), shape_id("3"))
	expect_error(t, doc_with("", "", "", canvas_with(dup_after_max)), .Schema, 0, "invalid canvas: DuplicateId(3)")
	dup_zero := fmt.tprintf("%s,%s", shape_id("0"), shape_id("0"))
	expect_error(t, doc_with("", "", "", canvas_with(dup_zero)), .Schema, 0, "invalid canvas: DuplicateId(0)")
	dup_max := fmt.tprintf("%s,%s", shape_id(m), shape_id(m))
	expect_error(t, doc_with("", "", "", canvas_with(dup_max)), .Schema, 0, "invalid canvas: DuplicateId(18446744073709551615)")
	expect_error(t, doc_with("", "", "", canvas_with(shape_id(m))), .Schema, 0, "invalid canvas: IdSpaceExhausted")
	// The first repeated occurrence wins over a later one and over exhaustion.
	first := fmt.tprintf("%s,%s,%s,%s,%s", shape_id("9"), shape_id("5"), shape_id("5"), shape_id("9"), shape_id(m))
	expect_error(t, doc_with("", "", "", canvas_with(first)), .Schema, 0, "invalid canvas: DuplicateId(5)")
	// Separate canvases are independent and zero IDs and gaps survive.
	ok1 := canvas_with(fmt.tprintf("%s,%s", shape_id("0"), shape_id("18446744073709551614")))
	ok2 := canvas_with(fmt.tprintf("%s,%s", shape_id("0"), shape_id("4")))
	src := doc_with("", "", "", fmt.tprintf("%s,%s", ok1, ok2))
	doc: Doc_Envelope
	defer destroy(&doc)
	derr := decode(&doc, src)
	testing.expect_value(t, derr.code, Error.None)
	v := view(&doc)
	testing.expect_value(t, len(v.canvases), 2)
	testing.expect_value(t, drawing.next_shape_id(&v.canvases[0]), max(u64))
	testing.expect_value(t, drawing.next_shape_id(&v.canvases[1]), u64(5))
	// error_message with a duplicate ID renders into caller storage.
	buf: [64]u8
	text := error_message(Persist_Error{code = .Schema, message = DUPLICATE_PREFIX, duplicate_id = max(u64)}, &buf)
	testing.expect_value(t, text, "invalid canvas: DuplicateId(18446744073709551615)")
}

ALL_DOC :: `{"format":"emaki-doc-v1","docFormat":"","language":"","text":"abc","spans":[{"bold":null,"color":null,"fontSize":null,"from":0,"highlight":null,"inclusive":false,"italic":null,"strike":null,"to":0,"underline":null},{"bold":false,"color":{"a":0,"b":0,"g":0,"r":0},"fontSize":1,"from":5,"highlight":{"a":1,"b":1,"g":1,"r":1},"inclusive":true,"italic":true,"strike":false,"to":2,"underline":true}],"blocks":[{"align":"justify","background":{"a":0.5,"b":0.25,"g":0.125,"r":1},"headingLevel":6,"indent":-1.5,"line":2,"spaceAfter":4000,"spaceBefore":0},{"align":"left","background":null,"headingLevel":0,"indent":0,"line":10,"spaceAfter":0,"spaceBefore":0}],"elements":[{"anchor":0,"display":"inline","id":5,"media":{"alt":"","kind":"image","src":""},"metrics":{"ascent":0,"height":0,"width":0}},{"anchor":99,"display":"block","id":0,"media":{"durationMs":10,"kind":"video","playing":true,"positionMs":99,"poster":null,"src":"s"},"metrics":{"ascent":-1,"height":-2,"width":-3}},{"anchor":1,"display":"inline","id":18446744073709551614,"media":{"durationMs":0,"kind":"video","playing":false,"positionMs":18446744073709551615,"poster":"","src":""},"metrics":{"ascent":0.000000000000000000000000000000000000000000001,"height":340282350000000000000000000000000000000,"width":0.1}},{"anchor":18446744073709551615,"display":"block","id":9007199254740993,"media":{"canvasId":18446744073709551615,"kind":"canvas","title":""},"metrics":{"ascent":0,"height":0,"width":0}},{"anchor":2,"display":"block","id":7,"media":{"customKind":"","kind":"custom","payload":"\u0000\u001f"},"metrics":{"ascent":0,"height":0,"width":0}}],"canvases":[{"camera":{"panX":0.5,"panY":-0.25,"zoom":-0},"id":18446744073709551615,"shapes":[{"fill":{"a":0,"b":0,"g":0,"r":0},"id":0,"kind":{"kind":"freehand","points":[]},"stroke":{"a":1,"b":0,"g":0,"r":0},"strokeWidth":-3},{"fill":null,"id":4,"kind":{"kind":"freehand","points":[{"x":1,"y":1},{"x":1,"y":1}]},"stroke":{"a":1,"b":0,"g":0,"r":0},"strokeWidth":0},{"fill":null,"id":5,"kind":{"a":{"x":3,"y":4},"b":{"x":1,"y":2},"kind":"ellipse"},"stroke":{"a":1,"b":0,"g":0,"r":0},"strokeWidth":1},{"fill":null,"id":18446744073709551614,"kind":{"a":{"x":0,"y":0},"b":{"x":0,"y":0},"kind":"line"},"stroke":{"a":1,"b":0,"g":0,"r":0},"strokeWidth":1},{"fill":null,"id":6,"kind":{"a":{"x":-1,"y":-1},"b":{"x":1,"y":1},"kind":"arrow"},"stroke":{"a":1,"b":0,"g":0,"r":0},"strokeWidth":1},{"fill":null,"id":7,"kind":{"h":-2.5,"kind":"text","label":"日本\n\"x\"/` +
" " +
`","origin":{"x":0,"y":0},"w":-1},"stroke":{"a":1,"b":0,"g":0,"r":0},"strokeWidth":1}],"title":"絵\u0000"},{"camera":{"panX":0,"panY":0,"zoom":1},"id":0,"shapes":[],"title":""}]}`

@(test)
all_record_variants_round_trip :: proc(t: ^testing.T) {
	// ALL_DOC is canonical except for its escaped title NUL, which the writer
	// emits as a six byte escape too.
	expect_round_trip(t, ALL_DOC, ALL_DOC)
	doc: Doc_Envelope
	defer destroy(&doc)
	derr := decode(&doc, ALL_DOC)
	testing.expect_value(t, derr.code, Error.None)
	v := view(&doc)
	testing.expect_value(t, len(v.elements), 5)
	// Order is preserved, not sorted, and values are exact.
	testing.expect_value(t, v.elements[0].id, u64(5))
	testing.expect_value(t, v.elements[1].id, u64(0))
	testing.expect_value(t, v.elements[2].id, max(u64) - 1)
	testing.expect_value(t, v.elements[3].id, u64(9007199254740993))
	canvas_media, is_canvas := v.elements[3].media.(rich.Canvas)
	testing.expect(t, is_canvas)
	testing.expect_value(t, canvas_media.canvas_id, max(u64))
	video, is_video := v.elements[2].media.(rich.Video)
	testing.expect(t, is_video)
	testing.expect(t, video.poster.present)
	testing.expect_value(t, video.poster.value, "")
	testing.expect_value(t, video.position_ms, max(u64))
	custom, is_custom := v.elements[4].media.(rich.Custom)
	testing.expect(t, is_custom)
	testing.expect_value(t, custom.payload, "\x00\x1f")
	testing.expect_value(t, v.elements[2].metrics.ascent, transmute(f32)u32(1))
	testing.expect_value(t, transmute(u32)v.canvases[0].camera.zoom, u32(0x8000_0000))
	testing.expect_value(t, v.canvases[0].title, "絵\x00")
	testing.expect_value(t, len(v.spans), 2)
	testing.expect_value(t, v.spans[1].from, uint(5))
	testing.expect_value(t, v.spans[1].to, uint(2))
	testing.expect_value(t, len(v.blocks), 2)
	// Transient canvas state does not reach the output.
	enc1: Encoded
	defer encoded_destroy(&enc1)
	testing.expect_value(t, encode(&enc1, v).code, Error.None)
	v.canvases[0].tool = .Arrow
	v.canvases[0].selected_id = {true, 3}
	v.canvases[0].active_color = {0.25, 0.5, 0.75, 1}
	enc2: Encoded
	defer encoded_destroy(&enc2)
	testing.expect_value(t, encode(&enc2, view(&doc)).code, Error.None)
	testing.expect_value(t, json(&enc1), json(&enc2))
}

@(test)
restore_is_a_separate_transaction :: proc(t: ^testing.T) {
	doc: Doc_Envelope
	defer destroy(&doc)
	testing.expect_value(t, decode(&doc, CANON).code, Error.None)
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	testing.expect_value(t, restore_store(&store, &doc), rich.Error.None)
	testing.expect_value(t, len(rich.elements(&store)), 3)
	testing.expect_value(t, rich.next_id(&store), u64(4))
	testing.expect_value(t, len(rich.spans(&store)), 1)
	pb, found := rich.playback(&store, 2)
	testing.expect(t, found)
	testing.expect_value(t, pb.state, rich.Playback_State.Unloaded)
	_, found3 := rich.playback(&store, 3)
	testing.expect(t, !found3)
	destroy(&doc) // the store is independent
	video, is_video := rich.elements(&store)[1].media.(rich.Video)
	testing.expect(t, is_video)
	testing.expect_value(t, video.src, "v")
	testing.expect_value(t, video.position_ms, u64(30)) // persisted metadata survives

	// A zero envelope cannot be restored.
	zero: Doc_Envelope
	testing.expect_value(t, restore_store(&store, &zero), rich.Error.Invalid_Data)

	// Wire-only anomalies decode and encode but do not restore.
	bad_anchor := doc_with("", "", elem(1, 0), "")
	bad: Doc_Envelope
	defer destroy(&bad)
	testing.expect_value(t, decode(&bad, bad_anchor).code, Error.None)
	enc: Encoded
	defer encoded_destroy(&enc)
	testing.expect_value(t, encode(&enc, view(&bad)).code, Error.None)
	testing.expect_value(t, json(&enc), bad_anchor)
	testing.expect_value(t, restore_store(&store, &bad), rich.Error.Invalid_Data)
	testing.expect_value(t, len(rich.elements(&store)), 3) // the old store is kept
	span_bad := doc_with(`{"bold":null,"color":null,"fontSize":null,"from":2,"highlight":null,"inclusive":false,"italic":null,"strike":null,"to":1,"underline":null}`, "", "", "")
	testing.expect_value(t, decode(&bad, span_bad).code, Error.None)
	testing.expect_value(t, restore_store(&store, &bad), rich.Error.Invalid_Data)
}

@(test)
decoded_storage_is_independent_of_the_input :: proc(t: ^testing.T) {
	buf := make([]u8, len(CANON))
	defer delete(buf)
	copy(buf, CANON)
	doc: Doc_Envelope
	defer destroy(&doc)
	testing.expect_value(t, decode(&doc, string(buf)).code, Error.None)
	for i in 0 ..< len(buf) {
		buf[i] = 'X'
	}
	enc: Encoded
	defer encoded_destroy(&enc)
	testing.expect_value(t, encode(&enc, view(&doc)).code, Error.None)
	testing.expect_value(t, json(&enc), CANON)
	// Mutating the encoded bytes' source never reaches the decoded document.
	enc2: Encoded
	defer encoded_destroy(&enc2)
	testing.expect_value(t, encode(&enc2, view(&doc)).code, Error.None)
	testing.expect(t, raw_data(json(&enc)) != raw_data(json(&enc2)))
}

@(test)
decode_may_borrow_from_the_document_it_replaces :: proc(t: ^testing.T) {
	// A document whose text is itself a document: decode its own text.
	inner := MIN_DOC
	src := fmt.tprintf(
		`{{"format":"emaki-doc-v1","docFormat":"d","language":null,"text":"%s","spans":[],"blocks":[],"elements":[],"canvases":[]}}`,
		escape_quotes(inner),
	)
	doc: Doc_Envelope
	defer destroy(&doc)
	testing.expect_value(t, decode(&doc, src).code, Error.None)
	testing.expect_value(t, view(&doc).text, inner)
	testing.expect_value(t, decode(&doc, view(&doc).text).code, Error.None)
	testing.expect_value(t, view(&doc).doc_format, "rich")
	testing.expect_value(t, view(&doc).text, "")
}

escape_quotes :: proc(s: string) -> string {
	out, _ := strings.replace_all(s, `"`, `\"`, context.temp_allocator)
	return out
}

@(test)
failed_decode_preserves_the_live_document :: proc(t: ^testing.T) {
	doc: Doc_Envelope
	defer destroy(&doc)
	enc: Encoded
	defer encoded_destroy(&enc)
	testing.expect_value(t, decode(&doc, CANON).code, Error.None)
	testing.expect_value(t, encode(&enc, view(&doc)).code, Error.None)
	text_before := raw_data(view(&doc).text)
	elements_before := raw_data(view(&doc).elements)
	bytes_before := raw_data(json(&enc))
	bad := [?]string{"{", "{\"format\":1}", rep(CANON, "emaki-doc-v1", "x"), rep(CANON, `"kind":"rect"`, `"kind":"zzz"`), "\xff"}
	for src in bad {
		err := decode(&doc, src)
		testing.expect(t, err.code != .None, src)
		testing.expect(t, raw_data(view(&doc).text) == text_before)
		testing.expect(t, raw_data(view(&doc).elements) == elements_before)
		testing.expect_value(t, len(view(&doc).canvases), 1)
		testing.expect_value(t, encode(&enc, view(&doc)).code, Error.None)
	}
	_ = bytes_before
	// A fresh success replaces everything and the saved output stays independent.
	saved: Encoded
	defer encoded_destroy(&saved)
	testing.expect_value(t, encode(&saved, view(&doc)).code, Error.None)
	testing.expect_value(t, decode(&doc, MIN_DOC).code, Error.None)
	testing.expect_value(t, json(&saved), CANON)
	testing.expect_value(t, len(view(&doc).canvases), 0)
}

@(test)
lifecycle_and_reuse :: proc(t: ^testing.T) {
	doc: Doc_Envelope
	enc: Encoded
	// Zero owners are empty and safe.
	testing.expect_value(t, json(&enc), "")
	zv := view(&doc)
	testing.expect_value(t, len(zv.text), 0)
	testing.expect_value(t, len(zv.spans), 0)
	testing.expect_value(t, len(zv.canvases), 0)
	destroy(&doc)
	encoded_destroy(&enc)
	// Encode a zero view: the minimal document.
	testing.expect_value(t, encode(&enc, zv).code, Error.None)
	testing.expect_value(t, json(&enc), `{"format":"emaki-doc-v1","docFormat":"","language":null,"text":"","spans":[],"blocks":[],"elements":[],"canvases":[]}`)
	// A -> B -> destroy -> A again, with repeated destroys.
	testing.expect_value(t, decode(&doc, CANON).code, Error.None)
	testing.expect_value(t, decode(&doc, ALL_DOC).code, Error.None)
	testing.expect_value(t, len(view(&doc).elements), 5)
	testing.expect_value(t, encode(&enc, view(&doc)).code, Error.None)
	testing.expect_value(t, json(&enc), ALL_DOC)
	destroy(&doc)
	destroy(&doc)
	testing.expect(t, !doc.ready)
	testing.expect_value(t, decode(&doc, MIN_DOC).code, Error.None)
	testing.expect_value(t, encode(&enc, view(&doc)).code, Error.None)
	testing.expect_value(t, json(&enc), MIN_DOC)
	encoded_destroy(&enc)
	encoded_destroy(&enc)
	destroy(&doc)
}

// ---------------------------------------------------------------------------
// Export validation and non-finite lanes

@(test)
encode_rejects_unrepresentable_sources :: proc(t: ^testing.T) {
	enc: Encoded
	defer encoded_destroy(&enc)
	base := Doc_View {
		doc_format = "rich",
	}
	nil_media := []rich.Rich_Element{{id = 1}}
	v := base
	v.elements = nil_media
	testing.expect_value(t, encode(&enc, v).code, Error.Invalid_Data)
	img := rich.Media_Kind(rich.Image{})
	dup := []rich.Rich_Element{{id = 1, media = img}, {id = 2, media = img}, {id = 1, media = img}}
	v.elements = dup
	testing.expect_value(t, encode(&enc, v).code, Error.Invalid_Data)
	max_id := []rich.Rich_Element{{id = max(u64), media = img}}
	v.elements = max_id
	testing.expect_value(t, encode(&enc, v).code, Error.Invalid_Data)
	bad_display := []rich.Rich_Element{{id = 1, media = img, display = rich.Element_Display(9)}}
	v.elements = bad_display
	testing.expect_value(t, encode(&enc, v).code, Error.Invalid_Data)
	v.elements = nil
	unordered := []rich.Block_Entry{{line = 2}, {line = 1}}
	v.blocks = unordered
	testing.expect_value(t, encode(&enc, v).code, Error.Invalid_Data)
	repeated := []rich.Block_Entry{{line = 2}, {line = 2}}
	v.blocks = repeated
	testing.expect_value(t, encode(&enc, v).code, Error.Invalid_Data)
	bad_align := []rich.Block_Entry{{line = 1, layout = {align = rich.Block_Align(7)}}}
	v.blocks = bad_align
	testing.expect_value(t, encode(&enc, v).code, Error.Invalid_Data)
	v.blocks = nil
	v.text = "\xff"
	testing.expect_value(t, encode(&enc, v).code, Error.Invalid_Utf8)
	v.text = ""
	bad_image := []rich.Rich_Element{{id = 1, media = rich.Image{src = "\xc0"}}}
	v.elements = bad_image
	testing.expect_value(t, encode(&enc, v).code, Error.Invalid_Utf8)
	v.elements = nil
	uninit := []drawing.Canvas_Doc{{}}
	v.canvases = uninit
	testing.expect_value(t, encode(&enc, v).code, Error.Invalid_Data)
	testing.expect(t, !enc.ready) // every failure left the destination zero
}

@(test)
encode_maps_non_finite_lanes_to_zero_and_keeps_signed_zero :: proc(t: ^testing.T) {
	nan := transmute(f32)u32(0x7FC0_0000)
	inf := transmute(f32)u32(0x7F80_0000)
	ninf := transmute(f32)u32(0xFF80_0000)
	neg_zero := transmute(f32)u32(0x8000_0000)
	img := rich.Media_Kind(rich.Image{})
	els := []rich.Rich_Element{{id = 1, media = img, metrics = {nan, inf, ninf}}, {id = 2, media = img, metrics = {neg_zero, 0.5, 2}}}
	spans := []rich.Rich_Span{{font_size = {true, nan}, color = {true, {inf, ninf, neg_zero, 1}}}}
	v := Doc_View {
		spans    = spans,
		elements = els,
	}
	enc: Encoded
	defer encoded_destroy(&enc)
	testing.expect_value(t, encode(&enc, v).code, Error.None)
	out := json(&enc)
	testing.expect(t, strings.contains(out, `"metrics":{"ascent":0,"height":0,"width":0}`), out)
	testing.expect(t, strings.contains(out, `"metrics":{"ascent":2,"height":0.5,"width":-0}`), out)
	testing.expect(t, strings.contains(out, `"color":{"a":1,"b":-0,"g":0,"r":0}`), out)
	testing.expect(t, strings.contains(out, `"fontSize":0`), out)
	// The projection decodes (zero everywhere a lane was non-finite).
	back: Doc_Envelope
	defer destroy(&back)
	testing.expect_value(t, decode(&back, out).code, Error.None)
	testing.expect_value(t, transmute(u32)view(&back).elements[1].metrics.width, u32(0x8000_0000))
}

@(test)
live_canvas_export_ignores_transient_state :: proc(t: ^testing.T) {
	c: drawing.Canvas_Doc
	testing.expect_value(t, drawing.canvas_init(&c, 4, "ink"), drawing.Error.None)
	defer drawing.canvas_destroy(&c)
	id, err := drawing.add_shape(&c, drawing.Rect{{1, 2}, {3, 4}}, {})
	testing.expect_value(t, err, drawing.Error.None)
	testing.expect_value(t, id, u64(1))
	_, aerr := drawing.add_shape(&c, drawing.Text{origin = {5, 6}, w = 7, h = 8, label = "hi"}, {true, {0, 0, 0, 0}})
	testing.expect_value(t, aerr, drawing.Error.None)
	drawing.undo(&c)
	drawing.redo(&c)
	c.tool = .Line
	c.selected_id = {true, 2}
	// Encode the live owner directly through a one element view.
	view_docs := ([^]drawing.Canvas_Doc)(&c)[:1]
	v := Doc_View {
		doc_format = "rich",
		canvases   = view_docs,
	}
	enc: Encoded
	defer encoded_destroy(&enc)
	testing.expect_value(t, encode(&enc, v).code, Error.None)
	out := json(&enc)
	testing.expect(t, strings.contains(out, `"id":4`), out)
	testing.expect(t, strings.contains(out, `"title":"ink"`), out)
	testing.expect(t, !strings.contains(out, "tool"), out)
	testing.expect(t, !strings.contains(out, "select"), out)
	back: Doc_Envelope
	defer destroy(&back)
	testing.expect_value(t, decode(&back, out).code, Error.None)
	testing.expect_value(t, len(drawing.shapes(&view(&back).canvases[0])), 2)
}

// ---------------------------------------------------------------------------
// Resource limits

@(test)
nesting_depth_is_bounded_without_recursion :: proc(t: ^testing.T) {
	// The root object counts as one open container.
	build :: proc(arrays: int) -> string {
		sb: strings.Builder
		strings.builder_init(&sb, context.temp_allocator)
		strings.write_string(&sb, `{"unknown":`)
		for _ in 0 ..< arrays {
			strings.write_byte(&sb, '[')
		}
		for _ in 0 ..< arrays {
			strings.write_byte(&sb, ']')
		}
		strings.write_string(&sb, ",")
		strings.write_string(&sb, MIN_DOC[1:])
		return strings.to_string(sb)
	}
	// (127 arrays + the root object = 128 containers is covered by
	// accepted_nesting_at_the_limit.)
	// 128 arrays: the 129th container is refused at its opener.
	src := build(128)
	expect_error(t, src, .Limit_Exceeded, 11 + 127, "limit exceeded")
	// The very first object is accepted, a lone bracket run is bounded.
	hostile := make([]u8, 100000)
	defer delete(hostile)
	for i in 0 ..< len(hostile) {
		hostile[i] = '['
	}
	expect_error(t, string(hostile), .Limit_Exceeded, 128, "limit exceeded")
	for i in 0 ..< len(hostile) {
		hostile[i] = '{'
	}
	expect_error(t, string(hostile), .Syntax, 1, "expected string")
}

@(test)
accepted_nesting_at_the_limit :: proc(t: ^testing.T) {
	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	strings.write_string(&sb, `{"unknown":`)
	for _ in 0 ..< 127 {
		strings.write_byte(&sb, '[')
	}
	for _ in 0 ..< 127 {
		strings.write_byte(&sb, ']')
	}
	strings.write_string(&sb, ",")
	strings.write_string(&sb, MIN_DOC[1:])
	expect_round_trip(t, strings.to_string(sb), MIN_DOC)
}

@(test)
number_lexeme_and_value_budgets :: proc(t: ^testing.T) {
	digits :: proc(n: int) -> string {
		b := make([]u8, n, context.temp_allocator)
		for i in 0 ..< n {
			b[i] = '7'
		}
		return string(b)
	}
	ok1024 := fmt.tprintf(`{{"unknown":%s,%s`, digits(1024), MIN_DOC[1:])
	expect_round_trip(t, ok1024, MIN_DOC)
	over := fmt.tprintf(`{{"unknown":%s,%s`, digits(1025), MIN_DOC[1:])
	expect_error(t, over, .Limit_Exceeded, 11, "limit exceeded")
	frac := fmt.tprintf(`{{"unknown":0.%s,%s`, digits(1022), MIN_DOC[1:])
	expect_round_trip(t, frac, MIN_DOC)
	frac_over := fmt.tprintf(`{{"unknown":0.%s,%s`, digits(1023), MIN_DOC[1:])
	expect_error(t, frac_over, .Limit_Exceeded, 11, "limit exceeded")
	// A relevant number over the budget is also a budget failure, reported at
	// the number's first byte.
	marker :: `"spans":[{"from":`
	rel := rep(MIN_DOC, `"spans":[]`, fmt.tprintf(`%s%s}}]`, marker, digits(1025)))
	at := strings.index(rel, marker) + len(marker)
	expect_error(t, rel, .Limit_Exceeded, at, "limit exceeded")
}

@(test)
value_count_budget_is_inclusive :: proc(t: ^testing.T) {
	build :: proc(count: int) -> []u8 {
		b := make([]u8, 1 + 2 * count)
		b[0] = '['
		for i in 0 ..< count {
			b[1 + 2 * i] = '0'
			b[2 + 2 * i] = ','
		}
		b[2 * count] = ']'
		return b
	}
	// The array plus 999,999 elements is 1,000,000 values.
	ok := build(999_999)
	defer delete(ok)
	expect_error(t, string(ok), .Schema, 0, "expected object")
	over := build(1_000_000)
	defer delete(over)
	expect_error(t, string(over), .Limit_Exceeded, 1_999_999, "limit exceeded")
}

@(test)
input_size_budget :: proc(t: ^testing.T) {
	big := make([]u8, MAX_INPUT + 1)
	defer delete(big)
	for i in 0 ..< len(big) {
		big[i] = ' '
	}
	expect_error(t, string(big), .Limit_Exceeded, 0, "limit exceeded")
	// At the limit the budget passes and the document is merely invalid.
	expect_error(t, string(big[:MAX_INPUT]), .Syntax, MAX_INPUT, "expected JSON value")
}

@(test)
export_budgets :: proc(t: ^testing.T) {
	enc: Encoded
	defer encoded_destroy(&enc)
	// 50,000 spans emit 21 values each: over the 1,000,000 value budget.
	spans := make([]rich.Rich_Span, 50_000)
	defer delete(spans)
	testing.expect_value(t, encode(&enc, Doc_View{spans = spans}).code, Error.Limit_Exceeded)
	// 40 MiB of control characters expand six-fold past the output budget.
	text := make([]u8, 40 * 1024 * 1024)
	defer delete(text)
	for i in 0 ..< len(text) {
		text[i] = 0x01
	}
	err := encode(&enc, Doc_View{text = string(text)})
	testing.expect_value(t, err.code, Error.Limit_Exceeded)
	testing.expect(t, !enc.ready)
	// Just below the budget passes: 10 MiB of controls is 60 MiB of output.
	ok := encode(&enc, Doc_View{text = string(text[:10 * 1024 * 1024])})
	testing.expect_value(t, ok.code, Error.None)
	testing.expect_value(t, len(json(&enc)) > 60 * 1024 * 1024, true)
	back: Doc_Envelope
	defer destroy(&back)
	testing.expect_value(t, decode(&back, json(&enc)).code, Error.None)
	testing.expect_value(t, len(view(&back).text), 10 * 1024 * 1024)
}

// ---------------------------------------------------------------------------
// Allocation failure sweeps

@(test)
decode_fails_each_allocation_without_touching_the_destination :: proc(t: ^testing.T) {
	keep: Doc_Envelope
	defer destroy(&keep)
	seed := rep(MIN_DOC, `"text":""`, `"text":"seed"`)
	testing.expect_value(t, decode(&keep, seed).code, Error.None)
	fs := Fail_State {
		backing = context.allocator,
	}
	a := fail_allocator(&fs)
	reached := false
	for n in 1 ..= 600 {
		text_before := raw_data(view(&keep).text)
		arm(&fs, n)
		err := decode(&keep, CANON, a)
		disarm(&fs)
		if err.code == .None {
			reached = true
			testing.expect_value(t, view(&keep).doc_format, "rich")
			break
		}
		testing.expect_value(t, err.code, Error.Out_Of_Memory)
		testing.expect(t, raw_data(view(&keep).text) == text_before)
		testing.expect_value(t, view(&keep).text, "seed")
	}
	testing.expect(t, reached, "decode never completed within the sweep")
	// Retry with the working allocator and replace across allocators.
	testing.expect_value(t, decode(&keep, MIN_DOC).code, Error.None)
	testing.expect_value(t, decode(&keep, ALL_DOC, a).code, Error.None)
	testing.expect_value(t, decode(&keep, CANON).code, Error.None)
}

@(test)
decode_all_variants_sweep :: proc(t: ^testing.T) {
	fs := Fail_State {
		backing = context.allocator,
	}
	a := fail_allocator(&fs)
	reached := false
	for n in 1 ..= 900 {
		doc: Doc_Envelope
		arm(&fs, n)
		err := decode(&doc, ALL_DOC, a)
		disarm(&fs)
		if err.code == .None {
			reached = true
			destroy(&doc)
			break
		}
		testing.expect_value(t, err.code, Error.Out_Of_Memory)
		testing.expect(t, !doc.ready)
	}
	testing.expect(t, reached)
}

@(test)
encode_fails_each_allocation_without_touching_the_destination :: proc(t: ^testing.T) {
	doc: Doc_Envelope
	defer destroy(&doc)
	testing.expect_value(t, decode(&doc, ALL_DOC).code, Error.None)
	out: Encoded
	defer encoded_destroy(&out)
	testing.expect_value(t, encode(&out, view(&doc)).code, Error.None)
	fs := Fail_State {
		backing = context.allocator,
	}
	a := fail_allocator(&fs)
	reached := false
	for n in 1 ..= 20 {
		before := raw_data(json(&out))
		arm(&fs, n)
		err := encode(&out, view(&doc), a)
		disarm(&fs)
		if err.code == .None {
			reached = true
			break
		}
		testing.expect_value(t, err.code, Error.Out_Of_Memory)
		testing.expect(t, raw_data(json(&out)) == before)
		testing.expect_value(t, json(&out), ALL_DOC)
	}
	testing.expect(t, reached)
	testing.expect_value(t, json(&out), ALL_DOC)
}

@(test)
independent_owners_release_in_either_order :: proc(t: ^testing.T) {
	doc: Doc_Envelope
	enc: Encoded
	testing.expect_value(t, decode(&doc, CANON).code, Error.None)
	testing.expect_value(t, encode(&enc, view(&doc)).code, Error.None)
	encoded_destroy(&enc)
	destroy(&doc)
	testing.expect_value(t, decode(&doc, CANON).code, Error.None)
	testing.expect_value(t, encode(&enc, view(&doc)).code, Error.None)
	destroy(&doc)
	testing.expect_value(t, json(&enc), CANON)
	encoded_destroy(&enc)
}
