#+test
#+build darwin
package typeset

// Direct rendering with the real pinned compiler: original inputs, decoded
// rasters, pixel oracles, rejected and malformed input, compiler failure
// modes, output tampering and cleanup. Every test needs the compiler named in
// the check.py configuration file and fails without it.

import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import m "../markup"

page_image :: proc(t: ^testing.T, res: ^m.Result, i: int) -> (img: Image, ok: bool) {
	v := m.view(res)
	if i >= len(v.pages) {
		testing.expectf(t, false, "page %d missing, have %d", i, len(v.pages))
		return {}, false
	}
	img, ok = decode_image(v.pages[i].png, context.allocator)
	testing.expectf(t, ok, "page %d does not decode", i)
	if ok {
		testing.expect_value(t, u32(img.width), v.pages[i].width)
		testing.expect_value(t, u32(img.height), v.pages[i].height)
	}
	return
}

expect_pages :: proc(t: ^testing.T, r: ^Render, count: int, loc := #caller_location) -> bool {
	testing.expect_value(t, r.err, m.Error.None, loc)
	v := m.view(&r.res)
	testing.expect_value(t, v.status, m.Status.Pages, loc)
	testing.expect_value(t, len(v.pages), count, loc)
	testing.expect_value(t, v.text, "", loc)
	testing.expect_value(t, r.info.live_after, 0, loc)
	return v.status == .Pages && len(v.pages) == count
}

@(test)
original_standalone_typst_renders_one_page :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	doc, text, pok := parse_fixture(t, "standalone.typ", .Typst)
	if !pok {
		return
	}
	defer delete(text)
	defer m.destroy(&doc)
	req := m.requests(&doc)[0]
	testing.expect_value(t, req.at.line, 0)
	testing.expect_value(t, req.syntax, m.Syntax.Typst)
	r := direct(&cfg, &doc, 0)
	defer m.result_destroy(&r.res)
	if !expect_pages(t, &r, 1) {
		return
	}
	img, iok := page_image(t, &r.res, 0)
	if !iok {
		return
	}
	defer image_destroy(&img, context.allocator)
	testing.expect_value(t, img.width, 960) // 480 pt at 2 px/pt
	testing.expect(t, img.height > 100 && img.height < 1440)
	testing.expect(t, near(img, 0, 0, 255, 255, 255, 0), "background is white")
	testing.expect(t, ink_pixels(img) > 200, "the heading and equation leave ink")
	blue := bbox(img, 0, 116, 217, 40)
	testing.expect(t, blue.found && blue.x0 >= 26 && blue.x0 <= 30, "the rectangle starts at the 14 pt margin")
	testing.expect_value(t, r.info.launched, true)
	expect_clean(t, &cfg, before)
}

@(test)
original_standalone_latex_renders_one_page :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	doc, text, pok := parse_fixture(t, "standalone.tex", .Latex)
	if !pok {
		return
	}
	defer delete(text)
	defer m.destroy(&doc)
	r := direct(&cfg, &doc, 0)
	defer m.result_destroy(&r.res)
	if !expect_pages(t, &r, 1) {
		return
	}
	img, iok := page_image(t, &r.res, 0)
	if !iok {
		return
	}
	defer image_destroy(&img, context.allocator)
	testing.expect_value(t, img.width, 960)
	testing.expect(t, ink_pixels(img) > 500)
	expect_clean(t, &cfg, before)
}

