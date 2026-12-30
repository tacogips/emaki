#+test
#+build darwin
package typeset

// The provider behind the real markup_cache: cold, warm, joined, negative and
// temporary outcomes, generation isolation, cancellation and the lifetime of
// results. Launch counts are exact because the tests run one at a time.

import "base:runtime"
import "core:sync"
import "core:testing"
import "core:time"
import m "../markup"
import mc "../markup_cache"

DRAWING :: "::: typst\n#rect(width: 20pt, height: 10pt, fill: blue)\n:::\n"

cached :: proc(
	cfg: ^Config,
	c: ^mc.Cache,
	doc: ^m.Document,
	idx: int,
	hooks := Hooks{},
) -> (
	res: m.Result,
	failure: mc.Failure,
	info: Run_Info,
) {
	detail: Detail
	res, failure = render_cached_with(cfg, hooks, c, doc, idx, context.allocator, &info, &detail)
	expect_reason(&res, &detail)
	return
}

new_cache :: proc(t: ^testing.T) -> (c: mc.Cache, ok: bool) {
	f := mc.init(&c, runtime.heap_allocator())
	testing.expect_value(t, f, mc.Failure.None)
	return c, f == .None
}

@(test)
cold_warm_and_moved_anchor_hits_launch_once :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	cache, cok := new_cache(t)
	if !cok {
		return
	}
	defer mc.destroy(&cache)
	doc, dok := parse_text(t, DRAWING)
	if !dok {
		return
	}
	defer m.destroy(&doc)
	before := stats_snapshot()
	r1, f1, i1 := cached(&cfg, &cache, &doc, 0)
	defer m.result_destroy(&r1)
	testing.expect_value(t, f1, mc.Failure.None)
	testing.expect_value(t, m.view(&r1).status, m.Status.Pages)
	testing.expect_value(t, i1.launched, true)
	r2, f2, i2 := cached(&cfg, &cache, &doc, 0)
	defer m.result_destroy(&r2)
	testing.expect_value(t, f2, mc.Failure.None)
	testing.expect_value(t, i2.launched, false)
	testing.expect_value(t, stats_delta(before, stats_snapshot()).launches, u64(1))
	testing.expect(t, string(page_png(&r1, 0)) == string(page_png(&r2, 0)), "warm result equals the cold result")
	// the same body at another anchor is the same cache entry
	moved, mok := parse_text(t, "before\n\n" + DRAWING)
	if mok {
		defer m.destroy(&moved)
		testing.expect_value(t, m.requests(&moved)[0].at.line, 2)
		r3, f3, i3 := cached(&cfg, &cache, &moved, 0)
		defer m.result_destroy(&r3)
		testing.expect_value(t, f3, mc.Failure.None)
		testing.expect_value(t, i3.launched, false)
		testing.expect(t, string(page_png(&r1, 0)) == string(page_png(&r3, 0)))
	}
	testing.expect_value(t, stats_delta(before, stats_snapshot()).launches, u64(1))
	expect_clean(t, &cfg, before)
}

@(test)
negative_results_are_reused_and_temporary_ones_are_not :: proc(t: ^testing.T) {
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
	// a compiler refusal is cached as Rejected and launches once
	bad, bok := parse_text(t, "::: typst\n#read(\"x\")\n:::\n")
	if bok {
		defer m.destroy(&bad)
		for _ in 0 ..< 2 {
			r, f, _ := cached(&cfg, &cache, &bad, 0)
			testing.expect_value(t, f, mc.Failure.None)
			testing.expect_value(t, m.view(&r).status, m.Status.Rejected)
			m.result_destroy(&r)
		}
		testing.expect_value(t, stats_delta(before, stats_snapshot()).launches, u64(1))
	}
	doc, dok := parse_text(t, DRAWING)
	if !dok {
		return
	}
	defer m.destroy(&doc)
	// a definitive compiler failure is cached: the retry without the fault is still Rejected
	r, f, _ := cached(&cfg, &cache, &doc, 0, Hooks{source_override = "#rect("})
	testing.expect_value(t, f, mc.Failure.None)
	testing.expect_value(t, m.view(&r).status, m.Status.Rejected)
	m.result_destroy(&r)
	mid := stats_snapshot()
	r, f, _ = cached(&cfg, &cache, &doc, 0)
	testing.expect_value(t, m.view(&r).status, m.Status.Rejected)
	m.result_destroy(&r)
	testing.expect_value(t, stats_delta(mid, stats_snapshot()).launches, u64(0))
	// a different request: a launch failure is temporary and never retained
	other, ook := parse_text(t, "::: typst\n#circle(radius: 5pt, fill: red)\n:::\n")
	if ook {
		defer m.destroy(&other)
		broken := cfg
		broken.compiler = "/nonexistent/typst-compiler"
		r, f, _ = cached(&broken, &cache, &other, 0)
		testing.expect_value(t, f, mc.Failure.None)
		testing.expect_value(t, m.view(&r).status, m.Status.Unsupported)
		m.result_destroy(&r)
		r, f, _ = cached(&cfg, &cache, &other, 0)
		testing.expect_value(t, m.view(&r).status, m.Status.Pages)
		m.result_destroy(&r)
	}
	expect_clean(t, &cfg, before)
}

