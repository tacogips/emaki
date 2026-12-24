#+test
#+build darwin
package emaki_drawing_window

// Independent differential, boundary, allocation and integration tests. Every check here
// compares the production code with a reference written separately in the test (u128
// arithmetic, a mirror of slot occupancy, geometric properties of the layout) rather than
// repeating the production expression. No window, no Metal, no files.

import "core:mem"
import "core:testing"
import d "../drawing"
import window "../../vendor/gekko/window"

// Deterministic xorshift64*; the seed is part of every failure message.
Rng :: struct {
	s: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	r.s ~= r.s >> 12
	r.s ~= r.s << 25
	r.s ~= r.s >> 27
	return r.s * 0x2545F4914F6CDD1D
}

rng_below :: proc(r: ^Rng, n: u64) -> u64 {
	return rng_next(r) % n
}

// ---- checked arithmetic against u128 ------------------------------------------------------

BOUNDARY_VALUES :: [?]u64{0, 1, 2, 3, 4, 255, 256, 1 << 31, 1 << 32, (1 << 32) + 1, 1 << 62, 1 << 63, max(u64) - 1, max(u64)}

@(test)
test_diff_checked_arithmetic_matches_u128 :: proc(t: ^testing.T) {
	vals := BOUNDARY_VALUES
	limits := [?]u64{0, 1, 12, 1 << 32, max(u64) - 1, max(u64)}
	for lim in limits {
		for a in vals {
			// succ
			s, sok := succ_u64(a, lim)
			want_ok := u128(a) < u128(lim)
			testing.expectf(t, sok == want_ok, "succ_u64(%v,%v) ok=%v", a, lim, sok)
			if want_ok {
				testing.expectf(t, u128(s) == u128(a) + 1, "succ_u64(%v,%v)=%v", a, lim, s)
			} else {
				testing.expectf(t, s == 0, "a refusal returns zero, got %v", s)
			}
			for b in vals {
				sum, aok := add_within(a, b, lim)
				ref := u128(a) + u128(b)
				want := ref <= u128(lim)
				testing.expectf(t, aok == want, "add_within(%v,%v,%v) ok=%v", a, b, lim, aok)
				if want {
					testing.expectf(t, u128(sum) == ref, "add_within(%v,%v,%v)=%v", a, b, lim, sum)
				} else {
					testing.expect(t, sum == 0)
				}
				prod, mok := mul_within(a, b, lim)
				pref := u128(a) * u128(b)
				pwant := pref <= u128(lim)
				testing.expectf(t, mok == pwant, "mul_within(%v,%v,%v) ok=%v", a, b, lim, mok)
				if pwant {
					testing.expectf(t, u128(prod) == pref, "mul_within(%v,%v,%v)=%v", a, b, lim, prod)
				} else {
					testing.expect(t, prod == 0)
				}
			}
		}
	}
	// u32 sequence.
	for x in ([?]u32{0, 1, max(u32) - 1, max(u32)}) {
		v, ok := succ_u32(x)
		testing.expectf(t, ok == (x != max(u32)), "succ_u32(%v)", x)
		if ok {
			testing.expect(t, u64(v) == u64(x) + 1)
		}
	}
}

@(test)
test_diff_bgra_bytes_matches_reference :: proc(t: ^testing.T) {
	dims := [?]int{-1, 0, 1, 2, 1023, 1024, 16383, 16384, 16385, 1 << 20, 1 << 31, 1 << 40}
	limits := [?]u64{0, 4, 1 << 20, u64(1) << 30, u64(1) << 40, max(u64)}
	for lim in limits {
		for w in dims {
			for h in dims {
				got, ok := bgra_bytes(w, h, lim)
				want_ok := w >= 0 && h >= 0 && u128(w) * u128(h) * 4 <= u128(lim) && u128(w) * u128(h) <= u128(lim)
				testing.expectf(t, ok == want_ok, "bgra_bytes(%v,%v,%v) ok=%v", w, h, lim, ok)
				if want_ok {
					testing.expect(t, u128(got) == u128(w) * u128(h) * 4)
				} else {
					testing.expect(t, got == 0)
				}
			}
		}
	}
}

// ---- lifecycle random walk against a mirror -----------------------------------------------

Flight :: struct {
	idx: int,
	inc: u64,
	seq: u32,
}

