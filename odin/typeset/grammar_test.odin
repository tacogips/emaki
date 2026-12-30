#+test
package typeset

// Grammar, translation, layout policy and allocation tests. No compiler or
// process is involved: these run on every platform and decide what may reach
// a launch at all. Inputs marked original are copied from the pinned Rust
// tests at 6937479572a8e8fa83aecd514469fa73a44d409d.

import "core:strings"
import "core:testing"
import m "../markup"

body_of :: proc(syntax: m.Syntax, text: string) -> (out: string, fail: Fail) {
	e: Emitter
	emitter_init(&e, context.allocator)
	defer emitter_destroy(&e)
	ok := parse_body(&e, syntax, trim_ws(text))
	if !ok || e.fail != .None {
		if e.fail == .None {
			return "", .Reject
		}
		return "", e.fail
	}
	return strings.clone(string(e.buf[:])), .None
}

fail_of :: proc(syntax: m.Syntax, text: string) -> Fail {
	got, fail := body_of(syntax, text)
	delete(got)
	return fail
}

expect_body :: proc(t: ^testing.T, syntax: m.Syntax, text, want: string, loc := #caller_location) {
	got, fail := body_of(syntax, text)
	defer delete(got)
	testing.expect_value(t, fail, Fail.None, loc)
	testing.expectf(t, got == want, "got %q want %q", got, want, loc = loc)
}

expect_reject :: proc(t: ^testing.T, syntax: m.Syntax, text: string, loc := #caller_location) {
	got, fail := body_of(syntax, text)
	defer delete(got)
	testing.expectf(t, fail == .Reject, "expected a grammar rejection of %q, got %v", text, fail, loc = loc)
}

@(test)
typst_document_is_reemitted_from_templates :: proc(t: ^testing.T) {
	// original: standalone_typeset_pages
	expect_body(
		t,
		.Typst,
		"= Test\n\n$ x^2 $\n\n#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)",
		"= #\"Test\"\n$ x^2 $\n\n#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)\n",
	)
	expect_body(t, .Typst, "= First\n#pagebreak()\n= Second", "= #\"First\"\n#pagebreak()\n= #\"Second\"\n")
	expect_body(t, .Typst, "*Bold* and _it_ with $x^2$", "#strong[#\"Bold\"]#\" and \"#emph[#\"it\"]#\" with \"$x^2$\n\n")
}

@(test)
math_is_translated_from_both_front_ends :: proc(t: ^testing.T) {
	// original: djot_embeds_and_literal_code
	expect_body(t, .Typst_Math, "T = 2 pi sqrt(r^3 / (G M))", "$ T = 2 pi sqrt(r^3 / (G M)) $\n")
	expect_body(t, .Typst_Math, "x^2", "$ x^2 $\n")
	expect_body(t, .Latex_Math, "a = v^2/r", "$ a = v^2 \\/ r $\n")
	expect_body(t, .Latex_Math, "F = G\\frac{m_1 m_2}{r^2}", "$ F = G frac(m_1 m_2, r^2) $\n")
	expect_body(t, .Latex, "\\frac{1}{2} m v^2", "$ frac(1, 2) m v^2 $\n\n")
	expect_body(t, .Latex_Math, "\\sqrt{x_i^{2}} + \\alpha \\cdot \\pi", "$ sqrt(x_i^(2)) + alpha dot pi $\n")
	expect_body(t, .Latex_Math, "\\sum_{i=1}^{n} i \\leq \\infty", "$ sum_(i = 1)^(n) i <= infinity $\n")
	expect_body(t, .Latex_Math, "x^10", "$ x^1 0 $\n")
	// text in a formula is a string
	expect_body(t, .Latex_Math, "\\text{no}", "$ \"no\" $\n")
}

