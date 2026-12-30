#+test
package markup_rest

import "base:runtime"
import "core:math/rand"
import "core:mem"
import "core:strings"
import "core:testing"
import markup "../../odin/markup"

Run_Want :: struct {
	text: string,
	span: markup.Span,
	style: markup.Style,
}

expect_runs :: proc(t: ^testing.T, src: string, want: []Run_Want, loc := #caller_location) {
	d, err := markup.parse(src, context.allocator)
	defer markup.destroy(&d)
	if !testing.expect_value(t, err, markup.Error.None, loc) {
		return
	}
	blocks := markup.blocks(&d)
	if !testing.expect_value(t, len(blocks), 1, loc) {
		return
	}
	b := blocks[0]
	testing.expect_value(t, b.at.bytes, markup.Span{0, len(src)}, loc)
	if !testing.expect_value(t, len(b.runs), len(want), loc) {
		return
	}
	for r, i in b.runs {
		testing.expect_value(t, b.text[r.text.lo:r.text.hi], want[i].text, loc)
		testing.expect_value(t, r.at.bytes, want[i].span, loc)
		testing.expect_value(t, r.style, want[i].style, loc)
	}
}

@(test)
rest_runs :: proc(t: ^testing.T) {
	expect_runs(t, "**bold**", {{"bold", {2, 6}, {.Bold}}})
	expect_runs(t, "a **b**c", {{"a ", {0, 2}, {}}, {"b", {4, 5}, {.Bold}}, {"c", {7, 8}, {}}})
	expect_runs(t, "*a **b** c*", {{"a b c", {1, 10}, {.Bold}}})
	expect_runs(t, "**a*", {{"*", {0, 1}, {}}, {"a", {2, 3}, {.Bold}}})
	expect_runs(t, "*a**", {{"a", {1, 2}, {.Bold}}, {"*", {3, 4}, {}}})
	expect_runs(t, "2**3", {{"2**3", {0, 4}, {}}})
	expect_runs(t, "__i__", {{"i", {2, 3}, {.Italic}}})
	expect_runs(t, "~~a~~", {{"a", {2, 3}, {.Subscript}}})
	expect_runs(t, "^^a^^", {{"a", {2, 3}, {.Superscript}}})
	expect_runs(t, "{**a**}", {{"a", {3, 4}, {.Bold}}})
	expect_runs(t, "a^b^^", {{"a", {0, 1}, {}}, {"b", {2, 3}, {.Superscript}}, {"^", {4, 5}, {}}})
}

Block_Want :: struct {
	kind: markup.Kind,
	text: string,
	line, depth, quote: int,
	marker: string,
}

expect_blocks :: proc(t: ^testing.T, src: string, want: []Block_Want, loc := #caller_location) {
	d, err := markup.parse(src, context.allocator)
	defer markup.destroy(&d)
	if !testing.expect_value(t, err, markup.Error.None, loc) {
		return
	}
	bs := markup.blocks(&d)
	if !testing.expect_value(t, len(bs), len(want), loc) {
		return
	}
	for b, i in bs {
		actual := Block_Want{b.kind, b.text, b.at.line, b.depth, b.quote_depth, b.marker}
		testing.expect_value(t, actual, want[i], loc)
	}
}

@(test)
rest_quotes :: proc(t: ^testing.T) {
	expect_blocks(t, "> a\nb", {{.Quote, "a b", 0, 0, 1, ""}})
	expect_blocks(t, "> > a\n> b", {{.Quote, "a b", 0, 0, 2, ""}})
	expect_blocks(t, "> - a\nb", {{.List_Item, "a b", 0, 0, 1, "•"}})
	expect_blocks(t, ">\nb", {{.Quote, "b", 1, 0, 1, ""}})
	expect_blocks(t, "> a\n>\nb", {{.Quote, "a", 0, 0, 1, ""}, {.Quote, "b", 2, 0, 1, ""}})
	expect_blocks(t, "> a\n\nb", {{.Quote, "a", 0, 0, 1, ""}, {.Paragraph, "b", 2, 0, 0, ""}})
	expect_blocks(t, "> a\n- b", {{.Quote, "a", 0, 0, 1, ""}, {.List_Item, "b", 1, 0, 0, "•"}})
}

@(test)
rest_items :: proc(t: ^testing.T) {
	expect_blocks(t, "- # h\n\n  t", {{.Heading, "h", 0, 0, 0, ""}, {.List_Item, "t", 2, 0, 0, "•"}})
	expect_blocks(t, "- [a]: u\n\n  t", {{.List_Item, "t", 2, 0, 0, "•"}})
	expect_blocks(t, "1. - x\n2. y", {{.List_Item, "x", 0, 1, 0, "•"}, {.List_Item, "y", 1, 0, 0, "2."}})
	expect_blocks(t, "- > q\n  > r", {{.List_Item, "q r", 0, 0, 0, "•"}})
	expect_blocks(t, "- a\n\n - b", {{.List_Item, "a", 0, 0, 0, "•"}, {.List_Item, "b", 2, 1, 0, "•"}})
	expect_blocks(t, "- a\n\n b", {{.List_Item, "a", 0, 0, 0, "•"}, {.Paragraph, "b", 2, 0, 0, ""}})
	expect_blocks(t, "- a\nb", {{.List_Item, "a b", 0, 0, 0, "•"}})
	expect_blocks(t, "- | a |", {{.Paragraph, "a", 0, 0, 0, ""}})
	expect_blocks(t, "- :::\n  a\n  :::", {{.List_Item, "a", 1, 0, 0, "•"}})
	expect_blocks(t, "- #\n\n  b", {{.List_Item, "#", 0, 0, 0, "•"}, {.Paragraph, "b", 2, 0, 0, ""}})
}

