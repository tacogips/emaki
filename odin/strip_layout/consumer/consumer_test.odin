package strip_layout_consumer

// Consumer tests: every observation goes through the public layout package and
// the public strip reducer, driven by the headless View.

import "base:runtime"
import "core:math"
import "core:mem"
import "core:testing"
import layout ".."
import strip "../../strip"

CAP :: layout.Capacity {
	columns = 16,
	panes   = 32,
	stack   = 16,
	weights = 32,
}

approx :: proc(a, b: f64) -> bool {
	return abs(a - b) <= 0.001 + 0.00001 * max(abs(a), abs(b))
}

expect_approx :: proc(t: ^testing.T, got, want: f64, loc := #caller_location) {
	testing.expectf(t, approx(got, want), "got %v want %v", got, want, loc = loc)
}

// make_view builds a strip of single-pane columns (IDs 100 + i, fixed widths),
// focuses column 0 and places the spring at the reducer camera.
make_view :: proc(t: ^testing.T, v: ^View, widths: []u64, vw: u64, height: f64, overscan: u64, center := strip.Center_Mode.Never) {
	cfg := strip.Config {
		min_width = 1,
		gap       = 0,
		center    = center,
	}
	st := view_init(v, cfg, CAP, vw, height, overscan)
	testing.expect_value(t, st, layout.Status.Ok)
	for w, i in widths {
		r := view_dispatch(v, strip.cmd_insert_column_after(u64(100 + i), strip.fixed_width(w)))
		testing.expect_value(t, r.status, strip.Status.Ok)
	}
	if len(widths) > 0 {
		view_dispatch(v, strip.cmd_focus_column(0))
	}
	snap, _ := strip.snapshot(&v.s)
	layout.camera_set_position(&v.camera, layout.pos_from_u64(snap.camera_x))
	v.layout_changed = false
	v.measured = true
}

pane_row :: proc(res: layout.Frame_Result, id: u64) -> (row: layout.Pane_Row, ok: bool) {
	for r in res.panes {
		if r.id == id {
			return r, true
		}
	}
	return {}, false
}

// ---------------------------------------------------------------------------
// Weighted stacks

@(test)
test_stack_heights_table :: proc(t: ^testing.T) {
	work := layout_work(t, 8)
	defer delete_work(work)
	out := make([]f64, 8)
	defer delete(out)

	// Empty and singleton.
	testing.expect_value(t, layout.stack_heights(nil, 500, out, work), layout.Status.Ok)
	testing.expect_value(t, layout.stack_heights([]f64{1}, 500, out, work), layout.Status.Ok)
	expect_approx(t, out[0], 500)

	check :: proc(t: ^testing.T, w: []f64, h: f64, want: []f64, work: layout.Stack_Work, out: []f64) {
		testing.expect_value(t, layout.stack_heights(w, h, out, work), layout.Status.Ok)
		for x, i in want {
			expect_approx(t, out[i], x)
		}
	}
	check(t, {1, 1}, 500, {248, 248}, work, out)
	check(t, {1, 2, 7}, 308, {80, 80, 140}, work, out)
	check(t, {1, 1}, 158, {77, 77}, work, out) // available < 160: equal shares
	check(t, {1, 1}, 164, {80, 80}, work, out) // equality at 80 n
	check(t, {0, 0, 0}, 308, {100, 100, 100}, work, out) // all weights vanish
	check(t, {-5, 1, 1}, 408, {80, 160, 160}, work, out) // negative weight is zero
	check(t, {1, 1}, -50, {0, 0}, work, out) // negative height
	check(t, {1, 1, 1}, 4, {0, 0, 0}, work, out) // dividers alone exceed h
	// Several successive clamps: 1:2:4:64 in 700.
	check(t, {1, 2, 4, 64}, 712, {80, 80, 80, 460}, work, out)
}

@(test)
test_stack_heights_matches_freeze_solver :: proc(t: ^testing.T) {
	work := layout_work(t, 8)
	defer delete_work(work)
	out := make([]f64, 8)
	defer delete(out)
	seed := u64(12345)
	next :: proc(state: ^u64) -> u64 {
		state^ = state^ * 6364136223846793005 + 1442695040888963407
		return state^ >> 33
	}
	for _ in 0 ..< 200 {
		n := int(next(&seed) % 6) + 1
		w: [8]f64
		for i in 0 ..< n {
			w[i] = f64(next(&seed) % 40) / 4
		}
		h := f64(next(&seed) % 900)
		testing.expect_value(t, layout.stack_heights(w[:n], h, out, work), layout.Status.Ok)
		// Independent iterative freeze-and-redistribute reference.
		want: [8]f64
		avail := max(0.0, h - 4 * f64(n - 1))
		if avail < 80 * f64(n) {
			for i in 0 ..< n {
				want[i] = avail / f64(n)
			}
		} else {
			frozen: [8]bool
			remaining := avail
			for {
				sum := 0.0
				nfree := 0
				for i in 0 ..< n {
					if !frozen[i] {
						sum += max(w[i], 0)
						nfree += 1
					}
				}
				if nfree == 0 {
					break
				}
				changed := false
				for i in 0 ..< n {
					if frozen[i] {
						continue
					}
					share := remaining / f64(nfree)
					if sum > 0 {
						share = remaining * max(w[i], 0) / sum
					}
					if share < 80 {
						frozen[i] = true
						want[i] = 80
						remaining -= 80
						changed = true
						break
					}
				}
				if !changed {
					for i in 0 ..< n {
						if !frozen[i] {
							want[i] = remaining / f64(nfree)
							if sum > 0 {
								want[i] = remaining * max(w[i], 0) / sum
							}
						}
					}
					break
				}
			}
		}
		for i in 0 ..< n {
			testing.expectf(t, approx(out[i], want[i]), "weights %v h %v pane %d got %v want %v", w[:n], h, i, out[i], want[i])
		}
	}
}

layout_work :: proc(t: ^testing.T, n: int) -> layout.Stack_Work {
	return layout.Stack_Work {
		keys = make([]u64, n),
		idx = make([]int, n),
		tmp = make([]int, n),
		norm = make([]f64, n),
		height = make([]f64, n),
	}
}

delete_work :: proc(w: layout.Stack_Work) {
	delete(w.keys)
	delete(w.idx)
	delete(w.tmp)
	delete(w.norm)
	delete(w.height)
}

@(test)
test_stack_rejects_nonfinite :: proc(t: ^testing.T) {
	work := layout_work(t, 4)
	defer delete_work(work)
	out := make([]f64, 4)
	defer delete(out)
	nan := math.nan_f64()
	inf := math.inf_f64(1)
	testing.expect_value(t, layout.stack_heights({1, nan}, 500, out, work), layout.Status.Invalid_Input)
	testing.expect_value(t, layout.stack_heights({1, inf}, 500, out, work), layout.Status.Invalid_Input)
	testing.expect_value(t, layout.stack_heights({1, 1}, nan, out, work), layout.Status.Invalid_Input)
	testing.expect_value(t, layout.stack_heights({1, 1}, inf, out, work), layout.Status.Invalid_Input)
	// Equal huge weights stay finite and equal.
	testing.expect_value(t, layout.stack_heights({1e308, 1e308}, 500, out, work), layout.Status.Ok)
	expect_approx(t, out[0], 248)
	expect_approx(t, out[1], 248)
	// Too small a scratch slice is reported, not read past.
	small := layout.Stack_Work{}
	testing.expect_value(t, layout.stack_heights({1, 1}, 500, out, small), layout.Status.Insufficient_Capacity)
}

// ---------------------------------------------------------------------------
// Drag and join

