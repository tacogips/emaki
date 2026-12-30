#+test
package markup_cache

// The fixtures of "$(raven home --create)/markup-reference/src/tests.rs" and
// src/typeset/cache/tests.rs run through the public document API: each source is
// parsed by markup, every request is rendered directly and through the cache
// (cold, then warm) with a synthetic host, and the visible results are compared.
// The host is synthetic: nothing here says anything about Typst or LaTeX
// engines, translation, fonts, cropping or layout.

import "core:strings"
import "core:sync"
import "core:testing"
import m "../markup"

DJOT_EMBEDS :: "The acceleration is $`a = v^2/r`.\n\n$$`F = G\\frac{m_1 m_2}{r^2}`\n\n::: typst-math\nT = 2 pi sqrt(r^3 / (G M))\n:::\n\n::: typst\n#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)\n:::\n\n::: latex\n\\frac{1}{2} m v^2\n:::\n\n```text\n::: typst\n#circle(radius: 100pt)\n:::\n```\n"

// A synthetic host. Width follows the source: 960 for a relative size, 192 for
// absolute shapes, a compact 17 for everything else.
Fx :: struct {
	calls:  int,
	inline: int,
	png:    [9]u8,
	pages:  [1]m.Page,
}

fx_pages :: proc(f: ^Fx, req: m.Request, body: string) -> m.Reply {
	f.png = PNG
	f.png[8] = u8(req.syntax) + 1
	w: u32 = 17
	if strings.contains(body, "50%") {
		w = 960
	} else if strings.contains(body, "68pt") {
		w = 192
	}
	f.pages[0] = m.Page {
		png    = f.png[:],
		width  = w,
		height = 12,
	}
	return m.Reply{status = .Pages, pages = f.pages[:]}
}

fx_typeset_plain :: proc(data: rawptr, req: m.Request, body: string) -> m.Reply {
	return fx_pages((^Fx)(data), req, body)
}

fx_inline_plain :: proc(data: rawptr, req: m.Request, body: string) -> m.Reply {
	(^Fx)(data).inline += 1
	return m.Reply{status = .Text, text = "formula"}
}

fx_typeset :: proc(data: rawptr, req: m.Request, body: string) -> (m.Reply, Outcome) {
	f := (^Fx)(data)
	sync.atomic_add(&f.calls, 1)
	return fx_pages(f, req, body), .Reply
}

fx_inline :: proc(data: rawptr, req: m.Request, body: string) -> (m.Reply, Outcome) {
	f := (^Fx)(data)
	sync.atomic_add(&f.calls, 1)
	return fx_inline_plain(data, req, body), .Reply
}

Tally :: struct {
	requests, pages, texts, cold_calls, inline_calls: int,
	first_width:                                       u32,
}

// Parses src, then renders every request cold and warm through the cache and
// directly, requiring identical visible results and no host call on the warm pass.
roundtrip :: proc(t: ^testing.T, src: string, format: m.Format, with_inline: bool, loc := #caller_location) -> (tally: Tally, ok: bool) {
	c: Cache
	if !testing.expect_value(t, init(&c, context.allocator), Failure.None, loc = loc) {return}
	defer destroy(&c)
	d, err := m.parse(src, context.allocator, format)
	if !testing.expect_value(t, err, m.Error.None, loc = loc) {return}
	defer m.destroy(&d)
	fx: Fx
	direct: Fx
	p := Provider {
		identity   = 1,
		generation = 1,
		data       = &fx,
		typeset    = fx_typeset,
	}
	dp := m.Provider {
		data    = &direct,
		typeset = fx_typeset_plain,
	}
	if with_inline {
		p.inline_math = fx_inline
		dp.inline_math = fx_inline_plain
	}
	tally.requests = len(m.requests(&d))
	for pass in 0 ..< 2 {
		for i in 0 ..< tally.requests {
			r, f := render(&c, &d, i, p)
			testing.expect_value(t, f, Failure.None, loc = loc)
			want, werr := m.render(&d, i, dp, context.allocator)
			testing.expect_value(t, werr, m.Error.None, loc = loc)
			testing.expect(t, same_reply(m.view(&r), m.view(&want)), "cached equals direct render", loc = loc)
			v := m.view(&r)
			if pass == 0 {
				#partial switch v.status {
				case .Pages:
					tally.pages += 1
					if tally.first_width == 0 {
						tally.first_width = v.pages[0].width
					}
				case .Text:
					tally.texts += 1
				}
			}
			m.result_destroy(&r)
			m.result_destroy(&want)
		}
		if pass == 0 {
			tally.cold_calls = fx.calls
		} else {
			testing.expect_value(t, fx.calls, tally.cold_calls, loc = loc) // warm: no host work
		}
	}
	tally.inline_calls = direct.inline
	ok = true
	return
}

