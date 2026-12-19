#+test
package emaki_workspace_decision

import "core:testing"

// These coordinates are independently calculated from the reviewed band contract.
@(test)
geometry_boundary_vectors :: proc(t: ^testing.T) {
	cases := [?]struct{h: f64, vim: bool, chrome, status, body: Rect}{
		{0, true, {7, 11, 80, 0}, {7, 11, 80, 0}, {7, 11, 80, 0}},
		{24, true, {7, 11, 80, 24}, {7, 35, 80, 0}, {7, 35, 80, 0}},
		{25, true, {7, 11, 80, 24}, {7, 35, 80, 1}, {7, 35, 80, 0}},
		{49, true, {7, 11, 80, 24}, {7, 35, 80, 25}, {7, 35, 80, 0}},
		{50, true, {7, 11, 80, 24}, {7, 36, 80, 25}, {7, 35, 80, 1}},
		{50, false, {7, 11, 80, 24}, {7, 61, 80, 0}, {7, 35, 80, 26}},
	}
	for c in cases {
		a, b, d := pane_bands(Rect{7, 11, 80, c.h}, c.vim)
		testing.expect_value(t, a, c.chrome)
		testing.expect_value(t, b, c.status)
		testing.expect_value(t, d, c.body)
	}
	testing.expect_value(t, rect_intersect(Rect{10, 20, 50, 40}, Rect{30, 5, 50, 30}), Rect{30, 20, 30, 15})
	testing.expect(t, rect_empty(rect_intersect(Rect{0, 0, 10, 10}, Rect{10, 0, 5, 5})))
	// A corner touch has zero area, while a fractional overlap is retained.
	testing.expect_value(t, rect_intersect(Rect{-2, -3, 2, 3}, Rect{0, 0, 4, 4}), Rect{})
	testing.expect_value(t, rect_intersect(Rect{-1.5, 2.25, 3, 2}, Rect{0, 1, 2, 2}), Rect{0, 2.25, 1.5, 0.75})
	// Intersection is commutative for these offset, partly clipped rectangles.
	testing.expect_value(t, rect_intersect(Rect{0, 1, 2, 2}, Rect{-1.5, 2.25, 3, 2}), Rect{0, 2.25, 1.5, 0.75})
	testing.expect_value(t, rect_intersect(Rect{3, 5, 12, 8}, Rect{5, 7, 2, 3}), Rect{5, 7, 2, 3})
}

@(test)
numeric_contract_edges :: proc(t: ^testing.T) {
	testing.expect(t, metrics_bounds_ok(1, 16384, 0.25, 1, 16384, {0.25, 8}))
	testing.expect(t, !metrics_bounds_ok(1, 1, 1, 0, 1, {1, 1}))
	testing.expect(t, !metrics_bounds_ok(1, 1, 1, 1, 0, {1, 1}))
	testing.expect(t, !metrics_bounds_ok(16385, 1, 1, 1, 1, {1, 1}))
	testing.expect(t, !metrics_bounds_ok(1, 1, 1, -1, 1, {1, 1}))
	testing.expect(t, !metrics_bounds_ok(1, 1, 1, 1, 1, {1, 8.01}))
	testing.expect(t, !metrics_bounds_ok(0.999, 1, 1, 1, 1, {1, 1}))
	testing.expect(t, !metrics_bounds_ok(1, 1, 0.249, 1, 1, {1, 1}))
	testing.expect(t, !metrics_bounds_ok(1, 1, 1, 16385, 1, {1, 1}))
	testing.expect(t, metrics_bounds_ok(16384, 1, 8, 16384, 1, {8, 0.25}))
	testing.expect_value(t, rect_intersect(Rect{-5, -4, 10, 10}, Rect{-2, -1, 10, 2}), Rect{-2, -1, 7, 2})
	z, ok := clamp_zoom(0.1, DRAW_ZOOM_MIN, DRAW_ZOOM_MAX)
	testing.expect(t, ok && z == 0.2)
	z, ok = clamp_zoom(17, DIAGRAM_ZOOM_MIN, DIAGRAM_ZOOM_MAX)
	testing.expect(t, ok && z == 16)
}