@(test)
test_drag_divider :: proc(t: ^testing.T) {
	work := layout_work(t, 8)
	defer delete_work(work)
	out := make([]f64, 8)
	heights := make([]f64, 8)
	defer delete(out)
	defer delete(heights)

	// +100 at H=500 gives [348, 148] after relayout.
	testing.expect_value(t, layout.drag_divider({1, 1}, 0, 100, 500, out, work), layout.Status.Ok)
	expect_approx(t, out[0] + out[1], 2)
	testing.expect_value(t, layout.stack_heights(out[:2], 500, heights, work), layout.Status.Ok)
	expect_approx(t, heights[0], 348)
	expect_approx(t, heights[1], 148)

	// Huge deltas pin opposite edges at 80.
	testing.expect_value(t, layout.drag_divider({1, 1}, 0, 1e12, 500, out, work), layout.Status.Ok)
	layout.stack_heights(out[:2], 500, heights, work)
	expect_approx(t, heights[1], 80)
	testing.expect_value(t, layout.drag_divider({1, 1}, 0, -1e12, 500, out, work), layout.Status.Ok)
	layout.stack_heights(out[:2], 500, heights, work)
	expect_approx(t, heights[0], 80)

	// At exactly 160 the divider has one feasible split, even for
	// unequal input weights. Compare with the no-op immediately below.
	testing.expect_value(t, layout.drag_divider({1, 3}, 0, 100, 164, out, work), layout.Status.Ok)
	testing.expect_value(t, out[0], 2)
	testing.expect_value(t, out[1], 2)
	// The sum exceeds max(f64) but both resulting weights are representable.
	testing.expect_value(t, layout.drag_divider({1e308, 1e308}, 0, 100, 404, out, work), layout.Status.Ok)
	expect_approx(t, out[0] / 1e308, 1.5)
	expect_approx(t, out[1] / 1e308, 0.5)
	// An unrepresentable first weight must leave the previous pair intact.
	testing.expect_value(t, layout.drag_divider({1e308, 1e308}, 0, 1000, 2004, out, work), layout.Status.Unrepresentable)
	expect_approx(t, out[0] / 1e308, 1.5)
	expect_approx(t, out[1] / 1e308, 0.5)

	// Pair height just below 160 is unchanged, exactly 160 moves nothing out of range.
	testing.expect_value(t, layout.drag_divider({1, 1}, 0, 10, 163, out, work), layout.Status.Ok)
	testing.expect_value(t, out[0], 1)
	testing.expect_value(t, out[1], 1)

	// Maximum k and n < 2 are unchanged copies.
	testing.expect_value(t, layout.drag_divider({1, 2}, 1, 50, 500, out, work), layout.Status.Ok)
	testing.expect_value(t, out[0], 1)
	testing.expect_value(t, out[1], 2)
	testing.expect_value(t, layout.drag_divider({3}, 0, 50, 500, out, work), layout.Status.Ok)
	testing.expect_value(t, out[0], 3)

	// Third weight untouched; pair sum conserved; zero pair sum stays zero.
	testing.expect_value(t, layout.drag_divider({1, 1, 1}, 0, 50, 600, out, work), layout.Status.Ok)
	expect_approx(t, out[0] + out[1], 2)
	testing.expect_value(t, out[2], 1)
	testing.expect_value(t, layout.drag_divider({0, 0}, 0, 30, 500, out, work), layout.Status.Ok)
	testing.expect_value(t, out[0], 0)
	testing.expect_value(t, out[1], 0)

	// Nonfinite rejected.
	testing.expect_value(t, layout.drag_divider({1, 1}, 0, math.nan_f64(), 500, out, work), layout.Status.Invalid_Input)
	testing.expect_value(t, layout.drag_divider({1, 1}, 0, 5, math.inf_f64(1), out, work), layout.Status.Invalid_Input)

	// Repeated incremental drags accumulate to the single large drag.
	w := [2]f64{1, 1}
	for _ in 0 ..< 10 {
		testing.expect_value(t, layout.drag_divider(w[:], 0, 10, 500, out, work), layout.Status.Ok)
		w = {out[0], out[1]}
	}
	layout.stack_heights(w[:], 500, heights, work)
	expect_approx(t, heights[0], 348)
}

@(test)
test_join_weight :: proc(t: ^testing.T) {
	w, st := layout.join_weight(nil)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, w, 1)
	w, st = layout.join_weight({1, 3})
	testing.expect_value(t, w, 2)
	w, st = layout.join_weight({1e308, 1e308})
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect(t, layout.is_finite(w) && approx(w / 1e308, 1))
	_, st = layout.join_weight({1, math.nan_f64()})
	testing.expect_value(t, st, layout.Status.Invalid_Input)
}

@(test)
test_consume_joins_weight_and_failed_consume_keeps_it :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	// Give column 0's pane weight 3, then consume pane 101 into it.
	set_weight(&v, 100, 3)
	r := view_dispatch(&v, strip.cmd_consume_right_into_focused())
	testing.expect_value(t, r.status, strip.Status.Ok)
	expect_approx(t, view_weight(&v, 101), 3) // mean of the destination weights
	// Column 0 now holds [100, 101]; consume 102 as well: mean of [3, 3] = 3.
	view_dispatch(&v, strip.cmd_consume_right_into_focused())
	expect_approx(t, view_weight(&v, 102), 3)
	// Nothing to the right: blocked consume leaves weights unchanged.
	before := len(v.weights)
	r = view_dispatch(&v, strip.cmd_consume_right_into_focused())
	testing.expect_value(t, r.count, 0)
	testing.expect_value(t, len(v.weights), before)
	expect_approx(t, view_weight(&v, 102), 3)
	// Closing a pane forgets its weight, so a reused ID starts at 1.
	view_dispatch(&v, strip.cmd_close_pane(102))
	expect_approx(t, view_weight(&v, 102), 1)
}

@(test)
test_drag_divider_through_view :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	view_dispatch(&v, strip.cmd_consume_right_into_focused())
	testing.expect_value(t, view_drag_divider(&v, 0, 0, 100), layout.Status.Ok)
	res := view_frame(&v, 0)
	testing.expect_value(t, res.status, layout.Status.Ok)
	a, _ := pane_row(res, 100)
	b, _ := pane_row(res, 101)
	expect_approx(t, a.target.h, 348)
	expect_approx(t, b.target.h, 148)
	// Out-of-range column and divider are explicit, not silent.
	testing.expect_value(t, view_drag_divider(&v, 9, 0, 10), layout.Status.Invalid_Input)
}

// ---------------------------------------------------------------------------
// Interpolation and transition sets

@(test)
test_interpolate_rect :: proc(t: ^testing.T) {
	from := layout.Rect {
		x = layout.pos_from_u64(0),
		w = layout.pos_from_u64(100),
		y = 0,
		h = 100,
	}
	to := from
	to.h = 48
	r, st := layout.interpolate_rect(from, to, 0.5) // 90 ms of 180
	testing.expect_value(t, st, layout.Status.Ok)
	expect_approx(t, r.h, 54.5)
	r, _ = layout.interpolate_rect(from, to, 0)
	testing.expect(t, layout.rect_equal(r, from))
	r, _ = layout.interpolate_rect(from, to, 1)
	testing.expect(t, layout.rect_equal(r, to))
	r, _ = layout.interpolate_rect(from, to, -3)
	testing.expect(t, layout.rect_equal(r, from))
	r, _ = layout.interpolate_rect(from, to, 7)
	testing.expect(t, layout.rect_equal(r, to))
	_, st = layout.interpolate_rect(from, to, math.nan_f64())
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	prev := from.h
	for i in 1 ..= 10 {
		s, _ := layout.interpolate_rect(from, to, f64(i) / 10)
		testing.expect(t, s.h <= prev && s.h >= to.h)
		prev = s.h
	}
}

@(test)
test_transition_set_by_id :: proc(t: ^testing.T) {
	a := layout.Rect {
		w = layout.pos_from_u64(100),
		h = 100,
	}
	b := a
	b.h = 48
	m := max(u64)
	prev := []layout.Id_Rect{{0, a}, {5, a}, {9, a}, {m, a}}
	next := []layout.Id_Rect{{0, b}, {5, a}, {7, b}, {m, b}}
	out := make([]layout.Transition, 4)
	defer delete(out)
	n, st := layout.transition_set(prev, next, out)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, n, 2) // 0 and MAX changed; 5 same; 7 new; 9 deleted
	testing.expect_value(t, out[0].id, 0)
	testing.expect_value(t, out[1].id, m)
	testing.expect(t, layout.rect_equal(out[0].from, a) && layout.rect_equal(out[0].to, b))
	// Unsorted input without scratch needs capacity; duplicates are invalid.
	_, st = layout.transition_set([]layout.Id_Rect{{2, a}, {1, a}}, next, out)
	testing.expect_value(t, st, layout.Status.Insufficient_Capacity)
	_, st = layout.transition_set(prev, []layout.Id_Rect{{1, a}, {1, b}}, out)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	_, st = layout.transition_set(prev, next, out[:1])
	testing.expect_value(t, st, layout.Status.Insufficient_Capacity)
}

key_work :: proc(n: int) -> layout.Key_Work {
	return layout.Key_Work {
		keys_a = make([]u64, n),
		idx_a = make([]int, n),
		keys_b = make([]u64, n),
		idx_b = make([]int, n),
		tmp = make([]int, n),
	}
}

delete_key_work :: proc(w: layout.Key_Work) {
	delete(w.keys_a)
	delete(w.idx_a)
	delete(w.keys_b)
	delete(w.idx_b)
	delete(w.tmp)
}

@(test)
test_transition_set_accepts_any_order_with_scratch :: proc(t: ^testing.T) {
	a := layout.Rect {
		w = layout.pos_from_u64(100),
		h = 100,
	}
	b := a
	b.h = 48
	m := max(u64)
	work := key_work(8)
	defer delete_key_work(work)
	out := make([]layout.Transition, 8)
	defer delete(out)

	// Both sides shuffled, including MAX and 0.
	prev := []layout.Id_Rect{{m, a}, {9, a}, {0, a}, {5, a}}
	next := []layout.Id_Rect{{7, b}, {m, b}, {5, a}, {0, b}}
	n, st := layout.transition_set(prev, next, out, work)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, n, 2)
	testing.expect_value(t, out[0].id, 0)
	testing.expect_value(t, out[1].id, m)
	testing.expect(t, layout.rect_equal(out[1].from, a) && layout.rect_equal(out[1].to, b))
	// Inputs are never reordered or written.
	testing.expect_value(t, prev[0].id, m)
	testing.expect_value(t, next[0].id, 7)

	// Only one side unsorted: the sorted side needs no scratch.
	small := layout.Key_Work {
		keys_b = work.keys_b,
		idx_b = work.idx_b,
		tmp = work.tmp,
	}
	n, st = layout.transition_set([]layout.Id_Rect{{0, a}, {5, a}, {m, a}}, next, out, small)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, n, 2)

	// Same result for shuffled and sorted inputs of equal content.
	n2, st2 := layout.transition_set(
		[]layout.Id_Rect{{0, a}, {5, a}, {9, a}, {m, a}},
		[]layout.Id_Rect{{0, b}, {5, a}, {7, b}, {m, b}},
		out,
	)
	testing.expect_value(t, st2, layout.Status.Ok)
	testing.expect_value(t, n2, n)

	// Non-adjacent duplicates are found by the sort; adjacent ones without it.
	_, st = layout.transition_set([]layout.Id_Rect{{3, a}, {1, a}, {3, b}}, next, out, work)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	_, st = layout.transition_set(prev, []layout.Id_Rect{{4, a}, {2, a}, {4, b}}, out, work)
	testing.expect_value(t, st, layout.Status.Invalid_Input)

	// Scratch too small for the unsorted side.
	short := work
	short.idx_a = work.idx_a[:2]
	_, st = layout.transition_set(prev, next, out, short)
	testing.expect_value(t, st, layout.Status.Insufficient_Capacity)

	// Output too small: untouched on failure.
	for i in 0 ..< len(out) {
		out[i].id = 777
	}
	_, st = layout.transition_set(prev, next, out[:1], work)
	testing.expect_value(t, st, layout.Status.Insufficient_Capacity)
	testing.expect_value(t, out[0].id, 777)

	// Nonfinite rect is invalid.
	bad := a
	bad.y = math.nan_f64()
	_, st = layout.transition_set([]layout.Id_Rect{{2, bad}, {1, a}}, next, out, work)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
}