@(test)
latex_document_is_translated_without_expansion :: proc(t: ^testing.T) {
	// original: standalone_typeset_pages
	source :=
		"\\documentclass{article}\n\\begin{document}\n\\section{Orbit}\nA \\textbf{command} and \\emph{environment}.\n" +
		"\\subsection{Gravity}\nThe acceleration is $a = v^2/r$.\n\\[F = G\\frac{m_1 m_2}{r^2}\\]\n\\end{document}"
	expect_body(
		t,
		.Latex,
		source,
		"= #\"Orbit\"\n#\"A \"#strong[#\"command\"]#\" and \"#emph[#\"environment\"]#\".\"#\" \"\n\n" +
		"== #\"Gravity\"\n#\"The acceleration is \"$a = v^2 \\/ r$#\".\"#\" \"\n\n$ F = G frac(m_1 m_2, r^2) $\n\n",
	)
	expect_body(t, .Latex, "\\begin{equation*}x^2\\end{equation*}", "$ x^2 $\n\n")
	expect_body(t, .Latex, "50\\% of \\$5 \\& more", "#\"50\"#\"% of \"#\"$5 \"#\"& more\"\n\n")
}

@(test)
shapes_labels_and_attributes_are_typed :: proc(t: ^testing.T) {
	expect_body(
		t,
		.Typst_Fragment,
		"#rect(width: 50%, height: 12.5mm, fill: red, stroke: 2pt + navy)[#text(size: 10pt, weight: \"bold\", fill: white)[Label]]",
		"#rect(width: 50%, height: 12.5mm, fill: red, stroke: 2pt + navy)[#text(size: 10pt, weight: 700, fill: white)[#\"Label\"]]\n",
	)
	expect_body(t, .Typst_Fragment, "#square(size: 1cm, fill: lime)[Hi]", "#square(size: 1cm, fill: lime)[#\"Hi\"]\n")
	expect_body(t, .Typst_Fragment, "#ellipse(width: 2in, height: 10pt, stroke: 1pt)", "#ellipse(width: 2in, height: 10pt, stroke: 1pt)\n")
	expect_body(t, .Typst_Fragment, "#line(length: 40pt, angle: -45deg, stroke: 3pt + red)", "#line(length: 40pt, angle: -45deg, stroke: 3pt + red)\n")
	expect_body(
		t,
		.Typst_Fragment,
		"#polygon(fill: teal, (0pt, 0pt), (20pt, 0pt), (10pt, -15pt))",
		"#polygon(fill: teal, (0pt, 0pt), (20pt, 0pt), (10pt, -15pt))\n",
	)
	expect_body(t, .Typst_Fragment, "#text(weight: 300)[Light]", "#text(weight: 300)[#\"Light\"]\n\n")
	expect_body(t, .Typst_Fragment, "#circle(radius: 12.340pt, fill: orange)", "#circle(radius: 12.34pt, fill: orange)\n")
}

@(test)
text_literals_and_escapes_stay_literal :: proc(t: ^testing.T) {
	expect_body(t, .Typst, "a \\* b", "#\"a \"#\"* b\"\n\n")
	expect_body(t, .Typst, "a < b @ c ~ d `x`", "#\"a < b @ c ~ d `x`\"\n\n")
	// fragments keep quotes literal, standalone documents treat them as markup
	expect_body(t, .Typst_Fragment, "say \"hi\" \\\\ done", "#\"say \\\"hi\\\" \"#\"\\\\ done\"\n\n")
	expect_body(t, .Typst, "日本語 テキスト", "#\"日本語 テキスト\"\n\n")
	// a raw hash can never reach the output as code
	expect_reject(t, .Typst, "text #read(\"x\") more")
	expect_reject(t, .Typst, "a \\q b")
}

