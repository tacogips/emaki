#+test
#+build darwin
package chart_view

// Windowless tests of the painter internals: the lifetime state machine (differential
// against an independent transcription of Lifetime.lean over every short schedule),
// allocation-failure sweeps of painter_init, the CoreText measurer, and the sprite cache
// pin and eviction rules. Real offscreen pixels are tested by tests/render_consumer.
// A missing Metal device fails these tests.

import "base:runtime"
import "core:testing"
import "core:unicode/utf8"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import ci "interaction"
import sc "../sprite_cache"

// ---------------------------------------------------------------------------
// Lifetime

Ref :: struct {
	phase, closed, gen, acq, ret, seq: int,
}

// Independent transcription of step in metal_notes/Lifetime.lean.
ref_reserve :: proc(s: Ref) -> Ref {
	if s.phase == 0 && s.closed == 0 {
		return Ref{1, s.closed, s.gen + 1, s.acq + 1, s.ret, s.seq}
	}
	return s
}

ref_retire :: proc(s: Ref) -> Ref {
	r := s
	r.phase = 0
	r.ret += 1
	return r
}

ref_tok :: proc(s: Ref, op: int, t: int, q: int) -> Ref {
	switch op {
	case 1: // stage_fail
		if s.phase == 1 && t == s.gen {return ref_retire(s)}
	case 2: // staged
		if s.phase == 1 && t == s.gen {
			r := s
			r.phase = 2
			return r
		}
	case 3, 4: // discard, encode_abort
		if s.phase == 2 && t == s.gen {return ref_retire(s)}
	case 5: // encode
		if s.phase == 2 && t == s.gen && q >= 1 {
			r := s
			r.phase = 3
			r.seq = q
			return r
		}
	case 7: // complete (ok in q: 1 or 0)
		if (s.phase == 3 || s.phase == 4) && t == s.gen {
			if q == 1 {return ref_retire(s)}
			r := s
			r.phase = 5
			return r
		}
	}
	return s
}

ref_reconcile :: proc(s: Ref, n: int, settled, fail: bool) -> Ref {
	r := s
	if s.phase == 3 {
		if n + 1 == s.seq {return ref_retire(s)}
		if n == s.seq {
			if fail {
				r.phase = 5
			} else if settled {
				return ref_retire(s)
			} else {
				r.phase = 4
			}
			return r
		}
		r.phase = 5
		return r
	}
	if s.phase == 4 {
		if fail {
			r.phase = 5
		} else if settled {
			return ref_retire(s)
		}
	}
	return r
}

ref_close :: proc(s: Ref, drained: bool) -> Ref {
	r := s
	r.closed = 1
	if s.phase == 0 {return r}
	if s.phase == 1 || s.phase == 2 || drained {
		r.phase = 0
		r.ret += 1
	}
	return r
}

ref_timeout :: proc(s: Ref) -> Ref {
	if s.phase == 3 || s.phase == 4 {
		r := s
		r.phase = 5
		return r
	}
	return s
}

Act :: struct {
	op:      int, // 0 reserve 1 stage_fail 2 staged 3 discard 4 encode_abort 5 encode 6 reconcile 7 complete 8 timeout 9 close
	t, q, n: int,
	flag_a:  bool, // settled / drained
	flag_b:  bool, // fail
}

apply_ref :: proc(s: Ref, a: Act) -> Ref {
	switch a.op {
	case 0:
		return ref_reserve(s)
	case 1, 2, 3, 4, 5:
		return ref_tok(s, a.op, a.t, a.q)
	case 6:
		return ref_reconcile(s, a.n, a.flag_a, a.flag_b)
	case 7:
		return ref_tok(s, 7, a.t, a.q)
	case 8:
		return ref_timeout(s)
	case 9:
		return ref_close(s, a.flag_a)
	}
	return s
}

apply_life :: proc(l: ^Life, a: Act) {
	tok := Token{owner = l.owner, gen = u64(a.t)}
	switch a.op {
	case 0:
		life_reserve(l)
	case 1:
		life_stage_failed(l, tok)
	case 2:
		life_staged(l, tok)
	case 3:
		life_discard(l, tok)
	case 4:
		life_encode_aborted(l, tok)
	case 5:
		life_encoded(l, tok, u32(a.q))
	case 6:
		life_reconcile(l, u32(a.n), a.flag_a, a.flag_b)
	case 7:
		life_complete(l, tok, a.q == 1)
	case 8:
		life_timeout(l)
	case 9:
		life_close(l, a.flag_a)
	}
}