@(test)
absolute_drawing_is_cropped_with_the_historical_margins :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	doc, text, pok := parse_fixture(t, "drawing_absolute.dj")
	if !pok {
		return
	}
	defer delete(text)
	defer m.destroy(&doc)
	r := direct(&cfg, &doc, 0)
	defer m.result_destroy(&r.res)
	if !expect_pages(t, &r, 1) {
		return
	}
	img, iok := page_image(t, &r.res, 0)
	if !iok {
		return
	}
	defer image_destroy(&img, context.allocator)
	testing.expect_value(t, img.width, 192) // (68 + 28) pt at 2 px/pt
	// blue rectangle 68 x 18 pt at the 14 pt margin
	blue := bbox(img, 0, 116, 217, 40)
	testing.expect(t, blue.found)
	testing.expect(t, abs(blue.x0 - 28) <= 2 && abs(blue.y0 - 28) <= 2, "rectangle origin")
	testing.expect(t, abs((blue.x1 - blue.x0 + 1) - 136) <= 3 && abs((blue.y1 - blue.y0 + 1) - 36) <= 3, "rectangle extent")
	cx, cy := (blue.x0 + blue.x1) / 2, (blue.y0 + blue.y1) / 2
	testing.expect(t, near(img, cx, cy, 0, 116, 217, 8), "interior is the blue fill")
	// orange circle of radius 12 pt below it
	orange := bbox(img, 255, 133, 27, 40)
	testing.expect(t, orange.found)
	testing.expect(t, abs((orange.x1 - orange.x0 + 1) - 48) <= 3 && abs((orange.y1 - orange.y0 + 1) - 48) <= 3, "circle extent")
	testing.expect(t, orange.y0 > blue.y1, "the circle is below the rectangle")
	ox, oy := (orange.x0 + orange.x1) / 2, (orange.y0 + orange.y1) / 2
	testing.expect(t, near(img, ox, oy, 255, 133, 27, 8), "interior is the orange fill")
	// margins and background
	testing.expect(t, near(img, 0, 0, 255, 255, 255, 0) && near(img, 191, img.height - 1, 255, 255, 255, 0))
	testing.expect(t, near(img, 10, img.height / 2, 255, 255, 255, 0))
	testing.expect(t, abs(img.height - (orange.y1 + 1 + 28)) <= 3, "bottom margin is 14 pt")
	expect_clean(t, &cfg, before)
}

@(test)
relative_drawing_uses_the_fixed_page_width :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	doc, text, pok := parse_fixture(t, "drawing_relative.dj")
	if !pok {
		return
	}
	defer delete(text)
	defer m.destroy(&doc)
	r := direct(&cfg, &doc, 0)
	defer m.result_destroy(&r.res)
	if !expect_pages(t, &r, 1) {
		return
	}
	img, iok := page_image(t, &r.res, 0)
	if !iok {
		return
	}
	defer image_destroy(&img, context.allocator)
	testing.expect_value(t, img.width, 960)
	blue := bbox(img, 0, 116, 217, 40)
	testing.expect(t, blue.found && abs((blue.x1 - blue.x0 + 1) - 452) <= 3, "50% of the 452 pt content width, at 2 px/pt")
	testing.expect(t, abs(blue.x0 - 28) <= 2)
}

@(test)
original_mixed_djot_document_renders_five_rasters :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	doc, text, pok := parse_fixture(t, "mixed.dj")
	if !pok {
		return
	}
	defer delete(text)
	defer m.destroy(&doc)
	reqs := m.requests(&doc)
	testing.expect_value(t, len(reqs), 5)
	lines := [5]int{0, 2, 4, 8, 13}
	bodies := [5]string{"a = v^2/r", "F = G\\frac{m_1 m_2}{r^2}", "T = 2 pi sqrt(r^3 / (G M))", "", "\\frac{1}{2} m v^2"}
	for i in 0 ..< min(5, len(reqs)) {
		testing.expect_value(t, reqs[i].at.line, lines[i])
		if bodies[i] != "" {
			testing.expect_value(t, strings.trim_space(reqs[i].text), bodies[i])
		}
		r := direct(&cfg, &doc, i)
		if expect_pages(t, &r, 1) {
			img, iok := page_image(t, &r.res, 0)
			if iok {
				testing.expect(t, img.width >= 1 && img.width <= 960 && ink_pixels(img) > 20)
				image_destroy(&img, context.allocator)
			}
		}
		m.result_destroy(&r.res)
	}
	// the literal code block stays untouched at line 17
	found := false
	for b in m.blocks(&doc) {
		if b.kind == .Code && b.at.line == 17 {
			found = strings.contains(b.text, "#circle(radius: 100pt)")
		}
	}
	testing.expect(t, found, "the literal fence is not a request")
	expect_clean(t, &cfg, before)
}

text_formula :: proc(data: rawptr, req: m.Request, body: string) -> m.Reply {
	return m.Reply{status = .Text, text = "formula"}
}

@(test)
inline_latex_can_be_replaced_by_a_host_text_route :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	doc, text, pok := parse_fixture(t, "mixed.dj")
	if !pok {
		return
	}
	defer delete(text)
	defer m.destroy(&doc)
	f: Frame
	frame_init(&f, &cfg, context.allocator, Hooks{})
	defer frame_release(&f)
	prov := m.Provider {
		data        = &f,
		inline_math = text_formula,
		typeset     = direct_typeset,
	}
	rasters := 0
	for i in 0 ..< len(m.requests(&doc)) {
		res, err := m.render(&doc, i, prov, context.allocator)
		testing.expect_value(t, err, m.Error.None)
		v := m.view(&res)
		if i == 0 {
			testing.expect_value(t, v.status, m.Status.Text)
			testing.expect_value(t, v.text, "formula")
			testing.expect_value(t, len(v.pages), 0)
		} else if v.status == .Pages {
			rasters += 1
		}
		m.result_destroy(&res)
	}
	testing.expect_value(t, rasters, 4)
}

