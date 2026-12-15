#+test
package page_catalog

import "base:runtime"
import "core:math"
import "core:testing"
import "../page"

bound :: proc(t: ^testing.T, g: ^Gesture, mode: Mode, storage: []page.Norm_Pt) {
	testing.expect(t, gesture_init(g, mode, pair_doc(), storage))
}

down :: proc(g: ^Gesture, l: Layout, p: Point) -> Outcome {
	return on_down(g, l, PAIR_ASPECTS[:], p)
}

// ---- Owner checks ----------------------------------------------------------

expect_uninitialized :: proc(t: ^testing.T, g: ^Gesture, loc := #caller_location) {
	l, _ := layout(pair_doc(), Viewport{300, 400, 0}, 120, 8, 1)
	expect_outcome(t, set_document(g, pair_doc()), .Invalid, 0, .Uninitialized, loc)
	expect_outcome(t, set_mode(g, .Select), .Invalid, 0, .Uninitialized, loc)
	expect_outcome(t, on_escape(g), .Invalid, 0, .Uninitialized, loc)
	expect_outcome(t, on_down(g, l, PAIR_ASPECTS[:], Point{60, 80}), .Invalid, 0, .Uninitialized, loc)
	expect_outcome(t, on_down_aspect(g, l, Point{60, 80}, 0.75), .Invalid, 0, .Uninitialized, loc)
	expect_outcome(t, on_move(g, 1, Point{1, 1}), .Invalid, 0, .Uninitialized, loc)
	expect_outcome(t, on_up(g, 1, Point{1, 1}, 1), .Invalid, 0, .Uninitialized, loc)
	expect_outcome(t, on_key_enter(g, pair_doc(), 0), .Invalid, 0, .Uninitialized, loc)
	_, ok := gesture_state(g)
	testing.expect(t, !ok, "state of an unbound owner", loc = loc)
}

@(test)
test_nil_zero_and_copied_owner :: proc(t: ^testing.T) {
	expect_uninitialized(t, nil)
	zero: Gesture
	expect_uninitialized(t, &zero)
	testing.expect(t, zero.self == nil && zero.length == 0, "no entry touches a zero owner")
	storage: [4]page.Norm_Pt
	a: Gesture
	bound(t, &a, .Select, storage[:])
	expect_outcome(t, down(&a, pair_layout(t), Point{60, 80}), .None, 1, .None)
	b := a // a copy of a live owner
	expect_uninitialized(t, &b)
	testing.expect(t, !gesture_init(&b, .Browse, pair_doc(), nil), "copied owner cannot be re-initialized")
	testing.expect(t, !gesture_init(nil, .Browse, pair_doc(), nil))
	// The original is untouched by the failed entries on the copy.
	st, ok := gesture_state(&a)
	testing.expect(t, ok && st.active)
	testing.expect_value(t, len(st.points), 1)
}

@(test)
test_init_rules :: proc(t: ^testing.T) {
	storage: [3]page.Norm_Pt
	g: Gesture
	testing.expect(t, !gesture_init(&g, Mode(9), pair_doc(), storage[:]), "invalid mode")
	testing.expect(t, !gesture_init(&g, .Browse, Document{1, 2, {2, 1}}, storage[:]), "malformed document")
	testing.expect(t, g.self == nil, "failed init leaves a zero owner")
	testing.expect(t, gesture_init(&g, .Select, pair_doc(), storage[:]))
	expect_outcome(t, down(&g, pair_layout(t), Point{60, 80}), .None, 1, .None)
	storage[0] = page.Norm_Pt{1, 2}
	before := storage
	// A failed re-init during a capture changes nothing.
	testing.expect(t, !gesture_init(&g, Mode(9), pair_doc(), nil))
	testing.expect(t, !gesture_init(&g, .Select, Document{1, 1, {1, 0}}, nil))
	st, _ := gesture_state(&g)
	testing.expect(t, st.active)
	testing.expect_value(t, st.last_serial, u64(1))
	testing.expect_value(t, st.capacity, 3)
	testing.expect_value(t, storage, before)
	// Reinit resets capture, length and serial counter; setters preserve the counter.
	testing.expect(t, gesture_init(&g, .Browse, pair_doc(), storage[:2]))
	st, _ = gesture_state(&g)
	testing.expect(t, !st.active)
	testing.expect_value(t, st.last_serial, u64(0))
	testing.expect_value(t, st.capacity, 2)
	testing.expect_value(t, storage[0], page.Norm_Pt{1, 2}) // no sample written by init
	expect_outcome(t, down(&g, pair_layout(t), Point{60, 80}), .None, 1, .None)
	expect_outcome(t, set_document(&g, pair_doc()), .Cancelled, 1, .Document_Changed)
	st, _ = gesture_state(&g)
	testing.expect_value(t, st.last_serial, u64(1))
	// Zero capacity is a valid binding.
	testing.expect(t, gesture_init(&g, .Browse, pair_doc(), nil))
}