ref_of :: proc(l: Life) -> Ref {
	return Ref{int(l.phase), l.closed ? 1 : 0, int(l.gen), int(l.acquired), int(l.retired), int(l.seq)}
}

lifetime_alphabet :: proc() -> []Act {
	acts := make([dynamic]Act, 0, 64, context.temp_allocator)
	append(&acts, Act{op = 0})
	for t in 1 ..= 2 {
		append(&acts, Act{op = 1, t = t}, Act{op = 2, t = t}, Act{op = 3, t = t}, Act{op = 4, t = t})
		for q in ([2]int{1, 3}) {
			append(&acts, Act{op = 5, t = t, q = q})
		}
		append(&acts, Act{op = 7, t = t, q = 1}, Act{op = 7, t = t, q = 0})
	}
	for n in ([4]int{0, 2, 3, 5}) {
		for settled in ([2]bool{false, true}) {
			for fail in ([2]bool{false, true}) {
				append(&acts, Act{op = 6, n = n, flag_a = settled, flag_b = fail})
			}
		}
	}
	append(&acts, Act{op = 8}, Act{op = 9}, Act{op = 9, flag_a = true})
	return acts[:]
}

@(private = "file")
walk_lifetime :: proc(t: ^testing.T, acts: []Act, l: Life, s: Ref, depth: int, count: ^int) {
	if depth == 0 {
		return
	}
	for a in acts {
		next := l
		apply_life(&next, a)
		want := apply_ref(s, a)
		count^ += 1
		if !testing.expectf(t, ref_of(next) == want, "act %v from %v: got %v want %v", a, s, ref_of(next), want) {
			return
		}
		if !testing.expectf(t, life_safe(&next), "unsafe after %v: %v", a, next) {
			return
		}
		// A reservation takes a new generation only from an idle, fully retired frame.
		if a.op == 0 && next.gen != l.gen {
			testing.expect(t, l.phase == .Idle && l.acquired == l.retired)
		}
		// The outstanding generation never changes while occupied.
		if l.phase != .Idle {
			testing.expect(t, next.gen == l.gen)
		}
		testing.expect(t, next.retired <= l.retired + 1)
		walk_lifetime(t, acts, next, want, depth - 1, count)
	}
}

@(test)
lifetime_matches_lean_model_exhaustively :: proc(t: ^testing.T) {
	l: Life
	life_init(&l, 0x1000)
	acts := lifetime_alphabet()
	count := 0
	walk_lifetime(t, acts, l, Ref{}, 4, &count)
	testing.expectf(t, count > 1_000_000, "walked %d transitions", count)
	free_all(context.temp_allocator)
}

