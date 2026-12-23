#+test
#+build darwin
package typeset

// Comparisons with the Rust tests and wrapper of
// 6937479:crates/emaki-markup. Expected documents are written here by hand and
// reach the pinned compiler through Hooks.source_override, so the Odin
// translator takes no part in producing them. No Rust pixels are compared.

import "core:strings"
import "core:testing"
import m "../markup"

// The page header of the Rust wrapper, for its two page widths.
HISTORICAL_FIXED :: "#set page(width: 480pt, height: auto, margin: 14pt)\n#set text(size: 14pt)\n"
HISTORICAL_AUTO :: "#set page(width: auto, height: auto, margin: 14pt)\n#set text(size: 14pt)\n"

// The assertions of the Rust verify_rasters helper on one result. Returns the
// number of rasters it holds.
count_rasters :: proc(t: ^testing.T, res: ^m.Result, name: string) -> int {
	v := m.view(res)
	for page in v.pages {
		signed := len(page.png) >= 4 && page.png[0] == 0x89 && string(page.png[1:4]) == "PNG"
		testing.expectf(t, signed && page.width > 0 && page.height > 0, "%s: not a positive PNG raster", name)
	}
	return len(v.pages)
}

Raster_Case :: struct {
	name:               string,
	format:             m.Format,
	rasters:            int,
	min_width:          u32,
	max_width:          u32,
}

@(test)
historical_raster_examples_meet_the_original_raster_checks :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	cases := [?]Raster_Case {
		{"standalone.typ", .Typst, 1, 960, 960},
		{"standalone.tex", .Latex, 1, 960, 960},
		{"mixed.dj", .Djot, 5, 1, 960},
		{"fenced_math.dj", .Djot, 1, 1, 300},
		{"pagebreak.typ", .Typst, 2, 960, 960},
		{"drawing_absolute.dj", .Djot, 1, 192, 192},
		{"drawing_relative.dj", .Djot, 1, 960, 960},
	}
	for c in cases {
		doc, text, pok := parse_fixture(t, c.name, c.format)
		if !pok {
			continue
		}
		defer delete(text)
		defer m.destroy(&doc)
		found := 0
		for i in 0 ..< len(m.requests(&doc)) {
			r := direct(&cfg, &doc, i)
			found += count_rasters(t, &r.res, c.name)
			for page in m.view(&r.res).pages {
				testing.expectf(t, page.width >= c.min_width && page.width <= c.max_width, "%s: width %d", c.name, page.width)
			}
			m.result_destroy(&r.res)
		}
		testing.expectf(t, found == c.rasters, "%s: %d rasters, expected %d", c.name, found, c.rasters)
	}
	// the host text route for inline math leaves four rasters
	doc, text, pok := parse_fixture(t, "mixed.dj")
	if pok {
		defer delete(text)
		defer m.destroy(&doc)
		found := 0
		for i in 0 ..< len(m.requests(&doc)) {
			// one frame per render, as render_with does. A frame keeps its pages
			// until it is released.
			f: Frame
			frame_init(&f, &cfg, context.allocator, Hooks{})
			prov := m.Provider{data = &f, inline_math = text_formula, typeset = direct_typeset}
			res, err := m.render(&doc, i, prov, context.allocator)
			frame_release(&f)
			testing.expect_value(t, err, m.Error.None)
			found += count_rasters(t, &res, "mixed.dj with host text")
			m.result_destroy(&res)
		}
		testing.expect_value(t, found, 4)
	}
	expect_clean(t, &cfg, before)
}

// Renders request idx through the provider and again with the hand written
// document in place of the translation, then compares every decoded page.
expect_same_pages :: proc(t: ^testing.T, cfg: ^Config, doc: ^m.Document, idx: int, header, body: string, pages: int) {
	expected := strings.concatenate({header, body})
	defer delete(expected)
	actual := direct(cfg, doc, idx)
	defer m.result_destroy(&actual.res)
	authored := direct(cfg, doc, idx, Hooks{source_override = expected})
	defer m.result_destroy(&authored.res)
	if !expect_pages(t, &actual, pages) || !expect_pages(t, &authored, pages) {
		return
	}
	for p in 0 ..< pages {
		a, aok := page_image(t, &actual.res, p)
		e, eok := page_image(t, &authored.res, p)
		if aok && eok {
			testing.expectf(t, a.width == e.width && a.height == e.height, "%s: geometry %dx%d, expected %dx%d", body, a.width, a.height, e.width, e.height)
			testing.expectf(t, string(a.rgba) == string(e.rgba), "%s: page %d content differs", body, p)
			testing.expectf(t, ink_pixels(e) > 10, "%s: page %d is blank", body, p)
		}
		if aok {
			image_destroy(&a, context.allocator)
		}
		if eok {
			image_destroy(&e, context.allocator)
		}
	}
}

