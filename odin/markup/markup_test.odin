#+test
package markup

// The nine tests of crates/emaki-markup/src/tests.rs (revision 6937479),
// re-expressed against the native document with hand-computed expectations,
// plus the independent named groups of design.md. Offsets in comments are byte
// positions counted by hand from the quoted fixtures. See tests.md for the
// map from each Rust assertion to native behavior or deferred engine work.

import "core:testing"

expect_run :: proc(t: ^testing.T, r: Run, text: Span, style: Style, lo, hi, line: int, loc := #caller_location) {
	testing.expect_value(t, r.text, text, loc = loc)
	testing.expect_value(t, r.style, style, loc = loc)
	testing.expect_value(t, r.at.bytes, Span{lo, hi}, loc = loc)
	testing.expect_value(t, r.at.line, line, loc = loc)
	testing.expect_value(t, r.request, -1, loc = loc)
}

@(test)
djot_structure_anchors_and_styles :: proc(t: ^testing.T) {
	src := "# 日本語\n\n*Strong* _emphasis_ [label](https://example.org).\n\n- item\n- another\n\n![photo](photo.png){width=\"80%\"}"
	d, ok := must_parse(t, src)
	if !ok {
		return
	}
	defer destroy(&d)
	testing.expect_value(t, len(src), 114)
	testing.expect_value(t, source_text(&d), src)
	bs := blocks(&d)
	if !testing.expect_value(t, len(bs), 5) {
		return
	}
	// H1 on line 0: "# " + three 3-byte scalars -> [0,11)
	testing.expect_value(t, bs[0].kind, Kind.Heading)
	testing.expect_value(t, bs[0].level, 1)
	testing.expect_value(t, bs[0].text, "日本語")
	testing.expect_value(t, bs[0].at, Anchor{{0, 11}, 0})
	// Paragraph on line 2: bytes [13,62)
	p := bs[1]
	testing.expect_value(t, p.kind, Kind.Paragraph)
	testing.expect_value(t, p.at, Anchor{{13, 62}, 2})
	testing.expect_value(t, p.text, "Strong emphasis label.")
	if testing.expect_value(t, len(p.runs), 6) {
		expect_run(t, p.runs[0], {0, 6}, {.Bold}, 14, 20, 2)
		expect_run(t, p.runs[1], {6, 7}, {}, 21, 22, 2)
		expect_run(t, p.runs[2], {7, 15}, {.Italic}, 23, 31, 2)
		expect_run(t, p.runs[3], {15, 16}, {}, 32, 33, 2)
		expect_run(t, p.runs[4], {16, 21}, {}, 34, 39, 2)
		testing.expect(t, p.runs[4].linked)
		testing.expect_value(t, p.runs[4].href, "https://example.org")
		expect_run(t, p.runs[5], {21, 22}, {}, 61, 62, 2)
		for r, i in p.runs {
			if i != 4 {
				testing.expect(t, !r.linked && r.href == "")
			}
		}
	}
	testing.expect_value(t, joined_runs(t, p), p.text)
	// Two depth-zero bullet items on lines 4 and 5
	testing.expect_value(t, bs[2].kind, Kind.List_Item)
	testing.expect_value(t, bs[2].marker, "•")
	testing.expect_value(t, bs[2].depth, 0)
	testing.expect_value(t, bs[2].text, "item")
	testing.expect_value(t, bs[2].at, Anchor{{64, 70}, 4})
	testing.expect_value(t, bs[3].marker, "•")
	testing.expect_value(t, bs[3].text, "another")
	testing.expect_value(t, bs[3].at, Anchor{{71, 80}, 5})
	// Image on line 7 with the width attribute consumed and not displayed
	testing.expect_value(t, bs[4].kind, Kind.Image)
	testing.expect_value(t, bs[4].target, "photo.png")
	testing.expect_value(t, bs[4].text, "photo")
	testing.expect_value(t, bs[4].at, Anchor{{82, 114}, 7})
	targets := image_targets(&d)
	if testing.expect_value(t, len(targets), 1) {
		testing.expect_value(t, targets[0], "photo.png")
	}
	testing.expect_value(t, len(requests(&d)), 0)
}

@(test)
standalone_typeset_pages :: proc(t: ^testing.T) {
	typ := "= Test\n\n$ x^2 $\n\n#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)"
	lat := "\\documentclass{article}\n\\begin{document}\n\\section{Orbit}\nA \\textbf{command} and \\emph{environment}.\n\\subsection{Gravity}\nThe acceleration is $a = v^2/r$.\n\\[F = G\\frac{m_1 m_2}{r^2}\\]\n\\end{document}"
	for c in ([?]struct {
			src: string,
			f:   Format,
			syn: Syntax,
		}{{typ, .Typst, .Typst}, {lat, .Latex, .Latex}}) {
		d, ok := must_parse(t, c.src, c.f)
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		rs := requests(&d)
		if !testing.expect_value(t, len(bs), 1) || !testing.expect_value(t, len(rs), 1) {
			return
		}
		testing.expect_value(t, bs[0].kind, Kind.Typeset)
		testing.expect_value(t, bs[0].text, c.src)
		testing.expect_value(t, bs[0].request, 0)
		testing.expect_value(t, bs[0].at, Anchor{{0, len(c.src)}, 0})
		testing.expect_value(t, rs[0].syntax, c.syn)
		testing.expect_value(t, rs[0].placement, Placement.Standalone)
		testing.expect_value(t, rs[0].at, Anchor{{0, len(c.src)}, 0})
		testing.expect_value(t, rs[0].body, Span{0, len(c.src)})
		testing.expect_value(t, len(image_targets(&d)), 0)
		if testing.expect_value(t, len(bs[0].runs), 1) {
			expect_run(t, bs[0].runs[0], {0, len(c.src)}, {.Code}, 0, len(c.src), 0)
		}
	}
	// Only the outer ASCII whitespace of the fallback text is trimmed; the
	// request keeps every byte.
	padded := "  \n= A\n\n"
	d, ok := must_parse(t, padded, .Typst)
	if !ok {
		return
	}
	defer destroy(&d)
	bs := blocks(&d)
	if testing.expect_value(t, len(bs), 1) {
		testing.expect_value(t, bs[0].text, "= A")
		testing.expect_value(t, bs[0].runs[0].at, Anchor{{3, 6}, 1})
		testing.expect_value(t, bs[0].at, Anchor{{0, len(padded)}, 0})
		testing.expect_value(t, requests(&d)[0].body, Span{0, len(padded)})
	}
}

