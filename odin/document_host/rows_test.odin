#+test
package document_host

import "core:testing"

import dv "../document_view"

// Body "abcdef\nxy\nklmnop": rows own bytes [0,6], [7,9], [10,16]; byte i of a row sits at
// x = 10 * (i - start).
ROWS_BODY :: "abcdef\nxy\nklmnop"

@(test)
stop_count_rejects_overflow :: proc(t: ^testing.T) {
	n, ok := add_stop_count(max(int) - 1, 1)
	testing.expect(t, ok)
	testing.expect_value(t, n, max(int))
	_, ok = add_stop_count(max(int), 1)
	testing.expect(t, !ok)
	_, ok = add_stop_count(-1, 1)
	testing.expect(t, !ok)
}

@(test)
stop_count_boundary_matrix :: proc(t: ^testing.T) {
	// Explicit expectations exercise both operands and the exact limit without
	// constructing impossible slices or overflowing the test's own arithmetic.
	cases := []struct {total, count, result: int, ok: bool} {
		{0, 0, 0, true},
		{0, max(int), max(int), true},
		{max(int), 0, max(int), true},
		{max(int) - 2, 2, max(int), true},
		{max(int) - 2, 3, 0, false},
		{1, max(int), 0, false},
		{0, -1, 0, false},
		{-1, 0, 0, false},
		{-1, -1, 0, false},
	}
	for c in cases {
		result, ok := add_stop_count(c.total, c.count)
		testing.expect_value(t, ok, c.ok)
		testing.expect_value(t, result, c.result)
	}
}

make_stops :: proc(start, end: uint, out: []Stop) -> []Stop {
	n := int(end - start) + 1
	for i in 0 ..< n {
		out[i] = Stop{byte = start + uint(i), x = f64(i) * 10, ordinal = u32(i)}
	}
	return out[:n]
}

install_three :: proc(t: ^testing.T, h: ^Host) {
	a, b, c: [8]Stop
	rows := []Row {
		{y = 0, h = 20, start = 0, end = 6, stops = make_stops(0, 6, a[:])},
		{y = 20, h = 20, start = 7, end = 9, stops = make_stops(7, 9, b[:])},
		{y = 40, h = 20, start = 10, end = 16, stops = make_stops(10, 16, c[:])},
	}
	testing.expect_value(t, install_rows(h, rows), Error.None)
}

down :: proc(h: ^Host) -> Result {
	return dispatch(h, Key_Input{special = .Down})
}

@(test)
vertical_goal_uses_stable_primary_stop :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "ab\ncd")
	defer host_destroy(&h)
	first := []Stop{
		{byte = 0, x = 0},
		{byte = 1, x = 30, ordinal = 9},
		{byte = 1, x = 20, secondary = true, ordinal = 0},
		{byte = 1, x = 10, ordinal = 2},
		{byte = 2, x = 40},
	}
	second := []Stop{{byte = 3, x = 0}, {byte = 4, x = 10}, {byte = 5, x = 30}}
	rows := []Row{
		{y = 0, h = 20, start = 0, end = 2, stops = first},
		{y = 20, h = 20, start = 3, end = 5, stops = second},
	}
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	testing.expect_value(t, set_selection16(&h, Range16{1, 0}, false).err, Error.None)
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(4))
	// Reordering the same stops must not change the chosen primary position.
	first[1], first[3] = first[3], first[1]
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	testing.expect_value(t, set_selection16(&h, Range16{1, 0}, false).err, Error.None)
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(4))
}

@(test)
vertical_goal_uses_lowest_ordinal_when_only_secondary_stops_exist :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "ab\ncd")
	defer host_destroy(&h)
	first := []Stop{{byte = 0, x = 0}, {byte = 1, x = 10}, {byte = 2, x = 30}}
	second := []Stop{
		{byte = 3, x = 0},
		{byte = 4, x = 30, secondary = true, ordinal = 8},
		{byte = 4, x = 10, secondary = true, ordinal = 2},
		{byte = 5, x = 40},
	}
	rows := []Row{
		{y = 0, h = 20, start = 0, end = 2, stops = first},
		{y = 20, h = 20, start = 3, end = 5, stops = second},
	}
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	testing.expect_value(t, set_selection16(&h, Range16{4, 0}, false).err, Error.None)
	testing.expect_value(t, dispatch(&h, Key_Input{special = .Up}).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(1))
	second[1], second[2] = second[2], second[1]
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	testing.expect_value(t, set_selection16(&h, Range16{4, 0}, false).err, Error.None)
	testing.expect_value(t, dispatch(&h, Key_Input{special = .Up}).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(1))
}

