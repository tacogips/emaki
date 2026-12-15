#+build darwin
package chart_view

// Windowless tests of the painter internals: the lifetime state machine (differential
// against an independent transcription of Lifetime.lean over every short schedule),
// allocation-failure sweeps of painter_init, the CoreText measurer, and the sprite cache
// pin and eviction rules. Real offscreen pixels are tested by tests/render_consumer.
// A missing Metal device fails these tests.

import "base:runtime"
import "core:testing"
import gm "../../vendor/gekko/metal"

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
	testing.expect_value(t, a.pins, u32(2))
	// The scale and the color are part of the key.
	b, sb := sprite_get(p, "日", 12, white, {2, 2})
	testing.expect_value(t, sb, Status.Ok)
	testing.expect(t, a != b)
	// Both entries are pinned: a third cannot evict.
	_, sc := sprite_get(p, "月", 12, white, {1, 1})
	testing.expect_value(t, sc, Status.Busy)
	testing.expect_value(t, sprites_len(p), 2)

	sprite_unpin(a)
	sprite_unpin(a2)
	sprite_unpin(b)
	testing.expect_value(t, sprites_pin_count(p), u64(0))
	c, sd := sprite_get(p, "月", 12, white, {1, 1})
	testing.expect_value(t, sd, Status.Ok)
	testing.expect_value(t, sprites_len(p), 2)
	testing.expect(t, p.stats.sprite_evictions >= 1)
	sprite_unpin(c)

	// Distinct ink for distinct glyphs is checked against real pixels by render_consumer.
	testing.expect(t, c.advance > 4 && c.ascent > 0)
}