@(test)
rejected_inputs_remain_visible :: proc(t: ^testing.T) {
	inputs := [?]string{"#read(\"private.txt\")", "#import \"@preview/example:1.0.0\"", "#while true {}", "#eval(\"1+1\")", "#rect("}
	for src in inputs {
		d, ok := must_parse(t, src, .Typst)
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if !testing.expect_value(t, len(bs), 1) {
			return
		}
		testing.expect_value(t, bs[0].kind, Kind.Typeset)
		testing.expect_value(t, bs[0].text, src)
		// No provider: visible fallback with Unsupported.
		r, err := render(&d, 0, Provider{}, context.allocator)
		testing.expect_value(t, err, Error.None)
		rep := view(&r)
		testing.expect_value(t, rep.status, Status.Unsupported)
		testing.expect_value(t, rep.text, src)
		result_destroy(&r)
		// A rejecting provider: Rejected with the same fallback.
		probe := Probe {
			reply = Reply{status = .Rejected, text = "ignored"},
		}
		r2, err2 := render(&d, 0, Provider{data = &probe, typeset = probe_typeset}, context.allocator)
		testing.expect_value(t, err2, Error.None)
		rep2 := view(&r2)
		testing.expect_value(t, rep2.status, Status.Rejected)
		testing.expect_value(t, rep2.text, src)
		testing.expect_value(t, probe.calls_typeset, 1)
		testing.expect_value(t, probe.last_body, src)
		result_destroy(&r2)
	}
	{
		src := "\\newcommand{\\foo}{\\foo}"
		d, ok := must_parse(t, src, .Latex)
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, blocks(&d)[0].text, src)
		testing.expect_value(t, requests(&d)[0].syntax, Syntax.Latex)
	}
	// Closed Djot typst div whose body does not compile: visible fallback,
	// then the following paragraph on its own line.
	src := "::: typst\n#rect(\n:::\n\nAfter\n"
	d, ok := must_parse(t, src)
	if !ok {
		return
	}
	defer destroy(&d)
	bs := blocks(&d)
	if !testing.expect_value(t, len(bs), 2) {
		return
	}
	testing.expect_value(t, bs[0].kind, Kind.Typeset)
	testing.expect_value(t, bs[0].text, "#rect(")
	testing.expect_value(t, bs[0].at, Anchor{{0, 20}, 0})
	testing.expect_value(t, requests(&d)[0].body, Span{10, 17})
	testing.expect_value(t, requests(&d)[0].syntax, Syntax.Typst_Fragment)
	testing.expect_value(t, requests(&d)[0].placement, Placement.Block)
	testing.expect_value(t, bs[1].kind, Kind.Paragraph)
	testing.expect_value(t, bs[1].text, "After")
	testing.expect_value(t, bs[1].at.line, 4)
}

DJOT_EMBEDS :: "The acceleration is $`a = v^2/r`.\n\n$$`F = G\\frac{m_1 m_2}{r^2}`\n\n::: typst-math\nT = 2 pi sqrt(r^3 / (G M))\n:::\n\n::: typst\n#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)\n:::\n\n::: latex\n\\frac{1}{2} m v^2\n:::\n\n```text\n::: typst\n#circle(radius: 100pt)\n:::\n```\n"

