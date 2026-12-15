#+test
package emaki_strip

import "base:runtime"
import "core:testing"

// Hand-computed expectations from design.md. Differences from the Rust
// reference are in the *_redesign tests.

expect_layout :: proc(t: ^testing.T, s: ^Strip, ids: [][]u64, active: []u64, focus: u64, loc := #caller_location) {
	v, ok := view_of(s)
	testing.expect(t, ok, "view", loc = loc)
	testing.expect_value(t, len(v.cols), len(ids), loc)
	if len(v.cols) != len(ids) {
		return
	}
	testing.expect_value(t, v.snap.focus_column, focus, loc)
	for c, i in v.cols {
		testing.expect_value(t, len(c.ids), len(ids[i]), loc)
		if len(c.ids) == len(ids[i]) {
			for id, j in c.ids {
				testing.expect_value(t, id, ids[i][j], loc)
			}
		}
		testing.expect_value(t, c.active, active[i], loc)
	}
}

ins :: proc(t: ^testing.T, s: ^Strip, id: u64, px: u64, v: u64, loc := #caller_location) -> Result {
	return must(t, s, cmd_insert_column_after(id, fixed_width(px)), v, loc)
}

// ---------------------------------------------------------------------------
// Lifecycle

@(test)
test_init_and_release :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	test_alloc := fault_make(&f)
	testing.expect_value(t, init(&s, Config{min_width = 0}, test_alloc), Status.Invalid_Input)
	testing.expect(t, s.owner == nil)
	testing.expect_value(t, init(&s, Config{min_width = 1, center = Center_Mode(9)}, test_alloc), Status.Invalid_Input)
	testing.expect_value(t, init(&s, Config{min_width = 1}, runtime_nil_allocator()), Status.Invalid_Input)
	testing.expect_value(t, init(nil, Config{min_width = 1}, test_alloc), Status.Invalid_State)
	// Zero and failed-init slots release safely, repeatedly.
	release(&s)
	release(&s)
	release(nil)

	testing.expect_value(t, init(&s, Config{min_width = 3, gap = 4, center = .Always}, test_alloc), Status.Ok)
	testing.expect_value(t, f.calls, 0) // init allocates nothing
	snap, ok := snapshot(&s)
	testing.expect(t, ok)
	testing.expect_value(t, snap, Snapshot{min_width = 3, gap = 4, center = .Always})
	check_invariants(t, &s)
	// Init over a live slot is rejected and does not disturb it.
	testing.expect_value(t, init(&s, Config{min_width = 1}, test_alloc), Status.Invalid_State)
	snap2, _ := snapshot(&s)
	testing.expect_value(t, snap2.min_width, 3)

	ins(t, &s, 7, 100, 1000)
	testing.expect(t, f.live > 0)
	release(&s)
	testing.expect_value(t, f.live, 0)
	release(&s) // repeated
	_, ok = snapshot(&s)
	testing.expect(t, !ok)
	r := apply(&s, cmd_toggle_maximize(), 100)
	testing.expect_value(t, r.status, Status.Invalid_State)
	// Reuse after release.
	testing.expect_value(t, init(&s, Config{min_width = 1}, test_alloc), Status.Ok)
	ins(t, &s, 1, 10, 100)
	release(&s)
	testing.expect_value(t, f.live, 0)
}

@(test)
test_copy_is_detected :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	ins(t, &s, 1, 10, 100)
	dup := s // forbidden shallow copy, used only to prove detection
	_, ok := snapshot(&dup)
	testing.expect(t, !ok)
	testing.expect_value(t, apply(&dup, cmd_toggle_maximize(), 10).status, Status.Invalid_State)
	release(&dup) // clears the copy without freeing
	testing.expect(t, f.live > 0)
	release(&s)
	testing.expect_value(t, f.live, 0)
}

runtime_nil_allocator :: proc() -> runtime.Allocator {
	return {}
}

// An arena-like allocator: advertises its features, none of which is Free.
no_free_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	if mode == .Query_Features {
		set := (^runtime.Allocator_Mode_Set)(old_memory)
		if set != nil {
			set^ = {.Alloc, .Query_Features}
		}
		return nil, nil
	}
	return nil, .Mode_Not_Implemented
}

@(test)
test_allocator_without_free_rejected :: proc(t: ^testing.T) {
	s: Strip
	a := runtime.Allocator{procedure = no_free_proc, data = nil}
	testing.expect_value(t, init(&s, Config{min_width = 1}, a), Status.Invalid_Input)
	testing.expect(t, s.owner == nil)
}

// ---------------------------------------------------------------------------
// Commands