@(test)
standalone_typeset_pages :: proc(t: ^testing.T) {
	typ := "= Test\n\n$ x^2 $\n\n#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)"
	lat := "\\documentclass{article}\n\\begin{document}\n\\section{Orbit}\nA \\textbf{command} and \\emph{environment}.\n\\subsection{Gravity}\nThe acceleration is $a = v^2/r$.\n\\[F = G\\frac{m_1 m_2}{r^2}\\]\n\\end{document}"
	for s in ([?]struct {
			src: string,
			f:   m.Format,
		}{{typ, .Typst}, {lat, .Latex}}) {
		tl, ok := roundtrip(t, s.src, s.f, false)
		if !ok {return}
		testing.expect_value(t, tl.requests, 1)
		testing.expect_value(t, tl.pages, 1) // one standalone request, one supplied page
		testing.expect_value(t, tl.cold_calls, 1)
	}
}

@(test)
explicit_page_break_is_preserved :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "= First\n#pagebreak()\n= Second")
	if !dok {return}
	defer m.destroy(&d)
	one := [?]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 'A', 'A'}
	two := [?]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 'B'}
	pages := [2]m.Page{{png = one[:], width = 100, height = 50}, {png = two[:], width = 7, height = 9}}
	h := Host {
		use_reply = true,
		reply = m.Reply{status = .Pages, pages = pages[:]},
	}
	for _ in 0 ..< 2 { 	// cold, then warm
		r, f := render(&c, &d, 0, prov(&h))
		testing.expect_value(t, f, Failure.None)
		v := m.view(&r)
		if testing.expect_value(t, len(v.pages), 2) {
			testing.expect_value(t, v.pages[0].width, u32(100))
			testing.expect_value(t, v.pages[1].height, u32(9))
			testing.expect_value(t, v.pages[0].png[8], u8('A'))
			testing.expect_value(t, len(v.pages[0].png), 10)
			testing.expect_value(t, v.pages[1].png[8], u8('B'))
			testing.expect(t, raw_data(v.pages[0].png) != raw_data(one[:]))
		}
		m.result_destroy(&r)
		one[8] = 'Z' // host buffers are poisoned after the first read
		two[8] = 'Z'
	}
	testing.expect_value(t, h.calls, 1)
}

@(test)
rejected_inputs_remain_visible :: proc(t: ^testing.T) {
	inputs := [?]string{"#read(\"private.txt\")", "#import \"@preview/example:1.0.0\"", "#while true {}", "#eval(\"1+1\")", "#rect("}
	for src in inputs {
		c, ok := new_cache(t)
		if !ok {return}
		d, dok := parse1(t, src, .Typst)
		if !dok {
			destroy(&c)
			return
		}
		h := Host {
			outcome = .Worker_Failed,
		}
		want, werr := m.render(&d, 0, m.Provider{data = &h, typeset = plain_reply}, context.allocator)
		testing.expect_value(t, werr, m.Error.None)
		for _ in 0 ..< 2 {
			r, f := render(&c, &d, 0, prov(&h))
			testing.expect_value(t, f, Failure.None)
			testing.expect_value(t, m.view(&r).status, m.Status.Rejected)
			testing.expect_value(t, m.view(&r).text, src) // visible fallback
			testing.expect(t, same_reply(m.view(&r), m.view(&want)))
			m.result_destroy(&r)
		}
		testing.expect_value(t, h.calls, 2) // one direct, one cached; the repeat came from the negative entry
		m.result_destroy(&want)
		m.destroy(&d)
		destroy(&c)
	}
	{
		c, ok := new_cache(t)
		if !ok {return}
		defer destroy(&c)
		d, dok := parse1(t, "\\newcommand{\\foo}{\\foo}", .Latex)
		if !dok {return}
		defer m.destroy(&d)
		h := Host {
			outcome = .Worker_Failed,
		}
		r, f := render(&c, &d, 0, prov(&h))
		testing.expect_value(t, f, Failure.None)
		testing.expect_value(t, m.view(&r).status, m.Status.Rejected)
		testing.expect_value(t, m.view(&r).text, "\\newcommand{\\foo}{\\foo}")
		m.result_destroy(&r)
	}
	// A closed Djot div whose body does not compile: visible fallback; After survives.
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "::: typst\n#rect(\n:::\n\nAfter\n", .Djot)
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		outcome = .Worker_Failed,
	}
	r, f := render(&c, &d, 0, prov(&h))
	testing.expect_value(t, f, Failure.None)
	testing.expect_value(t, m.view(&r).status, m.Status.Rejected)
	testing.expect_value(t, m.view(&r).text, "#rect(")
	m.result_destroy(&r)
	bs := m.blocks(&d)
	if testing.expect_value(t, len(bs), 2) {
		testing.expect_value(t, bs[1].text, "After")
	}
}

