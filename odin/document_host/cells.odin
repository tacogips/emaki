package document_host

// A visual line of a table cell, relative to the containing row's top.
// Stops indexes the containing row's stops; gap marks prefixes and separators.
Row_Cell :: struct {
	x0, x1, y, h: f64,
	start, end: uint,
	stops: [2]int,
	gap: bool,
}

@(private)
cells_valid :: proc(row: Row, body: string) -> bool {
	if len(row.cells) == 0 {return true}
	end, stop := row.start, 0
	previous: Row_Cell
	for cell, i in row.cells {
		if cell.start != end || cell.end <= end || cell.end > row.end ||
		   !on_boundary(body, cell.end) || cell.stops[0] != stop ||
		   cell.stops[1] <= stop || cell.stops[1] > len(row.stops) ||
		   !(cell.y >= 0 && cell.h > 0 && cell.y + cell.h <= row.h && cell.x1 > cell.x0) {return false}
		if _, ok := lattice_key(cell.x0); !ok {return false}
		if _, ok := lattice_key(cell.x1); !ok {return false}
		if i > 0 {
			same := cell.x0 == previous.x0 && cell.x1 == previous.x1
			if same && cell.y < previous.y + previous.h || !same && cell.x0 < previous.x1 {return false}
		}
		for st in row.stops[stop:cell.stops[1]] {
			if st.byte < cell.start || st.byte > cell.end {return false}
		}
		end, stop, previous = cell.end, cell.stops[1], cell
	}
	return end == row.end && stop == len(row.stops)
}

@(private)
row_cells :: proc(s: ^State, row: int) -> []Row_Cell {
	r := s.layout.rows[row].cells
	return s.layout.cells[r[0]:r[1]]
}

@(private)
cell_distance :: proc(x, lo, hi: f64) -> f64 {
	return max(lo - x, x - hi, 0)
}

@(private)
cell_at :: proc(cells: []Row_Cell, x, y: f64) -> int {
	best := -1
	near_x, near_y: f64
	for cell, i in cells {
		dx := cell_distance(x, cell.x0, cell.x1)
		dy := cell_distance(y, cell.y, cell.y + cell.h)
		if best < 0 || dx < near_x || dx == near_x && dy < near_y {
			best, near_x, near_y = i, dx, dy
		}
	}
	return best
}

@(private)
cell_of_byte :: proc(cells: []Row_Cell, b: uint) -> int {
	best := -1
	for cell, i in cells {
		if cell.start > b {break}
		if b <= cell.end && (best < 0 || cells[best].gap || !cell.gap) {best = i}
	}
	return best
}

@(private)
stops_at_byte :: proc(s: ^State, row: int, b: uint) -> []Stop {
	stops := row_stops(s, s.layout.rows[row])
	cells := row_cells(s, row)
	if i := cell_of_byte(cells, b); i >= 0 {
		part := cells[i].stops
		return stops[part[0]:part[1]]
	}
	return stops
}

@(private)
enter_cell :: proc(cells: []Row_Cell, x: f64, down: bool) -> int {
	best := -1
	nearest: f64
	for cell, i in cells {
		if cell.gap {continue}
		distance := cell_distance(x, cell.x0, cell.x1)
		if best < 0 || distance < nearest || distance == nearest && !down &&
		   cell.x0 == cells[best].x0 && cell.x1 == cells[best].x1 {
			best, nearest = i, distance
		}
	}
	return best
}

@(private)
grid_vertical :: proc(s: ^State, start_row: int, head: uint, down: bool, count: u32) -> uint {
	row := start_row
	cells := row_cells(s, row)
	cell := cell_of_byte(cells, head)
	step := 1 if down else -1
	limit := u64(len(s.layout.rows)) + u64(len(s.layout.cells))
	for _ in 0 ..< min(u64(max(count, 1)), limit) {
		next := cell + step
		if cell >= 0 && !cells[cell].gap && next >= 0 && next < len(cells) &&
		   cells[cell].x0 == cells[next].x0 && cells[cell].x1 == cells[next].x1 {
			cell = next
			continue
		}
		if row + step < 0 || row + step >= len(s.layout.rows) {
			stops := row_stops(s, s.layout.rows[row])
			if cell >= 0 {stops = stops[cells[cell].stops[0]:cells[cell].stops[1]]}
			return edge_stop(stops, down)
		}
		row += step
		cells = row_cells(s, row)
		cell = enter_cell(cells, s.pref_x, down)
	}
	stops := row_stops(s, s.layout.rows[row])
	if cell >= 0 {stops = stops[cells[cell].stops[0]:cells[cell].stops[1]]}
	if i, ok := choose_stop(stops, s.pref_x); ok {return stops[i].byte}
	return s.layout.rows[row].start
}

@(private)
edge_stop :: proc(stops: []Stop, end: bool) -> uint {
	head := stops[0].byte
	for st in stops[1:] {
		head = max(head, st.byte) if end else min(head, st.byte)
	}
	return head
}
