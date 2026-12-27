#+test
package markup

// BoundsAndProgress: limits, invalid input, depth, hostile delimiter runs,
// work counts and the source-line correspondence property.

import "base:runtime"
import "core:strings"
import "core:testing"

rep :: proc(s: string, n: int) -> string {
	buf := make([]u8, len(s) * n)
	for i in 0 ..< n {
		copy(buf[i * len(s):], s)
	}
	return string(buf)
}

// prefix + u1*n1 + u2*n2 + suffix as one allocation.
build :: proc(prefix: string, u1: string, n1: int, u2: string, n2: int, suffix: string) -> string {
	buf := make([]u8, len(prefix) + len(u1) * n1 + len(u2) * n2 + len(suffix))
	at := 0
	copy(buf[at:], prefix)
	at += len(prefix)
	for _ in 0 ..< n1 {
		copy(buf[at:], u1)
		at += len(u1)
	}
	for _ in 0 ..< n2 {
		copy(buf[at:], u2)
		at += len(u2)
	}
	copy(buf[at:], suffix)
	return string(buf)
}

expect_error :: proc(t: ^testing.T, src: string, want: Error, f := Format.Djot, l := DEFAULT_LIMITS, loc := #caller_location) {
	d, err := parse(src, context.allocator, f, l)
	testing.expect_value(t, err, want, loc = loc)
	if err != .None {
		testing.expect(t, d.storage == nil, "an error returns a zero owner", loc = loc)
		testing.expect_value(t, len(blocks(&d)), 0, loc = loc)
	}
	destroy(&d)
}

expect_ok :: proc(t: ^testing.T, src: string, f := Format.Djot, l := DEFAULT_LIMITS, loc := #caller_location) {
	d, ok := must_parse(t, src, f, l, loc)
	if ok {
		destroy(&d)
	}
}

// Invariants every successful document must satisfy.
check_invariants :: proc(t: ^testing.T, d: ^Document, loc := #caller_location) {
	src := source_text(d)
	lf_before :: proc(s: string, off: int) -> int {
		n := 0
		for i in 0 ..< off {
			if s[i] == '\n' {
				n += 1
			}
		}
		return n
	}
	boundary :: proc(s: string, off: int) -> bool {
		return off == len(s) || off == 0 || (s[off] & 0xC0) != 0x80
	}
	prev_lo := 0
	for b in blocks(d) {
		a := b.at
		testing.expect(t, 0 <= a.bytes.lo && a.bytes.lo <= a.bytes.hi && a.bytes.hi <= len(src), "block anchor in source", loc = loc)
		testing.expect(t, boundary(src, a.bytes.lo) && boundary(src, a.bytes.hi), "block anchor on scalar boundaries", loc = loc)
		testing.expect_value(t, a.line, lf_before(src, a.bytes.lo), loc = loc)
		testing.expect(t, a.bytes.lo >= prev_lo, "block anchors are monotone", loc = loc)
		prev_lo = a.bytes.lo
		at := 0
		for r in b.runs {
			testing.expect(t, r.text.lo == at && r.text.hi > r.text.lo, "runs partition the text without gaps or empties", loc = loc)
			at = r.text.hi
			testing.expect(t, boundary(b.text, r.text.lo) && boundary(b.text, r.text.hi), "runs split no scalar", loc = loc)
			testing.expect(t, 0 <= r.at.bytes.lo && r.at.bytes.lo < r.at.bytes.hi && r.at.bytes.hi <= len(src), "run anchor in source", loc = loc)
			testing.expect(t, boundary(src, r.at.bytes.lo) && boundary(src, r.at.bytes.hi), "run anchor scalar boundaries", loc = loc)
			testing.expect_value(t, r.at.line, lf_before(src, r.at.bytes.lo), loc = loc)
			if r.href != "" {
				testing.expect(t, r.linked, "a run with a destination is linked", loc = loc)
			}
			if r.request >= 0 {
				testing.expect(t, r.request < len(requests(d)), "run request in range", loc = loc)
			}
		}
		if len(b.runs) > 0 {
			testing.expect_value(t, at, len(b.text), loc = loc)
		} else {
			testing.expect(t, b.text == "", "a block without runs has no text", loc = loc)
			testing.expect(t, b.kind == .Rule || b.kind == .Image || b.kind == .Code, "only rules, images and code may be empty", loc = loc)
		}
		if b.request >= 0 {
			testing.expect_value(t, b.kind, Kind.Typeset, loc = loc)
			testing.expect(t, b.request < len(requests(d)), "block request in range", loc = loc)
		}
	}
	for r in requests(d) {
		testing.expect(
			t,
			0 <= r.at.bytes.lo && r.at.bytes.lo <= r.body.lo && r.body.lo <= r.body.hi && r.body.hi <= r.at.bytes.hi && r.at.bytes.hi <= len(src),
			"request body inside anchor",
			loc = loc,
		)
		testing.expect_value(t, r.at.line, lf_before(src, r.at.bytes.lo), loc = loc)
	}
	k := 0
	for b in blocks(d) {
		if b.kind == .Image {
			testing.expect(t, k < len(image_targets(d)) && image_targets(d)[k] == b.target, "projection matches Image blocks", loc = loc)
			k += 1
		}
	}
	testing.expect_value(t, k, len(image_targets(d)), loc = loc)
}

