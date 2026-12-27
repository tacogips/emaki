#+test
#+build darwin
package typeset

// Standalone documents through the real pinned compiler. The native documents
// and the controls below are trusted constants written by hand. They reach the
// compiler through Hooks.source_override. Every decoded byte is compared.

import "core:strings"
import "core:sync"
import "core:testing"
import m "../markup"
import mc "../markup_cache"

// Page 0 of the translated source must differ from a plausible wrong rendering.
expect_differs :: proc(t: ^testing.T, cfg: ^Config, doc: ^m.Document, control: string, name: string) {
	wrong := strings.concatenate({HISTORICAL_FIXED, control})
	defer delete(wrong)
	actual := direct(cfg, doc, 0)
	defer m.result_destroy(&actual.res)
	other := direct(cfg, doc, 0, Hooks{source_override = wrong})
	defer m.result_destroy(&other.res)
	if !expect_pages(t, &actual, 1) || !expect_pages(t, &other, 1) {
		return
	}
	a, aok := page_image(t, &actual.res, 0)
	b, bok := page_image(t, &other.res, 0)
	if aok && bok {
		testing.expectf(t, string(a.rgba) != string(b.rgba), "%s: control is indistinguishable", name)
		testing.expectf(t, ink_pixels(b) > 10, "%s: control is blank", name)
	}
	if aok {
		image_destroy(&a, context.allocator)
	}
	if bok {
		image_destroy(&b, context.allocator)
	}
}

@(test)
document_punctuation_comments_and_lists_match_native_typst :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	cache, cok := new_cache(t)
	if !cok {
		return
	}
	defer mc.destroy(&cache)
	before := stats_snapshot()
	Case :: struct {
		source, native: string,
		controls:       [2]string,
	}
	quoted :: `She said "don't" -- then 'wait' --- ok.`
	listed :: "Intro\n- one\n- two\n\n5. five\n+ six\n\nAfter \"x\""
	mixed :: "= A \"b\"\n+ one\n\n+ two\n- three\n$ x^2 $"
	fixture := read_fixture("document_lists.typ")
	defer delete(fixture)
	testing.expect_value(t, trim_ws(fixture), listed)
	cases := [?]Case {
		{
			quoted,
			quoted,
			{`#"She said \"don't\" -- then 'wait' --- ok."`, `She said "don't" --- then 'wait' -- ok.`},
		},
		{
			"Alpha/* hidden */ beta // tail\ngamma https://example.org//path",
			`Alpha beta gamma https://example.org//path`,
			{`#"Alpha/* hidden */ beta // tail gamma https://example.org//path"`, `Alpha beta gamma #"https:"`},
		},
		{
			fixture,
			listed,
			{
				"Intro\n\n#\"- one\"\n\n#\"- two\"\n\n#\"5. five\"\n\n#\"+ six\"\n\nAfter \"x\"",
				"Intro\n- one\n- two\n\n1. five\n+ six\n\nAfter \"x\"",
			},
		},
		{
			mixed + " // c",
			mixed,
			{"= A \"b\"\n1. one\n\n1. two\n- three\n$ x^2 $", "= #\"A \\\"b\\\"\"\n+ one\n\n+ two\n- three\n$ x^2 $"},
		},
	}
	for c in cases {
		doc, dok := parse_text(t, c.source, .Typst)
		if !dok {
			continue
		}
		expect_same_pages(t, &cfg, &doc, 0, HISTORICAL_FIXED, c.native, 1)
		for control in c.controls {
			expect_differs(t, &cfg, &doc, control, c.source)
		}
		// cold and warm cached results equal the direct page
		d := direct(&cfg, &doc, 0)
		cold, cf, _ := cached(&cfg, &cache, &doc, 0)
		warm, wf, wi := cached(&cfg, &cache, &doc, 0)
		testing.expect_value(t, cf, mc.Failure.None)
		testing.expect_value(t, wf, mc.Failure.None)
		testing.expect_value(t, wi.launched, false)
		dv, cv, wv := m.view(&d.res), m.view(&cold), m.view(&warm)
		if len(dv.pages) == 1 && len(cv.pages) == 1 && len(wv.pages) == 1 {
			testing.expect(t, string(dv.pages[0].png) == string(cv.pages[0].png), "cold bytes")
			testing.expect(t, string(dv.pages[0].png) == string(wv.pages[0].png), "warm bytes")
		} else {
			testing.expectf(t, false, "%s: expected one page from every route", c.source)
		}
		m.result_destroy(&d.res)
		m.result_destroy(&cold)
		m.result_destroy(&warm)
		m.destroy(&doc)
	}
	expect_clean(t, &cfg, before)
}

