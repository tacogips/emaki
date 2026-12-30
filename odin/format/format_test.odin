#+test
#+private
package emaki_format

import "base:runtime"
import "core:strings"
import "core:testing"
import highlight "../highlight"

ALL_LANGS :: [5]highlight.Language_Id{.PlainText, .Json, .Rust, .Markdown, .TypeScript}

// Fails the allocation or resize with ordinal `fail_at` (zero based) and
// forwards every other request. Frees always pass through.
Fail_Allocator :: struct {
	calls:    int,
	fail_at:  int,
	failures: int,
	backing:  runtime.Allocator,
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
	fa := (^Fail_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		ordinal := fa.calls
		fa.calls += 1
		if ordinal == fa.fail_at {
			fa.failures += 1
			return nil, .Out_Of_Memory
		}
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(fa: ^Fail_Allocator) -> runtime.Allocator {
	return runtime.Allocator{procedure = fail_proc, data = fa}
}

run_format :: proc(
	lang: highlight.Language_Id,
	text: string,
	checked: bool,
	allocator: runtime.Allocator,
) -> (
	Output,
	Diagnostic,
) {
	if checked {
		return format_document_checked(lang, text, allocator)
	}
	return format_document(lang, text, allocator)
}

expect_fmt :: proc(
	t: ^testing.T,
	lang: highlight.Language_Id,
	input, want: string,
	checked := true,
	loc := #caller_location,
) {
	out, d := run_format(lang, input, checked, context.allocator)
	defer output_destroy(&out)
	testing.expect_value(t, d.status, Status.None, loc = loc)
	testing.expect_value(t, d.offset, uint(0), loc = loc)
	testing.expect_value(t, d.message, "", loc = loc)
	testing.expect_value(t, output_string(&out), want, loc = loc)
}

expect_json_error :: proc(t: ^testing.T, input: string, offset: uint, loc := #caller_location) {
	out, d := format_document_checked(.Json, input, context.allocator)
	defer output_destroy(&out)
	testing.expect_value(t, d.status, Status.Invalid_Json, loc = loc)
	testing.expect_value(t, d.offset, offset, loc = loc)
	testing.expect(t, d.message != "", "message", loc = loc)
	testing.expect_value(t, len(out.data), 0, loc = loc)
}

// ---------------------------------------------------------------------------
// PlainText

@(test)
plain_cases :: proc(t: ^testing.T) {
	expect_fmt(t, .PlainText, "", "")
	expect_fmt(t, .PlainText, " \t ", "")
	expect_fmt(t, .PlainText, "\n\n\n", "\n\n\n")
	expect_fmt(t, .PlainText, "a \r\nb\t\n", "a \r\nb\n")
	expect_fmt(t, .PlainText, "a\x00 \n", "a\x00\n")
	expect_fmt(t, .PlainText, "é \t\n  x", "é\n  x")
	expect_fmt(t, .PlainText, "a\r", "a\r")
	expect_fmt(t, .PlainText, "\u00a0 \n", "\u00a0\n") // only ASCII space and tab
	expect_fmt(t, .PlainText, "x  ", "x", false)
}

// ---------------------------------------------------------------------------
// Rust and TypeScript

@(test)
code_cases :: proc(t: ^testing.T) {
	for lang in ([2]highlight.Language_Id{.Rust, .TypeScript}) {
		expect_fmt(t, lang, "", "")
		expect_fmt(t, lang, "\n", "\n")
		expect_fmt(t, lang, "{\nx\n}\n", "{\n    x\n}\n")
		expect_fmt(t, lang, "}{\n", "}{\n")
		expect_fmt(t, lang, "{\n[\n)]}\nx", "{\n    [\n)]}\nx")
		expect_fmt(t, lang, "\u00a0 x\u3000\n", "x\n")
		expect_fmt(t, lang, "\u2028x\u205f", "x")
		expect_fmt(t, lang, "{\r\nx\r\n}\r\n", "{\n    x\n}\n")
		expect_fmt(t, lang, "s = \"a\\\"{\";\ny\n", "s = \"a\\\"{\";\ny\n")
		expect_fmt(t, lang, "f(x) // {\ny\n", "f(x) // {\ny\n")
		expect_fmt(t, lang, "u = \"http://{\";\ny", "u = \"http://{\";\ny")
		expect_fmt(t, lang, "c = '{';\ny", "c = '{';\ny")
		expect_fmt(t, lang, "a\n\n\n", "a\n\n")
		expect_fmt(t, lang, "\n\nfn f() {\n\nx\n}", "\n\nfn f() {\n\n    x\n}")
		expect_fmt(t, lang, "a\r", "a")
		expect_fmt(t, lang, "((\nx\n))\n", "((\n        x\n))\n")
	}
}

@(test)
code_level_never_negative :: proc(t: ^testing.T) {
	// More closers than openers, repeatedly: level saturates at zero, no
	// per-character clamping inside a row.
	expect_fmt(t, .Rust, "}}}\n{\nx\n", "}}}\n{\n    x\n")
	expect_fmt(t, .Rust, "a)}\n{\nx\n", "a)}\n{\n    x\n")
}

@(test)
code_leading_closers_count_once :: proc(t: ^testing.T) {
	// "}" leading then a later "{": next level = max(0, 1 + 1 - 1) = 1.
	expect_fmt(t, .Rust, "{\n} else {\nx\n}\n", "{\n} else {\n    x\n}\n")
}

// ---------------------------------------------------------------------------
// Markdown

@(test)
markdown_cases :: proc(t: ^testing.T) {
	expect_fmt(t, .Markdown, "", "")
	expect_fmt(t, .Markdown, "a  \n\n\n b\n", "a\n\n b\n")
	expect_fmt(t, .Markdown, "\n\nx", "\nx")
	expect_fmt(t, .Markdown, "a\t\t\n", "a\n")
	expect_fmt(t, .Markdown, "a\rb  \n", "a\rb\n")
	expect_fmt(t, .Markdown, "```  \ncode \n```", "```\ncode\n```")
	expect_fmt(t, .Markdown, "a  \nb", "a\nb")
	expect_fmt(t, .Markdown, "a\r\n\r\n\r\nb\r\n", "a\n\nb\n")
	expect_fmt(t, .Markdown, "\n\n\n", "\n")
	expect_fmt(t, .Markdown, "  lead  \n", "  lead\n")
	expect_fmt(t, .Markdown, "\u00a0 \n", "\u00a0\n")
}

// ---------------------------------------------------------------------------
// JSON

@(test)
json_checked_success :: proc(t: ^testing.T) {
	expect_fmt(t, .Json, "1", "1\n")
	expect_fmt(t, .Json, " -0.50E+03 ", "-0.50E+03\n")
	expect_fmt(t, .Json, "[{},[]]", "[\n  {},\n  []\n]\n")
	expect_fmt(t, .Json, "[ \n ]", "[]\n")
	expect_fmt(t, .Json, "{ }", "{}\n")
	expect_fmt(t, .Json, "{\"a\":1,\"b\":[true,null]}", "{\n  \"a\": 1,\n  \"b\": [\n    true,\n    null\n  ]\n}\n")
	expect_fmt(t, .Json, "{\"a\":1,\"a\":2}", "{\n  \"a\": 1,\n  \"a\": 2\n}\n")
	expect_fmt(t, .Json, "\"a,b:{c}[d]\"", "\"a,b:{c}[d]\"\n")
	expect_fmt(t, .Json, "[\"a\\\\\", 1]", "[\n  \"a\\\\\",\n  1\n]\n")
	expect_fmt(t, .Json, "{\"k\":\"v\\\"x\"}", "{\n  \"k\": \"v\\\"x\"\n}\n")
	expect_fmt(t, .Json, "[\"😀\",\"\\uD800\",\"\\u00e9\"]", "[\n  \"😀\",\n  \"\\uD800\",\n  \"\\u00e9\"\n]\n")
	expect_fmt(t, .Json, "\"\xef\xbf\xbd\"", "\"\xef\xbf\xbd\"\n")
	expect_fmt(t, .Json, "\t{\"a\" :\r\n[ ] }\n", "{\n  \"a\": []\n}\n")
	expect_fmt(t, .Json, "true", "true\n")
	expect_fmt(t, .Json, "[0,-0,1e5,2E-3,0.1]", "[\n  0,\n  -0,\n  1e5,\n  2E-3,\n  0.1\n]\n")
}

@(test)
json_checked_failure_offsets :: proc(t: ^testing.T) {
	expect_json_error(t, "", 0)
	expect_json_error(t, "01", 1)
	expect_json_error(t, "1.", 2)
	expect_json_error(t, "1e+", 3)
	expect_json_error(t, "truX", 3)
	expect_json_error(t, "[1,]", 3)
	expect_json_error(t, "{\"a\":1,}", 7)
	expect_json_error(t, "\"é\"x", 4)
	expect_json_error(t, "\"\\q\"", 2)
	expect_json_error(t, "\"\\u12Z4\"", 5)
	expect_json_error(t, "\"a\nb\"", 2) // raw control
	expect_json_error(t, "{\"a\" 1}", 5) // missing colon
	expect_json_error(t, "[1}", 2) // mismatched closer
	expect_json_error(t, "{\"a\":1]", 6)
	expect_json_error(t, "\"abc", 4) // truncated string
	expect_json_error(t, "\"abc\\", 5) // dangling backslash
	expect_json_error(t, "1 2", 2)
	expect_json_error(t, "[", 1)
	expect_json_error(t, "[1 2]", 3)
	expect_json_error(t, "{1:2}", 1)
	expect_json_error(t, "-", 1)
	expect_json_error(t, "falsex", 5)
	expect_json_error(t, "\x0c1", 0) // form feed is not JSON whitespace
	expect_json_error(t, "[\"é\", x]", 7)
}

@(test)
json_unchecked_layout_and_fallback :: proc(t: ^testing.T) {
	expect_fmt(t, .Json, "\"abc", "\"abc", false) // open string: plain trim
	expect_fmt(t, .Json, "[1, \n", "[1,\n", false) // unfinished array
	expect_fmt(t, .Json, "[}", "[\n  \n}\n", false) // mismatched pair still lays out
	expect_fmt(t, .Json, "]", "\n]\n", false) // stray closer saturates at zero
	expect_fmt(t, .Json, "[\x0c1]", "[\n  1\n]\n", false)
	expect_fmt(t, .Json, "  ", "", false)
	expect_fmt(t, .Json, "1,", "1,\n", false)
	expect_fmt(t, .Json, "\"a\\", "\"a\\", false)
	// Unchecked output of valid JSON equals checked output.
	expect_fmt(t, .Json, "{\"a\":[1,{}]}", "{\n  \"a\": [\n    1,\n    {}\n  ]\n}\n", false)
}

@(test)
json_valid_is_stable_and_revalidates :: proc(t: ^testing.T) {
	inputs := []string {
		"{\"b\":1,\"a\":[true,{\"k\":\"v\"}]}",
		"[[],{},[[]],{\"x\":{}}]",
		" [ 1 , \"a b\" , null ] ",
		"\"just a string\"",
	}
	for input in inputs {
		once, d1 := format_document_checked(.Json, input, context.allocator)
		testing.expect_value(t, d1.status, Status.None)
		twice, d2 := format_document_checked(.Json, output_string(&once), context.allocator)
		testing.expect_value(t, d2.status, Status.None)
		testing.expect_value(t, output_string(&twice), output_string(&once))
		output_destroy(&once)
		output_destroy(&twice)
	}
}

// ---------------------------------------------------------------------------
// UTF-8

@(test)
malformed_utf8_every_mode :: proc(t: ^testing.T) {
	Case :: struct {
		text:   string,
		offset: uint,
	}
	cases := []Case {
		{"\xc3", 0},
		{"a\x80", 1},
		{"\xc0\x80", 0},
		{"\xe0\x80\x80", 0},
		{"\xed\xa0\x80", 0},
		{"\xf4\x90\x80\x80", 0},
		{"\xf8\x88\x80\x80\x80", 0},
		{"ab\xe2\x82", 2},
		{"é\xe2\x82x", 2},
		{"\xff", 0},
	}
	for c in cases {
		for lang in ALL_LANGS {
			for checked in ([2]bool{false, true}) {
				out, d := run_format(lang, c.text, checked, context.allocator)
				testing.expect_value(t, d.status, Status.Invalid_Utf8)
				testing.expect_value(t, d.offset, c.offset)
				testing.expect_value(t, len(out.data), 0)
				output_destroy(&out)
			}
		}
	}
}

@(test)
valid_replacement_character_is_content :: proc(t: ^testing.T) {
	for lang in ALL_LANGS {
		out, d := format_document(lang, "a\xef\xbf\xbd \n", context.allocator)
		testing.expect_value(t, d.status, Status.None)
		testing.expect(t, strings.contains(output_string(&out), "a\xef\xbf\xbd"), "U+FFFD kept")
		output_destroy(&out)
	}
}

@(test)
utf8_validator_accepts_boundaries :: proc(t: ^testing.T) {
	valid := []string{"\u007f", "\u0080", "\u07ff", "\u0800", "\ud7ff", "\ue000", "\uffff", "\U00010000", "\U0010ffff"}
	for s in valid {
		_, ok := utf8_first_invalid(s)
		testing.expect(t, ok, s)
	}
}

// ---------------------------------------------------------------------------
// Resources and ownership

@(test)
deep_incomplete_json_does_not_recurse :: proc(t: ^testing.T) {
	deep := strings.repeat("[", 200_000)
	defer delete(deep)
	out, d := format_document_checked(.Json, deep, context.allocator)
	testing.expect_value(t, d.status, Status.Invalid_Json)
	testing.expect_value(t, d.offset, uint(200_000))
	output_destroy(&out)

	out2, d2 := format_document(.Json, deep, context.allocator) // falls back to plain trim
	testing.expect_value(t, d2.status, Status.None)
	testing.expect_value(t, output_string(&out2), deep)
	output_destroy(&out2)

	braces := strings.repeat("{\"a\":", 100_000)
	defer delete(braces)
	out3, d3 := format_document_checked(.Json, braces, context.allocator)
	testing.expect_value(t, d3.status, Status.Invalid_Json)
	testing.expect_value(t, d3.offset, uint(500_000))
	output_destroy(&out3)
}

@(test)
deep_valid_json_is_formatted :: proc(t: ^testing.T) {
	depth :: 1500
	open := strings.repeat("[", depth)
	defer delete(open)
	close := strings.repeat("]", depth)
	defer delete(close)
	input := strings.concatenate({open, close})
	defer delete(input)
	once, d1 := format_document_checked(.Json, input, context.allocator)
	defer output_destroy(&once)
	testing.expect_value(t, d1.status, Status.None)
	got := output_string(&once)
	testing.expect(t, strings.has_prefix(got, "[\n  [\n    ["), "prefix")
	// Innermost pair is compact: depth - 1 openers, one "[]", depth - 1 closers.
	testing.expect(t, strings.contains(got, "[]\n"), "compact innermost")
	twice, d2 := format_document_checked(.Json, got, context.allocator)
	defer output_destroy(&twice)
	testing.expect_value(t, d2.status, Status.None)
	testing.expect_value(t, output_string(&twice), got)
}

@(test)
allocation_failure_rolls_back_every_step :: proc(t: ^testing.T) {
	input := "{\"a\":[1,{\"b\":[[],[[]]]}],\"c\":\"x\"}"
	want, wd := format_document_checked(.Json, input, context.allocator)
	defer output_destroy(&want)
	testing.expect_value(t, wd.status, Status.None)

	for lang in ALL_LANGS {
		reference, rd := format_document_checked(lang, input, context.allocator)
		testing.expect_value(t, rd.status, Status.None)
		succeeded := false
		failures := 0
		for n in 0 ..< 64 {
			fa := Fail_Allocator {
				fail_at = n,
				backing = context.allocator,
			}
			out, d := format_document_checked(lang, input, fail_allocator(&fa))
			if d.status == .None {
				testing.expect_value(t, output_string(&out), output_string(&reference))
				output_destroy(&out)
				output_destroy(&out) // second destroy is safe
				succeeded = true
				break
			}
			failures += 1
			testing.expect_value(t, d.status, Status.Out_Of_Memory)
			testing.expect_value(t, d.offset, uint(0))
			testing.expect_value(t, len(out.data), 0)
			testing.expect_value(t, fa.failures, 1)
			output_destroy(&out)
		}
		testing.expect(t, succeeded, "a later attempt succeeds")
		testing.expect(t, failures >= 1, "some allocation was exercised")
		output_destroy(&reference)
	}
}

@(test)
json_stack_growth_failures_are_reported :: proc(t: ^testing.T) {
	// Deep nesting needs one frame-bit allocation, then the output buffer, so
	// exactly two allocation sites fail in turn (no growth resizes exist).
	// Keep fixture ownership separate from the allocations under test.
	buf: [600]u8
	for &b, i in buf {
		b = '[' if i < len(buf) / 2 else ']'
	}
	input := string(buf[:])
	succeeded := false
	failures := 0
	for n in 0 ..< 32 {
		fa := Fail_Allocator {
			fail_at = n,
			backing = context.allocator,
		}
		out, d := format_document_checked(.Json, input, fail_allocator(&fa))
		if d.status == .None {
			succeeded = true
			output_destroy(&out)
			break
		}
		failures += 1
		testing.expect_value(t, d.status, Status.Out_Of_Memory)
		testing.expect_value(t, len(out.data), 0)
	}
	testing.expect(t, succeeded, "all allocation sites exercised")
	testing.expect_value(t, failures, 2)
}

// Records every allocation request size and forwards to the backing allocator.
Size_Allocator :: struct {
	sizes:   [16]int,
	count:   int,
	resizes: int,
	backing: runtime.Allocator,
}

size_proc :: proc(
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
	sa := (^Size_Allocator)(data)
	#partial switch mode {
	case .Resize, .Resize_Non_Zeroed:
		sa.resizes += 1
		fallthrough
	case .Alloc, .Alloc_Non_Zeroed:
		if sa.count < len(sa.sizes) {
			sa.sizes[sa.count] = size
		}
		sa.count += 1
	}
	return sa.backing.procedure(sa.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
validator_temporary_allocation_is_one_exact_bit_store :: proc(t: ^testing.T) {
	// Scalars and empty containers need no scratch at all.
	for input in ([]string{"1", "\"s\"", "null", " true ", "", "bad", "[]", "{ }", "[ \n\t\r]", "[]x"}) {
		sa := Size_Allocator {
			backing = context.allocator,
		}
		d := validate_json(input, runtime.Allocator{procedure = size_proc, data = &sa})
		_ = d
		testing.expect_value(t, sa.count, 0)
	}

	// Otherwise exactly one allocation of ceil(frames / 8) bytes, where frames
	// measures maximum nonempty nesting, with no resize whatever the
	// nesting shape; it is released (the test runner's tracker flags a leak).
	Case :: struct {
		input:   string,
		openers: int,
	}
	cases := [?]Case {
		{"[1]", 1},
		{"[[],[]]", 1}, // empty inner containers push nothing
		{"{\"a\":{}}", 1},
		{"{\"a\":[1,{\"b\":[[],[[]]]}],\"c\":\"x\"}", 5},
		{"[[[[[[[[1]]]]]]]]", 8},
		{"[[[[[[[[[1]]]]]]]]]", 9},
		{"[1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17]", 1},
		{"[\"[[[[\"]", 1}, // quoted openers do not push
		{"[[1],[2],[3],[4],[5],[6],[7],[8],[9]]", 2},
		{"[\"\\\"[[[[[[[[[[\",[1]]", 2}, // escaped quote keeps the brackets in the string
	}
	for c in cases {
		testing.expect_value(t, max_frames(c.input), uint(c.openers))
		sa := Size_Allocator {
			backing = context.allocator,
		}
		d := validate_json(c.input, runtime.Allocator{procedure = size_proc, data = &sa})
		testing.expect_value(t, d.status, Status.None)
		testing.expect_value(t, sa.count, 1)
		testing.expect_value(t, sa.resizes, 0)
		testing.expect_value(t, sa.sizes[0], (c.openers + 7) / 8)
		testing.expect_value(t, int(frames_bytes_for(c.input)), (c.openers + 7) / 8)
	}

	// Depth never exceeds the pre-counted bound, even on failing deep input.
	deep := strings.repeat("[", 100_000)
	defer delete(deep)
	sa := Size_Allocator {
		backing = context.allocator,
	}
	d := validate_json(deep, runtime.Allocator{procedure = size_proc, data = &sa})
	testing.expect_value(t, d.status, Status.Invalid_Json)
	testing.expect_value(t, sa.count, 1)
	testing.expect_value(t, sa.sizes[0], 12_500)
}

@(test)
frames_stack_mixes_objects_and_arrays_across_byte_boundaries :: proc(t: ^testing.T) {
	// 20 alternating containers cross two byte boundaries; closers must match
	// the opener kind at every level or validation fails at that byte.
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	closers := strings.builder_make()
	defer strings.builder_destroy(&closers)
	for i in 0 ..< 20 {
		if i % 3 == 0 {
			strings.write_string(&b, "{\"k\":")
			strings.write_byte(&closers, '}')
		} else {
			strings.write_byte(&b, '[')
			strings.write_byte(&closers, ']')
		}
	}
	strings.write_string(&b, "0")
	cs := strings.to_string(closers)
	for i := len(cs) - 1; i >= 0; i -= 1 {
		strings.write_byte(&b, cs[i])
	}
	valid := strings.clone(strings.to_string(b))
	defer delete(valid)
	testing.expect_value(t, validate_json(valid, context.allocator).status, Status.None)

	// Swap one closer for the wrong kind at each depth.
	for k in 0 ..< 20 {
		bytes := transmute([]u8)strings.clone(valid)
		defer delete(bytes)
		pos := len(bytes) - 1 - k // k-th closer from the end
		bytes[pos] = ']' if bytes[pos] == '}' else '}'
		d := validate_json(string(bytes), context.allocator)
		testing.expect_value(t, d.status, Status.Invalid_Json)
		testing.expect_value(t, d.offset, uint(pos))
	}
}

@(test)
failed_reformat_keeps_borrowed_previous_owner :: proc(t: ^testing.T) {
	first, d1 := format_document_checked(.Json, "{\"a\":1}", context.allocator)
	defer output_destroy(&first)
	testing.expect_value(t, d1.status, Status.None)
	snapshot := strings.clone(output_string(&first))
	defer delete(snapshot)

	fa := Fail_Allocator {
		fail_at = 0,
		backing = context.allocator,
	}
	second, d2 := format_document_checked(.Json, output_string(&first), fail_allocator(&fa))
	testing.expect_value(t, d2.status, Status.Out_Of_Memory)
	testing.expect_value(t, len(second.data), 0)
	testing.expect_value(t, output_string(&first), snapshot)

	retry, d3 := format_document_checked(.Json, output_string(&first), context.allocator)
	defer output_destroy(&retry)
	testing.expect_value(t, d3.status, Status.None)
	testing.expect_value(t, output_string(&retry), snapshot)
	output_destroy(&second)
}

@(test)
invalid_input_leaves_previous_owner_alone :: proc(t: ^testing.T) {
	first, _ := format_document_checked(.Json, "[1]", context.allocator)
	defer output_destroy(&first)
	bad, d := format_document_checked(.Json, "[1,]", context.allocator)
	testing.expect_value(t, d.status, Status.Invalid_Json)
	testing.expect_value(t, len(bad.data), 0)
	testing.expect_value(t, output_string(&first), "[\n  1\n]\n")
}

@(test)
empty_success_needs_no_allocation :: proc(t: ^testing.T) {
	fa := Fail_Allocator {
		fail_at = 0,
		backing = context.allocator,
	}
	for lang in ([4]highlight.Language_Id{.PlainText, .Rust, .Markdown, .TypeScript}) {
		out, d := format_document(lang, "", fail_allocator(&fa))
		testing.expect_value(t, d.status, Status.None)
		testing.expect_value(t, len(out.data), 0)
		output_destroy(&out)
	}
	testing.expect_value(t, fa.calls, 0)
}

@(test)
sink_overflow_is_checked :: proc(t: ^testing.T) {
	s := Sink {
		total = uint(max(int)) - 1,
	}
	testing.expect(t, !sink_str(&s, "ab"), "write past max(int) fails")
	testing.expect_value(t, s.status, Status.Overflow)

	s2 := Sink{}
	testing.expect(t, !sink_indent(&s2, max(uint) / 2, 4), "product overflow fails")
	testing.expect_value(t, s2.status, Status.Overflow)

	s3 := Sink {
		total = uint(max(int)) - 3,
	}
	testing.expect(t, !sink_spaces(&s3, 4), "indent past max(int) fails")
	testing.expect_value(t, s3.status, Status.Overflow)

	s4 := Sink{}
	testing.expect(t, sink_spaces(&s4, 1 << 40), "counting a huge indent is O(1)")
	testing.expect_value(t, s4.total, uint(1) << 40)
}

@(test)
checked_agrees_with_unchecked_off_json :: proc(t: ^testing.T) {
	samples := []string{"", "a  \n\n\nb", "{\nx\n}\n", "x \r\n\ty\t\n", "}{ // {\n"}
	for lang in ([4]highlight.Language_Id{.PlainText, .Rust, .Markdown, .TypeScript}) {
		for s in samples {
			a, da := format_document(lang, s, context.allocator)
			b, db := format_document_checked(lang, s, context.allocator)
			testing.expect_value(t, da.status, Status.None)
			testing.expect_value(t, db.status, Status.None)
			testing.expect_value(t, output_string(&a), output_string(&b))
			output_destroy(&a)
			output_destroy(&b)
		}
	}
}

@(test)
output_owner_is_independent_of_source :: proc(t: ^testing.T) {
	src := strings.clone("abc")
	out, d := format_document(.PlainText, src, context.allocator)
	testing.expect_value(t, d.status, Status.None)
	delete(src)
	testing.expect_value(t, output_string(&out), "abc")
	output_destroy(&out)
	testing.expect_value(t, len(out.data), 0)
}

@(test)
repeated_formatting_preserves_reference_line_rules :: proc(t: ^testing.T) {
	for lang in ([2]highlight.Language_Id{.Rust, .TypeScript}) {
		expect_fmt(t, lang, "a\n\n\n\n", "a\n\n\n")
		expect_fmt(t, lang, "a\n\n\n", "a\n\n")
		expect_fmt(t, lang, "a\n\n", "a\n")
		expect_fmt(t, lang, "a\n", "a\n")
	}
	expect_fmt(t, .Markdown, "a\n\n\n\n", "a\n")
	expect_fmt(t, .Markdown, "x\r \n", "x\r\n")
	expect_fmt(t, .Markdown, "x\r\n", "x\n")
	// The same stack bit must support an array after an object and vice versa.
	for input in ([]string{"[{\"a\":1},[2]]", "[[1],{\"a\":2}]"}) {
		testing.expect_value(t, validate_json(input, context.allocator).status, Status.None)
	}
}