@(test)
djot_embeds_and_literal_code :: proc(t: ^testing.T) {
	// Inline math has its own callback: one Text and four rasters.
	tl, ok := roundtrip(t, DJOT_EMBEDS, .Djot, true)
	if !ok {return}
	testing.expect_value(t, tl.requests, 5)
	testing.expect_value(t, tl.texts, 1)
	testing.expect_value(t, tl.pages, 4)
	testing.expect_value(t, tl.cold_calls, 5)
	// Typeset only: all five are rasters.
	ts, ok2 := roundtrip(t, DJOT_EMBEDS, .Djot, false)
	if !ok2 {return}
	testing.expect_value(t, ts.texts, 0)
	testing.expect_value(t, ts.pages, 5)
	// The text fence stays literal code: no request, 100pt visible.
	d, dok := parse1(t, DJOT_EMBEDS, .Djot)
	if !dok {return}
	defer m.destroy(&d)
	bs := m.blocks(&d)
	found := false
	for b in bs {
		if b.kind == .Code && strings.contains(b.text, "100pt") && b.request == -1 {
			found = true
		}
	}
	testing.expect(t, found, "literal code keeps its source and has no request")
}

@(test)
fenced_math_has_compact_dimensions_and_unclosed_source_is_visible :: proc(t: ^testing.T) {
	src := "```typst-math\nx^2\n```\n\n::: latex\n\\frac{1}{"
	tl, ok := roundtrip(t, src, .Djot, false)
	if !ok {return}
	testing.expect_value(t, tl.requests, 1) // the unclosed source has no request
	testing.expect(t, tl.first_width >= 1 && tl.first_width <= 300, "supplied compact width survives")
	d, dok := parse1(t, src, .Djot)
	if !dok {return}
	defer m.destroy(&d)
	bs := m.blocks(&d)
	if testing.expect_value(t, len(bs), 2) {
		testing.expect(t, strings.contains(bs[1].text, "\\frac{1}{"))
	}
}

@(test)
embedded_drawing_uses_intrinsic_size_for_absolute_shapes :: proc(t: ^testing.T) {
	abs, ok := roundtrip(
		t,
		"::: typst\n#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)\n:::\n",
		.Djot,
		false,
	)
	if !ok {return}
	testing.expect_value(t, abs.first_width, u32(192))
	rel, ok2 := roundtrip(t, "::: typst\n#rect(width: 50%, height: 18pt, fill: blue)\n:::\n", .Djot, false)
	if !ok2 {return}
	testing.expect_value(t, rel.first_width, u32(960))
}

@(test)
document_structure_fixtures_have_no_requests_and_no_host_work :: proc(t: ^testing.T) {
	// djot_structure_anchors_and_styles, images_without_alt_remain_visible and
	// asset_discovery_skips_typeset_and_literal_content parse to documents the cache never sees
	// except through requests; markup owns their assertions. Here: they route nothing.
	structure := "# 日本語\n\n*Strong* _emphasis_ [label](https://example.org).\n\n- item\n- another\n\n![photo](photo.png){width=\"80%\"}"
	for src in ([?]string{structure, "![](photo.png)"}) {
		tl, ok := roundtrip(t, src, .Djot, true)
		if !ok {return}
		testing.expect_value(t, tl.requests, 0)
		testing.expect_value(t, tl.cold_calls, 0)
	}
	mixed := "::: typst\n![example](hidden.png)\n:::\n\n```text\n![](sample.png)\n```\n\n![](real.png)"
	d, dok := parse1(t, mixed, .Djot)
	if !dok {return}
	defer m.destroy(&d)
	targets := m.image_targets(&d)
	if testing.expect_value(t, len(targets), 1) {
		testing.expect_value(t, targets[0], "real.png")
	}
	dt, tok := parse1(t, mixed, .Typst)
	if !tok {return}
	defer m.destroy(&dt)
	testing.expect_value(t, len(m.image_targets(&dt)), 0)
}