// The leftmost dark column within the rows of a band.
band_left :: proc(img: Image, band: [2]int) -> int {
	for x in 0 ..< img.width {
		for y in band[0] ..= band[1] {
			if img.rgba[(y * img.width + x) * 4] < 128 {
				return x
			}
		}
	}
	return img.width
}

@(test)
document_wrapped_items_keep_their_hanging_indent :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()
	words := strings.repeat("wrapping words ", 8)
	defer delete(words)
	source := strings.concatenate({"- ", words, "$x^2$ end"})
	defer delete(source)
	flat := strings.concatenate({"#\"- ", words, "\"$x^2$ end"})
	defer delete(flat)
	doc, dok := parse_text(t, source, .Typst)
	if !dok {
		return
	}
	defer m.destroy(&doc)
	expect_same_pages(t, &cfg, &doc, 0, HISTORICAL_FIXED, source, 1)
	expect_differs(t, &cfg, &doc, flat, "flat marker")
	r := direct(&cfg, &doc, 0)
	defer m.result_destroy(&r.res)
	if expect_pages(t, &r, 1) {
		img, iok := page_image(t, &r.res, 0)
		if iok {
			bands := ink_bands(img)
			testing.expect(t, len(bands) >= 2, "the item wraps")
			if len(bands) >= 2 {
				first, second := band_left(img, bands[0]), band_left(img, bands[1])
				testing.expectf(t, second >= first + 10, "hanging indent: %d then %d", first, second)
			}
			delete(bands)
			image_destroy(&img, context.allocator)
		}
	}
	expect_clean(t, &cfg, before)
}

@(test)
document_preflight_rejection_and_cancellation_never_publish :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	cache, cok := new_cache(t)
	if !cok {
		return
	}
	defer mc.destroy(&cache)
	before := stats_snapshot()
	// preflight counts the original bytes, comments included
	for extra in ([]int{0, 1}) {
		padding := strings.repeat("x", m.MAX_RENDER_BODY_BYTES - len("a\n//") + extra)
		source := strings.concatenate({"a\n//", padding})
		doc, dok := parse_text(t, source, .Typst)
		if dok {
			r := direct(&cfg, &doc, 0)
			testing.expect_value(t, m.view(&r.res).status, m.Status.Pages if extra == 0 else m.Status.Limited)
			testing.expect_value(t, r.info.launched, extra == 0)
			m.result_destroy(&r.res)
			m.destroy(&doc)
		}
		delete(source)
		delete(padding)
	}
	// What the closed grammar refused and Typst accepts gives pages.
	for source in ([]string{"- a\nsecond", "a /* b", "// only"}) {
		doc, dok := parse_text(t, source, .Typst)
		if !dok {
			continue
		}
		r := direct(&cfg, &doc, 0)
		testing.expect_value(t, m.view(&r.res).status, m.Status.Pages)
		m.result_destroy(&r.res)
		m.destroy(&doc)
	}
	for source in ([]string{"a/*x*/#read(\"p\")"}) {
		doc, dok := parse_text(t, source, .Typst)
		if !dok {
			continue
		}
		r := direct(&cfg, &doc, 0)
		v := m.view(&r.res)
		testing.expect_value(t, v.status, m.Status.Rejected)
		testing.expect_value(t, v.text, source)
		testing.expect_value(t, r.detail.reason, Reason.File_Access)
		m.result_destroy(&r.res)
		m.destroy(&doc)
	}
	doc, dok := parse_text(t, "- \"a\" -- b", .Typst)
	if !dok {
		return
	}
	defer m.destroy(&doc)
	flag := i32(0)
	cancelling := cfg
	stall, sok := stall_compiler(t, cfg)
	if !sok {
		return
	}
	cancelling.compiler = stall
	cancelling.cancel = &flag
	raise :: proc(data: rawptr, child: ^Child) {
		sync.atomic_store((^i32)(data), 1)
	}
	r, f, info := cached(&cancelling, &cache, &doc, 0, Hooks{data = &flag, after_launch = raise})
	testing.expect_value(t, f, mc.Failure.Cancelled)
	testing.expect_value(t, info.disposition, Disposition.Cancelled)
	testing.expect_value(t, len(m.view(&r).pages), 0)
	m.result_destroy(&r)
	sync.atomic_store(&flag, 0)
	cancelling.compiler = cfg.compiler
	r, f, info = cached(&cancelling, &cache, &doc, 0)
	testing.expect_value(t, f, mc.Failure.None)
	testing.expect_value(t, info.launched, true)
	testing.expect_value(t, m.view(&r).status, m.Status.Pages)
	m.result_destroy(&r)
	expect_clean(t, &cfg, before)
}