@(test)
platform_selection_resets_vertical_goal :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	pointer(&h, .Down, 50, 5)
	pointer(&h, .Up, 50, 5)
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(9))
	// The middle row's x=10 becomes the new goal, replacing x=50.
	testing.expect_value(t, set_selection16(&h, Range16{8, 0}, false).err, Error.None)
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(11))
}

// An unchanged platform selection still interrupts consecutive vertical moves.
@(test)
unchanged_platform_selection_resets_vertical_goal :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	testing.expect_value(t, pointer(&h, .Down, 50, 5).err, Error.None)
	testing.expect_value(t, pointer(&h, .Up, 50, 5).err, Error.None)
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(9))
	r := dispatch(&h, Platform_Selection{range = Range16{9, 0}})
	testing.expect_value(t, r.err, Error.None)
	testing.expect(t, !r.selection_changed)
	testing.expect_value(t, down(&h).err, Error.None)
	// The middle row's clamped x=20 replaces the old x=50.
	testing.expect_value(t, head_of(&h), uint(12))
}

@(test)
drag_after_vertical_move_resets_goal :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	pointer(&h, .Down, 50, 5)
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, pointer(&h, .Drag, 10, 25).err, Error.None)
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(11))
}

@(test)
installed_rows_and_stops_are_owned_copies :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "ab")
	defer host_destroy(&h)
	stops := []Stop{{byte = 0, x = 0}, {byte = 1, x = 10}, {byte = 2, x = 20}}
	rows := []Row{{y = 0, h = 10, start = 0, end = 2, stops = stops}}
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	// The caller can reuse both borrowed buffers immediately after installation.
	stops[1] = Stop{byte = 2, x = 100}
	rows[0].y = 100
	at, err := hit(&h, 10, 5)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, at, uint(1))
}

@(test)
invalid_pointer_release_cancels_capture :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	pointer(&h, .Down, 10, 5)
	testing.expect_value(t, pointer(&h, .Up, 1e300, 5).err, Error.Invalid_Data)
	before, _ := snapshot(&h)
	pointer(&h, .Drag, 50, 5)
	after, _ := snapshot(&h)
	testing.expect_value(t, after.selection, before.selection)
}

// A rejected release ends only the old gesture; it must not disable a later one.
@(test)
invalid_release_y_cancels_capture_and_next_down_recovers :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	testing.expect_value(t, pointer(&h, .Down, 10, 5).err, Error.None)
	testing.expect_value(t, pointer(&h, .Drag, 20, 5).err, Error.None)
	before, _ := snapshot(&h)
	testing.expect_value(t, pointer(&h, .Up, 10, 1e300).err, Error.Invalid_Data)
	testing.expect_value(t, pointer(&h, .Drag, 30, 45).err, Error.None)
	after, _ := snapshot(&h)
	testing.expect_value(t, after.selection, before.selection)
	testing.expect_value(t, pointer(&h, .Down, 20, 25).err, Error.None)
	testing.expect_value(t, pointer(&h, .Up, 30, 45).err, Error.None)
	after, _ = snapshot(&h)
	testing.expect_value(t, after.selection.anchor, uint(9))
	testing.expect_value(t, after.selection.head, uint(13))
}

