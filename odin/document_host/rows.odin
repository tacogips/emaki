package document_host

import "core:math"

import "../document"
import dv "../document_view"

// Visual row model. A layout consumer (rich_layout / text shaping) installs the rows it
// measured; the Host copies them, ties them to the source epoch, and answers hit tests and
// vertical navigation from that copy. Rows are in document coordinates (y grows downward).

Row :: struct {
	y, h:  f64,
	start: uint, // first byte of the row
	end:   uint, // one past the last byte of the row (the next row's start when wrapped)
	stops: []Stop, // caret stops inside [start, end]; borrowed during install_rows only
}

@(private)
Stored_Row :: struct {
	y, h:        f64,
	start, end:  uint,
	first, count: int, // slice of State.stops
}

@(private)
Layout :: struct {
	rows:  []Stored_Row,
	stops: []Stop,
	epoch: u64,
	ok:    bool,
}

@(private)
layout_free :: proc(s: ^State) {
	if s.layout.ok {
		delete(s.layout.rows, s.allocator)
		delete(s.layout.stops, s.allocator)
	}
	s.layout = {}
}

@(private)
on_boundary :: proc(body: string, b: uint) -> bool {
	return b == uint(len(body)) || (b < uint(len(body)) && (body[b] & 0xC0) != 0x80)
}

// The copied stop buffer must be representable before allocating or indexing it.
@(private)
add_stop_count :: proc(total, count: int) -> (int, bool) {
	if total < 0 || count < 0 || count > max(int) - total {
		return 0, false
	}
	return total + count, true
}

// install_rows validates and copies rows for the current source epoch. On any error the
// previous layout stays in place.
install_rows :: proc(h: ^Host, rows: []Row) -> Error {
	s, err := enter(h)
	if err != .None {
		return err
	}
	defer leave(s)
	body, ok := dv.text(&s.view)
	if !ok {
		return .Missing_Source
	}
	if len(rows) == 0 {
		return .Invalid_Data
	}
	total := 0
	prev_bottom := math.inf_f64(-1)
	prev_end: uint
	for r, i in rows {
		_, lok := lattice_key(r.y)
		_, hok := lattice_key(r.y + r.h)
		// A positive mathematical height can round away at large y. Such a
		// band has no representable interior and breaks bottom-based lookup.
		if !lok || !hok || !(r.h > 0) || !(r.y + r.h > r.y) || r.y < prev_bottom {
			return .Invalid_Data
		}
		if r.start > r.end || r.end > uint(len(body)) || !on_boundary(body, r.start) || !on_boundary(body, r.end) {
			return .Invalid_Data
		}
		// Every visual row needs a legal caret position for hit testing and navigation.
		if len(r.stops) == 0 {
			return .Invalid_Data
		}
		if i > 0 && r.start < prev_end {
			return .Invalid_Data
		}
		// Adjacent wraps share a boundary; logical lines may omit only the LF
		// separator. Otherwise an index could silently skip document content.
		if i > 0 && r.start > prev_end {
			if r.start - prev_end != 1 || body[prev_end] != '\n' {
				return .Invalid_Data
			}
		}
		if i == 0 && r.start != 0 {
			return .Invalid_Data
		}
		for st in r.stops {
			if _, kok := lattice_key(st.x); !kok || st.byte < r.start || st.byte > r.end || !on_boundary(body, st.byte) {
				return .Invalid_Data
			}
		}
		next_total, count_ok := add_stop_count(total, len(r.stops))
		if !count_ok {
			return .Overflow
		}
		total = next_total
		prev_bottom, prev_end = r.y + r.h, r.end
	}
	if rows[len(rows) - 1].end != uint(len(body)) {
		return .Invalid_Data
	}
	new_rows, e1 := make([]Stored_Row, len(rows), s.allocator)
	if e1 != nil {
		return .Out_Of_Memory
	}
	new_stops, e2 := make([]Stop, total, s.allocator)
	if e2 != nil {
		delete(new_rows, s.allocator)
		return .Out_Of_Memory
	}
	at := 0
	for r, i in rows {
		copy(new_stops[at:], r.stops)
		new_rows[i] = Stored_Row{r.y, r.h, r.start, r.end, at, len(r.stops)}
		at += len(r.stops)
	}
	layout_free(s)
	s.layout = Layout{new_rows, new_stops, s.epoch, true}
	s.pref_ok = false
	return .None
}

