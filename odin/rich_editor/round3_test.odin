#+build darwin
package rich_editor

// Round 3 regressions (review-r2.md R2-3, R2-5, R2-6 and the readiness gate of R2-4): caret
// bounds when the first wrapped row is scrolled off or clipped away, an empty explicit mark,
// the shared delivery gate and a dropped selector under allocator failure. No window, no GUI.

import "base:intrinsics"
import "core:strings"
import "core:testing"
import ime "../../vendor/gekko/ime"
import metal "../../vendor/gekko/metal"
import rc "../rich_commands"

// Eight-hundred-odd points of wrapped text in a 300 x 100 panel: several rows, scrollable.
long_wrapped_text :: proc(sb: ^strings.Builder) -> string {
	for _ in 0 ..< 100 {
		strings.write_string(sb, "word ")
	}
	return strings.to_string(sb^)
}

// ---------------------------------------------------------------------------
// R2-5: the reported endpoint is the end of the first VISIBLE row

@(test)
scrolled_wrapped_caret_skips_hidden_rows :: proc(tt: ^testing.T) {
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	long := long_wrapped_text(&sb)
	for scale in ([]f64{1, 2}) {
		f: Fixture
		if !fixture_init(tt, &f, long, scale) {return}
		whole := rc.UTF16_Range{0, length_utf16(&f.p)}
		_, first_end, ok0 := bounds_for_range_ex(&f.p, whole)
		testing.expectf(tt, ok0 && first_end > 0 && first_end < whole.to, "scale %v: unscrolled first row ends at %d", scale, first_end)
		r := dispatch(&f.p, Event{kind = .Scroll, x = PANEL_X + 50, y = PANEL_Y + 50, dy = -25, precise = true})
		testing.expect_value(tt, r.err, Error.None)
		testing.expectf(tt, state(&f.p).scroll_y >= 25, "scale %v: scrolled to %v", scale, state(&f.p).scroll_y)
		testing.expect_value(tt, layout(&f.p), Error.None)
		rect, hi, ok := bounds_for_range_ex(&f.p, whole)
		testing.expectf(tt, ok, "scale %v: a visible row remains", scale)
		testing.expectf(tt, hi > first_end && hi < whole.to, "scale %v: scrolled-off row 0 must not set the endpoint (%d <= %d)", scale, hi, first_end)
		testing.expectf(tt, rect.y >= PANEL_Y - 0.01 && rect.y + rect.h <= PANEL_Y + 100 + 0.01, "scale %v: rect %v lies inside the panel", scale, rect)
		fixture_destroy(tt, &f)
	}
}

@(test)
clipped_first_row_falls_through_to_the_next_visible_row :: proc(tt: ^testing.T) {
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	long := long_wrapped_text(&sb)
	for scale in ([]f64{1, 2}) {
		f: Fixture
		if !fixture_init(tt, &f, long, scale) {return}
		whole := rc.UTF16_Range{0, length_utf16(&f.p)}
		_, first_end, ok0 := bounds_for_range_ex(&f.p, whole)
		testing.expect(tt, ok0, "unclipped bounds")
		box := metal.Rect{PANEL_X, PANEL_Y, 300, 100}
		clip := metal.Rect{PANEL_X, PANEL_Y + 25, 300, 75} // hides row 0 entirely
		vp := Viewport{bounds = box, clip = clip, metrics = test_metrics(scale, 400, 300), focused = true}
		cr := configure(&f.p, vp, f.style)
		testing.expect_value(tt, cr.err, Error.None)
		testing.expect_value(tt, layout(&f.p), Error.None)
		rect, hi, ok := bounds_for_range_ex(&f.p, whole)
		testing.expectf(tt, ok, "scale %v: row 1 is visible inside the clip", scale)
		testing.expectf(tt, hi > first_end && hi < whole.to, "scale %v: clipped row 0 must not set the endpoint (%d <= %d)", scale, hi, first_end)
		testing.expectf(tt, rect.y >= PANEL_Y + 25 - 0.01, "scale %v: rect %v is inside the clip", scale, rect)
		fixture_destroy(tt, &f)
	}
}