@(test)
test_first_insert_events :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	r := ins(t, &s, 0, 100, 200)
	expect_events(t, r, {ev_layout(), ev_focus(0, true, 0)}, "first insert")
	check_invariants(t, &s)
}

@(test)
test_command_table_all_center_modes :: proc(t: ^testing.T) {
	build :: proc(t: ^testing.T, s: ^Strip, f: ^Fault, mode: Center_Mode) {
		new_strip(s, f, 1, 0, mode)
		for id in u64(1) ..= 5 {
			ins(t, s, id, 100, 250)
		}
		must(t, s, cmd_focus_column(1), 250)
		must(t, s, cmd_consume_right_into_focused(), 250)
		must(t, s, cmd_focus_pane_step(-1), 250)
		must(t, s, cmd_focus_column(2), 250)
		must(t, s, cmd_consume_right_into_focused(), 250)
		must(t, s, cmd_focus_column(1), 250)
	}
	for mode in Center_Mode {
		f: Fault
		s: Strip
		// Base layout.
		build(t, &s, &f, mode)
		expect_layout(t, &s, {{1}, {2, 3}, {4, 5}}, {0, 0, 1}, 1)
		release(&s)

		build(t, &s, &f, mode)
		must(t, &s, cmd_insert_column_after(6, fixed_width(100)), 250)
		expect_layout(t, &s, {{1}, {2, 3}, {6}, {4, 5}}, {0, 0, 0, 1}, 2)
		release(&s)

		build(t, &s, &f, mode)
		r := must(t, &s, cmd_close_pane(2), 250)
		expect_layout(t, &s, {{1}, {3}, {4, 5}}, {0, 0, 1}, 1)
		testing.expect_value(t, r.events[r.count - 1], ev_removed(2))
		release(&s)

		build(t, &s, &f, mode)
		must(t, &s, cmd_focus_step(100), 250)
		expect_layout(t, &s, {{1}, {2, 3}, {4, 5}}, {0, 0, 1}, 2)
		release(&s)

		build(t, &s, &f, mode)
		must(t, &s, cmd_focus_column(0), 250)
		expect_layout(t, &s, {{1}, {2, 3}, {4, 5}}, {0, 0, 1}, 0)
		release(&s)

		build(t, &s, &f, mode)
		must(t, &s, cmd_focus_pane_step(100), 250)
		expect_layout(t, &s, {{1}, {2, 3}, {4, 5}}, {0, 1, 1}, 1)
		release(&s)

		build(t, &s, &f, mode)
		must(t, &s, cmd_swap_columns(true), 250)
		expect_layout(t, &s, {{1}, {4, 5}, {2, 3}}, {0, 1, 0}, 2)
		release(&s)

		build(t, &s, &f, mode)
		must(t, &s, cmd_cycle_width_preset(), 250)
		info, _ := column_at(&s, 1)
		testing.expect(t, spec_equal(info.width, proportion(1, 3)))
		release(&s)

		build(t, &s, &f, mode)
		must(t, &s, cmd_toggle_maximize(), 250)
		info, _ = column_at(&s, 1)
		testing.expect(t, info.maximized)
		release(&s)

		build(t, &s, &f, mode)
		must(t, &s, cmd_consume_right_into_focused(), 250)
		expect_layout(t, &s, {{1}, {2, 3, 4}, {5}}, {0, 2, 0}, 1)
		release(&s)

		build(t, &s, &f, mode)
		must(t, &s, cmd_expel_active_from_focused(), 250)
		expect_layout(t, &s, {{1}, {3}, {2}, {4, 5}}, {0, 0, 0, 1}, 2)
		release(&s)

		build(t, &s, &f, mode)
		must(t, &s, cmd_set_center_mode(.Never), 250)
		snap, _ := snapshot(&s)
		testing.expect_value(t, snap.center, Center_Mode.Never)
		must(t, &s, cmd_toggle_overview(150), 250)
		snap, _ = snapshot(&s)
		testing.expect_value(t, snap.mode, Strip_Mode{.Overview, 100})
		check_invariants(t, &s)
		must(t, &s, cmd_set_camera_x(500), 250)
		snap, _ = snapshot(&s)
		testing.expect_value(t, snap.camera_x, min(u64(500), sat_sub(strip_width(&s, 250), 250)))
		release(&s)
		testing.expect_value(t, f.live, 0)
	}
}