@(test)
test_keyed_kernels_reject_overlapping_writable_slices :: proc(t: ^testing.T) {
	a := layout.Rect {
		w = layout.pos_from_u64(100),
		h = 100,
	}
	b := a
	b.h = 48
	work := key_work(8)
	defer delete_key_work(work)
	out := make([]layout.Transition, 8)
	defer delete(out)

	// out inside one of the inputs.
	rects := [4]layout.Id_Rect{{1, a}, {2, a}, {3, a}, {4, a}}
	other := []layout.Id_Rect{{1, b}, {2, b}}
	trs := (cast([^]layout.Transition)raw_data(rects[:]))[:2]
	_, st := layout.transition_set(rects[:], other, trs)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	_, st = layout.transition_set(other, rects[:], trs[1:])
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	testing.expect_value(t, rects[0].id, 1) // untouched

	// Scratch overlapping an input, out, or itself (unsorted path).
	prev := []layout.Id_Rect{{3, a}, {1, a}, {2, a}}
	next := []layout.Id_Rect{{2, b}, {3, b}, {1, b}}
	w1 := work
	w1.keys_a = (cast([^]u64)raw_data(prev))[:3]
	_, st = layout.transition_set(prev, next, out, w1)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	w2 := work
	w2.idx_b = w2.idx_a
	_, st = layout.transition_set(prev, next, out, w2)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	w3 := work
	w3.tmp = (cast([^]int)raw_data(out))[:3]
	_, st = layout.transition_set(prev, next, out, w3)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	// Disjoint storage works; prev and next may alias each other.
	n, st4 := layout.transition_set(prev, prev, out, work)
	testing.expect_value(t, st4, layout.Status.Ok)
	testing.expect_value(t, n, 0)
	n, st4 = layout.transition_set(prev, next, out, work)
	testing.expect_value(t, st4, layout.Status.Ok)
	testing.expect_value(t, n, 3)
	for i in 0 ..< 3 {
		testing.expect_value(t, out[i].id, u64(i + 1))
	}

	// tier_changes: same rules.
	tp := [4]layout.Id_Tier{{1, .Active}, {2, .Active}, {3, .Active}, {4, .Active}}
	tn := []layout.Id_Tier{{1, .Offscreen}, {2, .Active}}
	tout := make([]layout.Id_Tier, 4)
	defer delete(tout)
	_, st = layout.tier_changes(tp[:], tn, tp[:])
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	_, st = layout.tier_changes(tn, tp[:], tp[1:])
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	_, st = layout.tier_changes(tn, tp[:], tn)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	testing.expect_value(t, tp[1].id, 2) // untouched
	tp2 := []layout.Id_Tier{{3, .Active}, {1, .Active}}
	tn2 := []layout.Id_Tier{{2, .Active}, {1, .Offscreen}}
	wk := work
	wk.tmp = (cast([^]int)raw_data(tout))[:2]
	_, st = layout.tier_changes(tp2, tn2, tout, wk)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	// A shuffled call with disjoint storage works.
	tn3, st5 := layout.tier_changes(tp2, tn2, tout, work)
	testing.expect_value(t, st5, layout.Status.Ok)
	testing.expect_value(t, tn3, 2)
	testing.expect_value(t, tout[0].id, 1)
	testing.expect_value(t, tout[0].tier, layout.Tier.Offscreen)
	testing.expect_value(t, tout[1].id, 2)
	testing.expect_value(t, tout[1].tier, layout.Tier.Active)
}

@(test)
test_tier_changes_any_order_and_atomic_failure :: proc(t: ^testing.T) {
	work := key_work(8)
	defer delete_key_work(work)
	out := make([]layout.Id_Tier, 8)
	defer delete(out)
	prev := []layout.Id_Tier{{9, .Overscan}, {1, .Active}, {4, .Offscreen}, {2, .Active}}
	next := []layout.Id_Tier{{4, .Offscreen}, {3, .Offscreen}, {1, .Offscreen}, {2, .Active}, {max(u64), .Active}}
	n, st := layout.tier_changes(prev, next, out, work)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, n, 3) // 1 changed, 3 new, MAX new
	testing.expect_value(t, out[0].id, 1)
	testing.expect_value(t, out[1].id, 3)
	testing.expect_value(t, out[2].id, max(u64))
	// Unsorted without scratch, duplicates, a bad tag.
	_, st = layout.tier_changes(prev, next, out)
	testing.expect_value(t, st, layout.Status.Insufficient_Capacity)
	_, st = layout.tier_changes(prev, []layout.Id_Tier{{5, .Active}, {7, .Active}, {5, .Active}}, out, work)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	_, st = layout.tier_changes(prev, []layout.Id_Tier{{5, layout.Tier(9)}}, out, work)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	// Too-small output leaves it untouched.
	for i in 0 ..< len(out) {
		out[i].id = 555
	}
	_, st = layout.tier_changes(prev, next, out[:2], work)
	testing.expect_value(t, st, layout.Status.Insufficient_Capacity)
	testing.expect_value(t, out[0].id, 555)
	testing.expect_value(t, out[1].id, 555)
}

@(test)
test_frame_transitions_sample_and_interrupt :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	res := view_frame(&v, 0) // first frame: no origins
	testing.expect_value(t, res.status, layout.Status.Ok)
	testing.expect_value(t, len(res.transitions), 0)

	view_dispatch(&v, strip.cmd_consume_right_into_focused())
	res = view_frame(&v, 0)
	testing.expect_value(t, res.status, layout.Status.Ok)
	testing.expect(t, res.restarted)
	testing.expect_value(t, len(res.transitions), 2)
	testing.expect_value(t, res.transitions[0].id, 100)
	testing.expect_value(t, res.transitions[1].id, 101)
	a, _ := pane_row(res, 100)
	expect_approx(t, a.display.h, 500) // t = 0 shows the origin

	res = view_frame(&v, 0.09) // 90 ms: progress 7/8
	a, _ = pane_row(res, 100)
	b, _ := pane_row(res, 101)
	expect_approx(t, a.display.h, 500 - 252 * 0.875)
	expect_approx(t, b.display.x, 600 - 600 * 0.875)
	expect_approx(t, b.display.y, 24 + 252 * 0.875)
	testing.expect(t, res.animating)
	testing.expect(t, !res.restarted)

	// Interrupt: expel pane 101 again. Origins are the sampled values.
	view_dispatch(&v, strip.cmd_expel_active_from_focused())
	res = view_frame(&v, 0)
	testing.expect(t, res.restarted)
	found := false
	for tr in res.transitions {
		if tr.id == 100 {
			found = true
			expect_approx(t, tr.from.h, 500 - 252 * 0.875)
			expect_approx(t, tr.to.h, 500)
		}
	}
	testing.expect(t, found)

	// Late sample clears everything and shows targets exactly.
	res = view_frame(&v, 0.2)
	testing.expect_value(t, len(res.transitions), 0)
	a, _ = pane_row(res, 100)
	testing.expect_value(t, a.display.h, a.target.h)
	testing.expect(t, !res.animating)

	// A second unchanged frame, and a camera-only change, make no transitions.
	view_dispatch(&v, strip.cmd_set_camera_x(10))
	res = view_frame(&v, 0)
	testing.expect_value(t, len(res.transitions), 0)
	res = view_frame(&v, 0)
	testing.expect_value(t, len(res.transitions), 0)
}

@(test)
test_frame_negative_and_nonfinite_time :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	view_frame(&v, 0)
	view_dispatch(&v, strip.cmd_consume_right_into_focused())
	res := view_frame(&v, -1) // negative dt: no time passes
	testing.expect_value(t, res.status, layout.Status.Ok)
	a, _ := pane_row(res, 100)
	expect_approx(t, a.display.h, 500)
	res = view_frame(&v, math.nan_f64())
	testing.expect_value(t, res.status, layout.Status.Invalid_Input)
	// The failed frame left the live history untouched: the retry still works.
	res = view_frame(&v, 0.09)
	testing.expect_value(t, res.status, layout.Status.Ok)
	a, _ = pane_row(res, 100)
	expect_approx(t, a.display.h, 500 - 252 * 0.875)
}