@(test)
test_diff_lifecycle_random_walk :: proc(t: ^testing.T) {
	seeds := [?]u64{1, 7, 12345, 0xDEADBEEF, 0x9E3779B97F4A7C15}
	for seed in seeds {
		rng := Rng{seed}
		lc: Lifecycle
		testing.expect(t, lc_open(&lc, 1 + seed % 1000, true))
		inflight: [dynamic]Flight
		defer delete(inflight)
		seq: u32 = 0
		gen := lc.gen
		last_ack := lc.ack
		last_inc_seen: u64 = 0
		for step in 0 ..< 600 {
			op := rng_below(&rng, 12)
			switch op {
			case 0, 1:
				// An edit: a new generation, dirty.
				if lc_may_edit(&lc) {
					gen += 1
					_ = lc_changed(&lc, gen, true, false)
				} else {
					// A post-close mutation must trip the detector without
					// publishing a generation. Keep the valid walk intact.
					probe := lc
					testing.expect(t, !lc_changed(&probe, gen+1, true, false))
					testing.expect(t, probe.violation && probe.gen == lc.gen)
				}
			case 2:
				_ = lc_changed(&lc, gen, true, true, true) // camera only
			case 3:
				_ = lc_resize(&lc, rng_below(&rng, 5) != 0)
			case 4, 5, 6:
				// One complete draw attempt.
				seq += 1
				dec, idx := lc_begin_draw(&lc, seq, rng_below(&rng, 8) != 0)
				if dec == .Go {
					testing.expectf(t, idx >= 0 && idx < SLOT_COUNT && lc.slots[idx].state == .Reserved, "seed %v step %v", seed, step)
					testing.expectf(t, lc.slots[idx].inc > last_inc_seen, "incarnations strictly increase (seed %v step %v)", seed, step)
					last_inc_seen = lc.slots[idx].inc
					inc := lc.slots[idx].inc
					if rng_below(&rng, 6) == 0 {
						lc_cancel_draw(&lc, idx, true)
					} else {
						lc_prepared(&lc, true)
						if lc_encoded(&lc, idx, true) {
							committed := rng_below(&rng, 5) != 0
							_ = lc_reconcile(&lc, committed ? seq : seq - 1)
							if committed {
								append(&inflight, Flight{idx, inc, seq})
							}
						}
					}
				}
			case 7, 8:
				// Complete one genuine flight, in arbitrary order.
				if len(inflight) > 0 {
					k := int(rng_below(&rng, u64(len(inflight))))
					f := inflight[k]
					unordered_remove(&inflight, k)
					r := lc_complete(&lc, f.idx, f.inc, rng_below(&rng, 20) != 0)
					testing.expectf(t, r == .Done, "a genuine completion is consumed (seed %v step %v)", seed, step)
					// Consumed once: the duplicate changes nothing.
					before := lc
					testing.expect(t, lc_complete(&lc, f.idx, f.inc, true) == .Ignored)
					testing.expect(t, before == lc, "a duplicate completion mutates nothing")
				}
			case 9:
				// A forged or stale completion never changes state.
				before := lc
				idx := int(rng_below(&rng, SLOT_COUNT + 2)) - 1
				inc := rng_next(&rng) | (1 << 63) // never a live incarnation
				testing.expect(t, lc_complete(&lc, idx, inc, true) == .Ignored)
				testing.expect(t, before == lc, "a forged completion mutates nothing")
			case 10:
				_ = lc_tick(&lc)
			case 11:
				if step > 400 && rng_below(&rng, 4) == 0 {
					_ = lc_request_close(&lc, true)
				}
			}
			ok, why := lc_invariants(&lc)
			testing.expectf(t, ok, "invariant broken: %s (seed %v step %v)", why, seed, step)
			testing.expectf(t, lc_occupied(&lc) <= SLOT_COUNT, "bounded slots (seed %v step %v)", seed, step)
			testing.expectf(t, lc.ack >= last_ack, "ack never regresses (seed %v step %v)", seed, step)
			last_ack = lc.ack
			if lc.failed {
				break
			}
		}
		// Teardown path: close, complete everything left, drain, destroy.
		_ = lc_request_close(&lc, true)
		if !lc.failed {
			for f in inflight {
				_ = lc_complete(&lc, f.idx, f.inc, true)
			}
		}
		if lc_occupied(&lc) == 0 && !lc.pinned {
			testing.expectf(t, lc_drain(&lc), "drain (seed %v)", seed)
			testing.expectf(t, lc_teardown(&lc), "teardown (seed %v)", seed)
			testing.expectf(t, lc.created == lc.released, "every obligation released (seed %v)", seed)
		}
		ok, why := lc_invariants(&lc)
		testing.expectf(t, ok, "final invariant: %s (seed %v)", why, seed)
	}
}