@(test)
test_exact_event_sequences :: proc(t: ^testing.T) {
	f: Fault
	s: Strip

	// Close the focused second of two width-100 singletons.
	new_strip(&s, &f)
	r := ins(t, &s, 0, 100, 100)
	expect_events(t, r, {ev_layout(), ev_focus(0, true, 0)}, "first")
	r = ins(t, &s, 1, 100, 100)
	expect_events(t, r, {ev_layout(), ev_focus(1, true, 1), ev_camera(100)}, "second")
	r = must(t, &s, cmd_close_pane(1), 100)
	expect_events(t, r, {ev_layout(), ev_focus(0, true, 0), ev_camera(0), ev_removed(1)}, "close focused")
	// Missing close and repeated focus are silent.
	r = must(t, &s, cmd_close_pane(99), 100)
	expect_events(t, r, {}, "missing close")
	r = must(t, &s, cmd_focus_column(0), 100)
	expect_events(t, r, {}, "repeated focus")
	r = must(t, &s, cmd_focus_step(0), 100)
	expect_events(t, r, {}, "zero step")
	release(&s)

	// Active step inside a stack: layout then focus.
	new_strip(&s, &f)
	ins(t, &s, 0, 100, 1000)
	ins(t, &s, 1, 100, 1000)
	must(t, &s, cmd_focus_column(0), 1000)
	must(t, &s, cmd_consume_right_into_focused(), 1000)
	r = must(t, &s, cmd_focus_pane_step(-1), 1000)
	expect_events(t, r, {ev_layout(), ev_focus(0, true, 0)}, "active step")
	r = must(t, &s, cmd_focus_pane_step(-1), 1000)
	expect_events(t, r, {}, "blocked active step")
	release(&s)

	// Swap follows the ID but changes its index.
	new_strip(&s, &f)
	ins(t, &s, 0, 100, 1000)
	ins(t, &s, 1, 100, 1000)
	r = must(t, &s, cmd_swap_columns(false), 1000)
	expect_events(t, r, {ev_layout(), ev_focus(0, true, 1)}, "swap")
	r = must(t, &s, cmd_swap_columns(false), 1000)
	expect_events(t, r, {}, "blocked swap")
	release(&s)

	// Closing an unfocused pane moves the focus index but not the ID.
	new_strip(&s, &f)
	ins(t, &s, 0, 100, 1000)
	ins(t, &s, 1, 100, 1000)
	ins(t, &s, 2, 100, 1000)
	r = must(t, &s, cmd_close_pane(0), 1000)
	expect_events(t, r, {ev_layout(), ev_focus(1, true, 2), ev_removed(0)}, "unfocused close")
	release(&s)

	// Camera-only recenter and silent policy changes.
	new_strip(&s, &f)
	ins(t, &s, 0, 100, 250)
	ins(t, &s, 1, 100, 250)
	r = ins(t, &s, 2, 100, 250)
	expect_events(t, r, {ev_layout(), ev_focus(2, true, 2), ev_camera(50)}, "scroll right")
	r = must(t, &s, cmd_set_center_mode(.Always), 250)
	expect_events(t, r, {ev_camera(125)}, "recenter only")
	r = must(t, &s, cmd_set_center_mode(.Always), 250)
	expect_events(t, r, {}, "same policy")
	release(&s)

	new_strip(&s, &f)
	ins(t, &s, 0, 100, 250)
	r = must(t, &s, cmd_set_center_mode(.On_Overflow), 250)
	expect_events(t, r, {}, "silent policy")
	r = must(t, &s, cmd_toggle_overview(45), 250)
	expect_events(t, r, {ev_mode(Strip_Mode{.Overview, 45})}, "enter overview")
	r = must(t, &s, cmd_toggle_overview(45), 250)
	expect_events(t, r, {ev_mode(Strip_Mode{})}, "exit overview")
	release(&s)
	testing.expect_value(t, f.live, 0)
}

@(test)
test_all_commands_on_empty_and_singleton :: proc(t: ^testing.T) {
	cmds := []Command {
		cmd_close_pane(5),
		cmd_focus_step(-1),
		cmd_focus_step(1),
		cmd_focus_column(3),
		cmd_focus_pane_step(2),
		cmd_swap_columns(false),
		cmd_swap_columns(true),
		cmd_cycle_width_preset(),
		cmd_toggle_maximize(),
		cmd_consume_right_into_focused(),
		cmd_expel_active_from_focused(),
		cmd_set_center_mode(.On_Overflow),
		cmd_toggle_overview(10),
		cmd_set_camera_x(77),
	}
	f: Fault
	s: Strip
	new_strip(&s, &f)
	for c in cmds {
		r := apply(&s, c, 100)
		testing.expect_value(t, r.status, Status.Ok)
		if c.kind != .Set_Center_Mode && c.kind != .Toggle_Overview {
			testing.expect_value(t, r.count, 0)
		}
		check_invariants(t, &s)
	}
	testing.expect_value(t, f.calls, 0)
	release(&s)

	new_strip(&s, &f)
	ins(t, &s, 9, 50, 100)
	for c in cmds {
		r := apply(&s, c, 100)
		testing.expect_value(t, r.status, Status.Ok)
		check_invariants(t, &s)
	}
	release(&s)
	testing.expect_value(t, f.live, 0)
}