// ---------------------------------------------------------------------------
// Drawing

@(test)
test_frame_stacked_column_geometry :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	view_dispatch(&v, strip.cmd_consume_right_into_focused())
	res := view_frame(&v, 0)
	testing.expect_value(t, res.status, layout.Status.Ok)
	testing.expect_value(t, len(res.panes), 2)
	testing.expect_value(t, len(res.headers), 1)
	testing.expect_value(t, len(res.dividers), 1)
	expect_approx(t, res.headers[0].rect.y, 0)
	expect_approx(t, res.headers[0].rect.h, 24)
	a, _ := pane_row(res, 100)
	b, _ := pane_row(res, 101)
	expect_approx(t, a.display.y, 24)
	expect_approx(t, b.display.y, 276)
	expect_approx(t, res.dividers[0].rect.y, 272)
	expect_approx(t, res.dividers[0].rect.h, 4)
	// Header and divider follow the sampled pane geometry.
	expect_approx(t, res.headers[0].rect.x, a.display.x)
	expect_approx(t, res.headers[0].rect.w, a.display.w)
	expect_approx(t, res.dividers[0].rect.w, a.display.w)
	// Only the active pane of the focused column is focused.
	testing.expect(t, b.focused && !a.focused) // consume activates the moved pane
	view_dispatch(&v, strip.cmd_focus_pane_step(-1))
	res = view_frame(&v, 0)
	a, _ = pane_row(res, 100)
	b, _ = pane_row(res, 101)
	testing.expect(t, a.focused && !b.focused)
}

@(test)
test_frame_offscreen_columns_keep_targets_without_mounting :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600, 600, 600}, 600, 524, 0)
	defer view_destroy(&v)
	res := view_frame(&v, 0)
	testing.expect_value(t, res.status, layout.Status.Ok)
	testing.expect_value(t, len(res.headers), 1) // only the active column
	testing.expect_value(t, len(res.columns), 4)
	far, _ := pane_row(res, 103)
	testing.expect_value(t, far.tier, layout.Tier.Offscreen)
	testing.expect_value(t, far.target.x.whole, 1800)
	expect_approx(t, far.target.h, 500)
	testing.expect_value(t, res.total_width, 2400)
}

// ---------------------------------------------------------------------------
// Camera

@(test)
test_camera_spring :: proc(t: ^testing.T) {
	c: layout.Camera
	testing.expect_value(t, layout.camera_retarget(&c, layout.pos_from_u64(2000)), layout.Status.Ok)
	last := 0.0
	for _ in 0 ..< 30 {
		testing.expect_value(t, layout.camera_step(&c, 1.0 / 60), layout.Status.Ok)
		p, _ := layout.camera_position(c)
		now := layout.pos_to_f64(p)
		testing.expect(t, now >= last && now <= 2000.5)
		last = now
	}
	testing.expect(t, layout.camera_settled(c))
	p, _ := layout.camera_position(c)
	testing.expect_value(t, p.whole, 2000) // exact settlement
	testing.expect_value(t, p.frac, 0)

	// Reverse while moving and compare with the closed form.
	c = {}
	layout.camera_retarget(&c, layout.pos_from_u64(1000))
	layout.camera_step(&c, 1.0 / 60)
	v0 := c.velocity
	prior, valid := layout.camera_position(c)
	testing.expect(t, valid)
	layout.camera_retarget(&c, layout.pos_from_u64(0))
	expect_approx(t, c.velocity, v0) // velocity preserved by retarget
	pos_before, _ := layout.camera_position(c)
	testing.expect_value(t, pos_before, prior)
	h := 1.0 / 60
	d := c.offset
	b := c.velocity + 28 * d
	a := math.exp(-28.0 * h)
	layout.camera_step(&c, h)
	expect_approx(t, c.offset, (d + b * h) * a)
	expect_approx(t, c.velocity, (v0 - 28 * b * h) * a)

	// Mixed frame times stay finite and settle.
	dts := [3]f64{0.008, 0.033, 0.1}
	for i in 0 ..< 60 {
		testing.expect_value(t, layout.camera_step(&c, dts[i % 3]), layout.Status.Ok)
		testing.expect(t, layout.is_finite(c.offset))
	}
	testing.expect(t, layout.camera_settled(c))

	// Strict thresholds on both sides.
	c = {
		offset   = 0.49,
		velocity = 4.99,
	}
	testing.expect(t, layout.camera_settled(c))
	c.offset = 0.5
	testing.expect(t, !layout.camera_settled(c))
	c = {
		offset   = 0.1,
		velocity = 5,
	}
	testing.expect(t, !layout.camera_settled(c))

	// Zero and negative dt preserve the input; a long frame is capped.
	c = {
		offset   = 100,
		velocity = 50,
	}
	layout.camera_step(&c, 0)
	testing.expect_value(t, c.offset, 100)
	layout.camera_step(&c, -1)
	testing.expect_value(t, c.offset, 100)
	e1 := layout.Camera {
		offset = 100,
	}
	e2 := e1
	layout.camera_step(&e1, 5)
	layout.camera_step(&e2, 1.0 / 30)
	testing.expect_value(t, e1.offset, e2.offset)

	// Nonfinite dt is rejected without change; set_position zeroes velocity.
	before := c
	testing.expect_value(t, layout.camera_step(&c, math.nan_f64()), layout.Status.Invalid_Input)
	testing.expect_value(t, c, before)
	layout.camera_set_position(&c, layout.pos_from_u64(25))
	testing.expect_value(t, c.velocity, 0)
	testing.expect_value(t, c.offset, 0)
	p, _ = layout.camera_position(c)
	testing.expect_value(t, p.whole, 25)
}

@(test)
test_camera_exact_above_2_pow_53 :: proc(t: ^testing.T) {
	base := u64(1) << 60
	c: layout.Camera
	layout.camera_set_position(&c, layout.pos_from_u64(base))
	layout.camera_retarget(&c, layout.pos_from_u64(base + 7))
	expect_approx(t, c.offset, -7)
	for _ in 0 ..< 60 {
		layout.camera_step(&c, 1.0 / 30)
	}
	p, _ := layout.camera_position(c)
	testing.expect_value(t, p.whole, i128(base + 7))
	// Adjacent integers stay distinct in display coordinates.
	a := layout.pos_diff(layout.pos_from_u64(base + 1), layout.pos_from_u64(base))
	testing.expect_value(t, a, 1)
}

@(test)
test_first_measurement_jumps_then_resize_retargets :: proc(t: ^testing.T) {
	cfg := strip.Config {
		min_width = 1,
		center    = .Always,
	}
	v: View
	testing.expect_value(t, view_init(&v, cfg, CAP, 1, 524, 1), layout.Status.Ok)
	defer view_destroy(&v)
	for i in 0 ..< 3 {
		view_dispatch(&v, strip.cmd_insert_column_after(u64(100 + i), strip.fixed_width(500)))
	}
	view_dispatch(&v, strip.cmd_focus_column(2))
	view_measure(&v, 800, 524)
	snap, _ := strip.snapshot(&v.s)
	p, _ := layout.camera_position(v.camera)
	testing.expect_value(t, p.whole, i128(snap.camera_x)) // jumped
	testing.expect(t, layout.camera_settled(v.camera))
	view_measure(&v, 400, 524)
	snap, _ = strip.snapshot(&v.s)
	testing.expect_value(t, v.camera.target.whole, i128(snap.camera_x)) // retargeted
}

// ---------------------------------------------------------------------------
// Overview

@(test)
test_overview_geometry_uses_normal_viewport :: proc(t: ^testing.T) {
	cfg := strip.Config {
		min_width = 1,
	}
	s: strip.Strip
	testing.expect_value(t, strip.init(&s, cfg), strip.Status.Ok)
	defer strip.release(&s)
	strip.apply(&s, strip.cmd_insert_column_after(1, strip.proportion(1, 1)), 1200)
	cols := make([]layout.Overview_Column, 4)
	vis := make([]u64, 4)
	defer delete(cols)
	defer delete(vis)
	n, nv, ext, st := layout.overview_geometry(&s, 1200, 45, 0, cols, vis)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, nv, 1)
	testing.expect_value(t, ext, 2666)
	expect_approx(t, cols[0].w, 540)
	// Explicit origin outside the scroll range gives negative screen x.
	_, _, _, st = layout.overview_geometry(&s, 1200, 45, 100, cols, vis)
	expect_approx(t, cols[0].x, -45)
	// Too-small outputs are reported.
	_, _, _, st = layout.overview_geometry(&s, 1200, 45, 0, cols[:0], vis)
	testing.expect_value(t, st, layout.Status.Insufficient_Capacity)
	// Zoom is clamped to [20, 100]; zero viewport shows nothing.
	_, nv, ext, _ = layout.overview_geometry(&s, 0, 0, 0, cols, vis)
	testing.expect_value(t, nv, 0)
	testing.expect_value(t, ext, 0)
	_, _, ext, _ = layout.overview_geometry(&s, 1000, 150, 0, cols, vis)
	testing.expect_value(t, ext, 1000)
	_, _, ext, _ = layout.overview_geometry(&s, 1000, 0, 0, cols, vis)
	testing.expect_value(t, ext, 5000)
	_, _, ext, _ = layout.overview_geometry(&s, max(u64), 20, 0, cols, vis)
	testing.expect_value(t, ext, max(u64))
}