@(test)
rejected_inputs_never_reach_a_launch :: proc(t: ^testing.T) {
	// originals: rejected_inputs_remain_visible
	for src in ([]string{"#read(\"private.txt\")", "#import \"@preview/example:1.0.0\"", "#while true {}", "#eval(\"1+1\")", "#rect("}) {
		expect_reject(t, .Typst, src)
		expect_reject(t, .Typst_Fragment, src)
	}
	expect_reject(t, .Latex, "\\newcommand{\\foo}{\\foo}")
	// variants: macro, file, set, show, let, include, nested call, dynamic content
	for src in ([]string {
			"#let x = 1", "#set page(width: 1pt)", "#show: it => it", "#include \"a.typ\"", "#image(\"a.png\")",
			"#raw(\"x\")", "#\"string\"", "#rect(width: rect(), height: 1pt)", "#rect(width: 1pt, height: 1pt, fill: rgb(\"#000\"))",
			"#rect(width: 4097pt, height: 1pt, fill: red)", "#rect(width: 4096.001pt, height: 1pt, fill: red)",
			"#rect(width: 1.2345pt, height: 1pt, fill: red)", "#rect(width: 12345pt, height: 1pt, fill: red)",
			"#rect(width: 0pt, height: 1pt, fill: red)", "#rect(width: -1pt, height: 1pt, fill: red)",
			"#rect(width: 1px, height: 1pt, fill: red)", "#rect(width: 1em, height: 1pt, fill: red)",
			"#rect(width: 1 pt, height: 1pt, fill: red)", "#rect(width: 101%, height: 1pt, fill: red)",
			"#rect(width: 1pt, height: 50%, fill: red)", "#rect(width: 1pt, height: 1pt, fill: red, fill: blue)",
			"#rect(width: 1pt, height: 1pt, color: red)", "#rect(width: 1pt, fill: red)", "#rect(width: 1pt, height: 1pt, fill: pink)",
			"#rect(width: 1pt, height: 1pt)[#raw(\"x\")]", "#rect(width: 1pt, height: 1pt)[a#b]", "#line(length: 1pt)[x]",
			"#polygon((0pt, 0pt), (1pt, 1pt))", "#text(size: 300pt)[x]", "#text(weight: 150)[x]", "#pagebreak(weak: true)",
			"#pagebreak() extra", "#unknown()", "#rect(width: 1pt, height: 1pt) trailing", "*unclosed", "_a *b_ c*", "$x", "$$",
			"$ $", "= ", "=======  seven", "= $ $",
		}) {
		expect_reject(t, .Typst_Fragment, src)
	}
	for src in ([]string {
			"\\input{x}", "\\include{x}", "\\def\\a{b}", "\\usepackage{x}", "\\write18{x}", "\\documentclass{book}\n\\begin{document}x\\end{document}",
			"\\begin{document}x", "\\foo", "\\textbf{x", "\\textbf{\\unknown{x}}", "$a$$b$", "\\section{}", "x & y",
			"\\section{A}\\section", "$$x", "\\[x", "\\(x",
		}) {
		expect_reject(t, .Latex, src)
	}
	for src in ([]string {
			"$x$", "a\\\\b", "\\frac{1", "\\frac{1}", "\\sqrt", "x^", "^x", "x^^2",
			"\\newcommand{\\a}{b}", "x}", "a & b", "\\unknown", "",
		}) {
		expect_reject(t, .Latex_Math, src)
	}
	// what the slice emaki-typeset-latex accepts
	expect_body(t, .Latex, "{x}", "#\"x\"\n\n")
	expect_body(
		t,
		.Latex,
		"\\begin{tabular}{c}x\\end{tabular}",
		"#table(columns: 1, align: (center, ), stroke: none, [#\"x\"], )\n\n",
	)
	expect_body(t, .Latex_Math, "\\left[ x \\right]", "$ lr(\\[ x \\]) $\n")
	expect_body(t, .Latex_Math, "{x}", "$ class(\"normal\", x) $\n")
	expect_body(t, .Latex_Math, "()(", "$ \\( \\) \\( $\n")
	expect_body(t, .Latex_Math, "\\frac{1,2}{3}", "$ frac(1 \\, 2, 3) $\n")
	expect_body(t, .Latex_Math, "\\frac12", "$ frac(1, 2) $\n")
	for src in ([]string{"x^", "frac(1)", "frac(1, 2, 3)", "sqrt(1, 2)", "sqrt x", "foo(x)", "a ^ ^ b", "(x", "x)", "\"s\"", "#x", "x; y"}) {
		expect_reject(t, .Typst_Math, src)
	}
}

@(test)
nesting_depth_is_bounded_at_64 :: proc(t: ^testing.T) {
	build :: proc(open, inner, close: string, n: int) -> string {
		sb: strings.Builder
		strings.builder_init(&sb)
		for _ in 0 ..< n {
			strings.write_string(&sb, open)
		}
		strings.write_string(&sb, inner)
		for _ in 0 ..< n {
			strings.write_string(&sb, close)
		}
		return strings.to_string(sb)
	}
	for depth in ([]int{64, 65}) {
		want := Fail.None if depth == 64 else Fail.Reject
		text := build("\\textbf{", "x", "}", depth)
		testing.expect_value(t, fail_of(.Latex, text), want)
		delete(text)
		math := build("\\sqrt{", "x", "}", depth)
		testing.expect_value(t, fail_of(.Latex_Math, math), want)
		delete(math)
		parens := build("(", "x", ")", depth)
		testing.expect_value(t, fail_of(.Typst_Math, parens), want)
		delete(parens)
	}
}