// ---- Setters ----------------------------------------------------------------

@(test)
test_setters :: proc(t: ^testing.T) {
	storage: [4]page.Norm_Pt
	g: Gesture
	bound(t, &g, .Browse, storage[:])
	l := pair_layout(t)
	expect_outcome(t, set_document(&g, Document{1, 2, {2, 1}}), .Invalid, 0, .Bad_Document)
	expect_outcome(t, set_mode(&g, Mode(7)), .Invalid, 0, .Bad_Mode)
	// Invalid setters leave an active capture alone.
	expect_outcome(t, down(&g, l, Point{60, 80}), .None, 1, .None)
	expect_outcome(t, set_document(&g, Document{1, 2, {2, 1}}), .Invalid, 0, .Bad_Document)
	expect_outcome(t, set_mode(&g, Mode(7)), .Invalid, 0, .Bad_Mode)
	st, _ := gesture_state(&g)
	testing.expect(t, st.active)
	// Accepted setters disarm even for equal values.
	expect_outcome(t, set_mode(&g, .Browse), .Cancelled, 1, .Mode_Changed)
	expect_outcome(t, on_up(&g, 1, Point{60, 80}, 1), .None, 0, .None)
	expect_outcome(t, set_mode(&g, .Browse), .None, 0, .None)
	expect_outcome(t, down(&g, l, Point{60, 80}), .None, 2, .None)
	expect_outcome(t, set_document(&g, pair_doc()), .Cancelled, 2, .Document_Changed)
	// Same-sized replacement with a new revision: old layout is now a mismatch.
	repl := document(2, 2, {0, 2})
	expect_outcome(t, set_document(&g, repl), .None, 0, .None)
	expect_outcome(t, down(&g, l, Point{60, 80}), .Invalid, 0, .Document_Mismatch)
	expect_outcome(t, on_key_enter(&g, pair_doc(), 0), .None, 0, .None)
	expect_outcome(t, on_key_enter(&g, repl, 0), .Activate, 0, .None)
}

// ---- Down precedence --------------------------------------------------------

@(test)
test_down_precedence :: proc(t: ^testing.T) {
	storage: [4]page.Norm_Pt
	g: Gesture
	bound(t, &g, .Select, storage[:])
	l := pair_layout(t)
	forged := l
	forged.metrics.cols = 5
	other := must_layout(t, document(9, 2, {0, 2}), 300, 400, 0, 120, 8)
	// A prior capture is always retired first, with no event of its own.
	expect_outcome(t, down(&g, l, Point{60, 80}), .None, 1, .None)
	// Bad layout beats wrong length beats NaN.
	expect_outcome(t, on_down(&g, forged, []f64{0.75}, Point{NAN, 0}), .Invalid, 0, .Bad_Layout)
	st, _ := gesture_state(&g)
	testing.expect(t, !st.active, "replacement retired the earlier capture")
	// Mismatched document beats NaN.
	expect_outcome(t, on_down(&g, other, PAIR_ASPECTS[:], Point{NAN, 0}), .Invalid, 0, .Document_Mismatch)
	// Wrong length beats NaN.
	expect_outcome(t, on_down(&g, l, []f64{0.75}, Point{NAN, 0}), .Invalid, 0, .Bad_Aspect_Count)
	expect_outcome(t, on_down(&g, l, PAIR_ASPECTS[:], Point{NAN, 0}), .Invalid, 0, .Bad_Point)
	expect_outcome(t, on_down(&g, l, PAIR_ASPECTS[:], Point{0, INF}), .Invalid, 0, .Bad_Point)
	// The lazy form has no length check.
	expect_outcome(t, on_down_aspect(&g, forged, Point{1, 1}, 0.75), .Invalid, 0, .Bad_Layout)
	expect_outcome(t, on_down_aspect(&g, other, Point{1, 1}, 0.75), .Invalid, 0, .Document_Mismatch)
	expect_outcome(t, on_down_aspect(&g, l, Point{NAN, 1}, 0.75), .Invalid, 0, .Bad_Point)
	// Misses are ordinary: outside, gutter, unusable aspect, hole.
	expect_outcome(t, down(&g, l, Point{124, 80}), .None, 0, .None)
	expect_outcome(t, on_down_aspect(&g, l, Point{60, 80}, NAN), .None, 0, .None)
	expect_outcome(t, on_down_aspect(&g, l, Point{999, 999}, 0), .None, 0, .None)
	st, _ = gesture_state(&g)
	testing.expect(t, !st.active)
	testing.expect(t, st.last_serial == 1, "misses never issue serials")
}

