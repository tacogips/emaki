#+test
#+build darwin
package typeset

// The real pinned compiler behind the real markup_cache for the cases the
// synthetic cache tests cannot reach: the entry count and byte limits with real
// pages, negative keys per syntax, and a joined follower that is released after
// a leader failure. The leader is held until the cache reports the follower
// attached to its flight. A failing child is a controlled one, a compiler run
// on source that Typst rejects or a signal to the child after a real launch.

import "base:runtime"
import "core:fmt"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import m "../markup"
import mc "../markup_cache"

Drawn :: struct {
	status:   m.Status,
	launched: bool,
	png_len:  int,
	failure:  mc.Failure,
	png_head: u8,
}

// Renders the drawing of the given width through the cache and reports what
// the caller saw. The page is copied out of the owned result before release.
draw_width :: proc(t: ^testing.T, cfg: ^Config, c: ^mc.Cache, width: int) -> (d: Drawn, ok: bool) {
	text := fmt.aprintf("::: typst\n#rect(width: %dpt, height: 10pt, fill: blue)\n:::\n", width)
	defer delete(text)
	doc, dok := parse_text(t, text)
	if !dok {
		return {}, false
	}
	defer m.destroy(&doc)
	res, failure, info := cached(cfg, c, &doc, 0)
	defer m.result_destroy(&res)
	v := m.view(&res)
	d = Drawn {
		status   = v.status,
		launched = info.launched,
		failure  = failure,
	}
	if len(v.pages) > 0 {
		d.png_len = len(v.pages[0].png)
		d.png_head = v.pages[0].png[0]
	}
	return d, true
}

@(test)
count_limit_evicts_the_oldest_real_page_first :: proc(t: ^testing.T) {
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
	first_len := 0
	// the limit is 32 ready entries, so 33 distinct real pages push the first one out
	for i in 0 ..< mc.MAX_ENTRIES + 1 {
		d, dok := draw_width(t, &cfg, &cache, 10 + i)
		if !dok {
			return
		}
		testing.expect_value(t, d.status, m.Status.Pages)
		testing.expect_value(t, d.launched, true)
		testing.expectf(t, d.png_len > 0 && d.png_len < mc.MAX_ENTRY_BYTES, "page %d has %d bytes", i, d.png_len)
		testing.expect_value(t, d.png_head, u8(0x89))
		if i == 0 {
			first_len = d.png_len
		}
	}
	testing.expect_value(t, stats_delta(before, stats_snapshot()).launches, u64(mc.MAX_ENTRIES + 1))
	// the newest and the second oldest are still ready
	newest, _ := draw_width(t, &cfg, &cache, 10 + mc.MAX_ENTRIES)
	testing.expect_value(t, newest.launched, false)
	testing.expect_value(t, newest.status, m.Status.Pages)
	second, _ := draw_width(t, &cfg, &cache, 11)
	testing.expect_value(t, second.launched, false)
	testing.expect_value(t, second.status, m.Status.Pages)
	testing.expect_value(t, stats_delta(before, stats_snapshot()).launches, u64(mc.MAX_ENTRIES + 1))
	// the oldest was evicted and its render compiles again to the same bytes size
	oldest, _ := draw_width(t, &cfg, &cache, 10)
	testing.expect_value(t, oldest.launched, true)
	testing.expect_value(t, oldest.status, m.Status.Pages)
	testing.expect_value(t, oldest.png_len, first_len)
	testing.expect_value(t, stats_delta(before, stats_snapshot()).launches, u64(mc.MAX_ENTRIES + 2))
	expect_clean(t, &cfg, before)
}

// Renders one Djot source through the cache and returns the launch flag and the
// summed PNG length of its pages.
draw_bytes :: proc(t: ^testing.T, cfg: ^Config, c: ^mc.Cache, src: string) -> (launched: bool, bytes: int) {
	doc, dok := parse_text(t, src)
	if !dok {
		return
	}
	defer m.destroy(&doc)
	res, failure, info := cached(cfg, c, &doc, 0)
	defer m.result_destroy(&res)
	testing.expect_value(t, failure, mc.Failure.None)
	v := m.view(&res)
	testing.expect_value(t, v.status, m.Status.Pages)
	for page in v.pages {
		bytes += len(page.png)
	}
	return info.launched, bytes
}