@(test)
djot_embeds_and_literal_code :: proc(t: ^testing.T) {
	src := DJOT_EMBEDS
	d, ok := must_parse(t, src)
	if !ok {
		return
	}
	defer destroy(&d)
	testing.expect_value(t, len(src), 290)
	rs := requests(&d)
	bs := blocks(&d)
	if !testing.expect_value(t, len(rs), 5) || !testing.expect_value(t, len(bs), 6) {
		return
	}
	// Inline `a = v^2/r` on line 0: construct [20,32), body [22,31).
	testing.expect_value(t, rs[0].syntax, Syntax.Latex_Math)
	testing.expect_value(t, rs[0].placement, Placement.Inline)
	testing.expect_value(t, rs[0].at, Anchor{{20, 32}, 0})
	testing.expect_value(t, rs[0].body, Span{22, 31})
	// Display math on line 2: construct [35,63), body [38,62).
	testing.expect_value(t, rs[1].syntax, Syntax.Latex_Math)
	testing.expect_value(t, rs[1].placement, Placement.Display)
	testing.expect_value(t, rs[1].at, Anchor{{35, 63}, 2})
	testing.expect_value(t, rs[1].body, Span{38, 62})
	// typst-math div line 4: [65,110), body [80,107) including the final LF.
	testing.expect_value(t, rs[2].syntax, Syntax.Typst_Math)
	testing.expect_value(t, rs[2].placement, Placement.Block)
	testing.expect_value(t, rs[2].at, Anchor{{65, 110}, 4})
	testing.expect_value(t, rs[2].body, Span{80, 107})
	// typst div line 8: [112,206), body [122,203).
	testing.expect_value(t, rs[3].syntax, Syntax.Typst_Fragment)
	testing.expect_value(t, rs[3].at, Anchor{{112, 206}, 8})
	testing.expect_value(t, rs[3].body, Span{122, 203})
	// latex div line 13: [208,239), body [218,236).
	testing.expect_value(t, rs[4].syntax, Syntax.Latex)
	testing.expect_value(t, rs[4].at, Anchor{{208, 239}, 13})
	testing.expect_value(t, rs[4].body, Span{218, 236})
	// Block order, kinds, owners and fallback text.
	testing.expect_value(t, bs[0].kind, Kind.Paragraph)
	testing.expect_value(t, bs[0].request, -1)
	testing.expect_value(t, bs[0].text, "The acceleration is a = v^2/r.")
	testing.expect_value(t, bs[1].kind, Kind.Typeset)
	testing.expect_value(t, bs[1].request, 1)
	testing.expect_value(t, bs[1].text, "F = G\\frac{m_1 m_2}{r^2}")
	testing.expect_value(t, bs[2].request, 2)
	testing.expect_value(t, bs[2].text, "T = 2 pi sqrt(r^3 / (G M))")
	testing.expect_value(t, bs[3].request, 3)
	testing.expect_value(t, bs[3].text, "#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)")
	testing.expect_value(t, bs[4].request, 4)
	testing.expect_value(t, bs[4].text, "\\frac{1}{2} m v^2")
	// The literal text fence keeps its inner div inert and visible (line 17).
	testing.expect_value(t, bs[5].kind, Kind.Code)
	testing.expect_value(t, bs[5].at, Anchor{{241, 289}, 17})
	testing.expect_value(t, bs[5].text, "::: typst\n#circle(radius: 100pt)\n:::\n")
	testing.expect_value(t, bs[5].request, -1)
	if testing.expect_value(t, len(bs[5].runs), 1) {
		testing.expect_value(t, bs[5].runs[0].style, Style{})
	}
	// Inline math run ownership.
	p := bs[0]
	if testing.expect_value(t, len(p.runs), 3) {
		expect_run(t, p.runs[0], {0, 20}, {}, 0, 20, 0)
		testing.expect_value(t, p.runs[1].request, 0)
		testing.expect_value(t, p.runs[1].style, Style{.Code})
		testing.expect_value(t, p.runs[1].text, Span{20, 29})
		testing.expect_value(t, p.runs[1].at, Anchor{{20, 32}, 0})
		expect_run(t, p.runs[2], {29, 30}, {}, 32, 33, 0)
	}
	// Each typeset block's sole run has request -1 and style {Code}.
	for i in 1 ..= 4 {
		if testing.expect_value(t, len(bs[i].runs), 1) {
			testing.expect_value(t, bs[i].runs[0].request, -1)
			testing.expect_value(t, bs[i].runs[0].style, Style{.Code})
		}
	}
	// Text substitution for the inline request only; the other four go to pages.
	inline_probe := Probe {
		reply = Reply{status = .Text, text = "formula"},
	}
	page_probe := Probe {
		reply = Reply{status = .Pages, pages = []Page{{png = PNG_OK[:], width = 10, height = 20}}},
	}
	prov := Provider{data = &inline_probe, inline_math = probe_inline}
	prov2 := Provider{data = &page_probe, typeset = probe_typeset}
	r0, e0 := render(&d, 0, Provider{data = &inline_probe, inline_math = probe_inline, typeset = probe_typeset}, context.allocator)
	testing.expect_value(t, e0, Error.None)
	rep := view(&r0)
	testing.expect_value(t, rep.status, Status.Text)
	testing.expect_value(t, substituted(bs[0], 1, rep.text), "The acceleration is formula.")
	testing.expect_value(t, inline_probe.calls_inline, 1)
	testing.expect_value(t, inline_probe.calls_typeset, 0)
	result_destroy(&r0)
	_ = prov
	pages := 0
	for i in 1 ..< 5 {
		r, e := render(&d, i, prov2, context.allocator)
		testing.expect_value(t, e, Error.None)
		if view(&r).status == .Pages {
			pages += 1
		}
		result_destroy(&r)
	}
	testing.expect_value(t, pages, 4)
	// Without an inline route all five requests are eligible for pages.
	pages = 0
	for i in 0 ..< 5 {
		r, e := render(&d, i, prov2, context.allocator)
		testing.expect_value(t, e, Error.None)
		if view(&r).status == .Pages {
			pages += 1
		}
		result_destroy(&r)
	}
	testing.expect_value(t, pages, 5)
}

@(test)
fenced_math_and_unclosed_source_are_visible :: proc(t: ^testing.T) {
	src := "```typst-math\nx^2\n```\n\n::: latex\n\\frac{1}{"
	d, ok := must_parse(t, src)
	if !ok {
		return
	}
	defer destroy(&d)
	testing.expect_value(t, len(src), 42)
	bs := blocks(&d)
	rs := requests(&d)
	if !testing.expect_value(t, len(bs), 2) || !testing.expect_value(t, len(rs), 1) {
		return
	}
	testing.expect_value(t, bs[0].kind, Kind.Typeset)
	testing.expect_value(t, bs[0].text, "x^2")
	testing.expect_value(t, bs[0].at, Anchor{{0, 21}, 0})
	testing.expect_value(t, rs[0].syntax, Syntax.Typst_Math)
	testing.expect_value(t, rs[0].body, Span{14, 18})
	testing.expect_value(t, bs[1].kind, Kind.Code)
	testing.expect_value(t, bs[1].at, Anchor{{23, 42}, 4})
	testing.expect_value(t, bs[1].text, "::: latex\n\\frac{1}{")
	testing.expect_value(t, bs[1].request, -1)
}