@(test)
test_swap_edges_and_extreme_moves :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	for id in u64(0) ..< 4 {
		ins(t, &s, id, 100, 1000)
	}
	must(t, &s, cmd_focus_column(1), 1000)
	r := must(t, &s, cmd_focus_step(min(i64)), 1000)
	expect_events(t, r, {ev_focus(0, true, 0)}, "min step")
	r = must(t, &s, cmd_swap_columns(false), 1000)
	expect_events(t, r, {}, "swap left edge")
	must(t, &s, cmd_focus_step(max(i64)), 1000)
	snap, _ := snapshot(&s)
	testing.expect_value(t, snap.focus_column, 3)
	r = must(t, &s, cmd_swap_columns(true), 1000)
	expect_events(t, r, {}, "swap right edge")
	must(t, &s, cmd_focus_column(max(u64)), 1000)
	snap, _ = snapshot(&s)
	testing.expect_value(t, snap.focus_column, 3)
	must(t, &s, cmd_focus_column(1), 1000)
	must(t, &s, cmd_consume_right_into_focused(), 1000)
	must(t, &s, cmd_focus_pane_step(min(i64)), 1000)
	info, _ := column_at(&s, 1)
	testing.expect_value(t, info.active, 0)
	must(t, &s, cmd_focus_pane_step(max(i64)), 1000)
	info, _ = column_at(&s, 1)
	testing.expect_value(t, info.active, 1)
	check_invariants(t, &s)
}

@(test)
test_duplicate_and_open_adjacent :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	ins(t, &s, 0, 100, 1000)
	ins(t, &s, max(u64), 100, 1000)
	before, _ := view_of(&s)
	fault_reset(&f, -1)
	r := apply(&s, cmd_insert_column_after(0, fixed_width(5)), 1000)
	testing.expect_value(t, r.status, Status.Duplicate_Pane)
	testing.expect_value(t, r.count, 0)
	r = apply(&s, cmd_insert_column_after(max(u64), fixed_width(5)), 1000)
	testing.expect_value(t, r.status, Status.Duplicate_Pane)
	testing.expect_value(t, f.calls, 0)
	after, _ := view_of(&s)
	testing.expect_value(t, len(after.cols), len(before.cols))

	// Duplicate across stacks after a manual pan.
	must(t, &s, cmd_focus_column(0), 1000)
	must(t, &s, cmd_consume_right_into_focused(), 1000)
	must(t, &s, cmd_set_camera_x(50), 1000)
	r = apply(&s, cmd_insert_column_after(max(u64), fixed_width(5)), 1000)
	testing.expect_value(t, r.status, Status.Duplicate_Pane)

	// OpenAdjacent on a present inactive pane focuses and activates it in place.
	must(t, &s, cmd_focus_pane_step(-1), 1000)
	r = must(t, &s, cmd_open_adjacent(max(u64), fixed_width(5)), 1000)
	expect_events(t, r, {ev_layout(), ev_focus(0, true, max(u64))}, "open inactive")
	r = must(t, &s, cmd_open_adjacent(max(u64), fixed_width(5)), 1000)
	expect_events(t, r, {}, "open active")
	// Missing: fresh insertion after the focus.
	r = must(t, &s, cmd_open_adjacent(3, fixed_width(70)), 1000)
	expect_events(t, r, {ev_layout(), ev_focus(1, true, 3)}, "open missing")
	info, _ := column_at(&s, 1)
	testing.expect(t, spec_equal(info.width, fixed_width(70)))
	check_invariants(t, &s)
}

@(test)
test_invalid_inputs_reject_before_mutation :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	ins(t, &s, 1, 100, 1000)
	before, _ := view_of(&s)
	epoch := s.epoch
	fault_reset(&f, -1)
	bad_kind := Command{}
	bad_kind.kind = transmute(Command_Kind)u8(200)
	bad_spec := cmd_insert_column_after(2, Width_Spec{})
	bad_spec.width.kind = transmute(Width_Kind)u8(9)
	bad_center := cmd_set_center_mode(.Never)
	bad_center.center = transmute(Center_Mode)u8(7)
	for c in ([]Command{bad_kind, bad_spec, bad_center}) {
		r := apply(&s, c, 1000)
		testing.expect_value(t, r.status, Status.Invalid_Input)
		testing.expect_value(t, r.count, 0)
	}
	testing.expect_value(t, s.epoch, epoch)
	testing.expect_value(t, f.calls, 0)
	after, _ := view_of(&s)
	testing.expect_value(t, len(after.cols), len(before.cols))
}