@(test)
byte_budget_evicts_the_oldest_real_pages_first :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	// the second source has two pages, so its charge is a sum
	sources := [3]string {
		"::: typst\n#rect(width: 30pt, height: 10pt, fill: blue)\n:::\n",
		"::: typst\n#circle(radius: 9pt, fill: red)\n#pagebreak()\n#square(size: 12pt, fill: lime)\n:::\n",
		"::: typst\n#ellipse(width: 40pt, height: 20pt, fill: orange)\n:::\n",
	}
	size: [3]int
	for src, i in sources {
		doc, dok := parse_text(t, src)
		if !dok {
			return
		}
		d := direct(&cfg, &doc, 0)
		pages := len(m.view(&d.res).pages)
		for page in m.view(&d.res).pages {
			size[i] += len(page.png)
		}
		m.result_destroy(&d.res)
		m.destroy(&doc)
		testing.expect_value(t, pages, 2 if i == 1 else 1)
		if size[i] == 0 {
			testing.expectf(t, false, "source %d has no page bytes", i)
			return
		}
	}
	all := size[0] + size[1] + size[2]
	// an exact fit keeps all three, one byte less drops the oldest only
	for short in 0 ..< 2 {
		total := all - short
		cache: mc.Cache
		limits := mc.Limits{count = mc.MAX_ENTRIES, entry = total, total = total}
		testing.expect_value(t, mc.init_bounded(&cache, runtime.heap_allocator(), limits), mc.Failure.None)
		defer mc.destroy(&cache)
		before := stats_snapshot()
		for src, i in sources {
			launched, bytes := draw_bytes(t, &cfg, &cache, src)
			testing.expect_value(t, launched, true)
			testing.expect_value(t, bytes, size[i])
		}
		// newest first, a hit does not reorder the FIFO
		for i in ([]int{2, 1}) {
			launched, _ := draw_bytes(t, &cfg, &cache, sources[i])
			testing.expect_value(t, launched, false)
		}
		launched, _ := draw_bytes(t, &cfg, &cache, sources[0])
		testing.expect_value(t, launched, short == 1)
		if short == 1 {
			// readmitting the first drops the second, although it was hit just before
			launched, _ = draw_bytes(t, &cfg, &cache, sources[2])
			testing.expect_value(t, launched, false)
			launched, _ = draw_bytes(t, &cfg, &cache, sources[1])
			testing.expect_value(t, launched, true)
		}
		expect_clean(t, &cfg, before)
	}
}

// The same body in two syntaxes is two keys. A body the compiler rejects as
// Typst math is cached as Rejected without hiding the LaTeX math page.
@(test)
negative_keys_are_separate_per_syntax :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	TYPST :: "```typst-math\n\\frac{1}{2}\n```\n"
	LATEX :: "```latex-math\n\\frac{1}{2}\n```\n"
	orders := [2][2]string{{TYPST, LATEX}, {LATEX, TYPST}}
	for order in orders {
		cache, cok := new_cache(t)
		if !cok {
			return
		}
		before := stats_snapshot()
		type_of := [2]m.Status{}
		for src, k in order {
			doc, dok := parse_text(t, src)
			if !dok {
				_ = mc.destroy(&cache)
				return
			}
			dir := direct(&cfg, &doc, 0)
			compiles := dir.info.launched
			type_of[k] = m.view(&dir.res).status
			m.result_destroy(&dir.res)
			// the cached answer for each syntax equals its own direct answer, cold and warm
			for pass in 0 ..< 2 {
				r, f, info := cached(&cfg, &cache, &doc, 0)
				testing.expect_value(t, f, mc.Failure.None)
				testing.expect_value(t, info.launched, compiles && pass == 0)
				testing.expect_value(t, m.view(&r).status, type_of[k])
				m.result_destroy(&r)
			}
			m.destroy(&doc)
		}
		testing.expect(t, type_of[0] != type_of[1], "the two syntaxes must disagree on the same body")
		testing.expect(t, type_of[0] == .Pages || type_of[1] == .Pages, "one syntax renders the body")
		testing.expect_value(t, mc.destroy(&cache), mc.Failure.None)
		expect_clean(t, &cfg, before)
	}
}