@(test)
lifetime_named_schedules :: proc(t: ^testing.T) {
	l: Life
	life_init(&l, 0x2000)

	// Success: one retirement, then reuse.
	tok, r := life_reserve(&l)
	testing.expect_value(t, r, Life_Result.Ok)
	_, r2 := life_reserve(&l)
	testing.expect_value(t, r2, Life_Result.Busy)
	testing.expect_value(t, life_staged(&l, tok), Life_Result.Ok)
	testing.expect_value(t, life_encoded(&l, tok, 3), Life_Result.Ok)
	testing.expect_value(t, life_reconcile(&l, 3, false, false), Life_Result.Ok)
	testing.expect_value(t, l.phase, Phase.Submitted)
	_, r3 := life_reserve(&l)
	testing.expect_value(t, r3, Life_Result.Busy)
	testing.expect_value(t, life_reconcile(&l, 3, true, false), Life_Result.Ok)
	testing.expect_value(t, l.phase, Phase.Idle)
	testing.expect_value(t, l.reason, Retire_Reason.Completed)
	testing.expect_value(t, l.retired, u64(1))

	// A token of the retired generation is stale and counted.
	testing.expect_value(t, life_discard(&l, tok), Life_Result.Stale)
	testing.expect_value(t, life_complete(&l, tok, true), Life_Result.Stale)
	testing.expect(t, l.stale >= 2)
	testing.expect_value(t, life_discard(&l, Token{owner = 0x3000, gen = l.gen}), Life_Result.Wrong_Owner)

	// Abandonment: submitted = seq - 1 proves the attempt never committed.
	tok2, _ := life_reserve(&l)
	life_staged(&l, tok2)
	life_encoded(&l, tok2, 7)
	testing.expect_value(t, life_reconcile(&l, 6, false, false), Life_Result.Ok)
	testing.expect_value(t, l.phase, Phase.Idle)
	testing.expect_value(t, l.reason, Retire_Reason.Abandoned)
	testing.expect(t, l.dirty)

	// Protocol error: a count that fits neither case faults and keeps the frame occupied.
	tok3, _ := life_reserve(&l)
	life_staged(&l, tok3)
	life_encoded(&l, tok3, 9)
	testing.expect_value(t, life_reconcile(&l, 2, true, false), Life_Result.Protocol)
	testing.expect_value(t, l.phase, Phase.Faulted)
	_, r4 := life_reserve(&l)
	testing.expect_value(t, r4, Life_Result.Busy)
	testing.expect_value(t, life_close(&l, false), Life_Result.Ok)
	testing.expect_value(t, l.phase, Phase.Faulted)
	testing.expect_value(t, life_close(&l, true), Life_Result.Ok)
	testing.expect_value(t, l.phase, Phase.Idle)
	_, r5 := life_reserve(&l)
	testing.expect_value(t, r5, Life_Result.Closed)

	// Delayed failure: committed, not settled, then an error.
	l2: Life
	life_init(&l2, 0x4000)
	k, _ := life_reserve(&l2)
	life_staged(&l2, k)
	life_encoded(&l2, k, 2)
	life_reconcile(&l2, 2, false, false)
	life_reconcile(&l2, 2, false, true)
	testing.expect_value(t, l2.phase, Phase.Faulted)
	testing.expect_value(t, life_reconcile(&l2, 2, true, false), Life_Result.Wrong_Phase)
	testing.expect_value(t, life_complete(&l2, k, true), Life_Result.Wrong_Phase)
	testing.expect(t, life_safe(&l2))
}

// ---------------------------------------------------------------------------
// Failing allocator

Fail_Alloc :: struct {
	inner:   runtime.Allocator,
	calls:   int,
	fail_at: int, // fail the n-th call (1 based); 0 never
	allocs:  int,
	frees:   int,
	failed:  bool,
}

fail_alloc_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> (out: []byte, err: runtime.Allocator_Error) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.fail_at != 0 && f.calls == f.fail_at {
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	out, err = f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
	if err == nil {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed:
			f.allocs += 1
		case .Resize, .Resize_Non_Zeroed:
			if old_memory == nil {
				f.allocs += 1
			} else if size == 0 {
				f.frees += 1
			}
		case .Free:
			if old_memory != nil {
				f.frees += 1
			}
		}
	}
	return
}

fail_allocator :: proc(f: ^Fail_Alloc) -> runtime.Allocator {
	return runtime.Allocator{procedure = fail_alloc_proc, data = f}
}

@(private = "file")
renderer_up :: proc(t: ^testing.T, r: ^gm.Renderer) -> bool {
	err := gm.renderer_init(r)
	if !testing.expectf(t, err == "", "renderer_init: %s", err) {
		delete(err)
		return false
	}
	return true
}

@(test)
painter_init_allocation_sweep :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !renderer_up(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)

	cfg := default_painter_config()
	cfg.scratch_bytes = 1 << 20
	cfg.sprite_bytes = 1 << 20
	succeeded := false
	for n in 1 ..= 64 {
		fa := Fail_Alloc {
			inner   = context.allocator,
			fail_at = n,
		}
		p := new(Painter)
		st := painter_init(p, &r, fail_allocator(&fa), cfg)
		if st == .Ok {
			// Past every allocation of the successful path.
			testing.expect(t, !fa.failed)
			testing.expect_value(t, painter_destroy(p), Status.Ok)
			testing.expectf(t, fa.allocs == fa.frees, "success leak: %d allocs, %d frees", fa.allocs, fa.frees)
			free(p)
			succeeded = true
			break
		}
		testing.expectf(t, fa.failed, "n=%d: status %v without a failed allocation", n, st)
		testing.expectf(t, !p.ready, "n=%d: painter left ready", n)
		testing.expectf(t, fa.allocs == fa.frees, "n=%d: leak after failed init: %d allocs, %d frees", n, fa.allocs, fa.frees)
		free(p)
	}
	testing.expect(t, succeeded, "init never succeeded within 64 allocations")
}