@(test)
numeric_extremes_are_admitted_exactly_at_the_limit :: proc(t: ^testing.T) {
	expect_body(t, .Typst_Fragment, "#rect(width: 4096pt, height: 4096pt, fill: red)", "#rect(width: 4096pt, height: 4096pt, fill: red)\n")
	expect_body(t, .Typst_Fragment, "#rect(width: 100%, height: 0.001pt, fill: red)", "#rect(width: 100%, height: 0.001pt, fill: red)\n")
	// vertices: 32 admitted, 33 rejected
	for count in ([]int{32, 33}) {
		sb: strings.Builder
		strings.builder_init(&sb)
		strings.write_string(&sb, "#polygon(fill: red")
		for i in 0 ..< count {
			strings.write_string(&sb, ", (")
			strings.write_int(&sb, i)
			strings.write_string(&sb, "pt, 0pt)")
		}
		strings.write_string(&sb, ")")
		src := strings.to_string(sb)
		testing.expect_value(t, fail_of(.Typst_Fragment, src), Fail.None if count == 32 else Fail.Reject)
		delete(src)
	}
	// labels: 256 bytes admitted, 257 rejected
	for size in ([]int{MAX_LABEL, MAX_LABEL + 1}) {
		label := strings.repeat("a", size)
		src := strings.concatenate({"#rect(width: 1pt, height: 1pt)[", label, "]"})
		testing.expect_value(t, fail_of(.Typst_Fragment, src), Fail.None if size == MAX_LABEL else Fail.Reject)
		delete(label)
		delete(src)
	}
}

@(test)
node_and_emit_budgets_are_charged_before_appending :: proc(t: ^testing.T) {
	// 65536 nodes admitted, one more rejected
	for count in ([]int{MAX_NODES, MAX_NODES + 1}) {
		text := strings.repeat("#pagebreak()\n", count)
		testing.expect_value(t, fail_of(.Typst, text), Fail.None if count == MAX_NODES else Fail.Reject)
		delete(text)
	}
	e: Emitter
	emitter_init(&e, context.allocator)
	defer emitter_destroy(&e)
	filler := strings.repeat("x", MAX_EMIT - 1)
	defer delete(filler)
	testing.expect(t, put(&e, filler))
	testing.expect(t, put_byte(&e, 'y'))
	testing.expect_value(t, len(e.buf), MAX_EMIT)
	testing.expect(t, !put_byte(&e, 'z'))
	testing.expect_value(t, e.fail, Fail.Reject)
	testing.expect_value(t, len(e.buf), MAX_EMIT)
	// a single literal run over 65536 bytes is refused
	big := strings.repeat("a", MAX_TEXT_RUN + 1)
	defer delete(big)
	expect_reject(t, .Typst, big)
	ok := strings.repeat("a", MAX_TEXT_RUN)
	defer delete(ok)
	want := strings.concatenate({"#\"", ok, "\"\n\n"})
	defer delete(want)
	expect_body(t, .Typst_Fragment, ok, want)
}