@(test)
invariants_hold_on_the_corpus :: proc(t: ^testing.T) {
	corpus := [?]string {
		DJOT_EMBEDS,
		"# 日本語\n\n*Strong* _emphasis_ [label](https://example.org).\n\n- item\n- another\n\n![photo](photo.png){width=\"80%\"}",
		"日\r\n本\n\n> *語*",
		"3. a\n   - b\n   - c\n9. d\n\n> - a ![](x) b\n>\n> q\n\n|a|b|\n|---|---|\n",
		"a `b ![](c)",
		"[![alt](s.png)](https://h) tail\n\n::: foo\n![](hidden)\n:::\n",
		"😀 *é* \\* \\\nz\n```\n\xe3\x81\x82\n```\n",
		"line one\r\nline two\r\n\r\n- x\r\n- y\r\n",
		"$`a` $$`b` ![$`c`](d) [e](f){g=\"h\"} ...--- 'q' \"r\"",
	}
	for src in corpus {
		d, ok := must_parse(t, src)
		if !ok {
			return
		}
		check_invariants(t, &d)
		destroy(&d)
	}
	// LF and CRLF documents of 200 paragraphs: block i is on line 2*i and
	// starts at the independently accumulated byte offset.
	for eol in ([?]string{"\n", "\r\n"}) {
		b := strings.builder_make()
		defer strings.builder_destroy(&b)
		offsets: [200]int
		for i in 0 ..< 200 {
			offsets[i] = strings.builder_len(b)
			strings.write_string(&b, "para ")
			strings.write_int(&b, i)
			strings.write_string(&b, eol)
			strings.write_string(&b, eol)
		}
		d, ok := must_parse(t, strings.to_string(b))
		if !ok {
			return
		}
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 200) {
			for i in 0 ..< 200 {
				testing.expect_value(t, bs[i].at.line, 2 * i)
				testing.expect_value(t, bs[i].at.bytes.lo, offsets[i])
			}
		}
		check_invariants(t, &d)
		destroy(&d)
	}
}