@(test)
images_without_alt_remain_visible :: proc(t: ^testing.T) {
	d, ok := must_parse(t, "![](photo.png)")
	if !ok {
		return
	}
	defer destroy(&d)
	bs := blocks(&d)
	if !testing.expect_value(t, len(bs), 1) {
		return
	}
	testing.expect_value(t, bs[0].kind, Kind.Image)
	testing.expect_value(t, bs[0].text, "")
	testing.expect_value(t, len(bs[0].runs), 0)
	testing.expect_value(t, bs[0].target, "photo.png")
	testing.expect_value(t, bs[0].at, Anchor{{0, 14}, 0})
	testing.expect_value(t, len(image_targets(&d)), 1)
}

@(test)
explicit_page_break_is_preserved :: proc(t: ^testing.T) {
	src := "= First\n#pagebreak()\n= Second"
	d, ok := must_parse(t, src, .Typst)
	if !ok {
		return
	}
	defer destroy(&d)
	bs := blocks(&d)
	if !testing.expect_value(t, len(bs), 1) {
		return
	}
	testing.expect_value(t, bs[0].text, src)
	testing.expect_value(t, requests(&d)[0].body, Span{0, len(src)})
	// Multi-page transfer with tagged fixtures: two distinct ordered pages.
	one := [?]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 'A', 'A'}
	two := [?]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 'B'}
	pages := [2]Page{{png = one[:], width = 100, height = 50}, {png = two[:], width = 7, height = 9}}
	probe := Probe {
		reply = Reply{status = .Pages, pages = pages[:]},
	}
	r, err := render(&d, 0, Provider{data = &probe, typeset = probe_typeset}, context.allocator)
	testing.expect_value(t, err, Error.None)
	rep := view(&r)
	if testing.expect_value(t, len(rep.pages), 2) {
		testing.expect_value(t, rep.status, Status.Pages)
		testing.expect_value(t, rep.pages[0].width, u32(100))
		testing.expect_value(t, rep.pages[1].height, u32(9))
		testing.expect_value(t, rep.pages[0].png[8], u8('A'))
		testing.expect_value(t, len(rep.pages[0].png), 10)
		testing.expect_value(t, rep.pages[1].png[8], u8('B'))
		// Independent ownership: mutate the provider buffers and free the document.
		one[8] = 'Z'
		two[8] = 'Z'
		testing.expect(t, raw_data(rep.pages[0].png) != raw_data(one[:]))
		destroy(&d)
		testing.expect_value(t, rep.pages[0].png[8], u8('A'))
		testing.expect_value(t, rep.pages[1].png[8], u8('B'))
		testing.expect_value(t, view(&r).text, "")
	}
	result_destroy(&r)
	result_destroy(&r)
}

@(test)
asset_discovery_skips_typeset_and_literal_content :: proc(t: ^testing.T) {
	src := "::: typst\n![example](hidden.png)\n:::\n\n```text\n![](sample.png)\n```\n\n![](real.png)"
	d, ok := must_parse(t, src)
	if !ok {
		return
	}
	defer destroy(&d)
	bs := blocks(&d)
	if !testing.expect_value(t, len(bs), 3) {
		return
	}
	testing.expect_value(t, bs[0].kind, Kind.Typeset)
	testing.expect_value(t, bs[0].at, Anchor{{0, 36}, 0})
	testing.expect_value(t, requests(&d)[0].body, Span{10, 33})
	testing.expect_value(t, bs[1].kind, Kind.Code)
	testing.expect_value(t, bs[1].at, Anchor{{38, 65}, 4})
	testing.expect_value(t, bs[1].text, "![](sample.png)\n")
	testing.expect_value(t, bs[2].kind, Kind.Image)
	testing.expect_value(t, bs[2].at, Anchor{{67, 80}, 8})
	targets := image_targets(&d)
	if testing.expect_value(t, len(targets), 1) {
		testing.expect_value(t, targets[0], "real.png")
	}
	// The same source as Typst has no Djot targets and one opaque request.
	d2, ok2 := must_parse(t, src, .Typst)
	if !ok2 {
		return
	}
	defer destroy(&d2)
	testing.expect_value(t, len(image_targets(&d2)), 0)
	testing.expect_value(t, len(requests(&d2)), 1)
}

@(test)
embedded_drawing_requests_keep_exact_source :: proc(t: ^testing.T) {
	abs := "::: typst\n#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)\n:::\n"
	d, ok := must_parse(t, abs)
	if !ok {
		return
	}
	defer destroy(&d)
	testing.expect_value(t, len(abs), 95)
	rs := requests(&d)
	if testing.expect_value(t, len(rs), 1) {
		testing.expect_value(t, rs[0].syntax, Syntax.Typst_Fragment)
		testing.expect_value(t, rs[0].at, Anchor{{0, 94}, 0})
		testing.expect_value(t, rs[0].body, Span{10, 91})
	}
	testing.expect_value(t, len(blocks(&d)), 1)
	rel := "::: typst\n#rect(width: 50%, height: 18pt, fill: blue)\n:::\n"
	d2, ok2 := must_parse(t, rel)
	if !ok2 {
		return
	}
	defer destroy(&d2)
	rs2 := requests(&d2)
	if testing.expect_value(t, len(rs2), 1) {
		testing.expect_value(t, rs2[0].at, Anchor{{0, 57}, 0})
		testing.expect_value(t, rs2[0].body, Span{10, 54})
	}
	testing.expect_value(t, blocks(&d2)[0].text, "#rect(width: 50%, height: 18pt, fill: blue)")
}

