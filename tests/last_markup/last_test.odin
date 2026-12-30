#+test
package last_markup

// Consumer of the last Djot forms of emaki:markup and of the table view. Every expected
// value is written by hand from docs/migration/emaki-last-markup.md.

import "base:runtime"
import "core:math/rand"
import "core:mem"
import "core:strings"
import "core:testing"
import markup "emaki:markup"
import mv "emaki:markup_view"

Run_Want :: struct {
	text:   string,
	style:  markup.Style,
	href:   string,
	lo, hi: int, // source bytes
}

expect_runs :: proc(t: ^testing.T, src: string, want: []Run_Want, loc := #caller_location) {
	d, err := markup.parse(src, context.allocator)
	defer markup.destroy(&d)
	if !testing.expect_value(t, err, markup.Error.None, loc) {
		return
	}
	bs := markup.blocks(&d)
	if !testing.expect_value(t, len(bs), 1, loc) || !testing.expect_value(t, len(bs[0].runs), len(want), loc) {
		return
	}
	testing.expect_value(t, bs[0].at.bytes, markup.Span{0, len(src)}, loc)
	for r, i in bs[0].runs {
		got := Run_Want{bs[0].text[r.text.lo:r.text.hi], r.style, r.href, r.at.bytes.lo, r.at.bytes.hi}
		testing.expect_value(t, got, want[i], loc)
	}
}

@(test)
deletions_have_positions :: proc(t: ^testing.T) {
	expect_runs(t, "{- x -}", {{" x ", {.Strike}, "", 2, 5}})
	expect_runs(t, "a{--x--}", {{"a", {}, "", 0, 1}, {"-x-", {.Strike}, "", 3, 6}})
	expect_runs(t, "{-x---}", {{"x–", {.Strike}, "", 2, 5}})
	expect_runs(t, "{- *a* -}", {{" ", {.Strike}, "", 2, 3}, {"a", {.Strike, .Bold}, "", 4, 5}, {" ", {.Strike}, "", 6, 7}})
	expect_runs(t, "a--}", {{"a--}", {}, "", 0, 4}})
}

@(test)
punctuation_runs_keep_positions :: proc(t: ^testing.T) {
	expect_runs(t, "a*-------*{-----}b", {
		{"a", {}, "", 0, 1},
		{"—––", {.Bold}, "", 2, 9},
		{"—", {.Strike}, "", 12, 15},
		{"b", {}, "", 17, 18},
	})
	expect_runs(t, "a*.......*b", {{"a", {}, "", 0, 1}, {"…….", {.Bold}, "", 2, 9}, {"b", {}, "", 10, 11}})
	expect_runs(t, `a----\-----b`, {{"a––-––b", {}, "", 0, 12}})
}

@(test)
quotes_have_sides_and_positions :: proc(t: ^testing.T) {
	expect_runs(t, "'{}'", {{"’’", {}, "", 0, 4}})
	expect_runs(t, "{'*a*'}", {{"‘", {}, "", 0, 2}, {"a", {.Bold}, "", 3, 4}, {"’", {}, "", 5, 7}})
	expect_runs(t, "{\"a\"}", {{"“a”", {}, "", 0, 5}})
	expect_runs(t, "{'a", {{"‘a", {}, "", 0, 3}})
	expect_runs(t, "it's 'a", {{"it's 'a", {}, "", 0, 7}})
}

@(test)
labels_balance_brackets :: proc(t: ^testing.T) {
	expect_runs(t, "[x][a[b]c] y", {{"x", {}, "a[b]c", 1, 2}, {" y", {}, "", 10, 12}})
	expect_runs(t, "[x][a [b](v) c", {{"[x][a ", {}, "", 0, 6}, {"b", {}, "v", 7, 8}, {" c", {}, "", 12, 14}})
	// The address of a label with brackets is its heading.
	d, err := markup.parse("[x][A [b]]\n\n# A [b]", context.allocator)
	defer markup.destroy(&d)
	if testing.expect_value(t, err, markup.Error.None) {
		testing.expect_value(t, markup.blocks(&d)[0].runs[0].href, "#A-b")
	}
	// Brackets of a label are no containers: 1,000 levels need no depth.
	deep := strings.concatenate({"[x][", repeated("[", 1000), "a", repeated("]", 1000), "]"}, context.temp_allocator)
	expect_runs(t, deep, {{"x", {}, deep[4:len(deep) - 1], 1, 2}})
}

