#+test
package djot_rest

// External consumer of the constructs that slice emaki-djot-rest adds to emaki:markup. Every
// expected value is written by hand from docs/migration/emaki-djot-rest.md.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import markup "emaki:markup"

// Every added construct in one document.
EVERY ::
	"{#t}\n# Title {*b*}\n\n# Title b\n\n# !\n\n::::\n:::\n- a\n\n  :::\n  {.x}\n  y{.k} [s]{a=\"}\"}\n  :::\n:::\n::::\n\n" +
	"| [a|b](u) || c |\n|--|\n\n`<b>`{=html} $`x`{=latex} {_i_} [][r] ![][r] [Title b][] [!][] [q][Title b]\n\n[r]: u\n"

Want :: struct {
	text:   string,
	style:  markup.Style,
	href:   string,
	lo, hi: int, // source bytes
}

parsed :: proc(t: ^testing.T, src: string, limits := markup.DEFAULT_LIMITS, loc := #caller_location) -> (markup.Document, bool) {
	d, err := markup.parse(src, context.allocator, .Djot, limits)
	return d, testing.expect_value(t, err, markup.Error.None, loc = loc)
}

repeated :: proc(unit: string, count: int) -> string {
	s, _ := strings.repeat(unit, count, context.temp_allocator)
	return s
}

expect_runs :: proc(t: ^testing.T, src: string, line: int, want: []Want, loc := #caller_location) {
	d, ok := parsed(t, src, loc = loc)
	if !ok {
		return
	}
	defer markup.destroy(&d)
	testing.expect_value(t, len(markup.requests(&d)), 0, loc = loc)
	testing.expect_value(t, len(markup.image_targets(&d)), 0, loc = loc)
	bs := markup.blocks(&d)
	if !testing.expect_value(t, len(bs), 1, loc = loc) || !testing.expect_value(t, len(bs[0].runs), len(want), loc = loc) {
		return
	}
	testing.expect_value(t, bs[0].at.line, line, loc = loc)
	for r, i in bs[0].runs {
		testing.expect_value(t, bs[0].text[r.text.lo:r.text.hi], want[i].text, loc = loc)
		testing.expect_value(t, r.style, want[i].style, loc = loc)
		testing.expect_value(t, r.href, want[i].href, loc = loc)
		testing.expect_value(t, r.at.bytes, markup.Span{want[i].lo, want[i].hi}, loc = loc)
	}
}

@(test)
raw_is_plain_text_with_positions :: proc(t: ^testing.T) {
	// No request, no target, no code style, no link, whatever the format or the content.
	expect_runs(t, "`<b>`{=html}", 0, {{"<b>", {}, "", 0, 12}})
	expect_runs(t, "$`x`{=latex}", 0, {{"x", {}, "", 0, 12}})
	expect_runs(t, "`![](h.png)`{=typst}", 0, {{"![](h.png)", {}, "", 0, 20}})
	expect_runs(t, "*`#read(\"f\")`{=typst}*", 0, {{"#read(\"f\")", {.Bold}, "", 1, 21}})
	expect_runs(t, "日`<http://a>`{=html}é", 0, {{"日<http://a>é", {}, "", 0, 24}})
	// The format name stays visible when it is not one.
	expect_runs(t, "`x`{=a b}", 0, {{"x", {.Code}, "", 0, 3}, {"{=a b}", {}, "", 3, 9}})
}

@(test)
braced_forms_have_flags_and_positions :: proc(t: ^testing.T) {
	expect_runs(t, "日{*b*}c{_d_}", 0, {{"日", {}, "", 0, 3}, {"b", {.Bold}, "", 5, 6}, {"c", {}, "", 8, 9}, {"d", {.Italic}, "", 11, 12}})
	expect_runs(t, "{*a{_b_}*}", 0, {{"a", {.Bold}, "", 2, 3}, {"b", {.Bold, .Italic}, "", 5, 6}})
	expect_runs(t, "{**}", 0, {{"{**}", {}, "", 0, 4}})
}

@(test)
sets_and_divs_keep_positions :: proc(t: ^testing.T) {
	expect_runs(t, "[日]{.a}b", 0, {{"日b", {}, "", 1, 10}})
	expect_runs(t, "{.a}\n{.b}\nx", 0, {{"x", {}, "", 10, 11}})
	expect_runs(t, ":::\n\n日\n:::\n", 2, {{"日", {}, "", 5, 8}})
	d, ok := parsed(t, "x\n\n{.a}\n{.b}\ny\n")
	if !ok {
		return
	}
	defer markup.destroy(&d)
	testing.expect_value(t, markup.blocks(&d)[1].at, markup.Anchor{{3, 14}, 2})
}

@(test)
heading_addresses_are_shared_and_owned :: proc(t: ^testing.T) {
	src := transmute([]u8)strings.clone("# A\n\n# A\n\n[A][] [x][A] ![y][A]\n", context.temp_allocator)
	d, ok := parsed(t, string(src))
	if !ok {
		return
	}
	defer markup.destroy(&d)
	for &c in src {
		c = '#'
	}
	bs := markup.blocks(&d)
	runs := bs[2].runs
	testing.expect_value(t, runs[0].href, "#A-1")
	testing.expect_value(t, runs[2].href, "#A-1")
	testing.expect(t, raw_data(runs[0].href) == raw_data(runs[2].href))
	testing.expect_value(t, markup.image_targets(&d)[0], "#A-1")
}

