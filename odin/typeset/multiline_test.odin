#+test
#+build darwin
package typeset

// Shape calls whose argument lists span lines, first through the grammar alone
// and then through the pinned compiler.

import "core:testing"
import m "../markup"

@(test)
multiline_shape_arguments_are_reemitted_on_one_line :: proc(t: ^testing.T) {
	expect_body(
		t,
		.Typst_Fragment,
		"#rect(\n  width: 40pt,\n\n  height: 20pt,\r\n  stroke: 2pt\n    + navy,\n)[Hi]\n#circle(radius: 3pt)",
		"#rect(width: 40pt, height: 20pt, stroke: 2pt + navy)[#\"Hi\"]\n#circle(radius: 3pt)\n",
	)
	expect_body(
		t,
		.Typst_Fragment,
		"#polygon(fill: teal,\n  (0pt, 0pt),\n  (20pt,\n 0pt),\n  (10pt, 15pt)\n)",
		"#polygon(fill: teal, (0pt, 0pt), (20pt, 0pt), (10pt, 15pt))\n",
	)
	for src in ([]string {
			"#rect(\n  width: 1pt,\n  height: 1pt",
			"#rect(width: 1pt,\n\n= Heading",
			"#rect\n(width: 1pt, height: 1pt)",
			"#rect(width: 1pt,\n  height: 1pt,\n  #read(\"x\"))",
			"#rect(width: 1pt,\n height: 1pt) trailing",
			"#rect(width: 1pt,\n height: 1pt)[a\nb]",
			"#rect(width: 1\npt, height: 1pt)",
		}) {
		expect_reject(t, .Typst_Fragment, src)
	}
}

@(test)
multiline_rect_renders_like_its_single_line_form :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	sources := [2]string {
		"::: typst\n#rect(\n  width: 40pt,\n  height: 20pt,\n  fill: blue,\n)\n:::\n",
		"::: typst\n#rect(width: 40pt, height: 20pt, fill: blue)\n:::\n",
	}
	renders: [2]Render
	defer m.result_destroy(&renders[0].res)
	defer m.result_destroy(&renders[1].res)
	before := stats_snapshot()
	for src, i in sources {
		doc, dok := parse_text(t, src)
		if !dok {
			return
		}
		renders[i] = direct(&cfg, &doc, 0)
		m.destroy(&doc)
	}
	multi, single := m.view(&renders[0].res), m.view(&renders[1].res)
	testing.expect_value(t, multi.status, m.Status.Pages)
	testing.expect_value(t, single.status, m.Status.Pages)
	if len(multi.pages) != 1 || len(single.pages) != 1 {
		testing.expect(t, false, "one page each")
		return
	}
	testing.expect(t, string(multi.pages[0].png) == string(single.pages[0].png))
	img, iok := decode_image(multi.pages[0].png, context.allocator)
	testing.expect(t, iok)
	if !iok {
		return
	}
	defer image_destroy(&img, context.allocator)
	testing.expect_value(t, img.width, 136) // (40 + 28) pt at 2 px/pt
	blue := bbox(img, 0, 116, 217, 8)
	testing.expect(t, blue.found && abs(blue.x0 - 28) <= 2 && abs(blue.y0 - 28) <= 2, "the 14 pt margin")
	testing.expect(t, abs((blue.x1 - blue.x0 + 1) - 80) <= 2 && abs((blue.y1 - blue.y0 + 1) - 40) <= 2, "40 by 20 pt")
	testing.expect(t, near(img, 68, 48, 0, 116, 217, 8), "interior is the blue fill")
	expect_clean(t, &cfg, before)
}