@(test)
painter_double_init_and_destroy :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !renderer_up(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	p := new(Painter)
	defer free(p)
	cfg := default_painter_config()
	cfg.scratch_bytes = 1 << 20
	testing.expect_value(t, painter_init(p, &r, context.allocator, cfg), Status.Ok)
	testing.expect_value(t, painter_init(p, &r, context.allocator, cfg), Status.Bad_Argument)
	testing.expect_value(t, painter_destroy(p), Status.Ok)
	// Destroying a zeroed owner is a no-op.
	testing.expect_value(t, painter_destroy(p), Status.Ok)
	q := new(Painter)
	defer free(q)
	testing.expect_value(t, painter_init(q, nil, context.allocator, cfg), Status.Not_Ready)
}

// ---------------------------------------------------------------------------
// Measurement

@(test)
measurer_widths_and_fit :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !renderer_up(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	p := new(Painter)
	defer free(p)
	cfg := default_painter_config()
	cfg.scratch_bytes = 1 << 20
	if !testing.expect_value(t, painter_init(p, &r, context.allocator, cfg), Status.Ok) {
		return
	}
	defer painter_destroy(p)

	m := painter_measurer(p)
	w1 := m.width(m.user, "日", 12)
	w2 := m.width(m.user, "日月", 12)
	testing.expect(t, w1 > 4, "a Japanese glyph has a real advance")
	testing.expect(t, w2 > w1 && w2 < 3 * w1, "two glyphs advance about twice")
	testing.expect_value(t, m.width(m.user, "", 12), f32(0))

	// Fit lands on composed boundaries: three glyphs (9 bytes), room for two.
	text := "日本語"
	two := m.width(m.user, "日本", 12)
	testing.expect_value(t, m.fit(m.user, text, 12, two + 0.01), 6)
	testing.expect_value(t, m.fit(m.user, text, 12, 0), 0)
	testing.expect_value(t, m.fit(m.user, text, 12, 1000), 9)

	// A base with a combining mark is one cluster: never split, zero when it cannot fit.
	kana := "がx"
	cluster := m.width(m.user, "が", 12)
	testing.expect_value(t, m.fit(m.user, kana, 12, cluster + 0.01), 6)
	testing.expect_value(t, m.fit(m.user, kana, 12, cluster - 2), 0)

	// Hits do not shape again.
	before := p.stats.native_measures
	_ = m.width(m.user, "日本", 12)
	_ = m.fit(m.user, text, 12, 5)
	testing.expect_value(t, p.stats.native_measures, before)
	testing.expect(t, p.stats.measure_hits > 0)
	testing.expect(t, !painter_measure_failed(p))

	// A different size is a different key.
	testing.expect(t, m.width(m.user, "日", 24) > 1.5 * w1)
}

// ---------------------------------------------------------------------------
// Sprite cache

@(test)
sprite_cache_pins_and_evicts :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !renderer_up(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	p := new(Painter)
	defer free(p)
	cfg := default_painter_config()
	cfg.scratch_bytes = 1 << 20
	cfg.sprite_entries = 2
	if !testing.expect_value(t, painter_init(p, &r, context.allocator, cfg), Status.Ok) {
		return
	}
	defer painter_destroy(p)

	white := [4]f32{1, 1, 1, 1}
	a, sa := sprite_get(p, "日", 12, white, {1, 1})
	testing.expect_value(t, sa, Status.Ok)
	a2, sa2 := sprite_get(p, "日", 12, white, {1, 1})
	testing.expect_value(t, sa2, Status.Ok)
	testing.expect(t, a == a2, "a hit returns the same entry")
	testing.expect_value(t, a.pins[0], u32(2))
	// The scale and the color are part of the key.
	b, sb := sprite_get(p, "日", 12, white, {2, 2})
	testing.expect_value(t, sb, Status.Ok)
	testing.expect(t, a != b)
	// Both entries are pinned: a third cannot evict.
	_, sc := sprite_get(p, "月", 12, white, {1, 1})
	testing.expect_value(t, sc, Status.Busy)
	testing.expect_value(t, sprites_len(p), 2)

	sprite_unpin(p, a)
	sprite_unpin(p, a2)
	sprite_unpin(p, b)
	testing.expect_value(t, sprites_pin_count(p), u64(0))
	c, sd := sprite_get(p, "月", 12, white, {1, 1})
	if !testing.expect_value(t, sd, Status.Ok) {
		return
	}
	testing.expect_value(t, sprites_len(p), 2)
	testing.expect(t, p.stats.sprite_evictions >= 1)
	// The entry is borrowed only while pinned: read its metrics before the release.
	// Distinct ink for distinct glyphs is checked against real pixels by render_consumer.
	testing.expect(t, c.advance > 4 && c.ascent > 0)
	sprite_unpin(p, c)
}