// Negative control: the same mirror check must catch a corrupted state.
@(test)
test_diff_invariants_detect_corruption :: proc(t: ^testing.T) {
	lc: Lifecycle
	testing.expect(t, lc_open(&lc, 3, true))
	dec, idx := lc_begin_draw(&lc, 1, true)
	testing.expect(t, dec == .Go)
	lc_prepared(&lc, true)
	testing.expect(t, lc_encoded(&lc, idx, true))
	good := lc
	ok, _ := lc_invariants(&good)
	testing.expect(t, ok)
	bad := lc
	bad.released += 1 // an unmatched release
	ok, _ = lc_invariants(&bad)
	testing.expect(t, !ok, "a release without an obligation is detected")
	bad = lc
	bad.ack = bad.demand + 1
	ok, _ = lc_invariants(&bad)
	testing.expect(t, !ok, "an acknowledgement beyond demand is detected")
	bad = lc
	bad.slots[1] = bad.slots[idx]
	ok, _ = lc_invariants(&bad)
	testing.expect(t, !ok || idx == 1, "a duplicated incarnation is detected")
}

// ---- boundary: counters at their ceiling publish nothing ----------------------------------

@(test)
test_diff_every_counter_ceiling_refuses_without_publication :: proc(t: ^testing.T) {
	// demand at the limit: an edit fails the host and leaves gen, dsc and demand untouched.
	lc: Lifecycle
	testing.expect(t, lc_open(&lc, 1, true, 3))
	lc.demand = 3
	before := lc
	_ = lc_changed(&lc, lc.gen + 1, true, false)
	testing.expect(t, lc.failed && lc.gen == before.gen && lc.dsc == before.dsc && lc.demand == before.demand)
	// dsc at the limit.
	testing.expect(t, lc_open(&lc, 1, true, 3))
	lc.dsc = 3
	before = lc
	_ = lc_changed(&lc, lc.gen, true, true, true)
	testing.expect(t, lc.failed && lc.dsc == before.dsc && lc.demand == before.demand)
	// resize at the limit.
	testing.expect(t, lc_open(&lc, 1, true, 3))
	lc.dsc = 3
	before = lc
	_ = lc_resize(&lc, true)
	testing.expect(t, lc.failed && lc.dsc == before.dsc && lc.demand == before.demand)
	// next incarnation at the limit: no slot is reserved.
	testing.expect(t, lc_open(&lc, 1, true, 3))
	lc.next_inc = 3
	dec, _ := lc_begin_draw(&lc, 1, true)
	testing.expect(t, dec == .Fail && lc.failed && lc_occupied(&lc) == 0)
	// Zero epoch is never accepted and leaves the value untouched.
	other := Lifecycle {
		epoch = 77,
	}
	testing.expect(t, !lc_open(&other, 0, true) && other.epoch == 77)
}

// ---- layout geometry across a size grid ---------------------------------------------------