@(test)
fenced_math_is_compact_and_unclosed_latex_stays_visible :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	doc, text, pok := parse_fixture(t, "fenced_math.dj")
	if !pok {
		return
	}
	defer delete(text)
	defer m.destroy(&doc)
	testing.expect_value(t, len(m.requests(&doc)), 1)
	r := direct(&cfg, &doc, 0)
	defer m.result_destroy(&r.res)
	if expect_pages(t, &r, 1) {
		v := m.view(&r.res)
		testing.expect(t, v.pages[0].width >= 1 && v.pages[0].width <= 300, "compact display equation")
	}
	blocks := m.blocks(&doc)
	testing.expect(t, len(blocks) >= 2)
	if len(blocks) >= 2 {
		testing.expect_value(t, blocks[1].kind, m.Kind.Code)
		testing.expect_value(t, blocks[1].at.line, 4)
		testing.expect(t, strings.contains(blocks[1].text, "\\frac{1}{"))
	}
}

@(test)
explicit_page_break_makes_two_distinct_ordered_pages :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	doc, text, pok := parse_fixture(t, "pagebreak.typ", .Typst)
	if !pok {
		return
	}
	defer delete(text)
	defer m.destroy(&doc)
	r := direct(&cfg, &doc, 0)
	defer m.result_destroy(&r.res)
	if !expect_pages(t, &r, 2) {
		return
	}
	v := m.view(&r.res)
	testing.expect(t, string(v.pages[0].png) != string(v.pages[1].png), "First and Second are different rasters")
	for i in 0 ..< 2 {
		img, iok := page_image(t, &r.res, i)
		if iok {
			testing.expect_value(t, img.width, 960)
			testing.expect(t, ink_pixels(img) > 20)
			image_destroy(&img, context.allocator)
		}
	}
	// consumer metadata: the same zero based line for every page, alt text on the first only
	fallback := render_fallback(&doc, 0)
	defer delete(fallback)
	testing.expect_value(t, m.requests(&doc)[0].at.line, 0)
	testing.expect(t, strings.contains(fallback, "First") && strings.contains(fallback, "Second"))
	expect_clean(t, &cfg, before)
}

// The visible fallback text of a request, obtained through a refusing provider.
render_fallback :: proc(doc: ^m.Document, idx: int) -> string {
	refuse :: proc(data: rawptr, req: m.Request, body: string) -> m.Reply {
		return m.Reply{status = .Rejected}
	}
	res, _ := m.render(doc, idx, m.Provider{typeset = refuse}, context.allocator)
	defer m.result_destroy(&res)
	return strings.clone(m.view(&res).text)
}

@(test)
height_policy_and_real_pagination :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	for n in ([]int{30, 31}) {
		sb: strings.Builder
		strings.builder_init(&sb)
		for i in 0 ..< n {
			if i > 0 {
				strings.write_string(&sb, "\n\n")
			}
			strings.write_string(&sb, "Paragraph text")
		}
		src := strings.to_string(sb)
		doc, dok := parse_text(t, src, .Typst)
		if dok {
			r := direct(&cfg, &doc, 0)
			v := m.view(&r.res)
			if n == 30 {
				// 60 emitted lines: automatic height, one page that is not the fixed 720 pt
				if expect_pages(t, &r, 1) {
					testing.expect(t, v.pages[0].height != 1440 && v.pages[0].width == 960)
				}
			} else {
				// 62 emitted lines: fixed 720 pt pages with real pagination
				testing.expect_value(t, v.status, m.Status.Pages)
				testing.expect(t, len(v.pages) >= 2, "automatic pagination")
				for pg in v.pages {
					testing.expect(t, pg.width == 960 && pg.height == 1440)
				}
			}
			m.result_destroy(&r.res)
			m.destroy(&doc)
		}
		delete(src)
	}
}