@(test)
limits_are_validated_in_scan_order :: proc(t: ^testing.T) {
	good := DEFAULT_LIMITS
	for i in 0 ..< 6 {
		for delta in ([?]int{-1, 1}) {
			l := good
			v := -1 if delta < 0 else 1
			switch i {
			case 0:
				l.source_bytes = v < 0 ? -1 : l.source_bytes + 1
			case 1:
				l.depth = v < 0 ? -1 : l.depth + 1
			case 2:
				l.blocks = v < 0 ? -1 : l.blocks + 1
			case 3:
				l.runs = v < 0 ? -1 : l.runs + 1
			case 4:
				l.requests = v < 0 ? -1 : l.requests + 1
			case 5:
				l.cooked_bytes = v < 0 ? -1 : l.cooked_bytes + 1
			}
			expect_error(t, "a", .Invalid_Limits, .Djot, l)
		}
	}
	// Invalid limits outrank the source length, which outranks UTF-8 validity.
	bad := good
	bad.depth = -1
	expect_error(t, "\xff", .Invalid_Limits, .Djot, bad)
	small := good
	small.source_bytes = 0
	expect_error(t, "\xff", .Source_Limit, .Djot, small)
	expect_error(t, "\xff", .Invalid_UTF8)
	// zero is a real budget
	expect_ok(t, "", .Djot, small)
	expect_error(t, "a", .Source_Limit, .Djot, small)
	exact := good
	exact.source_bytes = 4
	expect_ok(t, "abcd", .Djot, exact)
	expect_error(t, "abcde", .Source_Limit, .Djot, exact)
}

@(test)
output_budgets_are_exact :: proc(t: ^testing.T) {
	lim := DEFAULT_LIMITS
	lim.blocks = 0
	expect_error(t, "a", .Output_Limit, .Djot, lim)
	lim.blocks = 1
	expect_ok(t, "a", .Djot, lim)
	expect_error(t, "a\n\nb", .Output_Limit, .Djot, lim)
	// text bytes: exact fits, one under fails
	for n in 0 ..= 3 {
		l := DEFAULT_LIMITS
		l.cooked_bytes = n
		if n == 3 {
			expect_ok(t, "abc", .Djot, l)
		} else {
			expect_error(t, "abc", .Output_Limit, .Djot, l)
		}
	}
	// markers count: "•" is 3 bytes plus the 1-byte text
	l4 := DEFAULT_LIMITS
	l4.cooked_bytes = 4
	expect_ok(t, "- a", .Djot, l4)
	l3 := DEFAULT_LIMITS
	l3.cooked_bytes = 3
	expect_error(t, "- a", .Output_Limit, .Djot, l3)
	// destinations count: "![](x)" generates one byte
	l1 := DEFAULT_LIMITS
	l1.cooked_bytes = 1
	expect_ok(t, "![](x)", .Djot, l1)
	l0 := DEFAULT_LIMITS
	l0.cooked_bytes = 0
	expect_error(t, "![](x)", .Output_Limit, .Djot, l0)
	// runs and requests
	r1 := DEFAULT_LIMITS
	r1.runs = 1
	expect_error(t, "*a*b", .Output_Limit, .Djot, r1)
	r2 := DEFAULT_LIMITS
	r2.runs = 2
	expect_ok(t, "*a*b", .Djot, r2)
	q1 := DEFAULT_LIMITS
	q1.requests = 1
	expect_error(t, "$`a` $`b`", .Output_Limit, .Djot, q1)
	q2 := DEFAULT_LIMITS
	q2.requests = 2
	expect_ok(t, "$`a` $`b`", .Djot, q2)
}

@(test)
standalone_respects_budgets :: proc(t: ^testing.T) {
	q0 := DEFAULT_LIMITS
	q0.requests = 0
	expect_error(t, "x", .Output_Limit, .Typst, q0)
	b0 := DEFAULT_LIMITS
	b0.blocks = 0
	expect_error(t, "x", .Output_Limit, .Latex, b0)
	c0 := DEFAULT_LIMITS
	c0.cooked_bytes = 0
	expect_error(t, "x", .Output_Limit, .Typst, c0)
	// blank input needs no budget
	expect_ok(t, "  ", .Typst, c0)
}