// ---- Browse -----------------------------------------------------------------

@(test)
test_browse_release_rules :: proc(t: ^testing.T) {
	storage: [2]page.Norm_Pt
	g: Gesture
	bound(t, &g, .Browse, storage[:])
	l := pair_layout(t)
	// Motion does nothing and retains the captured rectangle: leaving and returning.
	expect_outcome(t, down(&g, l, Point{60, 80}), .None, 1, .None)
	expect_outcome(t, on_move(&g, 1, Point{500, 500}), .None, 0, .None)
	expect_outcome(t, on_move(&g, 1, Point{10, 10}), .None, 0, .None)
	o := on_up(&g, 1, Point{120, 160}, 1) // closed far edge activates
	expect_outcome(t, o, .Activate, 1, .None)
	testing.expect_value(t, o.page, u32(0))
	expect_outcome(t, on_up(&g, 1, Point{60, 80}, 1), .None, 0, .None) // repeated up
	// Release outside the saved rectangle: no activation, no new cell lookup.
	expect_outcome(t, down(&g, l, Point{60, 80}), .None, 2, .None)
	expect_outcome(t, on_up(&g, 2, Point{130, 80}, 1), .None, 0, .None) // over page 1
	// A changed frame cancels, even over the rectangle.
	expect_outcome(t, down(&g, l, Point{60, 80}), .None, 3, .None)
	expect_outcome(t, on_up(&g, 3, Point{60, 80}, 2), .Cancelled, 3, .Stale_Frame)
	// Stale serial during a new capture is ignored and unchanged.
	expect_outcome(t, down(&g, l, Point{60, 80}), .None, 4, .None)
	expect_outcome(t, on_up(&g, 3, Point{60, 80}, 1), .None, 0, .None)
	expect_outcome(t, on_move(&g, 3, Point{NAN, 1}), .None, 0, .None) // stale beats NaN
	st, _ := gesture_state(&g)
	testing.expect(t, st.active)
	testing.expect_value(t, st.capture.serial, u64(4))
	// A matching NaN release ends the capture with Invalid and the retired serial.
	expect_outcome(t, on_up(&g, 4, Point{NAN, 1}, 1), .Invalid, 4, .Bad_Point)
	st, _ = gesture_state(&g)
	testing.expect(t, !st.active)
	// Enter during a capture retires it so a later up cannot activate again.
	expect_outcome(t, down(&g, l, Point{60, 80}), .None, 5, .None)
	o = on_key_enter(&g, pair_doc(), 1)
	expect_outcome(t, o, .Activate, 0, .None)
	testing.expect_value(t, o.page, u32(1))
	expect_outcome(t, on_up(&g, 5, Point{60, 80}, 1), .None, 0, .None)
	// Enter with an out-of-range focus or a malformed document is ignored.
	expect_outcome(t, on_key_enter(&g, pair_doc(), 2), .None, 0, .None)
	expect_outcome(t, on_key_enter(&g, Document{1, 2, {2, 1}}, 0), .None, 0, .None)
	expect_outcome(t, on_key_enter(&g, document(1, 2, {0, 1}), 0), .None, 0, .None) // stale range
	// Escape when idle is None; when active it cancels once.
	expect_outcome(t, on_escape(&g), .None, 0, .None)
	expect_outcome(t, down(&g, l, Point{60, 80}), .None, 6, .None)
	expect_outcome(t, on_escape(&g), .Cancelled, 6, .Escape)
	expect_outcome(t, on_escape(&g), .None, 0, .None)
	// Browse binds no sample slots.
	testing.expect_value(t, storage, [2]page.Norm_Pt{})
	// Enter while the focus is mid-press does not need capacity.
	g2: Gesture
	testing.expect(t, gesture_init(&g2, .Browse, pair_doc(), nil))
	expect_outcome(t, down(&g2, l, Point{60, 80}), .None, 1, .None)
}