// ---------------------------------------------------------------------------
// Fit, configuration bounds, instance limit and the prepare failure sweep

// Whatever the shaping does at a break (ligatures, kerning, combining marks), a returned
// prefix measured on its own never exceeds the width it was asked to fit, and never splits a
// character.
@(test)
measurer_fit_rechecks_prefix_width :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !renderer_up(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	p := new(Painter)
	defer free(p)
	cfg := default_painter_config()
	cfg.scratch_bytes = 1 << 20
	if !testing.expect_value(t, painter_init(p, &r, context.allocator, cfg), Status.Ok) {
		return
	}
	defer painter_destroy(p)

	m := painter_measurer(p)
	texts := [?]string{"office affinity waffle", "AVAVAV To Ty", "日本語のテキストを表示します", "がぎぐげご", "éáb", "ﬁnal ﬂight", "1500 → 1.5K"}
	for text in texts {
		full := m.width(m.user, text, 12)
		for step in 0 ..= 60 {
			max_w := full * f32(step) / 50 // up to 1.2 times the whole line
			n := m.fit(m.user, text, 12, max_w)
			if !testing.expectf(t, n >= 0 && n <= len(text), "%q: fit %d out of range", text, n) {
				continue
			}
			if n > 0 && n < len(text) {
				testing.expectf(t, utf8.rune_start(text[n]), "%q: fit %d splits a rune", text, n)
				w := m.width(m.user, text[:n], 12)
				testing.expectf(t, w <= max_w + FIT_TOLERANCE, "%q: prefix of %d bytes is %v wide, room %v", text, n, w, max_w)
			}
			if step >= 52 {
				testing.expectf(t, n == len(text), "%q: the whole line fits %v >= %v", text, max_w, full)
			}
		}
	}
	testing.expect(t, !painter_measure_failed(p))
}

@(test)
painter_config_bounds :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !renderer_up(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	p := new(Painter)
	defer free(p)
	cfg := default_painter_config()
	cfg.scratch_bytes = 1 << 20

	small := cfg
	small.measure_bytes = size_of(Stop_Pair) - 1 // cannot hold one caret stop
	testing.expect_value(t, painter_init(p, &r, context.allocator, small), Status.Bad_Argument)
	huge := cfg
	huge.max_instances = max(int) // the byte size would overflow
	testing.expect_value(t, painter_init(p, &r, context.allocator, huge), Status.Bad_Argument)
	edge := cfg
	edge.max_instances = MAX_INSTANCES_LIMIT + 1
	testing.expect_value(t, painter_init(p, &r, context.allocator, edge), Status.Bad_Argument)
	testing.expect(t, !p.ready)
}