@(test)
translated_math_matches_independently_authored_expressions :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	// Each pair is an independently authored Typst expression and the LaTeX
	// that must translate to the same rendering.
	pairs := [][2]string {
		{"```typst-math\n1/2\n```\n", "$$`\\frac{1}{2}`\n"},
		{"```typst-math\nsqrt(x)\n```\n", "$$`\\sqrt{x}`\n"},
		{"```typst-math\nalpha + beta\n```\n", "$$`\\alpha + \\beta`\n"},
	}
	for pair in pairs {
		imgs: [2]Image
		got := 0
		for k in 0 ..< 2 {
			doc, dok := parse_text(t, pair[k])
			if !dok {
				continue
			}
			r := direct(&cfg, &doc, 0)
			if expect_pages(t, &r, 1) {
				img, iok := page_image(t, &r.res, 0)
				if iok {
					imgs[k] = img
					got += 1
				}
			}
			m.result_destroy(&r.res)
			m.destroy(&doc)
		}
		if got == 2 {
			testing.expect(t, ink_pixels(imgs[0]) > 10, "rendered ink")
			testing.expect_value(t, imgs[0].width, imgs[1].width)
			testing.expect_value(t, imgs[0].height, imgs[1].height)
			testing.expect(t, string(imgs[0].rgba) == string(imgs[1].rgba), "translation equals the authored expression")
		}
		for k in 0 ..< 2 {
			if imgs[k].rgba != nil {
				image_destroy(&imgs[k], context.allocator)
			}
		}
	}
}

@(test)
rejected_inputs_remain_visible_without_launching :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	// originals: rejected_inputs_remain_visible. Typst is compiled, so a refusal
	// is the compiler's and names its reason.
	Refusal :: struct {
		source: string,
		reason: Reason,
	}
	for c in ([]Refusal {
			{"#read(\"private.txt\")", .File_Access},
			{"#import \"@preview/example:1.0.0\"", .File_Access},
			{"#while true {}", .Compile_Error},
			{"#rect(", .Compile_Error},
		}) {
		doc, dok := parse_text(t, c.source, .Typst)
		if !dok {
			continue
		}
		r := direct(&cfg, &doc, 0)
		v := m.view(&r.res)
		testing.expect_value(t, v.status, m.Status.Rejected)
		testing.expect_value(t, v.text, c.source)
		testing.expect_value(t, len(v.pages), 0)
		testing.expect_value(t, r.detail.reason, c.reason)
		m.result_destroy(&r.res)
		m.destroy(&doc)
	}
	// LaTeX is still decided by its grammar, before any launch.
	at := stats_snapshot()
	latex := read_fixture("newcommand.tex")
	defer delete(latex)
	ldoc, lok := parse_text(t, latex, .Latex)
	if lok {
		r := direct(&cfg, &ldoc, 0)
		v := m.view(&r.res)
		testing.expect_value(t, v.status, m.Status.Rejected)
		testing.expect_value(t, v.text, latex)
		m.result_destroy(&r.res)
		m.destroy(&ldoc)
	}
	latex_delta := stats_delta(at, stats_snapshot())
	testing.expect_value(t, latex_delta.launches, u64(0))
	testing.expect_value(t, latex_delta.dirs_made, u64(0))
	// a broken region keeps the following block
	bdoc, btext, bok := parse_fixture(t, "broken_div.dj")
	if bok {
		defer delete(btext)
		defer m.destroy(&bdoc)
		r := direct(&cfg, &bdoc, 0)
		v := m.view(&r.res)
		testing.expect_value(t, v.status, m.Status.Rejected)
		testing.expect(t, strings.contains(v.text, "#rect("))
		m.result_destroy(&r.res)
		after := false
		for b in m.blocks(&bdoc) {
			if b.kind == .Paragraph && b.text == "After" {
				after = true
				testing.expect_value(t, b.at.line, 4)
			}
		}
		testing.expect(t, after, "After survives at line 4")
	}
	expect_clean(t, &cfg, before)
}

@(test)
asset_discovery_and_ordinary_structure_are_unchanged :: proc(t: ^testing.T) {
	adoc, atext, aok := parse_fixture(t, "asset_discovery.dj")
	if aok {
		defer delete(atext)
		defer m.destroy(&adoc)
		targets := m.image_targets(&adoc)
		testing.expect_value(t, len(targets), 1)
		if len(targets) == 1 {
			testing.expect_value(t, targets[0], "real.png")
		}
	}
	odoc, otext, ook := parse_fixture(t, "ordinary.dj")
	if ook {
		defer delete(otext)
		defer m.destroy(&odoc)
		blocks := m.blocks(&odoc)
		testing.expect(t, len(blocks) >= 5)
		testing.expect_value(t, blocks[0].kind, m.Kind.Heading)
		testing.expect_value(t, blocks[0].text, "日本語")
		testing.expect_value(t, len(m.requests(&odoc)), 0)
	}
	image_doc, iok := parse_text(t, "![](photo.png)")
	if iok {
		defer m.destroy(&image_doc)
		testing.expect_value(t, len(m.image_targets(&image_doc)), 1)
		bs := m.blocks(&image_doc)
		testing.expect_value(t, len(bs), 1)
		if len(bs) == 1 {
			testing.expect_value(t, bs[0].kind, m.Kind.Image)
			testing.expect_value(t, bs[0].target, "photo.png")
			testing.expect_value(t, bs[0].text, "")
		}
	}
}