@(test)
test_click_exit_recenters_in_normal_domain :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	r := view_dispatch(&v, strip.cmd_toggle_overview(45))
	testing.expect_value(t, r.status, strip.Status.Ok)
	snap, _ := strip.snapshot(&v.s)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Overview)

	plan, st := layout.overview_exit(&v.s, 1200, v.overview_pos, 2)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, plan.start.whole, 733)
	testing.expect_value(t, plan.toggle.kind, strip.Command_Kind.Toggle_Overview)
	testing.expect_value(t, plan.toggle.zoom, 45)
	testing.expect_value(t, plan.focus_cmd.kind, strip.Command_Kind.Focus_Column)
	testing.expect_value(t, plan.focus_cmd.index, 2)
	// Building the plan applied nothing.
	snap2, _ := strip.snapshot(&v.s)
	testing.expect_value(t, snap2, snap)

	testing.expect(t, view_exit_overview(&v, 2))
	snap, _ = strip.snapshot(&v.s)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Normal)
	testing.expect_value(t, snap.focus_column, 2)
	testing.expect_value(t, snap.camera_x, 600)
	testing.expect_value(t, v.camera.target.whole, 600)
	p, _ := layout.camera_position(v.camera)
	testing.expect_value(t, p.whole, 733) // the spring starts at the captured position
	res := view_frame(&v, 0)
	testing.expect_value(t, res.status, layout.Status.Ok)
	testing.expect_value(t, len(res.visible), 2)
	testing.expect_value(t, res.visible[0], 1)
	testing.expect_value(t, res.visible[1], 2)
	// Exiting again while in Normal is an explicit error.
	_, st = layout.overview_exit(&v.s, 1200, v.overview_pos, 0)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
}

@(test)
test_exit_clamps_fraction_at_limit_and_saturates :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	view_dispatch(&v, strip.cmd_toggle_overview(45))
	frac := layout.Position {
		whole = 0,
		frac  = 0.25,
	}
	plan, st := layout.overview_exit(&v.s, 1200, frac, 1)
	testing.expect_value(t, st, layout.Status.Ok)
	// S - E < 0, so the clamp pins the position at zero and drops the fraction.
	testing.expect_value(t, plan.start.whole, 733)
	testing.expect_value(t, plan.start.frac, 0)
	// A far-out position clamps to the limit.
	far := layout.Position {
		whole = 1 << 80,
	}
	plan, _ = layout.overview_exit(&v.s, 1200, far, 1)
	testing.expect_value(t, plan.start.whole, 733)
	// Negative positions clamp to zero; NaN fractions are rejected.
	neg := layout.Position {
		whole = -5,
	}
	plan, _ = layout.overview_exit(&v.s, 1200, neg, 0)
	testing.expect_value(t, plan.start.whole, 733)
	_, st = layout.overview_exit(&v.s, 1200, {whole = 0, frac = math.nan_f64()}, 0)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
}

@(test)
test_overview_frame_scales_x_and_width_only :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	view_dispatch(&v, strip.cmd_toggle_overview(50))
	v.overview_pos = layout.Position {
		whole = 0,
		frac  = 0.5,
	}
	res := view_frame(&v, 0)
	testing.expect_value(t, res.status, layout.Status.Ok)
	testing.expect(t, res.overview)
	expect_approx(t, res.scale, 0.5)
	b, _ := pane_row(res, 101)
	expect_approx(t, b.display.x, (600 - 0.5) * 0.5) // fractional position retained
	expect_approx(t, b.display.w, 300)
	expect_approx(t, b.display.h, 500) // height is not scaled
	expect_approx(t, b.display.y, 24)
	testing.expect_value(t, b.target.x.whole, 600) // canonical target stays in normal units
}

@(test)
test_overview_wheel_and_clamp :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {300, 300, 300, 300, 300}, 200, 524, 1)
	defer view_destroy(&v)
	view_dispatch(&v, strip.cmd_toggle_overview(50)) // extent 400, limit 1100
	v.overview_pos = layout.pos_from_u64(100)
	testing.expect(t, view_wheel(&v, 0, 40, false, false, false)) // overview: dy wins ties
	testing.expect_value(t, v.overview_pos.whole, 20)
	testing.expect(t, view_wheel(&v, 0, -1e9, false, false, false))
	testing.expect_value(t, v.overview_pos.whole, 1100) // far clamp
	testing.expect(t, view_wheel(&v, 0, 1e9, false, false, false))
	testing.expect_value(t, v.overview_pos.whole, 0)
	clamped, st := layout.overview_clamp(&v.s, 200, 50, layout.Position{whole = 5000, frac = 0.5})
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, clamped.whole, 1100)
	testing.expect_value(t, clamped.frac, 0)
}

// ---------------------------------------------------------------------------
// Tiers

@(test)
test_tiers_and_changes :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600, 600}, 600, 524, 1)
	defer view_destroy(&v)
	res := view_frame(&v, 0)
	testing.expect_value(t, res.status, layout.Status.Ok)
	testing.expect_value(t, res.columns[0].tier, layout.Tier.Active)
	testing.expect_value(t, res.columns[1].tier, layout.Tier.Overscan)
	testing.expect_value(t, res.columns[2].tier, layout.Tier.Offscreen)
	testing.expect_value(t, len(res.changes), 3) // first observation of every ID
	testing.expect_value(t, res.changes[2].tier, layout.Tier.Offscreen)
	res = view_frame(&v, 0)
	testing.expect_value(t, len(res.changes), 0) // identical second frame

	// Radius zero and camera 600: only changed IDs, once, ascending.
	v.overscan = 0
	layout.camera_set_position(&v.camera, layout.pos_from_u64(600))
	res = view_frame(&v, 0)
	testing.expect_value(t, len(res.changes), 2)
	testing.expect_value(t, res.changes[0].id, 100)
	testing.expect_value(t, res.changes[0].tier, layout.Tier.Offscreen)
	testing.expect_value(t, res.changes[1].id, 101)
	testing.expect_value(t, res.changes[1].tier, layout.Tier.Active)
	res = view_frame(&v, 0)
	testing.expect_value(t, len(res.changes), 0)

	// Exact touches: a column starting at the interval end is not active, a
	// column ending at the start is not active.
	layout.camera_set_position(&v.camera, layout.pos_from_u64(300))
	res = view_frame(&v, 0)
	testing.expect_value(t, len(res.visible), 2)
	// Fractional camera: Normal rounds half up (299.5 -> 300).
	layout.camera_set_position(&v.camera, layout.Position{whole = 299, frac = 0.5})
	res = view_frame(&v, 0)
	testing.expect_value(t, res.start, 300)
	layout.camera_set_position(&v.camera, layout.Position{whole = 299, frac = 0.25})
	res = view_frame(&v, 0)
	testing.expect_value(t, res.start, 299)
	// Huge radius marks everything non-active as Overscan.
	v.overscan = max(u64)
	layout.camera_set_position(&v.camera, layout.pos_from_u64(0))
	res = view_frame(&v, 0)
	testing.expect_value(t, res.columns[2].tier, layout.Tier.Overscan)
}

@(test)
test_tier_kernels :: proc(t: ^testing.T) {
	cfg := strip.Config {
		min_width = 1,
	}
	s: strip.Strip
	testing.expect_value(t, strip.init(&s, cfg), strip.Status.Ok)
	defer strip.release(&s)
	for i in 0 ..< 3 {
		strip.apply(&s, strip.cmd_insert_column_after(u64(i), strip.fixed_width(600)), 600)
	}
	out: [4]layout.Tier
	n, st := layout.column_tiers(&s, 600, 0, 600, 1, out[:])
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, n, 3)
	testing.expect_value(t, out[0], layout.Tier.Active)
	testing.expect_value(t, out[1], layout.Tier.Overscan)
	testing.expect_value(t, out[2], layout.Tier.Offscreen)
	// Gap-only (empty) interval has no active or overscan columns.
	n, _ = layout.column_tiers(&s, 600, 5, 5, 3, out[:])
	for i in 0 ..< n {
		testing.expect_value(t, out[i], layout.Tier.Offscreen)
	}
	_, st = layout.column_tiers(&s, 600, 0, 600, 1, out[:2])
	testing.expect_value(t, st, layout.Status.Insufficient_Capacity)

	prev := []layout.Id_Tier{{1, .Active}, {2, .Active}, {4, .Offscreen}}
	next := []layout.Id_Tier{{1, .Offscreen}, {2, .Active}, {3, .Offscreen}}
	chg: [4]layout.Id_Tier
	cn, cst := layout.tier_changes(prev, next, chg[:])
	testing.expect_value(t, cst, layout.Status.Ok)
	testing.expect_value(t, cn, 2) // 1 changed, 3 new, 2 same, 4 removed
	testing.expect_value(t, chg[0].id, 1)
	testing.expect_value(t, chg[1].id, 3)
	_, cst = layout.tier_changes(next[:1], []layout.Id_Tier{{2, .Active}, {2, .Active}}, chg[:])
	testing.expect_value(t, cst, layout.Status.Invalid_Input)
}

// ---------------------------------------------------------------------------
// Snap and wheel