@(test)
generation_invalidation_and_cancellation_force_new_work :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	cache, cok := new_cache(t)
	if !cok {
		return
	}
	defer mc.destroy(&cache)
	doc, dok := parse_text(t, DRAWING)
	if !dok {
		return
	}
	defer m.destroy(&doc)
	before := stats_snapshot()
	r, _, i := cached(&cfg, &cache, &doc, 0)
	m.result_destroy(&r)
	next := cfg
	next.generation = cfg.generation + 1
	r, _, i = cached(&next, &cache, &doc, 0)
	testing.expect_value(t, i.launched, true)
	testing.expect_value(t, m.view(&r).status, m.Status.Pages)
	m.result_destroy(&r)
	testing.expect_value(t, stats_delta(before, stats_snapshot()).launches, u64(2))
	// invalidation drops every entry
	testing.expect_value(t, mc.invalidate(&cache), mc.Failure.None)
	r, _, i = cached(&cfg, &cache, &doc, 0)
	testing.expect_value(t, i.launched, true)
	m.result_destroy(&r)
	// cancellation during work: no result and nothing admitted
	cancel_doc, cok2 := parse_text(t, "::: typst\n#square(size: 9pt, fill: lime)\n:::\n")
	if !cok2 {
		return
	}
	defer m.destroy(&cancel_doc)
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
	f: mc.Failure
	info: Run_Info
	r, f, info = cached(&cancelling,&cache, &cancel_doc, 0, Hooks{data = &flag, after_launch = raise})
	testing.expect_value(t, f, mc.Failure.Cancelled)
	testing.expect_value(t, info.disposition, Disposition.Cancelled)
	testing.expect_value(t, len(m.view(&r).pages), 0)
	m.result_destroy(&r)
	sync.atomic_store(&flag, 0)
	cancelling.compiler = cfg.compiler
	r, f, info = cached(&cancelling, &cache, &cancel_doc, 0)
	testing.expect_value(t, f, mc.Failure.None)
	testing.expect_value(t, info.launched, true)
	testing.expect_value(t, m.view(&r).status, m.Status.Pages)
	m.result_destroy(&r)
	expect_clean(t, &cfg, before)
}