// ---------------------------------------------------------------------------
// LinesAndMerges

@(test)
lines_empty_and_blank_documents :: proc(t: ^testing.T) {
	for f in ([?]Format{.Djot, .Typst, .Latex}) {
		for src in ([?]string{"", " \t\r\n\n  ", "\n"}) {
			d, ok := must_parse(t, src, f)
			if !ok {
				return
			}
			testing.expect_value(t, len(blocks(&d)), 0)
			testing.expect_value(t, len(requests(&d)), 0)
			testing.expect_value(t, len(image_targets(&d)), 0)
			testing.expect_value(t, source_text(&d), src)
			testing.expect(t, d.storage != nil)
			destroy(&d)
			testing.expect(t, d.storage == nil)
		}
	}
	// U+3000 and NBSP are content, not blank.
	d, ok := must_parse(t, "\u3000")
	if !ok {
		return
	}
	defer destroy(&d)
	testing.expect_value(t, len(blocks(&d)), 1)
	d2, ok2 := must_parse(t, "\u00a0", .Typst)
	if !ok2 {
		return
	}
	defer destroy(&d2)
	testing.expect_value(t, len(blocks(&d2)), 1)
}

@(test)
lines_crlf_soft_breaks_and_anchors :: proc(t: ^testing.T) {
	// bytes: 日[0,3) CR3 LF4 本[5,8) LF8 LF9 '>'10 ' '11 '*'12 語[13,16) '*'16
	src := "日\r\n本\n\n> *語*"
	d, ok := must_parse(t, src)
	if !ok {
		return
	}
	defer destroy(&d)
	bs := blocks(&d)
	if !testing.expect_value(t, len(bs), 2) {
		return
	}
	testing.expect_value(t, bs[0].kind, Kind.Paragraph)
	testing.expect_value(t, bs[0].text, "日 本")
	testing.expect_value(t, bs[0].at, Anchor{{0, 8}, 0})
	if testing.expect_value(t, len(bs[0].runs), 1) {
		expect_run(t, bs[0].runs[0], {0, 7}, {}, 0, 8, 0)
	}
	testing.expect_value(t, bs[1].kind, Kind.Quote)
	testing.expect_value(t, bs[1].quote_depth, 1)
	testing.expect_value(t, bs[1].text, "語")
	testing.expect_value(t, bs[1].at, Anchor{{10, 17}, 3})
	if testing.expect_value(t, len(bs[1].runs), 1) {
		expect_run(t, bs[1].runs[0], {0, 3}, {.Bold}, 13, 16, 3)
	}
}

@(test)
lines_breaks_escapes_and_literals :: proc(t: ^testing.T) {
	cases := [?]struct {
		src, want: string,
	}{
		{"a\\\nb", "a\nb"}, // backslash-EOL is a hard break
		{"a\\ b", "a\u00a0b"}, // backslash-space is NBSP
		{"\\*not bold\\*", "*not bold*"},
		{"a\nb", "a b"},
		{"a\\qb", "a\\qb"}, // backslash before a letter stays
		{"end\\", "end\\"},
		{"lone\rcr", "lone\rcr"}, // a lone CR is content
		{"nul\x00byte", "nul\x00byte"},
		{"e\u0301 😀 \ufffd", "e\u0301 😀 \ufffd"}, // combining, astral, encoded U+FFFD
		{"a...b -- c --- d ---- e", "a…b – c — d ---- e"},
		{"don't \"hi\" 'there'", "don't “hi” ‘there’"},
		{"a[^1] :smile:", "a[1] :smile:"},
		{"*a **b** c*", "a **b** c"}, // longer runs are literal; the outer pair still styles
	}
	for c in cases {
		d, ok := must_parse(t, c.src)
		if !ok {
			return
		}
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 1, loc = #location()) {
			testing.expect_value(t, bs[0].text, c.want)
			testing.expect_value(t, joined_runs(t, bs[0]), c.want)
		}
		destroy(&d)
	}
}

@(test)
lines_merges_and_style_restoration :: proc(t: ^testing.T) {
	// Same style and link merge across soft breaks; link and request are barriers.
	{
		d, ok := must_parse(t, "*a\nb* c")
		if !ok {
			return
		}
		defer destroy(&d)
		b := blocks(&d)[0]
		testing.expect_value(t, b.text, "a b c")
		if testing.expect_value(t, len(b.runs), 2) {
			testing.expect_value(t, b.runs[0].style, Style{.Bold})
			testing.expect_value(t, b.runs[0].text, Span{0, 3})
			testing.expect_value(t, b.runs[1].style, Style{})
			testing.expect_value(t, b.runs[1].text, Span{3, 5})
		}
	}
	{
		// Two adjacent equal-URL links stay separate occurrences.
		d, ok := must_parse(t, "[a](u)[b](u)")
		if !ok {
			return
		}
		defer destroy(&d)
		b := blocks(&d)[0]
		testing.expect_value(t, b.text, "ab")
		if testing.expect_value(t, len(b.runs), 2) {
			testing.expect(t, b.runs[0].linked && b.runs[1].linked)
			testing.expect_value(t, b.runs[0].href, "u")
			testing.expect_value(t, b.runs[1].href, "u")
		}
	}
	{
		// Nested strike inside bold inside italic restores each flag on close.
		d, ok := must_parse(t, "_i *b {-s-} b* i_ end")
		if !ok {
			return
		}
		defer destroy(&d)
		b := blocks(&d)[0]
		testing.expect_value(t, b.text, "i b s b i end")
		want := [?]Style{{.Italic}, {.Italic, .Bold}, {.Italic, .Bold, .Strike}, {.Italic, .Bold}, {.Italic}, {}}
		if testing.expect_value(t, len(b.runs), len(want)) {
			for s, i in want {
				testing.expect_value(t, b.runs[i].style, s)
			}
		}
	}
	{
		// A style open across an image keeps applying after the split.
		d, ok := must_parse(t, "*a ![x](p) b*")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "P@0:a |I@0:x|P@0: b")
		bs := blocks(&d)
		testing.expect_value(t, bs[0].runs[0].style, Style{.Bold})
		testing.expect_value(t, bs[1].runs[0].style, Style{.Bold})
		testing.expect_value(t, bs[2].runs[0].style, Style{.Bold})
	}
	{
		// Soft break before an image: the paragraph keeps its space.
		d, ok := must_parse(t, "prose\n![](a)\n")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "P@0:prose |I@1:")
		testing.expect_value(t, blocks(&d)[1].at, Anchor{{6, 12}, 1})
	}
}