// Force the stale-epoch branch without replacing the source, then restore the
// layout to observe whether the release actually discarded capture.
@(test)
stale_release_cancels_capture_after_layout_is_restored :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	testing.expect_value(t, pointer(&h, .Down, 10, 5).err, Error.None)
	before, _ := snapshot(&h)
	h.s.layout.epoch = h.s.epoch + 1
	r := pointer(&h, .Up, 20, 45)
	testing.expect_value(t, r.err, Error.Needs_Layout)
	testing.expect(t, r.needs_layout)
	h.s.layout.epoch = h.s.epoch
	testing.expect_value(t, pointer(&h, .Drag, 30, 45).err, Error.None)
	after, _ := snapshot(&h)
	testing.expect_value(t, after.selection, before.selection)
}

@(test)
blur_and_escape_cancel_pointer_capture :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	for blur in ([2]bool{true, false}) {
		pointer(&h, .Down, 10, 5)
		pointer(&h, .Drag, 20, 5)
		if blur {
			dispatch(&h, Focus(false))
		} else {
			dispatch(&h, Key_Input{special = .Escape})
		}
		before, _ := snapshot(&h)
		pointer(&h, .Drag, 50, 45)
		pointer(&h, .Up, 50, 45)
		after, _ := snapshot(&h)
		testing.expect_value(t, after.selection, before.selection)
	}
}

@(test)
empty_row_requires_a_stop_and_rejection_preserves_layout :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "")
	defer host_destroy(&h)
	stops := []Stop{{byte = 0, x = 12}}
	good := []Row{{y = 0, h = 20, start = 0, end = 0, stops = stops}}
	testing.expect_value(t, install_rows(&h, good), Error.None)
	bad := []Row{{y = 100, h = 20, start = 0, end = 0}}
	testing.expect_value(t, install_rows(&h, bad), Error.Invalid_Data)
	at, err := hit(&h, 12, 5)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, at, uint(0))
}

@(test)
rounded_away_row_height_is_rejected_without_replacing_layout :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "")
	defer host_destroy(&h)
	stops := []Stop{{byte = 0, x = 0}}
	good := []Row{{y = 0, h = 20, start = 0, end = 0, stops = stops}}
	testing.expect_value(t, install_rows(&h, good), Error.None)
	// At this magnitude 0.000001 is smaller than an f64 spacing, even
	// though both the top and rounded bottom satisfy the lattice bounds.
	bad := []Row{{y = 1000000000, h = 0.000001 / 1000, start = 0, end = 0, stops = stops}}
	testing.expect_value(t, install_rows(&h, bad), Error.Invalid_Data)
	at, err := hit(&h, 0, 5)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, at, uint(0))
}

@(test)
rounded_away_later_row_preserves_all_previous_rows :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	a, b: [17]Stop
	rows := []Row {
		{y = 0, h = 20, start = 0, end = 6, stops = make_stops(0, 6, a[:])},
		{y = 1000000000, h = 0.000000001, start = 7, end = 16, stops = make_stops(7, 16, b[:])},
	}
	testing.expect_value(t, install_rows(&h, rows), Error.Invalid_Data)
	// Probe both ends of the previously installed layout after a late failure.
	first, first_err := hit(&h, 40, 5)
	last, last_err := hit(&h, 20, 45)
	testing.expect_value(t, first_err, Error.None)
	testing.expect_value(t, last_err, Error.None)
	testing.expect_value(t, first, uint(4))
	testing.expect_value(t, last, uint(12))
}

@(test)
nonempty_row_without_stops_preserves_previous_layout :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	bad := []Row{{y = 0, h = 20, start = 0, end = uint(len(ROWS_BODY))}}
	testing.expect_value(t, install_rows(&h, bad), Error.Invalid_Data)
	at, err := hit(&h, 40, 5)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, at, uint(4))
}

@(test)
rows_reject_skipped_text_and_preserve_layout :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	a, b: [17]Stop
	bad := []Row {
		{y = 0, h = 20, start = 0, end = 2, stops = make_stops(0, 2, a[:])},
		{y = 20, h = 20, start = 3, end = 16, stops = make_stops(3, 16, b[:])},
	}
	testing.expect_value(t, install_rows(&h, bad), Error.Invalid_Data)
	at, err := hit(&h, 40, 5)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, at, uint(4))
}