// ---------------------------------------------------------------------------
// Process failure modes with the real compiler

small_doc :: proc(t: ^testing.T) -> (doc: m.Document, ok: bool) {
	return parse_text(t, "= Small\n\n#rect(width: 20pt, height: 10pt, fill: blue)", .Typst)
}

@(test)
launch_failure_is_temporary_and_cleaned :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	doc, dok := small_doc(t)
	if !dok {
		return
	}
	defer m.destroy(&doc)
	bad := cfg
	bad.compiler = "/nonexistent/typst-compiler"
	r := direct(&bad, &doc, 0)
	v := m.view(&r.res)
	testing.expect_value(t, v.status, m.Status.Unsupported)
	testing.expect_value(t, r.info.disposition, Disposition.Temporary)
	testing.expect_value(t, r.info.launched, false)
	m.result_destroy(&r.res)
	delta := stats_delta(before, stats_snapshot())
	testing.expect_value(t, delta.launches, u64(0))
	testing.expect_value(t, delta.launch_fails, u64(1))
	expect_clean(t, &cfg, before)
	// a relative or unsafe path is refused before any scratch directory exists
	rel := cfg
	rel.compiler = "typst"
	r = direct(&rel, &doc, 0)
	testing.expect_value(t, r.info.scratch_made, false)
	testing.expect_value(t, m.view(&r.res).status, m.Status.Unsupported)
	m.result_destroy(&r.res)
	// injected launch failure: counted separately from the real one above
	hooked := direct(&cfg, &doc, 0, Hooks{fail_launch = true})
	testing.expect_value(t, m.view(&hooked.res).status, m.Status.Unsupported)
	testing.expect(t, stats_delta(before, stats_snapshot()).injected >= 1)
	m.result_destroy(&hooked.res)
	// and the same configuration succeeds on retry
	good := direct(&cfg, &doc, 0)
	expect_pages(t, &good, 1)
	m.result_destroy(&good.res)
	expect_clean(t, &cfg, before)
}

@(test)
nonzero_compiler_exit_is_a_definitive_rejection :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	doc, dok := small_doc(t)
	if !dok {
		return
	}
	defer m.destroy(&doc)
	r := direct(&cfg, &doc, 0, Hooks{source_override = "#rect("})
	v := m.view(&r.res)
	testing.expect_value(t, v.status, m.Status.Rejected)
	testing.expect_value(t, r.info.disposition, Disposition.Worker_Failed)
	testing.expect_value(t, r.info.launched, true)
	testing.expect_value(t, r.info.flight.verdict, Verdict.Worker_Failed)
	m.result_destroy(&r.res)
	delta := stats_delta(before, stats_snapshot())
	testing.expect_value(t, delta.launches, u64(1))
	testing.expect_value(t, delta.reaped, u64(1))
	testing.expect_value(t, delta.killed, u64(0))
	expect_clean(t, &cfg, before)
}

@(test)
deadline_kills_and_reaps_the_child_then_a_retry_succeeds :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	doc, dok := small_doc(t)
	if !dok {
		return
	}
	defer m.destroy(&doc)
	stall, sok := stall_compiler(t, cfg)
	if !sok {
		return
	}
	slow := cfg
	slow.compiler = stall
	slow.deadline_ms = 1
	r := direct(&slow, &doc, 0)
	testing.expect_value(t, m.view(&r.res).status, m.Status.Unsupported)
	testing.expect_value(t, r.info.disposition, Disposition.Temporary)
	testing.expect_value(t, r.info.flight.reaps, 1)
	m.result_destroy(&r.res)
	delta := stats_delta(before, stats_snapshot())
	testing.expect_value(t, delta.launches, u64(1))
	testing.expect_value(t, delta.killed, u64(1))
	testing.expect_value(t, delta.reaped, u64(1))
	expect_clean(t, &cfg, before)
	good := direct(&cfg, &doc, 0)
	expect_pages(t, &good, 1)
	m.result_destroy(&good.res)
	expect_clean(t, &cfg, before)
}

kill_after_launch :: proc(data: rawptr, child: ^Child) {
	c_killpg(child.pid, 9)
}