// ---------------------------------------------------------------------------
// Containers

@(test)
containers_headings_rules_and_empty_markers :: proc(t: ^testing.T) {
	cases := [?]struct {
		src, want: string,
	}{
		{"# a\n## b\n###### c\n####### d", "H@0:a|H@1:b|H@2:c|H@3:d"},
		{"#hash", "P@0:#hash"},
		{"---", "R@0:"},
		{"- - -", "R@0:"},
		{"***\n* * *", "R@0:|R@1:"},
		{"-- a", "P@0:– a"},
		{"# \n", "P@0:# "},
		{"- \n", "P@0:- "},
		{"1. \n", "P@0:1. "},
		{">\n", "P@0:>"},
		{"> a\n>\n> b", "Q@0:a|Q@2:b"},
		{"> a\n>", "Q@0:a|P@1:>"},
		{"> a\n> b", "Q@0:a b"},
		{"^ caption\n\n: term", "P@0:caption|P@2:term"},
		{"[id]: http://x\ntext", "P@1:text"},
		{"99999999999999999999. a", "P@0:99999999999999999999. a"},
		{"a\n\n\n\nb", "P@0:a|P@4:b"},
	}
	for c in cases {
		d, ok := must_parse(t, c.src)
		if !ok {
			return
		}
		testing.expect_value(t, brief(&d), c.want)
		destroy(&d)
	}
}

@(test)
containers_nested_ordered_lists_and_tasks :: proc(t: ^testing.T) {
	{
		d, ok := must_parse(t, "3. a\n   - b\n   - c\n9. d")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 4) {
			want_marker := [?]string{"3.", "•", "•", "4."}
			want_depth := [?]int{0, 1, 1, 0}
			want_text := [?]string{"a", "b", "c", "d"}
			for i in 0 ..< 4 {
				testing.expect_value(t, bs[i].kind, Kind.List_Item)
				testing.expect_value(t, bs[i].marker, want_marker[i])
				testing.expect_value(t, bs[i].depth, want_depth[i])
				testing.expect_value(t, bs[i].text, want_text[i])
				testing.expect_value(t, bs[i].at.line, i)
			}
		}
	}
	{
		d, ok := must_parse(t, "- [x] done\n- [ ] todo\n- [X] big")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 3) {
			testing.expect_value(t, bs[0].marker, "[x]")
			testing.expect_value(t, bs[1].marker, "[ ]")
			testing.expect_value(t, bs[2].marker, "[x]")
			testing.expect_value(t, bs[2].text, "big")
		}
	}
	{
		// dedent and tabs
		d, ok := must_parse(t, "- a\n  - b\n- c\n- d\n\t- e")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		want_depth := [?]int{0, 1, 0, 0, 1}
		if testing.expect_value(t, len(bs), 5) {
			for i in 0 ..< 5 {
				testing.expect_value(t, bs[i].depth, want_depth[i])
			}
		}
	}
	{
		// family change resets numbering; right-paren markers display with a dot
		d, ok := must_parse(t, "5) a\n6) b\n- c\n7. d")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 4) {
			testing.expect_value(t, bs[0].marker, "5.")
			testing.expect_value(t, bs[1].marker, "6.")
			testing.expect_value(t, bs[2].marker, "•")
			testing.expect_value(t, bs[3].marker, "7.")
		}
	}
	{
		// numbering saturates at the maximum u64
		d, ok := must_parse(t, "18446744073709551615. a\n1. b\n")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 2) {
			testing.expect_value(t, bs[0].marker, "18446744073709551615.")
			testing.expect_value(t, bs[1].marker, "18446744073709551615.")
		}
	}
	{
		// quoted list with media: item, image, resumed paragraph, all in the quote
		d, ok := must_parse(t, "> - a ![](x) b")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 3) {
			testing.expect_value(t, bs[0].kind, Kind.List_Item)
			testing.expect_value(t, bs[0].text, "a ")
			testing.expect_value(t, bs[0].marker, "•")
			testing.expect_value(t, bs[1].kind, Kind.Image)
			testing.expect_value(t, bs[1].text, "")
			testing.expect_value(t, bs[2].kind, Kind.Paragraph)
			testing.expect_value(t, bs[2].text, " b")
			testing.expect_value(t, bs[2].marker, "")
			for b in bs {
				testing.expect_value(t, b.quote_depth, 1)
				testing.expect_value(t, b.depth, 0)
			}
		}
	}
	{
		// blank-separated following prose gets no marker
		d, ok := must_parse(t, "- a\n\n  more\n\nafter")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "L@0:a|P@2:more|P@4:after")
		testing.expect_value(t, blocks(&d)[1].depth, 0)
	}
}