Page_Case :: struct {
	fixture: string,
	format:  m.Format,
	request: int,
	header:  string,
	body:    string,
	pages:   int,
}

@(test)
historical_sources_match_hand_written_typst_pages :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	// Typst bodies are the Rust sources verbatim. LaTeX bodies are authored
	// Typst equivalents.
	drawing := "#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)"
	cases := [?]Page_Case {
		{"standalone.typ", .Typst, 0, HISTORICAL_FIXED, "= Test\n\n$ x^2 $\n\n#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)", 1},
		{"standalone.tex", .Latex, 0, HISTORICAL_FIXED, "= Orbit\n\nA *command* and _environment_.\n\n== Gravity\n\nThe acceleration is $a = v^2 / r$.\n\n$ F = G frac(m_1 m_2, r^2) $", 1},
		{"pagebreak.typ", .Typst, 0, HISTORICAL_FIXED, "= First\n#pagebreak()\n= Second", 2},
		{"mixed.dj", .Djot, 0, HISTORICAL_AUTO, "$ a = v^2 / r $", 1},
		{"mixed.dj", .Djot, 1, HISTORICAL_AUTO, "$ F = G frac(m_1 m_2, r^2) $", 1},
		{"mixed.dj", .Djot, 2, HISTORICAL_AUTO, "$ T = 2 pi sqrt(r^3 / (G M)) $", 1},
		{"mixed.dj", .Djot, 3, HISTORICAL_AUTO, drawing, 1},
		{"mixed.dj", .Djot, 4, HISTORICAL_AUTO, "$ frac(1, 2) m v^2 $", 1},
		{"fenced_math.dj", .Djot, 0, HISTORICAL_AUTO, "$ x^2 $", 1},
		{"drawing_absolute.dj", .Djot, 0, HISTORICAL_AUTO, drawing, 1},
		{"drawing_relative.dj", .Djot, 0, HISTORICAL_FIXED, "#rect(width: 50%, height: 18pt, fill: blue)", 1},
	}
	for c in cases {
		doc, text, pok := parse_fixture(t, c.fixture, c.format)
		if !pok {
			continue
		}
		expect_same_pages(t, &cfg, &doc, c.request, c.header, c.body, c.pages)
		m.destroy(&doc)
		delete(text)
	}
	expect_clean(t, &cfg, before)
}

// A measured difference from the Rust preview, which compiled the source as
// Typst markup. Djot fragments keep quotes and dashes literal. Standalone
// documents are covered by document_raster_test.odin.
@(test)
typst_quotes_and_dashes_stay_literal_unlike_the_historical_markup :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	doc, dok := parse_text(t, "::: typst\nsay \"hi\" -- done\n:::\n")
	if !dok {
		return
	}
	defer m.destroy(&doc)
	expect_same_pages(t, &cfg, &doc, 0, HISTORICAL_FIXED, `#"say \"hi\" -- done"`, 1)
	historical := strings.concatenate({HISTORICAL_FIXED, `say "hi" -- done`})
	defer delete(historical)
	literal := direct(&cfg, &doc, 0)
	defer m.result_destroy(&literal.res)
	markup := direct(&cfg, &doc, 0, Hooks{source_override = historical})
	defer m.result_destroy(&markup.res)
	if !expect_pages(t, &literal, 1) || !expect_pages(t, &markup, 1) {
		return
	}
	a, aok := page_image(t, &literal.res, 0)
	b, bok := page_image(t, &markup.res, 0)
	if aok && bok {
		testing.expect(t, string(a.rgba) != string(b.rgba), "literal text differs from markup shorthands")
	}
	if aok {
		image_destroy(&a, context.allocator)
	}
	if bok {
		image_destroy(&b, context.allocator)
	}
	expect_clean(t, &cfg, before)
}