@(test)
layout_policy_matches_the_historical_page_rules :: proc(t: ^testing.T) {
	plan :: proc(syntax: m.Syntax, text: string) -> (Layout, bool) {
		e: Emitter
		emitter_init(&e, context.allocator)
		defer emitter_destroy(&e)
		if !parse_body(&e, syntax, trim_ws(text)) {
			return {}, false
		}
		return plan_layout(&e, syntax)
	}
	l, ok := plan(.Typst_Fragment, "#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)")
	testing.expect(t, ok)
	testing.expect(t, !l.width_fixed && !l.height_fixed)
	testing.expect_value(t, l.width_pt, u64(68 + 28))
	l, ok = plan(.Typst_Fragment, "#rect(width: 50%, height: 18pt, fill: blue)")
	testing.expect(t, ok && l.width_fixed && l.width_pt == 480)
	l, ok = plan(.Typst, "#rect(width: 68pt, height: 18pt, fill: blue)")
	testing.expect(t, ok && l.width_fixed, "standalone documents use the fixed width")
	l, ok = plan(.Typst_Math, "x^2")
	testing.expect(t, ok && !l.width_fixed)
	l, ok = plan(.Latex_Math, "\\frac{1}{2}")
	testing.expect(t, ok && !l.width_fixed)
	l, ok = plan(.Typst, "= First\n#pagebreak()\n= Second")
	testing.expect(t, ok && l.min_pages == 2 && l.max_pages == 2)

	// 30 paragraphs emit 60 LF bytes, 31 emit 62
	for n in ([]int{30, 31}) {
		sb: strings.Builder
		strings.builder_init(&sb)
		for i in 0 ..< n {
			if i > 0 {
				strings.write_string(&sb, "\n\n")
			}
			strings.write_string(&sb, "p")
		}
		text := strings.to_string(sb)
		l, ok = plan(.Typst, text)
		testing.expect(t, ok)
		testing.expect_value(t, l.height_fixed, n == 31)
		delete(text)
	}
	// 3000 emitted bytes are auto height, 3001 fixed height
	for n in ([]int{2995, 2996}) {
		text := strings.repeat("a", n)
		l, ok = plan(.Typst, text)
		testing.expect(t, ok)
		testing.expect_value(t, l.height_fixed, n == 2996)
		delete(text)
	}
	// an unbounded estimate is rejected before any process exists
	huge := strings.repeat("a", 60000)
	defer delete(huge)
	two := strings.concatenate({huge, "\n", huge})
	defer delete(two)
	_, ok = plan(.Typst, two)
	testing.expect(t, !ok)
	// too many explicit pages
	text := strings.repeat("= a\n#pagebreak()\n", 33)
	defer delete(text)
	_, ok = plan(.Typst, text)
	testing.expect(t, !ok)
	// a single shape taller than the auto page limit
	_, ok = plan(.Typst, "#rect(width: 1pt, height: 4096pt, fill: red)")
	testing.expect(t, !ok)
}

@(test)
placement_pairs_are_closed :: proc(t: ^testing.T) {
	want :: proc(s: m.Syntax, p: m.Placement) -> bool {
		switch s {
		case .Typst:
			return p == .Standalone
		case .Typst_Fragment, .Typst_Math:
			return p == .Block
		case .Latex:
			return p == .Standalone || p == .Block
		case .Latex_Math:
			return p == .Inline || p == .Display || p == .Block
		}
		return false
	}
	for s in m.Syntax {
		for p in m.Placement {
			testing.expectf(t, placement_ok(s, p) == want(s, p), "%v/%v", s, p)
		}
	}
}

@(test)
allocation_failures_leave_nothing_behind :: proc(t: ^testing.T) {
	cfg := Config{}
	failed, succeeded := 0, 0
	// A clean run counts the allocation requests, then every request index is refused once.
	probe: Frame
	frame_init(&probe, &cfg, context.allocator, Hooks{})
	pt, pfail := translate(
		&probe,
		.Typst,
		"= Test\n\n*Bold* $x^2$\n\n#rect(width: 68pt, height: 18pt, fill: blue)[Label]\n#pagebreak()\n= Two",
	)
	testing.expect_value(t, pfail, Fail.None)
	total := probe.budget.requests
	delete(pt.source, probe.a)
	frame_release(&probe)
	testing.expect(t, total >= 4, "a translation makes several allocation requests")
	for at in 0 ..< total + 4 {
		f: Frame
		frame_init(&f, &cfg, context.allocator, Hooks{})
		f.budget.fail_at = at
		f.budget.fail_count = 1
		tr, fail := translate(
			&f,
			.Typst,
			"= Test\n\n*Bold* $x^2$\n\n#rect(width: 68pt, height: 18pt, fill: blue)[Label]\n#pagebreak()\n= Two",
		)
		if fail == .None {
			succeeded += 1
			delete(tr.source, f.a)
		} else {
			testing.expect_value(t, fail, Fail.Oom)
			failed += 1
		}
		frame_release(&f)
		testing.expect_value(t, f.budget.live, 0)
	}
	testing.expect(t, failed >= 1, "the sweep must hit real allocation failures")
	// Shrinking resizes are counted but never refused, so not every index fails.
	testing.expect(t, failed * 2 >= total, "most request indexes must fail the translation")
	testing.expect(t, succeeded >= 4, "indexes past the last request never fail")
}