@(test)
signal_death_wait_failure_scratch_and_cleanup_faults_are_temporary :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	doc, dok := small_doc(t)
	if !dok {
		return
	}
	defer m.destroy(&doc)
	stall, sok := stall_compiler(t, cfg)
	if !sok {
		return
	}
	stalled := cfg
	stalled.compiler = stall
	// a real signal death, not an injected event
	r := direct(&stalled, &doc, 0, Hooks{after_launch = kill_after_launch})
	testing.expect_value(t, m.view(&r.res).status, m.Status.Unsupported)
	testing.expect_value(t, r.info.flight.verdict, Verdict.Temporary)
	testing.expect_value(t, r.info.flight.reaps, 1)
	m.result_destroy(&r.res)
	d1 := stats_delta(before, stats_snapshot())
	testing.expect_value(t, d1.injected, u64(0))
	testing.expect_value(t, d1.killed, u64(0))
	// injected faults
	for hooks in ([]Hooks{{fail_wait = true}, {fail_prepare = true}, {fail_cleanup = true}}) {
		r = direct(&stalled if hooks.fail_wait else &cfg, &doc, 0, hooks)
		testing.expect_value(t, m.view(&r.res).status, m.Status.Unsupported)
		testing.expect_value(t, len(m.view(&r.res).pages), 0)
		testing.expect_value(t, r.info.live_after, 0)
		m.result_destroy(&r.res)
	}
	d2 := stats_delta(before, stats_snapshot())
	testing.expect_value(t, d2.injected, u64(3))
	expect_clean(t, &cfg, before)
	expect_wait_outcomes_are_recorded(t, cfg, stall, &doc)
	expect_uninspected_scratch_is_retained(t, cfg, &doc)
}


foreign import test_libc "system:System"
@(default_calling_convention = "c")
foreign test_libc {
	@(link_name = "mkfifo")
	test_mkfifo :: proc(path: cstring, mode: u16) -> i32 ---
}

Fifo_Rescue :: struct {
	path: [PATH_CAP]u8,
	ready, done: i32,
	open_count: u64,
	rescued: bool,
	planted: bool,
}

fifo_rescue :: proc(r: ^Fifo_Rescue) {
	for sync.atomic_load(&r.ready) == 0 && sync.atomic_load(&r.done) == 0 {time.sleep(time.Millisecond)}
	start := time.tick_now()
	for sync.atomic_load(&r.done) == 0 {
		if time.duration_seconds(time.tick_since(start)) >= 1 {
			// ready publishes the count for this page. A nonblocking reader can
			// still hold the FIFO open after it has returned from open().
			if stats_snapshot().fds_opened >= r.open_count {return}
			fd := c_open(cstring(raw_data(r.path[:])), i32(0x0001 | 0x0004)) // O_WRONLY | O_NONBLOCK
			if fd >= 0 {
				r.rescued = true
				_ = c_close(fd)
				return
			}
		}
		time.sleep(time.Millisecond)
	}
}

Tamper :: struct {
	kind: string,
	page: int,
	rescue: ^Fifo_Rescue,
}

// put_file writes a fixture file and aborts when the write fails, so a tamper
// step can never silently leave the original output in place.
put_file :: proc(path: string, data: []u8) {
	err := os.write_entire_file(path, data)
	assert(err == nil, "tamper write failed")
}

tamper_output :: proc(data: rawptr, dir: string) {
	tm := (^Tamper)(data)
	name := "page-1.png" if tm.page == 1 else "page-2.png"
	path := strings.concatenate({dir, "/out/", name})
	defer delete(path)
	raw, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		return
	}
	defer delete(raw)
	switch tm.kind {
	case "signature":
		put_file(path, raw[:8])
	case "truncated":
		put_file(path, raw[:len(raw) / 2])
	case "crc":
		bad := clone_bytes(raw)
		defer delete(bad)
		bad[len(bad) - 16] ~= 0x40
		put_file(path, bad)
	case "trailing":
		grown := make([]u8, len(raw) + 1)
		defer delete(grown)
		copy(grown, raw)
		put_file(path, grown)
	case "oversized":
		big := make([]u8, MAX_PNG_TOTAL + 1)
		defer delete(big)
		copy(big, raw)
		put_file(path, big)
	case "extra":
		extra := strings.concatenate({dir, "/out/notes.txt"})
		defer delete(extra)
		put_file(extra, raw[:4])
	case "gap":
		extra := strings.concatenate({dir, "/out/page-7.png"})
		defer delete(extra)
		put_file(extra, raw)
	case "missing":
		buf: [PATH_CAP]u8
		copy(buf[:], path)
		c_unlink(cstring(raw_data(buf[:])))
	case "fifo":
		buf: [PATH_CAP]u8
		copy(buf[:], path)
		assert(c_unlink(cstring(raw_data(buf[:]))) == 0)
		tm.rescue.planted = test_mkfifo(cstring(raw_data(buf[:])), 0o600) == 0
		copy(tm.rescue.path[:], buf[:])
		// Collection opens page files in order, once per page.
		tm.rescue.open_count = stats_snapshot().fds_opened + u64(tm.page)
		sync.atomic_store(&tm.rescue.ready, 1)
	case "symlink":
		buf, tbuf: [PATH_CAP]u8
		copy(buf[:], path)
		target := strings.concatenate({dir, "/main.typ"})
		defer delete(target)
		copy(tbuf[:], target)
		c_unlink(cstring(raw_data(buf[:])))
		c_symlink(cstring(raw_data(tbuf[:])), cstring(raw_data(buf[:])))
	case "hardlink":
		buf, lbuf: [PATH_CAP]u8
		copy(buf[:], path)
		alias := strings.concatenate({dir, "/linked.png"})
		defer delete(alias)
		copy(lbuf[:], alias)
		c_link(cstring(raw_data(buf[:])), cstring(raw_data(lbuf[:])))
	}
}