@(test)
containers_tables :: proc(t: ^testing.T) {
	{
		d, ok := must_parse(t, "|a|b|\n|---|---|\nafter")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 2) {
			testing.expect_value(t, bs[0].text, "a  |  b")
			if testing.expect_value(t, len(bs[0].runs), 3) {
				testing.expect_value(t, bs[0].runs[0].style, Style{.Bold})
				testing.expect_value(t, bs[0].runs[1].style, Style{})
				testing.expect_value(t, bs[0].runs[2].style, Style{.Bold})
			}
			testing.expect_value(t, bs[1].text, "after")
			testing.expect_value(t, bs[1].at.line, 2)
		}
	}
	{
		// No delimiter row: plain cells.
		d, ok := must_parse(t, "| a | b |\n| c | d |")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "P@0:a  |  b|P@1:c  |  d")
		testing.expect_value(t, blocks(&d)[0].runs[0].style, Style{})
	}
	{
		// A pipe inside code, a link label or an escape is not a separator.
		d, ok := must_parse(t, "| `a|b` | [x|y](u) | c\\|d |")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "P@0:a|b  |  x|y  |  c|d")
	}
	{
		// Empty cell or unbounded line: ordinary prose.
		d, ok := must_parse(t, "||a|")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "P@0:||a|")
	}
}

// ---------------------------------------------------------------------------
// OpaqueAndAssets

@(test)
opaque_language_aliases_for_fences_and_divs :: proc(t: ^testing.T) {
	names := [?]string{"typst", "typ", "typst-math", "latex", "tex", "latex-math"}
	want := [?]Syntax{.Typst_Fragment, .Typst_Fragment, .Typst_Math, .Latex, .Latex, .Latex_Math}
	for name, i in names {
		for k in 0 ..< 2 {
			// The same alias as a backtick fence (k=0) and as a colon div (k=1).
			full: string
			if k == 0 {
				full = join3("```", name, "\nbody\n```")
			} else {
				full = join3("::: ", name, "\nbody\n:::")
			}
			d, ok := must_parse(t, full)
			if ok {
				rs := requests(&d)
				if testing.expect_value(t, len(rs), 1) {
					testing.expect_value(t, rs[0].syntax, want[i])
					testing.expect_value(t, rs[0].placement, Placement.Block)
				}
				testing.expect_value(t, blocks(&d)[0].text, "body")
				destroy(&d)
			}
			delete(full)
		}
	}
	// Case-sensitive: unknown names are plain code and never requests.
	for src in ([?]string{"```Typst\nx\n```", "```latex2\nx\n```", "```text\nx\n```", "```\nx\n```", "```=html\n<b>\n```"}) {
		d, ok := must_parse(t, src)
		if !ok {
			return
		}
		testing.expect_value(t, len(requests(&d)), 0)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 1) {
			testing.expect_value(t, bs[0].kind, Kind.Code)
		}
		destroy(&d)
	}
}

join3 :: proc(a, b, c: string) -> string {
	buf := make([]u8, len(a) + len(b) + len(c))
	copy(buf, a)
	copy(buf[len(a):], b)
	copy(buf[len(a) + len(b):], c)
	return string(buf)
}

@(test)
opaque_closers_nesting_and_hidden_images :: proc(t: ^testing.T) {
	{
		// A longer closer closes; a shorter one is body.
		d, ok := must_parse(t, "```\nx\n````\n")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "C@0:x\\n")
	}
	{
		d, ok := must_parse(t, "````\nx\n```\ny\n````")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "C@0:x\\n```\\ny\\n")
	}
	{
		// Tildes close only with tildes; an unclosed fence shows opener to EOF.
		d, ok := must_parse(t, "~~~\nx\n```\ny\n")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 1) {
			testing.expect_value(t, bs[0].text, "~~~\nx\n```\ny\n")
			testing.expect_value(t, bs[0].at, Anchor{{0, 12}, 0})
		}
	}
	{
		// Nested divs: the outer unknown div is one Code block through its own closer.
		d, ok := must_parse(t, "::: foo\n::: bar\n:::\n:::\n![](a)\n")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 2) {
			testing.expect_value(t, bs[0].kind, Kind.Code)
			testing.expect_value(t, bs[0].text, "::: foo\n::: bar\n:::\n:::")
			testing.expect_value(t, bs[0].at, Anchor{{0, 23}, 0})
			testing.expect_value(t, bs[1].kind, Kind.Image)
			testing.expect_value(t, bs[1].at.line, 4)
		}
		testing.expect_value(t, len(image_targets(&d)), 1)
	}
	{
		// A fence inside a div hides a div closer.
		d, ok := must_parse(t, "::: foo\n```\n:::\n```\n:::\n")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 1) {
			testing.expect_value(t, bs[0].text, "::: foo\n```\n:::\n```\n:::")
		}
	}
	{
		// A typed div that never closes hides the images inside it.
		d, ok := must_parse(t, "::: typ\n![](a)\n")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "C@0:::: typ\\n![](a)\\n")
		testing.expect_value(t, len(requests(&d)), 0)
		testing.expect_value(t, len(image_targets(&d)), 0)
	}
	{
		// Unknown closed div with a hidden image.
		d, ok := must_parse(t, "::: foo\n![](hidden)\n:::\n")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "C@0:::: foo\\n![](hidden)\\n:::")
		testing.expect_value(t, len(image_targets(&d)), 0)
	}
	{
		// A bare colon run is not a div opener.
		d, ok := must_parse(t, ":::\ntext")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "P@0:" + "::: text")
	}
}