@(test)
test_snap_target :: proc(t: ^testing.T) {
	cfg := strip.Config {
		min_width = 1,
	}
	s: strip.Strip
	testing.expect_value(t, strip.init(&s, cfg), strip.Status.Ok)
	defer strip.release(&s)
	idx, st := layout.snap_target(&s, 600, {})
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, idx, 0) // empty strip
	for i in 0 ..< 3 {
		strip.apply(&s, strip.cmd_insert_column_after(u64(i), strip.fixed_width(600)), 600)
	}
	idx, _ = layout.snap_target(&s, 600, layout.pos_from_u64(650))
	testing.expect_value(t, idx, 1)
	idx, _ = layout.snap_target(&s, 600, layout.pos_from_u64(300)) // exact tie: first index
	testing.expect_value(t, idx, 0)
	idx, _ = layout.snap_target(&s, 600, layout.Position{whole = 300, frac = 0.25})
	testing.expect_value(t, idx, 1)
	idx, _ = layout.snap_target(&s, 600, layout.Position{whole = 299, frac = 0.75})
	testing.expect_value(t, idx, 0)
	// Negative and far positions saturate to the end columns.
	idx, _ = layout.snap_target(&s, 600, layout.Position{whole = -1000})
	testing.expect_value(t, idx, 0)
	idx, _ = layout.snap_target(&s, 600, layout.pos_from_u64(1 << 40))
	testing.expect_value(t, idx, 2)
	_, st = layout.snap_target(&s, 600, layout.Position{frac = 2})
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	_, st = layout.snap_target(nil, 600, {})
	testing.expect_value(t, st, layout.Status.Invalid_Strip)
}

@(test)
test_snap_one_pixel_discrimination_at_large_coordinates :: proc(t: ^testing.T) {
	// Two columns with widths straddling 2^53 so float centers would collide.
	base := u64(1) << 53
	cfg := strip.Config {
		min_width = 1,
	}
	s: strip.Strip
	testing.expect_value(t, strip.init(&s, cfg), strip.Status.Ok)
	defer strip.release(&s)
	strip.apply(&s, strip.cmd_insert_column_after(1, strip.fixed_width(base)), 10)
	strip.apply(&s, strip.cmd_insert_column_after(2, strip.fixed_width(3)), 10)
	// Viewport 2 so the view center is pos + 1. Column 1 center is base + 1.5.
	// pos = base: center base + 1 -> |0.5| to column 1, far from column 0.
	idx, _ := layout.snap_target(&s, 2, layout.pos_from_u64(base))
	testing.expect_value(t, idx, 1)
	// Column 0 center is base/2; the one-pixel neighbour on the left decides.
	idx, _ = layout.snap_target(&s, 2, layout.pos_from_u64(base / 2 - 1))
	testing.expect_value(t, idx, 0)
}

@(test)
test_wheel_axis :: proc(t: ^testing.T) {
	r, st := layout.wheel_axis(.Normal, 0, 1, false, false, false)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect(t, !r.has) // absent without shift
	r, _ = layout.wheel_axis(.Normal, 0, 1, true, true, false)
	testing.expect(t, r.has)
	testing.expect_value(t, r.delta, 40)
	r, _ = layout.wheel_axis(.Normal, 5, 3, false, false, false)
	testing.expect_value(t, r.delta, 5)
	r, _ = layout.wheel_axis(.Normal, -5, 3, false, true, true)
	testing.expect_value(t, r.delta, 200) // lines once, then inversion
	r, _ = layout.wheel_axis(.Normal, 3, 3, true, false, false) // tie with shift picks dy
	testing.expect_value(t, r.delta, 3)
	r, _ = layout.wheel_axis(.Normal, 3, 3, false, false, false)
	testing.expect(t, !r.has)
	r, _ = layout.wheel_axis(.Normal, 0, 0, true, false, true) // selected zero is not absent
	testing.expect(t, r.has)
	testing.expect_value(t, r.delta, 0)
	r, _ = layout.wheel_axis(.Overview, 3, 3, false, false, false) // dy wins ties, no shift needed
	testing.expect_value(t, r.delta, 3)
	r, _ = layout.wheel_axis(.Overview, 9, 3, false, false, false)
	testing.expect_value(t, r.delta, 9)
	_, st = layout.wheel_axis(.Normal, math.nan_f64(), 0, true, false, false)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	_, st = layout.wheel_axis(.Normal, 1e308, 0, true, true, false)
	testing.expect_value(t, st, layout.Status.Unrepresentable)
}

@(test)
test_normal_wheel_and_commit :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600, 600}, 600, 524, 1)
	defer view_destroy(&v)
	testing.expect(t, !view_wheel(&v, 0, 5, false, false, false)) // absent: no change
	testing.expect(t, view_wheel(&v, -300, 0, false, false, false)) // dx subtracts: moves right
	p, _ := layout.camera_position(v.camera)
	testing.expect_value(t, p.whole, 300)
	testing.expect(t, view_wheel(&v, -1e9, 0, false, false, false))
	p, _ = layout.camera_position(v.camera)
	testing.expect_value(t, p.whole, 1200) // clamped to S - V
	testing.expect(t, view_wheel(&v, 1e9, 0, false, false, false))
	p, _ = layout.camera_position(v.camera)
	testing.expect_value(t, p.whole, 0)
	// Free commit rounds; snap commit focuses the nearest column.
	layout.camera_set_position(&v.camera, layout.Position{whole = 649, frac = 0.5})
	testing.expect(t, view_commit_scroll(&v, false, nil))
	snap, _ := strip.snapshot(&v.s)
	testing.expect_value(t, snap.camera_x, 650)
	testing.expect(t, view_commit_scroll(&v, true, layout.Position{whole = 1190}))
	snap, _ = strip.snapshot(&v.s)
	testing.expect_value(t, snap.focus_column, 2)
}

// ---------------------------------------------------------------------------
// Numerics

@(test)
test_position_arithmetic :: proc(t: ^testing.T) {
	p, ok := layout.pos_add({whole = 5, frac = 0.75}, 0.5)
	testing.expect(t, ok)
	testing.expect_value(t, p.whole, 6)
	testing.expect_value(t, p.frac, 0.25)
	p, ok = layout.pos_add({whole = 5, frac = 0.25}, -0.5)
	testing.expect_value(t, p.whole, 4)
	testing.expect_value(t, p.frac, 0.75)
	_, ok = layout.pos_add({}, math.inf_f64(1))
	testing.expect(t, !ok)
	_, ok = layout.pos_add({}, math.nan_f64())
	testing.expect(t, !ok)
	_, ok = layout.pos_add({}, 1e31)
	testing.expect(t, !ok)
	m := layout.pos_from_u64(max(u64))
	testing.expect_value(t, layout.pos_floor_u64({whole = 1 << 70}), max(u64))
	testing.expect_value(t, layout.pos_floor_u64({whole = -3}), 0)
	testing.expect_value(t, layout.pos_round_u64({whole = 1 << 70}), max(u64))
	testing.expect_value(t, layout.pos_round_u64(m), max(u64)) // no wrap at M
	testing.expect_value(t, layout.pos_round_u64({whole = -1, frac = 0.5}), 0)
	// Adjacent integers around 2^24, 2^53 and M stay one apart.
	bases := [3]u64{1 << 24, 1 << 53, max(u64) - 1}
	for base in bases {
		testing.expect_value(t, layout.pos_diff(layout.pos_from_u64(base + 1), layout.pos_from_u64(base)), 1)
	}
}

@(test)
test_frame_rejects_nonfinite_inputs_and_keeps_state :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	good := view_frame(&v, 0)
	testing.expect_value(t, good.status, layout.Status.Ok)
	active := v.l.active
	nan := math.nan_f64()
	inf := math.inf_f64(1)

	fi := layout.Frame_Input {
		viewport = 1200,
		height   = 524,
		camera   = v.camera,
		overscan = 1,
		weights  = v.weights[:],
	}
	bad := fi
	bad.height = nan
	testing.expect_value(t, layout.frame(&v.l, &v.s, bad).status, layout.Status.Invalid_Input)
	bad = fi
	bad.elapsed_ms = inf
	testing.expect_value(t, layout.frame(&v.l, &v.s, bad).status, layout.Status.Invalid_Input)
	bad = fi
	bad.camera.offset = nan
	testing.expect_value(t, layout.frame(&v.l, &v.s, bad).status, layout.Status.Invalid_Input)
	bad = fi
	bad.camera.velocity = -inf
	testing.expect_value(t, layout.frame(&v.l, &v.s, bad).status, layout.Status.Invalid_Input)
	bad = fi
	bad.overview.frac = nan
	testing.expect_value(t, layout.frame(&v.l, &v.s, bad).status, layout.Status.Invalid_Input)
	bad = fi
	ws := []layout.Id_Weight{{100, nan}}
	bad.weights = ws
	testing.expect_value(t, layout.frame(&v.l, &v.s, bad).status, layout.Status.Invalid_Input)
	bad = fi
	bad.has_snap = true
	bad.snap.frac = inf
	testing.expect_value(t, layout.frame(&v.l, &v.s, bad).status, layout.Status.Invalid_Input)
	testing.expect_value(t, v.l.active, active) // no bank swap on error

	// Duplicate keys in the weights are rejected.
	dup := []layout.Id_Weight{{100, 1}, {100, 2}}
	bad = fi
	bad.weights = dup
	testing.expect_value(t, layout.frame(&v.l, &v.s, bad).status, layout.Status.Invalid_Input)
	// Nil strip and nil layout.
	testing.expect_value(t, layout.frame(&v.l, nil, fi).status, layout.Status.Invalid_Strip)
	testing.expect_value(t, layout.frame(nil, &v.s, fi).status, layout.Status.Invalid_Input)
}