Pair :: struct {
	cfg:      ^Config,
	cache:    ^mc.Cache,
	doc:      ^m.Document,
	hooks:    Hooks,
	up:       sync.Sema, // posted by the leader hook once its child exists
	alone:    i32, // atomic: the follower could not start, so the leader must not wait for it
	attached: bool, // the cache reported the follower inside the leader's flight
	kill:     bool, // the leader hook kills its child before the follower joins
	res:      m.Result,
	failure:  mc.Failure,
	info:     Run_Info,
	detail:   Detail,
}

// The leader holds its flight until the cache reports one joined reader, which it can only
// poll. The deadline only bounds a broken run, which then fails on attached.
hold_for_follower :: proc(data: rawptr, child: ^Child) {
	p := (^Pair)(data)
	if p.kill {
		// a real signal death, delivered before the child can finish
		c_killpg(child.pid, 9)
	}
	sync.sema_post(&p.up)
	start := time.tick_now()
	for sync.atomic_load(&p.alone) == 0 && time.duration_seconds(time.tick_since(start)) < 10 {
		if mc.joined_readers(p.cache) == 1 {
			p.attached = true
			return
		}
		time.sleep(time.Millisecond)
	}
}

leader_proc :: proc(p: ^Pair) {
	p.res, p.failure = render_cached_with(p.cfg, p.hooks, p.cache, p.doc, 0, runtime.heap_allocator(), &p.info, &p.detail)
	expect_reason(&p.res, &p.detail)
}

// Renders only after the leader hook ran, so it cannot lead.
follower_proc :: proc(p: ^Pair) {
	sync.sema_wait_with_timeout(&p.up, 10 * time.Second)
	p.res, p.failure = render_cached_with(p.cfg, Hooks{}, p.cache, p.doc, 0, runtime.heap_allocator(), &p.info, &p.detail)
	expect_reason(&p.res, &p.detail)
}

// Runs a leader with the given hooks and one follower for the same request. False: a thread
// could not be started (deny refuses the first or the second start in a test). Every thread that
// started has been joined then, and neither Pair holds a result.
run_pair :: proc(
	t: ^testing.T,
	leader, follower: ^Pair,
	cfg: ^Config,
	cache: ^mc.Cache,
	doc: ^m.Document,
	leader_hooks: Hooks,
	kill := false,
	deny := 0,
) -> bool {
	leader^ = Pair{cfg = cfg, cache = cache, doc = doc, hooks = leader_hooks}
	follower^ = Pair{cfg = cfg, cache = cache, doc = doc, kill = kill}
	leader.hooks.data = follower
	leader.hooks.after_launch = hold_for_follower
	defer leader.hooks = {}
	// lifetime: the caller owns both Pairs; both threads are joined before run_pair returns.
	t1, t2: ^thread.Thread
	if deny != 1 {
		t1 = thread.create_and_start_with_poly_data(leader, leader_proc)
	}
	if t1 == nil {
		if deny == 0 {testing.expect(t, false, "the leader thread did not start")}
		return false
	}
	if deny != 2 {
		t2 = thread.create_and_start_with_poly_data(follower, follower_proc)
	}
	if t2 == nil {
		if deny == 0 {testing.expect(t, false, "the follower thread did not start")}
		sync.atomic_store(&follower.alone, 1)
		thread.destroy(t1)
		m.result_destroy(&leader.res)
		return false
	}
	thread.destroy(t1)
	thread.destroy(t2)
	return true
}