Block_Want :: struct {
	kind:               markup.Kind,
	text:               string,
	line, depth, quote: int,
	marker:             string,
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
		testing.expect_value(t, Block_Want{b.kind, b.text, b.at.line, b.depth, b.quote_depth, b.marker}, want[i], loc)
	}
}

@(test)
captions_belong_to_tables :: proc(t: ^testing.T) {
	expect_blocks(t, "| a |\n\n\n^ c\nd", {{.Paragraph, "a", 0, 0, 0, ""}, {.Paragraph, "c d", 3, 0, 0, ""}})
	expect_blocks(t, "| a |\n^ c\n\n^ d", {{.Paragraph, "a", 0, 0, 0, ""}, {.Paragraph, "c", 1, 0, 0, ""}, {.Paragraph, "^ d", 3, 0, 0, ""}})
	expect_blocks(t, "^ c", {{.Paragraph, "^ c", 0, 0, 0, ""}})
	expect_blocks(t, "a\n^ c", {{.Paragraph, "a ^ c", 0, 0, 0, ""}})
	expect_blocks(t, "- | a |\n\n  ^ c", {{.Paragraph, "a", 0, 0, 0, ""}, {.List_Item, "c", 2, 0, 0, "•"}})
	expect_blocks(t, "- | a |\n\n^ c", {{.Paragraph, "a", 0, 0, 0, ""}, {.Paragraph, "^ c", 2, 0, 0, ""}})
	expect_blocks(t, "> | a |\n>\n> ^ c", {{.Paragraph, "a", 0, 0, 1, ""}, {.Quote, "c", 2, 0, 1, ""}})
	expect_blocks(t, "> | a |\n\n^ c", {{.Paragraph, "a", 0, 0, 1, ""}, {.Paragraph, "^ c", 2, 0, 0, ""}})
	expect_blocks(t, "| a |\n>\n\n^ c", {{.Paragraph, "a", 0, 0, 0, ""}, {.Paragraph, ">", 1, 0, 0, ""}, {.Paragraph, "^ c", 3, 0, 0, ""}})
	expect_blocks(t, "> : t", {{.Quote, "t", 0, 0, 1, ""}})
	expect_blocks(t, "# h\n^ c", {{.Heading, "h ^ c", 0, 0, 0, ""}})
}

@(test)
delimiter_lines_keep_one_table :: proc(t: ^testing.T) {
	Case :: struct {
		src:    string,
		tables: int,
		align:  []mv.Align, // of the first cell of each row
	}
	for c in ([]Case {
		{"| a |\n|-|\n|--:|\n| b |", 1, {.Right, .Right}},
		{"> | a |\n> |-|\n> |-|\n> |:-:|\n> | b |", 1, {.Center, .Center}},
		{"| a |\n|-|\n| b |\n|--:|\n| c |", 1, {.Left, .Right, .Right}},
		{"| a |\n|-|\n\n|-|\n| b |", 2, {.Left}},
		{"| a |\n|-|\n|-|", 1, {.Left}},
	}) {
		v: mv.View
		if !testing.expect_value(t, mv.init(&v, c.src, {}, context.allocator), mv.Error.None) {
			continue
		}
		defer mv.destroy(&v)
		testing.expectf(t, len(v.tables) == c.tables, "%q: %d tables", c.src, len(v.tables))
		for want, i in c.align {
			if testing.expectf(t, i < len(v.rows) && v.rows[i].aligns[1] > v.rows[i].aligns[0], "%q: row %d", c.src, i) {
				testing.expectf(t, v.aligns[v.rows[i].aligns[0]] == want, "%q: row %d is not %v", c.src, i, want)
			}
		}
	}
}

repeated :: proc(unit: string, count: int) -> string {
	s, _ := strings.repeat(unit, count, context.temp_allocator)
	return s
}

@(test)
stray_openers_need_no_depth :: proc(t: ^testing.T) {
	for unit in ([]string{"{- a ", "{-", "{'a ", "[x][[a "}) {
		n := 60 if unit[0] == '[' else 500
		n = 20 if unit[0] == '[' else n // each `[x][[` leaves two brackets pending
		d, err := markup.parse(repeated(unit, n), context.allocator)
		testing.expectf(t, err == .None, "%q: %v", unit, err)
		markup.destroy(&d)
	}
}