// ---- Select and storage -----------------------------------------------------

@(test)
test_select_clamp_and_cross_page :: proc(t: ^testing.T) {
	storage: [8]page.Norm_Pt
	g: Gesture
	bound(t, &g, .Select, storage[:])
	l := pair_layout(t)
	expect_outcome(t, down(&g, l, Point{60, 80}), .None, 1, .None)
	// Left of and above the saved rectangle clamp to zero, far to the right clamps.
	expect_outcome(t, on_move(&g, 1, Point{-1e300, -1e300}), .None, 0, .None)
	expect_outcome(t, on_move(&g, 1, Point{1e300, 1e300}), .None, 0, .None)
	expect_outcome(t, on_move(&g, 1, Point{180, 40}), .None, 0, .None) // other page, clamped
	// Relayout (new frame, scrolled) does not affect the saved rectangle.
	scrolled := must_layout(t, pair_doc(), 300, 400, 90, 120, 8, 2)
	_ = scrolled
	st, _ := gesture_state(&g)
	expect_points(t, st.points, []page.Norm_Pt{{5000, 5000}, {0, 0}, {10000, 10000}, {10000, 2500}})
	o := on_up(&g, 1, Point{0, 160}, 99) // frame differs: Select does not check frames
	expect_outcome(t, o, .Lasso_Done, 1, .None)
	testing.expect_value(t, o.page, u32(0))
	expect_points(t, o.points, []page.Norm_Pt{{5000, 5000}, {0, 0}, {10000, 10000}, {10000, 2500}, {0, 10000}})
	st, _ = gesture_state(&g)
	testing.expect(t, !st.active)
	testing.expect_value(t, len(st.points), 0)
	// Repeated up and escape are inert.
	expect_outcome(t, on_up(&g, 1, Point{0, 0}, 1), .None, 0, .None)
	expect_outcome(t, on_escape(&g), .None, 0, .None)
	// Invalid point mid-capture (the buffer is not full here; the full-buffer
	// precedence is covered by test_bad_point_precedes_storage_full), no write.
	expect_outcome(t, down(&g, l, Point{60, 80}), .None, 2, .None)
	expect_outcome(t, on_move(&g, 2, Point{NAN, 1}), .Invalid, 2, .Bad_Point)
	expect_outcome(t, on_move(&g, 2, Point{10, 10}), .None, 0, .None)
	// Down while a capture is open replaces it; the old serial is stale.
	expect_outcome(t, down(&g, l, Point{60, 80}), .None, 3, .None)
	expect_outcome(t, down(&g, l, Point{130, 80}), .None, 4, .None)
	expect_outcome(t, on_move(&g, 3, Point{1, 1}), .None, 0, .None)
	st, _ = gesture_state(&g)
	testing.expect_value(t, len(st.points), 1)
	testing.expect_value(t, st.capture.page, u32(1))
	// Hit replacement by a miss leaves the owner idle.
	expect_outcome(t, down(&g, l, Point{124, 80}), .None, 0, .None)
	st, _ = gesture_state(&g)
	testing.expect(t, !st.active)
	// Enter in Select is ignored and does not disturb an open capture.
	expect_outcome(t, down(&g, l, Point{60, 80}), .None, 5, .None)
	expect_outcome(t, on_key_enter(&g, pair_doc(), 0), .None, 0, .None)
	st, _ = gesture_state(&g)
	testing.expect(t, st.active)
}

