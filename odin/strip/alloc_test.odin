#+test
package emaki_strip

import "core:testing"

// Allocation failure, ownership and allocator-traffic tests.

// Addresses of every backing buffer: the outer buffer then each stack's IDs.
backing_addrs :: proc(s: ^Strip) -> [dynamic]rawptr {
	out := make([dynamic]rawptr, context.temp_allocator)
	append(&out, raw_data(s.cols))
	for i in 0 ..< s.ncols {
		append(&out, raw_data(s.cols[i].ids))
	}
	return out
}

views_equal :: proc(a, b: ^View) -> bool {
	if a.snap != b.snap || len(a.cols) != len(b.cols) {
		return false
	}
	for i in 0 ..< len(a.cols) {
		x, y := a.cols[i], b.cols[i]
		if x.active != y.active || x.max != y.max || !spec_equal(x.width, y.width) || len(x.ids) != len(y.ids) {
			return false
		}
		for j in 0 ..< len(x.ids) {
			if x.ids[j] != y.ids[j] {
				return false
			}
		}
	}
	return true
}

// Builds the state for one failure scenario and returns the command under
// test. Allocator counters are reset by the caller afterwards.
fail_setup :: proc(t: ^testing.T, s: ^Strip, f: ^Fault, variant: int) -> Command {
	new_strip(s, f)
	V :: 1000
	switch variant {
	case 0: // empty: ids + outer buffer
		return cmd_insert_column_after(1, fixed_width(100))
	case 1: // outer buffer has room: ids only
		ins(t, s, 5, 100, V)
		return cmd_insert_column_after(1, fixed_width(100))
	case 2: // outer buffer full: ids + outer
		for id in u64(10) ..< 14 {
			ins(t, s, id, 100, V)
		}
		return cmd_insert_column_after(1, fixed_width(100))
	case 3: // absent open, outer full
		for id in u64(10) ..< 14 {
			ins(t, s, id, 100, V)
		}
		return cmd_open_adjacent(1, fixed_width(100))
	case 4: // expel with a full outer buffer
		for id in u64(0) ..< 8 {
			ins(t, s, id, 100, V)
		}
		must(t, s, cmd_focus_column(0), V)
		must(t, s, cmd_consume_right_into_focused(), V)
		ins(t, s, 8, 100, V)
		must(t, s, cmd_focus_column(0), V)
		return cmd_expel_active_from_focused()
	case 5: // consume: destination stack must grow
		ins(t, s, 0, 100, V)
		ins(t, s, 1, 100, V)
		must(t, s, cmd_focus_column(0), V)
		return cmd_consume_right_into_focused()
	case 6: // expel with room in the outer buffer
		ins(t, s, 0, 100, V)
		ins(t, s, 1, 100, V)
		must(t, s, cmd_focus_column(0), V)
		must(t, s, cmd_consume_right_into_focused(), V)
		return cmd_expel_active_from_focused()
	}
	return {}
}

@(test)
test_allocation_failure_atomicity :: proc(t: ^testing.T) {
	V :: 1000
	expected_allocs := [?]int{2, 1, 2, 2, 2, 1, 1}
	for variant in 0 ..< len(expected_allocs) {
		f: Fault
		s: Strip
		cmd := fail_setup(t, &s, &f, variant)
		pre, _ := view_of(&s)
		pre_addrs := backing_addrs(&s)
		pre_live := f.live
		pre_epoch := s.epoch
		cur := scan_columns(&s, V)
		expected_index := u64(0)
		reached := false
		for k in 0 ..< 6 {
			fault_reset(&f, k)
			r := apply(&s, cmd, V)
			if r.status == .Ok {
				testing.expectf(t, f.allocs == expected_allocs[variant] && k == f.allocs, "variant %d: allocs %d at k=%d", variant, f.allocs, k)
				reached = true
				break
			}
			testing.expectf(t, r.status == .Out_Of_Memory, "variant %d k=%d status %v", variant, k, r.status)
			testing.expect_value(t, r.count, 0)
			post, _ := view_of(&s)
			testing.expectf(t, views_equal(&pre, &post), "variant %d k=%d state changed", variant, k)
			post_addrs := backing_addrs(&s)
			testing.expect_value(t, len(post_addrs), len(pre_addrs))
			for i in 0 ..< min(len(post_addrs), len(pre_addrs)) {
				testing.expectf(t, post_addrs[i] == pre_addrs[i], "variant %d k=%d backing %d moved", variant, k, i)
			}
			testing.expect_value(t, f.live, pre_live) // no outstanding block from the failed attempt
			testing.expect_value(t, s.epoch, pre_epoch)
			check_invariants(t, &s)
			// A cursor made before the failure continues.
			if span, ok := cursor_next(&cur); ok {
				testing.expect_value(t, span.index, expected_index)
				expected_index += 1
			} else {
				testing.expect(t, expected_index >= u64(len(pre.cols)))
			}
		}
		testing.expectf(t, reached, "variant %d never succeeded", variant)
		// The retry equals an unfaulted run of the same scenario.
		got, _ := view_of(&s)
		f2: Fault
		s2: Strip
		cmd2 := fail_setup(t, &s2, &f2, variant)
		apply(&s2, cmd2, V)
		want, _ := view_of(&s2)
		testing.expectf(t, views_equal(&got, &want), "variant %d: retry differs", variant)
		check_invariants(t, &s)
		release(&s)
		release(&s2)
		testing.expect_value(t, f.live, 0)
		testing.expect_value(t, f2.live, 0)
	}
}