@(test)
row_coverage_allows_wrap_and_one_lf_only :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "ab\n\ncd")
	defer host_destroy(&h)
	a, b, c, d: [4]Stop
	good := []Row {
		{y = 0, h = 10, start = 0, end = 1, stops = make_stops(0, 1, a[:])},
		{y = 10, h = 10, start = 1, end = 2, stops = make_stops(1, 2, b[:])},
		{y = 20, h = 10, start = 3, end = 3, stops = make_stops(3, 3, c[:])},
		{y = 30, h = 10, start = 4, end = 6, stops = make_stops(4, 6, d[:])},
	}
	testing.expect_value(t, install_rows(&h, good), Error.None)
	// Skipping both separators would erase the empty logical line.
	bad := []Row {good[0], good[1], good[3]}
	testing.expect_value(t, install_rows(&h, bad), Error.Invalid_Data)
	at, err := hit(&h, 0, 25)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, at, uint(3))
}

@(test)
row_lookup_uses_later_wrap_and_keeps_separator_on_previous_row :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "ab\n\ncd")
	defer host_destroy(&h)
	a, b, c, d: [4]Stop
	rows := []Row {
		{y = 0, h = 10, start = 0, end = 1, stops = make_stops(0, 1, a[:])},
		{y = 10, h = 10, start = 1, end = 2, stops = make_stops(1, 2, b[:])},
		{y = 20, h = 10, start = 3, end = 3, stops = make_stops(3, 3, c[:])},
		{y = 30, h = 10, start = 4, end = 6, stops = make_stops(4, 6, d[:])},
	}
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	probes := []struct {byte: uint, row: int} {
		{0, 0}, {1, 1}, {2, 1}, {3, 2}, {4, 3}, {6, 3},
	}
	for probe in probes {
		testing.expect_value(t, row_of_byte(h.s, probe.byte), probe.row)
	}
}

@(test)
row_lookup_matches_linear_ownership_with_repeated_boundaries :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "ab\n\ncd")
	defer host_destroy(&h)
	a, b, c, d, e, f: [4]Stop
	rows := []Row {
		{y = 0, h = 10, start = 0, end = 0, stops = make_stops(0, 0, a[:])},
		{y = 10, h = 10, start = 0, end = 1, stops = make_stops(0, 1, b[:])},
		{y = 20, h = 10, start = 1, end = 2, stops = make_stops(1, 2, c[:])},
		{y = 30, h = 10, start = 3, end = 3, stops = make_stops(3, 3, d[:])},
		{y = 40, h = 10, start = 3, end = 3, stops = make_stops(3, 3, e[:])},
		{y = 50, h = 10, start = 4, end = 6, stops = make_stops(4, 6, f[:])},
	}
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	// Independent linear ownership rule: the last start at or before the byte
	// owns it. Include every byte, EOF, and a value beyond EOF.
	for byte in uint(0) ..= uint(7) {
		want := 0
		for row, i in rows {
			if row.start <= byte {
				want = i
			}
		}
		testing.expect_value(t, row_of_byte(h.s, byte), want)
	}
}

up :: proc(h: ^Host) -> Result {
	return dispatch(h, Key_Input{special = .Up})
}

@(test)
row_lookup_assigns_trailing_empty_line_to_eof :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "a\n")
	defer host_destroy(&h)
	a, b: [3]Stop
	rows := []Row {
		{y = 0, h = 10, start = 0, end = 1, stops = make_stops(0, 1, a[:])},
		{y = 10, h = 10, start = 2, end = 2, stops = make_stops(2, 2, b[:])},
	}
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	testing.expect_value(t, row_of_byte(h.s, 0), 0)
	testing.expect_value(t, row_of_byte(h.s, 1), 0) // LF belongs to the preceding row
	testing.expect_value(t, row_of_byte(h.s, 2), 1) // EOF belongs to the empty row
	testing.expect_value(t, row_of_byte(h.s, 3), 1)
}