@(test)
invalid_utf8_is_rejected_everywhere :: proc(t: ^testing.T) {
	bad := [?]string {
		"\xff",
		"a\xc3",
		"\xc0\x80",
		"\xed\xa0\x80",
		"\x80",
		"\xf4\x90\x80\x80",
		"\xe0\x80\x80",
		"```\n\xff\n```",
		"::: typst\n\xc3\n:::\n",
		"`code \xe3\x81`",
		"![a](\x80)",
	}
	for src in bad {
		for f in ([?]Format{.Djot, .Typst, .Latex}) {
			expect_error(t, src, .Invalid_UTF8, f)
		}
	}
	// An encoded U+FFFD is valid text.
	d, ok := must_parse(t, "\xef\xbf\xbd")
	if ok {
		testing.expect_value(t, blocks(&d)[0].text, "�")
		destroy(&d)
	}
}

@(test)
depth_boundaries :: proc(t: ^testing.T) {
	// quote prefixes
	for n in ([?]int{63, 64, 65, 5000}) {
		src := build("", "> ", n, "", 0, "a")
		defer delete(src)
		if n <= 64 {
			d, ok := must_parse(t, src)
			if ok {
				testing.expect_value(t, blocks(&d)[0].quote_depth, n)
				destroy(&d)
			}
		} else {
			expect_error(t, src, .Depth_Limit)
		}
	}
	// nested lists, two columns per level
	for n in ([?]int{63, 64, 65}) {
		b := strings.builder_make()
		defer strings.builder_destroy(&b)
		for k in 0 ..< n {
			for _ in 0 ..< 2 * k {
				strings.write_byte(&b, ' ')
			}
			strings.write_string(&b, "- x\n")
		}
		if n <= 64 {
			d, ok := must_parse(t, strings.to_string(b))
			if ok {
				bs := blocks(&d)
				testing.expect_value(t, len(bs), n)
				testing.expect_value(t, bs[n - 1].depth, n - 1)
				destroy(&d)
			}
		} else {
			expect_error(t, strings.to_string(b), .Depth_Limit)
		}
	}
	// unmatched brackets: a pending stack of 64 is allowed, 65 is not
	for n in ([?]int{64, 65, 1_000_000}) {
		src := build("", "[", n, "", 0, "")
		defer delete(src)
		if n <= 64 {
			d, ok := must_parse(t, src)
			if ok {
				testing.expect_value(t, blocks(&d)[0].text, src)
				destroy(&d)
			}
		} else {
			expect_error(t, src, .Depth_Limit)
		}
	}
	// destination parentheses: depth counts the outer parenthesis
	for n in ([?]int{63, 64}) {
		src := build("![a](", "(", n, ")", n, ")")
		defer delete(src)
		if n == 63 {
			d, ok := must_parse(t, src)
			if ok {
				testing.expect_value(t, len(image_targets(&d)), 1)
				destroy(&d)
			}
		} else {
			expect_error(t, src, .Depth_Limit)
		}
	}
	// attribute braces
	for n in ([?]int{64, 65}) {
		src := build("![a](x)", "{", n, "}", n, "")
		defer delete(src)
		if n == 64 {
			d, ok := must_parse(t, src)
			if ok {
				testing.expect_value(t, len(image_targets(&d)), 1)
				destroy(&d)
			}
		} else {
			expect_error(t, src, .Depth_Limit)
		}
	}
	// divs against an explicit depth of two: the third nested opener fails
	two := DEFAULT_LIMITS
	two.depth = 2
	expect_error(t, "::: a\n::: b\n::: c\n:::\n:::\n:::\n", .Depth_Limit, .Djot, two)
	expect_ok(t, "::: a\n::: b\n:::\n:::\n", .Djot, two)
	zero := DEFAULT_LIMITS
	zero.depth = 0
	expect_error(t, "> a", .Depth_Limit, .Djot, zero)
	expect_error(t, "- a", .Depth_Limit, .Djot, zero)
	expect_error(t, "::: x\n:::\n", .Depth_Limit, .Djot, zero)
	expect_error(t, "[", .Depth_Limit, .Djot, zero)
	expect_ok(t, "plain", .Djot, zero)
}