@(test)
test_close_last_with_nonzero_camera :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	ins(t, &s, 1, 300, 100)
	r := must(t, &s, cmd_set_camera_x(150), 100)
	expect_events(t, r, {ev_camera(150)}, "manual pan")
	r = must(t, &s, cmd_close_pane(1), 100)
	expect_events(t, r, {ev_layout(), ev_focus(0, false, 0), ev_camera(0), ev_removed(1)}, "close last")
	check_invariants(t, &s)
	// Emptying preserves configuration and mode.
	r = must(t, &s, cmd_set_center_mode(.Always), 100)
	must(t, &s, cmd_toggle_overview(30), 100)
	snap, _ := snapshot(&s)
	testing.expect_value(t, snap.center, Center_Mode.Always)
	testing.expect_value(t, snap.mode, Strip_Mode{.Overview, 30})
}

@(test)
test_donor_redesign :: proc(t: ^testing.T) {
	// Consuming B from [B,C,D] with C active keeps C active (Rust selects D).
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	for id in u64(1) ..= 3 {
		ins(t, &s, id, 100, 1000)
	}
	must(t, &s, cmd_focus_column(0), 1000)
	must(t, &s, cmd_consume_right_into_focused(), 1000)
	must(t, &s, cmd_consume_right_into_focused(), 1000)
	must(t, &s, cmd_focus_pane_step(-1), 1000)
	expect_layout(t, &s, {{1, 2, 3}}, {1}, 0)
	ins(t, &s, 0, 100, 1000)
	must(t, &s, cmd_swap_columns(false), 1000)
	expect_layout(t, &s, {{0}, {1, 2, 3}}, {0, 1}, 0)
	r := must(t, &s, cmd_consume_right_into_focused(), 1000)
	expect_layout(t, &s, {{0, 1}, {2, 3}}, {1, 0}, 0)
	expect_events(t, r, {ev_layout(), ev_focus(0, true, 1)}, "consume")
	id, _ := pane_at(&s, 1, 0)
	testing.expect_value(t, id, 2)
	// Consuming the last donor pane deletes the donor.
	must(t, &s, cmd_consume_right_into_focused(), 1000)
	must(t, &s, cmd_consume_right_into_focused(), 1000)
	expect_layout(t, &s, {{0, 1, 2, 3}}, {3}, 0)
}

@(test)
test_expel_variants_while_maximized :: proc(t: ^testing.T) {
	for which in 0 ..< 3 {
		f: Fault
		s: Strip
		new_strip(&s, &f)
		for id in u64(1) ..= 3 {
			ins(t, &s, id, 100, 1000)
		}
		must(t, &s, cmd_focus_column(0), 1000)
		must(t, &s, cmd_consume_right_into_focused(), 1000)
		must(t, &s, cmd_consume_right_into_focused(), 1000)
		must(t, &s, cmd_focus_pane_step(-5), 1000)
		must(t, &s, cmd_focus_pane_step(i64(which)), 1000)
		must(t, &s, cmd_toggle_maximize(), 1000)
		must(t, &s, cmd_expel_active_from_focused(), 1000)
		src, _ := column_at(&s, 0)
		dst, _ := column_at(&s, 1)
		testing.expect(t, src.maximized, "source keeps maximize")
		testing.expect(t, !dst.maximized, "expelled column is unmaximized")
		testing.expect(t, spec_equal(src.width, dst.width), "expelled inherits stored width")
		expelled, _ := pane_at(&s, 1, 0)
		testing.expect_value(t, expelled, u64(which + 1))
		snap, _ := snapshot(&s)
		testing.expect_value(t, snap.focus_column, 1)
		testing.expect_value(t, src.panes, 2)
		testing.expect_value(t, src.active, u64(min(which, 1)))
		check_invariants(t, &s)
		release(&s)
	}
}