@(test)
rest_divs :: proc(t: ^testing.T) {
	src := ":::typst\nx\n:::"
	d, err := markup.parse(src, context.allocator)
	defer markup.destroy(&d)
	if testing.expect_value(t, err, markup.Error.None) {
		rs := markup.requests(&d)
		if testing.expect_value(t, len(rs), 1) {
			testing.expect_value(t, rs[0].text, "x\n")
			testing.expect_value(t, rs[0].body, markup.Span{9, 11})
		}
	}
	expect_blocks(t, "::: a b\nx", {{.Paragraph, "::: a b x", 0, 0, 0, ""}})
}

@(test)
rest_labels_and_code :: proc(t: ^testing.T) {
	for source in ([]string{"[x][a\\*b]\n\n[a\\*b]: u", "[x][a`b`]\n\n[a`b`]: u", "[x][a\\[b]\n\n[a\\[b]: u"}) {
		d, err := markup.parse(source, context.allocator)
		defer markup.destroy(&d)
		if testing.expect_value(t, err, markup.Error.None) {
			bs := markup.blocks(&d)
			if testing.expect_value(t, len(bs), 1) && testing.expect_value(t, len(bs[0].runs), 1) {
				testing.expect_value(t, bs[0].text, "x")
				testing.expect_value(t, bs[0].runs[0].href, "u")
			}
		}
	}
	foot, err := markup.parse("ref [^a\\b`c`]\n\n[^a\\b`c`]: note", context.allocator)
	defer markup.destroy(&foot)
	if testing.expect_value(t, err, markup.Error.None) {
		bs := markup.blocks(&foot)
		if testing.expect_value(t, len(bs), 2) {
			testing.expect_value(t, bs[0].text, "ref [a\\b`c`]")
			testing.expect_value(t, bs[1].footnote, "a\\b`c`")
		}
	}
	expect_runs(t, "`a\nb`", {{"a\nb", {0, 5}, {.Code}}})
	expect_runs(t, "`a\nb", {{"`a b", {0, 4}, {.Code}}})
}

@(test)
rest_limits :: proc(t: ^testing.T) {
	stars, err := strings.repeat("*", 70, context.temp_allocator)
	if !testing.expect(t, err == nil) {
		return
	}
	src := strings.concatenate({stars, "a", stars}, context.temp_allocator)
	expect_runs(t, src, {{stars[:38], {0, 38}, {}}, {"a", {70, 71}, {.Bold}}, {stars[:38], {103, 141}, {}}})
}

@(test)
rest_work :: proc(t: ^testing.T) {
	for unit in ([]string{"**a ", "**a**", "_a__", "^^a", "- - a\n", "> a\nb\n\n"}) {
		src, err := strings.repeat(unit, 2000, context.temp_allocator)
		if !testing.expect(t, err == nil) {
			return
		}
		d, parse_err := markup.parse(src, context.allocator)
		defer markup.destroy(&d)
		if testing.expect_value(t, parse_err, markup.Error.None) {
			s := markup.stats(&d)
			testing.expectf(t, s.scan_steps + s.probes <= 8 * len(src), "%q: %v", unit, s)
		}
	}
}

@(test)
scanner_eof_random :: proc(t: ^testing.T) {
	alphabet := "a09*_~^`{}[]()\\-+:>#!| \t\r\n"
	state := rand.create(194)
	// lifetime: state is owned by this test and used only by its local context.
	context.random_generator = rand.default_random_generator(&state)
	buf: [41]u8
	for _ in 0 ..< 4096 {
		n := rand.int_max(len(buf))
		for &byte in buf[:n] {
			byte = alphabet[rand.int_max(len(alphabet))]
		}
		if n > 0 && buf[n - 1] == '\n' {
			buf[n - 1] = '\\'
		}
		buf[n] = '\n'
		for size in n ..= n + 1 {
			source := string(buf[:size])
			d, err := markup.parse(source, context.allocator)
			markup.destroy(&d)
			testing.expectf(t, err == .None, "%q: %v", source, err)
		}
	}
}

Failing :: struct {
	backing: runtime.Allocator,
	count, fail_at: int,
}

failing_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	// lifetime: the test owns the allocator state through document destruction.
	f := (^Failing)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.count == f.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
rest_allocations :: proc(t: ^testing.T) {
	SOURCE :: "> **bold**\ncontinued\n\n- # title\n\n  [a][b\\*c]\n\n[b\\*c]: u\n\n:::typst\nx\n:::\n"
	total := 0
	for n := 0; n <= total; n += 1 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		f := Failing{backing = mem.tracking_allocator(&track), fail_at = n}
		d, err := markup.parse(SOURCE, runtime.Allocator{procedure = failing_proc, data = &f})
		if n == 0 {
			total = f.count
		}
		testing.expect_value(t, err, markup.Error.None if n == 0 else markup.Error.Out_Of_Memory)
		if n != 0 {
			testing.expect_value(t, len(markup.blocks(&d)), 0)
		}
		markup.destroy(&d)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
	testing.expect(t, total > 0)
}