@(private)
layout_current :: proc(s: ^State) -> bool {
	return s.layout.ok && s.layout.epoch == s.epoch
}

@(private)
row_stops :: proc(s: ^State, r: Stored_Row) -> []Stop {
	return s.layout.stops[r.first:r.first + r.count]
}

// row_for_y maps a document y to a row, clamping above the first and below the last.
@(private)
row_for_y :: proc(s: ^State, y: f64) -> int {
	rows := s.layout.rows
	lo, hi := 0, len(rows)
	for lo < hi { // first row whose bottom is above y is skipped
		mid := lo + (hi - lo) / 2
		if rows[mid].y + rows[mid].h > y {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	if lo == len(rows) {
		return len(rows) - 1
	}
	// In a gap, use the closest band; equal distances favor the earlier row.
	if lo > 0 && y < rows[lo].y {
		previous_bottom := rows[lo - 1].y + rows[lo - 1].h
		if y - previous_bottom <= rows[lo].y - y {
			return lo - 1
		}
	}
	return lo
}

// row_of_byte finds the row that owns a caret byte. A wrap boundary belongs to the later row.
@(private)
row_of_byte :: proc(s: ^State, b: uint) -> int {
	rows := s.layout.rows
	// install_rows guarantees nondecreasing starts. Use an upper bound so
	// shared wrap boundaries still belong to the last matching row.
	lo, hi := 0, len(rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if rows[mid].start <= b {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return max(lo - 1, 0)
}

@(private)
stop_x :: proc(s: ^State, row: int, b: uint) -> (x: f64, ok: bool) {
	stops := row_stops(s, s.layout.rows[row])
	found := false
	best: Stop
	for st in stops {
		// A platform range may place the caret inside a shaped cluster. Use
		// the preceding legal stop, preserving the usual affinity tie break.
		if st.byte <= b && (!found || st.byte > best.byte ||
			(st.byte == best.byte && ((best.secondary && !st.secondary) ||
			(best.secondary == st.secondary && st.ordinal < best.ordinal)))) {
			best, found = st, true
		}
	}
	return best.x, found
}

@(private)
pick_in_row :: proc(s: ^State, row: int, x: f64) -> (b: uint, ok: bool) {
	stops := row_stops(s, s.layout.rows[row])
	i, found := choose_stop(stops, x)
	if !found {
		r := s.layout.rows[row]
		return r.start, true // a row without stops falls back to its start
	}
	return stops[i].byte, true
}

// hit maps a point in document coordinates to a caret byte through the installed rows.
hit :: proc(h: ^Host, x, y: f64) -> (at: uint, err: Error) {
	s, e := enter(h)
	if e != .None {
		return 0, e
	}
	defer leave(s)
	if !layout_current(s) {
		return 0, .Needs_Layout
	}
	if _, ok := lattice_key(x); !ok {
		return 0, .Invalid_Data
	}
	if _, ok := lattice_key(y); !ok {
		return 0, .Invalid_Data
	}
	b, _ := pick_in_row(s, row_for_y(s, y), x)
	return b, .None
}

Pointer_Phase :: enum u8 {
	Down,
	Drag,
	Up,
}

// pointer drives selection from a pointer. Down starts a drag (shift extends), Drag extends
// from the anchor, Up ends it. It focuses the surface on Down.
pointer :: proc(h: ^Host, phase: Pointer_Phase, x, y: f64, shift := false) -> Result {
	s, e := enter(h)
	if e != .None {
		return Result{err = e}
	}
	defer leave(s)
	switch phase {
	case .Down, .Drag, .Up:
	case:
		return Result{err = .Invalid_Data}
	}
	// Release capture even if the final sample cannot be interpreted. A later
	// drag must never continue a gesture after its pointer-up was delivered.
	was_dragging := s.dragging
	if phase == .Up {
		s.dragging = false
	}
	if !layout_current(s) {
		return Result{err = .Needs_Layout, needs_layout = true}
	}
	if _, ok := lattice_key(x); !ok {
		return Result{err = .Invalid_Data}
	}
	if _, ok := lattice_key(y); !ok {
		return Result{err = .Invalid_Data}
	}
	b, _ := pick_in_row(s, row_for_y(s, y), x)
	switch phase {
	case .Down:
		s.pref_ok = false
		s.focused = true
		s.vim = {}
		s.dragging = true
		sel, _ := dv.selection(&s.view)
		anchor := sel.anchor if shift else b
		r := set_sel(s, document.Selection{anchor, b})
		r.redraw = true
		return r
	case .Drag:
		if !s.dragging {
			return {}
		}
		s.pref_ok = false
		sel, _ := dv.selection(&s.view)
		return set_sel(s, document.Selection{sel.anchor, b})
	case .Up:
		if !was_dragging {
			return {}
		}
		s.pref_ok = false
		sel, _ := dv.selection(&s.view)
		return set_sel(s, document.Selection{sel.anchor, b})
	}
	return {}
}

// vertical moves the head one visual row up or down keeping the preferred x. extend keeps
// the anchor.
@(private)
vertical :: proc(s: ^State, down: bool, extend: bool, count: u32) -> Result {
	if !layout_current(s) {
		return Result{consumed = true, needs_layout = true, err = .Needs_Layout}
	}
	sel, _ := dv.selection(&s.view)
	row := row_of_byte(s, sel.head)
	s.pref_keep = true
	if !s.pref_ok {
		x, ok := stop_x(s, row, sel.head)
		if !ok {
			x = 0
		}
		s.pref_x, s.pref_ok = x, true
	}
	last := len(s.layout.rows) - 1
	target := row
	// Clamp before converting to int, so even the largest input takes constant work.
	distance := u64(max(count, 1))
	if down {
		target += int(min(distance, u64(last - row)))
	} else {
		target -= int(min(distance, u64(row)))
	}
	head := sel.head
	if target != row {
		head, _ = pick_in_row(s, target, s.pref_x)
	} else { // At the edge, stay on a shaped caret stop in that row.
		stops := row_stops(s, s.layout.rows[row])
		head = stops[0].byte
		for st in stops {
			if down {
				head = max(head, st.byte)
			} else {
				head = min(head, st.byte)
			}
		}
	}
	anchor := sel.anchor if extend else head
	r := set_sel(s, document.Selection{anchor, head})
	return r
}

// row_edge moves the head to the start or end of its visual row.
@(private)
row_edge :: proc(s: ^State, end: bool, extend: bool) -> Result {
	if !layout_current(s) {
		return Result{consumed = true, needs_layout = true, err = .Needs_Layout}
	}
	sel, _ := dv.selection(&s.view)
	row := s.layout.rows[row_of_byte(s, sel.head)]
	head := row.start
	if end {
		head = row.start
		for st in row_stops(s, row) {
			head = max(head, st.byte)
		}
		if len(row_stops(s, row)) == 0 {
			head = row.end
		}
	} else {
		// A row's byte range can begin inside a shaped cluster. Home must land
		// on an installed caret stop, not on that range boundary.
		head = row_stops(s, row)[0].byte
		for st in row_stops(s, row) {
			head = min(head, st.byte)
		}
	}
	s.pref_ok = false
	anchor := sel.anchor if extend else head
	return set_sel(s, document.Selection{anchor, head})
}

// set_viewport sets the visible height. scroll_to moves the top; both use the model's
// clamping and anchor handling.
set_viewport :: proc(h: ^Host, height: f32) -> Error {
	s, e := enter(h)
	if e != .None {
		return e
	}
	defer leave(s)
	return from_dv(dv.set_viewport_height(&s.view, height))
}

scroll_to :: proc(h: ^Host, y: f32) -> Error {
	s, e := enter(h)
	if e != .None {
		return e
	}
	defer leave(s)
	return from_dv(dv.scroll_to(&s.view, y))
}