@(test)
test_preset_cycle :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	ins(t, &s, 1, 100, 1000)
	want := [?]Width_Spec{proportion(1, 3), proportion(1, 2), proportion(2, 3), proportion(1, 1), proportion(1, 3)}
	for w in want {
		must(t, &s, cmd_cycle_width_preset(), 1000)
		info, _ := column_at(&s, 0)
		testing.expect(t, spec_equal(info.width, w))
	}
	// Equivalent ratios, invalid denominators and extreme terms.
	cases := [?][2]Width_Spec {
		{proportion(2, 6), proportion(1, 2)},
		{proportion(3, 6), proportion(2, 3)},
		{proportion(4, 6), proportion(1, 1)},
		{proportion(5, 5), proportion(1, 3)},
		{proportion(1, 0), proportion(1, 3)},
		{proportion(0, 0), proportion(1, 3)},
		{proportion(max(u32), max(u32)), proportion(1, 3)},
		{proportion(max(u32), 1), proportion(1, 3)},
		{fixed_width(0), proportion(1, 3)},
		{fixed_width(max(u64)), proportion(1, 3)},
	}
	for c in cases {
		must(t, &s, cmd_close_pane(1), 1000)
		must(t, &s, cmd_insert_column_after(1, c[0]), 1000)
		must(t, &s, cmd_toggle_maximize(), 1000)
		r := must(t, &s, cmd_cycle_width_preset(), 1000)
		info, _ := column_at(&s, 0)
		testing.expect(t, spec_equal(info.width, c[1]), "cycle result")
		testing.expect(t, !info.maximized, "cycle clears maximize")
		testing.expect(t, r.count >= 1 && r.events[0].kind == .Layout_Changed)
	}
	// Maximize toggles only the bit.
	must(t, &s, cmd_toggle_maximize(), 1000)
	info, _ := column_at(&s, 0)
	testing.expect(t, info.maximized)
	testing.expect(t, spec_equal(info.width, proportion(1, 3)))
}

// ---------------------------------------------------------------------------
// Geometry

@(test)
test_resolve_width :: proc(t: ^testing.T) {
	M :: max(u64)
	testing.expect_value(t, resolve_width(proportion(1, 2), 0, 1), 1)
	testing.expect_value(t, resolve_width(fixed_width(0), 100, 1), 1)
	testing.expect_value(t, resolve_width(fixed_width(M), 100, 1), M)
	testing.expect_value(t, resolve_width(fixed_width(5), 100, M), M)
	testing.expect_value(t, resolve_width(proportion(1, 0), 77, 1), 77)
	testing.expect_value(t, resolve_width(proportion(1, 2), 101, 1), 50)
	testing.expect_value(t, resolve_width(proportion(2, 2), M, 1), M)
	testing.expect_value(t, resolve_width(proportion(2, 3), M, 1), 12297829382473034410)
	testing.expect_value(t, resolve_width(proportion(max(u32), 1), M, 1), M) // oversized quotient saturates
	testing.expect_value(t, resolve_width(proportion(max(u32), max(u32)), M, 1), M)
	testing.expect_value(t, resolve_width(proportion(1, max(u32)), M, 1), M / u64(max(u32)))
}

@(test)
test_target_camera_x :: proc(t: ^testing.T) {
	M :: max(u64)
	// [300,400) at viewport 200 from camera 0.
	testing.expect_value(t, target_camera_x(.Never, 300, 400, 200, 0), 200)
	testing.expect_value(t, target_camera_x(.Always, 300, 400, 200, 0), 250)
	testing.expect_value(t, target_camera_x(.On_Overflow, 300, 400, 200, 0), 250)
	// Contained span: Never and OnOverflow keep the camera.
	testing.expect_value(t, target_camera_x(.Never, 300, 400, 200, 250), 250)
	testing.expect_value(t, target_camera_x(.On_Overflow, 300, 400, 200, 250), 250)
	testing.expect_value(t, target_camera_x(.Always, 300, 400, 200, 250), 250)
	// Left overflow aligns left under Never.
	testing.expect_value(t, target_camera_x(.Never, 300, 400, 200, 350), 300)
	// Wide span, zero viewport, odd centering, centering clipped at zero.
	testing.expect_value(t, target_camera_x(.Always, 10, 400, 200, 0), 10)
	testing.expect_value(t, target_camera_x(.Always, 10, 10, 0, 5), 10)
	testing.expect_value(t, target_camera_x(.Always, 10, 15, 10, 0), 8)
	testing.expect_value(t, target_camera_x(.Always, 1, 3, 100, 0), 0)
	// camera + viewport overflow saturates instead of wrapping.
	testing.expect_value(t, target_camera_x(.Never, 5, 10, 100, M - 3), 5)
	testing.expect_value(t, target_camera_x(.Never, M - 10, M - 5, 100, M - 3), M - 10)
	testing.expect_value(t, target_camera_x(.Never, M - 10, M - 5, 100, M - 20), M - 20) // contained after saturation
	// Fitting-span containment over a grid, all modes.
	vals := [?]u64{0, 1, 2, 3, 7, 50, 99, 100, 101, M - 1, M}
	for mode in Center_Mode {
		for l in vals {
			for r in vals {
				for v in vals {
					for x in vals {
						if r < l || r - l >= v {
							continue
						}
						tgt := target_camera_x(mode, l, r, v, x)
						testing.expectf(t, tgt <= l && r <= sat_add(tgt, v), "mode %v l=%v r=%v v=%v x=%v -> %v", mode, l, r, v, x, tgt)
					}
				}
			}
		}
	}
}