@(test)
assets_follow_the_inline_grammar :: proc(t: ^testing.T) {
	cases := [?]struct {
		src:     string,
		targets: []string,
	}{
		{"![a](b(c)d)", {"b(c)d"}},
		{"![a](b\\)c)", {"b)c"}},
		{"![日本](x.png)", {"x.png"}},
		{"![a](x){title=\"![b](y)\"}", {"x"}},
		{"![](a)\n\n![](b)\n\n![](a)", {"a", "b", "a"}},
		{"`![](x)`", {}},
		{"\\![a](b)", {}},
		{"![a![b](c)](d)", {"d"}},
		{"[l ![i](p) l](h)", {}},
		{"[a](b)![](c)", {"c"}},
		{"![x](t){a=\"}\"}![](u)", {"t", "u"}},
		{"![a](b", {}},
		{"![a](x)(y)", {"x"}},
	}
	for c in cases {
		d, ok := must_parse(t, c.src)
		if !ok {
			return
		}
		got := image_targets(&d)
		if testing.expect_value(t, len(got), len(c.targets), loc = #location()) {
			for want, i in c.targets {
				testing.expect_value(t, got[i], want)
			}
		}
		// The projection is exactly the Image blocks in order.
		k := 0
		for b in blocks(&d) {
			if b.kind == .Image {
				if k < len(got) {
					testing.expect_value(t, b.target, got[k])
				}
				k += 1
			}
		}
		testing.expect_value(t, k, len(got))
		destroy(&d)
	}
	// Alt text and a Japanese alt survive; nested media inside an alt stays literal.
	d, ok := must_parse(t, "![a![b](c)](d)")
	if !ok {
		return
	}
	defer destroy(&d)
	testing.expect_value(t, blocks(&d)[0].text, "a![b](c)")
	d2, ok2 := must_parse(t, "![日本](x.png)")
	if !ok2 {
		return
	}
	defer destroy(&d2)
	testing.expect_value(t, blocks(&d2)[0].text, "日本")
}

@(test)
media_split_forms_and_math_in_labels :: proc(t: ^testing.T) {
	{
		d, ok := must_parse(t, "a![](x)b")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "P@0:a|I@0:|P@0:b")
	}
	{
		d, ok := must_parse(t, "# h ![](x) t")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "H@0:h |I@0:|P@0: t")
		testing.expect_value(t, blocks(&d)[0].level, 1)
		testing.expect_value(t, blocks(&d)[2].level, 0)
	}
	{
		// Math inside a label or an alt is exact literal syntax with no request.
		d, ok := must_parse(t, "[$`x`](u) ![$$`y`](v)")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, len(requests(&d)), 0)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 2) {
			testing.expect_value(t, bs[0].kind, Kind.Paragraph)
			testing.expect_value(t, bs[0].text, "$`x` ")
			testing.expect_value(t, bs[0].runs[0].style, Style{.Code})
			testing.expect(t, bs[0].runs[0].linked)
			testing.expect_value(t, bs[1].kind, Kind.Image)
			testing.expect_value(t, bs[1].text, "$$`y`")
			testing.expect_value(t, bs[1].runs[0].style, Style{.Code})
		}
	}
	{
		// Display math splits a heading; the resumed text is a Paragraph.
		d, ok := must_parse(t, "# a $$`z` b")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "H@0:a |T@0:z|P@0: b")
		rs := requests(&d)
		if testing.expect_value(t, len(rs), 1) {
			testing.expect_value(t, rs[0].placement, Placement.Display)
			testing.expect_value(t, rs[0].body, Span{7, 8})
		}
		testing.expect_value(t, blocks(&d)[1].request, 0)
	}
	{
		// Linked image: one Image whose alt runs carry the outer link.
		d, ok := must_parse(t, "[![alt](src.png)](https://h)")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 1) {
			testing.expect_value(t, bs[0].kind, Kind.Image)
			testing.expect_value(t, bs[0].text, "alt")
			testing.expect_value(t, bs[0].target, "src.png")
			testing.expect_value(t, bs[0].at, Anchor{{0, 28}, 0})
			if testing.expect_value(t, len(bs[0].runs), 1) {
				testing.expect(t, bs[0].runs[0].linked)
				testing.expect_value(t, bs[0].runs[0].href, "https://h")
			}
		}
		testing.expect_value(t, len(image_targets(&d)), 1)
	}
	{
		// Triple dollars stay literal and the ticks open ordinary code.
		d, ok := must_parse(t, "$$$`x`")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, len(requests(&d)), 0)
		b := blocks(&d)[0]
		testing.expect_value(t, b.text, "$$$x")
		if testing.expect_value(t, len(b.runs), 2) {
			testing.expect_value(t, b.runs[0].style, Style{})
			testing.expect_value(t, b.runs[1].style, Style{.Code})
		}
	}
	{
		// An unmatched code opener preserves the rest of the group as code.
		d, ok := must_parse(t, "a `b ![](c)")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "P@0:a `b ![](c)")
		testing.expect_value(t, len(image_targets(&d)), 0)
		testing.expect_value(t, blocks(&d)[0].runs[1].style, Style{.Code})
	}
	{
		// Unclosed inline math: remainder as code, no request.
		d, ok := must_parse(t, "x $`y")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "P@0:x $`y")
		testing.expect_value(t, len(requests(&d)), 0)
	}
}