// Work (scan steps plus probes) must stay within a constant factor of the input.
expect_linear :: proc(t: ^testing.T, src: string, factor := 8, loc := #caller_location) -> (d: Document, ok: bool) {
	d, ok = must_parse(t, src, .Djot, DEFAULT_LIMITS, loc)
	if ok {
		s := stats(&d)
		work := s.scan_steps + s.probes
		testing.expect(t, work <= factor * len(src) + 64, "linear scan and probe work", loc = loc)
	}
	return
}

@(test)
huge_delimiter_runs_are_linear :: proc(t: ^testing.T) {
	N :: 1_000_000
	{
		src := rep("`", N)
		defer delete(src)
		// A line of nothing but backticks opens an unclosed fence: Code to EOF.
		d, ok := expect_linear(t, src)
		if ok {
			testing.expect_value(t, len(blocks(&d)), 1)
			testing.expect_value(t, blocks(&d)[0].kind, Kind.Code)
			testing.expect_value(t, blocks(&d)[0].text, src)
			destroy(&d)
		}
		// After a letter the same run is an inline code opener with no closer.
		s2 := build("a", "`", N, "", 0, "")
		defer delete(s2)
		d2, ok2 := expect_linear(t, s2)
		if ok2 {
			testing.expect_value(t, len(blocks(&d2)), 1)
			testing.expect_value(t, blocks(&d2)[0].text, s2)
			if testing.expect_value(t, len(blocks(&d2)[0].runs), 2) {
				testing.expect_value(t, blocks(&d2)[0].runs[1].style, Style{.Code})
			}
			destroy(&d2)
		}
	}
	for unit in ([?]string{"$", ":", "1", "_", "~", "-", "^"}) {
		src := rep(unit, N)
		defer delete(src)
		d, ok := expect_linear(t, src)
		if ok {
			bs := blocks(&d)
			// a line of colons is a div fence and shows nothing
			if testing.expect_value(t, len(bs), 0 if unit == ":" else 1) && len(bs) == 1 {
				switch unit {
				case "~":
					// an unclosed tilde fence shows the whole source as code
					testing.expect_value(t, bs[0].kind, Kind.Code)
					testing.expect_value(t, bs[0].text, src)
				case "-":
					testing.expect_value(t, bs[0].kind, Kind.Rule)
				case:
					testing.expect_value(t, bs[0].kind, Kind.Paragraph)
					testing.expect_value(t, bs[0].text, src)
				}
			}
			destroy(&d)
		}
	}
	{
		// a line of nothing but stars is a thematic break
		src := rep("*", N)
		defer delete(src)
		d, ok := expect_linear(t, src)
		if ok {
			testing.expect_value(t, brief(&d), "R@0:")
			destroy(&d)
		}
		// stars between letters are inline literal text
		s2 := build("a", "*", N, "", 0, "b")
		defer delete(s2)
		d2, ok2 := expect_linear(t, s2)
		if ok2 {
			testing.expect_value(t, blocks(&d2)[0].text, s2)
			destroy(&d2)
		}
	}
	{
		src := rep("\\*", N / 2)
		defer delete(src)
		d, ok := expect_linear(t, src)
		if ok {
			testing.expect_value(t, len(blocks(&d)[0].text), N / 2)
			destroy(&d)
		}
	}
	{
		// many short lines join into one paragraph
		src := rep("a\n", 300_000)
		defer delete(src)
		d, ok := expect_linear(t, src)
		if ok {
			testing.expect_value(t, len(blocks(&d)), 1)
			testing.expect_value(t, len(blocks(&d)[0].text), 2 * 300_000 - 1)
			destroy(&d)
		}
	}
	{
		// unmatched openers that all fail at once
		for unit in ([?]string{"[a](", "![a](x){", "$`", "`a", "{-a", "*a ", "'a "}) {
			src := rep(unit, 20_000)
			defer delete(src)
			d, err := parse(src, context.allocator)
			testing.expect(t, err == .None || err == .Depth_Limit, "bounded outcome")
			if err == .None {
				s := stats(&d)
				testing.expect(t, s.scan_steps + s.probes <= 10 * len(src) + 64, "linear")
			}
			destroy(&d)
		}
	}
}