// Each independent metrics dimension must enforce its own boundary.
@(test)
numeric_axes_are_checked_independently :: proc(t: ^testing.T) {
	testing.expect(t, !metrics_bounds_ok(1, 16384.5, 1, 1, 1, {1, 1}))
	testing.expect(t, !metrics_bounds_ok(1, 1, 8.01, 1, 1, {1, 1}))
	testing.expect(t, !metrics_bounds_ok(1, 1, 1, 1, 16385, {1, 1}))
	testing.expect(t, !metrics_bounds_ok(1, 1, 1, 1, 1, {0.249, 1}))
	testing.expect(t, !metrics_bounds_ok(1, 1, 1, 1, 1, {1, 0.249}))
	testing.expect(t, metrics_bounds_ok(1, 1, 0.25, 1, 1, {0.25, 0.25}))
	testing.expect(t, metrics_bounds_ok(16384, 16384, 8, 16384, 16384, {8, 8}))
}

// A hand-authored replay with expected effects at every step; it is independent
// of production transition calculations and exercises slot reuse and stale IDs.
@(test)
replay_capture_retirement_counterexample :: proc(t: ^testing.T) {
	storage: [2]Pane
	st := init(storage[:], []u64{1, 2}, 1)
	steps := [?]struct {input: Input, effect: Effects, selected, held: u64}{
		{{.tier, 1, 2}, {mount = 1, gain = 1}, 1, 0},
		{{.down, 1, 0}, {delivered = 1}, 1, 1},
		{{.tier, 1, 0}, {unmount = 1, cancel = 1, blur = 1}, 1, 0},
		{{.move, 1, 0}, {}, 1, 0},
		{{.tier, 1, 1}, {mount = 1, gain = 1}, 1, 0},
		{{.draw, 1, 1}, {pin = 1}, 1, 0},
		{{.draw, 1, 1}, {pin = 2}, 1, 0},
		{{.retire, 1, 1}, {done = 1}, 1, 0},
		{{.draw, 1, 1}, {pin = 3}, 1, 0},
		{{.retire, 1, 1}, {}, 1, 0},
		{{.close, 1, 0}, {unmount = 1, blur = 1}, 0, 0},
		{{.retire, 1, 3}, {done = 1}, 0, 0},
		{{.retire, 1, 2}, {done = 1, release = 1}, 0, 0},
		{{.retire, 1, 2}, {}, 0, 0},
	}
	for step in steps {
		fx := fixture_step(&st, step.input)
		testing.expect_value(t, fx, step.effect)
		testing.expect_value(t, st.selected, step.selected)
		testing.expect_value(t, st.held, step.held)
	}
	testing.expect(t, storage[0].freed && storage[0].issued == 3 && storage[0].retired == 3)
}

// A zero-area rectangle remains empty even when it lies inside another rectangle.
@(test)
intersection_degenerate_inputs :: proc(t: ^testing.T) {
	outer := Rect{-10, -10, 20, 20}
	cases := [?]Rect{{0, 0, 0, 4}, {0, 0, 4, 0}, {0, 0, -1, 4}}
	for inner in cases {
		testing.expect_value(t, rect_intersect(outer, inner), Rect{})
		testing.expect_value(t, rect_intersect(inner, outer), Rect{})
	}
}

// A missing title falls back to the first nonzero row, even after reordering.
@(test)
lookup_reordered_missing_counterexample :: proc(t: ^testing.T) {
 rows := [?]Row{{0, "ignored"}, {22, "same"}, {11, "same"}}
 testing.expect_value(t, lookup("same", rows[:]), u64(22))
 testing.expect_value(t, choose("absent", rows[:]), u64(22))
 rows[1], rows[2] = rows[2], rows[1]
 testing.expect_value(t, lookup("same", rows[:]), u64(11))
 testing.expect_value(t, choose("absent", rows[:]), u64(11))
}

// Negative coordinates and unequal edges give a manually calculated overlap.
@(test)
intersection_negative_offset_counterexample :: proc(t: ^testing.T) {
 a := Rect{-20, -8, 17, 12}
 b := Rect{-9, -11, 15, 9}
 expected := Rect{-9, -8, 6, 6}
 testing.expect_value(t, rect_intersect(a, b), expected)
 testing.expect_value(t, rect_intersect(b, a), expected)
}