// The numbering of proofs/Verified.lean `search`, here on a naive list of all earlier names.
@(test)
heading_numbers_are_the_least_free :: proc(t: ^testing.T) {
	texts := []string{"a", "a-2", "a", "a-1", "a", "a", "b-1", "b", "b", "a-1", "a-1-1", "a-1"}
	used: [dynamic]string
	defer delete(used)
	for name, k in texts {
		id, n := name, 0
		for i := 0; i < len(used); i += 1 {
			if used[i] == id {
				n += 1
				id = fmt.tprintf("%s-%d", name, n)
				i = -1
			}
		}
		append(&used, id)
		src := strings.builder_make(context.temp_allocator)
		for s in texts[:k + 1] {
			fmt.sbprintf(&src, "# %s\n\n", s)
		}
		fmt.sbprintf(&src, "[z][%s]", name)
		d, ok := parsed(t, strings.to_string(src))
		if !ok {
			return
		}
		defer markup.destroy(&d)
		testing.expect_value(t, markup.blocks(&d)[k + 1].runs[0].href, strings.concatenate({"#", id}, context.temp_allocator))
	}
}

@(test)
limits_refuse_exactly :: proc(t: ^testing.T) {
	limits := markup.DEFAULT_LIMITS
	limits.depth = 8
	Pair :: struct {
		open, close: string,
	}
	for p in ([]Pair{{"{*", "*}"}, {"{_", "_}"}}) {
		// distinct containers of one kind nest, the content is one letter
		for n in ([]int{8, 9}) {
			src := strings.concatenate({repeated(p.open, n), "x", repeated(p.close, n)}, context.temp_allocator)
			d, err := markup.parse(src, context.allocator, .Djot, limits)
			testing.expect_value(t, err, markup.Error.None if n == 8 else markup.Error.Depth_Limit)
			markup.destroy(&d)
		}
	}
	divs := strings.builder_make(context.temp_allocator)
	for n := 11; n > 3; n -= 1 {
		fmt.sbprintf(&divs, "%s\n", repeated(":", n))
	}
	d, err := markup.parse(strings.to_string(divs), context.allocator, .Djot, limits)
	testing.expect_value(t, err, markup.Error.None)
	markup.destroy(&d)
	fmt.sbprint(&divs, ":::\n")
	d, err = markup.parse(strings.to_string(divs), context.allocator, .Djot, limits)
	testing.expect_value(t, err, markup.Error.Depth_Limit)
	testing.expect_value(t, len(markup.blocks(&d)), 0)
	markup.destroy(&d)
	// Two texts "A", the collapsed label "A" and the one address "#A".
	limits = markup.DEFAULT_LIMITS
	for spare in ([]int{0, 1}) {
		limits.cooked_bytes = 5 - spare
		e: markup.Error
		d, e = markup.parse("# A\n\n[A][]", context.allocator, .Djot, limits)
		testing.expect_value(t, e, markup.Error.None if spare == 0 else markup.Error.Output_Limit)
		markup.destroy(&d)
	}
}

@(test)
stray_openers_do_not_exhaust_depth :: proc(t: ^testing.T) {
	for unit in ([]string{"{*a ", "{_a ", "{.a ", "{=a ", "{%a ", "`x`{=a "}) {
		d, ok := parsed(t, repeated(unit, 500))
		if ok {
			testing.expect_value(t, len(markup.blocks(&d)), 1)
			markup.destroy(&d)
		}
	}
}

// Section 6 bounds the counted work of any text by 8 steps for each byte.
@(test)
work_is_linear :: proc(t: ^testing.T) {
	UNITS := []string {
		"{", "{a=\"", "{%", "{%a=\"", "{a=\"x\" ", "{a=\"\\", "{%%", "{.a}", "{.a}{", "{.a\n", "{#a}\n", "[a]{a=\"\n",
		"[a]{.b", "[a]{.b}", "]{%", "{*", "{*a", "{_x*}", "{*a*}", "{*{}*}\n\n", "*}", "`x`{=", "`x`{=a", "`x`{=a}", "`x`{=a\n",
		"[][r]", "[a][]", ":::\n", "::::\n:::\n", "- :::\n", "> :::\n\n", ":::\n- a\n\n  ::::\n", "# a\n\n", "# :a",
		"# a\n\n[a][]\n\n", "# a-1\n\n# a\n\n", "# !\n\n", "|-|\n", "| a |\n|-|\n", "||", "|`", "| a{k=\"", "| ^a ~b",
	}
	for unit in UNITS {
		counted: [2]int
		for bytes, k in ([]int{20_000, 40_000}) {
			d, err := markup.parse(repeated(unit, bytes / len(unit)), context.allocator)
			if !testing.expectf(t, err == .None, "%q: %v", unit, err) {
				break
			}
			s := markup.stats(&d)
			counted[k] = s.scan_steps + s.probes
			markup.destroy(&d)
			testing.expectf(t, counted[k] > 0 && counted[k] <= 8 * bytes, "%q: %d steps for %d bytes", unit, counted[k], bytes)
		}
		testing.expectf(t, counted[1] <= 2 * counted[0] + counted[0] / 8 + 64, "%q: %v", unit, counted)
	}
}

Failing :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int,
}

failing_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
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
allocation_failures_leave_nothing :: proc(t: ^testing.T) {
	total := 0
	for n := 0; n <= total; n += 1 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		f := Failing{backing = mem.tracking_allocator(&track), fail_at = n}
		d, err := markup.parse(EVERY, runtime.Allocator{procedure = failing_proc, data = &f})
		if n == 0 {
			total = f.count
			bs := markup.blocks(&d)
			testing.expect_value(t, bs[len(bs) - 1].runs[len(bs[len(bs) - 1].runs) - 1].href, "#Title-b-1")
		}
		markup.destroy(&d)
		testing.expect_value(t, err, markup.Error.None if n == 0 else markup.Error.Out_Of_Memory)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
	testing.expect(t, total > 0)
}