@(test)
repeated_attribute_tails_commit_one_construct :: proc(t: ^testing.T) {
	for unit in ([?]string{"![a](x){", "[a](x){"}) {
		for n in ([?]int{1, 2, 4, 8, 16, 32, 64}) {
			src := rep(unit, n)
			defer delete(src)
			d, ok := expect_linear(t, src, 6)
			if ok {
				testing.expect_value(t, len(image_targets(&d)), 1 if unit[0] == '!' else 0)
				bs := blocks(&d)
				last := bs[len(bs) - 1]
				lr := last.runs[len(last.runs) - 1]
				// The suffix starting at the first brace is literal and unlinked.
				want := src[len(unit) - 1:]
				testing.expect_value(t, last.text[lr.text.lo:lr.text.hi], want)
				testing.expect(t, !lr.linked)
				destroy(&d)
			}
		}
		// 65 copies exceed the brace depth budget
		src := rep(unit, 65)
		defer delete(src)
		expect_error(t, src, .Depth_Limit)
	}
}

@(test)
work_scales_linearly_when_the_input_doubles :: proc(t: ^testing.T) {
	work :: proc(t: ^testing.T, n: int) -> int {
		src := rep("a [b](c) `d` $`e` ![f](g) {-h-} ... ", n)
		defer delete(src)
		d, ok := must_parse(t, src)
		if !ok {
			return 0
		}
		defer destroy(&d)
		s := stats(&d)
		return s.scan_steps + s.probes
	}
	w1 := work(t, 1000)
	w2 := work(t, 2000)
	w4 := work(t, 4000)
	testing.expect(t, w1 > 0, "work is counted")
	testing.expect(t, w2 <= 2 * w1 + 64, "doubling doubles the work at most")
	testing.expect(t, w4 <= 2 * w2 + 64, "doubling doubles the work at most")
	testing.expect(t, w2 >= w1, "work is monotone")
}

@(test)
large_plain_text_allocates_geometrically :: proc(t: ^testing.T) {
	src := rep("word ", 200_000)
	defer delete(src)
	f := Fail_Alloc {
		backing = context.allocator,
	}
	a := runtime.Allocator {
		procedure = fail_alloc_proc,
		data      = &f,
	}
	d, err := parse(src, a)
	testing.expect_value(t, err, Error.None)
	// One paragraph: a small fixed number of owners plus logarithmic growth.
	testing.expect(t, f.count <= 120, "allocation count is logarithmic in the input")
	testing.expect(t, f.count >= 3, "allocations are counted")
	destroy(&d)
}

@(test)
zero_length_and_nil_entry_points :: proc(t: ^testing.T) {
	var_nil: ^Document
	testing.expect_value(t, source_text(var_nil), "")
	testing.expect(t, blocks(var_nil) == nil)
	testing.expect(t, requests(var_nil) == nil)
	testing.expect(t, image_targets(var_nil) == nil)
	testing.expect_value(t, stats(var_nil), Stats{})
	destroy(var_nil)
	zero: Document
	testing.expect_value(t, source_text(&zero), "")
	testing.expect(t, blocks(&zero) == nil)
	destroy(&zero)
	r, err := render(&zero, 0, Provider{}, context.allocator)
	testing.expect_value(t, err, Error.Bad_Index)
	testing.expect(t, r.storage == nil)
	r2, err2 := render(nil, 0, Provider{}, context.allocator)
	testing.expect_value(t, err2, Error.Bad_Index)
	testing.expect(t, r2.storage == nil)
	// The zero reply carries Status.Text (ordinal 0) but no payload.
	rep0 := view(nil)
	testing.expect_value(t, rep0.status, Status.Text)
	testing.expect_value(t, rep0.text, "")
	testing.expect(t, rep0.pages == nil)
	zr: Result
	rep1 := view(&zr)
	testing.expect_value(t, rep1.text, "")
	testing.expect(t, rep1.pages == nil)
	result_destroy(nil)
	result_destroy(&zr)
}