@(test)
test_saturated_prefix_and_gap :: proc(t: ^testing.T) {
	M :: max(u64)
	f: Fault
	s: Strip
	new_strip(&s, &f, 1, M)
	defer release(&s)
	ins(t, &s, 1, 100, 1000)
	ins(t, &s, 2, 100, 1000)
	ins(t, &s, 3, M, 1000)
	testing.expect_value(t, col_left(&s, 0, 1000), 0)
	testing.expect_value(t, col_right(&s, 0, 1000), 100)
	testing.expect_value(t, col_left(&s, 1, 1000), M) // sat(100 + M)
	testing.expect_value(t, col_right(&s, 1, 1000), M)
	testing.expect_value(t, strip_width(&s, 1000), M)
	testing.expect_value(t, col_left(&s, 3, 1000), M) // beyond count: strip width
	testing.expect_value(t, col_right(&s, 99, 1000), M)
	w, ok := column_width(&s, 2, 1000)
	testing.expect(t, ok)
	testing.expect_value(t, w, M) // resolved width is reported separately from the clipped span
	_, ok = column_width(&s, 3, 1000)
	testing.expect(t, !ok)
	// A saturated tail [M, M) never contributes visible pixels.
	c, vok := visible_columns(&s, 1000, 0, M)
	testing.expect(t, vok)
	n := 0
	for sp in cursor_next(&c) {
		testing.expect(t, sp.left < sp.right)
		n += 1
	}
	testing.expect_value(t, n, 1) // col 0 [0,100) only: columns 1 and 2 collapse to [M,M)
}

@(test)
test_consumer_sequences :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	// Four half-width columns, minimum one, gap 8, viewport 1.
	new_strip(&s, &f, 1, 8)
	for id in u64(0) ..< 4 {
		must(t, &s, cmd_insert_column_after(id, proportion(1, 2)), 1)
	}
	snap, _ := snapshot(&s)
	testing.expect_value(t, snap.camera_x, 27)
	// Refocus the current column at 1200 then 800 and check containment.
	for v in ([]u64{1200, 800}) {
		must(t, &s, cmd_focus_column(3), v)
		snap, _ = snapshot(&s)
		l, r, _ := focused_bounds(&s, v)
		testing.expectf(t, snap.camera_x <= l && r <= snap.camera_x + v, "v=%v cam=%v [%v,%v)", v, snap.camera_x, l, r)
	}
	snap, _ = snapshot(&s)
	testing.expect_value(t, snap.camera_x, 1224)
	release(&s)

	// Overview round trip: three width-600 columns at 1200.
	new_strip(&s, &f)
	for id in u64(0) ..< 3 {
		ins(t, &s, id, 600, 1200)
	}
	must(t, &s, cmd_focus_column(0), 1200)
	r1 := must(t, &s, cmd_toggle_overview(45), 1200)
	expect_events(t, r1, {ev_mode(Strip_Mode{.Overview, 45})}, "enter")
	snap, _ = snapshot(&s)
	e := overview_extent(1200, 45)
	testing.expect_value(t, e, 2666)
	r2 := must(t, &s, cmd_toggle_overview(45), 1200)
	expect_events(t, r2, {ev_mode(Strip_Mode{})}, "exit")
	must(t, &s, cmd_focus_column(2), 1200)
	snap, _ = snapshot(&s)
	testing.expect_value(t, snap.camera_x, 600)
	c, ok := visible_columns(&s, 1200, snap.camera_x, snap.camera_x + 1200)
	testing.expect(t, ok)
	got := make([dynamic]u64, context.temp_allocator)
	for sp in cursor_next(&c) {
		append(&got, sp.index)
	}
	testing.expect_value(t, len(got), 2)
	testing.expect(t, len(got) == 2 && got[0] == 1 && got[1] == 2)
	release(&s)
}