// Alignment padding is counted against max_instances together with the quad itself.
@(test)
quad_padding_counts_against_instance_limit :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !renderer_up(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	p := new(Painter)
	defer free(p)
	cfg := default_painter_config()
	cfg.scratch_bytes = 1 << 20
	cfg.max_instances = 10
	if !testing.expect_value(t, painter_init(p, &r, context.allocator, cfg), Status.Ok) {
		return
	}
	defer painter_destroy(p)

	clip := gm.Rect{0, 0, 100, 100}
	b := B {
		p    = p,
		f    = &p.frame,
		lw   = 100,
		lh   = 100,
		w    = 100,
		h    = 100,
		clip = clip,
	}
	red := [4]f32{1, 0, 0, 1}
	b_quad(&b, gm.Rect{1, 1, 5, 5}, clip, red)
	testing.expect_value(t, b.err, Status.Ok)
	testing.expect_value(t, len(p.frame.inst), 1)
	// A text span breaks the run: the next quad starts at the next aligned record.
	b_push(&b, &p.frame.spans, Span{kind = .Text, first = 0, count = 1})
	b_quad(&b, gm.Rect{10, 1, 5, 5}, clip, red)
	testing.expect_value(t, b.err, Status.Ok)
	testing.expect_value(t, len(p.frame.inst), QUAD_ALIGN + 1)
	// Seven padding records plus the quad would be 17 records of 10: refused, nothing added.
	b_push(&b, &p.frame.spans, Span{kind = .Text, first = 1, count = 1})
	b_quad(&b, gm.Rect{20, 1, 5, 5}, clip, red)
	testing.expect_value(t, b.err, Status.Limit)
	testing.expect_value(t, len(p.frame.inst), QUAD_ALIGN + 1)
	testing.expect(t, len(p.frame.inst) <= cfg.max_instances)
}

@(private = "file")
small_chart :: proc(c: ^ci.Chart) -> bool {
	if ci.chart_init(c, context.allocator) != .Ok {
		return false
	}
	cfg := ci.default_config()
	cfg.height = 120
	if ci.chart_set_config(c, cfg) != .Ok {
		return false
	}
	if ci.chart_set_bounds(c, {10, 10, 200, 120}, {240, 160}) != .Ok {
		return false
	}
	series := []ci.Series_In{{label = "入力", color = {0.58, 0.7, 0.55, 1}}, {label = "出力", color = {0.08, 0.8, 0.55, 1}}}
	vals := [2]f64{30, 20}
	buckets := []ci.Bucket_In{{label = "日", values = vals[:]}, {label = "月", values = vals[:]}, {label = "火", values = vals[:]}}
	return ci.chart_set_data(c, series, buckets) == .Ok
}

// Every allocation of one prepare (measurement caches, sprites, frame arrays) is failed in
// turn. A refused allocation must surface as a failed stage that retires the generation,
// leaves no pinned sprite and no leak, and the identical call must then succeed.
@(test)
painter_prepare_allocation_sweep :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !renderer_up(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	chart: ci.Chart
	if !testing.expect(t, small_chart(&chart)) {
		return
	}
	defer ci.chart_destroy(&chart)
	_ = ci.chart_dispatch(&chart, ci.Move{pos = {110, 100}}) // hover: the tooltip is part of the scene

	cfg := default_painter_config()
	cfg.scratch_bytes = 1 << 20
	cfg.sprite_bytes = 4 << 20
	target := paths.Target {
		logical = {240, 160},
		pixels  = {240, 160},
	}
	// The gauges allocate their own frame arrays (path commands, scratch points, prepared
	// slots), so the sweep covers a donut and a quota bar too.
	th := ci.theme_dark()
	donuts := []Donut_Item{{x = 8, y = 8, d = ci.donut_make(0.4, th)}}
	quota := ci.quota_make(60, th)
	quota.label = {
		text    = "枠",
		present = true,
	}
	quotas := []Quota_Item{{rect = {120, 10, 100, 0}, q = quota}}
	in_ := Scene_Input {
		chart       = &chart,
		content_rev = 1,
		donuts      = donuts,
		quotas      = quotas,
	}

	// The call count of one clean prepare, measured through the painter's own allocator.
	total := 0
	{
		fa := Fail_Alloc {
			inner = context.allocator,
		}
		p := new(Painter)
		defer free(p)
		if !testing.expect_value(t, painter_init(p, &r, fail_allocator(&fa), cfg), Status.Ok) {
			return
		}
		painter_attach(p, &chart)
		before := p.heap.calls
		tok, st := painter_prepare(p, in_, target)
		testing.expect_value(t, st, Status.Ok)
		total = int(p.heap.calls - before)
		testing.expect_value(t, painter_discard(p, tok), Status.Ok)
		painter_detach(&chart)
		testing.expect_value(t, painter_destroy(p), Status.Ok)
		testing.expectf(t, fa.allocs == fa.frees, "clean prepare leak: %d allocs, %d frees", fa.allocs, fa.frees)
	}
	if !testing.expect(t, total > 0, "a first prepare allocates") {
		return
	}

	stride := max(1, total / 120)
	failures := 0
	for n := 1; n <= total; n += stride {
		fa := Fail_Alloc {
			inner = context.allocator,
		}
		p := new(Painter)
		if !testing.expect_value(t, painter_init(p, &r, fail_allocator(&fa), cfg), Status.Ok) {
			free(p)
			return
		}
		painter_attach(p, &chart)
		p.heap.fail_at = u64(n)
		_, st := painter_prepare(p, in_, target)
		if p.heap.failures == 1 {
			failures += 1
			testing.expectf(t, st != .Ok, "n=%d: a refused allocation was swallowed", n)
			testing.expectf(t, painter_idle(p), "n=%d: the failed stage did not retire the generation", n)
			testing.expectf(t, sprites_pin_count(p) == 0, "n=%d: pinned sprites after a failed stage", n)
			testing.expectf(t, painter_take_dirty(p), "n=%d: no redraw obligation after a failed stage", n)
		}
		// The identical call succeeds once allocation works again.
		p.heap.fail_at = 0
		tok, st2 := painter_prepare(p, in_, target)
		testing.expectf(t, st2 == .Ok, "n=%d: retry failed with %v", n, st2)
		if st2 == .Ok {
			testing.expect_value(t, painter_discard(p, tok), Status.Ok)
		}
		painter_detach(&chart)
		testing.expect_value(t, painter_destroy(p), Status.Ok)
		testing.expectf(t, fa.allocs == fa.frees, "n=%d: leak: %d allocs, %d frees", n, fa.allocs, fa.frees)
		free(p)
	}
	testing.expect(t, failures > 0, "the sweep injected at least one failure")
}