@(test)
test_storage_exhaustion :: proc(t: ^testing.T) {
	l := pair_layout(t)
	GUARD :: page.Norm_Pt{0xAAAA, 0x5555}
	// Capacity 0: down overflows and issues no serial.
	{
		g: Gesture
		testing.expect(t, gesture_init(&g, .Select, pair_doc(), nil))
		expect_outcome(t, down(&g, l, Point{60, 80}), .Overflow, 0, .Storage_Full)
		st, _ := gesture_state(&g)
		testing.expect_value(t, st.last_serial, u64(0))
		testing.expect(t, !st.active)
	}
	// Capacity 1: down fits, the first move overflows, the later release is inert.
	{
		buf: [3]page.Norm_Pt = {GUARD, GUARD, GUARD}
		g: Gesture
		testing.expect(t, gesture_init(&g, .Select, pair_doc(), buf[:1]))
		expect_outcome(t, down(&g, l, Point{60, 80}), .None, 1, .None)
		expect_outcome(t, on_move(&g, 1, Point{70, 80}), .Overflow, 1, .Storage_Full)
		expect_outcome(t, on_up(&g, 1, Point{70, 80}, 1), .None, 0, .None)
		testing.expect_value(t, buf[1], GUARD)
		testing.expect_value(t, buf[2], GUARD)
	}
	// Capacity 2: down + move fit, release overflows with no completion.
	{
		buf: [3]page.Norm_Pt = {GUARD, GUARD, GUARD}
		g: Gesture
		testing.expect(t, gesture_init(&g, .Select, pair_doc(), buf[:2]))
		expect_outcome(t, down(&g, l, Point{60, 80}), .None, 1, .None)
		expect_outcome(t, on_move(&g, 1, Point{70, 80}), .None, 0, .None)
		o := on_up(&g, 1, Point{80, 80}, 1)
		expect_outcome(t, o, .Overflow, 1, .Storage_Full)
		testing.expect(t, o.points == nil, "nothing is published after overflow")
		testing.expect_value(t, buf[2], GUARD)
		st, _ := gesture_state(&g)
		testing.expect(t, !st.active)
		testing.expect_value(t, len(st.points), 0)
		// Recovery: the next press works with a fresh serial.
		expect_outcome(t, down(&g, l, Point{60, 80}), .None, 2, .None)
	}
	// Exact fill succeeds: capacity 3 = down + move + release.
	{
		buf: [4]page.Norm_Pt = {GUARD, GUARD, GUARD, GUARD}
		g: Gesture
		testing.expect(t, gesture_init(&g, .Select, pair_doc(), buf[:3]))
		expect_outcome(t, down(&g, l, Point{60, 80}), .None, 1, .None)
		expect_outcome(t, on_move(&g, 1, Point{70, 80}), .None, 0, .None)
		o := on_up(&g, 1, Point{120, 160}, 1)
		expect_outcome(t, o, .Lasso_Done, 1, .None)
		expect_points(t, o.points, []page.Norm_Pt{{5000, 5000}, {5833, 5000}, {10000, 10000}})
		testing.expect_value(t, buf[3], GUARD)
	}
	// Serial exhaustion beats storage and leaves down disarmed.
	{
		g: Gesture
		testing.expect(t, gesture_init(&g, .Select, pair_doc(), nil))
		g.last_serial = max(u64)
		expect_outcome(t, down(&g, l, Point{60, 80}), .Overflow, 0, .Serial_Exhausted)
		st, _ := gesture_state(&g)
		testing.expect(t, !st.active)
		testing.expect_value(t, st.last_serial, max(u64))
		bg: Gesture
		testing.expect(t, gesture_init(&bg, .Browse, pair_doc(), nil))
		bg.last_serial = max(u64)
		expect_outcome(t, on_down_aspect(&bg, l, Point{60, 80}, 0.75), .Overflow, 0, .Serial_Exhausted)
		bg.last_serial = max(u64) - 1
		expect_outcome(t, on_down_aspect(&bg, l, Point{60, 80}, 0.75), .None, max(u64), .None)
	}
}

// ---- Allocation discipline --------------------------------------------------

@(test)
test_hot_path_never_allocates :: proc(t: ^testing.T) {
	counter: Counting
	counting := runtime.Allocator{counting_proc, &counter}
	storage: [16]page.Norm_Pt
	g: Gesture
	bound(t, &g, .Select, storage[:])
	l := pair_layout(t)
	// Warm, then repeat many times under a counting allocator.
	for _ in 0 ..< 2 {
		context.allocator = counting
		context.temp_allocator = counting
		for _ in 0 ..< 200 {
			down(&g, l, Point{60, 80})
			on_move(&g, g.last_serial, Point{70, 90})
			on_up(&g, g.last_serial, Point{80, 100}, 1)
			on_down_aspect(&g, l, Point{130, 20}, 0.75)
			on_escape(&g)
			hit_candidate(l, Point{60, 80})
			page_hit(l, 0, 0.75, Point{60, 80})
			page_rect(l, 1, 0.75)
			catalog_hit(l, PAIR_ASPECTS[:], Point{60, 80})
			visible_rows(l)
			visible_pages(l)
			to_norm(Point{0.3, 0.7})
			wheel_consumes(-10, 100, 5)
			set_mode(&g, .Select)
			set_document(&g, pair_doc())
			on_key_enter(&g, pair_doc(), 1)
			gesture_state(&g)
		}
	}
	testing.expect_value(t, counter.calls, 0)
}