@(test)
test_frame_accepts_unordered_weights_and_missing_ids :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	view_dispatch(&v, strip.cmd_consume_right_into_focused())
	// Weights for IDs in descending order with 0 and MAX present but unused.
	ws := []layout.Id_Weight{{max(u64), 5}, {101, 3}, {0, 9}}
	fi := layout.Frame_Input {
		viewport = 1200,
		height   = 524,
		camera   = v.camera,
		overscan = 1,
		weights  = ws,
	}
	res := layout.frame(&v.l, &v.s, fi)
	testing.expect_value(t, res.status, layout.Status.Ok)
	a, _ := pane_row(res, 100) // missing weight defaults to 1
	b, _ := pane_row(res, 101)
	// Weights 1 and 3 in 496 px: 124 and 372.
	expect_approx(t, a.target.h, 124)
	expect_approx(t, b.target.h, 372)
}

// ---------------------------------------------------------------------------
// Storage and cost

@(test)
test_storage_sizing_and_overflow :: proc(t: ^testing.T) {
	b, st := layout.storage_bytes({})
	testing.expect_value(t, b, 0)
	testing.expect_value(t, st, layout.Status.Ok)
	_, st = layout.storage_bytes({columns = -1})
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	_, st = layout.storage_bytes({columns = max(int), panes = max(int), stack = 1, weights = 1})
	testing.expect_value(t, st, layout.Status.Size_Overflow)
	l: layout.Layout
	testing.expect_value(t, layout.layout_init(&l, {panes = max(int) / 2}), layout.Status.Size_Overflow)
	b, st = layout.storage_bytes(CAP)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect(t, b > 0)
	// An empty layout needs no element slots and still draws an empty strip.
	testing.expect_value(t, layout.layout_init(&l, {}), layout.Status.Ok)
	defer layout.layout_destroy(&l)
	s: strip.Strip
	strip.init(&s, {min_width = 1})
	defer strip.release(&s)
	res := layout.frame(&l, &s, layout.Frame_Input{viewport = 100, height = 100})
	testing.expect_value(t, res.status, layout.Status.Ok)
	testing.expect_value(t, len(res.panes), 0)
	testing.expect_value(t, res.total_width, 0)
}

@(test)
test_each_capacity_one_short_then_retry :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	view_dispatch(&v, strip.cmd_consume_right_into_focused()) // stack of 2 + 1 column: 2 columns, 3 panes
	good := view_frame(&v, 0)
	testing.expect_value(t, good.status, layout.Status.Ok)

	try :: proc(t: ^testing.T, s: ^strip.Strip, c: layout.Capacity, weights: []layout.Id_Weight, want: layout.Status) {
		l: layout.Layout
		testing.expect_value(t, layout.layout_init(&l, c), layout.Status.Ok)
		defer layout.layout_destroy(&l)
		fi := layout.Frame_Input {
			viewport = 1200,
			height   = 524,
			overscan = 1,
			weights  = weights,
		}
		testing.expect_value(t, layout.frame(&l, s, fi).status, want)
		if want != .Ok {
			testing.expect_value(t, l.active, 0)
		}
	}
	ws := []layout.Id_Weight{{100, 1}, {101, 1}}
	try(t, &v.s, {columns = 2, panes = 3, stack = 2, weights = 2}, ws, .Ok) // exact fit
	try(t, &v.s, {columns = 1, panes = 3, stack = 2, weights = 2}, ws, .Insufficient_Capacity)
	try(t, &v.s, {columns = 2, panes = 2, stack = 2, weights = 2}, ws, .Insufficient_Capacity)
	try(t, &v.s, {columns = 2, panes = 3, stack = 1, weights = 2}, ws, .Insufficient_Capacity)
	try(t, &v.s, {columns = 2, panes = 3, stack = 2, weights = 1}, ws, .Insufficient_Capacity)

	// Retry with fresh capacity and migrated history yields identical output.
	old := &v.l
	bigger: layout.Layout
	testing.expect_value(t, layout.layout_init(&bigger, {columns = 32, panes = 64, stack = 32, weights = 64}), layout.Status.Ok)
	defer layout.layout_destroy(&bigger)
	testing.expect_value(t, layout.layout_migrate(&bigger, old), layout.Status.Ok)
	fi := layout.Frame_Input {
		viewport = 1200,
		height   = 524,
		camera   = v.camera,
		overscan = 1,
		weights  = v.weights[:],
	}
	r1 := layout.frame(&bigger, &v.s, fi)
	r2 := layout.frame(old, &v.s, fi)
	testing.expect_value(t, r1.status, layout.Status.Ok)
	testing.expect_value(t, len(r1.panes), len(r2.panes))
	testing.expect_value(t, len(r1.changes), len(r2.changes))
	testing.expect_value(t, len(r1.transitions), len(r2.transitions))
	for i in 0 ..< len(r1.panes) {
		testing.expect_value(t, r1.panes[i].display, r2.panes[i].display)
	}
}

@(test)
test_poisoned_outputs_do_not_leak_into_results :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	// Poison every output and scratch tail before the frame.
	for b in 0 ..< 2 {
		bk := &v.l.banks[b]
		for &r in bk.rows {
			r.display = {-7, -7, -7, -7}
		}
		for &h in bk.headers {
			h.rect = {-7, -7, -7, -7}
		}
		for &d in bk.dividers {
			d.rect = {-7, -7, -7, -7}
		}
	}
	res := view_frame(&v, 0)
	testing.expect_value(t, res.status, layout.Status.Ok)
	for r in res.panes {
		testing.expect(t, r.display.h > 0)
	}
	testing.expect_value(t, len(res.headers), 2)
	for h in res.headers {
		testing.expect(t, h.rect.h == 24)
	}
	testing.expect_value(t, len(res.dividers), 0)
}

@(test)
test_frames_drags_and_interruptions_do_not_allocate :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	cfg := strip.Config {
		min_width = 1,
	}
	v: View
	testing.expect_value(t, view_init(&v, cfg, CAP, 1200, 524, 1, alloc), layout.Status.Ok)
	for i in 0 ..< 4 {
		view_dispatch(&v, strip.cmd_insert_column_after(u64(100 + i), strip.fixed_width(600)))
	}
	view_dispatch(&v, strip.cmd_focus_column(0))
	view_dispatch(&v, strip.cmd_consume_right_into_focused())
	view_dispatch(&v, strip.cmd_consume_right_into_focused())
	v.measured = true

	// Keyed kernels with caller scratch, prepared before the measured region.
	kwork := key_work(8)
	defer delete_key_work(kwork)
	krects := []layout.Id_Rect{{5, {}}, {1, {}}, {3, {}}}
	krects2 := []layout.Id_Rect{{3, {h = 9}}, {5, {h = 9}}, {7, {}}}
	ktrans := make([]layout.Transition, 4)
	defer delete(ktrans)
	ktiers := []layout.Id_Tier{{5, .Active}, {1, .Offscreen}}
	ktiers2 := []layout.Id_Tier{{2, .Active}, {1, .Active}}
	kchg := make([]layout.Id_Tier, 4)
	defer delete(kchg)

	// Both the context and the temp allocator are counted: none may be used.
	temp_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&temp_track, context.allocator)
	defer mem.tracking_allocator_destroy(&temp_track)
	allocs := track.total_allocation_count
	frees := track.total_free_count
	previous_temp := context.temp_allocator
	context.temp_allocator = mem.tracking_allocator(&temp_track)
	for i in 0 ..< 200 {
		if i % 20 == 0 {
			v.layout_changed = true // interruptions
			testing.expect_value(t, view_drag_divider(&v, 0, i % 2, 7), layout.Status.Ok)
			_, kst := layout.transition_set(krects, krects2, ktrans, kwork)
			testing.expect_value(t, kst, layout.Status.Ok)
			_, kst = layout.tier_changes(ktiers, ktiers2, kchg, kwork)
			testing.expect_value(t, kst, layout.Status.Ok)
		}
		res := view_frame(&v, 1.0 / 60)
		testing.expect_value(t, res.status, layout.Status.Ok)
	}
	context.temp_allocator = previous_temp
	testing.expect_value(t, track.total_allocation_count, allocs)
	testing.expect_value(t, track.total_free_count, frees)
	testing.expect_value(t, temp_track.total_allocation_count, 0)
	testing.expect_value(t, temp_track.total_free_count, 0)
	view_destroy(&v)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

Failing :: struct {
	backing:   mem.Allocator,
	remaining: int,
}

failing_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Failing)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.remaining <= 0 {
			return nil, .Out_Of_Memory
		}
		f.remaining -= 1
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_layout_init_allocation_failure_leaves_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	f := Failing {
		backing = mem.tracking_allocator(&track),
	}
	alloc := runtime.Allocator {
		procedure = failing_proc,
		data      = &f,
	}
	failures := 0
	for n in 0 ..< 40 {
		f.remaining = n
		l: layout.Layout
		st := layout.layout_init(&l, CAP, alloc)
		if st == .Ok {
			layout.layout_destroy(&l)
		} else {
			failures += 1
			testing.expect_value(t, st, layout.Status.Out_Of_Memory)
			testing.expect(t, !layout.layout_live(&l))
		}
		testing.expect_value(t, len(track.allocation_map), 0)
	}
	testing.expect(t, failures > 0)
}

// ---------------------------------------------------------------------------
// Round 2 regressions