@(test)
work_is_linear :: proc(t: ^testing.T) {
	for unit in ([]string {
		"[a][[b]", "[a][[b]]", "[a][[", "[a][b[c]\n\n", "][", "[x][[`a`]]", "[x][[`", "[][[]]", "[a][\\[[b]]", "{-", "{- a -}", "-}", "--}",
		"'{}'", "'' ", "{'", "'}", "{'a'}", "| a |\n^ c\n\n", "| a |\n|-|\n|-|\n", "> ^ c\n", "^ c\n\n", "| a |\n\n", "> | a |\n>\n",
	}) {
		counted: [2]int
		for bytes, k in ([]int{20_000, 40_000}) {
			d, err := markup.parse(repeated(unit, bytes / len(unit)), context.allocator)
			s := markup.stats(&d)
			counted[k] = s.scan_steps + s.probes
			markup.destroy(&d)
			if err == .Depth_Limit { // pending brackets, as before this change
				counted = {}
				break
			}
			testing.expectf(t, err == .None, "%q: %v", unit, err)
			testing.expectf(t, counted[k] <= 8 * bytes, "%q: %d steps for %d bytes", unit, counted[k], bytes)
		}
		testing.expectf(t, counted[1] <= 2 * counted[0] + counted[0] / 8 + 64, "%q: %v", unit, counted)
	}
	for sign in ([]string{"-", "."}) {
		counted: [2]int
		for width, k in ([]int{20_000, 40_000}) {
			src := strings.concatenate({"a", repeated(sign, width)}, context.temp_allocator)
			d, err := markup.parse(src, context.allocator)
			stats := markup.stats(&d)
			markup.destroy(&d)
			if !testing.expect_value(t, err, markup.Error.None) {
				continue
			}
			counted[k] = stats.scan_steps + stats.probes
			testing.expectf(t, width <= counted[k] && counted[k] <= 8 * len(src), "%q: %d steps for %d bytes", sign, counted[k], width)
		}
		testing.expectf(t, counted[1] <= 2 * counted[0], "%q: %v", sign, counted)
	}
	// A failed label does not read the rest of the text again. The brackets stay below the depth limit.
	src := strings.concatenate({repeated("[a][[", 20), repeated("b", 20_000)}, context.temp_allocator)
	d, err := markup.parse(src, context.allocator)
	defer markup.destroy(&d)
	testing.expect_value(t, err, markup.Error.None)
	testing.expect(t, markup.stats(&d).scan_steps + markup.stats(&d).probes <= 8 * len(src))
}

// Whatever the bytes are, runs cover their block in order and stay inside the source.
@(test)
random_text_keeps_the_contract :: proc(t: ^testing.T) {
	parts := [?]string{"a", " ", "\n", "\n", "{-", "-}", "-", "'", "\"", "{'", "'}", "{}", "[", "]", "][", "(u)", "\\", "`", "|", "| a |\n", "|-|\n", "^ c", ": t", "> ", "- ", "# ", "{#a", ".b}", "日"}
	state := rand.create(208)
	// lifetime: state is owned by this test and used only by its local context.
	context.random_generator = rand.default_random_generator(&state)
	for _ in 0 ..< 6000 {
		b := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< 1 + rand.int_max(12) {
			strings.write_string(&b, parts[rand.int_max(len(parts))])
		}
		bare := strings.trim_right(strings.to_string(b), "\n")
		for src in ([]string{bare, strings.concatenate({bare, "\n"}, context.temp_allocator)}) {
			d, err := markup.parse(src, context.allocator)
			defer markup.destroy(&d)
			testing.expectf(t, err == .None, "%q: %v", src, err)
			for block in markup.blocks(&d) {
				at, from := 0, 0
				for r in block.runs {
					testing.expectf(t, r.text.lo == at && r.text.hi > at, "%q: run text", src)
					testing.expectf(t, r.at.bytes.lo >= from && r.at.bytes.hi > r.at.bytes.lo && r.at.bytes.hi <= len(src), "%q: run bytes %v", src, r.at.bytes)
					at, from = r.text.hi, r.at.bytes.lo
				}
				testing.expectf(t, at == len(block.text), "%q: block text", src)
			}
			v: mv.View
			testing.expectf(t, mv.init(&v, src, {}, context.allocator) == .None, "%q: view", src)
			mv.destroy(&v)
		}
		free_all(context.temp_allocator)
	}
}

Failing :: struct {
	backing:        runtime.Allocator,
	count, fail_at: int,
}

failing_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	f := (^Failing)(data) // lifetime: owned by the test through the end of its document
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
allocation_failures_leave_nothing :: proc(t: ^testing.T) {
	SOURCE :: "[x][a[b][c]] [y][[ {- d -} '{}' {'e'}\n\n> | a |\n> |-|\n> |-|\n>\n> ^ c\n\n> : t\n"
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
		markup.destroy(&d)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
	testing.expect(t, total > 0)
}