// A nonfinite point on a FULL buffer is Bad_Point, never Storage_Full: the
// point is inspected before capacity (design.md precedence). The capture is
// retired with its serial and no storage byte beyond the earlier samples moves.
@(test)
test_bad_point_precedes_storage_full :: proc(t: ^testing.T) {
	l := pair_layout(t)
	GUARD :: page.Norm_Pt{0xAAAA, 0x5555}
	bad_points := [?]Point{{NAN, 1}, {1, NAN}, {INF, 1}, {1, NEG_INF}}
	// on_move: capacity 1, down already filled it (length == capacity).
	for bad in bad_points {
		buf: [3]page.Norm_Pt = {GUARD, GUARD, GUARD}
		g: Gesture
		testing.expect(t, gesture_init(&g, .Select, pair_doc(), buf[:1]))
		expect_outcome(t, down(&g, l, Point{60, 80}), .None, 1, .None)
		first := buf[0]
		testing.expect(t, first != GUARD, "the down sample was written")
		o := on_move(&g, 1, bad)
		expect_outcome(t, o, .Invalid, 1, .Bad_Point)
		testing.expect(t, o.points == nil)
		testing.expect_value(t, buf[0], first)
		testing.expect_value(t, buf[1], GUARD)
		testing.expect_value(t, buf[2], GUARD)
		st, _ := gesture_state(&g)
		testing.expect(t, !st.active)
		testing.expect_value(t, len(st.points), 0)
		expect_outcome(t, on_up(&g, 1, Point{10, 10}, 1), .None, 0, .None)
	}
	// Control: the same full buffer with a FINITE point is Storage_Full.
	{
		buf: [2]page.Norm_Pt = {GUARD, GUARD}
		g: Gesture
		testing.expect(t, gesture_init(&g, .Select, pair_doc(), buf[:1]))
		expect_outcome(t, down(&g, l, Point{60, 80}), .None, 1, .None)
		expect_outcome(t, on_move(&g, 1, Point{70, 80}), .Overflow, 1, .Storage_Full)
		testing.expect_value(t, buf[1], GUARD)
	}
	// on_up: capacity 2, down + one move fill it; a nonfinite release is Bad_Point.
	for bad in bad_points {
		buf: [3]page.Norm_Pt = {GUARD, GUARD, GUARD}
		g: Gesture
		testing.expect(t, gesture_init(&g, .Select, pair_doc(), buf[:2]))
		expect_outcome(t, down(&g, l, Point{60, 80}), .None, 1, .None)
		expect_outcome(t, on_move(&g, 1, Point{70, 80}), .None, 0, .None)
		st, _ := gesture_state(&g)
		testing.expect_value(t, len(st.points), 2)
		testing.expect_value(t, st.capacity, 2)
		o := on_up(&g, 1, bad, 1)
		expect_outcome(t, o, .Invalid, 1, .Bad_Point)
		testing.expect(t, o.points == nil, "nothing is published")
		testing.expect_value(t, buf[2], GUARD)
		st, _ = gesture_state(&g)
		testing.expect(t, !st.active)
		testing.expect_value(t, len(st.points), 0)
		// The retired serial is stale; a new press issues the next serial.
		expect_outcome(t, on_up(&g, 1, Point{70, 80}, 1), .None, 0, .None)
		expect_outcome(t, down(&g, l, Point{60, 80}), .None, 2, .None)
	}
	// Control: a finite release on the same full buffer is Storage_Full.
	{
		buf: [3]page.Norm_Pt = {GUARD, GUARD, GUARD}
		g: Gesture
		testing.expect(t, gesture_init(&g, .Select, pair_doc(), buf[:2]))
		expect_outcome(t, down(&g, l, Point{60, 80}), .None, 1, .None)
		expect_outcome(t, on_move(&g, 1, Point{70, 80}), .None, 0, .None)
		o := on_up(&g, 1, Point{80, 80}, 1)
		expect_outcome(t, o, .Overflow, 1, .Storage_Full)
		testing.expect(t, o.points == nil)
		testing.expect_value(t, buf[2], GUARD)
	}
}