@(test)
test_camera_nil_zero_dt_and_position_limit :: proc(t: ^testing.T) {
	testing.expect_value(t, layout.camera_set_position(nil, layout.Position{}), layout.Status.Invalid_Input)
	testing.expect_value(t, layout.camera_retarget(nil, layout.Position{}), layout.Status.Invalid_Input)
	testing.expect_value(t, layout.camera_step(nil, 0.01), layout.Status.Invalid_Input)

	// dt == 0 preserves a valid camera even when OMEGA * velocity would overflow.
	c := layout.Camera {
		velocity = 1e307,
	}
	testing.expect_value(t, layout.camera_step(&c, 0), layout.Status.Ok)
	testing.expect_value(t, c.velocity, 1e307)
	testing.expect_value(t, c.offset, 0)

	// A step that would leave |offset| beyond POSITION_LIMIT fails atomically.
	huge := layout.Camera {
		velocity = 1e300,
	}
	before := huge
	testing.expect_value(t, layout.camera_step(&huge, 1.0 / 30), layout.Status.Unrepresentable)
	testing.expect_value(t, huge, before)
	testing.expect(t, layout.camera_valid(huge))
}

@(test)
test_interpolate_rect_never_leaves_its_endpoints :: proc(t: ^testing.T) {
	// ease(t) rounds to exactly 1 while t < 1; the result must not pass `to`.
	from := layout.Rect {
		x = layout.pos_from_u64(0),
		w = layout.pos_from_u64(10),
	}
	to := layout.Rect {
		x = layout.pos_from_u64(max(u64)),
		w = layout.pos_from_u64(10),
	}
	r, st := layout.interpolate_rect(from, to, 1.0 - 1e-9)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect(t, r.x.whole <= i128(max(u64)))
	testing.expect(t, r.x.whole >= i128(max(u64)) - 1000000)

	// Opposite-sign endpoints whose span exceeds POSITION_LIMIT: the sample at
	// t = 0.5 (ease 0.875) is 2^99 - 0.125 * 2^100 = 3 * 2^97 exactly.
	a := layout.Rect {
		x = layout.Position{whole = -(i128(1) << 99)},
		w = layout.pos_from_u64(10),
	}
	b := layout.Rect {
		x = layout.Position{whole = i128(1) << 99},
		w = layout.pos_from_u64(10),
	}
	r, st = layout.interpolate_rect(a, b, 0.5)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, r.x.whole, i128(3) << 97)
	testing.expect_value(t, r.x.frac, 0)
}

@(test)
test_wheel_axis_rejects_invalid_mode_tag :: proc(t: ^testing.T) {
	bad := 99
	_, st := layout.wheel_axis(strip.Mode_Kind(bad), 1, 0, false, false, false)
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	r, st2 := layout.wheel_axis(.Normal, 3, 1, false, false, false)
	testing.expect_value(t, st2, layout.Status.Ok)
	testing.expect(t, r.has)
}

@(test)
test_overview_scroll_saturates_on_overflowing_delta :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600, 600, 600, 600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	// zoom 50: E = 2400, S = 3600, limit 1200.
	start := layout.Position {
		whole = 5,
	}
	p, st := layout.overview_scroll(&v.s, 1200, 50, start, 1.7e308)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, p.whole, 0)
	p, st = layout.overview_scroll(&v.s, 1200, 50, start, -1.7e308)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, p.whole, 1200)
	_, st = layout.overview_scroll(&v.s, 1200, 50, start, math.inf_f64(1))
	testing.expect_value(t, st, layout.Status.Invalid_Input)
}

@(test)
test_exit_keeps_nonzero_fraction_when_not_clamped :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600, 600, 600, 600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	view_dispatch(&v, strip.cmd_toggle_overview(45))
	// E = 2666, D = 733, S = 3600, so hi = 934 and 100.25 is inside the range.
	plan, st := layout.overview_exit(&v.s, 1200, layout.Position{whole = 100, frac = 0.25}, 2)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, plan.start.whole, 833)
	testing.expect_value(t, plan.start.frac, 0.25)
	// At the limit with a fraction the position clamps to the limit exactly.
	plan, st = layout.overview_exit(&v.s, 1200, layout.Position{whole = 934, frac = 0.5}, 2)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, plan.start.whole, 934 + 733)
	testing.expect_value(t, plan.start.frac, 0)
	// p + D never exceeds S - (E - D) < S <= MAX_COORD, so the saturation
	// branch is unreachable from a reducer-sized limit; it stays a guard.
}

@(test)
test_frame_snap_choice :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	fi := layout.Frame_Input {
		viewport = 1200,
		height   = 524,
		camera   = v.camera,
		overscan = 1,
	}
	res := layout.frame(&v.l, &v.s, fi)
	testing.expect_value(t, res.status, layout.Status.Ok)
	testing.expect(t, !res.has_snap)
	fi.has_snap = true
	fi.snap = layout.Position {
		whole = 700,
	}
	res = layout.frame(&v.l, &v.s, fi)
	testing.expect_value(t, res.status, layout.Status.Ok)
	testing.expect(t, res.has_snap)
	testing.expect_value(t, res.snap_index, 2) // target center 1300: columns 1 (900) and 2 (1500)
	fi.snap = layout.Position {
		whole = 600,
	}
	res = layout.frame(&v.l, &v.s, fi)
	testing.expect_value(t, res.snap_index, 1) // tie at 300 and 300: first index wins
	fi.snap = layout.Position {
		whole = 0,
		frac  = math.nan_f64(),
	}
	res = layout.frame(&v.l, &v.s, fi)
	testing.expect_value(t, res.status, layout.Status.Invalid_Input)
}

@(test)
test_layout_forget_prevents_reuse_inheriting_history :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	res := view_frame(&v, 0)
	testing.expect_value(t, res.status, layout.Status.Ok)
	testing.expect_value(t, len(res.changes), 3) // every pane is new
	res = view_frame(&v, 0)
	testing.expect_value(t, len(res.changes), 0)

	removed, st := layout.layout_forget(&v.l, 101)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect(t, removed)
	removed, _ = layout.layout_forget(&v.l, 101)
	testing.expect(t, !removed)
	removed, _ = layout.layout_forget(&v.l, 999)
	testing.expect(t, !removed)
	_, st = layout.layout_forget(nil, 1)
	testing.expect_value(t, st, layout.Status.Invalid_Input)

	// The reused ID is new again: reported once, no transition from old geometry.
	res = view_frame(&v, 0)
	testing.expect_value(t, res.status, layout.Status.Ok)
	testing.expect_value(t, len(res.changes), 1)
	testing.expect_value(t, res.changes[0].id, 101)
	testing.expect_value(t, len(res.transitions), 0)
	res = view_frame(&v, 0)
	testing.expect_value(t, len(res.changes), 0) // order kept: later frames match 100 and 102
}

@(test)
test_writable_overlap_is_rejected_before_any_write :: proc(t: ^testing.T) {
	work := layout_work(t, 4)
	defer delete_work(work)
	out := make([]f64, 4)
	defer delete(out)
	w := []f64{1, 1, 1}

	// out aliases scratch.
	sentinel := [4]f64{7, 7, 7, 7}
	copy(work.norm, sentinel[:])
	testing.expect_value(t, layout.stack_heights(w, 500, work.norm, work), layout.Status.Invalid_Input)
	testing.expect_value(t, work.norm[0], 7)
	// out aliases the weights.
	ws := make([]f64, 4)
	defer delete(ws)
	ws[0], ws[1], ws[2] = 1, 2, 3
	testing.expect_value(t, layout.stack_heights(ws[:3], 500, ws, work), layout.Status.Invalid_Input)
	testing.expect_value(t, ws[2], 3)
	// two scratch slices overlap.
	w2 := work
	w2.tmp = w2.idx
	testing.expect_value(t, layout.stack_heights(w, 500, out, w2), layout.Status.Invalid_Input)
	// partial overlap of a sub-slice.
	testing.expect_value(t, layout.stack_heights(ws[:3], 500, ws[1:], work), layout.Status.Invalid_Input)

	// drag_divider: out aliases weights or work.height; weights alias scratch.
	testing.expect_value(t, layout.drag_divider(ws[:3], 0, 10, 500, ws, work), layout.Status.Invalid_Input)
	testing.expect_value(t, layout.drag_divider(w, 0, 10, 500, work.height, work), layout.Status.Invalid_Input)
	testing.expect_value(t, layout.drag_divider(work.height[:3], 0, 10, 500, out, work), layout.Status.Invalid_Input)
	testing.expect_value(t, ws[0], 1)

	// Disjoint storage still works.
	testing.expect_value(t, layout.drag_divider(w, 0, 10, 500, out, work), layout.Status.Ok)
}

@(test)
test_layout_copy_is_not_freed_twice :: proc(t: ^testing.T) {
	l: layout.Layout
	testing.expect_value(t, layout.layout_init(&l, CAP), layout.Status.Ok)
	c := l // shallow copy shares slices
	layout.layout_destroy(&c) // must free nothing
	testing.expect(t, !layout.layout_live(&c))
	testing.expect(t, layout.layout_live(&l))
	// A copy cannot be used as a live Layout or initialized over.
	testing.expect_value(t, layout.layout_init(&c, CAP), layout.Status.Invalid_Input)
	layout.layout_destroy(&l)
	testing.expect(t, !layout.layout_live(&l))
}

@(test)
test_view_drag_divider_reports_missing_column :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	testing.expect_value(t, view_drag_divider(&v, 9, 0, 10), layout.Status.Invalid_Input)
}