// Overlap crossing both axes has independently calculated fractional bounds.
@(test)
intersection_fractional_negative_crossing :: proc(t: ^testing.T) {
 a := Rect{-3.5, -2.25, 5, 4}
 b := Rect{-1.25, -4, 3, 3}
 expected := Rect{-1.25, -2.25, 2.75, 1.25}
 testing.expect_value(t, rect_intersect(a, b), expected)
 testing.expect_value(t, rect_intersect(b, a), expected)
}

// A completion from a different pane or incarnation cannot pay this debt.
@(test)
replay_unknown_completion_preserves_ownership :: proc(t: ^testing.T) {
	storage: [2]Pane
	s := init(storage[:], []u64{7,9}, 7)
	storage[0].bridge_gone = true
	_ = apply(&s,.tier,7,2,0,0)
	testing.expect_value(t, apply(&s,.draw,7,1,4,0).pin, u64(1))
	_ = apply(&s,.close,7,0,0,0)
	_ = apply(&s,.permit,7,0,0,0)
	for id in ([2]u64{9,99}) {
		testing.expect_value(t,apply(&s,.retire,id,1,4,2),Outcome{})
	}
	testing.expect_value(t,apply(&s,.retire,7,1,3,2),Outcome{})
	testing.expect_value(t,apply(&s,.retire,7,1,4,0),Outcome{})
	testing.expect(t,!storage[0].freed && storage[0].retired == 0 && storage[0].x == 1)
	f := apply(&s,.retire,7,1,4,2)
	testing.expect(t,f.acknowledge && f.done == 1 && f.release == 7)
	testing.expect(t,storage[0].freed && storage[0].retired == 1)
}

@(test)
intersection_containment_counterexample :: proc(t: ^testing.T) {
	outer := Rect{-12, -9, 30, 24}
	inner := Rect{-7, -4, 2, 3}
	testing.expect_value(t, rect_intersect(outer, inner), inner)
	testing.expect_value(t, rect_intersect(inner, outer), inner)
}

// Separating by a fractional gap	on either axis must never create overlap.
@(test)
intersection_fractional_gap_counterexample :: proc(t: ^testing.T) {
	a := Rect{-4, -3, 2, 5}
	b := Rect{-1.75, -2, 3, 2}
	c := Rect{-3, 2.25, 1, 1}
	for other in ([2]Rect{b, c}) {
		testing.expect_value(t, rect_intersect(a, other), Rect{})
		testing.expect_value(t, rect_intersect(other, a), Rect{})
	}
}

// Adjacent rectangles have no area even at negative fractional coordinates.
@(test)
intersection_negative_shared_edge :: proc(t: ^testing.T) {
	a := Rect{-5.5, -3.25, 2.5, 4}
	b := Rect{-3, -2, 7, 1}
	testing.expect_value(t, rect_intersect(a, b), Rect{})
	testing.expect_value(t, rect_intersect(b, a), Rect{})
}

// Fractional heights on either side of the combined chrome and status threshold.
@(test)
pane_bands_fractional_threshold :: proc(t: ^testing.T) {
	chrome, status, body := pane_bands(Rect{2, 3, 40, 48.5}, true)
	testing.expect_value(t, chrome, Rect{2, 3, 40, 24})
	testing.expect_value(t, status, Rect{2, 27, 40, 24.5})
	testing.expect_value(t, body, Rect{2, 27, 40, 0})
	chrome, status, body = pane_bands(Rect{2, 3, 40, 49.5}, true)
	testing.expect_value(t, chrome, Rect{2, 3, 40, 24})
	testing.expect_value(t, status, Rect{2, 27.5, 40, 25})
	testing.expect_value(t, body, Rect{2, 27, 40, 0.5})
}

// A rectangle that spans another only along x must remain disjoint along y.
@(test)
intersection_spanning_axis_counterexample :: proc(t: ^testing.T) {
	a := Rect{-10, 3, 20, 2}
	b := Rect{-1, -4, 2, 6}
	testing.expect_value(t, rect_intersect(a, b), Rect{})
	testing.expect_value(t, rect_intersect(b, a), Rect{})
}