@(test)
corrupt_incomplete_or_linked_output_is_refused_atomically :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	doc, text, pok := parse_fixture(t, "pagebreak.typ", .Typst)
	if !pok {
		return
	}
	defer delete(text)
	defer m.destroy(&doc)
	// A missing last page of a Typst document cannot be told from a shorter
	// document: only a gap shows.
	cases := []Tamper {
		{kind = "signature", page = 1}, {kind = "truncated", page = 1}, {kind = "crc", page = 1}, {kind = "trailing", page = 1}, {kind = "extra", page = 1}, {kind = "gap", page = 1}, {kind = "missing", page = 1}, {kind = "symlink", page = 1},
		{kind = "hardlink", page = 1}, {kind = "oversized", page = 1}, {kind = "truncated", page = 2}, {kind = "crc", page = 2}, {kind = "symlink", page = 2}, {kind = "fifo", page = 1}, {kind = "fifo", page = 2},
	}
	for &c in cases {
		rescue: Fifo_Rescue
		c.rescue = &rescue
		worker: ^thread.Thread
		if c.kind == "fifo" {
			// lifetime: rescue belongs to this iteration, which joins the worker below.
			worker = thread.create_and_start_with_poly_data(&rescue, fifo_rescue)
			if !testing.expect(t, worker != nil) {return}
		}
		r := direct(&cfg, &doc, 0, Hooks{data = &c, before_collect = tamper_output})
		if worker != nil {
			sync.atomic_store(&rescue.done, 1)
			thread.join(worker)
			thread.destroy(worker)
			testing.expect(t, rescue.planted, "FIFO substitution succeeded")
			testing.expect(t, !rescue.rescued, "FIFO collection did not block")
		}
		v := m.view(&r.res)
		testing.expectf(t, v.status == .Invalid_Result, "%s page %d: status %v", c.kind, c.page, v.status)
		testing.expectf(t, len(v.pages) == 0 && v.text != "", "%s page %d: no page may be published", c.kind, c.page)
		testing.expect_value(t, r.info.pages, 0)
		testing.expect_value(t, r.info.live_after, 0)
		m.result_destroy(&r.res)
	}
	expect_clean(t, &cfg, before)
	expect_transient_io_is_retried(t, cfg)
}


@(test)
fixed_size_checks_refuse_a_page_with_the_wrong_dimensions :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	// a request whose fixed layout is contradicted by the output: the page of a
	// generated LaTeX source replaced by a tiny one
	doc, text, pok := parse_fixture(t, "standalone.tex", .Latex)
	if !pok {
		return
	}
	defer delete(text)
	defer m.destroy(&doc)
	swap :: proc(data: rawptr, dir: string) {
		path := strings.concatenate({dir, "/out/page-1.png"})
		defer delete(path)
		// a valid but wrongly sized PNG: only the fixed 960 px width check refuses it
		tiny := make_png([]u8{0, 128}, Png_Opts{w = 1, h = 1, ctype = 0})
		defer delete(tiny)
		put_file(path, tiny[:])
	}
	r := direct(&cfg, &doc, 0, Hooks{before_collect = swap})
	testing.expect_value(t, m.view(&r.res).status, m.Status.Invalid_Result)
	m.result_destroy(&r.res)
}