@(test)
joined_follower_receives_the_cached_compiler_rejection :: proc(t: ^testing.T) {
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
	// a real compiler run that exits with an error is the controlled failing child
	leader, follower: Pair
	if !run_pair(t, &leader, &follower, &cfg, &cache, &doc, Hooks{source_override = "#rect("}) {return}
	defer m.result_destroy(&leader.res)
	defer m.result_destroy(&follower.res)
	testing.expect(t, follower.attached, "the follower joined the flight")
	testing.expect_value(t, leader.failure, mc.Failure.None)
	testing.expect_value(t, follower.failure, mc.Failure.None)
	testing.expect_value(t, leader.info.launched, true)
	testing.expect_value(t, follower.info.launched, false)
	testing.expect_value(t, m.view(&leader.res).status, m.Status.Rejected)
	testing.expect_value(t, m.view(&follower.res).status, m.Status.Rejected)
	testing.expect_value(t, stats_delta(before, stats_snapshot()).launches, u64(1))
	// the active slot was released: the next request is a cached rejection with no launch
	again, f, info := cached(&cfg, &cache, &doc, 0)
	defer m.result_destroy(&again)
	testing.expect_value(t, f, mc.Failure.None)
	testing.expect_value(t, info.launched, false)
	testing.expect_value(t, m.view(&again).status, m.Status.Rejected)
	// and a different request still compiles
	other, ook := parse_text(t, "::: typst\n#circle(radius: 6pt, fill: red)\n:::\n")
	if ook {
		defer m.destroy(&other)
		r, f2, i2 := cached(&cfg, &cache, &other, 0)
		defer m.result_destroy(&r)
		testing.expect_value(t, f2, mc.Failure.None)
		testing.expect_value(t, i2.launched, true)
		testing.expect_value(t, m.view(&r).status, m.Status.Pages)
	}
	expect_clean(t, &cfg, before)
}

@(test)
joined_follower_is_released_after_a_temporary_leader_failure :: proc(t: ^testing.T) {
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
	// a signal death of the real child is temporary and must not be cached
	stall, sok := stall_compiler(t, cfg)
	if !sok {
		return
	}
	stalled := cfg
	stalled.compiler = stall
	leader, follower: Pair
	if !run_pair(t, &leader, &follower, &stalled, &cache, &doc, Hooks{}, true) {return}
	defer m.result_destroy(&leader.res)
	defer m.result_destroy(&follower.res)
	testing.expect(t, follower.attached, "the follower joined the flight")
	testing.expect_value(t, leader.failure, mc.Failure.None)
	testing.expect_value(t, follower.failure, mc.Failure.None)
	testing.expect_value(t, leader.info.launched, true)
	testing.expect_value(t, follower.info.launched, false)
	testing.expect_value(t, stats_delta(before, stats_snapshot()).launches, u64(1))
	testing.expect_value(t, m.view(&leader.res).status, m.Status.Unsupported)
	testing.expect_value(t, m.view(&follower.res).status, m.Status.Unsupported)
	// the leader failure was not retained: a later request renders real pages
	again, f, info := cached(&cfg, &cache, &doc, 0)
	defer m.result_destroy(&again)
	testing.expect_value(t, f, mc.Failure.None)
	testing.expect_value(t, info.launched, true)
	testing.expect_value(t, m.view(&again).status, m.Status.Pages)
	testing.expect_value(t, string(page_png(&again, 0)[:4]), "\x89PNG")
	expect_clean(t, &cfg, before)
}

@(test)
joined_follower_shares_one_launch_once_attached :: proc(t: ^testing.T) {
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
	leader, follower: Pair
	if !run_pair(t, &leader, &follower, &cfg, &cache, &doc, Hooks{}) {return}
	defer m.result_destroy(&leader.res)
	defer m.result_destroy(&follower.res)
	testing.expect(t, follower.attached, "the follower joined the flight")
	testing.expect_value(t, leader.failure, mc.Failure.None)
	testing.expect_value(t, follower.failure, mc.Failure.None)
	testing.expect_value(t, leader.info.launched, true)
	testing.expect_value(t, follower.info.launched, false)
	testing.expect_value(t, stats_delta(before, stats_snapshot()).launches, u64(1))
	testing.expect_value(t, m.view(&leader.res).status, m.Status.Pages)
	testing.expect_value(t, m.view(&follower.res).status, m.Status.Pages)
	testing.expect(t, string(page_png(&leader.res, 0)) == string(page_png(&follower.res, 0)))
	expect_clean(t, &cfg, before)
}