@(test)
an_attached_duplicate_joins_the_single_flight :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	cache, cok := new_cache(t)
	if !cok {
		return
	}
	doc, dok := parse_text(t, DRAWING)
	if !dok {
		_ = mc.destroy(&cache)
		return
	}
	// Each thread start refused in turn, on its own cache: the caller learns it, nothing stays
	// blocked and no child is left. Only the leader that started launches.
	for deny in 1 ..= 2 {
		refused, rok := new_cache(t)
		if !rok {
			break
		}
		at := stats_snapshot()
		a, b: Pair
		start := time.tick_now()
		testing.expect(t, !run_pair(t, &a, &b, &cfg, &refused, &doc, Hooks{}, deny = deny))
		testing.expectf(t, time.duration_seconds(time.tick_since(start)) < 9, "start %d: the leader waited for an absent follower", deny)
		testing.expect_value(t, stats_delta(at, stats_snapshot()).launches, u64(deny - 1))
		expect_clean(t, &cfg, at)
		testing.expect_value(t, mc.destroy(&refused), mc.Failure.None)
	}
	before := stats_snapshot()
	leader, follower: Pair
	if !run_pair(t, &leader, &follower, &cfg, &cache, &doc, Hooks{}) {
		m.destroy(&doc)
		_ = mc.destroy(&cache)
		return
	}
	testing.expect(t, follower.attached, "the follower joined the flight")
	testing.expect_value(t, leader.failure, mc.Failure.None)
	testing.expect_value(t, follower.failure, mc.Failure.None)
	testing.expect_value(t, leader.info.launched, true)
	testing.expect_value(t, follower.info.launched, false)
	testing.expect_value(t, stats_delta(before, stats_snapshot()).launches, u64(1))
	testing.expect_value(t, m.view(&leader.res).status, m.Status.Pages)
	testing.expect_value(t, m.view(&follower.res).status, m.Status.Pages)
	testing.expect(t, string(page_png(&leader.res, 0)) == string(page_png(&follower.res, 0)))

	// results are independent owners: mutate one, destroy the document and the
	// cache, and the others still decode
	page_png(&leader.res, 0)[0] = 0
	warm, wf, wi := cached(&cfg, &cache, &doc, 0)
	testing.expect_value(t, wf, mc.Failure.None)
	testing.expect_value(t, wi.launched, false)
	m.destroy(&doc)
	testing.expect_value(t, mc.destroy(&cache), mc.Failure.None)
	testing.expect_value(t, page_png(&follower.res, 0)[0], u8(0x89))
	testing.expect_value(t, page_png(&warm, 0)[0], u8(0x89))
	img, iok := decode_image(page_png(&warm, 0), context.allocator)
	testing.expect(t, iok)
	if iok {
		image_destroy(&img, context.allocator)
	}
	m.result_destroy(&leader.res)
	m.result_destroy(&follower.res)
	m.result_destroy(&warm)
	expect_clean(t, &cfg, before)
}

Fixture_Case :: struct {
	name:   string,
	format: m.Format,
}

@(test)
original_fixtures_render_identically_direct_cold_and_warm :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	cache, cok := new_cache(t)
	if !cok {
		return
	}
	defer mc.destroy(&cache)
	cases := [?]Fixture_Case{{"drawing_absolute.dj", .Djot}, {"standalone.typ", .Typst}, {"standalone.tex", .Latex}}
	before := stats_snapshot()
	for c in cases {
		doc, text, pok := parse_fixture(t, c.name, c.format)
		if !pok {
			continue
		}
		defer delete(text)
		defer m.destroy(&doc)
		d := direct(&cfg, &doc, 0)
		defer m.result_destroy(&d.res)
		dv := m.view(&d.res)
		testing.expectf(t, dv.status == .Pages && len(dv.pages) >= 1, "%s direct", c.name)
		if dv.status != .Pages || len(dv.pages) == 0 {
			continue
		}
		mark := stats_snapshot()
		cold, cf, ci := cached(&cfg, &cache, &doc, 0)
		defer m.result_destroy(&cold)
		warm, wf, wi := cached(&cfg, &cache, &doc, 0)
		defer m.result_destroy(&warm)
		testing.expect_value(t, cf, mc.Failure.None)
		testing.expect_value(t, wf, mc.Failure.None)
		testing.expect_value(t, ci.launched, true)
		testing.expect_value(t, wi.launched, false)
		testing.expect_value(t, stats_delta(mark, stats_snapshot()).launches, u64(1))
		cv, wv := m.view(&cold), m.view(&warm)
		testing.expect_value(t, cv.status, dv.status)
		testing.expect_value(t, wv.status, dv.status)
		testing.expect_value(t, cv.text, dv.text)
		testing.expect_value(t, wv.text, dv.text)
		testing.expect_value(t, len(cv.pages), len(dv.pages))
		testing.expect_value(t, len(wv.pages), len(dv.pages))
		if len(cv.pages) == len(dv.pages) && len(wv.pages) == len(dv.pages) {
			for i in 0 ..< len(dv.pages) {
				testing.expect_value(t, cv.pages[i].width, dv.pages[i].width)
				testing.expect_value(t, cv.pages[i].height, dv.pages[i].height)
				testing.expect_value(t, wv.pages[i].width, dv.pages[i].width)
				testing.expect_value(t, wv.pages[i].height, dv.pages[i].height)
				testing.expectf(t, string(cv.pages[i].png) == string(dv.pages[i].png), "%s cold page %d bytes", c.name, i)
				testing.expectf(t, string(wv.pages[i].png) == string(dv.pages[i].png), "%s warm page %d bytes", c.name, i)
			}
		}
	}
	expect_clean(t, &cfg, before)
}

