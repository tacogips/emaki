#+test
package document_host

import "core:testing"

Grid_Fixture :: struct {
	host: Host,
	rec: Recorder,
	stops: [8]Stop,
	cells: [4]Row_Cell,
	rows: [2]Row,
}

grid_fixture :: proc(t: ^testing.T, f: ^Grid_Fixture) -> bool {
	open(t, &f.host, &f.rec, "a bcd\nzz")
	f.stops = {{byte = 0, x = 0}, {byte = 1, x = 5}, {byte = 1, x = 20},
		{byte = 2, x = 30}, {byte = 2, x = 40}, {byte = 4, x = 50}, {byte = 4, x = 40}, {byte = 5, x = 50}}
	f.cells = {{0, 20, 0, 20, 0, 1, {0, 2}, false}, {20, 40, 0, 20, 1, 2, {2, 4}, true},
		{40, 60, 0, 20, 2, 4, {4, 6}, false}, {40, 60, 20, 20, 4, 5, {6, 8}, false}}
	f.rows = {{y = 0, h = 40, start = 0, end = 5, stops = f.stops[:], cells = f.cells[:]},
		{y = 40, h = 20, start = 6, end = 8}}
	// lifetime: the caller's fixture owns the first row until installation. The
	// second row's stack stops are borrowed only during this call.
	last := [2]Stop{{byte = 6, x = 0}, {byte = 8, x = 50}}
	rows := f.rows
	rows[1].stops = last[:]
	return testing.expect_value(t, install_rows(&f.host, rows[:]), Error.None)
}

@(test)
a_tall_row_takes_clicks_in_its_cells :: proc(t: ^testing.T) {
	f: Grid_Fixture
	defer host_destroy(&f.host)
	if !grid_fixture(t, &f) {return}
	for c in ([3]struct{x, y: f64, byte: uint}{{4, 35, 1}, {41, 8, 2}, {41, 32, 4}}) {
		b, e := hit(&f.host, c.x, c.y)
		testing.expect(t, e == .None && b == c.byte)
	}
}

@(test)
up_and_down_stay_in_the_column :: proc(t: ^testing.T) {
	f: Grid_Fixture
	defer host_destroy(&f.host)
	if !grid_fixture(t, &f) {return}
	h := &f.host
	pointer(h, .Down, 41, 8)
	pointer(h, .Up, 41, 8)
	testing.expect_value(t, down(h).err, Error.None)
	now, _ := snapshot(h)
	testing.expect_value(t, now.selection.head, uint(4))
	testing.expect_value(t, down(h).err, Error.None)
	now, _ = snapshot(h)
	testing.expect_value(t, now.selection.head, uint(8))
	testing.expect_value(t, up(h).err, Error.None)
	now, _ = snapshot(h)
	testing.expect_value(t, now.selection.head, uint(4))
	testing.expect_value(t, vertical(h.s, true, false, max(u32)).err, Error.None)
	now, _ = snapshot(h)
	testing.expect_value(t, now.selection.head, uint(8))
}

@(test)
home_and_end_use_the_cell_line :: proc(t: ^testing.T) {
	f: Grid_Fixture
	defer host_destroy(&f.host)
	if !grid_fixture(t, &f) {return}
	h := &f.host
	pointer(h, .Down, 51, 32)
	pointer(h, .Up, 51, 32)
	testing.expect_value(t, row_edge(h.s, false, false).err, Error.None)
	now, _ := snapshot(h)
	testing.expect_value(t, now.selection.head, uint(4))
	testing.expect_value(t, row_edge(h.s, true, false).err, Error.None)
	now, _ = snapshot(h)
	testing.expect_value(t, now.selection.head, uint(5))
}

@(test)
bad_cells_keep_the_old_layout :: proc(t: ^testing.T) {
	f: Grid_Fixture
	defer host_destroy(&f.host)
	if !grid_fixture(t, &f) {return}
	last := [2]Stop{{byte = 6, x = 0}, {byte = 8, x = 50}}
	f.rows[1].stops = last[:]
	f.cells[3].y = 19
	testing.expect_value(t, install_rows(&f.host, f.rows[:]), Error.Invalid_Data)
	b, e := hit(&f.host, 41, 32)
	testing.expect(t, e == .None && b == 4)
}
