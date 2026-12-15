#+test
package emaki_strip

import "core:testing"

// Boundary and integration tests with hand-computed expectations. They use
// only the public procedures plus the shared test helpers.

@(test)
test_boundary_ids_and_absolute_focus :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)

	ins(t, &s, max(u64), 100, 1000)
	ins(t, &s, 0, 100, 1000)
	check_invariants(t, &s)

	// ID zero and the maximum ID are ordinary IDs: both are rejected as
	// duplicates, with no events and no state change.
	for id in ([2]u64{0, max(u64)}) {
		r := apply(&s, cmd_insert_column_after(id, fixed_width(100)), 1000)
		testing.expect_value(t, r.status, Status.Duplicate_Pane)
		testing.expect_value(t, r.count, 0)
	}
	loc, ok := find_pane(&s, max(u64))
	testing.expect(t, ok)
	testing.expect_value(t, loc, Pane_Location{column = 0, index = 0})
	_, ok = find_pane(&s, 5)
	testing.expect(t, !ok)

	// An absolute index of u64 max clamps to the last column. Focus is
	// already there, so nothing is observable.
	r := must(t, &s, cmd_focus_column(max(u64)), 1000)
	expect_events(t, r, {}, "focus max index, already last")
	snap, _ := snapshot(&s)
	testing.expect_value(t, snap.focus_column, 1)

	// Swap left follows the focused ID: layout then focus with the same ID
	// at a new column.
	r = must(t, &s, cmd_swap_columns(false), 1000)
	expect_events(t, r, {ev_layout(), ev_focus(0, true, 0)}, "swap left")
	// Swapping again at the left edge is a successful no-op.
	r = must(t, &s, cmd_swap_columns(false), 1000)
	expect_events(t, r, {}, "swap at left edge")

	// The swap already moved focus to column zero. Closing the column
	// to its right preserves both the index and the focused pane.
	r = must(t, &s, cmd_close_pane(max(u64)), 1000)
	expect_events(t, r, {ev_layout(), ev_removed(max(u64))}, "close unfocused max id")
	// Reusing ID max focuses the new right column. Closing the left
	// column changes the index even though the focused pane stays put.
	ins(t, &s, max(u64), 100, 1000)
	r = must(t, &s, cmd_close_pane(0), 1000)
	expect_events(t, r, {ev_layout(), ev_focus(0, true, max(u64)), ev_removed(0)}, "close left of focus")
	check_invariants(t, &s)
}

@(test)
test_failed_apply_keeps_cursor_live :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	ins(t, &s, 1, 100, 1000)
	ins(t, &s, 2, 100, 1000)

	c := scan_columns(&s, 1000)
	span, ok := cursor_next(&c)
	testing.expect(t, ok)
	testing.expect_value(t, span.index, 0)

	// A failed insert changes nothing, so the cursor continues.
	fault_reset(&f, 0)
	r := apply(&s, cmd_insert_column_after(3, fixed_width(100)), 1000)
	testing.expect_value(t, r.status, Status.Out_Of_Memory)
	testing.expect_value(t, r.count, 0)
	span, ok = cursor_next(&c)
	testing.expect(t, ok)
	testing.expect_value(t, span, Column_Span{index = 1, left = 100, right = 200, width = 100})
	_, ok = cursor_next(&c)
	testing.expect(t, !ok)

	// A rejected duplicate also leaves a cursor usable.
	c = scan_columns(&s, 1000)
	fault_reset(&f, -1)
	r = apply(&s, cmd_insert_column_after(1, fixed_width(100)), 1000)
	testing.expect_value(t, r.status, Status.Duplicate_Pane)
	_, ok = cursor_next(&c)
	testing.expect(t, ok)

	// A successful apply expires it.
	must(t, &s, cmd_insert_column_after(3, fixed_width(100)), 1000)
	_, ok = cursor_next(&c)
	testing.expect(t, !ok)
	// Retrying the previously failed insert succeeded as a fresh command.
	testing.expect_value(t, (snapshot_must(&s)).columns, 3)
}

snapshot_must :: proc(s: ^Strip) -> Snapshot {
	snap, ok := snapshot(s)
	assert(ok)
	return snap
}

