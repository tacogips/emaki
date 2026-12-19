#+build darwin
#+test
package space_paint

import "core:math"
import "core:mem"
import "core:testing"
import dec "decisions"
import space "../space"
import se "../space_editor"
import re "../rich_editor"
import gpu "../../vendor/gekko/gpu"
import proj "../../vendor/gekko/projected"
import typography "../typography"

test_pool_make :: proc(user: rawptr, bank: int, cell: int, pixels: [2]int) -> (Lease, bool) {
	return {}, false
}

test_pool_release :: proc(user: rawptr, lease: Lease) {}

near_f64 :: proc(a: f64, b: f64, tol: f64) -> bool {
	return abs(a - b) <= tol
}

rng_next :: proc(r: ^u64) -> u64 {
	r^ = r^ * 6364136223846793005 + 1442695040888963407
	return r^ >> 33
}

fake_composer :: proc(c: ^Composer, st: ^Storage) {
	c^ = {}
	st^ = {}
	st.dec = dec.fresh(4)
	c.self = c
	c.thread = thread_id()
	c.lifetime = 42
	c.st = st
}

@(test)
test_lean_vectors :: proc(t: ^testing.T) {
	a_state := dec.fresh(4)
	_ = dec.apply(&a_state, dec.Event{op = 0, idx = 0, dim = 1, obs = 1})
	a := a_state.slots[0]
	_ = dec.apply(&a_state, dec.Event{op = 1, idx = 0, token = 1, obs = 1})
	b := a_state.slots[0]
	_ = dec.apply(&a_state, dec.Event{op = 3, idx = 0, token = 1, obs = 1})
	c := a_state.slots[0]
	u1, ok1 := dec.reserve(dec.Usage{count = 31, bytes = 67108864}, 4096, 4096)
	u2, ok2 := dec.reserve(dec.Usage{count = 31, bytes = 67108865}, 4096, 4096)
	_, ok3 := dec.reserve(dec.Usage{count = 32}, 1, 1)
	stale_pin := dec.pin_of(a_state.slots[0])
	_ = dec.apply(&a_state, dec.Event{op = 4, idx = 0, token = 0, obs = 1})
	pin_stale := dec.pin_of(a_state.slots[0])
	_ = dec.apply(&a_state, dec.Event{op = 4, idx = 0, token = 1, obs = 0})
	pin_pending := dec.pin_of(a_state.slots[0])
	_ = dec.apply(&a_state, dec.Event{op = 4, idx = 0, token = 1, obs = 2})
	pin_terminal := dec.pin_of(a_state.slots[0])
	got := [13]u64 {
		dec.raster_bytes(0, 1), dec.raster_bytes(4096, 4096), dec.raster_bytes(4097, 1),
		dec.raster_bytes(17, 19),
		1 if ok1 else 0, 1 if ok2 else 0, 1 if ok3 else 0,
		u64(a.phase), u64(b.phase), u64(c.phase),
		pin_stale.serial, pin_pending.serial, pin_terminal.serial,
	}
	_ = stale_pin
	_ = u1
	_ = u2
	want := [13]u64{0, 67108864, 0, 1292, 1, 0, 0, 1, 2, 4, 1, 1, 0}
	testing.expect_value(t, got, want)
}

@(test)
test_book_boundaries :: proc(t: ^testing.T) {
	full, ok := dec.book([][2]int{{4096, 4096}, {4096, 4096}})
	testing.expect(t, ok && full.count == 2 && full.bytes == 134217728)
	_, over := dec.book([][2]int{{4096, 4096}, {4096, 4096}, {1, 1}})
	testing.expect(t, !over)
	_, count_over := dec.book([][2]int{{1, 1}, {1, 1}})
	testing.expect(t, count_over)
}

@(test)
test_pending_abort_preserves_pin :: proc(t: ^testing.T) {
	s := dec.fresh(4)
	_ = dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 2, obs = 1})
	_ = dec.apply(&s, dec.Event{op = 1, idx = 0, token = 1, obs = 0})
	testing.expect_value(t, s.slots[0].phase, 3)
	_ = dec.apply(&s, dec.Event{op = 2, idx = 0, token = 1, obs = 0})
	testing.expect_value(t, s.slots[0].phase, 3)
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 2})
	_ = dec.apply(&s, dec.Event{op = 2, idx = 0, token = 1, obs = 1})
	testing.expect_value(t, s.slots[0].phase, 0)
	testing.expect_value(t, s.pins[0], dec.FREE_PIN)
}

@(test)
test_premultiply_flush :: proc(t: ^testing.T) {
	out, ok := premultiply_rgba({1e-20, 0, 0, 1e-20})
	testing.expect(t, ok)
	testing.expect_value(t, transmute(u32)out[0], u32(0))
	testing.expect_value(t, transmute(u32)out[3], transmute(u32)f32(1e-20))
	out2, ok2 := premultiply_rgba({1e-25, 0, 0, 1e-25})
	testing.expect(t, ok2)
	testing.expect_value(t, transmute(u32)out2[0], u32(0))
	testing.expect_value(t, transmute(u32)out2[3], transmute(u32)f32(1e-25))
	out3, ok3 := premultiply_rgba({1, 0, 0, 1e-40})
	testing.expect(t, ok3)
	for v in out3 {
		testing.expect_value(t, transmute(u32)v, u32(0))
	}
	_, bad := premultiply_rgba({2, 0, 0, 1})
	testing.expect(t, !bad)
	_, bad2 := premultiply_rgba({math.inf_f64(1), 0, 0, 1})
	testing.expect(t, !bad2)
}

@(test)
test_divide_and_triangles :: proc(t: ^testing.T) {
	at256 := [4][4]f64{{0, 0, 0, 256}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, ok := divide_prim(at256)
	testing.expect(t, ok)
	at257 := [4][4]f64{{0, 0, 0, 257}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, ok257 := divide_prim(at257)
	testing.expect(t, !ok257)
	sub := [4][4]f64{{1e-40, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, ok_sub := divide_prim(sub)
	testing.expect(t, !ok_sub)
	a := [4]f32{0, 0, 0, 1}
	b := [4]f32{1, 0, 0, 1}
	c := [4]f32{2, 0, 0, 1}
	testing.expect(t, !triangle_ok(a, b, c))
	d := [4]f32{0, 1, 0, 1}
	testing.expect(t, triangle_ok(a, d, b))
	testing.expect(t, triangle_ok(a, b, d))
}

@(test)
test_sliver_skip :: proc(t: ^testing.T) {
	hi := [2][4]f64{{1, 0, 0, 1}, {1 + 1e-9, 0, 0, 1}}
	div, ok := divide_endpoint(hi)
	testing.expect(t, ok)
	testing.expect(t, segment_sliver_skip(div[0], div[1]))
	far := [2][4]f64{{1, 0, 0, 1}, {1.001, 0, 0, 1}}
	div2, ok2 := divide_endpoint(far)
	testing.expect(t, ok2)
	testing.expect(t, !segment_sliver_skip(div2[0], div2[1]))
}

@(test)
test_desired_axis :: proc(t: ^testing.T) {
	px, st := desired_axis(140, 1, 1, 1)
	testing.expect_value(t, px, 140)
	testing.expect_value(t, st, Status.Ok)
	_, capst := desired_axis(5000, 1, 1, 1)
	testing.expect_value(t, capst, Status.Capacity)
	_, ratio_st := desired_axis(1, 100, 1, 1)
	testing.expect_value(t, ratio_st, Status.Capacity)
	_, nan_st := desired_axis(math.nan_f64(), 1, 1, 1)
	testing.expect_value(t, nan_st, Status.Invalid)
}

@(test)
test_zero_shell :: proc(t: ^testing.T) {
	c: Composer
	testing.expect_value(t, drain(&c), ok_result())
	_, res := stats(&c)
	testing.expect_value(t, res.status, Status.Closed)
	_, ares := acquire(&c, 0, {320, 240})
	testing.expect_value(t, ares.status, Status.Closed)
	ires := init(&c, context.allocator, nil, nil, Pool{make = test_pool_make, release = test_pool_release})
	testing.expect_value(t, ires.status, Status.Device)
	testing.expect_value(t, drain(&c), ok_result())
}

@(test)
test_decision_lifecycle :: proc(t: ^testing.T) {
	s := dec.fresh(4)
	testing.expect(t, s.live && s.legal && s.started)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	testing.expect(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 0, obs = 1}) == .Stale)
	testing.expect(t, dec.apply(&s, dec.Event{op = 0, idx = 2, dim = 1, obs = 1}) == .Stale)
	testing.expect(t, dec.apply(&s, dec.Event{op = 0, idx = -1, dim = 1, obs = 1}) == .Stale)
	testing.expect(t, s.slots == [2]dec.Slot{})
	testing.expect(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 7, obs = 0}) == .Unavailable)
	testing.expect(t, s.slots[0] == dec.Slot{})
	testing.expect(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 7, obs = 1}) == .Ok)
	testing.expect(t, s.slots[0] == dec.Slot{phase = 1, gen = 1, extent = 7})
	testing.expect(t, s.pins[0] == dec.Pin{serial = 1, dim = 7})
	testing.expect(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 7, obs = 1}) == .Busy)
	testing.expect(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 0, obs = 1}) == .Stale)
	testing.expect(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 2, obs = 1}) == .Stale)
	testing.expect(t, dec.apply(&s, dec.Event{op = 3, idx = 0, token = 1, obs = 1}) == .Busy)
	testing.expect(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 1, obs = 1}) == .Busy)
	testing.expect(t, s.slots[0].phase == 1 && s.pins[0].serial == 1)
	testing.expect(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 1, obs = 0}) == .Discard)
	testing.expect(t, s.slots[0] == dec.Slot{phase = 3, gen = 1, extent = 7})
	testing.expect(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 1, obs = 1}) == .Busy)
	testing.expect(t, dec.apply(&s, dec.Event{op = 3, idx = 0, token = 1, obs = 1}) == .Busy)
	testing.expect(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 1, obs = 0}) == .Pending)
	testing.expect(t, s.slots[0].phase == 3 && s.pins[0] == dec.Pin{serial = 1, dim = 7})
	testing.expect(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 1, obs = 1}) == .Ok)
	testing.expect(t, s.slots[0] == dec.Slot{phase = 0, gen = 1, extent = 7})
	testing.expect(t, s.pins[0] == dec.FREE_PIN)
	// Slot 1 full path ending in terminal GPU failure.
	testing.expect(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 3, obs = 1}) == .Ok)
	testing.expect(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 1, obs = 1}) == .Ok)
	testing.expect(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 1}) == .Ok)
	testing.expect(t, s.slots[1] == dec.Slot{phase = 0, gen = 1, extent = 3})
	testing.expect(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 4, obs = 1}) == .Ok)
	testing.expect(t, s.slots[1] == dec.Slot{phase = 1, gen = 2, extent = 4})
	testing.expect(t, s.pins[1] == dec.Pin{serial = 2, dim = 4})
	// The retired generation-1 ticket stays stale after reuse.
	testing.expect(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 1, obs = 1}) == .Stale)
	testing.expect(t, s.slots[1].phase == 1 && s.pins[1].serial == 2)
	testing.expect(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 2, obs = 1}) == .Ok)
	testing.expect(t, dec.apply(&s, dec.Event{op = 3, idx = 1, token = 2, obs = 0}) == .Pending)
	testing.expect(t, s.slots[1].phase == 2 && s.pins[1].serial == 2)
	testing.expect(t, dec.apply(&s, dec.Event{op = 3, idx = 1, token = 2, obs = 1}) == .Ok)
	testing.expect(t, s.slots[1].phase == 4)
	testing.expect(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 2, obs = 1}) == .Busy)
	testing.expect(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 2, obs = 1}) == .Busy)
	testing.expect(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 2, obs = 0}) == .Pending)
	testing.expect(t, s.slots[1].phase == 4 && s.pins[1].serial == 2)
	testing.expect(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 2, obs = 2}) == .Gpu_Error)
	testing.expect(t, s.slots[1] == dec.Slot{phase = 0, gen = 2, extent = 4})
	testing.expect(t, s.pins[1] == dec.FREE_PIN)
	testing.expect(t, s.legal)
	// Drain closes only from both-idle; afterwards everything is Closed.
	testing.expect(t, dec.apply(&s, dec.Event{op = 5, idx = 1}) == .Ok)
	testing.expect(t, !s.live && s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	testing.expect(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 1, obs = 1}) == .Closed)
	testing.expect(t, dec.apply(&s, dec.Event{op = 5, idx = 0}) == .Closed)
}

@(test)
test_decision_exhausted :: proc(t: ^testing.T) {
	s := dec.fresh(1)
	testing.expect(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 1, obs = 1}) == .Ok)
	testing.expect(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 1, obs = 1}) == .Ok)
	testing.expect(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 1, obs = 1}) == .Exhausted)
	testing.expect(t, s.slots[0] == dec.Slot{phase = 0, gen = 1, extent = 1})
	testing.expect(t, s.pins[0] == dec.FREE_PIN)
	z := dec.fresh(0)
	testing.expect(t, dec.apply(&z, dec.Event{op = 0, idx = 0, dim = 1, obs = 1}) == .Exhausted)
	testing.expect(t, z.slots[0] == dec.Slot{})
	// Drain refuses while any slot is live and leaves it untouched.
	d := dec.fresh(4)
	_ = dec.apply(&d, dec.Event{op = 0, idx = 0, dim = 2, obs = 1})
	testing.expect(t, dec.apply(&d, dec.Event{op = 5, idx = 0}) == .Busy)
	testing.expect(t, d.live && d.slots[0] == dec.Slot{phase = 1, gen = 1, extent = 2})
	testing.expect(t, d.pins[0] == dec.Pin{serial = 1, dim = 2})
}

Trace_Step :: struct {
	ev:        dec.Event,
	code:      dec.Code,
	ph0, ph1:  int,
	pin0, pin1: u64,
}

// Hand-derived two-slot trace: expected code, phases and pin serials
// after each step, independent of the reducer under test.
@(test)
test_decision_replay_trace :: proc(t: ^testing.T) {
	steps := [9]Trace_Step {
		{dec.Event{op = 0, idx = 0, dim = 1, obs = 1}, .Ok, 1, 0, 1, 0},
		{dec.Event{op = 0, idx = 1, dim = 2, obs = 1}, .Ok, 1, 1, 1, 1},
		{dec.Event{op = 1, idx = 0, token = 1, obs = 1}, .Ok, 2, 1, 1, 1},
		{dec.Event{op = 3, idx = 0, token = 1, obs = 1}, .Ok, 4, 1, 1, 1},
		{dec.Event{op = 1, idx = 1, token = 1, obs = 0}, .Discard, 4, 3, 1, 1},
		{dec.Event{op = 4, idx = 0, token = 1, obs = 1}, .Ok, 0, 3, 0, 1},
		{dec.Event{op = 2, idx = 1, token = 1, obs = 0}, .Pending, 0, 3, 0, 1},
		{dec.Event{op = 2, idx = 1, token = 1, obs = 1}, .Ok, 0, 0, 0, 0},
		{dec.Event{op = 5, idx = 1}, .Ok, 0, 0, 0, 0},
	}
	s := dec.fresh(4)
	for stp in steps {
		got := dec.apply(&s, stp.ev)
		testing.expect_value(t, got, stp.code)
		testing.expect_value(t, s.slots[0].phase, stp.ph0)
		testing.expect_value(t, s.slots[1].phase, stp.ph1)
		testing.expect_value(t, s.pins[0].serial, stp.pin0)
		testing.expect_value(t, s.pins[1].serial, stp.pin1)
		testing.expect(t, s.legal)
	}
	testing.expect(t, !s.live)
}

// Deterministic pseudo-random walk over the full event domain. Only
// invariants are asserted: legality, pin/phase correspondence,
// generation monotonicity and ceiling bounds, and that refusal codes
// never mutate slots. Closed states restart fresh episodes.
@(test)
test_decision_random_walk :: proc(t: ^testing.T) {
	rng: u64 = 0x9E3779B97F4A7C15
	s := dec.fresh(4)
	prev_gen: [2]u64
	episodes := 0
	for _ in 0 ..< 20000 {
		if !s.live {
			s = dec.fresh(4)
			prev_gen = {}
			episodes += 1
		}
		idx := int(rng_next(&rng) % 2)
		op := int(rng_next(&rng) % 6)
		token: u64
		switch rng_next(&rng) % 4 {
		case 0:
			token = 0
		case 1:
			token = s.slots[idx].gen
		case 2:
			token = s.pins[idx].serial
		case:
			token = rng_next(&rng) % 5
		}
		ev := dec.Event{op = op, idx = idx, token = token, dim = rng_next(&rng) % 3, obs = int(rng_next(&rng) % 3)}
		before := s.slots
		code := dec.apply(&s, ev)
		testing.expect(t, s.legal)
		testing.expect(t, s.status == code)
		closing := ev.op == 5 && code == .Ok
		for i in 0 ..< 2 {
			ph := s.slots[i].phase
			testing.expect(t, ph >= 0 && ph <= 4)
			testing.expect(t, s.slots[i].gen <= 4)
			if ph == 0 {
				testing.expect(t, s.pins[i] == dec.FREE_PIN)
			} else {
				testing.expect(t, s.pins[i].serial == s.slots[i].gen)
				testing.expect(t, s.pins[i].dim == s.slots[i].extent)
				testing.expect(t, s.pins[i].serial > 0)
			}
			if !closing {
				testing.expect(t, s.slots[i].gen >= prev_gen[i])
			}
		}
		if code == .Busy || code == .Stale || code == .Pending || code == .Unavailable || code == .Closed || code == .Exhausted {
			testing.expect(t, s.slots == before)
		}
		prev_gen = [2]u64{s.slots[0].gen, s.slots[1].gen}
	}
	testing.expect(t, episodes >= 5)
}

@(test)
test_reserve_book_edges :: proc(t: ^testing.T) {
	testing.expect_value(t, dec.raster_bytes(1, 1), u64(4))
	testing.expect_value(t, dec.raster_bytes(4096, 1), u64(16384))
	testing.expect_value(t, dec.raster_bytes(0, 5), u64(0))
	testing.expect_value(t, dec.raster_bytes(5, 0), u64(0))
	testing.expect_value(t, dec.raster_bytes(-1, 5), u64(0))
	testing.expect_value(t, dec.raster_bytes(1, 4097), u64(0))
	u, ok := dec.reserve(dec.Usage{}, 1, 1)
	testing.expect(t, ok && u.count == 1 && u.bytes == 4)
	full, fok := dec.reserve(dec.Usage{count = 31, bytes = dec.BANK_MAX_BYTES - 4}, 1, 1)
	testing.expect(t, fok && full.count == 32 && full.bytes == dec.BANK_MAX_BYTES)
	usage_in := dec.Usage{count = 31, bytes = dec.BANK_MAX_BYTES - 3}
	back, bok := dec.reserve(usage_in, 1, 1)
	testing.expect(t, !bok && back == usage_in)
	_, cok := dec.reserve(dec.Usage{count = 32}, 1, 1)
	testing.expect(t, !cok)
	_, nk := dec.reserve(dec.Usage{count = -1}, 1, 1)
	testing.expect(t, !nk)
	_, bk := dec.reserve(dec.Usage{bytes = dec.BANK_MAX_BYTES + 1}, 1, 1)
	testing.expect(t, !bk)
	_, zk := dec.reserve(dec.Usage{}, 0, 1)
	testing.expect(t, !zk)
	empty_u, eok := dec.book(nil)
	testing.expect(t, eok && empty_u == dec.Usage{})
	small := make([][2]int, 32, context.allocator)
	defer delete(small)
	for i in 0 ..< 32 {
		small[i] = {1, 1}
	}
	bu, bok2 := dec.book(small)
	testing.expect(t, bok2 && bu.count == 32 && bu.bytes == 128)
	big := make([][2]int, 33, context.allocator)
	defer delete(big)
	for i in 0 ..< 33 {
		big[i] = {1, 1}
	}
	_, bok3 := dec.book(big)
	testing.expect(t, !bok3)
	_, mok := dec.book([][2]int{{4096, 4096}, {0, 1}, {1, 1}})
	testing.expect(t, !mok)
	testing.expect(t, dec.fits(dec.Usage{count = 32, bytes = dec.BANK_MAX_BYTES}))
	testing.expect(t, !dec.fits(dec.Usage{count = 33}))
	testing.expect(t, !dec.fits(dec.Usage{bytes = dec.BANK_MAX_BYTES + 1}))
	testing.expect(t, !dec.fits(dec.Usage{count = -1}))
	testing.expect(t, dec.fits(dec.Usage{count = 31, bytes = 67108865}))
	testing.expect(t, dec.fits(dec.Usage{}))
}

@(test)
test_desired_axis_edges :: proc(t: ^testing.T) {
	px, st := desired_axis(100.2, 1, 1, 1)
	testing.expect(t, px == 101 && st == .Ok)
	px2, st2 := desired_axis(0.1, 1, 1, 1)
	testing.expect(t, px2 == 1 && st2 == .Ok)
	px3, st3 := desired_axis(4096, 1, 1, 1)
	testing.expect(t, px3 == 4096 && st3 == .Ok)
	_, st4 := desired_axis(4097, 1, 1, 1)
	testing.expect_value(t, st4, Status.Capacity)
	px5, st5 := desired_axis(10, 64, 1, 1)
	testing.expect(t, px5 == 640 && st5 == .Ok)
	_, st6 := desired_axis(10, 64, 1, 2)
	testing.expect_value(t, st6, Status.Capacity)
	// Ceil bumps a subpixel logical size to one pixel, blowing the
	// 64 pixel-per-logical ratio: Capacity, not a silent pass.
	_, st7 := desired_axis(0.01, 1, 1, 1)
	testing.expect_value(t, st7, Status.Capacity)
	_, st8 := desired_axis(140, 2, 0.5, 2)
	testing.expect_value(t, st8, Status.Ok)
	px9, st9 := desired_axis(140, 2, 0.5, 2)
	testing.expect_value(t, px9, 280)
	testing.expect_value(t, st9, Status.Ok)
	_, bad1 := desired_axis(0, 1, 1, 1)
	testing.expect_value(t, bad1, Status.Invalid)
	_, bad2 := desired_axis(1, -1, 1, 1)
	testing.expect_value(t, bad2, Status.Invalid)
	_, bad3 := desired_axis(1, 1, 0, 1)
	testing.expect_value(t, bad3, Status.Invalid)
	_, bad4 := desired_axis(1, 1, 1, math.inf_f64(1))
	testing.expect_value(t, bad4, Status.Invalid)
	_, bad5 := desired_axis(1, 1, math.nan_f64(), 1)
	testing.expect_value(t, bad5, Status.Invalid)
	// Finite inputs whose product overflows are Invalid, not Capacity.
	_, bad6 := desired_axis(1e308, 10, 1, 1)
	testing.expect_value(t, bad6, Status.Invalid)
}

@(test)
test_premultiply_edges :: proc(t: ^testing.T) {
	// Exact binary fractions: expectations are exact f32 bit patterns.
	out, ok := premultiply_rgba({0.5, 0.25, 1, 0.5})
	testing.expect(t, ok)
	testing.expect_value(t, transmute(u32)out[0], transmute(u32)f32(0.25))
	testing.expect_value(t, transmute(u32)out[1], transmute(u32)f32(0.125))
	testing.expect_value(t, transmute(u32)out[2], transmute(u32)f32(0.5))
	testing.expect_value(t, transmute(u32)out[3], transmute(u32)f32(0.5))
	one, ok1 := premultiply_rgba({1, 1, 1, 1})
	testing.expect(t, ok1)
	for v in one {
		testing.expect_value(t, transmute(u32)v, transmute(u32)f32(1))
	}
	zero_a, ok2 := premultiply_rgba({1, 1, 1, 0})
	testing.expect(t, ok2)
	for v in zero_a {
		testing.expect_value(t, transmute(u32)v, u32(0))
	}
	approx, ok3 := premultiply_rgba({0.8, 0.4, 0.2, 0.5})
	testing.expect(t, ok3)
	testing.expect(t, near_f64(f64(approx[0]), 0.4, 1e-7))
	testing.expect(t, near_f64(f64(approx[1]), 0.2, 1e-7))
	testing.expect(t, near_f64(f64(approx[2]), 0.1, 1e-7))
	testing.expect(t, near_f64(f64(approx[3]), 0.5, 1e-7))
	_, bad1 := premultiply_rgba({-1e-30, 0, 0, 1})
	testing.expect(t, !bad1)
	_, bad2 := premultiply_rgba({0, 0, 0, 1.5})
	testing.expect(t, !bad2)
	_, bad3 := premultiply_rgba({0, math.nan_f64(), 0, 1})
	testing.expect(t, !bad3)
	_, bad4 := premultiply_rgba({0, 0, math.inf_f64(-1), 1})
	testing.expect(t, !bad4)
	// f64 subnormal alpha squares to zero in f64 and flushes in f32.
	tiny_a := 1.0
	for _ in 0 ..< 1074 {
		tiny_a *= 0.5
	}
	tiny, ok4 := premultiply_rgba({tiny_a, 0, 0, tiny_a})
	testing.expect(t, ok4)
	for v in tiny {
		testing.expect_value(t, transmute(u32)v, u32(0))
	}
	testing.expect(t, is_subnormal32(f32(1e-40)))
	testing.expect(t, !is_subnormal32(f32(1e-30)))
	testing.expect(t, !is_subnormal32(0))
	testing.expect_value(t, transmute(u32)flush_f32(f32(1e-40)), u32(0))
	testing.expect_value(t, transmute(u32)flush_f32(f32(-0.0)), u32(0))
	testing.expect(t, flush_f32(1.5) == 1.5)
	testing.expect(t, finite32(1) && !finite32(f32(math.inf_f64(1))) && !finite32(f32(math.nan_f64())))
}

@(test)
test_divide_edges :: proc(t: ^testing.T) {
	// Common-max semantics: w=100 vertex keeps x=1, w=1 vertex x=0.01.
	// Independent division would wrongly give x=1 for both.
	cm := [4][4]f64{{100, 0, 0, 100}, {1, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	out, ok := divide_prim(cm)
	testing.expect(t, ok)
	testing.expect(t, near_f64(f64(out[0][0]), 1, 1e-9))
	testing.expect(t, near_f64(f64(out[1][0]), 0.01, 1e-9))
	testing.expect(t, near_f64(f64(out[1][3]), 0.01, 1e-9))
	// Ratio exactly 1/256 passes; just past it fails.
	at := [4][4]f64{{0, 0, 0, 512}, {0, 0, 0, 2}, {0, 0, 0, 2}, {0, 0, 0, 2}}
	_, ok_at := divide_prim(at)
	testing.expect(t, ok_at)
	over := [4][4]f64{{0, 0, 0, 513}, {0, 0, 0, 2}, {0, 0, 0, 2}, {0, 0, 0, 2}}
	_, ok_over := divide_prim(over)
	testing.expect(t, !ok_over)
	uniform := [4][4]f64{{0, 0, 0, 256}, {0, 0, 0, 256}, {0, 0, 0, 256}, {0, 0, 0, 256}}
	_, ok_uni := divide_prim(uniform)
	testing.expect(t, ok_uni)
	// Component bound is inclusive at 65536 on every axis.
	max_ok := [4][4]f64{{65536, -65536, 65536, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, ok_max := divide_prim(max_ok)
	testing.expect(t, ok_max)
	x_over := [4][4]f64{{65537, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, ok_x := divide_prim(x_over)
	testing.expect(t, !ok_x)
	z_over := [4][4]f64{{0, 0, -65537, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, ok_z := divide_prim(z_over)
	testing.expect(t, !ok_z)
	neg_w := [4][4]f64{{0, 0, 0, -1}, {0, 0, 0, -1}, {0, 0, 0, -1}, {0, 0, 0, -1}}
	_, ok_neg := divide_prim(neg_w)
	testing.expect(t, !ok_neg)
	zero_w := [4][4]f64{{0, 0, 0, 0}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, ok_zw := divide_prim(zero_w)
	testing.expect(t, !ok_zw)
	nan_v := [4][4]f64{{0, 0, 0, 1}, {math.nan_f64(), 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, ok_nan := divide_prim(nan_v)
	testing.expect(t, !ok_nan)
	inf_v := [4][4]f64{{0, 0, 0, 1}, {0, 0, 0, 1}, {0, math.inf_f64(1), 0, 1}, {0, 0, 0, 1}}
	_, ok_inf := divide_prim(inf_v)
	testing.expect(t, !ok_inf)
	// Normalized 1e-40 is an f32 subnormal: reject.
	sub_n := [4][4]f64{{1, 0, 0, 1e40}, {1, 0, 0, 1e40}, {1, 0, 0, 1e40}, {1, 0, 0, 1e40}}
	_, ok_sub := divide_prim(sub_n)
	testing.expect(t, !ok_sub)
	// Nonzero f64 value underflowing f32 to zero: reject.
	und_v := 1.0
	for _ in 0 ..< 1060 {
		und_v *= 0.5
	}
	und := [4][4]f64{{und_v, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, ok_und := divide_prim(und)
	testing.expect(t, !ok_und)
	// Endpoint common-max and ratio failure through divide_endpoint.
	ep := [2][4]f64{{0, 0, 0, 4}, {2, 0, 0, 2}}
	div_ep, ok_ep := divide_endpoint(ep)
	testing.expect(t, ok_ep)
	testing.expect(t, near_f64(f64(div_ep[1][0]), 0.5, 1e-9))
	testing.expect(t, near_f64(f64(div_ep[1][3]), 0.5, 1e-9))
	ep_bad := [2][4]f64{{0, 0, 0, 1}, {0, 0, 0, 513}}
	_, ok_epb := divide_endpoint(ep_bad)
	testing.expect(t, !ok_epb)
	_, ok_d1 := divide_ok_f32(65536)
	testing.expect(t, ok_d1)
	_, ok_d2 := divide_ok_f32(1e-40)
	testing.expect(t, !ok_d2)
	_, ok_d3 := divide_ok_f32(math.inf_f64(1))
	testing.expect(t, !ok_d3)
}

@(test)
test_hom_clip_lerp :: proc(t: ^testing.T) {
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	tl, ok_tl := hom_clip(ocam, vp, {20, 10}, 1)
	testing.expect(t, ok_tl && tl == [4]f64{-1, 1, 0, 1})
	br, ok_br := hom_clip(ocam, vp, {340, 250}, 500)
	testing.expect(t, ok_br && br == [4]f64{1, -1, 1, 1})
	ct, ok_ct := hom_clip(ocam, vp, {180, 130}, 250.5)
	testing.expect(t, ok_ct && ct == [4]f64{0, 0, 0.5, 1})
	pcam := space.Camera{projection = .Perspective, near = 1, far = 500, distance = 120, fov_deg = 90}
	pc, ok_pc := hom_clip(pcam, vp, {180, 130}, 120)
	testing.expect(t, ok_pc)
	testing.expect(t, pc[0] == 0 && pc[1] == 0 && pc[3] == 120)
	testing.expect(t, near_f64(pc[2], 59500.0 / 499.0, 1e-9))
	ptl, ok_ptl := hom_clip(pcam, vp, {20, 10}, 10)
	testing.expect(t, ok_ptl)
	testing.expect(t, ptl[0] == -10 && ptl[1] == 10 && ptl[3] == 10)
	testing.expect(t, near_f64(ptl[2], 4500.0 / 499.0, 1e-9))
	_, bad1 := hom_clip(ocam, vp, {math.nan_f64(), 0}, 10)
	testing.expect(t, !bad1)
	_, bad2 := hom_clip(ocam, vp, {0, 0}, math.inf_f64(1))
	testing.expect(t, !bad2)
	badvp := vp
	badvp.width = 0
	_, bad3 := hom_clip(ocam, badvp, {0, 0}, 10)
	testing.expect(t, !bad3)
	badcam := ocam
	badcam.far = badcam.near
	_, bad4 := hom_clip(badcam, vp, {0, 0}, 10)
	testing.expect(t, !bad4)
	la, ok_la := lerp4({0, 10, -5, 2}, {10, -10, 5, 6}, 0.25)
	testing.expect(t, ok_la && la == [4]f64{2.5, 5, -2.5, 3})
	l0, ok_l0 := lerp4({1, 2, 3, 4}, {5, 6, 7, 8}, 0)
	testing.expect(t, ok_l0 && l0 == [4]f64{1, 2, 3, 4})
	l1, ok_l1 := lerp4({1, 2, 3, 4}, {5, 6, 7, 8}, 1)
	testing.expect(t, ok_l1 && l1 == [4]f64{5, 6, 7, 8})
	_, bad5 := lerp4({0, 0, 0, 0}, {1, 1, 1, 1}, math.nan_f64())
	testing.expect(t, !bad5)
	_, bad6 := lerp4({math.inf_f64(1), 0, 0, 0}, {1, 1, 1, 1}, 0.5)
	testing.expect(t, !bad6)
}

@(test)
test_plane_body_corners :: proc(t: ^testing.T) {
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	plane := space.Plane{width = 160, height = 100}
	body := se.Body{left = 10, top = 10, right = 10, bottom = 10, units = 1}
	clients := [4]space.Vec2{{60, 80}, {200, 80}, {200, 180}, {60, 180}}
	corners, ok := plane_body_corners(ocam, vp, plane, body, clients, {120, 120, 120, 120})
	testing.expect(t, ok)
	// u0=1/16, u1=15/16, v0=1/10, v1=9/10 over x in [-3/4, 1/8],
	// y in [5/12, -5/12], z=119/499, w=1 (hand-computed).
	testing.expect(t, near_f64(corners[0][0], -0.6953125, 1e-12))
	testing.expect(t, near_f64(corners[0][1], 1.0 / 3.0, 1e-12))
	testing.expect(t, near_f64(corners[0][2], 119.0 / 499.0, 1e-12))
	testing.expect(t, corners[0][3] == 1)
	testing.expect(t, near_f64(corners[1][0], 0.0703125, 1e-12))
	testing.expect(t, near_f64(corners[2][1], -1.0 / 3.0, 1e-12))
	testing.expect(t, near_f64(corners[2][0], 0.0703125, 1e-12))
	// Perspective: interpolation happens before division, so the
	// cropped w is the lerped w (10.625), not an affine endpoint mix.
	pcam := space.Camera{projection = .Perspective, near = 1, far = 500, distance = 120, fov_deg = 90}
	pc, ok_pc := plane_body_corners(pcam, vp, plane, body, clients, {10, 20, 20, 10})
	testing.expect(t, ok_pc)
	testing.expect(t, near_f64(pc[0][3], 10.625, 1e-12))
	testing.expect(t, near_f64(pc[1][3], 19.375, 1e-12))
	testing.expect(t, near_f64(pc[0][0], -6.875, 1e-9))
	// Degenerate fractions and malformed inputs reject.
	flat := body
	flat.left = 80
	flat.right = 80
	_, bad1 := plane_body_corners(ocam, vp, plane, flat, clients, {120, 120, 120, 120})
	testing.expect(t, !bad1)
	neg := body
	neg.left = -1
	_, bad2 := plane_body_corners(ocam, vp, plane, neg, clients, {120, 120, 120, 120})
	testing.expect(t, !bad2)
	over := body
	over.right = -1
	_, bad3 := plane_body_corners(ocam, vp, plane, over, clients, {120, 120, 120, 120})
	testing.expect(t, !bad3)
	flat_v := body
	flat_v.top = 50
	flat_v.bottom = 50
	_, bad4 := plane_body_corners(ocam, vp, plane, flat_v, clients, {120, 120, 120, 120})
	testing.expect(t, !bad4)
	no_w := plane
	no_w.width = 0
	_, bad5 := plane_body_corners(ocam, vp, no_w, body, clients, {120, 120, 120, 120})
	testing.expect(t, !bad5)
	nan_body := body
	nan_body.top = math.nan_f64()
	_, bad6 := plane_body_corners(ocam, vp, plane, nan_body, clients, {120, 120, 120, 120})
	testing.expect(t, !bad6)
}

@(test)
test_clip_camera_triangle :: proc(t: ^testing.T) {
	box, ok := clip_intersect(gpu.Pixel_Box{left = -10, top = -5, right = 100, bottom = 100}, {320, 240})
	testing.expect(t, ok && box == gpu.Pixel_Box{left = 0, top = 0, right = 100, bottom = 100})
	box2, ok2 := clip_intersect(gpu.Pixel_Box{left = 300, top = 200, right = 9999, bottom = 9999}, {320, 240})
	testing.expect(t, ok2 && box2 == gpu.Pixel_Box{left = 300, top = 200, right = 320, bottom = 240})
	_, e1 := clip_intersect(gpu.Pixel_Box{left = 320, top = 0, right = 400, bottom = 10}, {320, 240})
	testing.expect(t, !e1)
	_, e2 := clip_intersect(gpu.Pixel_Box{left = 0, top = 0, right = 0, bottom = 10}, {320, 240})
	testing.expect(t, !e2)
	_, e3 := clip_intersect(gpu.Pixel_Box{left = 50, top = 50, right = 10, bottom = 60}, {320, 240})
	testing.expect(t, !e3)
	full, okf := clip_intersect(gpu.Pixel_Box{left = 0, top = 0, right = 320, bottom = 240}, {320, 240})
	testing.expect(t, okf && full == gpu.Pixel_Box{left = 0, top = 0, right = 320, bottom = 240})
	testing.expect(t, clip_shape_ok(gpu.Pixel_Box{left = 0, top = 0, right = 10, bottom = 10}))
	testing.expect(t, !clip_shape_ok(gpu.Pixel_Box{left = 10, top = 0, right = 0, bottom = 10}))
	testing.expect(t, !clip_shape_ok(gpu.Pixel_Box{left = 0, top = 10, right = 10, bottom = 0}))
	testing.expect(t, clip_shape_ok(gpu.Pixel_Box{left = 5, top = 5, right = 5, bottom = 5}))
	huge := int(i64(max(i32)) + 1)
	testing.expect(t, !clip_shape_ok(gpu.Pixel_Box{left = huge, top = 0, right = huge + 1, bottom = 1}))
	testing.expect(t, clip_shape_ok(gpu.Pixel_Box{left = 0, top = 0, right = int(max(i32)), bottom = 1}))
	cam := space.Camera{projection = .Orthographic, distance = 120, fov_deg = 90, near = 1, far = 500}
	testing.expect(t, camera_ok(cam))
	at_near := cam
	at_near.near = 1e-6
	testing.expect(t, camera_ok(at_near))
	below_near := cam
	below_near.near = 1e-7
	testing.expect(t, !camera_ok(below_near))
	eq_far := cam
	eq_far.far = eq_far.near
	testing.expect(t, !camera_ok(eq_far))
	far_over := cam
	far_over.far = 1e9 + 1
	testing.expect(t, !camera_ok(far_over))
	fov_lo := cam
	fov_lo.fov_deg = 1
	testing.expect(t, camera_ok(fov_lo))
	fov_bad := cam
	fov_bad.fov_deg = 0.5
	testing.expect(t, !camera_ok(fov_bad))
	fov_hi := cam
	fov_hi.fov_deg = 171
	testing.expect(t, !camera_ok(fov_hi))
	dist_min := cam
	dist_min.distance = 1e-6
	testing.expect(t, camera_ok(dist_min))
	dist_zero := cam
	dist_zero.distance = 0
	testing.expect(t, !camera_ok(dist_zero))
	tgt_edge := cam
	tgt_edge.target.x = 1e9
	testing.expect(t, camera_ok(tgt_edge))
	tgt_over := cam
	tgt_over.target.x = 1e9 + 1
	testing.expect(t, !camera_ok(tgt_over))
	yaw_nan := cam
	yaw_nan.yaw_deg = math.nan_f64()
	testing.expect(t, !camera_ok(yaw_nan))
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	testing.expect(t, viewport_ok(vp))
	vp_min := vp
	vp_min.width = 1e-6
	testing.expect(t, viewport_ok(vp_min))
	vp_zero := vp
	vp_zero.width = 0
	testing.expect(t, !viewport_ok(vp_zero))
	vp_over := vp
	vp_over.height = 1e9 + 1
	testing.expect(t, !viewport_ok(vp_over))
	vp_org := vp
	vp_org.origin.x = -1e9
	testing.expect(t, viewport_ok(vp_org))
	testing.expect(t, bounded9(1e9) && bounded9(-1e9))
	testing.expect(t, !bounded9(1e9 + 1) && !bounded9(math.nan_f64()) && !bounded9(math.inf_f64(1)))
	a := [4]f32{0, 0, 0, 1}
	b := [4]f32{1, 0, 0, 1}
	testing.expect(t, !triangle_ok(a, b, b))
	testing.expect(t, !triangle_ok({1, 0, 0, 1}, {1, 1, 0, 1}, {1, 2, 0, 1}))
	testing.expect(t, triangle_ok(a, b, {0, f32(1e-30), 0, 1}))
	// Positions are x/w, y/w: scaling a vertex does not move it.
	testing.expect(t, triangle_ok({2, 0, 0, 2}, {2, 2, 0, 2}, {0, 0, 0, 2}))
	testing.expect(t, vertices_coincide({1, 0, 0, 1}, {2, 0, 0, 2}))
	testing.expect(t, !vertices_coincide({1, 0, 0, 1}, {1, 0, 0, 2}))
	testing.expect(t, !vertices_coincide({1, 0, 0, 1}, {1, 1, 0, 1}))
}

@(test)
test_find_serial_panel_quiet :: proc(t: ^testing.T) {
	bindings := make([]se.Binding, 4, context.allocator)
	defer delete(bindings)
	bindings[0].serial = 5
	bindings[1].occupied = true
	bindings[1].serial = 5
	bindings[2].occupied = true
	bindings[2].serial = 5
	bindings[3].occupied = true
	bindings[3].serial = 7
	idx, n := find_serial(bindings, 5)
	testing.expect(t, idx == 2 && n == 2)
	idx7, n7 := find_serial(bindings, 7)
	testing.expect(t, idx7 == 3 && n7 == 1)
	idx9, n9 := find_serial(bindings, 9)
	testing.expect(t, idx9 == -1 && n9 == 0)
	idx0, n0 := find_serial(nil, 5)
	testing.expect(t, idx0 == -1 && n0 == 0)
	p: re.Panel
	testing.expect(t, panel_quiet(&p))
	p.busy = 1
	testing.expect(t, !panel_quiet(&p))
	p.busy = 0
	p.adapters = 1
	testing.expect(t, !panel_quiet(&p))
	p.adapters = 0
	p.media_attached = true
	testing.expect(t, !panel_quiet(&p))
}

@(test)
test_bank_helpers :: proc(t: ^testing.T) {
	b: Bank
	b.cells[0] = Cell{occupied = true, bytes = 100}
	b.cells[1] = Cell{occupied = false, bytes = 999}
	b.cells[2] = Cell{occupied = true, bytes = 50}
	u := bank_usage(&b)
	testing.expect(t, u.count == 2 && u.bytes == 150)
	b.frame_count = 4
	b.frames[0] = Rich_Rec{present = true}
	b.frames[1] = Rich_Rec{present = true, aborted = true}
	b.frames[2] = Rich_Rec{present = true, completed = true}
	testing.expect_value(t, open_frame_count(&b), 1)
	b.plan = make([]Plan_Entry, 2, context.allocator)
	defer delete(b.plan)
	b.plan[0] = Plan_Entry{is_miss = false, hit_cell = 3}
	b.plan[1] = Plan_Entry{is_miss = true, hit_cell = 5}
	b.plan_count = 2
	testing.expect(t, cell_selected(&b, 3))
	testing.expect(t, cell_selected(&b, 5))
	testing.expect(t, !cell_selected(&b, 0))
	b.cells[3].pixels = {10, 10}
	b.cells[5].pixels = {4096, 4096}
	testing.expect(t, fold_plan(&b))
	b.plan_count = 1
	b.plan[0] = Plan_Entry{is_miss = false, hit_cell = 5}
	testing.expect(t, fold_plan(&b))
	// Two max textures plus one small cell exceed the bank byte cap.
	delete(b.plan)
	b.plan = make([]Plan_Entry, 3, context.allocator)
	b.plan[0] = Plan_Entry{is_miss = false, hit_cell = 5}
	b.plan[1] = Plan_Entry{is_miss = false, hit_cell = 5}
	b.plan[2] = Plan_Entry{is_miss = false, hit_cell = 3}
	b.plan_count = 3
	testing.expect(t, !fold_plan(&b))
	st: Storage
	st.banks[0].cells[1] = Cell{occupied = true, lease = Lease{cookie = 77}}
	st.banks[1].cells[2] = Cell{occupied = true, lease = Lease{cookie = 88}}
	testing.expect(t, !live_cookie_dup(&st, 77, 0, 1))
	testing.expect(t, live_cookie_dup(&st, 77, 1, 0))
	testing.expect(t, live_cookie_dup(&st, 88, 0, 0))
	testing.expect(t, !live_cookie_dup(&st, 0, 1, 0))
	testing.expect(t, !live_cookie_dup(&st, 99, 1, 0))
	// Identity-only dummy textures: gpu.Texture wraps an empty ObjC
	// object (zero size), so new() yields nil, and two zeroed stack
	// values can be merged into one slot by the -o:speed optimizer.
	// texture_alias only compares pointer identity and never
	// dereferences, so distinct fake addresses suffice (the idiom in
	// gekko's scene_paint contract test).
	t1 := (^gpu.Texture)(uintptr(0x10))
	t2 := (^gpu.Texture)(uintptr(0x20))
	testing.expect(t, t1 != nil && t2 != nil)
	testing.expect(t, t1 != t2)
	st.banks[0].cells[0] = Cell{occupied = true, lease = Lease{cookie = 1, texture = t1}}
	testing.expect(t, texture_alias(&st, t1, t2, 0, 0) == false)
	testing.expect(t, texture_alias(&st, t1, t2, 1, 1))
	testing.expect(t, texture_alias(&st, t2, t2, 1, 1))
}

@(test)
test_alloc_counters_maps :: proc(t: ^testing.T) {
	testing.expect(t, alloc_ok(u8, 0))
	testing.expect(t, !alloc_ok(u8, -1))
	testing.expect(t, alloc_ok(u8, max(int)))
	testing.expect(t, !alloc_ok([1024]byte, 1 << 62))
	testing.expect(t, alloc_ok([8]u64, 1024))
	st: Storage
	c: u64 = max(u64) - 1
	sat_add(&st, &c, 1)
	testing.expect(t, c == max(u64) && !st.overflow)
	sat_add(&st, &c, 1)
	testing.expect(t, c == max(u64) && st.overflow)
	c2: u64 = 5
	sat_add(&st, &c2, 7)
	testing.expect_value(t, c2, u64(12))
	note_fail(&st)
	testing.expect_value(t, st.failures, u64(1))
	note_fail(nil)
	st.failures = max(u64)
	note_fail(&st)
	testing.expect(t, st.failures == max(u64) && st.overflow)
	testing.expect_value(t, extent_code({320, 240}), u64(5243120))
	testing.expect_value(t, extent_code({1, 1}), u64(16385))
	testing.expect_value(t, extent_code({0, 0}), u64(0))
	testing.expect_value(t, extent_code({8192, 8192}), u64(134225920))
	a, oka := issue_lifetime()
	b_id, okb := issue_lifetime()
	testing.expect(t, oka && okb && a >= 1 && b_id > a)
	testing.expect(t, is_zero_shell(nil) == false)
	zc: Composer
	testing.expect(t, is_zero_shell(&zc))
	zc.lifetime = 1
	testing.expect(t, !is_zero_shell(&zc))
	zc.lifetime = 0
	zc.busy = 1
	testing.expect(t, !is_zero_shell(&zc))
	fr := fail_result(.Busy)
	testing.expect(t, fr.status == .Busy && fr.domain == .None && fr.original == 0 && !fr.discard_required && !fr.has_index)
	testing.expect(t, ok_result().status == .Ok)
	// Error mapping tables, exhaustively over each source enum.
	testing.expect(t, map_panel_error(.Allocation).status == .Allocation)
	testing.expect(t, map_panel_error(.Allocation).panel_error == .Allocation)
	testing.expect(t, map_panel_error(.Overflow).status == .Capacity)
	testing.expect(t, map_panel_error(.Busy).status == .Busy)
	testing.expect(t, map_panel_error(.Closed).status == .Closed)
	testing.expect(t, map_panel_error(.GPU).status == .GPU_Error)
	testing.expect(t, map_panel_error(.Stale).status == .Stale)
	testing.expect(t, map_panel_error(.Invalid).status == .Invalid)
	testing.expect(t, map_projected(.None) == .Ok)
	testing.expect(t, map_projected(.Owner) == .Owner)
	testing.expect(t, map_projected(.Closed) == .Closed)
	testing.expect(t, map_projected(.Stale) == .Stale)
	testing.expect(t, map_projected(.Busy) == .Busy)
	testing.expect(t, map_projected(.Bad_Input) == .Invalid)
	testing.expect(t, map_projected(.Empty) == .Empty)
	testing.expect(t, map_projected(.Capacity) == .Capacity)
	testing.expect(t, map_projected(.Exhausted) == .Exhausted)
	testing.expect(t, map_projected(.Device) == .Device)
	testing.expect(t, map_projected(.Unsupported) == .Unsupported)
	testing.expect(t, map_projected(.Alias) == .Alias)
	testing.expect(t, map_projected(.Allocation) == .Allocation)
	testing.expect(t, map_projected(.Unavailable) == .Unavailable)
	testing.expect(t, map_projected(.Discard_Required) == .GPU_Error)
	testing.expect(t, map_projected(.Pending) == .Pending)
	testing.expect(t, map_projected(.GPU_Error) == .GPU_Error)
	testing.expect(t, map_host(.Ok) == .Ok)
	testing.expect(t, map_host(.Closed) == .Closed)
	testing.expect(t, map_host(.Stale) == .Stale)
	testing.expect(t, map_host(.Stale_Frame) == .Stale)
	testing.expect(t, map_host(.Invalid) == .Invalid)
	testing.expect(t, map_host(.Full) == .Capacity)
	testing.expect(t, map_host(.Exhausted) == .Exhausted)
	testing.expect(t, map_host(.Out_Of_Memory) == .Allocation)
	testing.expect(t, map_host(.Hidden) == .Invalid)
	testing.expect(t, map_host(.Duplicate) == .Alias)
	testing.expect(t, map_host(.Miss) == .Invalid)
	testing.expect(t, map_host(.Panel_Error) == .Host_Error)
}

@(test)
test_ownership_shell :: proc(t: ^testing.T) {
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	// Nil composer is Owner on every entry point.
	testing.expect_value(t, drain(nil).status, Status.Owner)
	{
		_, r := stats(nil)
		testing.expect_value(t, r.status, Status.Owner)
	}
	{
		_, r := acquire(nil, 0, {320, 240})
		testing.expect_value(t, r.status, Status.Owner)
	}
	testing.expect_value(t, abort(nil, {}).status, Status.Owner)
	testing.expect_value(t, submitted(nil, {}).status, Status.Owner)
	testing.expect_value(t, complete(nil, {}).status, Status.Owner)
	testing.expect_value(t, init(nil, context.allocator, nil, nil, Pool{}).status, Status.Owner)
	// Zero shell: Closed everywhere except harmless drain (covered
	// by test_zero_shell) and the drained final summary below.
	z: Composer
	z.has_final = true
	z.final.phase = {9, 8}
	z.final.submitted_count = 7
	{
		s, r := stats(&z)
		testing.expect_value(t, r.status, Status.Closed)
		testing.expect(t, s.phase == [2]int{9, 8} && s.submitted_count == 7)
	}
	testing.expect_value(t, drain(&z), ok_result())
	{
		_, r := acquire(&z, 0, {320, 240})
		testing.expect_value(t, r.status, Status.Closed)
	}
	// Wrong self identity is Owner.
	other: Composer
	c.self = &other
	{
		_, r := stats(&c)
		testing.expect_value(t, r.status, Status.Owner)
	}
	c.self = &c
	// Wrong thread is Owner.
	c.thread += 1
	{
		_, r := stats(&c)
		testing.expect_value(t, r.status, Status.Owner)
	}
	{
		_, r := acquire(&c, 0, {320, 240})
		testing.expect_value(t, r.status, Status.Owner)
	}
	c.thread -= 1
	// Reentry guard is Busy.
	c.busy = 1
	{
		_, r := stats(&c)
		testing.expect_value(t, r.status, Status.Busy)
	}
	c.busy = 0
	// Non-zero shell without storage is Closed.
	c.st = nil
	{
		_, r := stats(&c)
		testing.expect_value(t, r.status, Status.Closed)
	}
	c.st = &st
	// Init on a live shell is Busy; on a foreign shell is Owner.
	testing.expect_value(t, init(&c, context.allocator, nil, nil, Pool{}).status, Status.Busy)
	c.self = &other
	testing.expect_value(t, init(&c, context.allocator, nil, nil, Pool{}).status, Status.Owner)
	c.self = &c
	// Init validation order on a zero shell: allocator/pool shape
	// (Invalid) precedes renderer readiness (Device).
	z2: Composer
	testing.expect_value(t, init(&z2, mem.Allocator{}, nil, nil, Pool{}).status, Status.Invalid)
	z3: Composer
	testing.expect_value(t, init(&z3, context.allocator, nil, nil, Pool{}).status, Status.Invalid)
	z4: Composer
	testing.expect_value(t, init(&z4, context.allocator, nil, nil, Pool{make = test_pool_make, release = test_pool_release}).status, Status.Device)
	// Failed inits publish nothing: shells stay zero.
	testing.expect(t, is_zero_shell(&z2) && is_zero_shell(&z3) && is_zero_shell(&z4))
}

@(test)
test_check_ticket_and_fake_ops :: proc(t: ^testing.T) {
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[1] = dec.Slot{phase = 1, gen = 3, extent = 7}
	good := Ticket{owner = rawptr(&c), lifetime = 42, slot = 1, gen = 3}
	testing.expect_value(t, check_ticket(&c, &st, good), ok_result())
	bad := good
	bad.owner = nil
	testing.expect_value(t, check_ticket(&c, &st, bad).status, Status.Stale)
	bad = good
	bad.lifetime = 41
	testing.expect_value(t, check_ticket(&c, &st, bad).status, Status.Stale)
	bad = good
	bad.slot = 2
	testing.expect_value(t, check_ticket(&c, &st, bad).status, Status.Stale)
	bad = good
	bad.slot = -1
	testing.expect_value(t, check_ticket(&c, &st, bad).status, Status.Stale)
	bad = good
	bad.gen = 0
	testing.expect_value(t, check_ticket(&c, &st, bad).status, Status.Stale)
	bad = good
	bad.gen = 2
	testing.expect_value(t, check_ticket(&c, &st, bad).status, Status.Stale)
	bad = good
	bad.gen = 4
	testing.expect_value(t, check_ticket(&c, &st, bad).status, Status.Stale)
	// Stats snapshot mirrors both slots and counts submitted phase.
	st.dec.slots[0] = dec.Slot{phase = 2, gen = 5, extent = 99}
	st.dec.slots[1] = dec.Slot{phase = 4, gen = 3, extent = 7}
	st.banks[0].extent = {320, 240}
	st.banks[1].extent = {640, 480}
	{
		s, r := stats(&c)
		testing.expect_value(t, r, ok_result())
		testing.expect(t, s.phase == [2]int{2, 4})
		testing.expect(t, s.gen == [2]u64{5, 3})
		testing.expect(t, s.extent == [2][2]int{{320, 240}, {640, 480}})
		testing.expect_value(t, s.submitted_current, u64(1))
		testing.expect(t, s.live_leases == [2]int{} && s.active_frames == [2]int{})
	}
	// Acquire argument and state gates, each on a fresh fake state.
	fake_composer(&c, &st)
	{
		_, r := acquire(&c, 2, {320, 240})
		testing.expect_value(t, r.status, Status.Stale)
		_, r2 := acquire(&c, -1, {320, 240})
		testing.expect_value(t, r2.status, Status.Stale)
		_, r3 := acquire(&c, 0, {0, 240})
		testing.expect_value(t, r3.status, Status.Invalid)
		_, r4 := acquire(&c, 0, {320, 0})
		testing.expect_value(t, r4.status, Status.Invalid)
		_, r5 := acquire(&c, 0, {-5, 240})
		testing.expect_value(t, r5.status, Status.Invalid)
		_, r6 := acquire(&c, 0, {8193, 240})
		testing.expect_value(t, r6.status, Status.Capacity)
		_, r7 := acquire(&c, 0, {320, 8193})
		testing.expect_value(t, r7.status, Status.Capacity)
		testing.expect_value(t, st.failures, u64(7))
	}
	fake_composer(&c, &st)
	st.sealed = true
	{
		_, r := acquire(&c, 0, {320, 240})
		testing.expect_value(t, r.status, Status.Busy)
	}
	fake_composer(&c, &st)
	st.dec.slots[0].phase = 1
	{
		_, r := acquire(&c, 0, {320, 240})
		testing.expect_value(t, r.status, Status.Busy)
	}
	fake_composer(&c, &st)
	st.dec.slots[0].gen = max(u64)
	{
		_, r := acquire(&c, 0, {320, 240})
		testing.expect_value(t, r.status, Status.Exhausted)
	}
	// Phase gates behind a valid ticket never reach native calls.
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 4, gen = 3, extent = 7}
	tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
	testing.expect_value(t, abort(&c, tk).status, Status.Busy)
	testing.expect_value(t, submitted(&c, tk).status, Status.Busy)
	testing.expect_value(t, abort(&c, {}).status, Status.Stale)
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 0, gen = 3, extent = 7}
	testing.expect_value(t, abort(&c, tk).status, Status.Busy)
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 3, extent = 7}
	testing.expect_value(t, submitted(&c, tk).status, Status.Busy)
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 2, gen = 3, extent = 7}
	testing.expect_value(t, complete(&c, tk).status, Status.Busy)
	// Drain refuses a live slot with Busy and stays open.
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 1, extent = 2}
	testing.expect_value(t, drain(&c).status, Status.Busy)
	testing.expect_value(t, st.failures, u64(1))
	{
		s, r := stats(&c)
		testing.expect_value(t, r, ok_result())
		testing.expect_value(t, s.phase[0], 1)
	}
}

Test_Fail_Alloc :: struct {
	backing: mem.Allocator,
	fail_at: int,
	count:   int,
}

test_fail_alloc_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size: int, alignment: int, old_ptr: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	fa := (^Test_Fail_Alloc)(data)
	if mode == .Alloc && old_ptr == nil {
		fa.count += 1
		if fa.count == fa.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_ptr, old_size, loc)
}

Test_Release_Counter :: struct {
	calls:       int,
	last_cookie: u64,
}

test_counting_release :: proc(user: rawptr, lease: Lease) {
	c := (^Test_Release_Counter)(user)
	c.calls += 1
	c.last_cookie = lease.cookie
}

// Regression for the #partial switches: every source-enum value the
// explicit cases do not name must take the documented fallthrough,
// and named cases must preserve their subordinate error identity.
@(test)
test_map_fallthrough_exhaustive :: proc(t: ^testing.T) {
	testing.expect_value(t, map_host(.Unfocused), Status.Host_Error)
	testing.expect_value(t, map_host(.Read_Only), Status.Host_Error)
	testing.expect_value(t, map_host(.Wrong_Pointer), Status.Host_Error)
	testing.expect_value(t, map_host(.Panel_Error), Status.Host_Error)
	for e in ([6]re.Error{.None, .Clipboard, .Command, .Layout, .Native, .Paint}) {
		r := map_panel_error(e)
		testing.expect_value(t, r.status, Status.Panel_Error)
		testing.expect_value(t, r.domain, Domain.Panel)
		testing.expect_value(t, r.panel_error, e)
	}
	testing.expect_value(t, map_panel_error(.GPU).panel_error, re.Error.GPU)
	testing.expect_value(t, map_panel_error(.Overflow).panel_error, re.Error.Overflow)
	testing.expect_value(t, map_panel_error(.Overflow).status, Status.Capacity)
}

// dec.result / dec.advance / dec.pin_of checked directly, one step at
// a time, against hand-derived codes -- not through apply.
@(test)
test_decisions_result_advance_direct :: proc(t: ^testing.T) {
	idle := [2]dec.Slot{}
	reserved := [2]dec.Slot{dec.Slot{phase = 1, gen = 2, extent = 9}, {}}
	encoded := [2]dec.Slot{dec.Slot{phase = 2, gen = 2, extent = 9}, {}}
	discard := [2]dec.Slot{dec.Slot{phase = 3, gen = 2, extent = 9}, {}}
	submitted := [2]dec.Slot{dec.Slot{phase = 4, gen = 2, extent = 9}, {}}
	// Closed outranks even a bad index; bad index outranks the op.
	testing.expect_value(t, dec.result(idle, false, dec.Event{op = 0, idx = 9, dim = 1, obs = 1}, 4), dec.Code.Closed)
	testing.expect_value(t, dec.result(idle, true, dec.Event{op = 0, idx = 9, dim = 1, obs = 1}, 4), dec.Code.Stale)
	testing.expect_value(t, dec.result(idle, true, dec.Event{op = 0, idx = -1, dim = 1, obs = 1}, 4), dec.Code.Stale)
	// Drain names either slot but admits only both-idle.
	testing.expect_value(t, dec.result(idle, true, dec.Event{op = 5, idx = 1}, 4), dec.Code.Ok)
	testing.expect_value(t, dec.result(reserved, true, dec.Event{op = 5, idx = 1}, 4), dec.Code.Busy)
	// Acquire: busy phase outranks evidence, ceiling outranks success.
	testing.expect_value(t, dec.result(reserved, true, dec.Event{op = 0, idx = 0, dim = 1, obs = 0}, 4), dec.Code.Busy)
	testing.expect_value(t, dec.result(idle, true, dec.Event{op = 0, idx = 0, dim = 1, obs = 0}, 4), dec.Code.Unavailable)
	testing.expect_value(t, dec.result(idle, true, dec.Event{op = 0, idx = 0, dim = 1, obs = 2}, 4), dec.Code.Ok)
	ceil := [2]dec.Slot{dec.Slot{phase = 0, gen = 4, extent = 9}, {}}
	testing.expect_value(t, dec.result(ceil, true, dec.Event{op = 0, idx = 0, dim = 1, obs = 1}, 4), dec.Code.Exhausted)
	testing.expect_value(t, dec.result(ceil, true, dec.Event{op = 0, idx = 0, dim = 1, obs = 0}, 4), dec.Code.Exhausted)
	// Encode: token gate before phase; obs 2 is success, only 0 discards.
	testing.expect_value(t, dec.result(reserved, true, dec.Event{op = 1, idx = 0, token = 0, obs = 1}, 4), dec.Code.Stale)
	testing.expect_value(t, dec.result(reserved, true, dec.Event{op = 1, idx = 0, token = 3, obs = 1}, 4), dec.Code.Stale)
	testing.expect_value(t, dec.result(encoded, true, dec.Event{op = 1, idx = 0, token = 2, obs = 1}, 4), dec.Code.Busy)
	testing.expect_value(t, dec.result(reserved, true, dec.Event{op = 1, idx = 0, token = 2, obs = 0}, 4), dec.Code.Discard)
	testing.expect_value(t, dec.result(reserved, true, dec.Event{op = 1, idx = 0, token = 2, obs = 2}, 4), dec.Code.Ok)
	// Abort admits phases 1..3; obs 2 counts as success there too.
	testing.expect_value(t, dec.result(idle, true, dec.Event{op = 2, idx = 0, token = 0, obs = 1}, 4), dec.Code.Stale)
	g0 := [2]dec.Slot{dec.Slot{phase = 0, gen = 2, extent = 9}, {}}
	testing.expect_value(t, dec.result(g0, true, dec.Event{op = 2, idx = 0, token = 2, obs = 1}, 4), dec.Code.Busy)
	testing.expect_value(t, dec.result(submitted, true, dec.Event{op = 2, idx = 0, token = 2, obs = 1}, 4), dec.Code.Busy)
	testing.expect_value(t, dec.result(discard, true, dec.Event{op = 2, idx = 0, token = 2, obs = 0}, 4), dec.Code.Pending)
	testing.expect_value(t, dec.result(discard, true, dec.Event{op = 2, idx = 0, token = 2, obs = 2}, 4), dec.Code.Ok)
	// Submit is encoded-only; poll is submitted-only and obs 2 is GPU failure.
	testing.expect_value(t, dec.result(encoded, true, dec.Event{op = 3, idx = 0, token = 2, obs = 2}, 4), dec.Code.Ok)
	testing.expect_value(t, dec.result(submitted, true, dec.Event{op = 3, idx = 0, token = 2, obs = 1}, 4), dec.Code.Busy)
	testing.expect_value(t, dec.result(encoded, true, dec.Event{op = 4, idx = 0, token = 2, obs = 2}, 4), dec.Code.Busy)
	testing.expect_value(t, dec.result(submitted, true, dec.Event{op = 4, idx = 0, token = 2, obs = 0}, 4), dec.Code.Pending)
	testing.expect_value(t, dec.result(submitted, true, dec.Event{op = 4, idx = 0, token = 2, obs = 1}, 4), dec.Code.Ok)
	testing.expect_value(t, dec.result(submitted, true, dec.Event{op = 4, idx = 0, token = 2, obs = 2}, 4), dec.Code.Gpu_Error)
	// Unknown op: stale token is Stale, matching token falls to Busy.
	testing.expect_value(t, dec.result(reserved, true, dec.Event{op = 6, idx = 0, token = 0, obs = 1}, 4), dec.Code.Stale)
	testing.expect_value(t, dec.result(reserved, true, dec.Event{op = 6, idx = 0, token = 2, obs = 1}, 4), dec.Code.Busy)
	testing.expect_value(t, dec.result(reserved, true, dec.Event{op = 99, idx = 0, token = 2, obs = 1}, 4), dec.Code.Busy)
	// advance: discard and GPU-error preserve gen/extent; refusals are identity.
	s := dec.Slot{phase = 1, gen = 2, extent = 9}
	testing.expect_value(t, dec.advance(s, dec.Event{op = 1, token = 2, obs = 0}, .Discard), dec.Slot{phase = 3, gen = 2, extent = 9})
	testing.expect_value(t, dec.advance(s, dec.Event{op = 4, token = 2, obs = 2}, .Gpu_Error), dec.Slot{phase = 0, gen = 2, extent = 9})
	testing.expect_value(t, dec.advance(s, dec.Event{op = 0, dim = 5, obs = 1}, .Ok), dec.Slot{phase = 1, gen = 3, extent = 5})
	testing.expect_value(t, dec.advance(s, dec.Event{op = 1, token = 2, obs = 1}, .Ok), dec.Slot{phase = 2, gen = 2, extent = 9})
	testing.expect_value(t, dec.advance(s, dec.Event{op = 3, token = 2, obs = 1}, .Ok), dec.Slot{phase = 4, gen = 2, extent = 9})
	testing.expect_value(t, dec.advance(s, dec.Event{op = 2, token = 2, obs = 1}, .Ok), dec.Slot{phase = 0, gen = 2, extent = 9})
	testing.expect_value(t, dec.advance(s, dec.Event{op = 99, token = 2, obs = 1}, .Ok), dec.Slot{phase = 0, gen = 2, extent = 9})
	for code in ([6]dec.Code{.Closed, .Busy, .Stale, .Exhausted, .Unavailable, .Pending}) {
		testing.expect_value(t, dec.advance(s, dec.Event{op = 1, token = 2, obs = 1}, code), s)
	}
	// pin_of mirrors gen/extent in every live phase, free when idle.
	testing.expect_value(t, dec.pin_of(dec.Slot{phase = 0, gen = 2, extent = 9}), dec.FREE_PIN)
	for ph in 1 ..= 4 {
		testing.expect_value(t, dec.pin_of(dec.Slot{phase = ph, gen = 2, extent = 9}), dec.Pin{serial = 2, dim = 9})
	}
}

// Four acquire/abort cycles walk a slot to its ceiling: every cycle
// bumps the generation once, replaces the extent, and reissues a pin
// whose serial is the new generation; the fifth acquire is Exhausted.
@(test)
test_decision_generation_cycles :: proc(t: ^testing.T) {
	s := dec.fresh(4)
	for cycle in 1 ..= 4 {
		dim := u64(cycle + 10)
		testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = dim, obs = 1}), dec.Code.Ok)
		testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = u64(cycle), extent = dim})
		testing.expect_value(t, s.pins[0], dec.Pin{serial = u64(cycle), dim = dim})
		// Future and zero tokens stay stale in every cycle.
		testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = u64(cycle + 1), obs = 1}), dec.Code.Stale)
		testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 0, obs = 1}), dec.Code.Stale)
		testing.expect(t, s.slots[0].phase == 1 && s.pins[0].serial == u64(cycle))
		testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = u64(cycle), obs = 1}), dec.Code.Ok)
		testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = u64(cycle), extent = dim})
		testing.expect_value(t, s.pins[0], dec.FREE_PIN)
		testing.expect(t, s.legal && s.live)
	}
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 99, obs = 1}), dec.Code.Exhausted)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 4, extent = 14})
	// The other slot was never touched and still acquires at gen 1.
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 3, obs = 2}), dec.Code.Ok)
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 3})
}

// Hand-derived trace stressing the refusals the first trace omits:
// discard-only slot rejecting submit/poll, pending abort, drain naming
// the idle slot while the other is live, obs=2 submit succeeding, and
// a terminal poll failure releasing only its own slot before drain.
@(test)
test_decision_replay_trace_terminal :: proc(t: ^testing.T) {
	steps := [15]Trace_Step {
		{dec.Event{op = 0, idx = 1, dim = 2, obs = 1}, .Ok, 0, 1, 0, 1},
		{dec.Event{op = 1, idx = 1, token = 1, obs = 0}, .Discard, 0, 3, 0, 1},
		{dec.Event{op = 3, idx = 1, token = 1, obs = 1}, .Busy, 0, 3, 0, 1},
		{dec.Event{op = 4, idx = 1, token = 1, obs = 2}, .Busy, 0, 3, 0, 1},
		{dec.Event{op = 2, idx = 1, token = 1, obs = 0}, .Pending, 0, 3, 0, 1},
		{dec.Event{op = 5, idx = 0}, .Busy, 0, 3, 0, 1},
		{dec.Event{op = 2, idx = 1, token = 1, obs = 1}, .Ok, 0, 0, 0, 0},
		{dec.Event{op = 0, idx = 0, dim = 1, obs = 1}, .Ok, 1, 0, 1, 0},
		{dec.Event{op = 1, idx = 0, token = 1, obs = 1}, .Ok, 2, 0, 1, 0},
		{dec.Event{op = 3, idx = 0, token = 1, obs = 0}, .Pending, 2, 0, 1, 0},
		{dec.Event{op = 3, idx = 0, token = 1, obs = 2}, .Ok, 4, 0, 1, 0},
		{dec.Event{op = 4, idx = 0, token = 1, obs = 0}, .Pending, 4, 0, 1, 0},
		{dec.Event{op = 4, idx = 0, token = 1, obs = 2}, .Gpu_Error, 0, 0, 0, 0},
		{dec.Event{op = 5, idx = 1}, .Ok, 0, 0, 0, 0},
		{dec.Event{op = 0, idx = 0, dim = 1, obs = 1}, .Closed, 0, 0, 0, 0},
	}
	s := dec.fresh(4)
	for stp in steps {
		testing.expect_value(t, dec.apply(&s, stp.ev), stp.code)
		testing.expect_value(t, s.slots[0].phase, stp.ph0)
		testing.expect_value(t, s.slots[1].phase, stp.ph1)
		testing.expect_value(t, s.pins[0].serial, stp.pin0)
		testing.expect_value(t, s.pins[1].serial, stp.pin1)
		testing.expect_value(t, dec.pin_of(s.slots[0]), s.pins[0])
		testing.expect_value(t, dec.pin_of(s.slots[1]), s.pins[1])
		testing.expect(t, s.legal)
	}
	testing.expect(t, !s.live)
	// Unknown ops and bad indices after close stay Closed/Stale-shaped
	// refusals with no slot mutation; a bad index reports Stale even live.
	s2 := dec.fresh(4)
	_ = dec.apply(&s2, dec.Event{op = 0, idx = 0, dim = 1, obs = 1})
	before := s2.slots
	testing.expect_value(t, dec.apply(&s2, dec.Event{op = 6, idx = 0, token = 1, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, dec.apply(&s2, dec.Event{op = 6, idx = 0, token = 9, obs = 1}), dec.Code.Stale)
	testing.expect_value(t, dec.apply(&s2, dec.Event{op = 0, idx = 2, dim = 1, obs = 1}), dec.Code.Stale)
	testing.expect_value(t, s2.slots, before)
}

// Allocation failure at each of the first three buffer sites init
// performs, driven through alloc_buf (init's only allocation helper):
// the failing site reports false, earlier buffers are freed by the
// test, and counts prove the failure landed exactly where aimed.
@(test)
test_alloc_buf_failure_sweep :: proc(t: ^testing.T) {
	empty, eok := alloc_buf(u8, 0, context.allocator)
	testing.expect(t, eok && len(empty) == 0)
	for fail_at in 1 ..= 3 {
		fa := Test_Fail_Alloc{backing = context.allocator, fail_at = fail_at}
		a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
		b1, ok1 := alloc_buf(u8, 8, a)
		testing.expect_value(t, ok1, fail_at != 1)
		if ok1 {delete(b1, a)}
		b2, ok2 := alloc_buf(u16, 4, a)
		testing.expect_value(t, ok2, fail_at != 2)
		if ok2 {delete(b2, a)}
		b3, ok3 := alloc_buf(u64, 2, a)
		testing.expect_value(t, ok3, fail_at != 3)
		if ok3 {delete(b3, a)}
		// All three sites were attempted in order; only the aimed one failed.
		testing.expect_value(t, fa.count, 3)
	}
	// Huge counts are Exhausted-shaped refusals before any allocation:
	// size_of(T) * n would overflow int, so alloc_ok is false.
	lim := max(int) / 64
	testing.expect(t, alloc_ok([4][4]f32, lim))
	testing.expect(t, !alloc_ok([4][4]f32, lim + 1))
	testing.expect(t, alloc_ok(u64, max(int) / 8))
	testing.expect(t, !alloc_ok(u64, max(int) / 8 + 1))
	// Validation precedes allocation in init: an allocator armed to
	// fail its first call is never consulted when the pool is invalid
	// (Invalid) or the renderer is missing (Device), and the zero
	// shell is left untouched. The full init sweep needs a real
	// renderer and runs in controls.py's alloc GPU mode.
	fa := Test_Fail_Alloc{backing = context.allocator, fail_at = 1}
	a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
	z1: Composer
	testing.expect_value(t, init(&z1, a, nil, nil, Pool{}).status, Status.Invalid)
	testing.expect_value(t, fa.count, 0)
	testing.expect(t, is_zero_shell(&z1))
	z2: Composer
	testing.expect_value(t, init(&z2, a, nil, nil, Pool{make = test_pool_make, release = test_pool_release}).status, Status.Device)
	testing.expect_value(t, fa.count, 0)
	testing.expect(t, is_zero_shell(&z2))
}

// Hand-derived boundaries not covered by the earlier suites:
// exact 64 pixel/logical ratio after ceil, all-boundaries-at-once
// axis, pre-narrow component overflow, z-ignoring coincidence, and
// negative subnormal flushing.
@(test)
test_numerical_boundaries_more :: proc(t: ^testing.T) {
	// 65 cells over 65/64 logical units is ratio exactly 64: passes.
	px, st := desired_axis(1.015625, 64, 1, 1)
	testing.expect(t, px == 65 && st == .Ok)
	// Ceil to 65 over 1.01 logical units is ratio 64.35...: Capacity.
	_, st2 := desired_axis(1.01, 64, 1, 1)
	testing.expect_value(t, st2, Status.Capacity)
	// 4096 axis, ratio 64, and prod ceiling all at once.
	px3, st3 := desired_axis(64, 64, 1, 1)
	testing.expect(t, px3 == 4096 && st3 == .Ok)
	_, st4 := desired_axis(64.015625, 64, 1, 1)
	testing.expect_value(t, st4, Status.Capacity)
	// Pre-narrow check catches 65536.00390625 even though f32 rounds
	// it back to 65536; the exact 65536 quotient passes.
	exact := [4][4]f64{{16777216, 0, 0, 256}, {0, 0, 0, 256}, {0, 0, 0, 256}, {0, 0, 0, 256}}
	dex, okex := divide_prim(exact)
	testing.expect(t, okex && dex[0][0] == 65536)
	over_v := exact
	over_v[0][0] = 16777217
	_, ok_over := divide_prim(over_v)
	testing.expect(t, !ok_over)
	// Ratio floor on endpoints: w 1 against 256 passes, 257 fails.
	ep_ok := [2][4]f64{{0, 0, 0, 1}, {0, 0, 0, 256}}
	_, ok_ep := divide_endpoint(ep_ok)
	testing.expect(t, ok_ep)
	// Coincidence and area use x/w, y/w only: z and scale are irrelevant.
	testing.expect(t, vertices_coincide({1, 2, 99, 1}, {2, 4, -5, 2}))
	testing.expect(t, !vertices_coincide({1, 2, 99, 1}, {2, 4, -5, 3}))
	testing.expect(t, triangle_ok({2, 0, 7, 2}, {0, 2, -3, 1}, {0, 0, 0, 5}))
	testing.expect(t, !triangle_ok({1, 1, 0, 1}, {4, 4, 9, 2}, {3, 3, -9, 1}))
	// Negative subnormals flush to +0.0 exactly like positive ones.
	testing.expect(t, is_subnormal32(f32(-1e-40)))
	testing.expect_value(t, transmute(u32)flush_f32(f32(-1e-40)), u32(0))
	out, okp := premultiply_rgba({1, 0.5, 0, 0.5})
	testing.expect(t, okp && out[0] == out[3] && out[0] == f32(0.5))
	// Empty target and zero-size target reject clip intersection.
	_, e1 := clip_intersect(gpu.Pixel_Box{0, 0, 10, 10}, {0, 240})
	testing.expect(t, !e1)
	_, e2 := clip_intersect(gpu.Pixel_Box{0, 0, 10, 10}, {320, -1})
	testing.expect(t, !e2)
	testing.expect(t, clip_shape_ok(gpu.Pixel_Box{left = int(max(i32)), top = 0, right = int(max(i32)), bottom = 1}))
}

// begin_op/end_op guard directly: one holder at a time, end releases
// exactly that holder, nil end is a no-op in either direction.
@(test)
test_begin_end_op_guard :: proc(t: ^testing.T) {
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	got_st, r1 := begin_op(&c)
	testing.expect(t, r1.status == .Ok && got_st == &st && c.busy == 1)
	_, r2 := begin_op(&c)
	testing.expect_value(t, r2.status, Status.Busy)
	testing.expect_value(t, c.busy, 1)
	end_op(&c)
	testing.expect_value(t, c.busy, 0)
	end_op(&c)
	testing.expect_value(t, c.busy, 0)
	end_op(nil)
	_, r3 := begin_op(&c)
	testing.expect(t, r3.status == .Ok && c.busy == 1)
	end_op(&c)
	// Encode gates behind a ticket never reach native calls: stale
	// ticket, wrong phase, and sealed storage are refused in order.
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 3, extent = 7}
	tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
	zero_frame := proj.Frame{}
	_, zres := encode(&c, {}, zero_frame, 1, gpu.Pixel_Box{}, false)
	testing.expect_value(t, zres.status, Status.Stale)
	testing.expect_value(t, st.failures, u64(1))
	testing.expect_value(t, st.dec.slots[0].phase, 1)
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 2, gen = 3, extent = 7}
	_, pres := encode(&c, tk, zero_frame, 1, gpu.Pixel_Box{}, false)
	testing.expect_value(t, pres.status, Status.Busy)
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 3, extent = 7}
	st.sealed = true
	_, sres := encode(&c, tk, zero_frame, 1, gpu.Pixel_Box{}, false)
	testing.expect_value(t, sres.status, Status.Busy)
	testing.expect_value(t, st.dec.slots[0].phase, 1)
	// A reserved, unsealed slot with a nil command is admitted to
	// discard-only: Invalid, discard flag, phase 3, pin retained.
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 3, extent = 7}
	st.dec.pins[0] = dec.Pin{serial = 3, dim = 7}
	_, dres := encode(&c, tk, zero_frame, 1, gpu.Pixel_Box{}, false)
	testing.expect_value(t, dres.status, Status.Invalid)
	testing.expect(t, dres.discard_required)
	testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 3, gen = 3, extent = 7})
	testing.expect_value(t, st.dec.pins[0], dec.Pin{serial = 3, dim = 7})
	testing.expect_value(t, st.failures, u64(1))
	testing.expect_value(t, c.busy, 0)
}

// Cell release ownership: only an occupied nonzero cookie reaches the
// provider, exactly once; clearing is idempotent afterwards.
@(test)
test_release_cell_and_reset :: proc(t: ^testing.T) {
	st: Storage
	counter: Test_Release_Counter
	st.pool = Pool{user = &counter, make = test_pool_make, release = test_counting_release}
	st.banks[0].cells[4] = Cell{occupied = true, lease = Lease{cookie = 77}, pixels = {10, 10}, bytes = 400}
	release_cell(&st, 0, 4)
	testing.expect_value(t, counter.calls, 1)
	testing.expect_value(t, counter.last_cookie, u64(77))
	testing.expect(t, st.banks[0].cells[4] == Cell{})
	release_cell(&st, 0, 4)
	testing.expect_value(t, counter.calls, 1)
	st.banks[0].cells[5] = Cell{occupied = true, lease = Lease{cookie = 0}, pixels = {1, 1}}
	release_cell(&st, 0, 5)
	testing.expect_value(t, counter.calls, 1)
	testing.expect(t, st.banks[0].cells[5] == Cell{})
	st.banks[1].cells[0] = Cell{occupied = false, lease = Lease{cookie = 99}}
	release_cell(&st, 1, 0)
	testing.expect_value(t, counter.calls, 1)
	testing.expect(t, st.banks[1].cells[0] == Cell{})
	// reset_reservation clears the journal but never the cells.
	b := &st.banks[0]
	b.cells[2] = Cell{occupied = true, lease = Lease{cookie = 5}, pixels = {8, 8}, bytes = 256, valid = true}
	b.frame_count = 2
	b.frames[0] = Rich_Rec{present = true}
	b.frames[1] = Rich_Rec{present = true, submitted = true}
	b.cmd = nil
	b.target = nil
	b.extent = {320, 240}
	b.raster_entered = true
	b.proj_retained = true
	b.cancel_done = true
	b.submitted_done = true
	b.terminal_done = true
	b.terminal_error = true
	b.quarantine = true
	b.plan = make([]Plan_Entry, 2, context.allocator)
	defer delete(b.plan)
	b.plan[0] = Plan_Entry{hit_cell = 3}
	b.plan_count = 1
	reset_reservation(b)
	testing.expect_value(t, b.frame_count, 0)
	testing.expect(t, b.frames[0] == Rich_Rec{} && b.frames[1] == Rich_Rec{})
	testing.expect(t, b.extent == [2]int{} && !b.raster_entered && !b.proj_retained)
	testing.expect(t, !b.cancel_done && !b.submitted_done && !b.terminal_done && !b.terminal_error && !b.quarantine)
	testing.expect_value(t, b.plan_count, 0)
	testing.expect_value(t, len(b.plan), 2)
	testing.expect(t, b.cells[2].occupied && b.cells[2].lease.cookie == 5 && b.cells[2].valid)
}

// publish_plan tags the promoted miss cell and retires the obsolete
// same-content alternate size through the provider, exactly once,
// leaving different-generation cells untouched.
@(test)
test_publish_plan_retires_alternate :: proc(t: ^testing.T) {
	st: Storage
	counter: Test_Release_Counter
	st.pool = Pool{user = &counter, make = test_pool_make, release = test_counting_release}
	b := &st.banks[0]
	b.cells[1] = Cell{occupied = true, lease = Lease{cookie = 56}, pixels = {20, 20}, bytes = 1600}
	b.cells[2] = Cell{occupied = true, lease = Lease{cookie = 55}, pixels = {10, 10}, bytes = 400, valid = true, epoch = 3, serial = 9, generation = 4, logical = {10, 10}, dpi = 2}
	b.cells[3] = Cell{occupied = true, lease = Lease{cookie = 57}, pixels = {10, 10}, bytes = 400, valid = true, epoch = 3, serial = 9, generation = 5, logical = {10, 10}, dpi = 2}
	b.plan = make([]Plan_Entry, 1, context.allocator)
	defer delete(b.plan)
	b.plan[0] = Plan_Entry{key = se.Key{epoch = 3, serial = 9}, generation = 4, logical = {10, 10}, dpi = 2, desired = {20, 20}, hit_cell = 1, is_miss = true}
	b.plan_count = 1
	publish_plan(&st, 0, b)
	testing.expect(t, b.cells[1].valid && b.cells[1].epoch == 3 && b.cells[1].serial == 9)
	testing.expect_value(t, b.cells[1].generation, u64(4))
	testing.expect(t, b.cells[1].logical == [2]f64{10, 10} && b.cells[1].dpi == 2)
	testing.expect(t, b.cells[2] == Cell{})
	testing.expect_value(t, counter.calls, 1)
	testing.expect_value(t, counter.last_cookie, u64(55))
	testing.expect_value(t, st.evictions, u64(1))
	testing.expect(t, b.cells[3].occupied && b.cells[3].valid && b.cells[3].generation == 5)
}

// alloc_cell reuse order: unselected invalid exact-size storage is
// reused in place (selected cells skipped); under pressure an
// unselected valid exact-size cell is invalidated and reused in
// place; a fully selected bank refuses without evicting. A zero
// raster cost also refuses.
@(test)
test_alloc_cell_eviction :: proc(t: ^testing.T) {
	st: Storage
	counter: Test_Release_Counter
	st.pool = Pool{user = &counter, make = test_pool_make, release = test_counting_release}
	ci, creused, ok := alloc_cell(&st, 0, {10, 10})
	testing.expect(t, ok && !creused && ci == 0 && st.banks[0].cells[0].occupied && st.banks[0].cells[0].bytes == 400)
	ci1, c1reused, ok1 := alloc_cell(&st, 0, {1, 1})
	testing.expect(t, ok1 && !c1reused && ci1 == 1 && st.banks[0].cells[1].bytes == 4)
	zbad, zdeused, zok := alloc_cell(&st, 0, {0, 10})
	testing.expect(t, !zok && !zdeused && zbad == -1)
	obad, odeused, ook := alloc_cell(&st, 0, {4097, 1})
	testing.expect(t, !ook && !odeused && obad == -1)
	// Full by count: fill every cell invalid with distinct cookies.
	// The lowest invalid exact-size cell is reused in place: its
	// lease is kept, nothing is released, no eviction is counted.
	for i in 0 ..< 32 {
		st.banks[0].cells[i] = Cell{occupied = true, lease = Lease{cookie = u64(i + 1)}, pixels = {1, 1}, bytes = 4}
	}
	ev, evreused, eok := alloc_cell(&st, 0, {1, 1})
	testing.expect(t, eok && evreused && ev == 0 && counter.calls == 0)
	testing.expect_value(t, st.evictions, u64(0))
	testing.expect(t, st.banks[0].cells[0].occupied && st.banks[0].cells[0].lease.cookie == 1 && !st.banks[0].cells[0].valid)
	// Selected invalid cell 0 is skipped; cell 1 is the victim.
	st2: Storage
	c2: Test_Release_Counter
	st2.pool = Pool{user = &c2, make = test_pool_make, release = test_counting_release}
	for i in 0 ..< 32 {
		st2.banks[0].cells[i] = Cell{occupied = true, lease = Lease{cookie = u64(50 + i)}, pixels = {1, 1}, bytes = 4}
	}
	st2.banks[0].plan = make([]Plan_Entry, 1, context.allocator)
	defer delete(st2.banks[0].plan)
	st2.banks[0].plan[0] = Plan_Entry{hit_cell = 0}
	st2.banks[0].plan_count = 1
	ev2, ev2reused, eok2 := alloc_cell(&st2, 0, {1, 1})
	testing.expect(t, eok2 && ev2reused && ev2 == 1 && c2.calls == 0 && st2.evictions == 0)
	testing.expect(t, st2.banks[0].cells[0].occupied && st2.banks[0].cells[0].lease.cookie == 50)
	testing.expect(t, st2.banks[0].cells[1].occupied && st2.banks[0].cells[1].lease.cookie == 51)
	// All valid and every cell selected by the plan: refuse, no eviction.
	st3: Storage
	c3: Test_Release_Counter
	st3.pool = Pool{user = &c3, make = test_pool_make, release = test_counting_release}
	for i in 0 ..< 32 {
		st3.banks[0].cells[i] = Cell{occupied = true, valid = true, lease = Lease{cookie = u64(90 + i)}, pixels = {1, 1}, bytes = 4}
	}
	st3.banks[0].plan = make([]Plan_Entry, 32, context.allocator)
	defer delete(st3.banks[0].plan)
	for i in 0 ..< 32 {
		st3.banks[0].plan[i] = Plan_Entry{hit_cell = i}
	}
	st3.banks[0].plan_count = 32
	ev3, ev3reused, eok3 := alloc_cell(&st3, 0, {1, 1})
	testing.expect(t, !eok3 && !ev3reused && ev3 == -1 && c3.calls == 0 && st3.evictions == 0)
	// Full of valid cells, nothing selected: the lowest valid
	// exact-size cell is invalidated and reused in place under
	// pressure (lease kept, one eviction, no release).
	st3.banks[0].plan_count = 0
	ev4, ev4reused, eok4 := alloc_cell(&st3, 0, {1, 1})
	testing.expect(t, eok4 && ev4reused && ev4 == 0 && c3.calls == 0)
	testing.expect_value(t, st3.evictions, u64(1))
	testing.expect(t, st3.banks[0].cells[0].occupied && !st3.banks[0].cells[0].valid && st3.banks[0].cells[0].lease.cookie == 90)
	testing.expect(t, st3.banks[0].cells[1].occupied && st3.banks[0].cells[1].valid && st3.banks[0].cells[1].lease.cookie == 91)
	// Full by bytes (two max cells) with the count below the ceiling.
	st4: Storage
	c4: Test_Release_Counter
	st4.pool = Pool{user = &c4, make = test_pool_make, release = test_counting_release}
	st4.banks[0].cells[0] = Cell{occupied = true, lease = Lease{cookie = 7}, pixels = {4096, 4096}, bytes = 67108864}
	st4.banks[0].cells[1] = Cell{occupied = true, valid = true, lease = Lease{cookie = 8}, pixels = {4096, 4096}, bytes = 67108864}
	ev5, ev5reused, eok5 := alloc_cell(&st4, 0, {1, 1})
	testing.expect(t, eok5 && !ev5reused && ev5 == 0 && c4.calls == 1 && c4.last_cookie == 7)
	testing.expect(t, st4.banks[0].cells[1].occupied && st4.banks[0].cells[1].valid)
}

// snapshot_stats mirrors slots, bank usage, per-frame activity, and
// every cumulative counter exactly; the submitted gauge counts both
// phase-4 slots while the stored peak is preserved, not recomputed.
@(test)
test_snapshot_stats_mirror :: proc(t: ^testing.T) {
	st: Storage
	st.dec.slots[0] = dec.Slot{phase = 4, gen = 7, extent = 11}
	st.dec.slots[1] = dec.Slot{phase = 4, gen = 9, extent = 12}
	st.banks[0].extent = {320, 240}
	st.banks[1].extent = {640, 480}
	st.banks[0].cells[0] = Cell{occupied = true, bytes = 100}
	st.banks[0].cells[1] = Cell{occupied = false, bytes = 999}
	st.banks[0].cells[2] = Cell{occupied = true, bytes = 50}
	st.banks[1].cells[5] = Cell{occupied = true, bytes = 400}
	b0 := &st.banks[0]
	b0.frame_count = 4
	b0.frames[0] = Rich_Rec{present = true, submitted = true}
	b0.frames[1] = Rich_Rec{present = true, submitted = true, completed = true}
	b0.frames[2] = Rich_Rec{present = true}
	b0.frames[3] = Rich_Rec{present = true, submitted = true, aborted = true}
	st.banks[1].frame_count = 1
	st.banks[1].frames[0] = Rich_Rec{present = true, submitted = true, completed = true}
	st.submitted_count = 5
	st.submitted_peak = 2
	st.cache_hits = 3
	st.raster_encodes = 4
	st.evictions = 6
	st.failures = 7
	st.overflow = true
	s := snapshot_stats(&st)
	testing.expect(t, s.phase == [2]int{4, 4} && s.gen == [2]u64{7, 9})
	testing.expect(t, s.extent == [2][2]int{{320, 240}, {640, 480}})
	testing.expect(t, s.live_leases == [2]int{2, 1} && s.lease_bytes == [2]u64{150, 400})
	// Active: frames 0 and 2. Submitted tokens: frames 0 and 3
	// (the snapshot predicate ignores aborted, unlike open count).
	testing.expect(t, s.active_frames == [2]int{2, 0} && s.submitted_tokens == [2]int{2, 0})
	testing.expect_value(t, s.submitted_current, u64(2))
	testing.expect_value(t, s.submitted_count, u64(5))
	testing.expect_value(t, s.submitted_peak, u64(2))
	testing.expect_value(t, s.cache_hits, u64(3))
	testing.expect_value(t, s.raster_encodes, u64(4))
	testing.expect_value(t, s.evictions, u64(6))
	testing.expect_value(t, s.failures, u64(7))
	testing.expect(t, s.overflow)
}

// bindings_of is nil for a nil host and for a host without storage,
// and otherwise returns the host binding slice itself. host_fail
// preserves domain/original/key/index, reads the subordinate panel
// error only for Panel_Error, and tolerates a nil host there.
@(test)
test_bindings_and_host_fail :: proc(t: ^testing.T) {
	testing.expect(t, bindings_of(nil) == nil)
	empty_host: se.Host
	testing.expect(t, bindings_of(&empty_host) == nil)
	hst: se.Storage
	hst.bindings = make([]se.Binding, 2, context.allocator)
	defer delete(hst.bindings)
	hst.bindings[0].serial = 11
	hst.bindings[1].serial = 22
	hst.panel_err = .GPU
	host := se.Host{st = &hst}
	got := bindings_of(&host)
	testing.expect(t, len(got) == 2 && got[0].serial == 11 && got[1].serial == 22)
	key := se.Key{epoch = 4, serial = 9}
	r := host_fail(&host, .Panel_Error, key, 3)
	testing.expect(t, r.status == .Host_Error && r.domain == .Host)
	testing.expect_value(t, r.original, u64(se.Status.Panel_Error))
	testing.expect(t, r.key == key && r.index == 3 && r.has_index)
	testing.expect_value(t, r.panel_error, re.Error.GPU)
	r2 := host_fail(&host, .Stale_Frame, key, -1)
	testing.expect_value(t, r2.original, u64(se.Status.Stale_Frame))
	testing.expect_value(t, r2.panel_error, re.Error.None)
	testing.expect(t, r2.index == -1 && r2.has_index)
	r3 := host_fail(nil, .Panel_Error, key, 0)
	testing.expect_value(t, r3.panel_error, re.Error.None)
	testing.expect_value(t, r3.original, u64(se.Status.Panel_Error))
}

// discard_encode moves a reserved slot to discard-only with its pin
// retained and one failure counted; a stale token instead leaves the
// slot and pin untouched while still flagging discard and failing.
@(test)
test_discard_encode_and_legal_pin :: proc(t: ^testing.T) {
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 3, extent = 7}
	st.dec.pins[0] = dec.Pin{serial = 3, dim = 7}
	tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
	r := discard_encode(&st, tk, fail_result(.Invalid))
	testing.expect_value(t, r.status, Status.Invalid)
	testing.expect(t, r.discard_required)
	testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 3, gen = 3, extent = 7})
	testing.expect_value(t, st.dec.pins[0], dec.Pin{serial = 3, dim = 7})
	testing.expect_value(t, st.failures, u64(1))
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 3, extent = 7}
	st.dec.pins[0] = dec.Pin{serial = 3, dim = 7}
	stale_tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 9}
	r2 := discard_encode(&st, stale_tk, fail_result(.Device))
	testing.expect_value(t, r2.status, Status.Device)
	testing.expect(t, r2.discard_required)
	testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 1, gen = 3, extent = 7})
	testing.expect_value(t, st.dec.pins[0], dec.Pin{serial = 3, dim = 7})
	testing.expect_value(t, st.failures, u64(1))
	// Legal-predicate counterexample: a hand-crafted idle slot still
	// carrying a pin makes the closing drain illegal, clears the
	// slots, and leaves the other slot's pin in the ledger.
	s := dec.fresh(4)
	s.pins[0] = dec.Pin{serial = 9, dim = 3}
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 1}), dec.Code.Ok)
	testing.expect(t, !s.live && !s.legal && s.slots == [2]dec.Slot{})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 9, dim = 3})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, s.status, dec.Code.Ok)
}

Test_Track_Alloc :: struct {
	backing:     mem.Allocator,
	outstanding: int,
	allocs:      int,
	frees:       int,
}

test_track_alloc_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size: int, alignment: int, old_ptr: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	ta := (^Test_Track_Alloc)(data)
	if mode == .Alloc && old_ptr == nil {
		out, err := ta.backing.procedure(ta.backing.data, mode, size, alignment, old_ptr, old_size, loc)
		if err == nil {
			ta.outstanding += size
			ta.allocs += 1
		}
		return out, err
	}
	if mode == .Free && old_ptr != nil {
		ta.outstanding -= old_size
		ta.frees += 1
	}
	return ta.backing.procedure(ta.backing.data, mode, size, alignment, old_ptr, old_size, loc)
}

// free_storage_buffers returns every owned buffer (the eight storage
// slices plus both bank plans) to the storage allocator exactly
// once, and is a no-op on an all-nil storage.
@(test)
test_free_storage_buffers :: proc(t: ^testing.T) {
	ta := Test_Track_Alloc{backing = context.allocator}
	a := mem.Allocator{procedure = test_track_alloc_proc, data = &ta}
	st: Storage
	st.allocator = a
	st.records, _ = alloc_buf(space.Plane_Record, 2, a)
	st.handles, _ = alloc_buf(space.Handle, 3, a)
	st.spans, _ = alloc_buf(space.Connector_Span, 1, a)
	st.work, _ = alloc_buf(se.Work_Item, 2, a)
	st.proj_planes, _ = alloc_buf(proj.Plane, 1, a)
	st.proj_segs, _ = alloc_buf(proj.Segment, 2, a)
	st.geom_planes, _ = alloc_buf([4][4]f32, 1, a)
	st.rasterized, _ = alloc_buf(se.Key, 2, a)
	st.banks[0].plan, _ = alloc_buf(Plan_Entry, 2, a)
	st.banks[1].plan, _ = alloc_buf(Plan_Entry, 1, a)
	testing.expect(t, ta.outstanding > 0 && ta.allocs == 10)
	free_storage_buffers(&st)
	testing.expect_value(t, ta.outstanding, 0)
	testing.expect_value(t, ta.allocs, 10)
	testing.expect_value(t, ta.frees, 10)
	empty: Storage
	empty.allocator = a
	free_storage_buffers(&empty)
	testing.expect_value(t, ta.allocs, 10)
	testing.expect_value(t, ta.outstanding, 0)
}

// More hand-derived numerical counterexamples: mixed-sign w rejects,
// a zero w makes triangle area nonfinite, zero body insets reproduce
// the homogeneous corners exactly, fractions past 1 reject, and the
// perspective right/bottom body corners match the hom-clip lerp.
@(test)
test_numerical_more_counterexamples :: proc(t: ^testing.T) {
	mixed := [4][4]f64{{0, 0, 0, 1}, {0, 0, 0, -1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, ok_mixed := divide_prim(mixed)
	testing.expect(t, !ok_mixed)
	testing.expect(t, !triangle_ok({1, 0, 0, 0}, {0, 0, 0, 1}, {0, 1, 0, 1}))
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	plane := space.Plane{width = 160, height = 100}
	no_inset := se.Body{units = 1}
	clients := [4]space.Vec2{{60, 80}, {200, 80}, {200, 180}, {60, 180}}
	corners, ok := plane_body_corners(ocam, vp, plane, no_inset, clients, {120, 120, 120, 120})
	testing.expect(t, ok)
	testing.expect(t, near_f64(corners[0][0], -0.75, 1e-12))
	testing.expect(t, near_f64(corners[0][1], 1.0 / 2.4, 1e-12))
	testing.expect(t, near_f64(corners[1][0], 0.125, 1e-12))
	testing.expect(t, near_f64(corners[2][1], -1.0 / 2.4, 1e-12))
	testing.expect(t, near_f64(corners[0][2], 119.0 / 499.0, 1e-12))
	over_u := no_inset
	over_u.left = 170
	_, bad_u := plane_body_corners(ocam, vp, plane, over_u, clients, {120, 120, 120, 120})
	testing.expect(t, !bad_u)
	over_v := no_inset
	over_v.top = 101
	_, bad_v := plane_body_corners(ocam, vp, plane, over_v, clients, {120, 120, 120, 120})
	testing.expect(t, !bad_v)
	pcam := space.Camera{projection = .Perspective, near = 1, far = 500, distance = 120, fov_deg = 90}
	body := se.Body{left = 10, top = 10, right = 10, bottom = 10, units = 1}
	pc, ok_pc := plane_body_corners(pcam, vp, plane, body, clients, {10, 20, 20, 10})
	testing.expect(t, ok_pc)
	// TL hom x = -0.75*10 = -7.5, TR hom x = 0.125*20 = 2.5; the
	// homogeneous vectors lerp at u=15/16 before division: 1.875.
	// Hom z lerps likewise: 4500/499 -> 9500/499.
	testing.expect(t, near_f64(pc[1][0], 1.875, 1e-9))
	testing.expect(t, near_f64(pc[2][0], 1.875, 1e-9))
	testing.expect(t, near_f64(pc[3][0], -6.875, 1e-9))
	testing.expect(t, near_f64(pc[0][2], 4812.5 / 499.0, 1e-9))
	testing.expect(t, near_f64(pc[1][2], 9187.5 / 499.0, 1e-9))
}

// Legal-predicate counterexamples and out-of-domain evidence through
// the pure reducer: acquiring over a stray pin is legal=false with
// the pin replaced; obs values other than 0/2 are success everywhere
// except poll obs=2; a bad index is Stale with legality untouched;
// book reports the accumulated usage at the failing entry.
@(test)
test_decisions_legal_counterexamples :: proc(t: ^testing.T) {
	s := dec.fresh(4)
	s.pins[0] = dec.Pin{serial = 9, dim = 3}
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 5, obs = 1}), dec.Code.Ok)
	testing.expect(t, !s.legal && s.live)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = 1, extent = 5})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 5})
	// Bad index: Stale, status recorded, slots and legality untouched.
	s2 := dec.fresh(4)
	testing.expect_value(t, dec.apply(&s2, dec.Event{op = 0, idx = 0, dim = 1, obs = 1}), dec.Code.Ok)
	before := s2.slots
	testing.expect_value(t, dec.apply(&s2, dec.Event{op = 1, idx = 5, token = 1, obs = 1}), dec.Code.Stale)
	testing.expect_value(t, s2.status, dec.Code.Stale)
	testing.expect(t, s2.legal && s2.slots == before)
	// Out-of-domain obs behaves as success except poll obs==2.
	idle := [2]dec.Slot{}
	reserved := [2]dec.Slot{dec.Slot{phase = 1, gen = 2, extent = 9}, {}}
	encoded := [2]dec.Slot{dec.Slot{phase = 2, gen = 2, extent = 9}, {}}
	submitted := [2]dec.Slot{dec.Slot{phase = 4, gen = 2, extent = 9}, {}}
	testing.expect_value(t, dec.result(idle, true, dec.Event{op = 0, idx = 0, dim = 1, obs = 3}, 4), dec.Code.Ok)
	testing.expect_value(t, dec.result(idle, true, dec.Event{op = 0, idx = 0, dim = 1, obs = -1}, 4), dec.Code.Ok)
	testing.expect_value(t, dec.result(reserved, true, dec.Event{op = 1, idx = 0, token = 2, obs = 99}, 4), dec.Code.Ok)
	testing.expect_value(t, dec.result(reserved, true, dec.Event{op = 2, idx = 0, token = 2, obs = 7}, 4), dec.Code.Ok)
	testing.expect_value(t, dec.result(encoded, true, dec.Event{op = 3, idx = 0, token = 2, obs = -5}, 4), dec.Code.Ok)
	testing.expect_value(t, dec.result(submitted, true, dec.Event{op = 4, idx = 0, token = 2, obs = 3}, 4), dec.Code.Ok)
	// Token zero never matches, even against a generation-zero slot.
	for op in ([3]int{1, 3, 4}) {
		testing.expect_value(t, dec.result(idle, true, dec.Event{op = op, idx = 0, token = 0, obs = 1}, 4), dec.Code.Stale)
	}
	// advance: poll Ok and drain Ok both land on the idle default.
	slot := dec.Slot{phase = 4, gen = 2, extent = 9}
	testing.expect_value(t, dec.advance(slot, dec.Event{op = 4, token = 2, obs = 1}, .Ok), dec.Slot{phase = 0, gen = 2, extent = 9})
	testing.expect_value(t, dec.advance(slot, dec.Event{op = 5}, .Ok), dec.Slot{phase = 0, gen = 2, extent = 9})
	// book fails at the invalid entry and returns what accumulated.
	u, ok := dec.book([][2]int{{1, 1}, {0, 1}, {1, 1}})
	testing.expect(t, !ok && u == dec.Usage{count = 1, bytes = 4})
	u33, ok33 := dec.book([][2]int{{4096, 4096}, {4096, 4096}, {0, 1}})
	testing.expect(t, !ok33 && u33 == dec.Usage{count = 2, bytes = 134217728})
	// A fresh ceiling-0 state drains immediately and legally.
	z := dec.fresh(0)
	testing.expect_value(t, dec.apply(&z, dec.Event{op = 5, idx = 0}), dec.Code.Ok)
	testing.expect(t, !z.live && z.legal)
}

// Exact f32 bit-pattern edges and hand-derived numerical rejects not
// covered by the earlier suites.
@(test)
test_numerical_bit_edges :: proc(t: ^testing.T) {
	// Largest subnormal flushes; smallest normal and infinities pass
	// through flush unchanged (finite32 is the separate gate).
	testing.expect(t, is_subnormal32(transmute(f32)u32(0x007fffff)))
	testing.expect_value(t, transmute(u32)flush_f32(transmute(f32)u32(0x007fffff)), u32(0))
	testing.expect(t, is_subnormal32(transmute(f32)u32(0x807fffff)))
	testing.expect_value(t, transmute(u32)flush_f32(transmute(f32)u32(0x807fffff)), u32(0))
	testing.expect(t, !is_subnormal32(transmute(f32)u32(0x00800000)))
	testing.expect_value(t, transmute(u32)flush_f32(transmute(f32)u32(0x00800000)), u32(0x00800000))
	testing.expect(t, !is_subnormal32(transmute(f32)u32(0x7f800000)))
	testing.expect_value(t, transmute(u32)flush_f32(transmute(f32)u32(0x7f800000)), u32(0x7f800000))
	testing.expect(t, !is_subnormal32(transmute(f32)u32(0x7fc00000)))
	testing.expect(t, finite32(transmute(f32)u32(0x00800000)))
	testing.expect(t, !finite32(transmute(f32)u32(0x7f800000)))
	// divide_ok_f32: overflow to inf, f64-to-f32 underflow, subnormal,
	// negative zero accepted as positive zero.
	fv, fvok := divide_ok_f32(1e40)
	testing.expect(t, !fvok && fv == 0)
	tiny := 1.0
	for _ in 0 ..< 1074 {
		tiny *= 0.5
	}
	_, tok := divide_ok_f32(tiny)
	testing.expect(t, !tok)
	_, sok := divide_ok_f32(1e-40)
	testing.expect(t, !sok)
	zv, zok := divide_ok_f32(-0.0)
	testing.expect(t, zok && transmute(u32)zv == u32(0))
	dv65536, dv65536_ok := divide_ok_f32(65536)
	testing.expect(t, dv65536_ok)
	testing.expect_value(t, transmute(u32)dv65536, transmute(u32)f32(65536))
	_, nok := divide_ok_f32(math.nan_f64())
	testing.expect(t, !nok)
	_, iok := divide_ok_f32(math.inf_f64(-1))
	testing.expect(t, !iok)
	// Negative-zero red premultiplies to positive zero bits; a nonzero
	// subnormal alpha clears every channel including itself.
	nz, nzok := premultiply_rgba({-0.0, 0, 0, 1})
	testing.expect(t, nzok && transmute(u32)nz[0] == u32(0) && nz[3] == 1)
	sa, saok := premultiply_rgba({1, 1, 1, 1e-40})
	testing.expect(t, saok)
	for v in sa {
		testing.expect_value(t, transmute(u32)v, u32(0))
	}
	// desired_axis: underflowing product and each malformed factor.
	_, u1 := desired_axis(1e-300, 1e-300, 1, 1)
	testing.expect_value(t, u1, Status.Invalid)
	_, u2 := desired_axis(1, 1, 1, 0)
	testing.expect_value(t, u2, Status.Invalid)
	_, u3 := desired_axis(140, 2, -0.5, 2)
	testing.expect_value(t, u3, Status.Invalid)
	_, u4 := desired_axis(math.inf_f64(1), 1, 1, 1)
	testing.expect_value(t, u4, Status.Invalid)
	_, u5 := desired_axis(140, math.inf_f64(1), 1, 1)
	testing.expect_value(t, u5, Status.Invalid)
	px6, st6 := desired_axis(0.5, 3, 1, 1)
	testing.expect(t, px6 == 2 && st6 == .Ok)
	// clip_shape_ok rejects each edge outside i32 range on its own.
	huge := int(i64(max(i32)) + 1)
	tiny_i := int(i64(min(i32)) - 1)
	testing.expect(t, !clip_shape_ok(gpu.Pixel_Box{left = 0, top = huge, right = 1, bottom = huge + 1}))
	testing.expect(t, !clip_shape_ok(gpu.Pixel_Box{left = 0, top = tiny_i, right = 1, bottom = 0}))
	testing.expect(t, !clip_shape_ok(gpu.Pixel_Box{left = 0, top = 0, right = huge, bottom = 1}))
	testing.expect(t, clip_shape_ok(gpu.Pixel_Box{left = tiny_i + 1, top = 0, right = 1, bottom = 1}))
	// clip_intersect across the full i32 range, a one-pixel corner
	// box, and an inverted box wholly inside the target.
	full, fok := clip_intersect(gpu.Pixel_Box{left = int(i64(min(i32))), top = int(i64(min(i32))), right = huge - 1, bottom = huge - 1}, {320, 240})
	testing.expect(t, fok && full == gpu.Pixel_Box{left = 0, top = 0, right = 320, bottom = 240})
	corner, cok := clip_intersect(gpu.Pixel_Box{left = 319, top = 239, right = 320, bottom = 240}, {320, 240})
	testing.expect(t, cok && corner == gpu.Pixel_Box{left = 319, top = 239, right = 320, bottom = 240})
	_, iok2 := clip_intersect(gpu.Pixel_Box{left = 100, top = 100, right = 50, bottom = 200}, {320, 240})
	testing.expect(t, !iok2)
	// lerp4 extrapolates outside [0,1] and refuses nonfinite t.
	e2, eok2 := lerp4({0, 10, -5, 2}, {10, -10, 5, 6}, 2)
	testing.expect(t, eok2 && e2 == [4]f64{20, -30, 15, 10})
	en, eokn := lerp4({0, 10, -5, 2}, {10, -10, 5, 6}, -0.5)
	testing.expect(t, eokn && en == [4]f64{-5, 20, -10, 0})
	_, eok3 := lerp4({0, 0, 0, 0}, {1, 1, 1, 1}, math.inf_f64(1))
	testing.expect(t, !eok3)
	// hom_clip: NaN origin rejects; perspective depth 0 is accepted
	// with w=0 and z=-500/499; orthographic depth past far passes.
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	pcam := space.Camera{projection = .Perspective, near = 1, far = 500, distance = 120, fov_deg = 90}
	bad_org := vp
	bad_org.origin.x = math.nan_f64()
	_, b1 := hom_clip(ocam, bad_org, {0, 0}, 10)
	testing.expect(t, !b1)
	p0, pok0 := hom_clip(pcam, vp, {180, 130}, 0)
	testing.expect(t, pok0 && p0[3] == 0 && p0[0] == 0 && p0[1] == 0)
	testing.expect(t, near_f64(p0[2], -500.0 / 499.0, 1e-12))
	past, pok_p := hom_clip(ocam, vp, {180, 130}, 600)
	testing.expect(t, pok_p && near_f64(past[2], 599.0 / 499.0, 1e-12))
	// Asymmetric body: u in {1/16, 13/16}, v in {0, 3/4} by hand.
	plane := space.Plane{width = 160, height = 100}
	asym := se.Body{left = 10, top = 0, right = 30, bottom = 25, units = 1}
	clients := [4]space.Vec2{{60, 80}, {200, 80}, {200, 180}, {60, 180}}
	ac, aok := plane_body_corners(ocam, vp, plane, asym, clients, {120, 120, 120, 120})
	testing.expect(t, aok)
	testing.expect(t, near_f64(ac[0][1], 1.0 / 2.4, 1e-12))
	testing.expect(t, near_f64(ac[1][0], -0.0390625, 1e-12))
	testing.expect(t, near_f64(ac[2][1], -0.5 / 2.4, 1e-12))
	// Fractions both inside [0,1] but crossed still reject, as do a
	// NaN depth in any corner and a zero plane height.
	crossed := asym
	crossed.left = 100
	crossed.right = 100
	_, cbad := plane_body_corners(ocam, vp, plane, crossed, clients, {120, 120, 120, 120})
	testing.expect(t, !cbad)
	_, dbad := plane_body_corners(ocam, vp, plane, asym, clients, {120, 120, math.nan_f64(), 120})
	testing.expect(t, !dbad)
	flat_h := plane
	flat_h.height = 0
	_, hbad := plane_body_corners(ocam, vp, flat_h, asym, clients, {120, 120, 120, 120})
	testing.expect(t, !hbad)
	// Sliver skip ignores z and homogeneous scale; divide bounds on
	// the y axis mirror the x/z cases.
	testing.expect(t, segment_sliver_skip({1, 2, 99, 1}, {2, 4, -5, 2}))
	y_over := [4][4]f64{{0, -65537, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, yok := divide_prim(y_over)
	testing.expect(t, !yok)
	y_edge := [4][4]f64{{0, -65536, 65536, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, yeok := divide_prim(y_edge)
	testing.expect(t, yeok)
}

// Ownership edges: saturating-add boundaries, lifetime monotonicity,
// zero-serial join, plan-count gating, unoccupied alias blindness,
// fold_plan zero sizes, exact-fit and multi-eviction alloc_cell,
// token clearing in reset_reservation, and a fail allocator armed
// past the last allocation site.
@(test)
test_ownership_edges_more :: proc(t: ^testing.T) {
	st_sat: Storage
	cmax: u64 = max(u64)
	sat_add(&st_sat, &cmax, 0)
	testing.expect(t, cmax == max(u64) && !st_sat.overflow)
	czero: u64 = 0
	sat_add(&st_sat, &czero, max(u64))
	testing.expect(t, czero == max(u64) && !st_sat.overflow)
	sat_add(&st_sat, &czero, max(u64))
	testing.expect(t, czero == max(u64) && st_sat.overflow)
	prev, pok := issue_lifetime()
	testing.expect(t, pok && prev >= 1)
	for _ in 0 ..< 64 {
		next_id, nok := issue_lifetime()
		testing.expect(t, nok && next_id > prev)
		prev = next_id
	}
	testing.expect_value(t, extent_code({8192, 1}), u64(134217729))
	bindings := make([]se.Binding, 3, context.allocator)
	defer delete(bindings)
	bindings[0] = se.Binding{occupied = true, serial = 0}
	bindings[1] = se.Binding{occupied = true, serial = 0}
	bindings[2] = se.Binding{occupied = true, serial = 5}
	zidx, zn := find_serial(bindings, 0)
	testing.expect(t, zidx == 1 && zn == 2)
	empty_bank: Bank
	testing.expect(t, bank_usage(&empty_bank) == dec.Usage{})
	empty_bank.frames[0] = Rich_Rec{present = true}
	testing.expect_value(t, open_frame_count(&empty_bank), 0)
	empty_bank.plan = make([]Plan_Entry, 1, context.allocator)
	defer delete(empty_bank.plan)
	empty_bank.plan[0] = Plan_Entry{hit_cell = 3}
	testing.expect(t, !cell_selected(&empty_bank, 3))
	testing.expect(t, fold_plan(&empty_bank))
	empty_bank.plan_count = 1
	testing.expect(t, !fold_plan(&empty_bank))
	empty_bank.plan[0] = Plan_Entry{is_miss = true, desired = {0, 0}}
	testing.expect(t, !fold_plan(&empty_bank))
	empty_bank.plan[0] = Plan_Entry{is_miss = true, desired = {1, 1}}
	testing.expect(t, fold_plan(&empty_bank))
	st_alias: Storage
	// Identity-only dummies, as in test_bank_helpers: gpu.Texture is
	// zero-size so new() yields nil, and never-read stack values may
	// share one slot at -o:speed; texture_alias never dereferences.
	ta1 := (^gpu.Texture)(uintptr(0x10))
	ta2 := (^gpu.Texture)(uintptr(0x20))
	testing.expect(t, ta1 != nil && ta2 != nil)
	testing.expect(t, ta1 != ta2)
	st_alias.banks[0].cells[0] = Cell{occupied = false, lease = Lease{cookie = 77, texture = ta1}}
	testing.expect(t, !live_cookie_dup(&st_alias, 77, 1, 1))
	testing.expect(t, !texture_alias(&st_alias, ta1, ta2, 1, 1))
	testing.expect(t, texture_alias(&st_alias, nil, nil, 0, 0))
	// A byte-exact fit in a fresh slot needs no eviction (the
	// resident cell is a different size, so no exact reuse); an
	// exact-size invalid resident cell is reused in place with
	// its lease kept, no release and no eviction.
	st_fit: Storage
	cfit: Test_Release_Counter
	st_fit.pool = Pool{user = &cfit, make = test_pool_make, release = test_counting_release}
	st_fit.banks[0].cells[0] = Cell{occupied = true, lease = Lease{cookie = 7}, pixels = {4096, 4095}, bytes = 67108864}
	fci, fcireused, fok := alloc_cell(&st_fit, 0, {4096, 4096})
	testing.expect(t, fok && !fcireused && fci == 1 && cfit.calls == 0 && st_fit.evictions == 0)
	st_multi: Storage
	cmulti: Test_Release_Counter
	st_multi.pool = Pool{user = &cmulti, make = test_pool_make, release = test_counting_release}
	for i in 0 ..< 3 {
		st_multi.banks[0].cells[i] = Cell{occupied = true, lease = Lease{cookie = u64(11 + i)}, pixels = {4096, 4096}, bytes = 67108864}
	}
	mci, mcireused, mok := alloc_cell(&st_multi, 0, {4096, 4096})
	testing.expect(t, mok && mcireused && mci == 0 && cmulti.calls == 0)
	testing.expect_value(t, st_multi.evictions, u64(0))
	testing.expect(t, st_multi.banks[0].cells[0].occupied && st_multi.banks[0].cells[0].bytes == 67108864 && st_multi.banks[0].cells[0].lease.cookie == 11)
	testing.expect(t, st_multi.banks[0].cells[1].occupied && st_multi.banks[0].cells[1].lease.cookie == 12)
	testing.expect(t, st_multi.banks[0].cells[2].occupied && st_multi.banks[0].cells[2].lease.cookie == 13)
	// reset_reservation also clears the projected token and handles.
	rb: Bank
	var_cmd: gpu.Command
	var_tgt: gpu.Target
	rb.proj_token = proj.Token{pass_id = 3, slot = 1, gen = 9}
	rb.cmd = &var_cmd
	rb.target = &var_tgt
	reset_reservation(&rb)
	testing.expect(t, rb.proj_token == proj.Token{} && rb.cmd == nil && rb.target == nil)
	// A fail allocator armed past the final site never fires.
	fa := Test_Fail_Alloc{backing = context.allocator, fail_at = 99}
	fa_alloc := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
	fb1, fok1 := alloc_buf(u8, 8, fa_alloc)
	testing.expect(t, fok1)
	if fok1 {delete(fb1, fa_alloc)}
	fb2, fok2 := alloc_buf(u16, 4, fa_alloc)
	testing.expect(t, fok2)
	if fok2 {delete(fb2, fa_alloc)}
	testing.expect_value(t, fa.count, 2)
}

// Allocates the ten buffers init allocates, in init order and types,
// freeing each success immediately. Returns per-site success flags.
test_alloc_ten_buffers :: proc(a: mem.Allocator) -> [10]bool {
	oks: [10]bool
	b1, ok1 := alloc_buf(space.Plane_Record, 2, a)
	oks[0] = ok1
	if ok1 {delete(b1, a)}
	b2, ok2 := alloc_buf(space.Handle, 3, a)
	oks[1] = ok2
	if ok2 {delete(b2, a)}
	b3, ok3 := alloc_buf(space.Connector_Span, 1, a)
	oks[2] = ok3
	if ok3 {delete(b3, a)}
	b4, ok4 := alloc_buf(se.Work_Item, 2, a)
	oks[3] = ok4
	if ok4 {delete(b4, a)}
	b5, ok5 := alloc_buf(proj.Plane, 1, a)
	oks[4] = ok5
	if ok5 {delete(b5, a)}
	b6, ok6 := alloc_buf(proj.Segment, 2, a)
	oks[5] = ok6
	if ok6 {delete(b6, a)}
	b7, ok7 := alloc_buf([4][4]f32, 1, a)
	oks[6] = ok7
	if ok7 {delete(b7, a)}
	b8, ok8 := alloc_buf(se.Key, 2, a)
	oks[7] = ok8
	if ok8 {delete(b8, a)}
	b9, ok9 := alloc_buf(Plan_Entry, 2, a)
	oks[8] = ok9
	if ok9 {delete(b9, a)}
	b10, ok10 := alloc_buf(Plan_Entry, 1, a)
	oks[9] = ok10
	if ok10 {delete(b10, a)}
	return oks
}

// Allocation failure at every one of init's ten buffer sites (the
// earlier sweep covered only sites 1-3): the aimed site fails, the
// other nine succeed and are freed, and arming past the last site
// (11) never fires.
@(test)
test_alloc_sweep_ten_sites :: proc(t: ^testing.T) {
	for fail_at in 1 ..= 10 {
		fa := Test_Fail_Alloc{backing = context.allocator, fail_at = fail_at}
		a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
		oks := test_alloc_ten_buffers(a)
		succeeded := 0
		for i in 0 ..< 10 {
			testing.expect_value(t, oks[i], i + 1 != fail_at)
			if oks[i] {succeeded += 1}
		}
		testing.expect_value(t, succeeded, 9)
		testing.expect_value(t, fa.count, 10)
	}
	fa := Test_Fail_Alloc{backing = context.allocator, fail_at = 11}
	a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
	oks := test_alloc_ten_buffers(a)
	for ok_site in oks {
		testing.expect(t, ok_site)
	}
	testing.expect_value(t, fa.count, 10)
	// alloc_ok boundaries for the large composite types init guards.
	slim := max(int) / size_of(Storage)
	testing.expect(t, alloc_ok(Storage, slim) && !alloc_ok(Storage, slim + 1))
	plim := max(int) / size_of(Plan_Entry)
	testing.expect(t, alloc_ok(Plan_Entry, plim) && !alloc_ok(Plan_Entry, plim + 1))
	testing.expect(t, alloc_ok(Plan_Entry, 0))
	testing.expect(t, !alloc_ok(Plan_Entry, -1))
}

// More independent exact vectors: dyadic premultiply products, the
// uniform-tiny-w divide pass, scaled exact quotients, per-factor
// desired_axis rejects, hom_clip far/near corners, an invalid
// projection kind, and the remaining camera/viewport bounds.
@(test)
test_numerical_independent_vectors_more :: proc(t: ^testing.T) {
	out, ok := premultiply_rgba({0.75, 0.5, 0.25, 0.5})
	testing.expect(t, ok)
	testing.expect_value(t, transmute(u32)out[0], transmute(u32)f32(0.375))
	testing.expect_value(t, transmute(u32)out[1], transmute(u32)f32(0.25))
	testing.expect_value(t, transmute(u32)out[2], transmute(u32)f32(0.125))
	testing.expect_value(t, transmute(u32)out[3], transmute(u32)f32(0.5))
	out2, ok2 := premultiply_rgba({0.25, 0.5, 1, 0.25})
	testing.expect(t, ok2)
	testing.expect_value(t, transmute(u32)out2[0], transmute(u32)f32(0.0625))
	testing.expect_value(t, transmute(u32)out2[1], transmute(u32)f32(0.125))
	testing.expect_value(t, transmute(u32)out2[2], transmute(u32)f32(0.25))
	testing.expect_value(t, transmute(u32)out2[3], transmute(u32)f32(0.25))
	// Each channel position rejects out-of-range input on its own.
	_, bg := premultiply_rgba({0, -0.25, 0, 1})
	testing.expect(t, !bg)
	_, bb := premultiply_rgba({0, 0, 1.25, 1})
	testing.expect(t, !bb)
	_, ba := premultiply_rgba({0, 0, 0, -0.5})
	testing.expect(t, !ba)
	_, bn := premultiply_rgba({0, 0, 0, math.nan_f64()})
	testing.expect(t, !bn)
	// Dyadic grid invariant: premultiplied rgb never exceeds alpha,
	// and no output channel is subnormal or nonfinite.
	for ai in 0 ..= 8 {
		alpha := f64(ai) / 8
		for ri in 0 ..= 8 {
			red := f64(ri) / 8
			o, gok := premultiply_rgba({red, red, red, alpha})
			testing.expect(t, gok)
			for ch in o {
				testing.expect(t, finite32(ch) && !is_subnormal32(ch))
				testing.expect(t, f64(ch) <= f64(o[3]))
			}
		}
	}
	// Uniform tiny w normalizes to w=1: the bounds bind the quotient,
	// not the raw homogeneous components.
	tiny_w := [4][4]f64{{1e-40, 0, 0, 1e-40}, {0, 0, 0, 1e-40}, {0, 0, 0, 1e-40}, {0, 0, 0, 1e-40}}
	tw, twok := divide_prim(tiny_w)
	testing.expect(t, twok && tw[0][0] == 1 && tw[0][3] == 1)
	// Exact scaled quotient hitting the component bound on x and y.
	scaled := [4][4]f64{{131072, -131072, 65536, 2}, {0, 0, 0, 2}, {0, 0, 0, 2}, {0, 0, 0, 2}}
	sc, scok := divide_prim(scaled)
	testing.expect(t, scok && sc[0] == [4]f32{65536, -65536, 32768, 1})
	// desired_axis: exact products and per-factor rejects.
	px, ps := desired_axis(2.5, 2, 0.5, 3)
	testing.expect(t, px == 8 && ps == .Ok)
	px1, ps1 := desired_axis(0.25, 1, 1, 1)
	testing.expect(t, px1 == 1 && ps1 == .Ok)
	_, n1 := desired_axis(-1, 1, 1, 1)
	testing.expect_value(t, n1, Status.Invalid)
	_, n2 := desired_axis(1, 1, 1, -1)
	testing.expect_value(t, n2, Status.Invalid)
	_, n3 := desired_axis(1, 0, 1, 1)
	testing.expect_value(t, n3, Status.Invalid)
	_, n4 := desired_axis(-0.0, 1, 1, 1)
	testing.expect_value(t, n4, Status.Invalid)
	// finite() itself: signed zero and the smallest subnormal pass.
	testing.expect(t, finite(-0.0) && finite(transmute(f64)u64(1)))
	testing.expect(t, !finite(math.inf_f64(-1)) && !finite(math.nan_f64()))
	testing.expect(t, !bounded9(math.inf_f64(-1)))
	// hom_clip corners not covered elsewhere.
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	pcam := space.Camera{projection = .Perspective, near = 1, far = 500, distance = 120, fov_deg = 90}
	at_near, on_ok := hom_clip(ocam, vp, {180, 130}, 1)
	testing.expect(t, on_ok && at_near == [4]f64{0, 0, 0, 1})
	pbr, pb_ok := hom_clip(pcam, vp, {340, 250}, 500)
	testing.expect(t, pb_ok && pbr == [4]f64{500, -500, 500, 500})
	pfar, pf_ok := hom_clip(pcam, vp, {180, 130}, 500)
	testing.expect(t, pf_ok && pfar == [4]f64{0, 0, 500, 500})
	// An out-of-enum projection kind rejects in both gates.
	badp := ocam
	badp.projection = cast(space.Projection_Kind)u8(99)
	testing.expect(t, !camera_ok(badp))
	_, bp_ok := hom_clip(badp, vp, {180, 130}, 10)
	testing.expect(t, !bp_ok)
	// Remaining camera bounds: fov 170 and distance 1e9 pass exactly.
	cam := ocam
	cam.fov_deg = 170
	testing.expect(t, camera_ok(cam))
	cam.fov_deg = 90
	cam.distance = 1e9
	testing.expect(t, camera_ok(cam))
	cam.distance = 1e9 + 1
	testing.expect(t, !camera_ok(cam))
	cam.distance = 120
	cam.pitch_deg = math.nan_f64()
	testing.expect(t, !camera_ok(cam))
	cam.pitch_deg = 0
	cam.target.z = -1e9
	testing.expect(t, camera_ok(cam))
	cam.target.z = 0
	cam.far = math.inf_f64(1)
	testing.expect(t, !camera_ok(cam))
	cam.far = 500
	cam.near = math.nan_f64()
	testing.expect(t, !camera_ok(cam))
	// Remaining viewport bounds.
	v := vp
	v.height = 1e-6
	testing.expect(t, viewport_ok(v))
	v.height = 0
	testing.expect(t, !viewport_ok(v))
	v.height = 240
	v.width = math.inf_f64(1)
	testing.expect(t, !viewport_ok(v))
	v.width = 320
	v.origin.y = math.nan_f64()
	testing.expect(t, !viewport_ok(v))
	v.origin.y = 1e9 + 1
	testing.expect(t, !viewport_ok(v))
	// lerp4 midpoint and a NaN endpoint at t=0 still reject.
	mid, mid_ok := lerp4({1, 2, 3, 4}, {5, 6, 7, 8}, 0.5)
	testing.expect(t, mid_ok && mid == [4]f64{3, 4, 5, 6})
	_, nan_ok := lerp4({math.nan_f64(), 0, 0, 0}, {1, 1, 1, 1}, 0)
	testing.expect(t, !nan_ok)
	// Triangle area along the other axis; x-only position mismatch.
	testing.expect(t, triangle_ok({0, 0, 0, 1}, {0, 1, 0, 1}, {1e-30, 0, 0, 1}))
	testing.expect(t, !vertices_coincide({1, 0, 0, 1}, {2, 0, 0, 1}))
}

// Body crop with only a left inset (u in {1/4, 1}, v in {0, 1}):
// hand-derived orthographic corners and perspective cropped widths,
// plus the remaining malformed plane/body/viewport rejects.
@(test)
test_plane_body_corners_more :: proc(t: ^testing.T) {
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	pcam := space.Camera{projection = .Perspective, near = 1, far = 500, distance = 120, fov_deg = 90}
	plane := space.Plane{width = 160, height = 100}
	body := se.Body{left = 40, units = 1}
	clients := [4]space.Vec2{{60, 80}, {200, 80}, {200, 180}, {60, 180}}
	corners, ok := plane_body_corners(ocam, vp, plane, body, clients, {120, 120, 120, 120})
	testing.expect(t, ok)
	// Full homog x range is [-3/4, 1/8]; u0=1/4 gives -0.53125.
	testing.expect(t, near_f64(corners[0][0], -0.53125, 1e-12))
	testing.expect(t, near_f64(corners[1][0], 0.125, 1e-12))
	testing.expect(t, near_f64(corners[0][1], 1.0 / 2.4, 1e-12))
	testing.expect(t, near_f64(corners[3][1], -1.0 / 2.4, 1e-12))
	testing.expect(t, near_f64(corners[0][2], 119.0 / 499.0, 1e-12))
	testing.expect(t, corners[0][3] == 1 && corners[2][3] == 1)
	// Perspective cropped widths lerp before division: left edge
	// w=12.5 (10 -> 20 at u=1/4), right edge w=20 at u=1.
	pc, ok_pc := plane_body_corners(pcam, vp, plane, body, clients, {10, 20, 20, 10})
	testing.expect(t, ok_pc)
	testing.expect(t, near_f64(pc[0][3], 12.5, 1e-12))
	testing.expect(t, near_f64(pc[3][3], 12.5, 1e-12))
	testing.expect(t, near_f64(pc[1][3], 20, 1e-12))
	testing.expect(t, near_f64(pc[2][3], 20, 1e-12))
	// Top-left hom x: -7.5 -> 2.5 lerped at u=1/4 is -5.
	testing.expect(t, near_f64(pc[0][0], -5, 1e-12))
	// Malformed inputs not covered by the earlier suites.
	neg_w := plane
	neg_w.width = -160
	_, b1 := plane_body_corners(ocam, vp, neg_w, body, clients, {120, 120, 120, 120})
	testing.expect(t, !b1)
	nan_plane := plane
	nan_plane.height = math.nan_f64()
	_, b2 := plane_body_corners(ocam, vp, nan_plane, body, clients, {120, 120, 120, 120})
	testing.expect(t, !b2)
	neg_b := body
	neg_b.bottom = -1
	_, b3 := plane_body_corners(ocam, vp, plane, neg_b, clients, {120, 120, 120, 120})
	testing.expect(t, !b3)
	inf_body := body
	inf_body.left = math.inf_f64(1)
	_, b4 := plane_body_corners(ocam, vp, plane, inf_body, clients, {120, 120, 120, 120})
	testing.expect(t, !b4)
	bad_vp := vp
	bad_vp.height = 0
	_, b5 := plane_body_corners(ocam, bad_vp, plane, body, clients, {120, 120, 120, 120})
	testing.expect(t, !b5)
	// A depth past the viewport plane still interpolates in f64.
	_, ok_far := plane_body_corners(ocam, vp, plane, body, clients, {600, 120, 120, 120})
	testing.expect(t, ok_far)
}

// Third hand-derived replay trace, stressing out-of-domain evidence
// through apply (obs 2 and 3 succeed except poll obs=2), repeated
// pending submit, drain refused by the other slot, and generation-2
// reuse after a successful poll. Ends with two ledger-divergence
// counterexamples: a stray pin surviving abort (legal stays true,
// drain then flags it) and a zero-extent acquire.
@(test)
test_decision_replay_trace_events :: proc(t: ^testing.T) {
	steps := [11]Trace_Step {
		{dec.Event{op = 0, idx = 1, dim = 2, obs = 2}, .Ok, 0, 1, 0, 1},
		{dec.Event{op = 1, idx = 1, token = 1, obs = 3}, .Ok, 0, 2, 0, 1},
		{dec.Event{op = 3, idx = 1, token = 1, obs = 0}, .Pending, 0, 2, 0, 1},
		{dec.Event{op = 5, idx = 0}, .Busy, 0, 2, 0, 1},
		{dec.Event{op = 4, idx = 1, token = 1, obs = 3}, .Busy, 0, 2, 0, 1},
		{dec.Event{op = 3, idx = 1, token = 1, obs = 1}, .Ok, 0, 4, 0, 1},
		{dec.Event{op = 4, idx = 1, token = 1, obs = 3}, .Ok, 0, 0, 0, 0},
		{dec.Event{op = 0, idx = 1, dim = 1, obs = 1}, .Ok, 0, 1, 0, 2},
		{dec.Event{op = 1, idx = 1, token = 2, obs = 0}, .Discard, 0, 3, 0, 2},
		{dec.Event{op = 2, idx = 1, token = 2, obs = 2}, .Ok, 0, 0, 0, 0},
		{dec.Event{op = 5, idx = 1}, .Ok, 0, 0, 0, 0},
	}
	s := dec.fresh(4)
	for stp in steps {
		testing.expect_value(t, dec.apply(&s, stp.ev), stp.code)
		testing.expect_value(t, s.slots[0].phase, stp.ph0)
		testing.expect_value(t, s.slots[1].phase, stp.ph1)
		testing.expect_value(t, s.pins[0].serial, stp.pin0)
		testing.expect_value(t, s.pins[1].serial, stp.pin1)
		testing.expect_value(t, s.status, stp.code)
		testing.expect(t, s.legal)
	}
	testing.expect(t, !s.live && s.pins == [2]dec.Pin{})
	// Stray pin {9,3} on a gen-1 reserved slot: abort succeeds and
	// the pin survives (drop requires token == pin serial), legality
	// stays true; the closing drain then flags the stray ledger.
	s2 := dec.fresh(4)
	testing.expect_value(t, dec.apply(&s2, dec.Event{op = 0, idx = 0, dim = 5, obs = 1}), dec.Code.Ok)
	s2.pins[0] = dec.Pin{serial = 9, dim = 3}
	testing.expect_value(t, dec.apply(&s2, dec.Event{op = 2, idx = 0, token = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s2.slots[0], dec.Slot{phase = 0, gen = 1, extent = 5})
	testing.expect_value(t, s2.pins[0], dec.Pin{serial = 9, dim = 3})
	testing.expect(t, s2.legal && s2.live)
	testing.expect_value(t, dec.apply(&s2, dec.Event{op = 5, idx = 0}), dec.Code.Ok)
	testing.expect(t, !s2.legal && !s2.live)
	testing.expect_value(t, s2.pins[0], dec.Pin{serial = 9, dim = 3})
	// The pure reducer admits a zero extent on acquire.
	s3 := dec.fresh(4)
	testing.expect_value(t, dec.apply(&s3, dec.Event{op = 0, idx = 0, dim = 0, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s3.slots[0], dec.Slot{phase = 1, gen = 1, extent = 0})
	testing.expect_value(t, s3.pins[0], dec.Pin{serial = 1, dim = 0})
	testing.expect(t, s3.legal)
	// Budget fold is order-sensitive at the failing entry, and a
	// usage already over the byte cap refuses unchanged.
	u, uok := dec.book([][2]int{{1, 1}, {4096, 4096}, {4096, 4096}})
	testing.expect(t, !uok && u == dec.Usage{count = 2, bytes = 67108868})
	huge_in := dec.Usage{count = 3, bytes = max(u64)}
	back, bok := dec.reserve(huge_in, 1, 1)
	testing.expect(t, !bok && back == huge_in)
}

// Gate precedence not covered elsewhere: sealed outranks slot shape in
// acquire, slot outranks pixel shape, pixel<1 outranks Capacity, and
// Capacity outranks phase/generation; begin_op checks thread before
// the reentry guard; a busy shell with a final summary still reports
// Busy, while a storage-less final shell reports Closed and drains.
@(test)
test_ownership_precedence_more :: proc(t: ^testing.T) {
	{
		st_nil, r := begin_op(nil)
		testing.expect(t, st_nil == nil && r.status == .Owner)
	}
	{
		z: Composer
		st_zero, rz := begin_op(&z)
		testing.expect(t, st_zero == nil && rz.status == .Closed)
	}
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	c.thread += 1
	c.busy = 1
	{
		_, r := begin_op(&c)
		testing.expect_value(t, r.status, Status.Owner)
	}
	c.thread -= 1
	{
		_, r := begin_op(&c)
		testing.expect_value(t, r.status, Status.Busy)
	}
	end_op(&c)
	c.st = nil
	{
		_, r := begin_op(&c)
		testing.expect_value(t, r.status, Status.Closed)
	}
	c.st = &st
	// Sealed outranks a bad slot and malformed pixels combined.
	fake_composer(&c, &st)
	st.sealed = true
	{
		_, r := acquire(&c, 9, {0, 0})
		testing.expect_value(t, r.status, Status.Busy)
		testing.expect_value(t, st.failures, u64(1))
	}
	// Slot shape outranks pixel shape.
	fake_composer(&c, &st)
	{
		_, r := acquire(&c, 9, {0, 0})
		testing.expect_value(t, r.status, Status.Stale)
		testing.expect_value(t, st.failures, u64(1))
	}
	// A zero axis is Invalid even when the other axis is over capacity.
	fake_composer(&c, &st)
	{
		_, r := acquire(&c, 0, {8193, 0})
		testing.expect_value(t, r.status, Status.Invalid)
		testing.expect_value(t, st.failures, u64(1))
	}
	// Over-capacity pixels outrank both phase and generation gates.
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = max(u64), extent = 7}
	{
		_, r := acquire(&c, 0, {8193, 1})
		testing.expect_value(t, r.status, Status.Capacity)
	}
	// Max-size pixels pass shape checks and reach the phase gate.
	{
		_, r := acquire(&c, 0, {8192, 8192})
		testing.expect_value(t, r.status, Status.Busy)
		testing.expect_value(t, st.failures, u64(2))
	}
	// Busy shell with a final summary: Busy wins, final not returned.
	fake_composer(&c, &st)
	c.has_final = true
	c.final.phase = {9, 8}
	c.busy = 1
	{
		s, r := stats(&c)
		testing.expect_value(t, r.status, Status.Busy)
		testing.expect_value(t, s.phase, [2]int{})
	}
	c.busy = 0
	c.st = nil
	{
		s, r := stats(&c)
		testing.expect_value(t, r.status, Status.Closed)
		testing.expect_value(t, s.phase, [2]int{9, 8})
	}
	testing.expect_value(t, drain(&c), ok_result())
	// A self/thread-correct shell with no storage is Closed to init.
	z2: Composer
	z2.self = &z2
	z2.thread = thread_id()
	z2.lifetime = 1
	testing.expect_value(t, init(&z2, context.allocator, nil, nil, Pool{}).status, Status.Closed)
	testing.expect(t, z2.st == nil && z2.lifetime == 1)
	// Remaining wrong-phase gates behind a valid ticket.
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 3, gen = 3, extent = 7}
	tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
	testing.expect_value(t, complete(&c, tk).status, Status.Busy)
	testing.expect_value(t, submitted(&c, tk).status, Status.Busy)
	testing.expect_value(t, st.failures, u64(2))
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 0, gen = 3, extent = 7}
	testing.expect_value(t, submitted(&c, tk).status, Status.Busy)
	testing.expect_value(t, complete(&c, tk).status, Status.Busy)
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 3, extent = 7}
	testing.expect_value(t, complete(&c, tk).status, Status.Busy)
	// discard_encode through a bad slot still flags discard, counts
	// the failure, and leaves both slots and pins untouched.
	fake_composer(&c, &st)
	bad_tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 5, gen = 3}
	dr := discard_encode(&st, bad_tk, fail_result(.Device))
	testing.expect_value(t, dr.status, Status.Device)
	testing.expect(t, dr.discard_required)
	testing.expect_value(t, st.failures, u64(1))
	testing.expect(t, st.dec.slots == [2]dec.Slot{} && st.dec.pins == [2]dec.Pin{})
	// encode checks the ticket slot range before any slot indexing.
	_, er := encode(&c, bad_tk, proj.Frame{}, 1, gpu.Pixel_Box{}, false)
	testing.expect_value(t, er.status, Status.Stale)
	testing.expect_value(t, st.failures, u64(2))
	testing.expect_value(t, c.busy, 0)
}

// publish_plan edge entries and the snapshot frame window: a miss
// with hit_cell=-1 promotes nothing, a same-size same-content cell
// and an invalid same-content cell are not retired, a hit entry is
// untouched, and frame records past frame_count are invisible to
// both open-frame counting and the submitted-token snapshot.
@(test)
test_publish_plan_and_snapshot_windows :: proc(t: ^testing.T) {
	st: Storage
	counter: Test_Release_Counter
	st.pool = Pool{user = &counter, make = test_pool_make, release = test_counting_release}
	b := &st.banks[0]
	b.cells[1] = Cell{occupied = true, lease = Lease{cookie = 56}, pixels = {20, 20}, bytes = 1600}
	b.cells[2] = Cell{occupied = true, lease = Lease{cookie = 52}, pixels = {20, 20}, bytes = 1600, valid = true, epoch = 3, serial = 9, generation = 4, logical = {10, 10}, dpi = 2}
	b.cells[3] = Cell{occupied = true, lease = Lease{cookie = 53}, pixels = {10, 10}, bytes = 400, valid = false, epoch = 3, serial = 9, generation = 4, logical = {10, 10}, dpi = 2}
	b.cells[4] = Cell{occupied = true, lease = Lease{cookie = 54}, pixels = {10, 10}, bytes = 400, valid = true, epoch = 3, serial = 9, generation = 5, logical = {10, 10}, dpi = 2}
	b.cells[5] = Cell{occupied = true, lease = Lease{cookie = 55}, pixels = {10, 10}, bytes = 400, valid = true, epoch = 7, serial = 1, generation = 2}
	b.plan = make([]Plan_Entry, 3, context.allocator)
	defer delete(b.plan)
	b.plan[0] = Plan_Entry{key = se.Key{epoch = 3, serial = 9}, generation = 4, logical = {10, 10}, dpi = 2, desired = {20, 20}, hit_cell = -1, is_miss = true}
	b.plan[1] = Plan_Entry{key = se.Key{epoch = 3, serial = 9}, generation = 4, logical = {10, 10}, dpi = 2, desired = {20, 20}, hit_cell = 1, is_miss = true}
	b.plan[2] = Plan_Entry{hit_cell = 5, is_miss = false}
	b.plan_count = 3
	publish_plan(&st, 0, b)
	testing.expect(t, b.cells[1].valid && b.cells[1].generation == 4 && b.cells[1].serial == 9)
	testing.expect_value(t, counter.calls, 0)
	testing.expect_value(t, st.evictions, u64(0))
	testing.expect(t, b.cells[2].occupied && b.cells[2].lease.cookie == 52)
	testing.expect(t, b.cells[3].occupied && b.cells[3].lease.cookie == 53 && !b.cells[3].valid)
	testing.expect(t, b.cells[4].occupied && b.cells[4].lease.cookie == 54)
	testing.expect(t, b.cells[5].occupied && b.cells[5].lease.cookie == 55 && b.cells[5].generation == 2)
	testing.expect(t, b.cells[0] == Cell{})
	// Frame window: records at indices 0..2 count, index 5 does not.
	wb := &st.banks[1]
	wb.frame_count = 3
	wb.frames[0] = Rich_Rec{present = true}
	wb.frames[1] = Rich_Rec{present = true, aborted = true}
	wb.frames[2] = Rich_Rec{present = true, submitted = true}
	wb.frames[5] = Rich_Rec{present = true, submitted = true}
	testing.expect_value(t, open_frame_count(wb), 2)
	s := snapshot_stats(&st)
	testing.expect_value(t, s.active_frames[1], 2)
	testing.expect_value(t, s.submitted_tokens[1], 1)
	// A submitted+aborted record inside the window: excluded from
	// the open count, still counted as a submitted token.
	wb.frames[1] = Rich_Rec{present = true, submitted = true, aborted = true}
	testing.expect_value(t, open_frame_count(wb), 2)
	s2 := snapshot_stats(&st)
	testing.expect_value(t, s2.submitted_tokens[1], 2)
}

// Fresh numerical counterexamples: inverted depth span and
// overflowed NDC reject in hom_clip, a NaN client or infinite depth
// in any single body corner rejects the crop, lerp4 overflow fails
// closed even where a true midpoint exists, an infinite divide
// quotient rejects, negative w endpoints reject, a minimum-
// subnormal logical axis is Capacity (ratio overflows past 64),
// and signed-zero positions coincide.
@(test)
test_numerical_counterexamples_fresh :: proc(t: ^testing.T) {
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	inv_span := ocam
	inv_span.far = 0.5
	_, b1 := hom_clip(inv_span, vp, {180, 130}, 10)
	testing.expect(t, !b1)
	huge_vp := space.Viewport{origin = {0, 0}, width = 1e-6, height = 240}
	_, b2 := hom_clip(ocam, huge_vp, {1e308, 0}, 10)
	testing.expect(t, !b2)
	neg_h := vp
	neg_h.height = -240
	_, b3 := hom_clip(ocam, neg_h, {180, 130}, 10)
	testing.expect(t, !b3)
	plane := space.Plane{width = 160, height = 100}
	body := se.Body{left = 10, top = 10, right = 10, bottom = 10, units = 1}
	clients := [4]space.Vec2{{60, 80}, {200, 80}, {200, 180}, {60, 180}}
	bad_clients := clients
	bad_clients[2].y = math.nan_f64()
	_, b4 := plane_body_corners(ocam, vp, plane, body, bad_clients, {120, 120, 120, 120})
	testing.expect(t, !b4)
	_, b5 := plane_body_corners(ocam, vp, plane, body, clients, {math.inf_f64(1), 120, 120, 120})
	testing.expect(t, !b5)
	// (b-a) overflows to -inf, so even the exact midpoint between
	// finite endpoints fails closed instead of returning 0.
	_, b6 := lerp4({1e308, 0, 0, 0}, {-1e308, 0, 0, 0}, 0.5)
	testing.expect(t, !b6)
	_, b7 := lerp4({0, 0, 0, 0}, {1e308, 0, 0, 0}, 2)
	testing.expect(t, !b7)
	// 1.7e308 / 0.5 overflows f64: the quotient check rejects it
	// before any component bound is consulted.
	inf_q := [4][4]f64{{1.7e308, 0, 0, 0.5}, {0, 0, 0, 0.5}, {0, 0, 0, 0.5}, {0, 0, 0, 0.5}}
	_, b8 := divide_prim(inf_q)
	testing.expect(t, !b8)
	neg_ep := [2][4]f64{{0, 0, 0, -2}, {0, 0, 0, -2}}
	_, b9 := divide_endpoint(neg_ep)
	testing.expect(t, !b9)
	// Smallest f64 subnormal logical size: product is that same
	// subnormal, ceil is 1 pixel, and 1/subnormal overflows past
	// the ratio 64, so this is Capacity rather than Invalid.
	_, cap_st := desired_axis(transmute(f64)u64(1), 1, 1, 1)
	testing.expect_value(t, cap_st, Status.Capacity)
	// -0.0 and +0.0 positions are the same 2D point.
	testing.expect(t, vertices_coincide({-0.0, -0.0, 5, 1}, {0, 0, -7, 1}))
	testing.expect(t, segment_sliver_skip({-0.0, 0, 0, 1}, {0, -0.0, 9, 1}))
}

// Fresh hand-derived two-slot interleaving with generations and
// extents asserted at every step (the table traces check phases
// and pin serials only): acquire ignores its token field, abort
// from Encoded releases only its own slot, a terminal poll on one
// slot leaves the other's generation-2 reservation intact, drain
// naming the idle slot is Busy while the discard slot lives, a bad
// index is Stale both before and after close (apply checks the
// index before result would report Closed), and book reports the
// zero usage when the invalid entry comes first.
@(test)
test_decision_trace_interleaved_fresh :: proc(t: ^testing.T) {
	s := dec.fresh(4)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, token = 77, dim = 10, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = 1, extent = 10})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 10})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 20, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 20})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 20})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 2, gen = 1, extent = 10})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 1, extent = 10})
	testing.expect_value(t, s.pins[0], dec.FREE_PIN)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 20})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 1, token = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 4, gen = 1, extent = 20})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, token = 99, dim = 30, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = 2, extent = 30})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 2, dim = 30})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 1, obs = 2}), dec.Code.Gpu_Error)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 1, extent = 20})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = 2, extent = 30})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 2, obs = 0}), dec.Code.Discard)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 3, gen = 2, extent = 30})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 1}), dec.Code.Busy)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 2, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 3, gen = 2, extent = 30})
	kept_slots := s.slots
	kept_pins := s.pins
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 2, dim = 1, obs = 1}), dec.Code.Stale)
	testing.expect_value(t, s.status, dec.Code.Stale)
	testing.expect(t, s.slots == kept_slots && s.pins == kept_pins && s.legal && s.live)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 2, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 2, extent = 30})
	testing.expect_value(t, s.pins[0], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 0}), dec.Code.Ok)
	testing.expect(t, !s.live && s.legal && s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = -3, dim = 1, obs = 1}), dec.Code.Stale)
	testing.expect_value(t, s.status, dec.Code.Stale)
	testing.expect(t, !s.live)
	u, uok := dec.book([][2]int{{0, 1}, {1, 1}})
	testing.expect(t, !uok && u == dec.Usage{})
}

// Each shell identity field independently breaks the zero-shell
// predicate, while a final summary alone does not; ok/fail results
// carry exactly their documented fields; a ticket naming the
// preserved generation of an idle slot still validates (phase is
// not part of ticket identity).
@(test)
test_shell_identity_fields_fresh :: proc(t: ^testing.T) {
	z: Composer
	testing.expect(t, is_zero_shell(&z))
	z.self = &z
	testing.expect(t, !is_zero_shell(&z))
	z.self = nil
	z.thread = 7
	testing.expect(t, !is_zero_shell(&z))
	z.thread = 0
	other_st: Storage
	z.st = &other_st
	testing.expect(t, !is_zero_shell(&z))
	z.st = nil
	z.busy = 2
	testing.expect(t, !is_zero_shell(&z))
	z.busy = 0
	z.has_final = true
	z.final.phase = {1, 2}
	testing.expect(t, is_zero_shell(&z))
	testing.expect_value(t, ok_result(), Result{status = .Ok})
	fr := fail_result(.Capacity, .Projected, 7)
	testing.expect(t, fr.status == .Capacity && fr.domain == .Projected && fr.original == 7)
	testing.expect(t, fr.index == 0 && !fr.has_index && !fr.discard_required && fr.secondary == 0)
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 0, gen = 3, extent = 7}
	idle_tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
	testing.expect_value(t, check_ticket(&c, &st, idle_tk), ok_result())
	wrong_shell: Composer
	testing.expect_value(t, check_ticket(&wrong_shell, &st, idle_tk).status, Status.Stale)
}

// alloc_cell reuses the lowest hole without evicting, banks are
// budgeted independently, invalid exact-size storage is reused in
// place ahead of valid cells and free slots, a valid exact-size
// cell is preserved while a fresh slot fits, and a miss-assigned
// cell already rasterized in this frame is protected.
@(test)
test_alloc_cell_fresh_edges :: proc(t: ^testing.T) {
	st: Storage
	counter: Test_Release_Counter
	st.pool = Pool{user = &counter, make = test_pool_make, release = test_counting_release}
	st.banks[0].cells[0] = Cell{occupied = true, lease = Lease{cookie = 31}, pixels = {1, 1}, bytes = 4}
	st.banks[0].cells[2] = Cell{occupied = true, lease = Lease{cookie = 33}, pixels = {1, 1}, bytes = 4}
	hole, holereused, hok := alloc_cell(&st, 0, {2, 2})
	testing.expect(t, hok && !holereused && hole == 1 && counter.calls == 0 && st.evictions == 0)
	testing.expect(t, st.banks[0].cells[1].occupied && st.banks[0].cells[1].bytes == 16)
	b1ci, b1reused, b1ok := alloc_cell(&st, 1, {1, 1})
	testing.expect(t, b1ok && !b1reused && b1ci == 0)
	testing.expect_value(t, bank_usage(&st.banks[0]), dec.Usage{count = 3, bytes = 24})
	testing.expect_value(t, bank_usage(&st.banks[1]), dec.Usage{count = 1, bytes = 4})
	st2: Storage
	c2: Test_Release_Counter
	st2.pool = Pool{user = &c2, make = test_pool_make, release = test_counting_release}
	for i in 0 ..< 32 {
		st2.banks[0].cells[i] = Cell{occupied = true, lease = Lease{cookie = u64(100 + i)}, pixels = {1, 1}, bytes = 4}
	}
	st2.banks[0].plan = make([]Plan_Entry, 1, context.allocator)
	defer delete(st2.banks[0].plan)
	st2.banks[0].plan[0] = Plan_Entry{is_miss = true, hit_cell = 0}
	st2.banks[0].plan_count = 1
	testing.expect(t, cell_selected(&st2.banks[0], 0))
	ev, evreused, eok := alloc_cell(&st2, 0, {1, 1})
	testing.expect(t, eok && evreused && ev == 1 && c2.calls == 0)
	testing.expect_value(t, st2.evictions, u64(0))
	testing.expect(t, st2.banks[0].cells[0].lease.cookie == 100 && st2.banks[0].cells[0].occupied)
	testing.expect(t, st2.banks[0].cells[1].lease.cookie == 101 && st2.banks[0].cells[1].occupied)
	// While count and bytes fit, a valid exact-size cell (e.g. a
	// hidden panel's cache) is preserved: the miss takes the
	// lowest empty slot for a fresh lease instead.
	st3: Storage
	c3: Test_Release_Counter
	st3.pool = Pool{user = &c3, make = test_pool_make, release = test_counting_release}
	st3.banks[0].cells[2] = Cell{occupied = true, valid = true, lease = Lease{cookie = 77}, pixels = {4, 4}, bytes = 64, generation = 9}
	ex, exreused, exok := alloc_cell(&st3, 0, {4, 4})
	testing.expect(t, exok && !exreused && ex == 0 && c3.calls == 0 && st3.evictions == 0)
	testing.expect(t, st3.banks[0].cells[2].occupied && st3.banks[0].cells[2].valid && st3.banks[0].cells[2].generation == 9 && st3.banks[0].cells[2].lease.cookie == 77)
	testing.expect(t, st3.banks[0].cells[0].occupied && st3.banks[0].cells[0].bytes == 64)
	testing.expect_value(t, bank_usage(&st3.banks[0]), dec.Usage{count = 2, bytes = 128})
	// An unselected invalid exact-size cell at a higher index is
	// reused in place ahead of the lower-index valid cell above
	// and ahead of fresh slots: lease kept, tags cleared, the
	// valid cell untouched, no release and no eviction.
	st3.banks[0].cells[0] = {}
	st3.banks[0].cells[3] = Cell{occupied = true, lease = Lease{cookie = 78}, pixels = {4, 4}, bytes = 64, generation = 8}
	ix, ixreused, ixok := alloc_cell(&st3, 0, {4, 4})
	testing.expect(t, ixok && ixreused && ix == 3 && c3.calls == 0 && st3.evictions == 0)
	testing.expect(t, st3.banks[0].cells[3].occupied && !st3.banks[0].cells[3].valid && st3.banks[0].cells[3].generation == 0 && st3.banks[0].cells[3].lease.cookie == 78)
	testing.expect(t, st3.banks[0].cells[2].valid && st3.banks[0].cells[2].lease.cookie == 77)
	testing.expect_value(t, bank_usage(&st3.banks[0]), dec.Usage{count = 2, bytes = 128})
}

// fold_plan bounds: hit cells outside 0..31 reject, an unallocated
// zero-size miss rejects, a zero-axis miss allocated at a valid
// cell folds at that cell's size, and a sized miss folds at its
// desired size even when hit_cell names a smaller valid cell.
@(test)
test_fold_plan_fresh_edges :: proc(t: ^testing.T) {
	b: Bank
	b.plan = make([]Plan_Entry, 4, context.allocator)
	defer delete(b.plan)
	b.cells[2] = Cell{occupied = true, pixels = {10, 10}, bytes = 400}
	testing.expect(t, fold_plan(&b))
	b.plan[0] = Plan_Entry{is_miss = false, hit_cell = 32}
	b.plan_count = 1
	testing.expect(t, !fold_plan(&b))
	b.plan[0].hit_cell = -1
	testing.expect(t, !fold_plan(&b))
	b.plan[0].hit_cell = 100
	testing.expect(t, !fold_plan(&b))
	b.plan[0] = Plan_Entry{is_miss = true, desired = {0, 0}, hit_cell = -1}
	testing.expect(t, !fold_plan(&b))
	b.plan[0] = Plan_Entry{is_miss = true, desired = {0, 4}, hit_cell = 2}
	testing.expect(t, fold_plan(&b))
	b.plan[0] = Plan_Entry{is_miss = true, desired = {4096, 4096}, hit_cell = 2}
	b.plan[1] = Plan_Entry{is_miss = true, desired = {4096, 4096}, hit_cell = -1}
	b.plan[2] = Plan_Entry{is_miss = true, desired = {1, 1}, hit_cell = -1}
	b.plan_count = 3
	testing.expect(t, !fold_plan(&b))
	b.plan_count = 2
	testing.expect(t, fold_plan(&b))
}

// publish_plan retires every valid same-content alternate size
// for a promoted miss, in ascending cell order, while cells that
// differ in dpi, logical size, or generation survive.
@(test)
test_publish_plan_retires_multiple_fresh :: proc(t: ^testing.T) {
	st: Storage
	counter: Test_Release_Counter
	st.pool = Pool{user = &counter, make = test_pool_make, release = test_counting_release}
	b := &st.banks[0]
	b.cells[1] = Cell{occupied = true, lease = Lease{cookie = 61}, pixels = {20, 20}, bytes = 1600}
	b.cells[2] = Cell{occupied = true, lease = Lease{cookie = 62}, pixels = {10, 10}, bytes = 400, valid = true, epoch = 3, serial = 9, generation = 4, logical = {10, 10}, dpi = 2}
	b.cells[3] = Cell{occupied = true, lease = Lease{cookie = 63}, pixels = {30, 30}, bytes = 3600, valid = true, epoch = 3, serial = 9, generation = 4, logical = {10, 10}, dpi = 2}
	b.cells[4] = Cell{occupied = true, lease = Lease{cookie = 64}, pixels = {10, 10}, bytes = 400, valid = true, epoch = 3, serial = 9, generation = 4, logical = {10, 10}, dpi = 1}
	b.cells[5] = Cell{occupied = true, lease = Lease{cookie = 65}, pixels = {10, 10}, bytes = 400, valid = true, epoch = 3, serial = 9, generation = 4, logical = {11, 10}, dpi = 2}
	b.cells[6] = Cell{occupied = true, lease = Lease{cookie = 66}, pixels = {10, 10}, bytes = 400, valid = true, epoch = 3, serial = 9, generation = 5, logical = {10, 10}, dpi = 2}
	b.plan = make([]Plan_Entry, 1, context.allocator)
	defer delete(b.plan)
	b.plan[0] = Plan_Entry{key = se.Key{epoch = 3, serial = 9}, generation = 4, logical = {10, 10}, dpi = 2, desired = {20, 20}, hit_cell = 1, is_miss = true}
	b.plan_count = 1
	publish_plan(&st, 0, b)
	testing.expect(t, b.cells[1].valid && b.cells[1].generation == 4)
	testing.expect_value(t, counter.calls, 2)
	testing.expect_value(t, counter.last_cookie, u64(63))
	testing.expect_value(t, st.evictions, u64(2))
	testing.expect(t, b.cells[2] == Cell{} && b.cells[3] == Cell{})
	testing.expect(t, b.cells[4].occupied && b.cells[4].lease.cookie == 64)
	testing.expect(t, b.cells[5].occupied && b.cells[5].lease.cookie == 65)
	testing.expect(t, b.cells[6].occupied && b.cells[6].lease.cookie == 66)
}

// Encode native gates behind a valid ticket: a renderer mismatch
// and a nil-renderer ownership failure both land in discard-only
// with the command/target journaled and the pin retained, the bank
// extent still at its acquired size, never reaching the extent,
// DPI, or host checks that follow them.
@(test)
test_encode_native_gates_fresh :: proc(t: ^testing.T) {
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 3, extent = 7}
	st.dec.pins[0] = dec.Pin{serial = 3, dim = 7}
	tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
	var_rend: gpu.Renderer
	var_cmd: gpu.Command
	var_tgt: gpu.Target
	frame := proj.Frame{renderer = &var_rend, command = &var_cmd, target = &var_tgt, pixels = {640, 480}}
	_, r1 := encode(&c, tk, frame, 1, gpu.Pixel_Box{}, false)
	testing.expect_value(t, r1.status, Status.Device)
	testing.expect(t, r1.discard_required)
	testing.expect_value(t, st.failures, u64(1))
	testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 3, gen = 3, extent = 7})
	testing.expect_value(t, st.dec.pins[0], dec.Pin{serial = 3, dim = 7})
	testing.expect(t, st.banks[0].cmd == &var_cmd && st.banks[0].target == &var_tgt)
	testing.expect(t, st.banks[0].extent == [2]int{})
	testing.expect_value(t, c.busy, 0)
	// Both renderers nil passes identity, then ownership refuses
	// before the extent check (the frame extent also mismatches
	// the zero bank extent, which would have been Invalid).
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 3, extent = 7}
	st.dec.pins[0] = dec.Pin{serial = 3, dim = 7}
	var_cmd2: gpu.Command
	var_tgt2: gpu.Target
	frame2 := proj.Frame{command = &var_cmd2, target = &var_tgt2, pixels = {640, 480}}
	_, r2 := encode(&c, tk, frame2, 1, gpu.Pixel_Box{}, false)
	testing.expect_value(t, r2.status, Status.Device)
	testing.expect(t, r2.discard_required)
	testing.expect_value(t, st.failures, u64(1))
	testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 3, gen = 3, extent = 7})
	testing.expect_value(t, st.dec.pins[0], dec.Pin{serial = 3, dim = 7})
	testing.expect_value(t, c.busy, 0)
}

// Native refusals on a zeroed projected pass (check_handle reports
// Closed before any token or device access): acquire feeds
// unavailable evidence and strands nothing, submitted and complete
// feed pending evidence with slot, pin, and journal untouched, and
// the abort overlay gate turns non-None check_overlay evidence
// into Pending without calling cancel. Every path counts exactly
// one failure and releases the reentry guard.
@(test)
test_native_refusals_fresh :: proc(t: ^testing.T) {
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	{
		tk0, r := acquire(&c, 0, {320, 240})
		testing.expect(t, tk0.owner == nil && tk0.lifetime == 0 && tk0.slot == 0 && tk0.gen == 0)
		testing.expect_value(t, r.status, Status.Closed)
		testing.expect_value(t, r.domain, Domain.Projected)
		testing.expect_value(t, r.original, u64(proj.Error.Closed))
		testing.expect_value(t, st.failures, u64(1))
		testing.expect_value(t, st.dec.slots[0], dec.Slot{})
		testing.expect_value(t, st.dec.pins[0], dec.FREE_PIN)
		testing.expect_value(t, st.dec.status, dec.Code.Unavailable)
		testing.expect(t, st.dec.legal && st.dec.live)
		testing.expect_value(t, c.busy, 0)
	}
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 3, gen = 3, extent = 7}
	st.dec.pins[0] = dec.Pin{serial = 3, dim = 7}
	{
		b := &st.banks[0]
		var_cmd: gpu.Command
		var_tgt: gpu.Target
		b.cmd = &var_cmd
		b.target = &var_tgt
		b.extent = {320, 240}
		b.raster_entered = true
		tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
		r := abort(&c, tk)
		testing.expect_value(t, r.status, Status.Pending)
		testing.expect_value(t, r.domain, Domain.GPU)
		testing.expect_value(t, r.original, u64(gpu.Pass_Error.Unavailable))
		testing.expect_value(t, st.failures, u64(1))
		testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 3, gen = 3, extent = 7})
		testing.expect_value(t, st.dec.pins[0], dec.Pin{serial = 3, dim = 7})
		testing.expect(t, !b.cancel_done)
		testing.expect_value(t, c.busy, 0)
	}
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 2, gen = 3, extent = 7}
	st.dec.pins[0] = dec.Pin{serial = 3, dim = 7}
	{
		tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
		r := submitted(&c, tk)
		testing.expect_value(t, r.status, Status.Closed)
		testing.expect_value(t, r.domain, Domain.Projected)
		testing.expect_value(t, r.original, u64(proj.Error.Closed))
		testing.expect_value(t, st.failures, u64(1))
		testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 2, gen = 3, extent = 7})
		testing.expect_value(t, st.dec.pins[0], dec.Pin{serial = 3, dim = 7})
		testing.expect(t, !st.banks[0].submitted_done)
		testing.expect_value(t, c.busy, 0)
	}
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 4, gen = 3, extent = 7}
	st.dec.pins[0] = dec.Pin{serial = 3, dim = 7}
	st.banks[0].cells[1] = Cell{occupied = true, valid = true, pixels = {1, 1}, bytes = 4}
	{
		tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
		r := complete(&c, tk)
		testing.expect_value(t, r.status, Status.Closed)
		testing.expect_value(t, r.domain, Domain.Projected)
		testing.expect_value(t, r.original, u64(proj.Error.Closed))
		testing.expect_value(t, st.failures, u64(1))
		testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 4, gen = 3, extent = 7})
		testing.expect_value(t, st.dec.pins[0], dec.Pin{serial = 3, dim = 7})
		testing.expect(t, !st.banks[0].terminal_done && st.banks[0].cells[1].valid)
		testing.expect_value(t, c.busy, 0)
	}
}

// Journaled native substeps are never repeated on retry: with
// cancel_done set, abort skips both the overlay gate and cancel
// and finishes the disposition; with submitted_done set,
// submitted skips the projected call, counts the registration,
// and raises the peak across both submitted slots; with
// terminal_done set, complete replays only the journaled outcome
// (success publishes and resets, GPU error invalidates every
// cell's validity without releasing any lease).
@(test)
test_journaled_retries_fresh :: proc(t: ^testing.T) {
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 3, gen = 3, extent = 7}
	st.dec.pins[0] = dec.Pin{serial = 3, dim = 7}
	{
		b := &st.banks[0]
		b.cancel_done = true
		b.raster_entered = true
		b.extent = {320, 240}
		b.frame_count = 1
		b.frames[0] = Rich_Rec{present = true, aborted = true}
		tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
		testing.expect_value(t, abort(&c, tk), ok_result())
		testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 0, gen = 3, extent = 7})
		testing.expect_value(t, st.dec.pins[0], dec.FREE_PIN)
		testing.expect_value(t, st.failures, u64(0))
		testing.expect(t, !b.cancel_done && b.frame_count == 0 && b.extent == [2]int{})
		testing.expect_value(t, c.busy, 0)
	}
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 2, gen = 3, extent = 7}
	st.dec.slots[1] = dec.Slot{phase = 4, gen = 9, extent = 11}
	st.dec.pins[0] = dec.Pin{serial = 3, dim = 7}
	st.submitted_count = 10
	{
		b := &st.banks[0]
		b.submitted_done = true
		b.frame_count = 1
		b.frames[0] = Rich_Rec{present = true, submitted = true}
		tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
		testing.expect_value(t, submitted(&c, tk), ok_result())
		testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 4, gen = 3, extent = 7})
		testing.expect_value(t, st.dec.pins[0], dec.Pin{serial = 3, dim = 7})
		testing.expect_value(t, st.submitted_count, u64(11))
		testing.expect_value(t, st.submitted_peak, u64(2))
		testing.expect_value(t, st.failures, u64(0))
		testing.expect(t, b.submitted_done)
		testing.expect_value(t, c.busy, 0)
	}
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 4, gen = 3, extent = 7}
	st.dec.pins[0] = dec.Pin{serial = 3, dim = 7}
	st.banks[0].cells[1] = Cell{occupied = true, valid = true, pixels = {1, 1}, bytes = 4}
	{
		b := &st.banks[0]
		b.terminal_done = true
		b.extent = {320, 240}
		tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
		testing.expect_value(t, complete(&c, tk), ok_result())
		testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 0, gen = 3, extent = 7})
		testing.expect_value(t, st.dec.pins[0], dec.FREE_PIN)
		testing.expect_value(t, st.failures, u64(0))
		testing.expect(t, b.cells[1].occupied && b.cells[1].valid)
		testing.expect(t, !b.terminal_done && b.extent == [2]int{})
		testing.expect_value(t, c.busy, 0)
	}
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 4, gen = 3, extent = 7}
	st.dec.pins[0] = dec.Pin{serial = 3, dim = 7}
	st.banks[0].cells[1] = Cell{occupied = true, valid = true, pixels = {1, 1}, bytes = 4}
	st.banks[0].cells[2] = Cell{occupied = true, valid = true, pixels = {2, 2}, bytes = 16}
	{
		b := &st.banks[0]
		b.terminal_done = true
		b.terminal_error = true
		b.extent = {320, 240}
		tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
		r := complete(&c, tk)
		testing.expect_value(t, r.status, Status.GPU_Error)
		testing.expect_value(t, r.domain, Domain.None)
		testing.expect_value(t, st.failures, u64(1))
		testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 0, gen = 3, extent = 7})
		testing.expect_value(t, st.dec.pins[0], dec.FREE_PIN)
		testing.expect(t, b.cells[1].occupied && !b.cells[1].valid)
		testing.expect(t, b.cells[2].occupied && !b.cells[2].valid)
		testing.expect(t, !b.terminal_done && !b.terminal_error && b.extent == [2]int{})
		testing.expect_value(t, c.busy, 0)
	}
}

// Fresh numerical counterexamples: a f64 value just below 65536
// that rounds up to exactly 65536 in f32 passes the inclusive
// post-narrow bound; zero-w positions are NaN/Inf and never
// coincide (not even with themselves); negative pixel extents
// intersect to nothing; a 4096-pixel axis at ratio 128 is
// Capacity through the ratio gate, not the axis gate; and a
// viewport width of exactly 1e9 is admitted.
@(test)
test_numerical_counterexamples_latest :: proc(t: ^testing.T) {
	// 65535.998046875 is the exact midpoint between the largest
	// f32 below 65536 (65535.99609375, odd mantissa) and 65536
	// itself (even mantissa), so round-to-nearest-even narrows
	// it to exactly 65536, which the inclusive bound admits.
	near_v := [4][4]f64{{65535.998046875, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	out_n, ok_n := divide_prim(near_v)
	testing.expect(t, ok_n && out_n[0][0] == 65536)
	f_n, fok_n := divide_ok_f32(65535.998046875)
	testing.expect(t, fok_n && f_n == 65536)
	// Zero-w positions divide to NaN (0/0) or Inf (x/0): NaN never
	// equals itself, so identical zero-w vertices do not coincide
	// and are never a sliver skip.
	testing.expect(t, !vertices_coincide({0, 0, 0, 0}, {0, 0, 0, 0}))
	testing.expect(t, !segment_sliver_skip({0, 0, 0, 0}, {0, 0, 0, 0}))
	testing.expect(t, !vertices_coincide({1, 0, 0, 0}, {2, 0, 0, 0}))
	// Negative pixel extents leave nothing to intersect on either axis.
	_, nx_ok := clip_intersect(gpu.Pixel_Box{left = 0, top = 0, right = 10, bottom = 10}, {-5, 10})
	testing.expect(t, !nx_ok)
	_, ny_ok := clip_intersect(gpu.Pixel_Box{left = 0, top = 0, right = 10, bottom = 10}, {10, -5})
	testing.expect(t, !ny_ok)
	// Exactly 4096 pixels passes the axis gate, then the
	// pixel-per-logical ratio (4096/32 = 128 > 64) refuses.
	_, ratio_st := desired_axis(32, 128, 1, 1)
	testing.expect_value(t, ratio_st, Status.Capacity)
	// Viewport width at the exact 1e9 bound is admitted.
	vp := space.Viewport{origin = {0, 0}, width = 1e9, height = 240}
	testing.expect(t, viewport_ok(vp))
}

// Fresh replay edges: drain ignores token/obs/dim entirely (a
// garbage-token drain still closes an idle state and zeroes the
// slots), an unavailable acquire at the generation ceiling is
// Exhausted rather than Unavailable, reserve refusals return the
// input usage unchanged for a negative count too, book reports
// the accumulated usage at the failing entry, and the geometry
// raster_bytes wrapper matches the decisions values.
@(test)
test_decisions_replay_edges_latest :: proc(t: ^testing.T) {
	s := dec.fresh(4)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 5, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 1, extent = 5})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 1, token = 99, dim = 77, obs = 2}), dec.Code.Ok)
	testing.expect(t, !s.live && s.legal)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	testing.expect_value(t, s.status, dec.Code.Ok)
	// Ceiling outranks unavailable evidence through apply too.
	c := dec.fresh(1)
	testing.expect_value(t, dec.apply(&c, dec.Event{op = 0, idx = 0, dim = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, dec.apply(&c, dec.Event{op = 2, idx = 0, token = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, dec.apply(&c, dec.Event{op = 0, idx = 0, dim = 1, obs = 0}), dec.Code.Exhausted)
	testing.expect_value(t, c.slots[0], dec.Slot{phase = 0, gen = 1, extent = 1})
	testing.expect_value(t, c.pins[0], dec.FREE_PIN)
	// Reserve refusal identity includes the negative-count input.
	neg_in := dec.Usage{count = -1, bytes = 40}
	neg_out, neg_ok := dec.reserve(neg_in, 1, 1)
	testing.expect(t, !neg_ok && neg_out == neg_in)
	// Book stops at the failing entry with prior usage intact.
	part_u, part_ok := dec.book([][2]int{{1, 1}, {4097, 1}, {1, 1}})
	testing.expect(t, !part_ok && part_u == dec.Usage{count = 1, bytes = 4})
	// The geometry wrapper is the decisions raster_bytes.
	testing.expect_value(t, raster_bytes(4096, 4096), u64(67108864))
	testing.expect_value(t, raster_bytes(4097, 1), u64(0))
	testing.expect_value(t, raster_bytes(1, 1), u64(4))
}

// Fresh ownership edges: production acquire at the u64 generation
// ceiling is Exhausted; note_fail saturates at max(u64) with the
// sticky overflow flag; issue_lifetime refuses at the ceiling;
// snapshot_stats on a zeroed-but-inited pass reports zero
// projected counters; abort through a zeroed pass feeds pending
// evidence and keeps the pin; drain refuses repeatably when the
// projected destroy fails (sealed, dec reset, nothing released);
// and a successful drain over heap storage releases each nonzero
// cookie exactly once, publishes the final summary (counters
// preserved, live gauges zeroed), and is idempotent afterwards.
@(test)
test_ownership_drain_and_exhaustion_latest :: proc(t: ^testing.T) {
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 0, gen = max(u64), extent = 7}
	{
		tk0, r := acquire(&c, 0, {320, 240})
		testing.expect(t, tk0.owner == nil && tk0.lifetime == 0 && tk0.gen == 0)
		testing.expect_value(t, r.status, Status.Exhausted)
		testing.expect_value(t, st.failures, u64(1))
		testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 0, gen = max(u64), extent = 7})
		testing.expect_value(t, st.dec.pins[0], dec.FREE_PIN)
		testing.expect_value(t, c.busy, 0)
	}
	// note_fail saturates instead of wrapping.
	{
		st.failures = max(u64)
		note_fail(&st)
		testing.expect_value(t, st.failures, max(u64))
		testing.expect(t, st.overflow)
	}
	// issue_lifetime refuses exactly at the ceiling (restored after).
	{
		saved := next_lifetime
		next_lifetime = max(u64)
		v, lok := issue_lifetime()
		next_lifetime = saved
		testing.expect(t, !lok && v == 0)
	}
	// A zeroed pass that claims inited snapshots zero projected
	// counters (the Closed evidence is discarded by design).
	fake_composer(&c, &st)
	st.pass_inited = true
	{
		s := snapshot_stats(&st)
		testing.expect_value(t, s.projected, proj.Stats{})
	}
	// Abort with raster not entered reaches proj.cancel on the
	// zeroed pass: Closed evidence, pending reducer step, pin kept.
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 3, extent = 7}
	st.dec.pins[0] = dec.Pin{serial = 3, dim = 7}
	st.banks[0].frame_count = 1
	st.banks[0].frames[0] = Rich_Rec{present = true}
	{
		tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
		r := abort(&c, tk)
		testing.expect_value(t, r.status, Status.Closed)
		testing.expect_value(t, r.domain, Domain.Projected)
		testing.expect_value(t, r.original, u64(proj.Error.Closed))
		testing.expect_value(t, st.failures, u64(1))
		testing.expect_value(t, st.dec.status, dec.Code.Pending)
		testing.expect_value(t, st.dec.slots[0], dec.Slot{phase = 1, gen = 3, extent = 7})
		testing.expect_value(t, st.dec.pins[0], dec.Pin{serial = 3, dim = 7})
		testing.expect(t, !st.banks[0].cancel_done && !st.banks[0].frames[0].aborted)
		testing.expect_value(t, c.busy, 0)
	}
	// Drain when projected destroy fails on the zeroed pass:
	// sealed with the pre-drain reducer restored (generations
	// preserved, not wiped), nothing released, the inited flag
	// kept, and a retry refuses identically.
	fake_composer(&c, &st)
	counter: Test_Release_Counter
	st.pool = Pool{user = &counter, make = test_pool_make, release = test_counting_release}
	st.pass_inited = true
	st.dec.slots[0] = dec.Slot{phase = 0, gen = 9, extent = 7}
	st.dec.slots[1] = dec.Slot{phase = 0, gen = 4, extent = 3}
	st.banks[0].cells[1] = Cell{occupied = true, lease = Lease{cookie = 81}, pixels = {1, 1}, bytes = 4}
	for attempt in 0 ..< 2 {
		r := drain(&c)
		testing.expect_value(t, r.status, Status.Closed)
		testing.expect_value(t, r.domain, Domain.Projected)
		testing.expect_value(t, r.original, u64(proj.Error.Closed))
		testing.expect_value(t, st.failures, u64(attempt + 1))
		testing.expect(t, st.sealed && st.pass_inited)
		testing.expect(t, st.dec.live && st.dec.ceiling == 4)
		testing.expect(t, st.dec.slots[0].gen == 9 && st.dec.slots[0].extent == 7)
		testing.expect(t, st.dec.slots[1].gen == 4 && st.dec.slots[1].extent == 3)
		testing.expect_value(t, counter.calls, 0)
		testing.expect(t, st.banks[0].cells[1].occupied && st.banks[0].cells[1].lease.cookie == 81)
		testing.expect(t, c.st == &st)
		testing.expect_value(t, c.busy, 0)
	}
	// Successful drain over heap storage: each nonzero cookie is
	// released exactly once (the zero-cookie cell is cleared
	// silently), the final summary preserves cumulative counters
	// with live gauges zeroed, and repeat drain/stats agree.
	{
		st_ptr, serr := new(Storage, context.allocator)
		testing.expect(t, serr == nil && st_ptr != nil)
		st_ptr.allocator = context.allocator
		st_ptr.dec = dec.fresh(max(u64))
		hcounter: Test_Release_Counter
		st_ptr.pool = Pool{user = &hcounter, make = test_pool_make, release = test_counting_release}
		st_ptr.banks[0].cells[1] = Cell{occupied = true, lease = Lease{cookie = 71}, pixels = {20, 20}, bytes = 1600}
		st_ptr.banks[0].cells[2] = Cell{occupied = true, lease = Lease{cookie = 0}, pixels = {1, 1}, bytes = 4}
		st_ptr.banks[1].cells[0] = Cell{occupied = true, lease = Lease{cookie = 72}, pixels = {10, 10}, bytes = 400}
		st_ptr.submitted_count = 7
		st_ptr.submitted_peak = 2
		st_ptr.failures = 3
		st_ptr.cache_hits = 5
		c2: Composer
		c2.self = &c2
		c2.thread = thread_id()
		c2.lifetime = 42
		c2.st = st_ptr
		testing.expect_value(t, drain(&c2), ok_result())
		testing.expect_value(t, hcounter.calls, 2)
		testing.expect_value(t, hcounter.last_cookie, u64(72))
		testing.expect(t, c2.st == nil && c2.has_final && is_zero_shell(&c2))
		testing.expect_value(t, c2.final.submitted_count, u64(7))
		testing.expect_value(t, c2.final.submitted_peak, u64(2))
		testing.expect_value(t, c2.final.failures, u64(3))
		testing.expect_value(t, c2.final.cache_hits, u64(5))
		testing.expect_value(t, c2.final.live_leases, [2]int{})
		testing.expect_value(t, c2.final.lease_bytes, [2]u64{})
		testing.expect_value(t, c2.final.active_frames, [2]int{})
		testing.expect_value(t, c2.final.submitted_tokens, [2]int{})
		testing.expect_value(t, c2.final.phase, [2]int{})
		testing.expect_value(t, drain(&c2), ok_result())
		s_fin, s_res := stats(&c2)
		testing.expect_value(t, s_res.status, Status.Closed)
		testing.expect_value(t, s_fin, c2.final)
	}
}

// Fresh dyadic vectors at new scales: exact premultiply products,
// a divide_prim quotient matrix normalized by max w = 4, the 1/256
// ratio floor at w = 1024 (pass) and w = 1024/3 (fail), exact
// desired-axis products, a t = 1/4 lerp, hom-clip corners on a new
// viewport/camera, and a bottom-only body inset (v1 = 3/4).
@(test)
test_numerical_dyadic_vectors_verify :: proc(t: ^testing.T) {
	out, ok := premultiply_rgba({0.125, 0.875, 0.625, 0.875})
	testing.expect(t, ok)
	testing.expect_value(t, out, [4]f32{0.109375, 0.765625, 0.546875, 0.875})
	out2, ok2 := premultiply_rgba({0.5, 0.125, 0.25, 0.25})
	testing.expect(t, ok2)
	testing.expect_value(t, out2, [4]f32{0.125, 0.03125, 0.0625, 0.25})
	// Ratio floor scaled by four: 4/1024 is exactly 1/256 (pass),
	// 3/1024 is below it (fail).
	at_floor := [4][4]f64{{0, 0, 0, 1024}, {0, 0, 0, 4}, {0, 0, 0, 1024}, {0, 0, 0, 1024}}
	dv, dok := divide_prim(at_floor)
	testing.expect(t, dok && dv[0][3] == 1 && dv[1][3] == f32(0.00390625))
	below := at_floor
	below[1][3] = 3
	_, bok := divide_prim(below)
	testing.expect(t, !bok)
	// Every quotient is a dyadic exact under the common max w = 4.
	quad := [4][4]f64{{1, -2, 0.5, 2}, {2, 4, -4, 1}, {-1, 0, 2, 4}, {0.5, 0.5, 0.5, 2}}
	qout, qok := divide_prim(quad)
	testing.expect(t, qok)
	testing.expect_value(t, qout, [4][4]f32{
		{0.25, -0.5, 0.125, 0.5},
		{0.5, 1, -1, 0.25},
		{-0.25, 0, 0.5, 1},
		{0.125, 0.125, 0.125, 0.5},
	})
	px1, st1 := desired_axis(12.5, 2, 1.5, 2)
	testing.expect(t, px1 == 75 && st1 == .Ok)
	px2, st2 := desired_axis(0.375, 8, 2, 0.5)
	testing.expect(t, px2 == 3 && st2 == .Ok)
	lv, lok := lerp4({0, 4, -8, 2}, {8, 0, 8, 6}, 0.25)
	testing.expect(t, lok && lv == [4]f64{2, 3, -4, 3})
	// New viewport/camera: span 100, origin (100, 50), size 400x200.
	vp := space.Viewport{origin = {100, 50}, width = 400, height = 200}
	ocam := space.Camera{projection = .Orthographic, near = 10, far = 110, distance = 120, fov_deg = 90}
	ctr, cok := hom_clip(ocam, vp, {300, 150}, 60)
	testing.expect(t, cok && ctr == [4]f64{0, 0, 0.5, 1})
	tl, tok := hom_clip(ocam, vp, {100, 50}, 10)
	testing.expect(t, tok && tl == [4]f64{-1, 1, 0, 1})
	pcam := space.Camera{projection = .Perspective, near = 10, far = 110, distance = 120, fov_deg = 90}
	pc, pok := hom_clip(pcam, vp, {500, 250}, 50)
	testing.expect(t, pok && pc == [4]f64{50, -50, 44, 50})
	// Bottom-only inset: u in {0, 1}, v in {0, 3/4}. The bottom row
	// y lerps 5/12 -> -5/12 at v1, landing on -5/24.
	plane := space.Plane{width = 160, height = 100}
	body := se.Body{left = 0, top = 0, right = 0, bottom = 25, units = 1}
	cvp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	ocam2 := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	clients := [4]space.Vec2{{60, 80}, {200, 80}, {200, 180}, {60, 180}}
	corners, cok2 := plane_body_corners(ocam2, cvp, plane, body, clients, {120, 120, 120, 120})
	testing.expect(t, cok2)
	testing.expect(t, near_f64(corners[0][0], -0.75, 1e-12) && near_f64(corners[0][1], 1.0 / 2.4, 1e-12))
	testing.expect(t, near_f64(corners[1][0], 0.125, 1e-12) && near_f64(corners[2][0], 0.125, 1e-12))
	testing.expect(t, near_f64(corners[2][1], -5.0 / 24.0, 1e-12) && near_f64(corners[3][1], -5.0 / 24.0, 1e-12))
	testing.expect(t, near_f64(corners[2][2], 119.0 / 499.0, 1e-12) && corners[3][3] == 1)
}

// Fresh counterexamples: the inclusive 65536 bound at w = 4 on the
// negative side, collinearity that only appears after division,
// coincidence ignoring z and scale, a subnormal dpi whose product
// still ceils to one pixel, an ordered-but-empty clip shape, and a
// negative-depth perspective hom-clip that divide_prim must refuse.
@(test)
test_numerical_counterexamples_verify :: proc(t: ^testing.T) {
	at_bound := [4][4]f64{{-262144, 0, 0, 4}, {0, 0, 0, 4}, {0, 0, 0, 4}, {0, 0, 0, 4}}
	bout, bok := divide_prim(at_bound)
	testing.expect(t, bok && bout[0][0] == f32(-65536))
	over_bound := at_bound
	over_bound[0][0] = -262148
	_, ook := divide_prim(over_bound)
	testing.expect(t, !ook)
	// Distinct homogeneous points collinear (or coincident) only
	// after perspective division reject in either winding order.
	a := [4]f32{0, 0, 0, 2}
	b := [4]f32{2, 2, 0, 2}
	c_same := [4]f32{4, 4, 0, 4}
	c_far := [4]f32{4, 4, 0, 2}
	testing.expect(t, !triangle_ok(a, b, c_same) && !triangle_ok(a, c_same, b))
	testing.expect(t, !triangle_ok(a, b, c_far) && !triangle_ok(a, c_far, b))
	// Coincidence is a 2D position property: z and uniform scale
	// are irrelevant, a moved y is not.
	testing.expect(t, vertices_coincide({1, 2, 9, 2}, {2, 4, -3, 4}))
	testing.expect(t, segment_sliver_skip({1, 2, 9, 2}, {2, 4, -3, 4}))
	testing.expect(t, vertices_coincide({1, 2, 0, 2}, {2, 4, 0, 4}))
	testing.expect(t, !vertices_coincide({1, 2, 0, 2}, {2, 5, 0, 4}))
	ep, eok := divide_endpoint([2][4]f64{{2, 0, 0, 2}, {3, 0, 0, 3}})
	testing.expect(t, eok && segment_sliver_skip(ep[0], ep[1]))
	ep2, eok2 := divide_endpoint([2][4]f64{{-2, 0, 0, 2}, {3, 0, 0, 3}})
	testing.expect(t, eok2 && !segment_sliver_skip(ep2[0], ep2[1]))
	// The smallest positive f64 dpi scales the product to itself;
	// ceil still yields the single admissible pixel.
	min_sub := transmute(f64)u64(1)
	px, st := desired_axis(1, 1, 1, min_sub)
	testing.expect(t, px == 1 && st == .Ok)
	_, nst := desired_axis(1, 1, 1, -min_sub)
	testing.expect_value(t, nst, Status.Invalid)
	// An ordered empty shape passes clip_shape_ok but intersects
	// to nothing.
	testing.expect(t, clip_shape_ok(gpu.Pixel_Box{left = 5, top = 5, right = 5, bottom = 9}))
	_, iok := clip_intersect(gpu.Pixel_Box{left = 5, top = 5, right = 5, bottom = 9}, {100, 100})
	testing.expect(t, !iok)
	testing.expect(t, clip_shape_ok(gpu.Pixel_Box{left = 5, top = 9, right = 5, bottom = 9}))
	// Negative perspective depth is finite hom-clip output (w = -10)
	// that the divide stage refuses outright.
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	pcam := space.Camera{projection = .Perspective, near = 1, far = 500, distance = 120, fov_deg = 90}
	neg, nok := hom_clip(pcam, vp, {20, 10}, -10)
	testing.expect(t, nok && neg[3] == -10 && neg[0] == 10 && neg[1] == -10)
	testing.expect(t, near_f64(neg[2], -5500.0 / 499.0, 1e-9))
	negw := [4][4]f64{{0, 0, 0, -1}, {0, 0, 0, -2}, {0, 0, 0, -1}, {0, 0, 0, -1}}
	_, nwok := divide_prim(negw)
	testing.expect(t, !nwok)
}

// Hand-derived 18-step two-slot trace at ceiling 3 (distinct from
// the earlier 9/11/15-step traces): double acquire, discard-only
// slot rejecting submit, out-of-domain evidence accepted for
// acquire/encode/abort, poll on an idle slot staying Busy even at
// obs 2, drain refused by the other slot, generation-2 reuse ending
// in terminal GPU failure, garbage-field drain closing, and a
// post-close acquire reporting Closed. Codes, slots, pins, and
// legality are asserted step by step.
@(test)
test_decision_replay_trace_verify :: proc(t: ^testing.T) {
	s := dec.fresh(3)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 22, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 22})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 22})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 99, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 22})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 1, obs = 0}), dec.Code.Discard)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 3, gen = 1, extent = 22})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 22})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 1, token = 1, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.slots[1].phase, 3)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 11, obs = 2}), dec.Code.Ok)
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 11})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 1, obs = 3}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 2, gen = 1, extent = 11})
	testing.expect(t, s.pins[0] == dec.pin_of(s.slots[0]) && s.pins[1] == dec.pin_of(s.slots[1]))
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 1, extent = 11})
	testing.expect_value(t, s.pins[0], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 1, obs = 2}), dec.Code.Busy)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 1, extent = 11})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 0, token = 99, dim = 77, obs = 2}), dec.Code.Busy)
	testing.expect(t, s.live && s.legal)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 2}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 1, extent = 22})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 33, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 2, extent = 33})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 2, dim = 33})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 2, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 1, token = 2, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1].phase, 4)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 1}), dec.Code.Busy)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 2, obs = 2}), dec.Code.Gpu_Error)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 2, extent = 33})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 1, extent = 11})
	testing.expect(t, s.legal && s.live)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 1, token = 99, dim = 77, obs = 2}), dec.Code.Ok)
	testing.expect(t, !s.live && s.legal)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 1, obs = 1}), dec.Code.Closed)
	testing.expect_value(t, s.status, dec.Code.Closed)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
}

// Allocation failure through a tracking backing allocator: the
// aimed middle site fails, the counted attempts are exact, and
// freeing the surviving buffers returns outstanding bytes to zero.
// Also the non-power-of-two alloc_ok boundaries and init refusing
// a pool missing exactly one callback without consulting the
// allocator.
@(test)
test_alloc_failure_tracking_verify :: proc(t: ^testing.T) {
	ta := Test_Track_Alloc{backing = context.allocator}
	track_a := mem.Allocator{procedure = test_track_alloc_proc, data = &ta}
	fa := Test_Fail_Alloc{backing = track_a, fail_at = 2}
	a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
	b1, ok1 := alloc_buf(u32, 4, a)
	testing.expect(t, ok1)
	_, ok2 := alloc_buf(u32, 4, a)
	testing.expect(t, !ok2)
	b3, ok3 := alloc_buf(u32, 4, a)
	testing.expect(t, ok3)
	testing.expect_value(t, fa.count, 3)
	testing.expect_value(t, ta.allocs, 2)
	testing.expect_value(t, ta.outstanding, 32)
	if ok1 {delete(b1, a)}
	if ok3 {delete(b3, a)}
	testing.expect_value(t, ta.frees, 2)
	testing.expect_value(t, ta.outstanding, 0)
	// Boundaries for element sizes that are not powers of two.
	lim24 := max(int) / 24
	testing.expect(t, alloc_ok([3]u64, lim24) && !alloc_ok([3]u64, lim24 + 1))
	lim36 := max(int) / 36
	testing.expect(t, alloc_ok([3][3]f32, lim36) && !alloc_ok([3][3]f32, lim36 + 1))
	// A pool missing only its release (or only its make) callback
	// is Invalid before the allocator or renderer are consulted.
	fa2 := Test_Fail_Alloc{backing = context.allocator, fail_at = 1}
	a2 := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa2}
	z1: Composer
	testing.expect_value(t, init(&z1, a2, nil, nil, Pool{make = test_pool_make}).status, Status.Invalid)
	testing.expect_value(t, fa2.count, 0)
	testing.expect(t, is_zero_shell(&z1))
	z2: Composer
	testing.expect_value(t, init(&z2, a2, nil, nil, Pool{release = test_pool_release}).status, Status.Invalid)
	testing.expect_value(t, fa2.count, 0)
	testing.expect(t, is_zero_shell(&z2))
}

// Fresh ownership matrix: a busy-only shell is Owner (never the
// zero-shell Closed path), generation-zero tickets are Stale even
// against a generation-zero slot, ticket copies are independent
// values, sat_add saturates only past the exact ceiling, extent
// codes at fresh corners, and encode refusing phases 2 and 4 as
// Busy with the pin and guard untouched by native calls.
@(test)
test_ownership_matrix_verify :: proc(t: ^testing.T) {
	z: Composer
	z.busy = 1
	testing.expect(t, !is_zero_shell(&z))
	{
		_, r := stats(&z)
		testing.expect_value(t, r.status, Status.Owner)
	}
	testing.expect_value(t, drain(&z).status, Status.Owner)
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	zero_tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 0}
	testing.expect_value(t, check_ticket(&c, &st, zero_tk).status, Status.Stale)
	future_tk := zero_tk
	future_tk.gen = 1
	testing.expect_value(t, check_ticket(&c, &st, future_tk).status, Status.Stale)
	st.dec.slots[0] = dec.Slot{phase = 0, gen = 3, extent = 7}
	good := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 3}
	copied := good
	copied.gen = 99
	testing.expect_value(t, check_ticket(&c, &st, copied).status, Status.Stale)
	testing.expect_value(t, check_ticket(&c, &st, good), ok_result())
	// sat_add: exact-ceiling arrival is not overflow; one past is.
	sa: Storage
	ctr: u64 = 5
	sat_add(&sa, &ctr, 7)
	testing.expect(t, ctr == 12 && !sa.overflow)
	ctr = max(u64) - 3
	sat_add(&sa, &ctr, 3)
	testing.expect(t, ctr == max(u64) && !sa.overflow)
	sat_add(&sa, &ctr, 1)
	testing.expect(t, ctr == max(u64) && sa.overflow)
	testing.expect_value(t, extent_code({0, 0}), u64(0))
	testing.expect_value(t, extent_code({1, 0}), u64(16384))
	testing.expect_value(t, extent_code({0, 1}), u64(1))
	testing.expect_value(t, extent_code({2, 3}), u64(32771))
	testing.expect_value(t, extent_code({4096, 4096}), u64(67112960))
	// Encode phase gates refuse before any native or host call and
	// return Busy without the discard flag.
	for phase in ([2]int{2, 4}) {
		fake_composer(&c, &st)
		st.dec.slots[1] = dec.Slot{phase = phase, gen = 5, extent = 9}
		st.dec.pins[1] = dec.Pin{serial = 5, dim = 9}
		tk := Ticket{owner = rawptr(&c), lifetime = 42, slot = 1, gen = 5}
		_, r := encode(&c, tk, proj.Frame{}, 1, gpu.Pixel_Box{}, false)
		testing.expect_value(t, r.status, Status.Busy)
		testing.expect(t, !r.discard_required)
		testing.expect_value(t, st.failures, u64(1))
		testing.expect_value(t, st.dec.slots[1], dec.Slot{phase = phase, gen = 5, extent = 9})
		testing.expect_value(t, st.dec.pins[1], dec.Pin{serial = 5, dim = 9})
		testing.expect_value(t, c.busy, 0)
	}
}

// Regression for the -o:none heap-dummy failure: gpu.Texture wraps a
// zero-size ObjC object, so new(gpu.Texture) yields nil, and two
// never-read zeroed stack values may share one slot at -o:speed.
// Distinct never-dereferenced identity pointers suffice because
// texture_alias only compares pointer identity.
@(test)
test_texture_alias_identity_latest2 :: proc(t: ^testing.T) {
	ta := (^gpu.Texture)(uintptr(0x30))
	tb := (^gpu.Texture)(uintptr(0x40))
	testing.expect(t, ta != nil && tb != nil && ta != tb)
	empty: Storage
	testing.expect(t, !texture_alias(&empty, ta, tb, 0, 0))
	testing.expect(t, texture_alias(&empty, ta, ta, 0, 0))
	testing.expect(t, texture_alias(&empty, nil, nil, 0, 0))
	testing.expect(t, !texture_alias(&empty, nil, tb, 0, 0))
	st: Storage
	st.banks[1].cells[3] = Cell{occupied = true, lease = Lease{cookie = 55, texture = ta}}
	testing.expect(t, texture_alias(&st, ta, tb, 0, 0))
	testing.expect(t, !texture_alias(&st, ta, tb, 1, 3))
	testing.expect(t, !texture_alias(&st, tb, ta, 0, 0))
	testing.expect(t, live_cookie_dup(&st, 55, 0, 0))
	testing.expect(t, !live_cookie_dup(&st, 55, 1, 3))
	testing.expect(t, !live_cookie_dup(&st, 0, 0, 0))
	// An unoccupied cell carrying the same texture/cookie is invisible.
	st2: Storage
	st2.banks[0].cells[1] = Cell{occupied = false, lease = Lease{cookie = 55, texture = ta}}
	testing.expect(t, !texture_alias(&st2, ta, tb, 1, 1))
	testing.expect(t, !live_cookie_dup(&st2, 55, 1, 1))
}

// Fresh independent vectors at new scales: dyadic premultiply, the
// desired-axis ceil and both capacity gates, the 1/256 divide floor
// at max w 512, a midpoint lerp, orthographic/perspective hom-clip
// exacts on a 200x100 viewport, and collinear-vs-moved triangles.
@(test)
test_numerical_fresh2_vectors :: proc(t: ^testing.T) {
	out, ok := premultiply_rgba({0.375, 0.5, 0.875, 0.25})
	testing.expect(t, ok)
	testing.expect_value(t, out, [4]f32{0.09375, 0.125, 0.21875, 0.25})
	zout, zok := premultiply_rgba({1, 1, 1, 0})
	testing.expect(t, zok)
	testing.expect_value(t, zout, [4]f32{0, 0, 0, 0})
	_, neg_a := premultiply_rgba({0.5, 0.5, 0.5, -0.25})
	testing.expect(t, !neg_a)
	_, neg_g := premultiply_rgba({0.5, -0.5, 0.5, 0.5})
	testing.expect(t, !neg_g)
	px, pxst := desired_axis(2.5, 3, 0.5, 2)
	testing.expect(t, px == 8 && pxst == Status.Ok)
	px2, px2st := desired_axis(100, 1, 1, 1)
	testing.expect(t, px2 == 100 && px2st == Status.Ok)
	_, rst := desired_axis(1, 1, 1, 65)
	testing.expect_value(t, rst, Status.Capacity)
	px3, px3st := desired_axis(4096, 1, 1, 1)
	testing.expect(t, px3 == 4096 && px3st == Status.Ok)
	_, ast := desired_axis(4097, 1, 1, 1)
	testing.expect_value(t, ast, Status.Capacity)
	_, ist := desired_axis(0, 1, 1, 1)
	testing.expect_value(t, ist, Status.Invalid)
	at_floor := [4][4]f64{{0, 0, 0, 512}, {4, 0, 0, 2}, {0, 2, 0, 512}, {0, 0, 2, 512}}
	dv, dok := divide_prim(at_floor)
	testing.expect(t, dok && dv[0][3] == 1 && dv[1][0] == f32(0.0078125) && dv[1][3] == f32(0.00390625))
	below := at_floor
	below[1][3] = 1
	_, bok := divide_prim(below)
	testing.expect(t, !bok)
	lv, lok := lerp4({0, 8, -4, 1}, {4, 0, 4, 5}, 0.5)
	testing.expect(t, lok && lv == [4]f64{2, 4, 0, 3})
	vp := space.Viewport{origin = {10, 20}, width = 200, height = 100}
	ocam := space.Camera{projection = .Orthographic, near = 10, far = 110, distance = 120, fov_deg = 90}
	ctr, cok := hom_clip(ocam, vp, {110, 70}, 60)
	testing.expect(t, cok && ctr == [4]f64{0, 0, 0.5, 1})
	tl, tok := hom_clip(ocam, vp, {10, 20}, 10)
	testing.expect(t, tok && tl == [4]f64{-1, 1, 0, 1})
	pcam := space.Camera{projection = .Perspective, near = 10, far = 110, distance = 120, fov_deg = 90}
	pc, pok := hom_clip(pcam, vp, {210, 120}, 25)
	testing.expect(t, pok && pc[0] == 25 && pc[1] == -25 && pc[2] == 16.5 && pc[3] == 25)
	testing.expect(t, !triangle_ok({0, 0, 0, 1}, {1, 0, 0, 1}, {2, 0, 0, 1}))
	testing.expect(t, triangle_ok({0, 0, 0, 1}, {1, 0, 0, 1}, {2, 1, 0, 1}))
}

// Allocation failure at the first and second sites with exact
// attempt counts, the non-power-of-two alloc_ok boundary at element
// size 5, and init refusing an empty pool before any allocation.
@(test)
test_alloc_failure_fresh2 :: proc(t: ^testing.T) {
	fa1 := Test_Fail_Alloc{backing = context.allocator, fail_at = 1}
	a1 := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa1}
	_, ok1 := alloc_buf(u64, 4, a1)
	testing.expect(t, !ok1)
	testing.expect_value(t, fa1.count, 1)
	fa2 := Test_Fail_Alloc{backing = context.allocator, fail_at = 2}
	a2 := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa2}
	b1, ok2 := alloc_buf(u64, 4, a2)
	testing.expect(t, ok2)
	_, ok3 := alloc_buf(u64, 4, a2)
	testing.expect(t, !ok3)
	testing.expect_value(t, fa2.count, 2)
	if ok2 {delete(b1, a2)}
	lim5 := max(int) / 5
	testing.expect(t, alloc_ok([5]byte, lim5) && !alloc_ok([5]byte, lim5 + 1))
	testing.expect(t, alloc_ok(u64, 0) && !alloc_ok(u64, -1))
	fa3 := Test_Fail_Alloc{backing = context.allocator, fail_at = 1}
	a3 := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa3}
	z: Composer
	testing.expect_value(t, init(&z, a3, nil, nil, Pool{}).status, Status.Invalid)
	testing.expect_value(t, fa3.count, 0)
	testing.expect(t, is_zero_shell(&z))
}

// Fresh ownership edges: sat_add exact-ceiling arrival plus a zero
// delta stays clean, wrong-owner/wrong-slot/wrong-lifetime tickets
// are all Stale while the exact ticket validates, and begin_op
// admits one holder, refuses reentry Busy, and releases cleanly.
@(test)
test_ownership_fresh2 :: proc(t: ^testing.T) {
	sa: Storage
	ctr: u64 = max(u64) - 5
	sat_add(&sa, &ctr, 5)
	testing.expect(t, ctr == max(u64) && !sa.overflow)
	sat_add(&sa, &ctr, 0)
	testing.expect(t, ctr == max(u64) && !sa.overflow)
	sat_add(&sa, &ctr, 1)
	testing.expect(t, ctr == max(u64) && sa.overflow)
	testing.expect_value(t, extent_code({3, 5}), u64(49157))
	testing.expect_value(t, extent_code({0, 7}), u64(7))
	testing.expect_value(t, extent_code({5, 0}), u64(81920))
	c: Composer
	other: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 7, extent = 9}
	good := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 7}
	testing.expect_value(t, check_ticket(&c, &st, good), ok_result())
	wrong_owner := good
	wrong_owner.owner = rawptr(&other)
	testing.expect_value(t, check_ticket(&c, &st, wrong_owner).status, Status.Stale)
	wrong_slot := good
	wrong_slot.slot = 1
	testing.expect_value(t, check_ticket(&c, &st, wrong_slot).status, Status.Stale)
	wrong_life := good
	wrong_life.lifetime = 43
	testing.expect_value(t, check_ticket(&c, &st, wrong_life).status, Status.Stale)
	stg, r1 := begin_op(&c)
	testing.expect_value(t, r1, ok_result())
	testing.expect(t, stg == &st && c.busy == 1)
	_, r2 := begin_op(&c)
	testing.expect_value(t, r2.status, Status.Busy)
	testing.expect_value(t, c.busy, 1)
	end_op(&c)
	testing.expect_value(t, c.busy, 0)
	end_op(nil)
}

// Hand-derived 8-step trace at ceiling 2: discard-only encode keeps
// the pin, submit and poll from phase 3 are Busy, pending abort
// preserves the pin, out-of-domain abort evidence releases it, a
// garbage-field drain closes over both-idle slots, and a post-close
// acquire is Closed. Plus fresh book/fits boundaries.
@(test)
test_decision_replay_trace_fresh2 :: proc(t: ^testing.T) {
	s := dec.fresh(2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 7, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = 1, extent = 7})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 7})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 1, obs = 0}), dec.Code.Discard)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 3, gen = 1, extent = 7})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 7})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 0, token = 1, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 1, obs = 2}), dec.Code.Busy)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 3, gen = 1, extent = 7})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 7})
	testing.expect(t, s.pins[0] == dec.pin_of(s.slots[0]) && s.legal && s.live)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 1, obs = 3}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 1, extent = 7})
	testing.expect_value(t, s.pins[0], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 1, token = 99, dim = 77, obs = 2}), dec.Code.Ok)
	testing.expect(t, !s.live && s.legal)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 5, obs = 1}), dec.Code.Closed)
	testing.expect_value(t, s.status, dec.Code.Closed)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	full, fok := dec.book([][2]int{{2, 3}, {4096, 4096}})
	testing.expect(t, fok && full.count == 2 && full.bytes == 67108888)
	empty, eok := dec.book(nil)
	testing.expect(t, eok && empty == dec.Usage{})
	testing.expect(t, dec.fits(dec.Usage{count = 32, bytes = 134217728}))
	testing.expect(t, !dec.fits(dec.Usage{count = 33, bytes = 0}))
	testing.expect(t, !dec.fits(dec.Usage{count = -1, bytes = 0}))
}

// Fresh dyadic premultiply products at new scales, per-channel
// rejects, desired-axis exact/ratio boundaries, the divide bound
// and 1/256 floor at w=8/1024, hom-clip exacts on a 100x50
// viewport, a quarter lerp, and clip intersection from a negative
// origin.
@(test)
test_numerical_latest_vectors :: proc(t: ^testing.T) {
	out, ok := premultiply_rgba({0.625, 0.375, 0.875, 0.625})
	testing.expect(t, ok)
	testing.expect_value(t, out, [4]f32{0.390625, 0.234375, 0.546875, 0.625})
	out2, ok2 := premultiply_rgba({0.5, 0.25, 0.75, 0.3125})
	testing.expect(t, ok2)
	testing.expect_value(t, out2, [4]f32{0.15625, 0.078125, 0.234375, 0.3125})
	_, ba := premultiply_rgba({0, 0, 0, 1.5})
	testing.expect(t, !ba)
	_, bb := premultiply_rgba({0, 0, -0.25, 1})
	testing.expect(t, !bb)
	_, bi := premultiply_rgba({0, 0, math.inf_f64(-1), 1})
	testing.expect(t, !bi)
	px, pxst := desired_axis(3.5, 2, 0.5, 2)
	testing.expect(t, px == 7 && pxst == Status.Ok)
	px64, px64st := desired_axis(1, 1, 1, 64)
	testing.expect(t, px64 == 64 && px64st == Status.Ok)
	px65, px65st := desired_axis(1.5, 1, 1, 43)
	testing.expect(t, px65 == 65 && px65st == Status.Ok)
	_, rst := desired_axis(0.5, 1, 1, 129)
	testing.expect_value(t, rst, Status.Capacity)
	at_bound := [4][4]f64{{524288, -524288, 262144, 8}, {0, 0, 0, 8}, {0, 0, 0, 8}, {0, 0, 0, 8}}
	dv, dok := divide_prim(at_bound)
	testing.expect(t, dok && dv[0] == [4]f32{65536, -65536, 32768, 1})
	over_bound := at_bound
	over_bound[0][0] = 524296
	_, ook := divide_prim(over_bound)
	testing.expect(t, !ook)
	at_floor := [4][4]f64{{8, 0, 0, 1024}, {0, 0, 0, 4}, {0, 0, 0, 1024}, {0, 0, 0, 1024}}
	fv, fok := divide_prim(at_floor)
	testing.expect(t, fok && fv[0][0] == f32(0.0078125) && fv[1][3] == f32(0.00390625))
	below := at_floor
	below[1][3] = 3
	_, bok := divide_prim(below)
	testing.expect(t, !bok)
	vp := space.Viewport{origin = {5, 5}, width = 100, height = 50}
	ocam := space.Camera{projection = .Orthographic, near = 10, far = 110, distance = 120, fov_deg = 90}
	ctr, cok := hom_clip(ocam, vp, {55, 30}, 35)
	testing.expect(t, cok && ctr == [4]f64{0, 0, 0.25, 1})
	tr, tok := hom_clip(ocam, vp, {105, 5}, 110)
	testing.expect(t, tok && tr == [4]f64{1, 1, 1, 1})
	pcam := space.Camera{projection = .Perspective, near = 10, far = 110, distance = 120, fov_deg = 90}
	pcv, pcok := hom_clip(pcam, vp, {55, 30}, 30)
	testing.expect(t, pcok && pcv == [4]f64{0, 0, 22, 30})
	lv, lok := lerp4({-4, 8, 1, 2}, {4, -8, 3, 6}, 0.25)
	testing.expect(t, lok && lv == [4]f64{-2, 4, 1.5, 3})
	testing.expect(t, !triangle_ok({0, 0, 0, 1}, {1, 1, 0, 1}, {2, 2, 0, 1}))
	testing.expect(t, !triangle_ok({2, 2, 0, 1}, {1, 1, 0, 1}, {0, 0, 0, 1}))
	testing.expect(t, triangle_ok({0, 0, 0, 1}, {1, 1, 0, 1}, {2, 3, 0, 1}))
	neg_box, nbok := clip_intersect(gpu.Pixel_Box{left = -10, top = -5, right = 50, bottom = 60}, {40, 40})
	testing.expect(t, nbok && neg_box == gpu.Pixel_Box{left = 0, top = 0, right = 40, bottom = 40})
	_, ebok := clip_intersect(gpu.Pixel_Box{left = 40, top = 0, right = 50, bottom = 10}, {40, 40})
	testing.expect(t, !ebok)
}

// Hand-derived trace at ceiling 1 on slot 1: double acquire Busy,
// discard-only encode, submit/poll Busy from phase 3, wrong-token
// abort Stale, pending abort preserving the pin, out-of-domain
// abort evidence releasing it, ceiling refusal on reuse, an
// unavailable acquire on the untouched slot, and a garbage-field
// drain closing to zeroed slots/pins. Plus fresh book/reserve
// boundaries ({{1,2},{3,1}} = 20 bytes; bank filled by one 1x2).
@(test)
test_decision_replay_trace_latest :: proc(t: ^testing.T) {
	s := dec.fresh(1)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 2, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 2})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 2})
	testing.expect_value(t, s.slots[0], dec.Slot{})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 9, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 2})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 1, obs = 0}), dec.Code.Discard)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 3, gen = 1, extent = 2})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 2})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 1, token = 1, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 1, obs = 2}), dec.Code.Busy)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 2, obs = 1}), dec.Code.Stale)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 3, gen = 1, extent = 2})
	testing.expect(t, s.legal && s.live)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 2})
	testing.expect(t, s.pins[1] == dec.pin_of(s.slots[1]))
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 9}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 1, extent = 2})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 3, obs = 1}), dec.Code.Exhausted)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 1, extent = 2})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 4, obs = 0}), dec.Code.Unavailable)
	testing.expect_value(t, s.slots[0], dec.Slot{})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 0, token = 99, dim = 77, obs = 2}), dec.Code.Ok)
	testing.expect(t, !s.live && s.legal)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 1, obs = 1}), dec.Code.Closed)
	testing.expect_value(t, s.status, dec.Code.Closed)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	bk, bk_ok := dec.book([][2]int{{1, 2}, {3, 1}})
	testing.expect(t, bk_ok && bk == dec.Usage{count = 2, bytes = 20})
	near_full := dec.Usage{count = 30, bytes = dec.BANK_MAX_BYTES - 8}
	filled, fok := dec.reserve(near_full, 1, 2)
	testing.expect(t, fok && filled == dec.Usage{count = 31, bytes = dec.BANK_MAX_BYTES})
	back, bok := dec.reserve(filled, 1, 1)
	testing.expect(t, !bok && back == filled)
}

// Allocation failure at the third site with exact attempt counts,
// the element-size-7 alloc_ok boundary, note_fail saturation at
// the counter ceiling, a fresh extent code, past/future/negative-
// slot tickets, and the begin_op guard re-admitting after release.
@(test)
test_alloc_ownership_latest :: proc(t: ^testing.T) {
	fa := Test_Fail_Alloc{backing = context.allocator, fail_at = 3}
	a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
	b1, ok1 := alloc_buf(u32, 2, a)
	testing.expect(t, ok1)
	b2, ok2 := alloc_buf(u32, 2, a)
	testing.expect(t, ok2)
	_, ok3 := alloc_buf(u32, 2, a)
	testing.expect(t, !ok3)
	testing.expect_value(t, fa.count, 3)
	if ok1 {delete(b1, a)}
	if ok2 {delete(b2, a)}
	lim7 := max(int) / 7
	testing.expect(t, alloc_ok([7]byte, lim7) && !alloc_ok([7]byte, lim7 + 1))
	testing.expect(t, alloc_ok([7]byte, 0) && !alloc_ok([7]byte, -1))
	st_fail: Storage
	st_fail.failures = max(u64)
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) && st_fail.overflow)
	testing.expect_value(t, extent_code({7, 9}), u64(114697))
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 7, extent = 9}
	good := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 7}
	testing.expect_value(t, check_ticket(&c, &st, good), ok_result())
	past_tk := good
	past_tk.gen = 6
	testing.expect_value(t, check_ticket(&c, &st, past_tk).status, Status.Stale)
	future_tk := good
	future_tk.gen = 8
	testing.expect_value(t, check_ticket(&c, &st, future_tk).status, Status.Stale)
	neg_tk := good
	neg_tk.slot = -1
	testing.expect_value(t, check_ticket(&c, &st, neg_tk).status, Status.Stale)
	_, r1 := begin_op(&c)
	testing.expect_value(t, r1, ok_result())
	testing.expect_value(t, c.busy, 1)
	end_op(&c)
	testing.expect_value(t, c.busy, 0)
	_, r2 := begin_op(&c)
	testing.expect_value(t, r2, ok_result())
	testing.expect_value(t, c.busy, 1)
	end_op(&c)
	testing.expect_value(t, c.busy, 0)
}

// Fresh dyadic vectors at new scales: premultiplies, desired-axis
// products and ratio gates, a max-w-16 divide matrix, the 1/256
// ratio floor at max w 64, hom-clip centre/corner/perspective on a
// new viewport, lerp at t=3/4, both triangle windings, and a
// negative-origin clip.
@(test)
test_numerical_vectors_final :: proc(t: ^testing.T) {
	out, ok := premultiply_rgba({0.875, 0.625, 0.375, 0.875})
	testing.expect(t, ok)
	testing.expect_value(t, out, [4]f32{0.765625, 0.546875, 0.328125, 0.875})
	out2, ok2 := premultiply_rgba({0.75, 0.75, 0.75, 0.75})
	testing.expect(t, ok2)
	testing.expect_value(t, out2, [4]f32{0.5625, 0.5625, 0.5625, 0.75})
	px, pxst := desired_axis(2.5, 2, 1.5, 3)
	testing.expect(t, px == 23 && pxst == Status.Ok)
	px65, px65st := desired_axis(10, 1, 1, 6.5)
	testing.expect(t, px65 == 65 && px65st == Status.Ok)
	_, rst := desired_axis(1, 1, 1, 65)
	testing.expect_value(t, rst, Status.Capacity)
	px4096, p4096st := desired_axis(4096, 1, 1, 1)
	testing.expect(t, px4096 == 4096 && p4096st == Status.Ok)
	_, ost := desired_axis(4096, 1, 1, 2)
	testing.expect_value(t, ost, Status.Capacity)
	mat := [4][4]f64{{48, -16, 256, 16}, {0, 0, 0, 4}, {-8, 8, -8, 16}, {0, 0, 0, 16}}
	dv, dok := divide_prim(mat)
	testing.expect(t, dok && dv[0] == [4]f32{3, -1, 16, 1} && dv[1] == [4]f32{0, 0, 0, 0.25} && dv[2] == [4]f32{-0.5, 0.5, -0.5, 1})
	at_floor := [4][4]f64{{0, 0, 0, 64}, {0, 0, 0, 0.25}, {0, 0, 0, 64}, {0, 0, 0, 64}}
	fv, fok := divide_prim(at_floor)
	testing.expect(t, fok && fv[1][3] == f32(0.00390625) && fv[0][3] == f32(1))
	below := at_floor
	below[1][3] = 0.125
	_, bok := divide_prim(below)
	testing.expect(t, !bok)
	vp := space.Viewport{origin = {10, 20}, width = 200, height = 100}
	ocam := space.Camera{projection = .Orthographic, near = 0, far = 50, distance = 120, fov_deg = 90}
	ctr, cok := hom_clip(ocam, vp, {110, 70}, 25)
	testing.expect(t, cok && ctr == [4]f64{0, 0, 0.5, 1})
	tr, tok := hom_clip(ocam, vp, {210, 20}, 50)
	testing.expect(t, tok && tr == [4]f64{1, 1, 1, 1})
	pcam := space.Camera{projection = .Perspective, near = 0, far = 50, distance = 120, fov_deg = 90}
	pcv, pcok := hom_clip(pcam, vp, {110, 70}, 20)
	testing.expect(t, pcok && pcv == [4]f64{0, 0, 20, 20})
	lv, lok := lerp4({0, 4, -2, 8}, {4, -4, 2, 0}, 0.75)
	testing.expect(t, lok && lv == [4]f64{3, -2, 1, 2})
	testing.expect(t, !triangle_ok({0, 0, 0, 1}, {2, 2, 0, 1}, {4, 4, 0, 1}))
	testing.expect(t, triangle_ok({0, 0, 0, 1}, {2, 2, 0, 1}, {4, 5, 0, 1}))
	cbox, cbok := clip_intersect(gpu.Pixel_Box{left = -20, top = -20, right = 30, bottom = 10}, {20, 40})
	testing.expect(t, cbok && cbox == gpu.Pixel_Box{left = 0, top = 0, right = 20, bottom = 10})
}

// Fresh counterexamples: NaN/negative premultiply channels, all-
// negative and mixed-sign w, the 65536 bound at w=2, coincide
// across w/z/scale, z-distinct collinear and tiny triangle areas, zero-span
// hom-clip, infinite-t lerp between equal endpoints, equal-edge
// body fractions, tiny-logical and infinite-product desired axes,
// and reversed/out-of-i32 clip shapes.
@(test)
test_numerical_counterexamples_final :: proc(t: ^testing.T) {
	_, nan_r := premultiply_rgba({math.nan_f64(), 0, 0, 1})
	testing.expect(t, !nan_r)
	_, nan_a := premultiply_rgba({0, 0, 0, math.nan_f64()})
	testing.expect(t, !nan_a)
	_, neg_a := premultiply_rgba({0, 0, 0, -1})
	testing.expect(t, !neg_a)
	neg_w := [4][4]f64{{0, 0, 0, -2}, {0, 0, 0, -1}, {0, 0, 0, -2}, {0, 0, 0, -2}}
	_, nw_ok := divide_prim(neg_w)
	testing.expect(t, !nw_ok)
	mixed_w := [4][4]f64{{0, 0, 0, 4}, {0, 0, 0, -1}, {0, 0, 0, 4}, {0, 0, 0, 4}}
	_, mw_ok := divide_prim(mixed_w)
	testing.expect(t, !mw_ok)
	at_w2 := [4][4]f64{{131072, 0, 0, 2}, {0, 0, 0, 2}, {0, 0, 0, 2}, {0, 0, 0, 2}}
	bv, bv_ok := divide_prim(at_w2)
	testing.expect(t, bv_ok && bv[0][0] == f32(65536))
	over_w2 := at_w2
	over_w2[0][0] = 131074
	_, ow_ok := divide_prim(over_w2)
	testing.expect(t, !ow_ok)
	nan_prim := [4][4]f64{{0, 0, 0, 1}, {0, math.nan_f64(), 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, np_ok := divide_prim(nan_prim)
	testing.expect(t, !np_ok)
	testing.expect(t, vertices_coincide({2, 2, 99, 2}, {1, 1, -5, 1}))
	testing.expect(t, segment_sliver_skip({2, 2, 99, 2}, {1, 1, -5, 1}))
	testing.expect(t, !vertices_coincide({2, 2, 99, 2}, {1, 2, 99, 1}))
	testing.expect(t, !triangle_ok({0, 0, 0, 1}, {1, 0, 5, 1}, {2, 0, -5, 1}))
	testing.expect(t, triangle_ok({0, 0, 0, 1}, {1, 0, 0, 1}, {0, 1e-30, 0, 1}))
	vp := space.Viewport{origin = {0, 0}, width = 320, height = 240}
	flat_cam := space.Camera{projection = .Orthographic, near = 10, far = 10, distance = 120, fov_deg = 90}
	_, span_ok := hom_clip(flat_cam, vp, {0, 0}, 10)
	testing.expect(t, !span_ok)
	ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	_, nd_ok := hom_clip(ocam, vp, {0, 0}, math.nan_f64())
	testing.expect(t, !nd_ok)
	_, nc_ok := hom_clip(ocam, vp, {math.nan_f64(), 0}, 120)
	testing.expect(t, !nc_ok)
	zero_vp := vp
	zero_vp.width = 0
	_, zv_ok := hom_clip(ocam, zero_vp, {0, 0}, 120)
	testing.expect(t, !zv_ok)
	_, inf_t := lerp4({1, 1, 1, 1}, {1, 1, 1, 1}, math.inf_f64(1))
	testing.expect(t, !inf_t)
	_, nan_t := lerp4({0, 0, 0, 0}, {1, 1, 1, 1}, math.nan_f64())
	testing.expect(t, !nan_t)
	plane := space.Plane{width = 160, height = 100}
	clients := [4]space.Vec2{{60, 80}, {200, 80}, {200, 180}, {60, 180}}
	edge_u := se.Body{left = 160, units = 1}
	_, eu_ok := plane_body_corners(ocam, vp, plane, edge_u, clients, {120, 120, 120, 120})
	testing.expect(t, !eu_ok)
	edge_v := se.Body{top = 100, units = 1}
	_, ev_ok := plane_body_corners(ocam, vp, plane, edge_v, clients, {120, 120, 120, 120})
	testing.expect(t, !ev_ok)
	_, tiny_st := desired_axis(1e-200, 1, 1, 1)
	testing.expect_value(t, tiny_st, Status.Capacity)
	_, inf_prod := desired_axis(1e200, 1e200, 1, 1)
	testing.expect_value(t, inf_prod, Status.Invalid)
	_, neg_dpi := desired_axis(1, 1, 1, -1)
	testing.expect_value(t, neg_dpi, Status.Invalid)
	testing.expect(t, !clip_shape_ok(gpu.Pixel_Box{left = 10, top = 0, right = 9, bottom = 10}))
	testing.expect(t, !clip_shape_ok(gpu.Pixel_Box{left = 0, top = 10, right = 10, bottom = 9}))
	testing.expect(t, !clip_shape_ok(gpu.Pixel_Box{left = 2147483648, top = 0, right = 2147483649, bottom = 1}))
	testing.expect(t, clip_shape_ok(gpu.Pixel_Box{left = -2147483648, top = -2147483648, right = -2147483648, bottom = -2147483648}))
}

// Allocation failure at the fourth site with exact attempt counts,
// tracking-allocator byte accounting (12 + 10 bytes live, then
// freed to zero), the element-size-9 alloc_ok boundary, and init
// refusing pools missing either callback without ever consulting
// the allocator (shell stays zero).
@(test)
test_alloc_failure_final :: proc(t: ^testing.T) {
	fa := Test_Fail_Alloc{backing = context.allocator, fail_at = 4}
	a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
	b1, ok1 := alloc_buf(u8, 1, a)
	b2, ok2 := alloc_buf(u8, 2, a)
	b3, ok3 := alloc_buf(u8, 3, a)
	_, ok4 := alloc_buf(u8, 4, a)
	testing.expect(t, ok1 && ok2 && ok3 && !ok4)
	testing.expect_value(t, fa.count, 4)
	if ok1 {delete(b1, a)}
	if ok2 {delete(b2, a)}
	if ok3 {delete(b3, a)}
	ta := Test_Track_Alloc{backing = context.allocator}
	at := mem.Allocator{procedure = test_track_alloc_proc, data = &ta}
	t1, tok1 := alloc_buf(u32, 3, at)
	t2, tok2 := alloc_buf(u16, 5, at)
	testing.expect(t, tok1 && tok2)
	testing.expect(t, ta.outstanding == 22 && ta.allocs == 2 && ta.frees == 0)
	if tok1 {delete(t1, at)}
	testing.expect(t, ta.outstanding == 10 && ta.frees == 1)
	if tok2 {delete(t2, at)}
	testing.expect(t, ta.outstanding == 0 && ta.allocs == 2 && ta.frees == 2)
	lim9 := max(int) / 9
	testing.expect(t, alloc_ok([9]byte, lim9) && !alloc_ok([9]byte, lim9 + 1))
	testing.expect(t, alloc_ok([9]byte, 0) && !alloc_ok([9]byte, -3))
	fa2 := Test_Fail_Alloc{backing = context.allocator, fail_at = 1}
	a2 := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa2}
	z1: Composer
	pool_no_release := Pool{make = test_pool_make}
	testing.expect_value(t, init(&z1, a2, nil, nil, pool_no_release).status, Status.Invalid)
	testing.expect_value(t, fa2.count, 0)
	testing.expect(t, is_zero_shell(&z1))
	z2: Composer
	pool_no_make := Pool{release = test_pool_release}
	testing.expect_value(t, init(&z2, a2, nil, nil, pool_no_make).status, Status.Invalid)
	testing.expect_value(t, fa2.count, 0)
	testing.expect(t, is_zero_shell(&z2))
}

// Fresh ownership edges: note_fail(nil) is a no-op, sat_add exact
// arrival at the ceiling from a nonzero counter stays clean and
// the next unit saturates, fresh extent codes, nil/lifetime-only
// shells are not zero shells, out-of-range and zero tickets are
// Stale while the exact ticket validates, and begin_op(nil) is
// Owner with no storage.
@(test)
test_ownership_final :: proc(t: ^testing.T) {
	note_fail(nil)
	st_sat: Storage
	ctr: u64 = 10
	sat_add(&st_sat, &ctr, max(u64) - 10)
	testing.expect(t, ctr == max(u64) && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 1)
	testing.expect(t, ctr == max(u64) && st_sat.overflow)
	testing.expect_value(t, extent_code({11, 13}), u64(180237))
	testing.expect_value(t, extent_code({12, 1}), u64(196609))
	testing.expect_value(t, extent_code({0, 0}), u64(0))
	testing.expect(t, !is_zero_shell(nil))
	life_only: Composer
	life_only.lifetime = 1
	testing.expect(t, !is_zero_shell(&life_only))
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 7, extent = 11}
	good := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 7}
	testing.expect_value(t, check_ticket(&c, &st, good), ok_result())
	big_slot := good
	big_slot.slot = 2
	testing.expect_value(t, check_ticket(&c, &st, big_slot).status, Status.Stale)
	neg_slot := good
	neg_slot.slot = -2
	testing.expect_value(t, check_ticket(&c, &st, neg_slot).status, Status.Stale)
	testing.expect_value(t, check_ticket(&c, &st, Ticket{}).status, Status.Stale)
	st_nil, r_nil := begin_op(nil)
	testing.expect(t, st_nil == nil)
	testing.expect_value(t, r_nil.status, Status.Owner)
}

// Hand-derived interleaved trace at ceiling 3: out-of-domain
// acquire and submit evidence succeed, discard-only submit is
// Busy, pending then out-of-domain submit reaches phase 4, an
// out-of-domain poll completes Ok, a negative-evidence abort
// releases the discard slot, generation-2 reuse ends in abort,
// and a closing drain zeroes both slots/pins before a post-close
// Closed acquire. Plus fresh book/reserve/fits boundaries.
@(test)
test_decision_replay_trace_final :: proc(t: ^testing.T) {
	s := dec.fresh(3)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 6, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = 1, extent = 6})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 6})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 4, obs = 3}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 4})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 4})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 2, gen = 1, extent = 6})
	testing.expect(t, s.pins[0] == dec.pin_of(s.slots[0]))
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 1, obs = 0}), dec.Code.Discard)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 3, gen = 1, extent = 4})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 1, token = 1, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 0, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.slots[0].phase, 2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 0, token = 1, obs = 3}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 4, gen = 1, extent = 6})
	testing.expect(t, s.pins[0] == dec.pin_of(s.slots[0]))
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 1, obs = 3}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 1, extent = 6})
	testing.expect_value(t, s.pins[0], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = -1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 1, extent = 4})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect(t, s.legal && s.live)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 9, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 2, extent = 9})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 2, dim = 9})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 2, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 2, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 2, extent = 9})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 0}), dec.Code.Ok)
	testing.expect(t, !s.live && s.legal)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 1, obs = 1}), dec.Code.Closed)
	testing.expect_value(t, s.status, dec.Code.Closed)
	bk, bk_ok := dec.book([][2]int{{2, 5}, {7, 1}})
	testing.expect(t, bk_ok && bk == dec.Usage{count = 2, bytes = 68})
	full_u := dec.Usage{count = 31, bytes = dec.BANK_MAX_BYTES - 4}
	filled, fok := dec.reserve(full_u, 1, 1)
	testing.expect(t, fok && filled == dec.Usage{count = 32, bytes = dec.BANK_MAX_BYTES})
	back, bok := dec.reserve(filled, 1, 1)
	testing.expect(t, !bok && back == filled)
	testing.expect(t, dec.fits(dec.Usage{count = 32, bytes = dec.BANK_MAX_BYTES}))
	testing.expect(t, !dec.fits(dec.Usage{count = 33, bytes = 0}))
	testing.expect(t, !dec.fits(dec.Usage{count = -1, bytes = 0}))
}

// Independent dyadic vectors at fresh scales: premultiply products,
// exact desired-axis products and the 4096 ceiling through
// non-unit factors, a max-w-32 divide matrix with its 1/256 floor,
// hom-clip centre/corners on a 500x250 viewport at origin {50,50},
// lerp4 at t=1/8, and windings of a fresh collinear triple.
@(test)
test_numerical_independent_round2 :: proc(t: ^testing.T) {
	out, ok := premultiply_rgba({0.5, 0.375, 0.25, 0.375})
	testing.expect(t, ok)
	testing.expect_value(t, out, [4]f32{0.1875, 0.140625, 0.09375, 0.375})
	out2, ok2 := premultiply_rgba({0.875, 0.125, 0.625, 0.25})
	testing.expect(t, ok2)
	testing.expect_value(t, out2, [4]f32{0.21875, 0.03125, 0.15625, 0.25})
	px, pxst := desired_axis(1.25, 4, 0.5, 3)
	testing.expect(t, px == 8 && pxst == Status.Ok)
	px4096, p4096st := desired_axis(2048, 2, 1, 1)
	testing.expect(t, px4096 == 4096 && p4096st == Status.Ok)
	_, ost := desired_axis(2048, 2, 1, 2)
	testing.expect_value(t, ost, Status.Capacity)
	_, zero_scale := desired_axis(10, 1, 0, 2)
	testing.expect_value(t, zero_scale, Status.Invalid)
	_, inf_units := desired_axis(10, math.inf_f64(1), 1, 1)
	testing.expect_value(t, inf_units, Status.Invalid)
	mat := [4][4]f64{{64, -32, 32, 32}, {8, 8, 0, 8}, {0, 0, 0, 32}, {-16, 16, 0, 16}}
	dv, dok := divide_prim(mat)
	testing.expect(t, dok && dv[0] == [4]f32{2, -1, 1, 1} && dv[1] == [4]f32{0.25, 0.25, 0, 0.25} && dv[2] == [4]f32{0, 0, 0, 1} && dv[3] == [4]f32{-0.5, 0.5, 0, 0.5})
	at_floor := [4][4]f64{{0, 0, 0, 32}, {0, 0, 0, 0.125}, {0, 0, 0, 32}, {0, 0, 0, 32}}
	fv, fok := divide_prim(at_floor)
	testing.expect(t, fok && fv[1][3] == f32(0.00390625) && fv[0][3] == f32(1))
	below := at_floor
	below[1][3] = 0.0625
	_, bok := divide_prim(below)
	testing.expect(t, !bok)
	vp := space.Viewport{origin = {50, 50}, width = 500, height = 250}
	ocam := space.Camera{projection = .Orthographic, near = 2, far = 102, distance = 120, fov_deg = 90}
	ctr, cok := hom_clip(ocam, vp, {300, 175}, 52)
	testing.expect(t, cok && ctr == [4]f64{0, 0, 0.5, 1})
	tr, tok := hom_clip(ocam, vp, {550, 50}, 102)
	testing.expect(t, tok && tr == [4]f64{1, 1, 1, 1})
	bl, blok := hom_clip(ocam, vp, {50, 300}, 2)
	testing.expect(t, blok && bl == [4]f64{-1, -1, 0, 1})
	pcam := space.Camera{projection = .Perspective, near = 0, far = 50, distance = 120, fov_deg = 90}
	pcv, pcok := hom_clip(pcam, vp, {300, 175}, 25)
	testing.expect(t, pcok && pcv == [4]f64{0, 0, 25, 25})
	lv, lok := lerp4({0, 8, 0, 16}, {8, 0, 16, 0}, 0.125)
	testing.expect(t, lok && lv == [4]f64{1, 7, 2, 14})
	testing.expect(t, !triangle_ok({0, 0, 0, 1}, {4, 4, 7, 1}, {2, 2, -3, 1}))
	testing.expect(t, triangle_ok({0, 0, 0, 1}, {4, 4, 7, 1}, {2, 3, -3, 1}))
}

// Fresh counterexamples: -inf green and +inf alpha premultiply
// rejects, a subnormal-f64 alpha flushing every channel to +0,
// a NaN w component, the inclusive z bound at w=2, a subnormal
// narrowed divide quotient, z-only vertex coincidence collapsing
// a triangle, a ratio-gated desired axis, a negative-origin
// hom-clip corner, a right-inset-only body crop (and its negative
// counterpart), clips lying wholly outside the target, and
// camera/viewport gates at their inclusive bounds.
@(test)
test_numerical_counterexamples_round2 :: proc(t: ^testing.T) {
	_, neg_inf_g := premultiply_rgba({0, math.inf_f64(-1), 0, 1})
	testing.expect(t, !neg_inf_g)
	_, inf_a := premultiply_rgba({0.5, 0.5, 0.5, math.inf_f64(1)})
	testing.expect(t, !inf_a)
	flat, flat_ok := premultiply_rgba({0.5, 0.5, 0.5, 1e-320})
	testing.expect(t, flat_ok)
	for v in flat {
		testing.expect_value(t, transmute(u32)v, u32(0))
	}
	nan_w := [4][4]f64{{0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, math.nan_f64()}}
	_, nw_ok := divide_prim(nan_w)
	testing.expect(t, !nw_ok)
	at_w2 := [4][4]f64{{0, 0, 131072, 2}, {0, 0, 0, 2}, {0, 0, 0, 2}, {0, 0, 0, 2}}
	bv, bv_ok := divide_prim(at_w2)
	testing.expect(t, bv_ok && bv[0][2] == f32(65536))
	over_w2 := at_w2
	over_w2[0][2] = 131074
	_, ow_ok := divide_prim(over_w2)
	testing.expect(t, !ow_ok)
	_, subn_ok := divide_ok_f32(1e-42)
	testing.expect(t, !subn_ok)
	testing.expect(t, segment_sliver_skip({0, 0, 0, 1}, {0, 0, 9, 1}))
	testing.expect(t, !triangle_ok({0, 0, 0, 1}, {0, 0, 9, 1}, {1, 0, 0, 1}))
	_, ratio_st := desired_axis(0.75, 1, 1, 100)
	testing.expect_value(t, ratio_st, Status.Capacity)
	vp_neg := space.Viewport{origin = {-100, -100}, width = 200, height = 100}
	ocam := space.Camera{projection = .Orthographic, near = 0, far = 10, distance = 120, fov_deg = 90}
	nv, nv_ok := hom_clip(ocam, vp_neg, {-100, -100}, 5)
	testing.expect(t, nv_ok && nv == [4]f64{-1, 1, 0.5, 1})
	vp := space.Viewport{origin = {0, 0}, width = 320, height = 240}
	pcam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	plane := space.Plane{width = 200, height = 100}
	clients := [4]space.Vec2{{0, 0}, {320, 0}, {320, 240}, {0, 240}}
	right_only := se.Body{right = 50, units = 1}
	corners, cr_ok := plane_body_corners(pcam, vp, plane, right_only, clients, {120, 120, 120, 120})
	testing.expect(t, cr_ok && corners[0][0] == -1 && corners[0][1] == 1 && corners[1][0] == 0.5 && corners[1][1] == 1 && corners[2][0] == 0.5 && corners[2][1] == -1 && corners[3][0] == -1 && corners[3][1] == -1)
	neg_right := se.Body{right = -1, units = 1}
	_, nr_ok := plane_body_corners(pcam, vp, plane, neg_right, clients, {120, 120, 120, 120})
	testing.expect(t, !nr_ok)
	_, beyond_ok := clip_intersect(gpu.Pixel_Box{left = 60, top = 0, right = 70, bottom = 10}, {50, 50})
	testing.expect(t, !beyond_ok)
	_, before_ok := clip_intersect(gpu.Pixel_Box{left = -200, top = -200, right = -5, bottom = -5}, {50, 50})
	testing.expect(t, !before_ok)
	cam := space.Camera{projection = .Perspective, target = {1e9, -1e9, 0}, yaw_deg = -1e9, pitch_deg = 1e9, distance = 1e9, fov_deg = 170, near = 1e-6, far = 1e9}
	testing.expect(t, camera_ok(cam))
	far_over := cam
	far_over.far = 1000000001
	testing.expect(t, !camera_ok(far_over))
	near_zero := cam
	near_zero.near = 0
	testing.expect(t, !camera_ok(near_zero))
	fov_low := cam
	fov_low.fov_deg = 0.5
	testing.expect(t, !camera_ok(fov_low))
	vp_ok := space.Viewport{origin = {1e9, -1e9}, width = 1e-6, height = 1e9}
	testing.expect(t, viewport_ok(vp_ok))
	narrow := vp_ok
	narrow.width = 9e-7
	testing.expect(t, !viewport_ok(narrow))
}

// Hand-derived single-slot trace at ceiling 2 on slot 1: an
// out-of-domain acquire/encode succeed, poll from the encoded
// phase and abort from the submitted phase are Busy, pending
// submit/poll hold the pin, a terminal poll releases only slot 1,
// unavailable then successful re-acquire reaches generation 2,
// a wrong-token encode is Stale, a bad-index encode is Stale, a
// discard-only drain naming the idle slot is Busy, an
// out-of-domain abort releases, and a garbage-field drain closes
// to zeroed slots/pins. Plus direct advance and fresh book fits.
@(test)
test_decision_replay_trace_round2 :: proc(t: ^testing.T) {
	s := dec.fresh(2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 7, obs = 2}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 7})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 7})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 1, obs = 2}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 2, gen = 1, extent = 7})
	testing.expect(t, s.pins[1] == dec.pin_of(s.slots[1]))
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 1, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, s.slots[1].phase, 2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 7})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 1, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.slots[1].phase, 2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 1, token = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 4, gen = 1, extent = 7})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.slots[1].phase, 4)
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 7})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 1, obs = 2}), dec.Code.Gpu_Error)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 1, extent = 7})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 3, obs = 0}), dec.Code.Unavailable)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 1, extent = 7})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 3, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 2, extent = 3})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 2, dim = 3})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 5, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 1, obs = 1}), dec.Code.Stale)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 2, extent = 3})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 2, token = 2, obs = 1}), dec.Code.Stale)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 2, extent = 3})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 2, obs = 0}), dec.Code.Discard)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 3, gen = 2, extent = 3})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 0, token = 999}), dec.Code.Busy)
	testing.expect(t, s.live && s.legal)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 2, obs = 5}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 2, extent = 3})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 1, token = 12345, dim = 77, obs = -9}), dec.Code.Ok)
	testing.expect(t, !s.live && s.legal)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 2, obs = 1}), dec.Code.Closed)
	adv_in := dec.Slot{phase = 1, gen = 5, extent = 9}
	testing.expect_value(t, dec.advance(adv_in, dec.Event{op = 1, idx = 0, token = 5, obs = 1}, .Ok), dec.Slot{phase = 2, gen = 5, extent = 9})
	testing.expect_value(t, dec.advance(adv_in, dec.Event{op = 1, idx = 0, token = 5, obs = 0}, .Pending), adv_in)
	testing.expect_value(t, dec.advance(dec.Slot{phase = 2, gen = 5, extent = 9}, dec.Event{op = 5, idx = 0}, .Ok), dec.Slot{phase = 0, gen = 5, extent = 9})
	bk, bk_ok := dec.book([][2]int{{3, 7}, {5, 11}})
	testing.expect(t, bk_ok && bk == dec.Usage{count = 2, bytes = 304})
	testing.expect_value(t, dec.raster_bytes(4096, 1), u64(16384))
	testing.expect_value(t, dec.raster_bytes(1, 4096), u64(16384))
	testing.expect_value(t, dec.raster_bytes(4096, 4097), u64(0))
	testing.expect(t, !dec.fits(dec.Usage{count = 32, bytes = dec.BANK_MAX_BYTES + 1}))
}

// Allocation failure at the fifth site with exact attempt counts,
// tracking accounting over 13 + 16 fresh byte sizes, the
// element-size-11 alloc_ok boundary, and init refusing a nil
// composer (Owner) or a nil-procedure allocator (Invalid) without
// consulting the failing allocator. The shell stays zero.
@(test)
test_alloc_failure_round2 :: proc(t: ^testing.T) {
	fa := Test_Fail_Alloc{backing = context.allocator, fail_at = 5}
	a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
	b1, ok1 := alloc_buf(u16, 3, a)
	b2, ok2 := alloc_buf(u8, 7, a)
	b3, ok3 := alloc_buf(u32, 2, a)
	b4, ok4 := alloc_buf(u8, 1, a)
	_, ok5 := alloc_buf(u64, 1, a)
	testing.expect(t, ok1 && ok2 && ok3 && ok4 && !ok5)
	testing.expect_value(t, fa.count, 5)
	if ok1 {delete(b1, a)}
	if ok2 {delete(b2, a)}
	if ok3 {delete(b3, a)}
	if ok4 {delete(b4, a)}
	ta := Test_Track_Alloc{backing = context.allocator}
	at := mem.Allocator{procedure = test_track_alloc_proc, data = &ta}
	t1, tok1 := alloc_buf(u8, 13, at)
	t2, tok2 := alloc_buf(u64, 2, at)
	testing.expect(t, tok1 && tok2)
	testing.expect(t, ta.outstanding == 29 && ta.allocs == 2 && ta.frees == 0)
	if tok1 {delete(t1, at)}
	testing.expect(t, ta.outstanding == 16 && ta.frees == 1)
	if tok2 {delete(t2, at)}
	testing.expect(t, ta.outstanding == 0 && ta.allocs == 2 && ta.frees == 2)
	lim11 := max(int) / 11
	testing.expect(t, alloc_ok([11]byte, lim11) && !alloc_ok([11]byte, lim11 + 1))
	testing.expect(t, alloc_ok([11]byte, 0) && !alloc_ok([11]byte, -2))
	pool_valid := Pool{make = test_pool_make, release = test_pool_release}
	fa2 := Test_Fail_Alloc{backing = context.allocator, fail_at = 1}
	a2 := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa2}
	testing.expect_value(t, init(nil, a2, nil, nil, pool_valid).status, Status.Owner)
	testing.expect_value(t, fa2.count, 0)
	z3: Composer
	testing.expect_value(t, init(&z3, mem.Allocator{}, nil, nil, pool_valid).status, Status.Invalid)
	testing.expect(t, is_zero_shell(&z3))
}

// Fresh ownership edges: a two-step saturating arrival at the
// ceiling (interior stop, exact arrival, then saturation), one
// exact note_fail increment, fresh extent codes, a slot-1 ticket
// validating while its lifetime-mutated, cross-slot, and
// zero-generation copies are Stale, exact ok/fail Result fields,
// and begin_op/end_op re-admission with an idempotent release.
@(test)
test_ownership_round2 :: proc(t: ^testing.T) {
	st_sat: Storage
	ctr: u64 = 3
	sat_add(&st_sat, &ctr, max(u64) - 4)
	testing.expect(t, ctr == max(u64) - 1 && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 1)
	testing.expect(t, ctr == max(u64) && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 1)
	testing.expect(t, ctr == max(u64) && st_sat.overflow)
	st_fail: Storage
	st_fail.failures = 41
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == 42 && !st_fail.overflow)
	testing.expect_value(t, extent_code({17, 19}), u64(278547))
	testing.expect_value(t, extent_code({100, 200}), u64(1638600))
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[1] = dec.Slot{phase = 1, gen = 3, extent = 8}
	good := Ticket{owner = rawptr(&c), lifetime = 42, slot = 1, gen = 3}
	testing.expect_value(t, check_ticket(&c, &st, good), ok_result())
	bad_life := good
	bad_life.lifetime = 43
	testing.expect_value(t, check_ticket(&c, &st, bad_life).status, Status.Stale)
	cross_slot := good
	cross_slot.slot = 0
	testing.expect_value(t, check_ticket(&c, &st, cross_slot).status, Status.Stale)
	zero_gen := good
	zero_gen.gen = 0
	testing.expect_value(t, check_ticket(&c, &st, zero_gen).status, Status.Stale)
	testing.expect_value(t, ok_result(), Result{status = .Ok})
	fr := fail_result(.Capacity)
	testing.expect(t, fr.status == .Capacity && fr.domain == .None && fr.original == 0 && fr.index == 0 && fr.secondary == 0 && !fr.has_index && !fr.discard_required)
	c2: Composer
	st2: Storage
	fake_composer(&c2, &st2)
	st_got, br := begin_op(&c2)
	testing.expect(t, br.status == .Ok && st_got == &st2 && c2.busy == 1)
	end_op(&c2)
	testing.expect_value(t, c2.busy, 0)
	end_op(&c2)
	testing.expect_value(t, c2.busy, 0)
	_, br2 := begin_op(&c2)
	testing.expect(t, br2.status == .Ok && c2.busy == 1)
	end_op(&c2)
}

// fabricate_isolated_degenerate moves only client corner 1
// (kind 1) or only client corner 3 (kind 2) by the exact bilinear
// amount that makes the cropped tr coincide with br (kind 1) or
// the cropped bl coincide with tl (kind 2), so exactly one body
// triangle is degenerate while the complementary triangle keeps
// nonzero area. Verified here against plane_body_corners itself.
fabricate_isolated_degenerate :: proc(t: ^testing.T, host: ^se.Host, cam: space.Camera, vp: space.Viewport, fr: se.Frame_Out, rec_idx: int, kind: int) {
	key := se.Key{epoch = fr.token.epoch, serial = u64(fr.paint[0])}
	plane, gpst := se.get_plane(host, key)
	body, bst := se.body_of(host, key)
	testing.expect(t, gpst == .Ok && bst == .Ok)
	rec := &fr.records[rec_idx]
	hom, hok := plane_body_corners(cam, vp, plane, body, rec.corners_client, rec.depths)
	testing.expect(t, hok)
	base, bok := divide_prim(hom)
	testing.expect(t, bok && triangle_ok(base[0], base[1], base[2]) && triangle_ok(base[0], base[2], base[3]))
	pos: [4][2]f64
	for i in 0 ..< 4 {
		pos[i] = {hom[i][0] / hom[i][3], hom[i][1] / hom[i][3]}
	}
	u0 := body.left / plane.width
	u1 := 1 - body.right / plane.width
	v0 := body.top / plane.height
	v1 := 1 - body.bottom / plane.height
	// Bilinear weights w[cropped][client] for tl, tr, br, bl.
	w := [4][4]f64{
		{(1 - u0) * (1 - v0), u0 * (1 - v0), u0 * v0, (1 - u0) * v0},
		{(1 - u1) * (1 - v0), u1 * (1 - v0), u1 * v0, (1 - u1) * v0},
		{(1 - u1) * (1 - v1), u1 * (1 - v1), u1 * v1, (1 - u1) * v1},
		{(1 - u0) * (1 - v1), u0 * (1 - v1), u0 * v1, (1 - u0) * v1},
	}
	client_idx := 1
	delta: [2]f64
	if kind == 1 {
		denom := w[1][1] - w[2][1]
		testing.expect(t, denom != 0)
		delta = {(pos[2][0] - pos[1][0]) / denom, (pos[2][1] - pos[1][1]) / denom}
	} else {
		client_idx = 3
		denom := w[3][3] - w[0][3]
		testing.expect(t, denom != 0)
		delta = {(pos[0][0] - pos[3][0]) / denom, (pos[0][1] - pos[3][1]) / denom}
	}
	rec.corners_client[client_idx].x += delta[0] * vp.width / 2
	rec.corners_client[client_idx].y += -delta[1] * vp.height / 2
	hom2, hok2 := plane_body_corners(cam, vp, plane, body, rec.corners_client, rec.depths)
	testing.expect(t, hok2)
	div2, dok2 := divide_prim(hom2)
	testing.expect(t, dok2)
	if kind == 1 {
		testing.expect(t, vertices_coincide(div2[1], div2[2]))
		testing.expect(t, !triangle_ok(div2[0], div2[1], div2[2]) && triangle_ok(div2[0], div2[2], div2[3]))
	} else {
		testing.expect(t, vertices_coincide(div2[3], div2[0]))
		testing.expect(t, triangle_ok(div2[0], div2[1], div2[2]) && !triangle_ok(div2[0], div2[2], div2[3]))
	}
}

// encode_guarded geometry edges on a genuine host frame with
// fabricated span/record fields: a zero f64 client span is
// Invalid (wrapped as Host_Error), a narrowed sliver alone is
// Empty, each degenerate body triangle is Invalid, and a
// duplicate paint handle is rejected at its index.
@(test)
test_encode_guarded_geom_edges_latest :: proc(t: ^testing.T) {
	font, fst := typography.named_font("Helvetica")
	testing.expect(t, fst == .Ok)
	style := re.Style {
		font        = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key    = 1,
		wrap        = true,
		cursor      = .Bar,
		foreground  = {0, 0, 0, 1},
		caret       = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}
	cam := space.Camera{projection = .Orthographic, target = {}, distance = 120, fov_deg = 90, near = 1, far = 500}
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	host: se.Host
	testing.expect_value(t, se.init(&host, context.allocator, se.Capacities{planes = 4, links = 4, spans = 64}, cam, vp, style), se.Status.Ok)
	defer se.close(&host)
	body := se.Body{left = 10, top = 10, right = 10, bottom = 10, units = 1}
	back_plane := space.Plane{centre = {-40, 0, 0}, orientation = {0, 0, 0, 1}, width = 160, height = 100, scale = 1, visible = true, billboard = true}
	front_plane := space.Plane{centre = {40, 0, 20}, orientation = {0, 0, 0, 1}, width = 160, height = 100, scale = 1, visible = true, billboard = true}
	_, bst1 := se.add(&host, back_plane, body, "████", false)
	testing.expect_value(t, bst1, se.Status.Ok)
	_, bst2 := se.add(&host, front_plane, body, "", false)
	testing.expect_value(t, bst2, se.Status.Ok)
	link := se.Connector {
		id           = 7,
		from         = se.host_world_anchor(space.Vec3{-150, -20.5, -10}),
		to           = se.host_world_anchor(space.Vec3{150, -20.5, -10}),
		kind         = .Straight,
		stroke_width = 1,
		color        = {1, 0, 0, 1},
	}
	testing.expect_value(t, se.set_connectors(&host, []se.Connector{link}), se.Status.Ok)
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	caps, cpst := se.capacities_of(&host)
	testing.expect_value(t, cpst, se.Status.Ok)
	st.host = &host
	st.capacities = caps
	tkt := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 1}
	st.proj_segs = make([]proj.Segment, 64, context.allocator)
	defer delete(st.proj_segs)
	st.geom_planes = make([][4][4]f32, caps.planes, context.allocator)
	defer delete(st.geom_planes)
	st.banks[0].extent = {320, 240}
	records := make([]space.Plane_Record, caps.planes, context.allocator)
	defer delete(records)
	handles := make([]space.Handle, caps.planes, context.allocator)
	defer delete(handles)
	spans := make([]space.Connector_Span, caps.spans, context.allocator)
	defer delete(spans)
	work := make([]se.Work_Item, caps.planes, context.allocator)
	defer delete(work)
	frame := proj.Frame{pixels = {320, 240}}
	clip := gpu.Pixel_Box{0, 0, 320, 240}
	reset_slot := proc(st: ^Storage) {
		st.dec.slots[0] = dec.Slot{phase = 1, gen = 1, extent = 5243120}
		st.dec.pins[0] = dec.Pin{serial = 1, dim = 5243120}
	}
	fr0, f0st := se.frame(&host, records, handles, spans, work)
	testing.expect_value(t, f0st, se.Status.Ok)
	testing.expect(t, len(fr0.spans) >= 1 && len(fr0.paint) >= 2)
	fr0.spans[0].to_client = fr0.spans[0].from_client
	reset_slot(&st)
	testing.expect_value(t, se.enter(&host), se.Status.Ok)
	_, r0 := encode_guarded(&c, &st, tkt, &st.banks[0], frame, 1, clip, false, fr0)
	se.leave(&host)
	testing.expect(t, r0.status == .Host_Error && r0.original == u64(se.Status.Invalid) && r0.discard_required)
	fr1, f1st := se.frame(&host, records, handles, spans, work)
	testing.expect_value(t, f1st, se.Status.Ok)
	for i in 0 ..< len(fr1.records) {
		fr1.records[i].classification = .Hidden
	}
	fr1.paint = fr1.paint[:0]
	fr1.work = fr1.work[:0]
	for si in 0 ..< len(fr1.spans) {
		fr1.spans[si].from_client = {260 - 1e-9, 210}
		fr1.spans[si].to_client = {260 + 1e-9, 210}
		fr1.spans[si].from_world = {80 - 1e-9, -60, -10}
		fr1.spans[si].to_world = {80 + 1e-9, -60, -10}
	}
	reset_slot(&st)
	testing.expect_value(t, se.enter(&host), se.Status.Ok)
	_, r1 := encode_guarded(&c, &st, tkt, &st.banks[0], frame, 1, clip, false, fr1)
	se.leave(&host)
	testing.expect_value(t, r1.status, Status.Empty)
	testing.expect(t, r1.discard_required)
	fr2, f2st := se.frame(&host, records, handles, spans, work)
	testing.expect_value(t, f2st, se.Status.Ok)
	rec2 := -1
	for ri in 0 ..< len(fr2.records) {
		if fr2.records[ri].handle == fr2.paint[0] {
			rec2 = ri
		}
	}
	testing.expect(t, rec2 >= 0)
	// Moving only client corner 1 makes the cropped TR coincide
	// with BR, degenerating only triangle (0,1,2); the helper
	// asserts (0,2,3) still passes triangle_ok.
	fabricate_isolated_degenerate(t, &host, cam, vp, fr2, rec2, 1)
	reset_slot(&st)
	testing.expect_value(t, se.enter(&host), se.Status.Ok)
	_, r2 := encode_guarded(&c, &st, tkt, &st.banks[0], frame, 1, clip, false, fr2)
	se.leave(&host)
	testing.expect(t, r2.status == .Host_Error && r2.original == u64(se.Status.Invalid) && r2.discard_required)
	fr3, f3st := se.frame(&host, records, handles, spans, work)
	testing.expect_value(t, f3st, se.Status.Ok)
	rec3 := -1
	for ri in 0 ..< len(fr3.records) {
		if fr3.records[ri].handle == fr3.paint[0] {
			rec3 = ri
		}
	}
	testing.expect(t, rec3 >= 0)
	// Moving only client corner 3 makes the cropped BL coincide
	// with TL, degenerating only triangle (0,2,3); the helper
	// asserts (0,1,2) still passes triangle_ok, so this case
	// exercises the second triangle_ok guard in encode_guarded.
	fabricate_isolated_degenerate(t, &host, cam, vp, fr3, rec3, 2)
	reset_slot(&st)
	testing.expect_value(t, se.enter(&host), se.Status.Ok)
	_, r3 := encode_guarded(&c, &st, tkt, &st.banks[0], frame, 1, clip, false, fr3)
	se.leave(&host)
	testing.expect(t, r3.status == .Host_Error && r3.original == u64(se.Status.Invalid) && r3.discard_required)
	fr4, f4st := se.frame(&host, records, handles, spans, work)
	testing.expect_value(t, f4st, se.Status.Ok)
	fr4.paint[1] = fr4.paint[0]
	reset_slot(&st)
	testing.expect_value(t, se.enter(&host), se.Status.Ok)
	_, r4 := encode_guarded(&c, &st, tkt, &st.banks[0], frame, 1, clip, false, fr4)
	se.leave(&host)
	testing.expect(t, r4.status == .Host_Error && r4.index == 1 && r4.has_index && r4.discard_required)
}

// Fresh dyadic vectors at new scales: premultiplies
// {0.625,0.875,0.375,0.75} and {0.1875,0.3125,0.4375,0.625},
// desired axes 13 / 63 / ceil-to-3 / ratio-64 pass and ratio-80
// refusal, a max-w-8 divide matrix, the 1/256 floor at max w 2048
// (min 8 passes, min 4 fails), hom-clip centre/corners and a
// perspective centre on a 640x480 viewport, lerp4 at t=3/8, and a
// top-inset-only body crop (v0=1/4).
@(test)
test_numerical_vectors_audit3 :: proc(t: ^testing.T) {
	out, ok := premultiply_rgba({0.625, 0.875, 0.375, 0.75})
	testing.expect(t, ok && out == [4]f32{0.46875, 0.65625, 0.28125, 0.75})
	out2, ok2 := premultiply_rgba({0.1875, 0.3125, 0.4375, 0.625})
	testing.expect(t, ok2 && out2 == [4]f32{0.1171875, 0.1953125, 0.2734375, 0.625})
	px1, st1 := desired_axis(3.25, 2, 0.5, 4)
	testing.expect(t, px1 == 13 && st1 == .Ok)
	px2, st2 := desired_axis(7, 3, 1.5, 2)
	testing.expect(t, px2 == 63 && st2 == .Ok)
	px3, st3 := desired_axis(2.01, 1, 1, 1)
	testing.expect(t, px3 == 3 && st3 == .Ok)
	px4, st4 := desired_axis(2.5, 8, 2, 4)
	testing.expect(t, px4 == 160 && st4 == .Ok)
	_, st5 := desired_axis(2.5, 8, 2, 5)
	testing.expect_value(t, st5, Status.Capacity)
	mat := [4][4]f64{{16, -8, 4, 8}, {2, 2, 0, 2}, {0, 0, 0, 8}, {-4, 4, -2, 4}}
	dv, dok := divide_prim(mat)
	testing.expect(t, dok && dv[0] == [4]f32{2, -1, 0.5, 1} && dv[1] == [4]f32{0.25, 0.25, 0, 0.25} && dv[2] == [4]f32{0, 0, 0, 1} && dv[3] == [4]f32{-0.5, 0.5, -0.25, 0.5})
	at_floor := [4][4]f64{{0, 0, 0, 2048}, {0, 0, 0, 8}, {0, 0, 0, 2048}, {0, 0, 0, 2048}}
	fv, fok := divide_prim(at_floor)
	testing.expect(t, fok && fv[1][3] == f32(0.00390625) && fv[0][3] == f32(1))
	below := at_floor
	below[1][3] = 4
	_, bok := divide_prim(below)
	testing.expect(t, !bok)
	vp := space.Viewport{origin = {100, 50}, width = 640, height = 480}
	ocam := space.Camera{projection = .Orthographic, near = 4, far = 104, distance = 120, fov_deg = 90}
	ctr, cok := hom_clip(ocam, vp, {420, 290}, 54)
	testing.expect(t, cok && ctr == [4]f64{0, 0, 0.5, 1})
	tr, tok := hom_clip(ocam, vp, {740, 50}, 104)
	testing.expect(t, tok && tr == [4]f64{1, 1, 1, 1})
	bl, blok := hom_clip(ocam, vp, {100, 530}, 4)
	testing.expect(t, blok && bl == [4]f64{-1, -1, 0, 1})
	pcam := space.Camera{projection = .Perspective, near = 0, far = 200, distance = 120, fov_deg = 90}
	pcv, pcok := hom_clip(pcam, vp, {420, 290}, 80)
	testing.expect(t, pcok && pcv == [4]f64{0, 0, 80, 80})
	lv, lok := lerp4({0, 16, 0, 8}, {16, 0, 24, 0}, 0.375)
	testing.expect(t, lok && lv == [4]f64{6, 10, 9, 5})
	vp2 := space.Viewport{origin = {0, 0}, width = 320, height = 240}
	fcam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	plane := space.Plane{width = 200, height = 100}
	clients := [4]space.Vec2{{0, 0}, {320, 0}, {320, 240}, {0, 240}}
	top_only := se.Body{top = 25, units = 1}
	corners, cr_ok := plane_body_corners(fcam, vp2, plane, top_only, clients, {120, 120, 120, 120})
	testing.expect(t, cr_ok && corners[0] == [4]f64{-1, 0.5, 119.0 / 499.0, 1} && corners[1] == [4]f64{1, 0.5, 119.0 / 499.0, 1} && corners[2] == [4]f64{1, -1, 119.0 / 499.0, 1} && corners[3] == [4]f64{-1, -1, 119.0 / 499.0, 1})
}

// Fresh counterexamples: per-channel premultiply rejects (negative
// red, NaN blue, negative alpha), scaled-w triangle/coincidence,
// the inclusive y bound at w=4, infinite viewport height and
// client rejects in hom_clip, negative-scale and negative-zero
// desired axes, a clip wholly below the target and an exact-cover
// clip, and camera/viewport gates at fresh failing values.
@(test)
test_numerical_counterexamples_audit3 :: proc(t: ^testing.T) {
	_, neg_r := premultiply_rgba({-0.25, 0, 0, 1})
	testing.expect(t, !neg_r)
	_, nan_b := premultiply_rgba({0, 0, math.nan_f64(), 1})
	testing.expect(t, !nan_b)
	_, neg_a := premultiply_rgba({0, 0, 0, -0.5})
	testing.expect(t, !neg_a)
	testing.expect(t, triangle_ok({2, 0, 0, 2}, {0, 3, 0, 3}, {0, 0, 0, 1}))
	testing.expect(t, vertices_coincide({2, 2, 5, 2}, {1, 1, -7, 1}))
	testing.expect(t, !vertices_coincide({2, 3, 5, 2}, {1, 1, -7, 1}))
	at_w4 := [4][4]f64{{0, 262144, 0, 4}, {0, 0, 0, 4}, {0, 0, 0, 4}, {0, 0, 0, 4}}
	yv, yv_ok := divide_prim(at_w4)
	testing.expect(t, yv_ok && yv[0][1] == f32(65536))
	over_w4 := at_w4
	over_w4[0][1] = 262148
	_, yw_ok := divide_prim(over_w4)
	testing.expect(t, !yw_ok)
	vp := space.Viewport{origin = {0, 0}, width = 320, height = 240}
	ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	inf_h := vp
	inf_h.height = math.inf_f64(1)
	_, ih_ok := hom_clip(ocam, inf_h, {160, 120}, 120)
	testing.expect(t, !ih_ok)
	_, ic_ok := hom_clip(ocam, vp, {math.inf_f64(-1), 120}, 120)
	testing.expect(t, !ic_ok)
	_, neg_scale := desired_axis(10, 1, -1, 1)
	testing.expect_value(t, neg_scale, Status.Invalid)
	_, neg_zero := desired_axis(-0.0, 1, 1, 1)
	testing.expect_value(t, neg_zero, Status.Invalid)
	_, below_ok := clip_intersect(gpu.Pixel_Box{left = 0, top = 60, right = 10, bottom = 70}, {50, 50})
	testing.expect(t, !below_ok)
	cover, cover_ok := clip_intersect(gpu.Pixel_Box{left = -5, top = -5, right = 55, bottom = 55}, {50, 50})
	testing.expect(t, cover_ok && cover == gpu.Pixel_Box{left = 0, top = 0, right = 50, bottom = 50})
	cam := space.Camera{projection = .Perspective, target = {}, distance = 120, fov_deg = 90, near = 1, far = 500}
	testing.expect(t, camera_ok(cam))
	tiny_dist := cam
	tiny_dist.distance = 5e-7
	testing.expect(t, !camera_ok(tiny_dist))
	inf_yaw := cam
	inf_yaw.yaw_deg = math.inf_f64(1)
	testing.expect(t, !camera_ok(inf_yaw))
	bad_vp := space.Viewport{origin = {math.nan_f64(), 0}, width = 320, height = 240}
	testing.expect(t, !viewport_ok(bad_vp))
	flat_vp := vp
	flat_vp.height = 0
	testing.expect(t, !viewport_ok(flat_vp))
}

// Hand-derived interleaved trace at ceiling 3: out-of-domain
// acquire (obs 3) succeeds, poll from encoded and pending abort
// hold their pins, out-of-domain submit (obs 7) succeeds, a
// discarding encode then a wrong-token abort keep slot 1 pinned,
// generation-2 reuse ends in a terminal GPU poll, and a
// garbage-field drain closes to zeroed slots/pins. Legality and
// the pin mirror are asserted after the pin-moving steps.
@(test)
test_decision_replay_trace_audit3 :: proc(t: ^testing.T) {
	s := dec.fresh(3)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 11, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = 1, extent = 11})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 11})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 22, obs = 3}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 22})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 22})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0].phase, 2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 1, obs = 2}), dec.Code.Busy)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 2, gen = 1, extent = 11})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 11})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 0, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.slots[0].phase, 2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 0, token = 1, obs = 7}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 4, gen = 1, extent = 11})
	testing.expect(t, s.pins[0] == dec.pin_of(s.slots[0]) && s.legal)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 22})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 22})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 1, obs = 0}), dec.Code.Discard)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 3, gen = 1, extent = 22})
	testing.expect(t, s.pins[1] == dec.pin_of(s.slots[1]) && s.legal)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 0}), dec.Code.Busy)
	testing.expect(t, s.live && s.slots[0].phase == 4 && s.slots[1].phase == 3)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 1, obs = 99}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 1, extent = 11})
	testing.expect_value(t, s.pins[0], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 9, obs = 1}), dec.Code.Stale)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 3, gen = 1, extent = 22})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 22})
	testing.expect(t, s.legal)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 4}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 1, extent = 22})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 33, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = 2, extent = 33})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 2, dim = 33})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 2, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 0, token = 2, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0].phase, 4)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 2, obs = 2}), dec.Code.Gpu_Error)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 2, extent = 33})
	testing.expect_value(t, s.pins[0], dec.FREE_PIN)
	testing.expect(t, s.legal)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 1, token = 777, dim = 5, obs = 9}), dec.Code.Ok)
	testing.expect(t, !s.live && s.legal)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 1, obs = 1}), dec.Code.Closed)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.status == .Closed)
	bk, bk_ok := dec.book([][2]int{{7, 3}, {2, 9}})
	testing.expect(t, bk_ok && bk == dec.Usage{count = 2, bytes = 156})
	over := dec.Usage{count = 0, bytes = dec.BANK_MAX_BYTES - 3}
	back, back_ok := dec.reserve(over, 1, 1)
	testing.expect(t, !back_ok && back == over)
}

// Allocation failure at the sixth site with exact attempt counts,
// tracking accounting over 7 + 16 fresh byte sizes, a tracked
// allocation whose failing backing allocator leaves the tracker
// untouched, the element-size-13 alloc_ok boundary, a zero-count
// alloc_buf, and init refusing a nil pool make without consulting
// the failing allocator. The shell stays zero.
@(test)
test_alloc_failure_audit3 :: proc(t: ^testing.T) {
	fa := Test_Fail_Alloc{backing = context.allocator, fail_at = 6}
	a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
	b1, ok1 := alloc_buf(u64, 1, a)
	b2, ok2 := alloc_buf(u8, 9, a)
	b3, ok3 := alloc_buf(u16, 2, a)
	b4, ok4 := alloc_buf(u8, 3, a)
	b5, ok5 := alloc_buf(u32, 1, a)
	_, ok6 := alloc_buf(u8, 5, a)
	testing.expect(t, ok1 && ok2 && ok3 && ok4 && ok5 && !ok6)
	testing.expect_value(t, fa.count, 6)
	if ok1 {delete(b1, a)}
	if ok2 {delete(b2, a)}
	if ok3 {delete(b3, a)}
	if ok4 {delete(b4, a)}
	if ok5 {delete(b5, a)}
	ta := Test_Track_Alloc{backing = context.allocator}
	at := mem.Allocator{procedure = test_track_alloc_proc, data = &ta}
	t1, tok1 := alloc_buf(u8, 7, at)
	t2, tok2 := alloc_buf(u32, 4, at)
	testing.expect(t, tok1 && tok2)
	testing.expect(t, ta.outstanding == 23 && ta.allocs == 2 && ta.frees == 0)
	if tok1 {delete(t1, at)}
	testing.expect(t, ta.outstanding == 16 && ta.frees == 1)
	if tok2 {delete(t2, at)}
	testing.expect(t, ta.outstanding == 0 && ta.allocs == 2 && ta.frees == 2)
	fa2 := Test_Fail_Alloc{backing = context.allocator, fail_at = 2}
	fb := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa2}
	tb := Test_Track_Alloc{backing = fb}
	bt := mem.Allocator{procedure = test_track_alloc_proc, data = &tb}
	s1, sok1 := alloc_buf(u8, 11, bt)
	_, sok2 := alloc_buf(u16, 3, bt)
	testing.expect(t, sok1 && !sok2)
	testing.expect(t, tb.allocs == 1 && tb.outstanding == 11 && tb.frees == 0)
	if sok1 {delete(s1, bt)}
	testing.expect(t, tb.outstanding == 0 && tb.frees == 1)
	lim13 := max(int) / 13
	testing.expect(t, alloc_ok([13]byte, lim13) && !alloc_ok([13]byte, lim13 + 1))
	testing.expect(t, alloc_ok([13]byte, 0) && !alloc_ok([13]byte, -1))
	fa3 := Test_Fail_Alloc{backing = context.allocator, fail_at = 99}
	a3 := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa3}
	zb, zok := alloc_buf(u8, 0, a3)
	testing.expect(t, zok && len(zb) == 0)
	fa4 := Test_Fail_Alloc{backing = context.allocator, fail_at = 1}
	a4 := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa4}
	no_make := Pool{release = test_pool_release}
	z4: Composer
	testing.expect_value(t, init(&z4, a4, nil, nil, no_make).status, Status.Invalid)
	testing.expect_value(t, fa4.count, 0)
	testing.expect(t, is_zero_shell(&z4))
}

// Fresh ownership edges: a saturating arrival from counter 7
// (stop at max-2, a zero delta, exact arrival, then saturation),
// note_fail arriving at the ceiling cleanly and saturating on the
// next call, fresh extent codes, a generation-7 ticket validating
// while its zero-lifetime, nil-owner, and foreign-owner copies are
// Stale, begin_op reporting Owner for a wrong thread even over a
// held guard, destroy_bank_painters as a no-op on an uninited bank,
// bank_usage ignoring an unoccupied cell's bytes, and release_cell
// releasing a nonzero cookie exactly once while a zero-cookie
// occupied cell clears silently.
@(test)
test_ownership_audit3 :: proc(t: ^testing.T) {
	st_sat: Storage
	ctr: u64 = 7
	sat_add(&st_sat, &ctr, max(u64) - 9)
	testing.expect(t, ctr == max(u64) - 2 && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 0)
	testing.expect(t, ctr == max(u64) - 2 && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 2)
	testing.expect(t, ctr == max(u64) && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 1)
	testing.expect(t, ctr == max(u64) && st_sat.overflow)
	st_fail: Storage
	st_fail.failures = max(u64) - 1
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) && !st_fail.overflow)
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) && st_fail.overflow)
	testing.expect_value(t, extent_code({31, 17}), u64(507921))
	testing.expect_value(t, extent_code({4096, 4095}), u64(67112959))
	testing.expect_value(t, extent_code({1, 16383}), u64(32767))
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 7, extent = 8}
	good := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 7}
	testing.expect_value(t, check_ticket(&c, &st, good), ok_result())
	zero_life := good
	zero_life.lifetime = 0
	testing.expect_value(t, check_ticket(&c, &st, zero_life).status, Status.Stale)
	nil_owner := good
	nil_owner.owner = nil
	testing.expect_value(t, check_ticket(&c, &st, nil_owner).status, Status.Stale)
	other: Composer
	alien := good
	alien.owner = rawptr(&other)
	testing.expect_value(t, check_ticket(&c, &st, alien).status, Status.Stale)
	c3: Composer
	st3: Storage
	fake_composer(&c3, &st3)
	c3.thread = thread_id() + 1
	c3.busy = 1
	_, br3 := begin_op(&c3)
	testing.expect(t, br3.status == .Owner && c3.busy == 1)
	bank: Bank
	destroy_bank_painters(&bank)
	destroy_bank_painters(&bank)
	testing.expect(t, !bank.painter_inited && !bank.text_inited)
	bank.cells[0] = Cell{occupied = true, bytes = 100}
	bank.cells[1] = Cell{occupied = true, bytes = 4}
	bank.cells[2] = Cell{bytes = 9999}
	testing.expect_value(t, bank_usage(&bank), dec.Usage{count = 2, bytes = 104})
	cnt: Test_Release_Counter
	st4: Storage
	st4.pool = Pool{user = &cnt, make = test_pool_make, release = test_counting_release}
	st4.banks[1].cells[5] = Cell{occupied = true, lease = Lease{cookie = 977}}
	st4.banks[1].cells[6] = Cell{occupied = true, lease = Lease{cookie = 0}}
	release_cell(&st4, 1, 6)
	testing.expect(t, cnt.calls == 0 && st4.banks[1].cells[6] == Cell{})
	release_cell(&st4, 1, 5)
	testing.expect(t, cnt.calls == 1 && cnt.last_cookie == 977 && st4.banks[1].cells[5] == Cell{})
	release_cell(&st4, 1, 5)
	testing.expect_value(t, cnt.calls, 1)
}

// encode_guarded edges on a genuine host frame with fabricated
// inputs, in refusal order: a span world endpoint past the 1e9
// bound is Host_Error/Invalid at index 0, a clip touching only
// the target's right edge is Empty, a reversed clip is Invalid,
// dpi 30 overflows the 8192 axis gate as Capacity, a 319-wide
// extent mismatches the 320 ceil as Invalid, and finally a
// published stroke width of 2 (alpha 1) is Unsupported at index 0
// in the Host domain. Every refusal lands discard-required.
@(test)
test_encode_guarded_edges_audit3 :: proc(t: ^testing.T) {
	font, fst := typography.named_font("Helvetica")
	testing.expect(t, fst == .Ok)
	style := re.Style {
		font        = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key    = 1,
		wrap        = true,
		cursor      = .Bar,
		foreground  = {0, 0, 0, 1},
		caret       = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}
	cam := space.Camera{projection = .Orthographic, target = {}, distance = 120, fov_deg = 90, near = 1, far = 500}
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	host: se.Host
	testing.expect_value(t, se.init(&host, context.allocator, se.Capacities{planes = 4, links = 4, spans = 64}, cam, vp, style), se.Status.Ok)
	defer se.close(&host)
	body := se.Body{left = 10, top = 10, right = 10, bottom = 10, units = 1}
	back_plane := space.Plane{centre = {-40, 0, 0}, orientation = {0, 0, 0, 1}, width = 160, height = 100, scale = 1, visible = true, billboard = true}
	front_plane := space.Plane{centre = {40, 0, 20}, orientation = {0, 0, 0, 1}, width = 160, height = 100, scale = 1, visible = true, billboard = true}
	_, bst1 := se.add(&host, back_plane, body, "████", false)
	testing.expect_value(t, bst1, se.Status.Ok)
	_, bst2 := se.add(&host, front_plane, body, "", false)
	testing.expect_value(t, bst2, se.Status.Ok)
	link := se.Connector {
		id           = 7,
		from         = se.host_world_anchor(space.Vec3{-150, -20.5, -10}),
		to           = se.host_world_anchor(space.Vec3{150, -20.5, -10}),
		kind         = .Straight,
		stroke_width = 1,
		color        = {1, 0, 0, 1},
	}
	testing.expect_value(t, se.set_connectors(&host, []se.Connector{link}), se.Status.Ok)
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	caps, cpst := se.capacities_of(&host)
	testing.expect_value(t, cpst, se.Status.Ok)
	st.host = &host
	st.capacities = caps
	tkt := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 1}
	st.proj_segs = make([]proj.Segment, 64, context.allocator)
	defer delete(st.proj_segs)
	st.geom_planes = make([][4][4]f32, caps.planes, context.allocator)
	defer delete(st.geom_planes)
	st.banks[0].extent = {320, 240}
	records := make([]space.Plane_Record, caps.planes, context.allocator)
	defer delete(records)
	handles := make([]space.Handle, caps.planes, context.allocator)
	defer delete(handles)
	spans := make([]space.Connector_Span, caps.spans, context.allocator)
	defer delete(spans)
	work := make([]se.Work_Item, caps.planes, context.allocator)
	defer delete(work)
	frame := proj.Frame{pixels = {320, 240}}
	clip := gpu.Pixel_Box{0, 0, 320, 240}
	reset_slot := proc(st: ^Storage) {
		st.dec.slots[0] = dec.Slot{phase = 1, gen = 1, extent = 5243120}
		st.dec.pins[0] = dec.Pin{serial = 1, dim = 5243120}
	}
	fr0, f0st := se.frame(&host, records, handles, spans, work)
	testing.expect_value(t, f0st, se.Status.Ok)
	testing.expect(t, len(fr0.spans) >= 1 && len(fr0.paint) >= 2)
	fr0.spans[0].from_world = {2e9, 0, 0}
	reset_slot(&st)
	testing.expect_value(t, se.enter(&host), se.Status.Ok)
	_, r0 := encode_guarded(&c, &st, tkt, &st.banks[0], frame, 1, clip, false, fr0)
	se.leave(&host)
	testing.expect(t, r0.status == .Host_Error && r0.domain == .Host && r0.original == u64(se.Status.Invalid) && r0.index == 0 && r0.has_index && r0.discard_required)
	fr1, f1st := se.frame(&host, records, handles, spans, work)
	testing.expect_value(t, f1st, se.Status.Ok)
	reset_slot(&st)
	testing.expect_value(t, se.enter(&host), se.Status.Ok)
	_, r1 := encode_guarded(&c, &st, tkt, &st.banks[0], frame, 1, gpu.Pixel_Box{320, 0, 320, 10}, false, fr1)
	se.leave(&host)
	testing.expect(t, r1.status == .Empty && r1.domain == .None && r1.discard_required)
	fr2, f2st := se.frame(&host, records, handles, spans, work)
	testing.expect_value(t, f2st, se.Status.Ok)
	reset_slot(&st)
	testing.expect_value(t, se.enter(&host), se.Status.Ok)
	_, r2 := encode_guarded(&c, &st, tkt, &st.banks[0], frame, 1, gpu.Pixel_Box{10, 10, 5, 20}, false, fr2)
	se.leave(&host)
	testing.expect(t, r2.status == .Invalid && r2.domain == .None && r2.discard_required)
	fr3, f3st := se.frame(&host, records, handles, spans, work)
	testing.expect_value(t, f3st, se.Status.Ok)
	reset_slot(&st)
	testing.expect_value(t, se.enter(&host), se.Status.Ok)
	_, r3 := encode_guarded(&c, &st, tkt, &st.banks[0], frame, 30, clip, false, fr3)
	se.leave(&host)
	testing.expect(t, r3.status == .Capacity && r3.domain == .None && r3.discard_required)
	fr4, f4st := se.frame(&host, records, handles, spans, work)
	testing.expect_value(t, f4st, se.Status.Ok)
	reset_slot(&st)
	testing.expect_value(t, se.enter(&host), se.Status.Ok)
	_, r4 := encode_guarded(&c, &st, tkt, &st.banks[0], proj.Frame{pixels = {319, 240}}, 1, clip, false, fr4)
	se.leave(&host)
	testing.expect(t, r4.status == .Invalid && r4.domain == .None && r4.discard_required)
	link2 := link
	link2.stroke_width = 2
	testing.expect_value(t, se.set_connectors(&host, []se.Connector{link2}), se.Status.Ok)
	fr5, f5st := se.frame(&host, records, handles, spans, work)
	testing.expect_value(t, f5st, se.Status.Ok)
	testing.expect(t, len(fr5.spans) >= 1)
	reset_slot(&st)
	testing.expect_value(t, se.enter(&host), se.Status.Ok)
	_, r5 := encode_guarded(&c, &st, tkt, &st.banks[0], frame, 1, clip, false, fr5)
	se.leave(&host)
	testing.expect(t, r5.status == .Unsupported && r5.domain == .Host && r5.original == 0 && r5.index == 0 && r5.has_index && r5.discard_required)
}

// Fresh dyadic vectors at new scales: premultiplies
// {0.3125,0.6875,0.4375,0.625} -> {25,55,35}/128 and
// {0.875,0.25,0.5,0.3125} -> {0.2734375,0.078125,0.15625,0.3125};
// desired axes 13.5 ceil 14, 22, ceil-only 2, ratio exactly 64 pass
// vs 72 Capacity, and 4097 Capacity; a maxw-16 divide matrix; the
// 1/256 floor at max w 1024 (min 4 pass, 3 fail); hom-clip centre,
// corner and perspective on a 200x100 viewport at origin {30,40};
// lerp4 at t=5/8; and a right-inset-only body crop (u1=3/4).
@(test)
test_numerical_vectors_session_final :: proc(t: ^testing.T) {
	out, ok := premultiply_rgba({0.3125, 0.6875, 0.4375, 0.625})
	testing.expect(t, ok && out == [4]f32{0.1953125, 0.4296875, 0.2734375, 0.625})
	out2, ok2 := premultiply_rgba({0.875, 0.25, 0.5, 0.3125})
	testing.expect(t, ok2 && out2 == [4]f32{0.2734375, 0.078125, 0.15625, 0.3125})
	px1, st1 := desired_axis(4.5, 2, 0.5, 3)
	testing.expect(t, px1 == 14 && st1 == .Ok)
	px2, st2 := desired_axis(2.75, 4, 1, 2)
	testing.expect(t, px2 == 22 && st2 == .Ok)
	px3, st3 := desired_axis(1.25, 1, 1, 1)
	testing.expect(t, px3 == 2 && st3 == .Ok)
	px4, st4 := desired_axis(2, 16, 1, 4)
	testing.expect(t, px4 == 128 && st4 == .Ok)
	_, st5 := desired_axis(2, 16, 1, 4.5)
	testing.expect_value(t, st5, Status.Capacity)
	_, st6 := desired_axis(4097, 1, 1, 1)
	testing.expect_value(t, st6, Status.Capacity)
	mat := [4][4]f64{{32, -16, 8, 16}, {4, 4, 0, 4}, {0, 0, 0, 16}, {-8, 8, -4, 8}}
	dv, dok := divide_prim(mat)
	testing.expect(t, dok && dv[0] == [4]f32{2, -1, 0.5, 1} && dv[1] == [4]f32{0.25, 0.25, 0, 0.25} && dv[2] == [4]f32{0, 0, 0, 1} && dv[3] == [4]f32{-0.5, 0.5, -0.25, 0.5})
	at_floor := [4][4]f64{{0, 0, 0, 1024}, {0, 0, 0, 4}, {0, 0, 0, 1024}, {0, 0, 0, 1024}}
	fv, fok := divide_prim(at_floor)
	testing.expect(t, fok && fv[1][3] == f32(0.00390625) && fv[0][3] == f32(1))
	below := at_floor
	below[1][3] = 3
	_, bok := divide_prim(below)
	testing.expect(t, !bok)
	vp := space.Viewport{origin = {30, 40}, width = 200, height = 100}
	ocam := space.Camera{projection = .Orthographic, near = 2, far = 102, distance = 120, fov_deg = 90}
	ctr, cok := hom_clip(ocam, vp, {130, 90}, 52)
	testing.expect(t, cok && ctr == [4]f64{0, 0, 0.5, 1})
	tr, tok := hom_clip(ocam, vp, {230, 40}, 102)
	testing.expect(t, tok && tr == [4]f64{1, 1, 1, 1})
	pcam := space.Camera{projection = .Perspective, near = 0, far = 50, distance = 120, fov_deg = 90}
	pcv, pcok := hom_clip(pcam, vp, {130, 90}, 25)
	testing.expect(t, pcok && pcv == [4]f64{0, 0, 25, 25})
	lv, lok := lerp4({0, 8, 4, 2}, {8, 0, 12, 6}, 0.625)
	testing.expect(t, lok && lv == [4]f64{5, 3, 9, 4.5})
	vp2 := space.Viewport{origin = {0, 0}, width = 320, height = 240}
	fcam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	plane := space.Plane{width = 160, height = 80}
	clients := [4]space.Vec2{{0, 0}, {320, 0}, {320, 240}, {0, 240}}
	right_only := se.Body{right = 40, units = 1}
	corners, cr_ok := plane_body_corners(fcam, vp2, plane, right_only, clients, {120, 120, 120, 120})
	testing.expect(t, cr_ok && corners[0] == [4]f64{-1, 1, 119.0 / 499.0, 1} && corners[1] == [4]f64{0.5, 1, 119.0 / 499.0, 1} && corners[2] == [4]f64{0.5, -1, 119.0 / 499.0, 1} && corners[3] == [4]f64{-1, -1, 119.0 / 499.0, 1})
}

// Fresh counterexamples: per-channel premultiply rejects (green
// above 1, alpha above 1, +inf red, -inf blue); the inclusive
// 65536 bound at w=8 (524288 pass, 524296 fail) and a narrowed
// subnormal component rejecting divide_prim; a triangle collinear
// only after division rejecting while its y-moved twin passes;
// coincidence across w/z/scale holding and breaking on a moved y;
// a non-sliver endpoint pair; hom_clip rejects for zero span, NaN
// depth, zero-width viewport and infinite client y; desired_axis
// Invalid for zero scale, negative dpi, infinite logical and an
// overflowing product; clip shape/intersection edges; and camera
// and viewport gates at fov 170 pass / yaw 1e9 pass / width 1e9
// pass against their one-step-past failures.
@(test)
test_numerical_counterexamples_session_final :: proc(t: ^testing.T) {
	_, bad_g := premultiply_rgba({0, 1.5, 0, 1})
	testing.expect(t, !bad_g)
	_, bad_a := premultiply_rgba({0, 0, 0, 2})
	testing.expect(t, !bad_a)
	_, bad_inf := premultiply_rgba({math.inf_f64(1), 0, 0, 1})
	testing.expect(t, !bad_inf)
	_, bad_ninf := premultiply_rgba({0, 0, -math.inf_f64(1), 1})
	testing.expect(t, !bad_ninf)
	at_w8 := [4][4]f64{{524288, 0, 0, 8}, {0, 0, 0, 8}, {0, 0, 0, 8}, {0, 0, 0, 8}}
	xv, xv_ok := divide_prim(at_w8)
	testing.expect(t, xv_ok && xv[0][0] == f32(65536))
	over_w8 := at_w8
	over_w8[0][0] = 524296
	_, xw_ok := divide_prim(over_w8)
	testing.expect(t, !xw_ok)
	sub := [4][4]f64{{1e-40, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, sub_ok := divide_prim(sub)
	testing.expect(t, !sub_ok)
	testing.expect(t, !triangle_ok({0, 0, 0, 1}, {2, 0, 0, 2}, {3, 0, 0, 3}))
	testing.expect(t, triangle_ok({0, 0, 0, 1}, {2, 0, 0, 2}, {3, 1, 0, 3}))
	testing.expect(t, vertices_coincide({4, 2, 9, 4}, {1, 0.5, -3, 1}))
	testing.expect(t, !vertices_coincide({4, 3, 9, 4}, {1, 0.5, -3, 1}))
	ep := [2][4]f64{{2, 0, 0, 2}, {3, 1, 0, 3}}
	ediv, eok := divide_endpoint(ep)
	testing.expect(t, eok && !segment_sliver_skip(ediv[0], ediv[1]))
	vp := space.Viewport{origin = {0, 0}, width = 320, height = 240}
	ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	flat_span := space.Camera{projection = .Orthographic, near = 10, far = 10, distance = 120, fov_deg = 90}
	_, fs_ok := hom_clip(flat_span, vp, {160, 120}, 120)
	testing.expect(t, !fs_ok)
	_, nd_ok := hom_clip(ocam, vp, {160, 120}, math.nan_f64())
	testing.expect(t, !nd_ok)
	flat_vp := vp
	flat_vp.width = 0
	_, fw_ok := hom_clip(ocam, flat_vp, {160, 120}, 120)
	testing.expect(t, !fw_ok)
	_, iy_ok := hom_clip(ocam, vp, {160, math.inf_f64(1)}, 120)
	testing.expect(t, !iy_ok)
	_, zero_scale := desired_axis(10, 1, 0, 1)
	testing.expect_value(t, zero_scale, Status.Invalid)
	_, neg_dpi := desired_axis(10, 1, 1, -1)
	testing.expect_value(t, neg_dpi, Status.Invalid)
	_, inf_log := desired_axis(math.inf_f64(1), 1, 1, 1)
	testing.expect_value(t, inf_log, Status.Invalid)
	_, overflow_prod := desired_axis(1e308, 10, 1, 1)
	testing.expect_value(t, overflow_prod, Status.Invalid)
	testing.expect(t, !clip_shape_ok(gpu.Pixel_Box{left = 10, top = 10, right = 5, bottom = 20}))
	testing.expect(t, clip_shape_ok(gpu.Pixel_Box{left = 5, top = 5, right = 5, bottom = 5}))
	part, part_ok := clip_intersect(gpu.Pixel_Box{left = -10, top = 5, right = 30, bottom = 45}, {20, 40})
	testing.expect(t, part_ok && part == gpu.Pixel_Box{left = 0, top = 5, right = 20, bottom = 40})
	_, left_ok := clip_intersect(gpu.Pixel_Box{left = -30, top = 0, right = -10, bottom = 10}, {20, 40})
	testing.expect(t, !left_ok)
	cam := space.Camera{projection = .Perspective, target = {}, distance = 120, fov_deg = 90, near = 1, far = 500}
	testing.expect(t, camera_ok(cam))
	w151 := cam
	w151.fov_deg = 170.5
	testing.expect(t, !camera_ok(w151))
	w170 := cam
	w170.fov_deg = 170
	testing.expect(t, camera_ok(w170))
	big_yaw := cam
	big_yaw.yaw_deg = 1e9
	testing.expect(t, camera_ok(big_yaw))
	past_yaw := cam
	past_yaw.yaw_deg = 1000000001
	testing.expect(t, !camera_ok(past_yaw))
	wide_vp := space.Viewport{origin = {0, 0}, width = 1e9, height = 240}
	testing.expect(t, viewport_ok(wide_vp))
	past_vp := wide_vp
	past_vp.width = 1000000001
	testing.expect(t, !viewport_ok(past_vp))
}

// Hand-derived single-slot trace at ceiling 2 on slot 1: double
// acquire Busy, discarding encode, submit and poll (even obs 2)
// Busy from discard-only, wrong-token abort Stale, pending abort
// holding the pin, out-of-domain abort releasing it, unavailable
// then successful re-acquire to generation 2, poll Busy from
// encoded, abort releasing, garbage-field drain closing to zeroed
// slots/pins, and post-close acquire Closed. Book and reserve
// boundaries close the test.
@(test)
test_decision_replay_trace_session_final :: proc(t: ^testing.T) {
	s := dec.fresh(2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 777, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 777})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 777})
	testing.expect_value(t, dec.pin_of(s.slots[1]), s.pins[1])
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 888, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 777})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 777})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 1, obs = 0}), dec.Code.Discard)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 3, gen = 1, extent = 777})
	testing.expect_value(t, dec.pin_of(s.slots[1]), s.pins[1])
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 1, token = 1, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, s.slots[1].phase, 3)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 1, obs = 2}), dec.Code.Busy)
	testing.expect_value(t, s.slots[1].phase, 3)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 9, obs = 1}), dec.Code.Stale)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 3, gen = 1, extent = 777})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 777})
	testing.expect_value(t, s.status, dec.Code.Stale)
	testing.expect(t, s.legal)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.slots[1].phase, 3)
	testing.expect_value(t, dec.pin_of(s.slots[1]), s.pins[1])
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 4}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 1, extent = 777})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 999, obs = 0}), dec.Code.Unavailable)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 1, extent = 777})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 999, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 2, extent = 999})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 2, dim = 999})
	testing.expect_value(t, dec.pin_of(s.slots[1]), s.pins[1])
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 2, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1].phase, 2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 2, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, s.slots[1].phase, 2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 2, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 2, extent = 999})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 0, token = 555, dim = 3, obs = 9}), dec.Code.Ok)
	testing.expect(t, !s.live && s.legal)
	testing.expect_value(t, s.slots, [2]dec.Slot{})
	testing.expect_value(t, s.pins, [2]dec.Pin{})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 1, obs = 1}), dec.Code.Closed)
	testing.expect_value(t, s.slots, [2]dec.Slot{})
	usage, uok := dec.book([][2]int{{5, 3}, {11, 7}})
	testing.expect(t, uok && usage == dec.Usage{count = 2, bytes = 368})
	filled, fok := dec.reserve(dec.Usage{count = 31, bytes = 134217724}, 1, 1)
	testing.expect(t, fok && filled == dec.Usage{count = 32, bytes = 134217728})
	again, aok := dec.reserve(filled, 1, 1)
	testing.expect(t, !aok && again == filled)
	testing.expect(t, dec.fits(dec.Usage{count = 32, bytes = 134217728}))
	testing.expect(t, !dec.fits(dec.Usage{count = 32, bytes = 134217729}))
	testing.expect(t, !dec.fits(dec.Usage{count = -1, bytes = 0}))
}

// Allocation failure at buffer sites 7 and 8 driven through
// alloc_buf: only the aimed site fails, the other seven succeed
// and are freed, and the attempt count is exact at 8. alloc_ok
// boundaries at element sizes 15 and 17, plus zero/negative
// counts. Init with a pool missing only make (or only release)
// is Invalid with the failing allocator never consulted and the
// shell still zero.
@(test)
test_alloc_failure_session_final :: proc(t: ^testing.T) {
	for fail_at in ([2]int{7, 8}) {
		fa := Test_Fail_Alloc{backing = context.allocator, fail_at = fail_at}
		a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
		bufs: [8][]u8
		oks: [8]bool
		for i in 0 ..< 8 {
			bufs[i], oks[i] = alloc_buf(u8, 4, a)
		}
		for i in 0 ..< 8 {
			testing.expect_value(t, oks[i], i + 1 != fail_at)
			if oks[i] {
				delete(bufs[i], a)
			}
		}
		testing.expect_value(t, fa.count, 8)
	}
	testing.expect(t, alloc_ok([15]u8, max(int) / 15))
	testing.expect(t, !alloc_ok([15]u8, max(int) / 15 + 1))
	testing.expect(t, alloc_ok([17]u8, max(int) / 17))
	testing.expect(t, !alloc_ok([17]u8, max(int) / 17 + 1))
	testing.expect(t, alloc_ok(u8, 0))
	testing.expect(t, !alloc_ok(u8, -1))
	fa := Test_Fail_Alloc{backing = context.allocator, fail_at = 1}
	a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
	z1: Composer
	testing.expect_value(t, init(&z1, a, nil, nil, Pool{release = test_pool_release}).status, Status.Invalid)
	testing.expect_value(t, fa.count, 0)
	testing.expect(t, is_zero_shell(&z1))
	z2: Composer
	testing.expect_value(t, init(&z2, a, nil, nil, Pool{make = test_pool_make}).status, Status.Invalid)
	testing.expect_value(t, fa.count, 0)
	testing.expect(t, is_zero_shell(&z2))
}

// Fresh ownership edges: sat_add arriving at the ceiling from 100
// cleanly then sticking, note_fail saturating from max-2, extent
// codes at fresh sizes, a generation-5 ticket validating while
// its slot/lifetime/owner/generation mutations are Stale, the
// storage-less Closed gate taking precedence over a held guard in
// begin_op, nil-guards on begin_op/end_op, and exact Result
// defaults for ok_result/fail_result.
@(test)
test_ownership_session_final :: proc(t: ^testing.T) {
	st_sat: Storage
	ctr: u64 = 100
	sat_add(&st_sat, &ctr, max(u64) - 101)
	testing.expect(t, ctr == max(u64) - 1 && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 1)
	testing.expect(t, ctr == max(u64) && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 1)
	testing.expect(t, ctr == max(u64) && st_sat.overflow)
	st_fail: Storage
	st_fail.failures = max(u64) - 2
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) - 1 && !st_fail.overflow)
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) && !st_fail.overflow)
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) && st_fail.overflow)
	testing.expect_value(t, extent_code({6, 11}), u64(98315))
	testing.expect_value(t, extent_code({0, 9}), u64(9))
	testing.expect_value(t, extent_code({13, 0}), u64(212992))
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 1, gen = 5, extent = 64}
	good := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 5}
	testing.expect_value(t, check_ticket(&c, &st, good), ok_result())
	cross_slot := good
	cross_slot.slot = 1
	testing.expect_value(t, check_ticket(&c, &st, cross_slot).status, Status.Stale)
	neg_slot := good
	neg_slot.slot = -1
	testing.expect_value(t, check_ticket(&c, &st, neg_slot).status, Status.Stale)
	bad_life := good
	bad_life.lifetime = 41
	testing.expect_value(t, check_ticket(&c, &st, bad_life).status, Status.Stale)
	past_gen := good
	past_gen.gen = 4
	testing.expect_value(t, check_ticket(&c, &st, past_gen).status, Status.Stale)
	future_gen := good
	future_gen.gen = 6
	testing.expect_value(t, check_ticket(&c, &st, future_gen).status, Status.Stale)
	nil_st: Composer
	nil_st.self = &nil_st
	nil_st.thread = thread_id()
	nil_st.busy = 1
	nst, nres := begin_op(&nil_st)
	testing.expect(t, nst == nil && nres.status == .Closed && nil_st.busy == 1)
	bst, bres := begin_op(nil)
	testing.expect(t, bst == nil && bres.status == .Owner)
	end_op(nil)
	testing.expect_value(t, ok_result(), Result{status = .Ok})
	testing.expect_value(t, fail_result(.Stale, .GPU, 9), Result{status = .Stale, domain = .GPU, original = 9})
	testing.expect_value(t, fail_result(.Capacity), Result{status = .Capacity})
}

// Fresh dyadic vectors: premultiplies at sixteenths scaled by
// three-quarters and by 7/16, desired axes at a 19.5 ceil, an exact
// ratio-32 case, a ratio-65 Capacity and an 8192-pixel Capacity, a
// max-w-12 divide matrix, the 1/256 floor at max w 512, hom-clip
// centre/corner/perspective on a fresh 400x200 viewport, lerp4 at
// t=1/4, and a left-inset-only body crop (u from 1/2).
@(test)
test_numerical_vectors_lake :: proc(t: ^testing.T) {
	out, ok := premultiply_rgba({0.4375, 0.8125, 0.1875, 0.75})
	testing.expect(t, ok && out == [4]f32{0.328125, 0.609375, 0.140625, 0.75})
	out2, ok2 := premultiply_rgba({0.25, 0.9375, 0.5625, 0.4375})
	testing.expect(t, ok2 && out2 == [4]f32{0.109375, 0.41015625, 0.24609375, 0.4375})
	px1, st1 := desired_axis(6.5, 3, 0.5, 2)
	testing.expect(t, px1 == 20 && st1 == .Ok)
	px2, st2 := desired_axis(0.75, 8, 1, 2)
	testing.expect(t, px2 == 12 && st2 == .Ok)
	px3, st3 := desired_axis(2, 32, 1, 1)
	testing.expect(t, px3 == 64 && st3 == .Ok)
	_, st4 := desired_axis(1, 65, 1, 1)
	testing.expect_value(t, st4, Status.Capacity)
	_, st5 := desired_axis(2048, 2, 1, 2)
	testing.expect_value(t, st5, Status.Capacity)
	mat := [4][4]f64{{24, -12, 6, 12}, {0.75, 0.75, 0, 3}, {0, 0, 0, 12}, {-6, 6, -3, 6}}
	dv, dok := divide_prim(mat)
	testing.expect(t, dok && dv[0] == [4]f32{2, -1, 0.5, 1} && dv[1] == [4]f32{0.0625, 0.0625, 0, 0.25} && dv[2] == [4]f32{0, 0, 0, 1} && dv[3] == [4]f32{-0.5, 0.5, -0.25, 0.5})
	at_floor := [4][4]f64{{0, 0, 0, 512}, {0, 0, 0, 2}, {0, 0, 0, 512}, {0, 0, 0, 512}}
	fv, fok := divide_prim(at_floor)
	testing.expect(t, fok && fv[1][3] == f32(0.00390625) && fv[0][3] == f32(1))
	below := at_floor
	below[1][3] = 1
	_, bok := divide_prim(below)
	testing.expect(t, !bok)
	vp := space.Viewport{origin = {10, 10}, width = 400, height = 200}
	ocam := space.Camera{projection = .Orthographic, near = 2, far = 102, distance = 120, fov_deg = 90}
	ctr, cok := hom_clip(ocam, vp, {210, 110}, 52)
	testing.expect(t, cok && ctr == [4]f64{0, 0, 0.5, 1})
	tr, tok := hom_clip(ocam, vp, {410, 10}, 102)
	testing.expect(t, tok && tr == [4]f64{1, 1, 1, 1})
	pcam := space.Camera{projection = .Perspective, near = 0, far = 50, distance = 120, fov_deg = 90}
	pcv, pcok := hom_clip(pcam, vp, {210, 110}, 25)
	testing.expect(t, pcok && pcv == [4]f64{0, 0, 25, 25})
	lv, lok := lerp4({0, 16, 8, 4}, {16, 0, 24, 12}, 0.25)
	testing.expect(t, lok && lv == [4]f64{4, 12, 12, 6})
	vp2 := space.Viewport{origin = {0, 0}, width = 320, height = 240}
	fcam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	plane := space.Plane{width = 160, height = 80}
	clients := [4]space.Vec2{{0, 0}, {320, 0}, {320, 240}, {0, 240}}
	left_only := se.Body{left = 80, units = 1}
	corners, cr_ok := plane_body_corners(fcam, vp2, plane, left_only, clients, {120, 120, 120, 120})
	testing.expect(t, cr_ok && corners[0] == [4]f64{0, 1, 119.0 / 499.0, 1} && corners[1] == [4]f64{1, 1, 119.0 / 499.0, 1} && corners[2] == [4]f64{1, -1, 119.0 / 499.0, 1} && corners[3] == [4]f64{0, -1, 119.0 / 499.0, 1})
}

// Fresh counterexamples: premultiply rejects (negative red, blue
// above 1, NaN alpha); the inclusive 65536 bound on the z axis at
// w=4; a uniform-w collinear triangle and its y-moved twin;
// coincidence across w/z/scale and its moved-y counterpart; a
// sliver-skip endpoint pair and its non-skip counterpart; hom_clip
// rejects for NaN client x, infinite depth and negative viewport
// height; desired_axis Invalid for zero logical, negative dpi and
// NaN scale, Capacity at ratio 100; reversed clip shape, a clip
// wholly below the target and a partial intersection; camera and
// viewport gates at fov 170 / distance 1e9 / height 1e9 pass
// against one-step-past failures.
@(test)
test_numerical_counterexamples_lake :: proc(t: ^testing.T) {
	_, bad_r := premultiply_rgba({-0.5, 0, 0, 1})
	testing.expect(t, !bad_r)
	_, bad_b := premultiply_rgba({0, 0, 1.25, 1})
	testing.expect(t, !bad_b)
	_, bad_nan := premultiply_rgba({0, 0, 0, math.nan_f64()})
	testing.expect(t, !bad_nan)
	at_w4 := [4][4]f64{{0, 0, 262144, 4}, {0, 0, 0, 4}, {0, 0, 0, 4}, {0, 0, 0, 4}}
	zv, zv_ok := divide_prim(at_w4)
	testing.expect(t, zv_ok && zv[0][2] == f32(65536))
	over_w4 := at_w4
	over_w4[0][2] = 262148
	_, zw_ok := divide_prim(over_w4)
	testing.expect(t, !zw_ok)
	testing.expect(t, !triangle_ok({0, 0, 0, 1}, {1, 0, 0, 1}, {2, 0, 0, 1}))
	testing.expect(t, triangle_ok({0, 0, 0, 1}, {1, 0, 0, 1}, {2, 1, 0, 1}))
	testing.expect(t, vertices_coincide({6, 3, 7, 6}, {2, 1, -9, 2}))
	testing.expect(t, !vertices_coincide({6, 4, 7, 6}, {2, 1, -9, 2}))
	ep := [2][4]f64{{2, 0, 0, 2}, {3, 0, 0, 3}}
	ediv, eok := divide_endpoint(ep)
	testing.expect(t, eok && segment_sliver_skip(ediv[0], ediv[1]))
	ep2 := [2][4]f64{{2, 0, 0, 2}, {3, 1, 0, 3}}
	ediv2, eok2 := divide_endpoint(ep2)
	testing.expect(t, eok2 && !segment_sliver_skip(ediv2[0], ediv2[1]))
	vp := space.Viewport{origin = {0, 0}, width = 320, height = 240}
	ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	_, nx_ok := hom_clip(ocam, vp, {math.nan_f64(), 120}, 120)
	testing.expect(t, !nx_ok)
	_, id_ok := hom_clip(ocam, vp, {160, 120}, math.inf_f64(1))
	testing.expect(t, !id_ok)
	neg_h := vp
	neg_h.height = -10
	_, nh_ok := hom_clip(ocam, neg_h, {160, 120}, 120)
	testing.expect(t, !nh_ok)
	_, zero_log := desired_axis(0, 1, 1, 1)
	testing.expect_value(t, zero_log, Status.Invalid)
	_, neg_dpi := desired_axis(10, -2, 1, 1)
	testing.expect_value(t, neg_dpi, Status.Invalid)
	_, nan_scale := desired_axis(10, 1, math.nan_f64(), 1)
	testing.expect_value(t, nan_scale, Status.Invalid)
	_, ratio_cap := desired_axis(0.5, 200, 1, 1)
	testing.expect_value(t, ratio_cap, Status.Capacity)
	testing.expect(t, !clip_shape_ok(gpu.Pixel_Box{left = 20, top = 0, right = 10, bottom = 30}))
	_, below_ok := clip_intersect(gpu.Pixel_Box{left = 0, top = 90, right = 10, bottom = 100}, {50, 50})
	testing.expect(t, !below_ok)
	part, part_ok := clip_intersect(gpu.Pixel_Box{left = -5, top = -5, right = 25, bottom = 15}, {20, 40})
	testing.expect(t, part_ok && part == gpu.Pixel_Box{left = 0, top = 0, right = 20, bottom = 15})
	cam := space.Camera{projection = .Perspective, target = {}, distance = 120, fov_deg = 90, near = 1, far = 500}
	testing.expect(t, camera_ok(cam))
	f170 := cam
	f170.fov_deg = 170
	testing.expect(t, camera_ok(f170))
	f171 := cam
	f171.fov_deg = 171
	testing.expect(t, !camera_ok(f171))
	dmax := cam
	dmax.distance = 1e9
	testing.expect(t, camera_ok(dmax))
	dpast := cam
	dpast.distance = 1000000001
	testing.expect(t, !camera_ok(dpast))
	tall_vp := space.Viewport{origin = {0, 0}, width = 320, height = 1e9}
	testing.expect(t, viewport_ok(tall_vp))
	tall_past := tall_vp
	tall_past.height = 1000000001
	testing.expect(t, !viewport_ok(tall_past))
}

// Hand-derived interleaved trace at ceiling 3: out-of-domain
// acquire (obs 2) and encode (obs 3) succeed on separate slots,
// poll from encoded and pending submit hold slot 0, a garbage-field
// drain is Busy while both slots live, out-of-domain submit
// (obs 7) succeeds, a discarding encode on slot 1 rejects poll
// (even obs 2) and holds its pin through a pending abort before an
// out-of-domain abort (obs 6) releases it, a terminal poll
// (obs 2) releases slot 0 keeping gen/extent, generation-2 reuse
// aborts cleanly, and a garbage-field drain closes to zeroed
// slots/pins legally. Book and reserve boundaries close the test:
// {{3,11},{13,2}} books 236 bytes, and a usage four bytes short of
// the bank fills exactly with one 1x1 reserve then refuses.
@(test)
test_decision_replay_trace_lake :: proc(t: ^testing.T) {
	s := dec.fresh(3)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 41, obs = 2}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = 1, extent = 41})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 41})
	testing.expect_value(t, dec.pin_of(s.slots[0]), s.pins[0])
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 82, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 82})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 82})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 1, obs = 3}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0].phase, 2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 1, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 2, gen = 1, extent = 41})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 41})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 0, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.slots[0].phase, 2)
	testing.expect_value(t, dec.pin_of(s.slots[0]), s.pins[0])
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 0, token = 999, dim = 9, obs = 8}), dec.Code.Busy)
	testing.expect(t, s.live && s.slots[0].phase == 2 && s.slots[1].phase == 1)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 0, token = 1, obs = 7}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 4, gen = 1, extent = 41})
	testing.expect(t, s.pins[0] == dec.pin_of(s.slots[0]) && s.legal)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 1, obs = 0}), dec.Code.Discard)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 3, gen = 1, extent = 82})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 1, obs = 2}), dec.Code.Busy)
	testing.expect_value(t, s.slots[1].phase, 3)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.slots[1].phase, 3)
	testing.expect_value(t, dec.pin_of(s.slots[1]), s.pins[1])
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 6}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 1, extent = 82})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 1, obs = 2}), dec.Code.Gpu_Error)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 1, extent = 41})
	testing.expect_value(t, s.pins[0], dec.FREE_PIN)
	testing.expect(t, s.legal)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 43, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = 2, extent = 43})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 2, dim = 43})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 2, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 2, extent = 43})
	testing.expect_value(t, s.pins[0], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 1, token = 123, dim = 77, obs = -3}), dec.Code.Ok)
	testing.expect(t, !s.live && s.legal)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 1, obs = 1}), dec.Code.Closed)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.status == .Closed)
	usage, uok := dec.book([][2]int{{3, 11}, {13, 2}})
	testing.expect(t, uok && usage == dec.Usage{count = 2, bytes = 236})
	filled, fok := dec.reserve(dec.Usage{count = 31, bytes = 134217724}, 1, 1)
	testing.expect(t, fok && filled == dec.Usage{count = 32, bytes = 134217728})
	again, aok := dec.reserve(filled, 1, 1)
	testing.expect(t, !aok && again == filled)
	testing.expect(t, dec.fits(dec.Usage{count = 32, bytes = 134217728}))
	testing.expect(t, !dec.fits(dec.Usage{count = 32, bytes = 134217729}))
}

// Allocation failure at buffer sites 9 and 10 driven through
// alloc_buf: only the aimed site fails, the other nine succeed
// and are freed, and the attempt count is exact at 10. Tracking
// accounting over fresh sizes (11 + 16 = 27 outstanding bytes,
// freed back to zero), alloc_ok boundaries at element sizes 19
// and 21 plus zero/negative counts, and init on a nil composer
// refusing Owner with the failing allocator never consulted.
@(test)
test_alloc_failure_lake :: proc(t: ^testing.T) {
	for fail_at in ([2]int{9, 10}) {
		fa := Test_Fail_Alloc{backing = context.allocator, fail_at = fail_at}
		a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
		bufs: [10][]u8
		oks: [10]bool
		for i in 0 ..< 10 {
			bufs[i], oks[i] = alloc_buf(u8, 6, a)
		}
		for i in 0 ..< 10 {
			testing.expect_value(t, oks[i], i + 1 != fail_at)
			if oks[i] {
				delete(bufs[i], a)
			}
		}
		testing.expect_value(t, fa.count, 10)
	}
	ta := Test_Track_Alloc{backing = context.allocator}
	at := mem.Allocator{procedure = test_track_alloc_proc, data = &ta}
	t1, tok1 := alloc_buf(u8, 11, at)
	t2, tok2 := alloc_buf(u64, 2, at)
	testing.expect(t, tok1 && tok2)
	testing.expect(t, ta.outstanding == 27 && ta.allocs == 2 && ta.frees == 0)
	if tok1 {delete(t1, at)}
	testing.expect(t, ta.outstanding == 16 && ta.frees == 1)
	if tok2 {delete(t2, at)}
	testing.expect(t, ta.outstanding == 0 && ta.allocs == 2 && ta.frees == 2)
	testing.expect(t, alloc_ok([19]u8, max(int) / 19))
	testing.expect(t, !alloc_ok([19]u8, max(int) / 19 + 1))
	testing.expect(t, alloc_ok([21]u8, max(int) / 21))
	testing.expect(t, !alloc_ok([21]u8, max(int) / 21 + 1))
	testing.expect(t, alloc_ok(u8, 0))
	testing.expect(t, !alloc_ok(u8, -1))
	fa := Test_Fail_Alloc{backing = context.allocator, fail_at = 1}
	a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
	testing.expect_value(t, init(nil, a, nil, nil, Pool{make = test_pool_make, release = test_pool_release}).status, Status.Owner)
	testing.expect_value(t, fa.count, 0)
}

// Fresh ownership edges: sat_add arriving at the ceiling from
// 1000 cleanly then sticking on a further delta, note_fail
// arriving at the ceiling from max-3 cleanly then saturating,
// fresh extent codes, a generation-9 slot-1 ticket validating
// while its zero-lifetime, nil-owner, foreign-owner, cross-slot
// and past/future-generation copies are Stale, begin_op reporting
// Owner for a wrong-thread busy shell with the guard untouched,
// destroy_bank_painters as a no-op on an uninited bank, bank_usage
// ignoring an unoccupied cell, and release_cell releasing a
// nonzero cookie exactly once while a zero-cookie occupied cell
// clears silently.
@(test)
test_ownership_lake :: proc(t: ^testing.T) {
	st_sat: Storage
	ctr: u64 = 1000
	sat_add(&st_sat, &ctr, max(u64) - 1001)
	testing.expect(t, ctr == max(u64) - 1 && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 1)
	testing.expect(t, ctr == max(u64) && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 5)
	testing.expect(t, ctr == max(u64) && st_sat.overflow)
	st_fail: Storage
	st_fail.failures = max(u64) - 3
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) - 2 && !st_fail.overflow)
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) - 1 && !st_fail.overflow)
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) && !st_fail.overflow)
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) && st_fail.overflow)
	testing.expect_value(t, extent_code({21, 3}), u64(344067))
	testing.expect_value(t, extent_code({0, 4095}), u64(4095))
	testing.expect_value(t, extent_code({256, 0}), u64(4194304))
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[1] = dec.Slot{phase = 2, gen = 9, extent = 128}
	good := Ticket{owner = rawptr(&c), lifetime = 42, slot = 1, gen = 9}
	testing.expect_value(t, check_ticket(&c, &st, good), ok_result())
	zero_life := good
	zero_life.lifetime = 0
	testing.expect_value(t, check_ticket(&c, &st, zero_life).status, Status.Stale)
	nil_owner := good
	nil_owner.owner = nil
	testing.expect_value(t, check_ticket(&c, &st, nil_owner).status, Status.Stale)
	other: Composer
	alien := good
	alien.owner = rawptr(&other)
	testing.expect_value(t, check_ticket(&c, &st, alien).status, Status.Stale)
	cross_slot := good
	cross_slot.slot = 0
	testing.expect_value(t, check_ticket(&c, &st, cross_slot).status, Status.Stale)
	past_gen := good
	past_gen.gen = 8
	testing.expect_value(t, check_ticket(&c, &st, past_gen).status, Status.Stale)
	future_gen := good
	future_gen.gen = 10
	testing.expect_value(t, check_ticket(&c, &st, future_gen).status, Status.Stale)
	c3: Composer
	st3: Storage
	fake_composer(&c3, &st3)
	c3.thread = thread_id() + 1
	c3.busy = 1
	_, br3 := begin_op(&c3)
	testing.expect(t, br3.status == .Owner && c3.busy == 1)
	bank: Bank
	destroy_bank_painters(&bank)
	destroy_bank_painters(&bank)
	testing.expect(t, !bank.painter_inited && !bank.text_inited)
	bank.cells[0] = Cell{occupied = true, bytes = 64}
	bank.cells[1] = Cell{occupied = true, bytes = 40}
	bank.cells[2] = Cell{bytes = 7777}
	testing.expect_value(t, bank_usage(&bank), dec.Usage{count = 2, bytes = 104})
	cnt: Test_Release_Counter
	st4: Storage
	st4.pool = Pool{user = &cnt, make = test_pool_make, release = test_counting_release}
	st4.banks[0].cells[7] = Cell{occupied = true, lease = Lease{cookie = 12345}}
	st4.banks[0].cells[8] = Cell{occupied = true, lease = Lease{cookie = 0}}
	release_cell(&st4, 0, 8)
	testing.expect(t, cnt.calls == 0 && st4.banks[0].cells[8] == Cell{})
	release_cell(&st4, 0, 7)
	testing.expect(t, cnt.calls == 1 && cnt.last_cookie == 12345 && st4.banks[0].cells[7] == Cell{})
	release_cell(&st4, 0, 7)
	testing.expect_value(t, cnt.calls, 1)
}

// Fresh dyadic vectors: premultiply {0.625,0.3125,0.875,0.75} and
// {0.375,0.6875,0.1875,0.875} scaled by alpha; exact desired_axis
// products 12.75 ceils to 13, 27 exact, ratio exactly 64 passes and
// a 6144 product refuses Capacity; a max-w-16 divide matrix; the
// ratio floor at max w 1024 (min 4 passes at 1/256, min 3 fails);
// hom-clip centre/corner/perspective on a 600x300 viewport at
// origin {25,75}; lerp4 at t=3/8; and a combined left+bottom body
// crop (u0=1/4, v1=3/4) with corners x=-0.5/1 and y=1/-0.5.
@(test)
test_numerical_vectors_mesa :: proc(t: ^testing.T) {
	out, ok := premultiply_rgba({0.625, 0.3125, 0.875, 0.75})
	testing.expect(t, ok && out == [4]f32{0.46875, 0.234375, 0.65625, 0.75})
	out2, ok2 := premultiply_rgba({0.375, 0.6875, 0.1875, 0.875})
	testing.expect(t, ok2 && out2 == [4]f32{0.328125, 0.6015625, 0.1640625, 0.875})
	px1, st1 := desired_axis(4.25, 2, 0.5, 3)
	testing.expect(t, px1 == 13 && st1 == .Ok)
	px2, st2 := desired_axis(9, 4, 0.25, 3)
	testing.expect(t, px2 == 27 && st2 == .Ok)
	px3, st3 := desired_axis(2, 16, 1, 4)
	testing.expect(t, px3 == 128 && st3 == .Ok)
	_, st4 := desired_axis(1024, 2, 1, 3)
	testing.expect_value(t, st4, Status.Capacity)
	mat := [4][4]f64{{24, -8, 4, 16}, {0.5, 0.25, 0, 4}, {0, 0, 0, 16}, {-4, 2, -2, 8}}
	dv, dok := divide_prim(mat)
	testing.expect(t, dok && dv[0] == [4]f32{1.5, -0.5, 0.25, 1} && dv[1] == [4]f32{0.03125, 0.015625, 0, 0.25} && dv[2] == [4]f32{0, 0, 0, 1} && dv[3] == [4]f32{-0.25, 0.125, -0.125, 0.5})
	at_floor := [4][4]f64{{0, 0, 0, 1024}, {0, 0, 0, 4}, {0, 0, 0, 1024}, {0, 0, 0, 1024}}
	fv, fok := divide_prim(at_floor)
	testing.expect(t, fok && fv[1][3] == f32(0.00390625) && fv[0][3] == f32(1))
	below := at_floor
	below[1][3] = 3
	_, bok := divide_prim(below)
	testing.expect(t, !bok)
	vp := space.Viewport{origin = {25, 75}, width = 600, height = 300}
	ocam := space.Camera{projection = .Orthographic, near = 4, far = 104, distance = 120, fov_deg = 90}
	ctr, cok := hom_clip(ocam, vp, {325, 225}, 54)
	testing.expect(t, cok && ctr == [4]f64{0, 0, 0.5, 1})
	tr, tok := hom_clip(ocam, vp, {625, 75}, 104)
	testing.expect(t, tok && tr == [4]f64{1, 1, 1, 1})
	pcam := space.Camera{projection = .Perspective, near = 0, far = 40, distance = 120, fov_deg = 90}
	pcv, pcok := hom_clip(pcam, vp, {325, 225}, 20)
	testing.expect(t, pcok && pcv == [4]f64{0, 0, 20, 20})
	lv, lok := lerp4({-4, 8, 2, 0}, {12, 0, 10, 8}, 0.375)
	testing.expect(t, lok && lv == [4]f64{2, 5, 5, 3})
	vp2 := space.Viewport{origin = {0, 0}, width = 800, height = 400}
	fcam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	plane := space.Plane{width = 200, height = 100}
	clients := [4]space.Vec2{{0, 0}, {800, 0}, {800, 400}, {0, 400}}
	left_bottom := se.Body{left = 50, bottom = 25, units = 1}
	corners, cr_ok := plane_body_corners(fcam, vp2, plane, left_bottom, clients, {120, 120, 120, 120})
	testing.expect(t, cr_ok && corners[0] == [4]f64{-0.5, 1, 119.0 / 499.0, 1} && corners[1] == [4]f64{1, 1, 119.0 / 499.0, 1} && corners[2] == [4]f64{1, -0.5, 119.0 / 499.0, 1} && corners[3] == [4]f64{-0.5, -0.5, 119.0 / 499.0, 1})
}

// Fresh counterexamples: premultiply rejects (negative green,
// alpha above 1, NaN green); the inclusive 65536 bound on the y
// axis at w=8; a vertical collinear triangle and its x-moved twin;
// coincidence across w/z/scale and its moved-y counterpart; a
// sliver-skip endpoint pair and its non-skip counterpart;
// hom_clip rejects for infinite client y, NaN depth and a
// zero-width viewport; desired_axis Invalid for zero scale,
// infinite units and negative logical, Capacity at ratio 100;
// a bottom-reversed clip shape, a clip wholly left of the target
// and a partial intersection; camera near/far/pitch gates at the
// inclusive bounds against one-step-past failures, and a viewport
// origin at 1e9 against 1e9+1.
@(test)
test_numerical_counterexamples_mesa :: proc(t: ^testing.T) {
	_, bad_g := premultiply_rgba({0, -0.25, 0, 1})
	testing.expect(t, !bad_g)
	_, bad_a := premultiply_rgba({0, 0, 0, 1.5})
	testing.expect(t, !bad_a)
	_, bad_nan := premultiply_rgba({0, math.nan_f64(), 0, 1})
	testing.expect(t, !bad_nan)
	at_w8 := [4][4]f64{{0, 524288, 0, 8}, {0, 0, 0, 8}, {0, 0, 0, 8}, {0, 0, 0, 8}}
	yv, yv_ok := divide_prim(at_w8)
	testing.expect(t, yv_ok && yv[0][1] == f32(65536))
	over_w8 := at_w8
	over_w8[0][1] = 524296
	_, yw_ok := divide_prim(over_w8)
	testing.expect(t, !yw_ok)
	testing.expect(t, !triangle_ok({1, 1, 0, 1}, {1, 2, 0, 1}, {1, 3, 0, 1}))
	testing.expect(t, triangle_ok({1, 1, 0, 1}, {1, 2, 0, 1}, {2, 2, 0, 1}))
	testing.expect(t, vertices_coincide({8, 4, 3, 8}, {2, 1, -7, 2}))
	testing.expect(t, !vertices_coincide({8, 5, 3, 8}, {2, 1, -7, 2}))
	ep := [2][4]f64{{4, 2, 0, 4}, {5, 2.5, 9, 5}}
	ediv, eok := divide_endpoint(ep)
	testing.expect(t, eok && segment_sliver_skip(ediv[0], ediv[1]))
	ep2 := [2][4]f64{{4, 2, 0, 4}, {5, 3, 9, 5}}
	ediv2, eok2 := divide_endpoint(ep2)
	testing.expect(t, eok2 && !segment_sliver_skip(ediv2[0], ediv2[1]))
	vp := space.Viewport{origin = {0, 0}, width = 320, height = 240}
	ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	_, iy_ok := hom_clip(ocam, vp, {160, math.inf_f64(1)}, 120)
	testing.expect(t, !iy_ok)
	_, nd_ok := hom_clip(ocam, vp, {160, 120}, math.nan_f64())
	testing.expect(t, !nd_ok)
	zero_w := vp
	zero_w.width = 0
	_, zw_ok := hom_clip(ocam, zero_w, {160, 120}, 120)
	testing.expect(t, !zw_ok)
	_, zero_scale := desired_axis(10, 1, 0, 1)
	testing.expect_value(t, zero_scale, Status.Invalid)
	_, inf_units := desired_axis(10, math.inf_f64(1), 1, 1)
	testing.expect_value(t, inf_units, Status.Invalid)
	_, neg_log := desired_axis(-3, 1, 1, 1)
	testing.expect_value(t, neg_log, Status.Invalid)
	_, ratio_cap := desired_axis(2, 100, 1, 1)
	testing.expect_value(t, ratio_cap, Status.Capacity)
	testing.expect(t, !clip_shape_ok(gpu.Pixel_Box{left = 0, top = 30, right = 20, bottom = 10}))
	_, left_ok := clip_intersect(gpu.Pixel_Box{left = -50, top = 0, right = -10, bottom = 20}, {40, 40})
	testing.expect(t, !left_ok)
	part, part_ok := clip_intersect(gpu.Pixel_Box{left = -10, top = 5, right = 35, bottom = 45}, {20, 40})
	testing.expect(t, part_ok && part == gpu.Pixel_Box{left = 0, top = 5, right = 20, bottom = 40})
	cam := space.Camera{projection = .Perspective, target = {}, distance = 120, fov_deg = 90, near = 1e-6, far = 500}
	testing.expect(t, camera_ok(cam))
	far_max := cam
	far_max.far = 1e9
	testing.expect(t, camera_ok(far_max))
	far_past := cam
	far_past.far = 1000000001
	testing.expect(t, !camera_ok(far_past))
	pitch_max := cam
	pitch_max.pitch_deg = 1e9
	testing.expect(t, camera_ok(pitch_max))
	pitch_past := cam
	pitch_past.pitch_deg = 1000000001
	testing.expect(t, !camera_ok(pitch_past))
	near_zero := cam
	near_zero.near = 0
	testing.expect(t, !camera_ok(near_zero))
	orig_vp := space.Viewport{origin = {1e9, 0}, width = 320, height = 240}
	testing.expect(t, viewport_ok(orig_vp))
	orig_past := orig_vp
	orig_past.origin.x = 1000000001
	testing.expect(t, !viewport_ok(orig_past))
}

// Hand-derived slot-1 trace at ceiling 2: out-of-domain acquire
// (obs 4), double acquire Busy, discarding encode (obs 0) then
// submit/poll Busy from discard-only, pending abort holding the
// pin, wrong-token abort Stale leaving slot/pin untouched, drain
// Busy while slot 1 lives, out-of-domain abort (obs -2) releasing
// it, generation-2 reuse through encode/poll-Busy/pending-submit/
// out-of-domain-submit (obs 4), submitted abort Busy, pending poll,
// terminal poll (obs 2) freeing only slot 1; then an unavailable
// acquire on slot 0, a successful one, garbage drain Busy over the
// other slot, abort, and a garbage-field drain closing to zeroed
// slots/pins legally. Book {{5,7},{11,3}} is 272 bytes; a 2x1
// reserve fills the bank exactly from 8 bytes short, then refuses.
@(test)
test_decision_replay_trace_mesa :: proc(t: ^testing.T) {
	s := dec.fresh(2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 97, obs = 4}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 97})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 97})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 5, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 1, extent = 97})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 1, obs = 0}), dec.Code.Discard)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 3, gen = 1, extent = 97})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 1, token = 1, obs = 2}), dec.Code.Busy)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 1, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, s.slots[1].phase, 3)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.slots[1].phase, 3)
	testing.expect_value(t, dec.pin_of(s.slots[1]), s.pins[1])
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 9, obs = 5}), dec.Code.Stale)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 3, gen = 1, extent = 97})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 1, dim = 97})
	testing.expect(t, s.legal && s.live)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 0, token = 0, dim = 0, obs = 0}), dec.Code.Busy)
	testing.expect(t, s.live && s.slots[0].phase == 0 && s.slots[1].phase == 3)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 1, obs = -2}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 1, extent = 97})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 103, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 1, gen = 2, extent = 103})
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 2, dim = 103})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 1, token = 2, obs = 9}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1].phase, 2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 2, obs = 2}), dec.Code.Busy)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 1, token = 2, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.slots[1].phase, 2)
	testing.expect_value(t, dec.pin_of(s.slots[1]), s.pins[1])
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 1, token = 2, obs = 4}), dec.Code.Ok)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 4, gen = 2, extent = 103})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 1, token = 2, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, s.slots[1].phase, 4)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 2, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.pins[1], dec.Pin{serial = 2, dim = 103})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 1, token = 2, obs = 2}), dec.Code.Gpu_Error)
	testing.expect_value(t, s.slots[1], dec.Slot{phase = 0, gen = 2, extent = 103})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect(t, s.legal && dec.pin_of(s.slots[0]) == s.pins[0])
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 7, obs = 0}), dec.Code.Unavailable)
	testing.expect_value(t, s.slots[0], dec.Slot{})
	testing.expect_value(t, s.pins[0], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 7, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = 1, extent = 7})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 7})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 1, token = 555, dim = 66, obs = 6}), dec.Code.Busy)
	testing.expect(t, s.live && s.slots[0].phase == 1)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 1, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 1, extent = 7})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 0, token = 999, dim = 1, obs = -7}), dec.Code.Ok)
	testing.expect(t, !s.live && s.legal)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 1, obs = 1}), dec.Code.Closed)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.status == .Closed)
	usage, uok := dec.book([][2]int{{5, 7}, {11, 3}})
	testing.expect(t, uok && usage == dec.Usage{count = 2, bytes = 272})
	filled, fok := dec.reserve(dec.Usage{count = 31, bytes = 134217720}, 2, 1)
	testing.expect(t, fok && filled == dec.Usage{count = 32, bytes = 134217728})
	again, aok := dec.reserve(filled, 1, 1)
	testing.expect(t, !aok && again == filled)
	testing.expect(t, dec.fits(dec.Usage{count = 32, bytes = 134217728}))
	testing.expect(t, !dec.fits(dec.Usage{count = 33, bytes = 134217728}))
	testing.expect(t, !dec.fits(dec.Usage{count = 32, bytes = 134217729}))
}

// Allocation failure at buffer sites 3 and 6 driven through
// alloc_buf: only the aimed site fails, the other nine succeed
// and are freed, and the attempt count is exact at 10. Tracking
// accounting over fresh sizes (7 + 12 = 19 outstanding bytes,
// freed back to zero), alloc_ok boundaries at element sizes 23
// and 29 plus zero/negative counts, and init with a pool missing
// only its release procedure refusing Invalid with the failing
// allocator never consulted.
@(test)
test_alloc_failure_mesa :: proc(t: ^testing.T) {
	for fail_at in ([2]int{3, 6}) {
		fa := Test_Fail_Alloc{backing = context.allocator, fail_at = fail_at}
		a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
		bufs: [10][]u8
		oks: [10]bool
		for i in 0 ..< 10 {
			bufs[i], oks[i] = alloc_buf(u8, 9, a)
		}
		for i in 0 ..< 10 {
			testing.expect_value(t, oks[i], i + 1 != fail_at)
			if oks[i] {
				delete(bufs[i], a)
			}
		}
		testing.expect_value(t, fa.count, 10)
	}
	ta := Test_Track_Alloc{backing = context.allocator}
	at := mem.Allocator{procedure = test_track_alloc_proc, data = &ta}
	t1, tok1 := alloc_buf(u8, 7, at)
	t2, tok2 := alloc_buf(u32, 3, at)
	testing.expect(t, tok1 && tok2)
	testing.expect(t, ta.outstanding == 19 && ta.allocs == 2 && ta.frees == 0)
	if tok1 {delete(t1, at)}
	testing.expect(t, ta.outstanding == 12 && ta.frees == 1)
	if tok2 {delete(t2, at)}
	testing.expect(t, ta.outstanding == 0 && ta.allocs == 2 && ta.frees == 2)
	testing.expect(t, alloc_ok([23]u8, max(int) / 23))
	testing.expect(t, !alloc_ok([23]u8, max(int) / 23 + 1))
	testing.expect(t, alloc_ok([29]u8, max(int) / 29))
	testing.expect(t, !alloc_ok([29]u8, max(int) / 29 + 1))
	testing.expect(t, alloc_ok(u8, 0))
	testing.expect(t, !alloc_ok(u8, -1))
	fa := Test_Fail_Alloc{backing = context.allocator, fail_at = 1}
	a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
	c: Composer
	testing.expect_value(t, init(&c, a, nil, nil, Pool{make = test_pool_make}).status, Status.Invalid)
	testing.expect_value(t, fa.count, 0)
	testing.expect(t, is_zero_shell(&c))
}

// Fresh ownership edges: sat_add arriving at the ceiling from
// 5000 cleanly, staying clean on a zero delta, then sticking on
// one more; note_fail arriving at the ceiling from max-2 cleanly
// then saturating; fresh extent codes; a generation-11 slot-0
// ticket validating while its past-generation, future-generation,
// lifetime-43 and negative-slot copies are Stale; begin_op
// reporting Owner for a wrong-thread busy shell and Busy for a
// correct-thread busy shell, the guard untouched in both cases;
// destroy_bank_painters as a no-op on an uninited bank; bank_usage
// ignoring an unoccupied cell; and release_cell releasing a
// nonzero cookie exactly once while a zero-cookie occupied cell
// clears silently.
@(test)
test_ownership_mesa :: proc(t: ^testing.T) {
	st_sat: Storage
	ctr: u64 = 5000
	sat_add(&st_sat, &ctr, max(u64) - 5000)
	testing.expect(t, ctr == max(u64) && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 0)
	testing.expect(t, ctr == max(u64) && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 1)
	testing.expect(t, ctr == max(u64) && st_sat.overflow)
	st_fail: Storage
	st_fail.failures = max(u64) - 2
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) - 1 && !st_fail.overflow)
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) && !st_fail.overflow)
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) && st_fail.overflow)
	testing.expect_value(t, extent_code({9, 17}), u64(147473))
	testing.expect_value(t, extent_code({0, 8191}), u64(8191))
	testing.expect_value(t, extent_code({512, 0}), u64(8388608))
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[0] = dec.Slot{phase = 2, gen = 11, extent = 256}
	good := Ticket{owner = rawptr(&c), lifetime = 42, slot = 0, gen = 11}
	testing.expect_value(t, check_ticket(&c, &st, good), ok_result())
	past_gen := good
	past_gen.gen = 10
	testing.expect_value(t, check_ticket(&c, &st, past_gen).status, Status.Stale)
	future_gen := good
	future_gen.gen = 12
	testing.expect_value(t, check_ticket(&c, &st, future_gen).status, Status.Stale)
	bad_life := good
	bad_life.lifetime = 43
	testing.expect_value(t, check_ticket(&c, &st, bad_life).status, Status.Stale)
	neg_slot := good
	neg_slot.slot = -1
	testing.expect_value(t, check_ticket(&c, &st, neg_slot).status, Status.Stale)
	c3: Composer
	st3: Storage
	fake_composer(&c3, &st3)
	c3.thread = thread_id() + 1
	c3.busy = 1
	_, br3 := begin_op(&c3)
	testing.expect(t, br3.status == .Owner && c3.busy == 1)
	c4: Composer
	st4: Storage
	fake_composer(&c4, &st4)
	c4.busy = 1
	_, br4 := begin_op(&c4)
	testing.expect(t, br4.status == .Busy && c4.busy == 1)
	bank: Bank
	destroy_bank_painters(&bank)
	destroy_bank_painters(&bank)
	testing.expect(t, !bank.painter_inited && !bank.text_inited)
	bank.cells[0] = Cell{occupied = true, bytes = 128}
	bank.cells[3] = Cell{occupied = true, bytes = 72}
	bank.cells[5] = Cell{bytes = 5555}
	testing.expect_value(t, bank_usage(&bank), dec.Usage{count = 2, bytes = 200})
	cnt: Test_Release_Counter
	st5: Storage
	st5.pool = Pool{user = &cnt, make = test_pool_make, release = test_counting_release}
	st5.banks[0].cells[4] = Cell{occupied = true, lease = Lease{cookie = 777}}
	st5.banks[0].cells[6] = Cell{occupied = true, lease = Lease{cookie = 0}}
	release_cell(&st5, 0, 6)
	testing.expect(t, cnt.calls == 0 && st5.banks[0].cells[6] == Cell{})
	release_cell(&st5, 0, 4)
	testing.expect(t, cnt.calls == 1 && cnt.last_cookie == 777 && st5.banks[0].cells[4] == Cell{})
	release_cell(&st5, 0, 4)
	testing.expect_value(t, cnt.calls, 1)
}

// Fresh dyadic vectors: premultiply {0.75,0.375,0.5,0.5} and
// {0.25,0.75,0.375,0.25} scaled by alpha; exact desired_axis
// products 5.5 ceils to 6, 9 exact, ratio exactly 64 and the
// 4096 axis pass while 4097 refuses Capacity; a uniform-w=6
// divide matrix; the ratio floor at max w 256 (min 1 passes at
// 1/256, min 0.5 fails); hom-clip centre/corner/perspective on
// a 500x250 viewport at origin {10,20}; lerp4 at t=1/8; and a
// combined left+top body crop (u0=1/4, v0=1/4) with corners
// x=-0.5/1 and y=0.5/-1.
@(test)
test_numerical_vectors_pincheck :: proc(t: ^testing.T) {
	out, ok := premultiply_rgba({0.75, 0.375, 0.5, 0.5})
	testing.expect(t, ok && out == [4]f32{0.375, 0.1875, 0.25, 0.5})
	out2, ok2 := premultiply_rgba({0.25, 0.75, 0.375, 0.25})
	testing.expect(t, ok2 && out2 == [4]f32{0.0625, 0.1875, 0.09375, 0.25})
	px1, st1 := desired_axis(5.5, 2, 0.25, 2)
	testing.expect(t, px1 == 6 && st1 == .Ok)
	px2, st2 := desired_axis(3, 1.5, 0.5, 4)
	testing.expect(t, px2 == 9 && st2 == .Ok)
	px3, st3 := desired_axis(1, 16, 2, 2)
	testing.expect(t, px3 == 64 && st3 == .Ok)
	px4, st4 := desired_axis(1024, 2, 1, 2)
	testing.expect(t, px4 == 4096 && st4 == .Ok)
	_, st5 := desired_axis(4097, 1, 1, 1)
	testing.expect_value(t, st5, Status.Capacity)
	mat := [4][4]f64{{6, -3, 1.5, 6}, {0.375, 0.75, 0, 6}, {0, 0, 0, 6}, {-1.5, 3, -3, 6}}
	dv, dok := divide_prim(mat)
	testing.expect(t, dok && dv[0] == [4]f32{1, -0.5, 0.25, 1} && dv[1] == [4]f32{0.0625, 0.125, 0, 1} && dv[2] == [4]f32{0, 0, 0, 1} && dv[3] == [4]f32{-0.25, 0.5, -0.5, 1})
	at_floor := [4][4]f64{{0, 0, 0, 256}, {0, 0, 0, 1}, {0, 0, 0, 256}, {0, 0, 0, 256}}
	fv, fok := divide_prim(at_floor)
	testing.expect(t, fok && fv[1][3] == f32(0.00390625) && fv[0][3] == f32(1))
	below := at_floor
	below[1][3] = 0.5
	_, bok := divide_prim(below)
	testing.expect(t, !bok)
	vp := space.Viewport{origin = {10, 20}, width = 500, height = 250}
	ocam := space.Camera{projection = .Orthographic, near = 2, far = 102, distance = 120, fov_deg = 90}
	ctr, cok := hom_clip(ocam, vp, {260, 145}, 52)
	testing.expect(t, cok && ctr == [4]f64{0, 0, 0.5, 1})
	tr, tok := hom_clip(ocam, vp, {510, 20}, 102)
	testing.expect(t, tok && tr == [4]f64{1, 1, 1, 1})
	pcam := space.Camera{projection = .Perspective, near = 0, far = 50, distance = 120, fov_deg = 90}
	pcv, pcok := hom_clip(pcam, vp, {260, 145}, 25)
	testing.expect(t, pcok && pcv == [4]f64{0, 0, 25, 25})
	lv, lok := lerp4({0, 16, 4, -8}, {16, 0, 12, 8}, 0.125)
	testing.expect(t, lok && lv == [4]f64{2, 14, 5, -6})
	vp2 := space.Viewport{origin = {0, 0}, width = 800, height = 400}
	fcam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	plane := space.Plane{width = 200, height = 100}
	clients := [4]space.Vec2{{0, 0}, {800, 0}, {800, 400}, {0, 400}}
	left_top := se.Body{left = 50, top = 25, units = 1}
	corners, cr_ok := plane_body_corners(fcam, vp2, plane, left_top, clients, {120, 120, 120, 120})
	testing.expect(t, cr_ok && corners[0] == [4]f64{-0.5, 0.5, 119.0 / 499.0, 1} && corners[1] == [4]f64{1, 0.5, 119.0 / 499.0, 1} && corners[2] == [4]f64{1, -1, 119.0 / 499.0, 1} && corners[3] == [4]f64{-0.5, -1, 119.0 / 499.0, 1})
}

// Fresh counterexamples: premultiply rejects (negative blue,
// alpha above 1, NaN alpha) and a subnormal alpha flushing
// every channel to +0.0 bits; the inclusive 65536 bound on
// the z axis at w=4; a collinear triangle and its y-moved
// twin; coincidence across w/z/scale and its moved-y
// counterpart; a sliver-skip endpoint pair across w scaling
// and its non-skip counterpart; hom_clip rejects for NaN
// client x, infinite depth, a zero-height viewport and an
// inverted depth span; desired_axis Invalid for negative
// dpi, zero logical and NaN scale, Capacity at ratio 100;
// a reversed clip shape, a clip wholly above the target
// and a partial intersection; camera fov/distance/yaw
// gates at the inclusive bounds against one-step-past
// failures.
@(test)
test_numerical_counterexamples_pincheck :: proc(t: ^testing.T) {
	_, bad_b := premultiply_rgba({0, 0, -0.125, 1})
	testing.expect(t, !bad_b)
	_, bad_a := premultiply_rgba({0, 0, 0, 1.25})
	testing.expect(t, !bad_a)
	_, bad_nan := premultiply_rgba({0, 0, 0, math.nan_f64()})
	testing.expect(t, !bad_nan)
	sub, sub_ok := premultiply_rgba({0.5, 0.5, 0.5, 1e-40})
	testing.expect(t, sub_ok)
	for v in sub {
		testing.expect_value(t, transmute(u32)v, u32(0))
	}
	at_w4 := [4][4]f64{{0, 0, 262144, 4}, {0, 0, 0, 4}, {0, 0, 0, 4}, {0, 0, 0, 4}}
	zv, zv_ok := divide_prim(at_w4)
	testing.expect(t, zv_ok && zv[0][2] == f32(65536))
	over_w4 := at_w4
	over_w4[0][2] = 262148
	_, zw_ok := divide_prim(over_w4)
	testing.expect(t, !zw_ok)
	testing.expect(t, !triangle_ok({0, 0, 0, 1}, {1, 1, 0, 1}, {2, 2, 0, 1}))
	testing.expect(t, triangle_ok({0, 0, 0, 1}, {1, 1, 0, 1}, {2, 3, 0, 1}))
	testing.expect(t, vertices_coincide({12, 6, 5, 12}, {3, 1.5, -2, 3}))
	testing.expect(t, !vertices_coincide({12, 6, 5, 12}, {3, 1.8, -2, 3}))
	ep := [2][4]f64{{6, 3, 0, 6}, {7, 3.5, 2, 7}}
	ediv, eok := divide_endpoint(ep)
	testing.expect(t, eok && segment_sliver_skip(ediv[0], ediv[1]))
	ep2 := [2][4]f64{{6, 3, 0, 6}, {7, 4.2, 2, 7}}
	ediv2, eok2 := divide_endpoint(ep2)
	testing.expect(t, eok2 && !segment_sliver_skip(ediv2[0], ediv2[1]))
	vp := space.Viewport{origin = {0, 0}, width = 320, height = 240}
	ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	_, nx_ok := hom_clip(ocam, vp, {math.nan_f64(), 120}, 120)
	testing.expect(t, !nx_ok)
	_, id_ok := hom_clip(ocam, vp, {160, 120}, math.inf_f64(1))
	testing.expect(t, !id_ok)
	zero_h := vp
	zero_h.height = 0
	_, zh_ok := hom_clip(ocam, zero_h, {160, 120}, 120)
	testing.expect(t, !zh_ok)
	inv_cam := ocam
	inv_cam.near = 500
	inv_cam.far = 1
	_, inv_ok := hom_clip(inv_cam, vp, {160, 120}, 120)
	testing.expect(t, !inv_ok)
	_, neg_dpi := desired_axis(10, 1, 1, -2)
	testing.expect_value(t, neg_dpi, Status.Invalid)
	_, zero_log := desired_axis(0, 1, 1, 1)
	testing.expect_value(t, zero_log, Status.Invalid)
	_, nan_scale := desired_axis(10, 1, math.nan_f64(), 1)
	testing.expect_value(t, nan_scale, Status.Invalid)
	_, ratio_cap := desired_axis(1, 100, 1, 1)
	testing.expect_value(t, ratio_cap, Status.Capacity)
	testing.expect(t, !clip_shape_ok(gpu.Pixel_Box{left = 30, top = 0, right = 20, bottom = 10}))
	_, above_ok := clip_intersect(gpu.Pixel_Box{left = 0, top = -50, right = 20, bottom = -10}, {40, 40})
	testing.expect(t, !above_ok)
	part, part_ok := clip_intersect(gpu.Pixel_Box{left = -20, top = -10, right = 30, bottom = 35}, {40, 40})
	testing.expect(t, part_ok && part == gpu.Pixel_Box{left = 0, top = 0, right = 30, bottom = 35})
	cam := space.Camera{projection = .Perspective, target = {}, distance = 120, fov_deg = 90, near = 1e-6, far = 500}
	testing.expect(t, camera_ok(cam))
	fov_max := cam
	fov_max.fov_deg = 170
	testing.expect(t, camera_ok(fov_max))
	fov_past := cam
	fov_past.fov_deg = 171
	testing.expect(t, !camera_ok(fov_past))
	dist_max := cam
	dist_max.distance = 1e9
	testing.expect(t, camera_ok(dist_max))
	dist_past := cam
	dist_past.distance = 1000000001
	testing.expect(t, !camera_ok(dist_past))
	yaw_max := cam
	yaw_max.yaw_deg = 1e9
	testing.expect(t, camera_ok(yaw_max))
	yaw_past := cam
	yaw_past.yaw_deg = 1000000001
	testing.expect(t, !camera_ok(yaw_past))
}

// Hand-derived slot-0 trace at ceiling 3: out-of-domain
// acquire (obs 2) and encode (obs 3) succeed, poll from
// encoded Busy, pending abort/submit hold the pin,
// out-of-domain submit (obs 5), submitted abort Busy,
// pending poll, out-of-domain poll (obs 9) completing Ok
// and freeing the pin; generation-2 reuse to discard-only,
// a garbage drain Busy while slot 0 lives, pending abort,
// wrong-token abort Stale leaving slot/pin untouched,
// out-of-domain abort (obs 6) releasing it; an unavailable
// acquire on slot 1; then a garbage-field drain closing
// legally to zeroed slots/pins. Book {{7,5},{3,13}} is 296
// bytes; a 2x1 reserve fills the bank exactly from 8 bytes
// short, then refuses returning its input.
@(test)
test_decision_replay_trace_pincheck :: proc(t: ^testing.T) {
	s := dec.fresh(3)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 121, obs = 2}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = 1, extent = 121})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 121})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 1, obs = 3}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0].phase, 2)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 1, obs = 2}), dec.Code.Busy)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 2, gen = 1, extent = 121})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 121})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.slots[0].phase, 2)
	testing.expect_value(t, dec.pin_of(s.slots[0]), s.pins[0])
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 0, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 3, idx = 0, token = 1, obs = 5}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 4, gen = 1, extent = 121})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 1, obs = 1}), dec.Code.Busy)
	testing.expect_value(t, s.slots[0].phase, 4)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 1, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 1, dim = 121})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 4, idx = 0, token = 1, obs = 9}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 1, extent = 121})
	testing.expect_value(t, s.pins[0], dec.FREE_PIN)
	testing.expect(t, s.legal && s.live)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 0, dim = 122, obs = 1}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 1, gen = 2, extent = 122})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 2, dim = 122})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 1, idx = 0, token = 2, obs = 0}), dec.Code.Discard)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 3, gen = 2, extent = 122})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 1, token = 44, dim = 9, obs = 4}), dec.Code.Busy)
	testing.expect(t, s.live && s.slots[0].phase == 3 && s.slots[1].phase == 0)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 2, obs = 0}), dec.Code.Pending)
	testing.expect_value(t, dec.pin_of(s.slots[0]), s.pins[0])
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 7, obs = 1}), dec.Code.Stale)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 3, gen = 2, extent = 122})
	testing.expect_value(t, s.pins[0], dec.Pin{serial = 2, dim = 122})
	testing.expect(t, s.legal && s.live)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 2, idx = 0, token = 2, obs = 6}), dec.Code.Ok)
	testing.expect_value(t, s.slots[0], dec.Slot{phase = 0, gen = 2, extent = 122})
	testing.expect_value(t, s.pins[0], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 55, obs = 0}), dec.Code.Unavailable)
	testing.expect_value(t, s.slots[1], dec.Slot{})
	testing.expect_value(t, s.pins[1], dec.FREE_PIN)
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 5, idx = 0, token = 999, dim = 3, obs = -2}), dec.Code.Ok)
	testing.expect(t, !s.live && s.legal)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.pins == [2]dec.Pin{})
	testing.expect_value(t, dec.apply(&s, dec.Event{op = 0, idx = 1, dim = 1, obs = 1}), dec.Code.Closed)
	testing.expect(t, s.slots == [2]dec.Slot{} && s.status == .Closed)
	usage, uok := dec.book([][2]int{{7, 5}, {3, 13}})
	testing.expect(t, uok && usage == dec.Usage{count = 2, bytes = 296})
	filled, fok := dec.reserve(dec.Usage{count = 31, bytes = 134217720}, 2, 1)
	testing.expect(t, fok && filled == dec.Usage{count = 32, bytes = 134217728})
	again, aok := dec.reserve(filled, 1, 1)
	testing.expect(t, !aok && again == filled)
	testing.expect(t, dec.fits(dec.Usage{count = 32, bytes = 134217728}))
	testing.expect(t, !dec.fits(dec.Usage{count = 32, bytes = 134217729}))
	testing.expect(t, !dec.fits(dec.Usage{count = -1, bytes = 0}))
}

// Allocation failure at buffer sites 2 and 8 driven through
// alloc_buf: only the aimed site fails, the other nine
// succeed and are freed, and the attempt count is exact at
// 10. Tracking accounting over fresh sizes (5 + 8 = 13
// outstanding bytes, freed back to zero), alloc_ok
// boundaries at element sizes 31 and 37 plus zero/negative
// counts, and init with a pool missing only its make
// procedure refusing Invalid with the failing allocator
// never consulted and the shell still zero.
@(test)
test_alloc_failure_pincheck :: proc(t: ^testing.T) {
	for fail_at in ([2]int{2, 8}) {
		fa := Test_Fail_Alloc{backing = context.allocator, fail_at = fail_at}
		a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
		bufs: [10][]u8
		oks: [10]bool
		for i in 0 ..< 10 {
			bufs[i], oks[i] = alloc_buf(u8, 12, a)
		}
		for i in 0 ..< 10 {
			testing.expect_value(t, oks[i], i + 1 != fail_at)
			if oks[i] {
				delete(bufs[i], a)
			}
		}
		testing.expect_value(t, fa.count, 10)
	}
	ta := Test_Track_Alloc{backing = context.allocator}
	at := mem.Allocator{procedure = test_track_alloc_proc, data = &ta}
	t1, tok1 := alloc_buf(u8, 5, at)
	t2, tok2 := alloc_buf(u16, 4, at)
	testing.expect(t, tok1 && tok2)
	testing.expect(t, ta.outstanding == 13 && ta.allocs == 2 && ta.frees == 0)
	if tok1 {delete(t1, at)}
	testing.expect(t, ta.outstanding == 8 && ta.frees == 1)
	if tok2 {delete(t2, at)}
	testing.expect(t, ta.outstanding == 0 && ta.allocs == 2 && ta.frees == 2)
	testing.expect(t, alloc_ok([31]u8, max(int) / 31))
	testing.expect(t, !alloc_ok([31]u8, max(int) / 31 + 1))
	testing.expect(t, alloc_ok([37]u8, max(int) / 37))
	testing.expect(t, !alloc_ok([37]u8, max(int) / 37 + 1))
	testing.expect(t, alloc_ok(u8, 0))
	testing.expect(t, !alloc_ok(u8, -1))
	fa := Test_Fail_Alloc{backing = context.allocator, fail_at = 1}
	a := mem.Allocator{procedure = test_fail_alloc_proc, data = &fa}
	c: Composer
	testing.expect_value(t, init(&c, a, nil, nil, Pool{release = test_pool_release}).status, Status.Invalid)
	testing.expect_value(t, fa.count, 0)
	testing.expect(t, is_zero_shell(&c))
}

// Fresh ownership edges: sat_add stopping one below the
// ceiling from 777 cleanly, arriving exactly cleanly, then
// sticking on a further delta; note_fail arriving at the
// ceiling from max-4 cleanly then saturating; fresh extent
// codes; a generation-13 slot-1 ticket validating while
// its zero-lifetime, nil-owner, slot-2, negative-slot and
// past/future-generation copies are Stale; begin_op
// admitting one holder, refusing reentry Busy with the
// guard held, releasing idempotently and re-admitting,
// and reporting Owner for a wrong-thread busy shell with
// the guard untouched; bank_usage ignoring an unoccupied
// cell; and release_cell releasing a nonzero cookie
// exactly once while a zero-cookie occupied cell clears
// silently.
@(test)
test_ownership_pincheck :: proc(t: ^testing.T) {
	st_sat: Storage
	ctr: u64 = 777
	sat_add(&st_sat, &ctr, max(u64) - 778)
	testing.expect(t, ctr == max(u64) - 1 && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 1)
	testing.expect(t, ctr == max(u64) && !st_sat.overflow)
	sat_add(&st_sat, &ctr, 3)
	testing.expect(t, ctr == max(u64) && st_sat.overflow)
	st_fail: Storage
	st_fail.failures = max(u64) - 4
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) - 3 && !st_fail.overflow)
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) - 2 && !st_fail.overflow)
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) - 1 && !st_fail.overflow)
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) && !st_fail.overflow)
	note_fail(&st_fail)
	testing.expect(t, st_fail.failures == max(u64) && st_fail.overflow)
	testing.expect_value(t, extent_code({13, 7}), u64(212999))
	testing.expect_value(t, extent_code({0, 0}), u64(0))
	testing.expect_value(t, extent_code({1024, 0}), u64(16777216))
	c: Composer
	st: Storage
	fake_composer(&c, &st)
	st.dec.slots[1] = dec.Slot{phase = 3, gen = 13, extent = 999}
	good := Ticket{owner = rawptr(&c), lifetime = 42, slot = 1, gen = 13}
	testing.expect_value(t, check_ticket(&c, &st, good), ok_result())
	zero_life := good
	zero_life.lifetime = 0
	testing.expect_value(t, check_ticket(&c, &st, zero_life).status, Status.Stale)
	nil_owner := good
	nil_owner.owner = nil
	testing.expect_value(t, check_ticket(&c, &st, nil_owner).status, Status.Stale)
	slot2 := good
	slot2.slot = 2
	testing.expect_value(t, check_ticket(&c, &st, slot2).status, Status.Stale)
	neg_slot := good
	neg_slot.slot = -1
	testing.expect_value(t, check_ticket(&c, &st, neg_slot).status, Status.Stale)
	past_gen := good
	past_gen.gen = 12
	testing.expect_value(t, check_ticket(&c, &st, past_gen).status, Status.Stale)
	future_gen := good
	future_gen.gen = 14
	testing.expect_value(t, check_ticket(&c, &st, future_gen).status, Status.Stale)
	c2: Composer
	st2: Storage
	fake_composer(&c2, &st2)
	held, held_res := begin_op(&c2)
	testing.expect(t, held_res == ok_result() && held == &st2 && c2.busy == 1)
	_, again_res := begin_op(&c2)
	testing.expect(t, again_res.status == .Busy && c2.busy == 1)
	end_op(&c2)
	testing.expect_value(t, c2.busy, 0)
	end_op(&c2)
	testing.expect_value(t, c2.busy, 0)
	held3, held3_res := begin_op(&c2)
	testing.expect(t, held3_res == ok_result() && held3 == &st2 && c2.busy == 1)
	end_op(&c2)
	c3: Composer
	st3: Storage
	fake_composer(&c3, &st3)
	c3.thread = thread_id() + 1
	c3.busy = 1
	_, br3 := begin_op(&c3)
	testing.expect(t, br3.status == .Owner && c3.busy == 1)
	bank: Bank
	bank.cells[0] = Cell{occupied = true, bytes = 96}
	bank.cells[2] = Cell{occupied = true, bytes = 24}
	bank.cells[4] = Cell{bytes = 4242}
	testing.expect_value(t, bank_usage(&bank), dec.Usage{count = 2, bytes = 120})
	cnt: Test_Release_Counter
	st4: Storage
	st4.pool = Pool{user = &cnt, make = test_pool_make, release = test_counting_release}
	st4.banks[0].cells[9] = Cell{occupied = true, lease = Lease{cookie = 31337}}
	st4.banks[0].cells[10] = Cell{occupied = true, lease = Lease{cookie = 0}}
	release_cell(&st4, 0, 10)
	testing.expect(t, cnt.calls == 0 && st4.banks[0].cells[10] == Cell{})
	release_cell(&st4, 0, 9)
	testing.expect(t, cnt.calls == 1 && cnt.last_cookie == 31337 && st4.banks[0].cells[9] == Cell{})
	release_cell(&st4, 0, 9)
	testing.expect_value(t, cnt.calls, 1)
}

// alloc_cell reuse order (latest production repair): an
// unselected invalid exact-size cell is reused in place
// ahead of a lower-index valid exact cell and a free slot
// (lease kept, tags cleared, no release, no eviction); a
// valid exact cell is preserved while a fresh slot fits;
// a selected invalid exact cell is skipped for the next
// unselected one; under count pressure a valid exact cell
// is invalidated and reused in place (one eviction), and
// with no exact cell the lowest valid cell is released
// for a fresh slot (one release, one eviction).
@(test)
test_alloc_cell_reuse_order_pincheck :: proc(t: ^testing.T) {
	st: Storage
	counter: Test_Release_Counter
	st.pool = Pool{user = &counter, make = test_pool_make, release = test_counting_release}
	st.banks[0].cells[1] = Cell{occupied = true, valid = true, lease = Lease{cookie = 201}, pixels = {8, 8}, bytes = 256, generation = 5}
	st.banks[0].cells[4] = Cell{occupied = true, lease = Lease{cookie = 204}, pixels = {8, 8}, bytes = 256, generation = 8}
	ci, reused, ok := alloc_cell(&st, 0, {8, 8})
	testing.expect(t, ok && reused && ci == 4 && counter.calls == 0 && st.evictions == 0)
	testing.expect(t, st.banks[0].cells[4].occupied && !st.banks[0].cells[4].valid && st.banks[0].cells[4].generation == 0 && st.banks[0].cells[4].lease.cookie == 204)
	testing.expect(t, st.banks[0].cells[1].occupied && st.banks[0].cells[1].valid && st.banks[0].cells[1].generation == 5 && st.banks[0].cells[1].lease.cookie == 201)
	testing.expect_value(t, bank_usage(&st.banks[0]), dec.Usage{count = 2, bytes = 512})
	st2: Storage
	c2: Test_Release_Counter
	st2.pool = Pool{user = &c2, make = test_pool_make, release = test_counting_release}
	st2.banks[0].cells[2] = Cell{occupied = true, valid = true, lease = Lease{cookie = 301}, pixels = {4, 4}, bytes = 64, generation = 9}
	ci2, reused2, ok2 := alloc_cell(&st2, 0, {4, 4})
	testing.expect(t, ok2 && !reused2 && ci2 == 0 && c2.calls == 0 && st2.evictions == 0)
	testing.expect(t, st2.banks[0].cells[2].valid && st2.banks[0].cells[2].generation == 9 && st2.banks[0].cells[2].lease.cookie == 301)
	testing.expect_value(t, bank_usage(&st2.banks[0]), dec.Usage{count = 2, bytes = 128})
	st3: Storage
	c3: Test_Release_Counter
	st3.pool = Pool{user = &c3, make = test_pool_make, release = test_counting_release}
	st3.banks[0].cells[0] = Cell{occupied = true, lease = Lease{cookie = 501}, pixels = {5, 5}, bytes = 100}
	st3.banks[0].cells[1] = Cell{occupied = true, lease = Lease{cookie = 502}, pixels = {5, 5}, bytes = 100}
	st3.banks[0].plan = make([]Plan_Entry, 1, context.allocator)
	defer delete(st3.banks[0].plan)
	st3.banks[0].plan[0] = Plan_Entry{hit_cell = 0}
	st3.banks[0].plan_count = 1
	ci3, reused3, ok3 := alloc_cell(&st3, 0, {5, 5})
	testing.expect(t, ok3 && reused3 && ci3 == 1 && c3.calls == 0 && st3.evictions == 0)
	testing.expect(t, st3.banks[0].cells[0].occupied && st3.banks[0].cells[0].lease.cookie == 501)
	st4: Storage
	c4: Test_Release_Counter
	st4.pool = Pool{user = &c4, make = test_pool_make, release = test_counting_release}
	for i in 0 ..< 32 {
		st4.banks[0].cells[i] = Cell{occupied = true, valid = true, lease = Lease{cookie = u64(400 + i)}, pixels = {2, 2}, bytes = 16}
	}
	st4.banks[0].cells[5] = Cell{occupied = true, valid = true, lease = Lease{cookie = 405}, pixels = {6, 6}, bytes = 144, generation = 7}
	ci4, reused4, ok4 := alloc_cell(&st4, 0, {6, 6})
	testing.expect(t, ok4 && reused4 && ci4 == 5 && c4.calls == 0)
	testing.expect_value(t, st4.evictions, u64(1))
	testing.expect(t, st4.banks[0].cells[5].occupied && !st4.banks[0].cells[5].valid && st4.banks[0].cells[5].generation == 0 && st4.banks[0].cells[5].lease.cookie == 405)
	testing.expect(t, st4.banks[0].cells[0].occupied && st4.banks[0].cells[0].valid && st4.banks[0].cells[0].lease.cookie == 400)
	st5: Storage
	c5: Test_Release_Counter
	st5.pool = Pool{user = &c5, make = test_pool_make, release = test_counting_release}
	for i in 0 ..< 32 {
		st5.banks[0].cells[i] = Cell{occupied = true, valid = true, lease = Lease{cookie = u64(600 + i)}, pixels = {2, 2}, bytes = 16}
	}
	ci5, reused5, ok5 := alloc_cell(&st5, 0, {3, 3})
	testing.expect(t, ok5 && !reused5 && ci5 == 0 && c5.calls == 1 && c5.last_cookie == 600)
	testing.expect_value(t, st5.evictions, u64(1))
	testing.expect(t, st5.banks[0].cells[0].occupied && st5.banks[0].cells[0].pixels == [2]int{3, 3} && st5.banks[0].cells[0].bytes == 36)
	testing.expect(t, st5.banks[0].cells[1].occupied && st5.banks[0].cells[1].valid && st5.banks[0].cells[1].lease.cookie == 601)
}