// Rounded fills past MAX_PATHS keep their rectangle and are counted; a required curved
// primitive (a donut ring) that finds the pool full fails the whole frame with Limit.
@(test)
path_pool_exhaustion_is_counted_or_fails :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !renderer_up(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	p := new(Painter)
	defer free(p)
	cfg := default_painter_config()
	cfg.scratch_bytes = 1 << 20
	cfg.sprite_bytes = 4 << 20
	if !testing.expect_value(t, painter_init(p, &r, context.allocator, cfg), Status.Ok) {
		return
	}
	defer painter_destroy(p)
	target := paths.Target {
		logical = {240, 160},
		pixels  = {240, 160},
	}
	extra :: 44
	fills := make([]Fill_Item, MAX_PATHS + extra, context.temp_allocator)
	for i in 0 ..< len(fills) {
		fills[i] = Fill_Item {
			rect   = {f32(i % 20 * 12), f32(i / 20 * 10), 8, 8},
			color  = ci.Hsla{0, 0, 0.5, 1},
			radius = 2,
		}
	}
	tok, st := painter_prepare(p, Scene_Input{content_rev = 1, fills = fills}, target)
	testing.expect_value(t, st, Status.Ok)
	if st == .Ok {
		stats := painter_stats(p)
		testing.expect_value(t, stats.fallback_fills, u64(extra))
		testing.expect_value(t, stats.pool_exhausted, u64(extra))
		testing.expect_value(t, painter_discard(p, tok), Status.Ok)
	}

	donuts := []Donut_Item{{x = 8, y = 8, d = ci.donut_make(0.5, ci.theme_dark())}}
	_, st2 := painter_prepare(p, Scene_Input{content_rev = 2, fills = fills[:MAX_PATHS], donuts = donuts}, target)
	testing.expect_value(t, st2, Status.Limit)
	testing.expect(t, painter_idle(p), "a Limit frame is retired, not left in flight")
}

// One cache owns sprite keys, pins and eviction for every painter.
@(test)
painter_sprites_are_the_shared_cache :: proc(t: ^testing.T) {
	testing.expect(t, typeid_of(type_of(Painter{}.sprites)) == typeid_of(sc.Cache), "the painter keeps its own sprite cache")
}

// Held_Pins records every successful acquisition of a test, one element per occurrence,
// so each is released exactly once on every exit.
@(private = "file")
Held_Pins :: struct {
	p:       ^Painter, // borrowed: held_release runs before painter_destroy
	entries: [4]^sc.Entry, // borrowed from p.sprites while pinned
	count:   int,
}