@(test)
test_diff_layout_geometry_grid :: proc(t: ^testing.T) {
	sizes := [?]f64{1, 39, 40, 120, 319, 320, 321, 500, 777, 1100, 1101, 4096, 100000}
	for w in sizes {
		for h in sizes {
			l := layout_compute(w, h)
			testing.expectf(t, l.valid, "layout %vx%v is valid", w, h)
			if !l.valid {
				continue
			}
			// The toolbar and canvas partition the height exactly or the canvas is empty.
			if l.canvas_valid {
				testing.expectf(t, l.canvas.y == l.toolbar_h && l.canvas.y + l.canvas.h == h && l.canvas.w == w, "canvas partitions %vx%v", w, h)
			} else {
				testing.expectf(t, h - l.toolbar_h <= 0 || w <= 0, "an empty canvas only when nothing remains (%vx%v)", w, h)
				testing.expect(t, !layout_in_canvas(&l, w / 2, h - 0.5))
				testing.expect(t, !canvas_bounds(&l).present)
			}
			// Visible cells are inside the width, ordered and never overlap each other.
			for c in Ctl {
				if !l.visible[c] {
					continue
				}
				b := l.cells[c]
				testing.expectf(t, b.x >= 0 && b.x + b.w <= w && b.y >= 0 && b.w > 0 && b.h > 0, "cell %v inside %vx%v", c, w, h)
				for o in Ctl {
					if o == c || !l.visible[o] {
						continue
					}
					ob := l.cells[o]
					overlap := b.x < ob.x + ob.w && ob.x < b.x + b.w && b.y < ob.y + ob.h && ob.y < b.y + b.h
					testing.expectf(t, !overlap, "cells %v and %v overlap at %vx%v", c, o, w, h)
				}
				// Half-open: the centre hits itself, the exclusive far edge does not.
				cx, cy := cell_center(b)
				got, ok := layout_hit(&l, cx, cy)
				testing.expectf(t, ok && got == c, "centre of %v hits itself at %vx%v", c, w, h)
				if far, edge := layout_hit(&l, b.x + b.w, cy); edge {
					testing.expectf(t, far != c, "the exclusive edge of %v is not %v", c, c)
				}
				// A toolbar cell is never part of the canvas.
				testing.expect(t, !l.canvas_valid || b.y + b.h <= l.canvas.y, "a toolbar cell lies above the canvas")
			}
		}
	}
	// Invalid sizes yield an invalid layout that hits nothing.
	bad := [?]f64{0, -1, 1e300}
	for w in bad {
		l := layout_compute(w, 720)
		testing.expectf(t, !l.valid, "width %v is rejected", w)
		_, ok := layout_hit(&l, 10, 10)
		testing.expect(t, !ok && !layout_in_canvas(&l, 10, 10))
	}
	nan := transmute(f64)u64(0x7FF8000000000000)
	inf := transmute(f64)u64(0x7FF0000000000000)
	testing.expect(t, !layout_compute(nan, 720).valid)
	testing.expect(t, !layout_compute(1100, inf).valid)
	testing.expect(t, !point_ok(nan, 0) && !point_ok(0, inf) && point_ok(0, 0))
}

// ---- allocation: construct, edit, undo and free leave nothing behind ---------------------

@(test)
test_diff_demo_host_allocation_balance :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		h, ok := host_make_demo(false)
		testing.expect(t, ok)
		if ok {
			press_ctl(h, .Rect)
			drag_rect(h, 40, 48, 160, 112)
			drag_rect(h, 10, 10, 90, 70)
			press_ctl(h, .Undo)
			press_ctl(h, .Redo)
			testing.expect(t, len(d.shapes(host_canvas(h))) >= 2)
			ok2, why := lc_invariants(&h.lc)
			testing.expectf(t, ok2, "%s", why)
			host_free(h)
		}
	}
	testing.expectf(t, len(track.allocation_map) == 0, "%v allocations leaked", len(track.allocation_map))
	testing.expectf(t, len(track.bad_free_array) == 0, "%v bad frees", len(track.bad_free_array))
}

@(test)
test_diff_repeated_open_close_is_allocation_stable :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	for _ in 0 ..< 25 {
		h, ok := host_make_demo(true)
		testing.expect(t, ok)
		if !ok {
			break
		}
		host_free(h)
	}
	testing.expectf(t, len(track.allocation_map) == 0, "%v allocations leaked after 25 cycles", len(track.allocation_map))
}

// ---- integration: read-only navigation never dirties or edits -----------------------------

@(test)
test_diff_read_only_integration_changes_no_document_state :: proc(t: ^testing.T) {
	h := demo_host(t, true)
	if h == nil {return}
	defer host_free(h)
	gen := h.lc.gen
	shapes_before := len(shapes_of(h))
	press_ctl(h, .Rect)
	drag_rect(h, 40, 48, 160, 112)
	_ = key(h, window.KEY_Z, {.Command})
	_ = key(h, window.KEY_Z, {.Command, .Shift})
	testing.expect_value(t, len(shapes_of(h)), shapes_before)
	testing.expect(t, h.lc.gen == gen && h.lc.clean, "a read-only session stays at its generation and clean")
	ok, why := lc_invariants(&h.lc)
	testing.expectf(t, ok, "%s", why)
	testing.expect(t, lc_request_close(&h.lc, false) == .Closed, "a read-only close is never vetoed")
}