@(test)
hit_testing_uses_rows_and_clamps :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	_, err := hit(&h, 0, 0)
	testing.expect_value(t, err, Error.Needs_Layout)
	install_three(t, &h)
	b, e := hit(&h, 44, 5)
	testing.expect_value(t, e, Error.None)
	testing.expect_value(t, b, uint(4))
	b, _ = hit(&h, 12, 25)
	testing.expect_value(t, b, uint(8))
	b, _ = hit(&h, 1000, 1000) // below and right clamps to the last stop
	testing.expect_value(t, b, uint(16))
	b, _ = hit(&h, -50, -50)
	testing.expect_value(t, b, uint(0))
}

@(test)
hit_in_row_gap_chooses_nearest_with_earlier_tie :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	a, b, c: [8]Stop
	rows := []Row {
		{y = 0, h = 10, start = 0, end = 6, stops = make_stops(0, 6, a[:])},
		{y = 20, h = 10, start = 7, end = 9, stops = make_stops(7, 9, b[:])},
		{y = 30, h = 10, start = 10, end = 16, stops = make_stops(10, 16, c[:])},
	}
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	probes := []struct{y: f64, want: uint}{{10, 0}, {14, 0}, {15, 0}, {16, 7}, {20, 7}, {30, 10}}
	for probe in probes {
		b, err := hit(&h, 0, probe.y)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, b, probe.want)
	}
}

@(test)
vertical_navigation_keeps_preferred_x :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	r0 := down(&h)
	testing.expect_value(t, r0.err, Error.Needs_Layout)
	install_three(t, &h)
	testing.expect_value(t, pointer(&h, .Down, 50, 5).err, Error.None)
	testing.expect_value(t, pointer(&h, .Up, 50, 5).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(5))
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(9)) // short row clamps to its last stop
	// Events without capture must not interrupt the vertical motion goal.
	pointer(&h, .Drag, 0, 25)
	pointer(&h, .Up, 0, 25)
	testing.expect_value(t, head_of(&h), uint(9))
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(15)) // x = 50 again
	testing.expect_value(t, up(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(9))
	testing.expect_value(t, up(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(5))
	// A horizontal move forgets the preferred x.
	press(&h, 'l')
	testing.expect_value(t, head_of(&h), uint(6))
	down(&h)
	testing.expect_value(t, head_of(&h), uint(9))
	down(&h)
	testing.expect_value(t, head_of(&h), uint(16)) // preferred x stays 60 from the horizontal move
}

@(test)
vertical_count_clamps_to_available_rows :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	s := h.s
	testing.expect_value(t, vertical(s, true, false, max(u32)).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(10))
	testing.expect_value(t, vertical(s, false, false, max(u32)).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(0))
}

@(test)
home_uses_first_caret_stop_not_row_boundary :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "abcd")
	defer host_destroy(&h)
	stops := []Stop{{byte = 3, x = 20}, {byte = 1, x = 0}, {byte = 4, x = 30}}
	testing.expect_value(t, install_rows(&h, []Row{{y = 0, h = 20, start = 0, end = 4, stops = stops}}), Error.None)
	pointer(&h, .Down, 30, 5)
	dispatch(&h, Key_Input{special = .Home})
	testing.expect_value(t, head_of(&h), uint(1))
}

@(test)
vertical_at_document_edge_uses_shaped_stops :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "abcd")
	defer host_destroy(&h)
	stops := []Stop{{byte = 3, x = 20}, {byte = 1, x = 0}, {byte = 2, x = 10}}
	testing.expect_value(t, install_rows(&h, []Row{{y = 0, h = 20, start = 0, end = 4, stops = stops}}), Error.None)
	pointer(&h, .Down, 10, 5)
	testing.expect_value(t, up(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(1))
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(3))
}