@(private = "file")
held_get :: proc(h: ^Held_Pins, text: string) -> (^sc.Entry, Status) {
	e, st := sprite_get(h.p, text, 12, {1, 1, 1, 1}, {1, 1})
	if st == .Ok && e != nil {
		h.entries[h.count] = e
		h.count += 1
	}
	return e, st
}

@(private = "file")
held_drop :: proc(h: ^Held_Pins, e: ^sc.Entry) {
	for i in 0 ..< h.count {
		if h.entries[i] == e {
			sprite_unpin(h.p, e)
			h.count -= 1
			h.entries[i] = h.entries[h.count]
			return
		}
	}
}

@(private = "file")
held_release :: proc(h: ^Held_Pins) {
	for h.count > 0 {
		held_drop(h, h.entries[h.count - 1])
	}
}

// Acquires the two colliding keys in order. refuse_second makes the backend refuse the
// second after the first is pinned; the pins stay in h either way.
@(private = "file")
held_pair :: proc(h: ^Held_Pins, refuse_second: bool) -> (a, b: ^sc.Entry, st: Status) {
	a, st = held_get(h, "日")
	if st != .Ok || a == nil {
		return
	}
	if refuse_second {
		h.p.native.painter = nil // the backend refuses before any upload
	}
	b, st = held_get(h, "月")
	h.p.native.painter = &h.p.tp
	return
}

// Equal hashes, a refused backend and pinned pressure: the whole key decides, and a refused
// acquisition leaves residents, bytes, pins and eviction counts as they were.
@(test)
sprite_collisions_and_refusals_leave_residents :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !renderer_up(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	p, aerr := new(Painter)
	if !testing.expect(t, aerr == nil) {
		return
	}
	defer free(p)
	cfg := default_painter_config()
	cfg.scratch_bytes = 1 << 20
	cfg.sprite_entries = 2
	if !testing.expect_value(t, painter_init(p, &r, context.allocator, cfg), Status.Ok) {
		return
	}
	defer painter_destroy(p)
	p.sprites.hooks = {force_hash = true, hash = 7}

	pins := Held_Pins{p = p}
	defer held_release(&pins)

	// A second miss that fails leaves the first pin, which is released before any retry.
	first, none, refused := held_pair(&pins, true)
	testing.expect(t, first != nil && none == nil)
	testing.expect_value(t, refused, Status.Text_Failed)
	testing.expect_value(t, sprites_pin_count(p), u64(1))
	held_release(&pins)
	if !testing.expect_value(t, sprites_pin_count(p), u64(0)) {
		return
	}

	a, b, st_pair := held_pair(&pins, false)
	if !testing.expect_value(t, st_pair, Status.Ok) || !testing.expect(t, a != nil && b != nil) {
		return
	}
	testing.expect(t, a != b, "colliding hashes are told apart by the key")
	again, st_again := held_get(&pins, "日")
	if !testing.expect_value(t, st_again, Status.Ok) || !testing.expect(t, again == a) {
		return
	}
	testing.expect_value(t, sprites_pin_count(p), u64(3))
	bytes := sprites_bytes(p)

	_, st := held_get(&pins, "火")
	testing.expect_value(t, st, Status.Busy)
	held_drop(&pins, b)
	p.native.painter = nil // the backend refuses before any upload
	_, st = held_get(&pins, "火")
	p.native.painter = &p.tp
	testing.expect_value(t, st, Status.Text_Failed)
	_, st = sprite_get(p, "", -1, {1, 1, 1, 1}, {1, 1}) // an invalid key pins nothing
	testing.expect_value(t, st, Status.Text_Failed)
	testing.expect_value(t, sprites_len(p), 2)
	testing.expect_value(t, sprites_bytes(p), bytes)
	testing.expect_value(t, p.stats.sprite_evictions, u64(0))
	testing.expect_value(t, sprites_pin_count(p), u64(2))

	// Every occurrence is released once; a further release is refused by the cache.
	held_drop(&pins, a)
	held_drop(&pins, again)
	sprite_unpin(p, a)
	testing.expect_value(t, sprites_pin_count(p), u64(0))
}