// Every request of every fixture, including the rejected and malformed ones and
// the alt free images around a drawing, must come out of the real document and
// render path identically when rendered directly, cold through the cache and
// warm from the cache.
@(test)
every_fixture_request_matches_direct_cold_and_warm :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	cache, cok := new_cache(t)
	if !cok {
		return
	}
	defer mc.destroy(&cache)
	cases := [?]Fixture_Case {
		{"mixed.dj", .Djot},
		{"fenced_math.dj", .Djot},
		{"drawing_relative.dj", .Djot},
		{"altfree.dj", .Djot},
		{"broken_div.dj", .Djot},
		{"pagebreak.typ", .Typst},
		{"newcommand.tex", .Latex},
	}
	expected_requests := [?]int{5, 1, 1, 1, 1, 1, 1}
	before := stats_snapshot()
	for c, ci in cases {
		doc, text, pok := parse_fixture(t, c.name, c.format)
		if !pok {
			continue
		}
		defer delete(text)
		defer m.destroy(&doc)
		count := len(m.requests(&doc))
		testing.expectf(t, count == expected_requests[ci], "%s has %d requests", c.name, count)
		for i in 0 ..< count {
			d := direct(&cfg, &doc, i)
			cold, cf, _ := cached(&cfg, &cache, &doc, i)
			warm, wf, wi := cached(&cfg, &cache, &doc, i)
			testing.expect_value(t, d.err, m.Error.None)
			testing.expect_value(t, cf, mc.Failure.None)
			testing.expect_value(t, wf, mc.Failure.None)
			testing.expectf(t, !wi.launched, "%s request %d warm launch", c.name, i)
			dv, cv, wv := m.view(&d.res), m.view(&cold), m.view(&warm)
			testing.expectf(t, dv.status == cv.status && dv.status == wv.status, "%s request %d status", c.name, i)
			testing.expectf(t, dv.text == cv.text && dv.text == wv.text, "%s request %d fallback text", c.name, i)
			testing.expectf(t, len(dv.pages) == len(cv.pages) && len(dv.pages) == len(wv.pages), "%s request %d page count", c.name, i)
			if len(dv.pages) == len(cv.pages) && len(dv.pages) == len(wv.pages) {
				for p in 0 ..< len(dv.pages) {
					testing.expectf(
						t,
						string(dv.pages[p].png) == string(cv.pages[p].png) && string(dv.pages[p].png) == string(wv.pages[p].png),
						"%s request %d page %d bytes",
						c.name,
						i,
						p,
					)
				}
			}
			// the malformed region and the recursive macro stay visible text, never pages
			if c.name == "broken_div.dj" || c.name == "newcommand.tex" {
				testing.expectf(t, dv.status == .Rejected && len(dv.pages) == 0 && dv.text != "", "%s stays visible", c.name)
			} else {
				testing.expectf(t, dv.status == .Pages && len(dv.pages) >= 1, "%s request %d renders", c.name, i)
			}
			m.result_destroy(&d.res)
			m.result_destroy(&cold)
			m.result_destroy(&warm)
		}
	}
	// alt free images keep their order and targets around the drawing and are not requests
	adoc, atext, aok := parse_fixture(t, "altfree.dj")
	if aok {
		defer delete(atext)
		defer m.destroy(&adoc)
		bs := m.blocks(&adoc)
		testing.expect_value(t, len(bs), 3)
		if len(bs) == 3 {
			testing.expect_value(t, bs[0].kind, m.Kind.Image)
			testing.expect_value(t, bs[0].target, "photo.png")
			testing.expect_value(t, bs[0].text, "")
			testing.expect_value(t, bs[1].kind, m.Kind.Typeset)
			testing.expect_value(t, bs[2].kind, m.Kind.Image)
			testing.expect_value(t, bs[2].target, "after.png")
		}
		targets := m.image_targets(&adoc)
		testing.expect_value(t, len(targets), 2)
		if len(targets) == 2 {
			testing.expect_value(t, targets[0], "photo.png")
			testing.expect_value(t, targets[1], "after.png")
		}
	}
	expect_clean(t, &cfg, before)
}