@(test)
vertical_edge_extension_preserves_anchor_and_preferred_x :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "abcd\nefgh")
	defer host_destroy(&h)
	a := []Stop{{byte = 3, x = 30}, {byte = 1, x = 10}, {byte = 2, x = 20}}
	b := []Stop{{byte = 8, x = 30}, {byte = 6, x = 10}, {byte = 7, x = 20}}
	rows := []Row {
		{y = 0, h = 20, start = 0, end = 4, stops = a},
		{y = 20, h = 20, start = 5, end = 9, stops = b},
	}
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	pointer(&h, .Down, 20, 5)
	pointer(&h, .Up, 20, 5)
	testing.expect_value(t, dispatch(&h, Key_Input{special = .Up, shift = true}).err, Error.None)
	s, _ := snapshot(&h)
	testing.expect_value(t, s.selection.anchor, uint(2))
	testing.expect_value(t, s.selection.head, uint(1))
	// The edge clamp must not replace the original x=20 goal with x=10.
	testing.expect_value(t, dispatch(&h, Key_Input{special = .Down, shift = true}).err, Error.None)
	s, _ = snapshot(&h)
	testing.expect_value(t, s.selection.anchor, uint(2))
	testing.expect_value(t, s.selection.head, uint(7))
	testing.expect_value(t, dispatch(&h, Key_Input{special = .Down, shift = true}).err, Error.None)
	s, _ = snapshot(&h)
	testing.expect_value(t, s.selection.anchor, uint(2))
	testing.expect_value(t, s.selection.head, uint(8))
	testing.expect_value(t, dispatch(&h, Key_Input{special = .Up, shift = true}).err, Error.None)
	s, _ = snapshot(&h)
	testing.expect_value(t, s.selection.anchor, uint(2))
	testing.expect_value(t, s.selection.head, uint(2))
}

@(test)
vim_jk_home_end_and_shift_extend :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	press(&h, 'j')
	testing.expect_value(t, head_of(&h), uint(7))
	press(&h, 'k')
	testing.expect_value(t, head_of(&h), uint(0))
	dispatch(&h, Key_Input{special = .End})
	testing.expect_value(t, head_of(&h), uint(6))
	dispatch(&h, Key_Input{special = .Home})
	testing.expect_value(t, head_of(&h), uint(0))
	dispatch(&h, Key_Input{special = .Down, shift = true})
	s, _ := snapshot(&h)
	testing.expect_value(t, s.selection.anchor, uint(0))
	testing.expect_value(t, s.selection.head, uint(7))
	text, _ := selected_text(&h)
	testing.expect_value(t, text, "abcdef\n")
}

@(test)
invalid_pointer_phase_is_rejected_without_changing_capture :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	pointer(&h, .Down, 10, 5)
	before, _ := snapshot(&h)
	r := pointer(&h, Pointer_Phase(255), 40, 45)
	testing.expect_value(t, r.err, Error.Invalid_Data)
	after, _ := snapshot(&h)
	testing.expect_value(t, after.selection, before.selection)
	// The rejected event must not terminate the existing capture.
	pointer(&h, .Drag, 20, 45)
	after, _ = snapshot(&h)
	testing.expect_value(t, after.selection.anchor, uint(1))
	testing.expect_value(t, after.selection.head, uint(12))
}

@(test)
invalid_pointer_phase_preserves_vertical_goal_without_capture :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	pointer(&h, .Down, 50, 5)
	pointer(&h, .Up, 50, 5)
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(9))
	before, _ := snapshot(&h)
	for phase in ([2]Pointer_Phase{Pointer_Phase(3), Pointer_Phase(255)}) {
		r := pointer(&h, phase, 0, 45)
		testing.expect_value(t, r.err, Error.Invalid_Data)
		after, _ := snapshot(&h)
		testing.expect_value(t, after.selection, before.selection)
	}
	// The short middle row clamped x=50; the rejected events must not
	// replace that goal with the middle row's x=20.
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(15))
	// Rejection while idle must not silently begin a capture either.
	pointer(&h, .Drag, 0, 5)
	testing.expect_value(t, head_of(&h), uint(15))
}

@(test)
drag_extends_from_anchor_and_stale_layout_is_refused :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	pointer(&h, .Down, 10, 5)
	pointer(&h, .Drag, 20, 45)
	pointer(&h, .Up, 30, 45)
	s, _ := snapshot(&h)
	testing.expect_value(t, s.selection.anchor, uint(1))
	testing.expect_value(t, s.selection.head, uint(13))
	// A move after Up is not a drag.
	before := s.selection
	pointer(&h, .Drag, 0, 0)
	s, _ = snapshot(&h)
	testing.expect_value(t, s.selection, before)
	// Replacing the source retires the rows.
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "new"}).err, Error.None)
	_, err := hit(&h, 0, 0)
	testing.expect_value(t, err, Error.Needs_Layout)
	testing.expect_value(t, pointer(&h, .Down, 0, 0).err, Error.Needs_Layout)
}