@(test)
test_overview_helpers :: proc(t: ^testing.T) {
	M :: max(u64)
	testing.expect_value(t, overview_extent(1200, 0), 6000) // zoom clamps up to 20
	testing.expect_value(t, overview_extent(1200, 20), 6000)
	testing.expect_value(t, overview_extent(1200, 100), 1200)
	testing.expect_value(t, overview_extent(1200, 150), 1200)
	testing.expect_value(t, overview_extent(1200, 45), 2666)
	testing.expect_value(t, overview_extent(M, 20), M)
	testing.expect_value(t, overview_extent(M, 100), M)
	testing.expect_value(t, overview_extent(0, 50), 0)
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	for id in u64(0) ..< 3 {
		ins(t, &s, id, 600, 1200)
	}
	// Strip (1800) shorter than the 20% extent (6000): position pins at zero.
	testing.expect_value(t, overview_clamp_position(&s, 1200, 20, 999), 0)
	testing.expect_value(t, overview_initial_position(&s, 1200, 20), 0)
	// 100%: extent equals viewport, position clamps to total - extent = 600.
	testing.expect_value(t, overview_clamp_position(&s, 1200, 100, 999), 600)
	a, b := overview_range(&s, 1200, 100, 999)
	testing.expect_value(t, a, 600)
	testing.expect_value(t, b, 1800)
	// Manual pan stays independent of the overview position.
	must(t, &s, cmd_set_camera_x(300), 1200)
	testing.expect_value(t, overview_initial_position(&s, 1200, 100), 300)
}

@(test)
test_traversal :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f, 1, 10)
	defer release(&s)
	ins(t, &s, 1, 100, 1000)
	ins(t, &s, 2, 100, 1000)
	testing.expect_value(t, strip_width(&s, 1000), 220)

	collect :: proc(s: ^Strip, start, end: u64) -> (out: [dynamic]u64, ok: bool) {
		out = make([dynamic]u64, context.temp_allocator)
		c, vok := visible_columns(s, 1000, start, end)
		for sp in cursor_next(&c) {
			append(&out, sp.index)
		}
		return out, vok
	}
	got, ok := collect(&s, 100, 110)
	testing.expect(t, ok && len(got) == 0)
	got, ok = collect(&s, 0, 110)
	testing.expect(t, ok && len(got) == 1 && got[0] == 0)
	got, ok = collect(&s, 110, 210)
	testing.expect(t, ok && len(got) == 1 && got[0] == 1)
	got, ok = collect(&s, 0, 220)
	testing.expect(t, ok && len(got) == 2)
	got, ok = collect(&s, 99, 111) // straddles the gap
	testing.expect(t, ok && len(got) == 2)
	got, ok = collect(&s, 210, 220) // trailing gap only
	testing.expect(t, ok && len(got) == 0)
	_, ok = collect(&s, 50, 50) // empty
	testing.expect(t, !ok)
	got, ok = collect(&s, 60, 50) // reversed
	testing.expect(t, !ok && len(got) == 0)

	// Exhausted cursors stay exhausted; a successful apply expires them.
	c, _ := visible_columns(&s, 1000, 0, 220)
	_, ok = cursor_next(&c)
	testing.expect(t, ok)
	must(t, &s, cmd_toggle_maximize(), 1000)
	_, ok = cursor_next(&c)
	testing.expect(t, !ok)
	_, ok = cursor_next(&c)
	testing.expect(t, !ok)
}

@(test)
test_traversal_resolution_counts :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	N :: 1000
	for id in u64(0) ..< N {
		ins(t, &s, id, 10, 100)
	}
	// All visible: exactly one resolution per column.
	c, _ := visible_columns(&s, 100, 0, 10 * N)
	n := 0
	for _ in cursor_next(&c) {
		n += 1
	}
	testing.expect_value(t, n, N)
	testing.expect_value(t, c.resolved, N)
	// Early interval stops before resolving the first column that starts at or after end.
	c, _ = visible_columns(&s, 100, 0, 10)
	for _ in cursor_next(&c) {}
	testing.expect_value(t, c.resolved, 1)
	// Late start has to cross the prefix once, never more than one resolution per column.
	c, _ = visible_columns(&s, 100, 9990, 10000)
	idx := u64(0)
	for sp in cursor_next(&c) {
		idx = sp.index
	}
	testing.expect_value(t, idx, N - 1)
	testing.expect_value(t, c.resolved, N)
	// Reads allocate nothing.
	fault_reset(&f, -1)
	snapshot(&s)
	column_at(&s, 3)
	pane_at(&s, 3, 0)
	find_pane(&s, 999)
	strip_width(&s, 100)
	col_left(&s, 500, 100)
	focused_bounds(&s, 100)
	c, _ = visible_columns(&s, 100, 0, 10 * N)
	for _ in cursor_next(&c) {}
	testing.expect_value(t, fault_traffic(&f), 0)
}