@(test)
reply_storage_is_released_even_when_the_scratch_is_poisoned :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	doc, dok := small_doc(t)
	if !dok {
		return
	}
	r: Render
	r.res, r.err = render_with(&cfg, Hooks{}, &doc, 0, poison_allocator(), context.allocator, &r.info)
	m.destroy(&doc) // the result must not point into the document
	if expect_pages(t, &r, 1) {
		img, iok := page_image(t, &r.res, 0)
		if iok {
			testing.expect(t, ink_pixels(img) > 5)
			image_destroy(&img, context.allocator)
		}
	}
	m.result_destroy(&r.res)
}

@(test)
cancellation_flag_kills_the_child_and_cancels :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	doc, dok := small_doc(t)
	if !dok {
		return
	}
	defer m.destroy(&doc)
	flag := i32(0)
	stall, sok := stall_compiler(t, cfg)
	if !sok {
		return
	}
	cancel_cfg := cfg
	cancel_cfg.compiler = stall
	cancel_cfg.cancel = &flag
	raise :: proc(data: rawptr, child: ^Child) {
		sync.atomic_store((^i32)(data), 1)
	}
	r := direct(&cancel_cfg, &doc, 0, Hooks{data = &flag, after_launch = raise})
	testing.expect_value(t, m.view(&r.res).status, m.Status.Unsupported)
	testing.expect_value(t, r.info.disposition, Disposition.Cancelled)
	m.result_destroy(&r.res)
	delta := stats_delta(before, stats_snapshot())
	testing.expect_value(t, delta.killed, u64(1))
	testing.expect_value(t, delta.reaped, u64(1))
	expect_clean(t, &cfg, before)
}

// Maximal runs of rows that contain ink, as first and last row pairs.
ink_bands :: proc(img: Image) -> [dynamic][2]int {
	bands: [dynamic][2]int
	in_band := false
	for y in 0 ..< img.height {
		row := false
		for x in 0 ..< img.width {
			if img.rgba[(y * img.width + x) * 4] < 128 {
				row = true
				break
			}
		}
		if row && !in_band {
			append(&bands, [2]int{y, y})
		} else if row {
			bands[len(bands) - 1][1] = y
		}
		in_band = row
	}
	return bands
}

render_page_image :: proc(t: ^testing.T, cfg: ^Config, src: string, format: m.Format) -> (img: Image, ok: bool) {
	doc, dok := parse_text(t, src, format)
	if !dok {
		return {}, false
	}
	defer m.destroy(&doc)
	r := direct(cfg, &doc, 0)
	defer m.result_destroy(&r.res)
	if !expect_pages(t, &r, 1) {
		return {}, false
	}
	return page_image(t, &r.res, 0)
}

// The decoded LaTeX page is compared with an independently authored Typst
// document and laid out as a heading band above a text band at the page margin.
@(test)
latex_page_layout_matches_an_independent_typst_document :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	latex := "\\documentclass{article}\n\\begin{document}\n\\section{Orbit}\nA \\textbf{command} and \\emph{environment}.\n\\end{document}"
	typst := "= Orbit\n\nA *command* and _environment_.\n"
	plain := "\\documentclass{article}\n\\begin{document}\n\\section{Orbit}\nA command and environment.\n\\end{document}"
	li, lok := render_page_image(t, &cfg, latex, .Latex)
	ti, tok := render_page_image(t, &cfg, typst, .Typst)
	pi, pok := render_page_image(t, &cfg, plain, .Latex)
	if lok && tok && pok {
		testing.expect_value(t, li.width, 960)
		testing.expect_value(t, li.width, ti.width)
		testing.expect_value(t, li.height, ti.height)
		testing.expect(t, string(li.rgba) == string(ti.rgba), "LaTeX page equals the authored Typst page")
		testing.expect(t, string(li.rgba) != string(pi.rgba), "bold and emphasis change the pixels")
		bands := ink_bands(li)
		defer delete(bands)
		testing.expect_value(t, len(bands), 2)
		if len(bands) == 2 {
			testing.expect(t, bands[0][0] >= 24 && bands[0][0] <= 64, "heading starts at the page margin")
			testing.expect(t, bands[1][0] > bands[0][1], "the paragraph lies below the heading")
			testing.expect(t, li.height > bands[1][1], "no ink beyond the page")
		}
		for x in 0 ..< li.width {
			testing.expect(t, li.rgba[x * 4] >= 128, "top row is blank")
		}
	}
	if lok {
		image_destroy(&li, context.allocator)
	}
	if tok {
		image_destroy(&ti, context.allocator)
	}
	if pok {
		image_destroy(&pi, context.allocator)
	}
	expect_clean(t, &cfg, before)
}