// Enter on an empty document has no page to activate, in both the empty
// range and a range whose start is nonzero, and leaves an open press alone.
@(test)
test_enter_on_empty_document :: proc(t: ^testing.T) {
	for d in ([?]Document{document(1, 0, {0, 0}), document(1, 10, {4, 4}), document(2, 10, {4, 9})}) {
		buf: [2]page.Norm_Pt
		g: Gesture
		testing.expect(t, gesture_init(&g, .Browse, d, buf[:]))
		for id in ([?]u32{0, 3, 4, 9, 10, max(u32)}) {
			o := on_key_enter(&g, d, id)
			if document_len(d) == 0 || id < d.pages.start || id >= d.pages.end {
				expect_outcome(t, o, .None, 0, .None)
			} else {
				expect_outcome(t, o, .Activate, 0, .None)
				testing.expect_value(t, o.page, id)
			}
		}
		st, _ := gesture_state(&g)
		testing.expect(t, !st.active)
		testing.expect_value(t, st.last_serial, u64(0))
	}
	// An empty document gives no hit, so a press stays idle (not an error).
	d := document(1, 10, {4, 4})
	buf: [2]page.Norm_Pt
	g: Gesture
	testing.expect(t, gesture_init(&g, .Browse, d, buf[:]))
	l := must_layout(t, d, 300, 400, 0, 120, 8)
	expect_outcome(t, on_down(&g, l, nil, Point{10, 10}), .None, 0, .None)
	st, _ := gesture_state(&g)
	testing.expect(t, !st.active)
}

// Device input and paint use one scale: logical = device / scale for layout,
// hits and gestures; paint edges are scaled once. 1.25 and 1.5 are exact binary
// scales for these sizes; logical coordinates are fractional.
@(test)
test_fractional_device_scale :: proc(t: ^testing.T) {
	for scale in ([?]f64{1.25, 1.5}) {
		// 300 x 400 logical viewport from device pixels.
		l := must_layout(t, pair_doc(), 300, 400, 0, 120, 8)
		r0, ok0 := page_rect(l, 0, 0.75)
		r1, ok1 := page_rect(l, 1, 0.75)
		testing.expect(t, ok0 && ok1)
		// Paint edges land on exact device pixels.
		testing.expect_value(t, r0.right * scale, 120 * scale)
		testing.expect_value(t, r1.left * scale, 128 * scale)
		testing.expect_value(t, (r1.left * scale) / scale, r1.left)
		// A fractional logical point inside page 0.
		dev := Point{100.75, 130.25}
		p := Point{dev.x / scale, dev.y / scale}
		testing.expect(t, p.x != math.floor(p.x) && p.y != math.floor(p.y), "fractional logical point")
		h, hok := page_hit(l, 0, 0.75, p)
		testing.expect(t, hok)
		testing.expect_value(t, h.page, u32(0))
		testing.expect_value(t, h.local, Point{p.x / 120, p.y / 160})
		// The same point through the gesture: Select normalizes exactly once.
		buf: [4]page.Norm_Pt
		g: Gesture
		testing.expect(t, gesture_init(&g, .Select, pair_doc(), buf[:]))
		expect_outcome(t, down(&g, l, p), .None, 1, .None)
		nx, _ := to_norm(h.local)
		testing.expect_value(t, buf[0], nx)
		// The device seam of the gutter: 127.9 logical is gutter, 128 is page 1.
		gut := Point{127.9, 50}
		id, ok := hit_candidate(l, gut)
		testing.expect(t, ok)
		testing.expect_value(t, id, u32(0))
		_, ok = page_hit(l, 0, 0.75, gut)
		testing.expect(t, !ok, "the gutter hits nothing")
		seam := Point{(128 * scale) / scale, 50}
		id, ok = hit_candidate(l, seam)
		testing.expect(t, ok)
		testing.expect_value(t, id, u32(1))
		// Browse release on the closed right edge (device 120 * scale) activates.
		bg: Gesture
		testing.expect(t, gesture_init(&bg, .Browse, pair_doc(), nil))
		expect_outcome(t, down(&bg, l, p), .None, 1, .None)
		o := on_up(&bg, 1, Point{(120 * scale) / scale, p.y}, 1)
		expect_outcome(t, o, .Activate, 1, .None)
		testing.expect_value(t, o.page, u32(0))
		expect_outcome(t, down(&bg, l, p), .None, 2, .None)
		expect_outcome(t, on_up(&bg, 2, Point{next_up(120), p.y}, 1), .None, 0, .None)
	}
}