@(test)
install_rows_rejects_bad_geometry_and_keeps_old :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, ROWS_BODY)
	defer host_destroy(&h)
	install_three(t, &h)
	big: [17]Stop
	all := make_stops(0, 16, big[:])
	testing.expect_value(t, install_rows(&h, nil), Error.Invalid_Data)
	testing.expect_value(t, install_rows(&h, []Row{{y = 0, h = 0, start = 0, end = 16, stops = all}}), Error.Invalid_Data)
	testing.expect_value(t, install_rows(&h, []Row{{y = 0, h = 10, start = 0, end = 15, stops = all[:15]}}), Error.Invalid_Data)
	testing.expect_value(t, install_rows(&h, []Row{{y = 0, h = 10, start = 1, end = 16, stops = all[1:]}}), Error.Invalid_Data)
	bad := []Stop{{byte = 99, x = 0}}
	testing.expect_value(t, install_rows(&h, []Row{{y = 0, h = 10, start = 0, end = 16, stops = bad}}), Error.Invalid_Data)
	b, e := hit(&h, 0, 25) // the earlier layout still answers
	testing.expect_value(t, e, Error.None)
	testing.expect_value(t, b, uint(7))
	testing.expect_value(t, install_rows(&h, []Row{{y = 0, h = 10, start = 0, end = 16, stops = all}}), Error.None)
}

@(test)
rows_reject_multibyte_interior_stops :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "あい")
	defer host_destroy(&h)
	bad := []Stop{{byte = 1, x = 0}}
	testing.expect_value(t, install_rows(&h, []Row{{y = 0, h = 10, start = 0, end = 6, stops = bad}}), Error.Invalid_Data)
	ok := []Stop{{byte = 0, x = 0}, {byte = 3, x = 10}, {byte = 6, x = 20}}
	testing.expect_value(t, install_rows(&h, []Row{{y = 0, h = 10, start = 0, end = 6, stops = ok}}), Error.None)
	b, _ := hit(&h, 11, 3)
	testing.expect_value(t, b, uint(3))
}

@(test)
vertical_goal_uses_preceding_cluster_stop :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "abcd\nefgh")
	defer host_destroy(&h)
	a := []Stop{{byte = 0, x = 0}, {byte = 1, x = 20}, {byte = 3, x = 40}, {byte = 4, x = 50}}
	b := []Stop{{byte = 5, x = 0}, {byte = 6, x = 20}, {byte = 7, x = 40}, {byte = 9, x = 50}}
	rows := []Row {
		{y = 0, h = 20, start = 0, end = 4, stops = a},
		{y = 20, h = 20, start = 5, end = 9, stops = b},
	}
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	testing.expect_value(t, set_selection16(&h, {2, 0}, false).err, Error.None)
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(6))
}

@(test)
vertical_goal_inside_cluster_prefers_nearest_preceding_primary :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "abcde\nfghij")
	defer host_destroy(&h)
	// Byte 3 has no stop. The closest preceding byte is 2; its primary
	// stop wins over a lower-ordinal secondary and the more distant byte 1.
	a := []Stop {
		{byte = 2, x = 70, secondary = true, ordinal = 0},
		{byte = 1, x = 80},
		{byte = 4, x = 90},
		{byte = 2, x = 20, ordinal = 5},
	}
	b := []Stop{{byte = 6, x = 0}, {byte = 7, x = 20}, {byte = 8, x = 70}, {byte = 9, x = 80}}
	rows := []Row {
		{y = 0, h = 20, start = 0, end = 5, stops = a},
		{y = 20, h = 20, start = 6, end = 11, stops = b},
	}
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	testing.expect_value(t, set_selection16(&h, {3, 0}, false).err, Error.None)
	testing.expect_value(t, down(&h).err, Error.None)
	testing.expect_value(t, head_of(&h), uint(7))
}
