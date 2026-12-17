#+test
package document_host

import "core:testing"

import dv "../document_view"

// Body "abcdef\nxy\nklmnop": rows own bytes [0,6], [7,9], [10,16]; byte i of a row sits at
// x = 10 * (i - start).
ROWS_BODY :: "abcdef\nxy\nklmnop"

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

up :: proc(h: ^Host) -> Result {
	return dispatch(h, Key_Input{special = .Up})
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