// A scripted session mixing stacks, overview, viewport changes and extreme
// values, checked against the independent model after every step.
@(test)
test_scripted_session_against_model :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f, 1, 8, .On_Overflow)
	defer release(&s)
	m := model_make(1, 8, .On_Overflow)
	defer model_destroy(&m)

	Step :: struct {
		c: Command,
		v: u64,
	}
	script := [?]Step {
		{cmd_insert_column_after(1, proportion(1, 2)), 1200},
		{cmd_insert_column_after(2, proportion(1, 3)), 1200},
		{cmd_insert_column_after(3, fixed_width(600)), 1200},
		{cmd_focus_column(0), 1200},
		{cmd_consume_right_into_focused(), 1200},
		{cmd_consume_right_into_focused(), 800},
		{cmd_focus_pane_step(max(i64)), 800},
		{cmd_focus_pane_step(min(i64)), 800},
		{cmd_expel_active_from_focused(), 800},
		{cmd_cycle_width_preset(), 800},
		{cmd_toggle_maximize(), 800},
		{cmd_toggle_overview(45), 800},
		{cmd_focus_step(1), 800},
		{cmd_toggle_overview(0), 800},
		{cmd_set_camera_x(max(u64)), 800},
		{cmd_open_adjacent(2, fixed_width(10)), 800},
		{cmd_open_adjacent(9, fixed_width(10)), 0},
		{cmd_set_center_mode(.Always), max(u64)},
		{cmd_swap_columns(true), 1200},
		{cmd_close_pane(9), 1200},
		{cmd_close_pane(1), 1200},
		{cmd_close_pane(2), 1200},
		{cmd_close_pane(3), 1200},
		{cmd_close_pane(2), 1200},
	}
	for st, i in script {
		r := apply(&s, st.c, st.v)
		want, want_events := model_apply(&m, st.c, st.v)
		testing.expect_value(t, r.status, want)
		testing.expect_value(t, r.count, len(want_events))
		if r.count == len(want_events) {
			for e, k in want_events {
				testing.expect_value(t, r.events[k], e)
			}
		}
		check_invariants(t, &s)
		if !expect_matches(t, &s, &m, st.v, "script") {
			testing.fail_now(t, "state diverged from the model")
		}
		_ = i
	}
	// The script ends by closing every pane: empty, camera zero.
	snap := snapshot_must(&s)
	testing.expect_value(t, snap.columns, 0)
	testing.expect_value(t, snap.camera_x, 0)
	testing.expect_value(t, snap.focus_column, 0)
	testing.expect(t, !snap.has_focus_pane)
}

// Exact fit: a span of exactly the viewport width is contained by the target
// in every mode, without needing the strict-fit branch.
@(test)
test_target_exact_fit :: proc(t: ^testing.T) {
	for mode in ([]Center_Mode{.Never, .Always, .On_Overflow}) {
		for cam in ([]u64{0, 150, 300, 1000}) {
			got := target_camera_x(mode, 300, 500, 200, cam)
			testing.expect_value(t, got, 300)
		}
	}
	// At the top of the coordinate space as well.
	top := max(u64)
	testing.expect_value(t, target_camera_x(.Always, top - 10, top, 10, 0), top - 10)
}

// An empty strip snapshot reports no focus pane and a zero pane ID.
@(test)
test_empty_snapshot :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	snap, ok := snapshot(&s)
	testing.expect(t, ok)
	testing.expect_value(t, snap.columns, 0)
	testing.expect_value(t, snap.focus_column, 0)
	testing.expect_value(t, snap.camera_x, 0)
	testing.expect(t, !snap.has_focus_pane)
	testing.expect_value(t, snap.focus_pane, 0)
	testing.expect_value(t, f.calls, 0)
}

// An unknown width kind contributes zero and clamps to min_width.
@(test)
test_resolve_width_unknown_kind :: proc(t: ^testing.T) {
	bad := Width_Spec {
		kind = Width_Kind(7),
		num  = 1,
		den  = 2,
	}
	testing.expect_value(t, resolve_width(bad, 1000, 5), 5)
	testing.expect_value(t, resolve_width(bad, 1000, 0), 0)
}