@(test)
budget_allocator_charges_resizes_and_limits :: proc(t: ^testing.T) {
	b: Budget
	budget_init(&b, context.allocator, 1000)
	a := budget_allocator(&b)
	p, err := make([]u8, 600, a)
	testing.expect(t, err == nil)
	testing.expect_value(t, b.live, 600)
	_, err2 := make([]u8, 401, a)
	testing.expect(t, err2 != nil, "one over the limit is refused")
	testing.expect_value(t, b.live, 600)
	q, err3 := make([]u8, 400, a)
	testing.expect(t, err3 == nil)
	testing.expect_value(t, b.live, 1000)
	delete(p, a)
	delete(q, a)
	testing.expect_value(t, b.live, 0)
	testing.expect_value(t, b.peak, 1000)
	testing.expect_value(t, b.refused, 1)
	d := make([dynamic]u8, 0, 0, a)
	for _ in 0 ..< 500 {
		append(&d, 1)
	}
	delete(d)
	testing.expect_value(t, b.live, 0)
}

@(test)
scalar_width_follows_rfc_3629 :: proc(t: ^testing.T) {
	bad := []string{"\xE0\x80\xAF", "\xED\xA0\x80", "\xED\xBF\xBF", "\xF0\x80\x80\xAF", "\xF4\x90\x80\x80", "\xF5\x80\x80\x80"}
	for s in bad {
		testing.expectf(t, scalar_width(s, 0) == 0, "%q must be refused", s)
	}
	good := []string{"ࠀ", "퟿", "\uE000", "\U00010000", "\U0010FFFF"}
	for s in good {
		testing.expectf(t, scalar_width(s, 0) == len(s), "%q must be admitted", s)
	}
	// Every code point, encoded by hand so that surrogates are produced too. The
	// policy also excludes controls, line separators and bidirectional controls.
	wrong, first := 0, u32(0)
	for r in u32(0) ..= 0x10FFFF {
		buf: [4]u8
		n := 0
		switch {
		case r < 0x80:
			buf[0], n = u8(r), 1
		case r < 0x800:
			buf[0], buf[1], n = u8(0xC0 | r >> 6), u8(0x80 | r & 0x3F), 2
		case r < 0x10000:
			buf[0], buf[1], buf[2], n = u8(0xE0 | r >> 12), u8(0x80 | r >> 6 & 0x3F), u8(0x80 | r & 0x3F), 3
		case:
			buf[0], buf[1], n = u8(0xF0 | r >> 18), u8(0x80 | r >> 12 & 0x3F), 4
			buf[2], buf[3] = u8(0x80 | r >> 6 & 0x3F), u8(0x80 | r & 0x3F)
		}
		refused := (r < 0x20 && r != '\t' && r != '\n') || (r >= 0x7F && r <= 0x9F) || (r >= 0xD800 && r <= 0xDFFF) ||
			(r >= 0x2028 && r <= 0x202E) || (r >= 0x2066 && r <= 0x2069)
		s := string(buf[:n])
		// a truncated encoding is never admitted
		if scalar_width(s, 0) != (0 if refused else n) || scalar_width(s[:n - 1], 0) != 0 {
			if wrong == 0 {
				first = r
			}
			wrong += 1
		}
	}
	testing.expectf(t, wrong == 0, "%d code points misjudged, the first is U+%X", wrong, first)
}

@(test)
front_ends_reject_malformed_utf8 :: proc(t: ^testing.T) {
	bad := []string{"\xE0\x80\xAF", "\xED\xA0\x80", "\xF0\x80\x80\xAF", "\xF4\x90\x80\x80", "\x80", "\xC3", "\xE2\x80", "\xF0\x90\x80"}
	syntaxes := []m.Syntax{.Typst, .Typst_Fragment, .Typst_Math, .Latex, .Latex_Math}
	for s in bad {
		// inside the input and cut off at its end
		text := strings.concatenate({"a ", s, " b"})
		defer delete(text)
		tail := strings.concatenate({"a ", s})
		defer delete(tail)
		for syn in syntaxes {
			testing.expectf(t, fail_of(syn, text) != .None, "%v accepted %q", syn, s)
			testing.expectf(t, fail_of(syn, tail) != .None, "%v accepted a trailing %q", syn, s)
		}
	}
}