// ---------------------------------------------------------------------------
// R2-3: an empty explicit mark places the caret and composes nothing

@(test)
empty_explicit_mark_places_caret_without_composing :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 3, 3)
	hist0 := state(&f.p).history
	ev := Event{kind = .Mark, text = "", target = rc.Optional_Range{true, rc.UTF16_Range{1, 1}}}
	r := dispatch(&f.p, ev)
	testing.expect_value(tt, r.err, Error.None)
	testing.expect(tt, !marked_range(&f.p).present, "nothing is composing")
	a, h := endpoints(&f)
	testing.expect(tt, a == 1 && h == 1, "the caret is at the start of the explicit target")
	testing.expect(tt, r.selection_changed, "the caret moved")
	testing.expect_value(tt, panel_text(&f), "abc")
	testing.expect_value(tt, state(&f.p).history, hist0)
	// The same request again moves nothing and reports nothing.
	r = dispatch(&f.p, ev)
	testing.expect_value(tt, r.err, Error.None)
	testing.expect(tt, !r.selection_changed, "an unmoved caret is not a selection change")
}

// ---------------------------------------------------------------------------
// R2-4: the delivery gate runs before any payload is converted or copied

@(test)
delivery_gate_refuses_unready_bridges :: proc(tt: ^testing.T) {
	testing.expect_value(tt, delivery_gate(nil), ime.Error.Not_Ready)
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !new_bridge(tt, &f, &sc, &b) {return}
	defer bridge_destroy(&b)
	testing.expect_value(tt, delivery_gate(&b), ime.Error.None)

	b.in_delivery = true
	testing.expect_value(tt, delivery_gate(&b), ime.Error.Busy)
	b.in_delivery = false

	saved_busy := f.p.busy
	f.p.busy = 1
	testing.expect_value(tt, delivery_gate(&b), ime.Error.Busy)
	f.p.busy = saved_busy

	b.dead = true
	testing.expect_value(tt, delivery_gate(&b), ime.Error.Not_Ready)
	b.dead = false

	f.p.input_dead = true
	testing.expect_value(tt, delivery_gate(&b), ime.Error.Not_Ready)
	f.p.input_dead = false
	testing.expect_value(tt, delivery_gate(&b), ime.Error.None)

	// A refused begin leaves no delivery open and no payload behind.
	cr := configure(&f.p, test_viewport(1, false), f.style)
	testing.expect_value(tt, cr.err, Error.None)
	testing.expect_value(tt, delivery_gate(&b), ime.Error.Not_Ready)
	testing.expect_value(tt, begin_native(&b, .Commit, ime.MISSING, ime.MISSING, "x"), ime.Error.Not_Ready)
	testing.expect(tt, !b.in_delivery, "no delivery is open after a refused begin")
	testing.expect_value(tt, panel_text(&f), "abc")
}

// ---------------------------------------------------------------------------
// R2-6: a selector that cannot be queued is claimed and reported, never silently dropped

@(test)
command_queue_allocation_failure_is_reported :: proc(tt: ^testing.T) {
	fs := Fail_State{backing = context.allocator}
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !new_bridge(tt, &f, &sc, &b, fail_allocator(&fs)) {return}
	defer bridge_destroy(&b)
	sel := rawptr(intrinsics.objc_find_selector("moveLeft:"))
	fs.fail_at = fs.count + 1 // the first growth of the queue fails once
	all_claimed := true
	for _ in 0 ..< 4096 {
		all_claimed = bridge_command(&b, sel) && all_claimed
	}
	fs.fail_at = 0
	testing.expect(tt, all_claimed, "a selector that fails to queue is still claimed")
	testing.expect_value(tt, b.acc.err, Error.Allocation)
}