@(test)
test_release_after_partial_failure_and_retained_results :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	// Fail the second allocation of the first insertion (outer buffer): the
	// ids buffer must be freed again.
	fault_reset(&f, 1)
	r := apply(&s, cmd_insert_column_after(1, fixed_width(5)), 100)
	testing.expect_value(t, r.status, Status.Out_Of_Memory)
	testing.expect_value(t, f.live, 0)
	snap, _ := snapshot(&s)
	testing.expect_value(t, snap.columns, 0)
	release(&s)
	testing.expect_value(t, f.live, 0)

	new_strip(&s, &f)
	r = must(t, &s, cmd_insert_column_after(4, fixed_width(5)), 100)
	release(&s)
	// Results are plain values and survive release and reuse.
	expect_events(t, r, {ev_layout(), ev_focus(0, true, 4)}, "retained")
	testing.expect_value(t, len(result_events(&r)), 2)
	testing.expect_value(t, f.live, 0)
}

@(test)
test_non_growing_commands_do_not_call_the_allocator :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	for id in u64(0) ..< 6 {
		ins(t, &s, id, 100, 300)
	}
	must(t, &s, cmd_focus_column(1), 300)
	must(t, &s, cmd_consume_right_into_focused(), 300)
	must(t, &s, cmd_consume_right_into_focused(), 300)
	fault_reset(&f, -1)
	cmds := []Command {
		cmd_focus_step(-1),
		cmd_focus_step(2),
		cmd_focus_column(1),
		cmd_focus_pane_step(1),
		cmd_focus_pane_step(-9),
		cmd_swap_columns(true),
		cmd_swap_columns(false),
		cmd_cycle_width_preset(),
		cmd_toggle_maximize(),
		cmd_toggle_maximize(),
		cmd_set_center_mode(.Always),
		cmd_set_center_mode(.On_Overflow),
		cmd_toggle_overview(33),
		cmd_toggle_overview(33),
		cmd_set_camera_x(120),
		cmd_open_adjacent(0, fixed_width(1)), // present: focus only
		cmd_close_pane(2), // shrinking
		cmd_close_pane(0),
		cmd_close_pane(404), // missing
		cmd_insert_column_after(3, fixed_width(1)), // duplicate: rejected
	}
	for c in cmds {
		apply(&s, c, 300)
	}
	testing.expect_value(t, f.calls, 0)
	check_invariants(t, &s)
}

@(test)
test_capacity_overflow_is_atomic :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	ins(t, &s, 1, 100, 1000)
	ins(t, &s, 2, 100, 1000)
	s.limit_columns = 2
	before, _ := view_of(&s)
	addrs := backing_addrs(&s)
	fault_reset(&f, -1)
	for c in ([]Command{cmd_insert_column_after(3, fixed_width(1)), cmd_open_adjacent(3, fixed_width(1))}) {
		r := apply(&s, c, 1000)
		testing.expect_value(t, r.status, Status.Capacity_Overflow)
		testing.expect_value(t, r.count, 0)
	}
	// Rejected inserts allocate nothing and leave view and backing intact.
	testing.expect_value(t, f.calls, 0)
	post, _ := view_of(&s)
	testing.expect(t, views_equal(&before, &post))
	now := backing_addrs(&s)
	testing.expect_value(t, len(now), len(addrs))
	for i in 0 ..< min(len(now), len(addrs)) {
		testing.expect(t, now[i] == addrs[i])
	}
	// Expel is limited by the column count too.
	must(t, &s, cmd_focus_column(0), 1000)
	must(t, &s, cmd_consume_right_into_focused(), 1000)
	s.limit_columns = 1
	mid, _ := view_of(&s)
	r := apply(&s, cmd_expel_active_from_focused(), 1000)
	testing.expect_value(t, r.status, Status.Capacity_Overflow)
	after, _ := view_of(&s)
	testing.expect(t, views_equal(&mid, &after))
	// Stack limit blocks consume before the donor is touched.
	s.limit_columns = max(int) / size_of(Stack)
	ins(t, &s, 9, 100, 1000)
	must(t, &s, cmd_focus_column(0), 1000)
	s.limit_stack = 2
	mid, _ = view_of(&s)
	r = apply(&s, cmd_consume_right_into_focused(), 1000)
	testing.expect_value(t, r.status, Status.Capacity_Overflow)
	after, _ = view_of(&s)
	testing.expect(t, views_equal(&mid, &after))
	check_invariants(t, &s)
}

@(test)
test_next_capacity :: proc(t: ^testing.T) {
	n, ok := next_capacity(0, 1, 100)
	testing.expect(t, ok && n == 4)
	n, ok = next_capacity(4, 5, 100)
	testing.expect(t, ok && n == 8)
	n, ok = next_capacity(60, 61, 100)
	testing.expect(t, ok && n == 100) // clamped to the limit
	_, ok = next_capacity(100, 101, 100)
	testing.expect(t, !ok)
	n, ok = next_capacity(max(int) / 2 + 1, max(int) / 2 + 2, max(int))
	testing.expect(t, ok && n == max(int)) // doubling would overflow
	n, ok = next_capacity(0, 1, 2)
	testing.expect(t, ok && n == 2)
}
