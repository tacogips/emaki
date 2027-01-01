package document_host

import "core:math"
import "base:runtime"

import "../document"
import dv "../document_view"
import "../heightmap"

// Visual row model. A layout consumer (rich_layout / text shaping) installs the rows it
// measured; the Host copies them, ties them to the source epoch, and answers hit tests and
// vertical navigation from that copy. Rows are in document coordinates (y grows downward).

Row :: struct {
	y, h:  f64,
	start: uint, // first byte of the row
	end:   uint, // one past the last byte of the row (the next row's start when wrapped)
	stops: []Stop, // caret stops inside [start, end]; borrowed during install_rows only
	cells: []Row_Cell, // lifetime: the caller owns cells until install returns
}

@(private)
Stored_Row :: struct {
	y, h:        f64,
	start, end:  uint,
	first, count: int, // slice of State.stops
	wrap_index: uint,
	cells: [2]int,
}

// Media_Slot is one fitted below-line media band in unscrolled document
// coordinates: y is the top of its reserved band below the owning line's
// last wrap, w/h are the fitted (never upscaled under fit) sizes, and the
// marker range is the absolute preview or placeholder range in the committed text.
Media_Slot :: struct {
	id:                 u64,
	line:               uint,
	marker_from, marker_to: uint,
	y, w, h:            f64,
}

@(private)
Layout :: struct {
	rows:  []Stored_Row,
	stops: []Stop,
	media: []Media_Slot,
	cells: []Row_Cell,
	grid: bool,
	epoch: u64,
	ok:    bool,
}

@(private)
layout_free :: proc(s: ^State) {
	hop_clear(s) // geometry changes cancel Hop
	if s.layout.ok {
		delete(s.layout.rows, s.allocator)
		delete(s.layout.stops, s.allocator)
		delete(s.layout.media, s.allocator)
		delete(s.layout.cells, s.allocator)
	}
	s.layout = {}
	s.layout_measured = false
}

// media_slots borrows the active fitted slots in document order. It ends at
// the next layout retirement or source replacement.
media_slots :: proc(h: ^Host) -> ([]Media_Slot, bool) {
	if h == nil || h.s == nil || h.s.busy || !layout_current(h.s) {
		return nil, false
	}
	return h.s.layout.media, true
}

// Retire geometry when a consumer changes the width or scale used to shape it.
// The active pointer capture survives reflow, but cannot sample until new rows
// are installed. Callers must still discard deferred builds for old metrics.
invalidate_rows :: proc(h: ^Host) -> Error {
	s, err := enter(h)
	if err != .None {
		return err
	}
	defer leave(s)
	if s.row_revision == max(u64) {
		return .Overflow
	}
	s.row_revision += 1
	layout_free(s)
	s.pref_ok = false
	return .None
}

// Row_Ticket identifies both the source and the metrics revision for deferred
// shaping. Invalidation and a competing successful install retire the ticket.
Row_Ticket :: struct {
	lifetime, epoch, revision: u64,
}

row_ticket :: proc(h: ^Host) -> (Row_Ticket, Error) {
	s, err := enter(h)
	if err != .None {
		return {}, err
	}
	defer leave(s)
	if _, ok := dv.text(&s.view); !ok {
		return {}, .Missing_Source
	}
	return Row_Ticket{s.lifetime, s.epoch, s.row_revision}, .None
}

// measure_rows forwards a complete height set to the model. The ticket guards
// against applying measurements from a retired source or row installation. A
// changed or nonfinal pass retires the copied geometry before it can be used
// with the model's new heightmap; callers must shape and sample again.
// This is an interim measurement operation, not the full publication protocol.
measure_rows :: proc(h: ^Host, ticket: Row_Ticket, generation: u64, updates: []heightmap.Text_Update, final: bool) -> (bool, u64, Error) {
	s, err := enter(h)
	if err != .None {
		return false, 0, err
	}
	defer leave(s)
	if ticket.lifetime != s.lifetime || ticket.epoch != s.epoch || ticket.revision != s.row_revision {
		return false, dv.generation(&s.view), .Obsolete
	}
	// A successful nonfinal or changed measurement must always be able to
	// retire the ticket, including at revision exhaustion.
	if s.row_revision == max(u64) {
		return false, dv.generation(&s.view), .Overflow
	}
	changed, current, e := dv.measure(&s.view, generation, updates, final)
	if e != .None {
		return false, current, from_dv(e)
	}
	if changed || !final {
		s.row_revision += 1
		layout_free(s)
		s.pref_ok = false
	}
	return changed, current, .None
}

install_rows_ticketed :: proc(h: ^Host, ticket: Row_Ticket, rows: []Row) -> Error {
	s, err := enter(h)
	if err != .None {
		return err
	}
	defer leave(s)
	if ticket.lifetime != s.lifetime || ticket.epoch != s.epoch || ticket.revision != s.row_revision {
		return .Obsolete
	}
	return install_rows_locked(s, rows)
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

// install_rows is for synchronous layout of the current source. Deferred work must
// capture a row_ticket before shaping and use install_rows_ticketed.
install_rows :: proc(h: ^Host, rows: []Row) -> Error {
	s, err := enter(h)
	if err != .None {
		return err
	}
	defer leave(s)
	return install_rows_locked(s, rows)
}

// Legacy source-only check. It cannot detect metric changes or competing installs;
// deferred work should use install_rows_ticketed instead.
install_rows_checked :: proc(h: ^Host, host_lifetime, source_epoch: u64, rows: []Row) -> Error {
	s, err := enter(h)
	if err != .None {
		return err
	}
	defer leave(s)
	if host_lifetime != s.lifetime || source_epoch != s.epoch {
		return .Obsolete
	}
	return install_rows_locked(s, rows)
}

// build_media_locked derives the below-line media stack for validated rows
// from committed source anchors in document order,
// each slot stacked directly below the owning line's last wrap, sizes fitted
// once from the floored natural dimensions to the configured width. Text-only
// sources take the empty fast path and never require configured metrics.
@(private)
build_media_locked :: proc(s: ^State, rows: []Row) -> ([]Media_Slot, Error) {
	items := s.anchors
	if len(items) == 0 {
		return nil, .None
	}
	if !s.configured {
		return nil, .Invalid_Data
	}
	avail_f := math.floor(f64(s.metrics.width))
	if avail_f < 1 || avail_f > f64(max(i32)) {
		return nil, .Invalid_Data
	}
	avail := i64(avail_f)
	out, merr := make([]Media_Slot, len(items), s.allocator)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	count, cok := dv.line_count(&s.view)
	if !cok {
		delete(out, s.allocator)
		return nil, .Invalid_Data
	}
	scan_from := 0
	cached_line: uint = max(uint)
	cached_bottom: f64
	cursor_line: uint = max(uint)
	stack_offset: i64
	for item, slot_i in items {
		// Locate the logical line owning the whole media range by binary search.
		lo, hi := uint(0), count
		line: uint
		found := false
		for lo < hi {
			mid := lo + (hi - lo) / 2
			lr, lok := dv.line_range(&s.view, mid)
			if !lok {
				break
			}
			if item.from < lr.from {
				hi = mid
			} else if item.to > lr.to {
				lo = mid + 1
			} else {
				line, found = mid, true
				break
			}
		}
		if !found {
			delete(out, s.allocator)
			return nil, .Invalid_Data
		}
		nw_f := math.floor(f64(item.width))
		nh_f := math.floor(f64(item.height))
		if nw_f < 1 || nh_f < 1 || nw_f > f64(max(i32)) || nh_f > f64(max(i32)) {
			delete(out, s.allocator)
			return nil, .Invalid_Data
		}
		fw, fh, fok := fit_slot(i64(nw_f), i64(nh_f), avail, s.metrics.fit)
		if !fok {
			delete(out, s.allocator)
			return nil, .Invalid_Data
		}
		if line != cached_line {
			lr, _ := dv.line_range(&s.view, line)
			bottom := 0.0
			ok_bottom := false
			for scan_from < len(rows) && rows[scan_from].end <= lr.from {
				scan_from += 1 // lines before this one carry no media here
			}
			for scan_from < len(rows) {
				r := rows[scan_from]
				if r.start >= lr.from && r.end <= lr.to {
					bottom = r.y + r.h
					ok_bottom = true
					scan_from += 1
				} else {
					break
				}
			}
			if !ok_bottom || scan_from == 0 || rows[scan_from - 1].end != lr.to {
				delete(out, s.allocator)
				return nil, .Invalid_Data
			}
			cached_line, cached_bottom = line, bottom
		}
		if line != cursor_line {
			cursor_line, stack_offset = line, 0
		}
		next_offset, sok := stack_step(stack_offset, fh)
		if !sok {
			delete(out, s.allocator)
			return nil, .Invalid_Data
		}
		stack_offset = next_offset
		y, h := cached_bottom + f64(stack_offset - fh), f64(fh)
		if _, yok := lattice_key(y); !yok {
			delete(out, s.allocator)
			return nil, .Invalid_Data
		}
		if _, bok := lattice_key(y + h); !bok {
			delete(out, s.allocator)
			return nil, .Invalid_Data
		}
		out[slot_i] = Media_Slot{
			id = item.id,
			line = line,
			marker_from = item.from,
			marker_to = item.to,
			y = y,
			w = f64(fw),
			h = h,
		}
		_ = y + h
	}
	return out, .None
}

@(private)
install_rows_locked :: proc(s: ^State, rows: []Row) -> Error {
	body, ok := dv.text(&s.view)
	if !ok {
		return .Missing_Source
	}
	if s.row_revision == max(u64) {
		return .Overflow
	}
	if len(rows) == 0 {
		return .Invalid_Data
	}
	if len(rows) > max(int) / size_of(Stored_Row) {
		return .Overflow
	}
	total, total_cells := 0, 0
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
		// A visual row belongs to one logical line. Separators are represented
		// by the gap between rows, never by a row spanning multiple lines.
		for b in body[r.start:r.end] {
			if b == '\n' {
				return .Invalid_Data
			}
		}
		// Every visual row needs a legal caret position for hit testing and navigation.
		if len(r.stops) == 0 {
			return .Invalid_Data
		}
		if i > 0 && r.start < prev_end {
			return .Invalid_Data
		}
		// A wrap must advance through the logical line. Empty rows are valid
		// for empty lines, but cannot share a boundary with another row: that
		// would give one caret byte multiple indistinguishable row owners.
		if i > 0 && r.start == prev_end && (r.start == r.end || rows[i - 1].start == prev_end) {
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
		if !cells_valid(r, body) {return .Invalid_Data}
		if len(r.cells) > max(int) / size_of(Row_Cell) - total_cells {return .Overflow}
		total_cells += len(r.cells)
		prev_bottom, prev_end = r.y + r.h, r.end
	}
	if rows[len(rows) - 1].end != uint(len(body)) {
		return .Invalid_Data
	}
	// make converts the element count to a byte size.
	if total > max(int) / size_of(Stop) {
		return .Overflow
	}
	// Derive media before freeing the previous layout, so a bad element or
	// fitted size leaves the installed index untouched.
	new_media, merr := build_media_locked(s, rows)
	if merr != .None {
		return merr
	}
	new_rows, e1 := make([]Stored_Row, len(rows), s.allocator)
	if e1 != nil {
		delete(new_media, s.allocator)
		return .Out_Of_Memory
	}
	new_stops, e2 := make([]Stop, total, s.allocator)
	if e2 != nil {
		delete(new_rows, s.allocator)
		delete(new_media, s.allocator)
		return .Out_Of_Memory
	}
	// lifetime: these slabs belong to the staged layout once installation succeeds.
	new_cells: []Row_Cell
	if total_cells > 0 {
		e3: runtime.Allocator_Error
		new_cells, e3 = make([]Row_Cell, total_cells, s.allocator)
		if e3 != nil {
			delete(new_stops, s.allocator)
			delete(new_rows, s.allocator)
			delete(new_media, s.allocator)
			return .Out_Of_Memory
		}
	}
	at, cell_at := 0, 0
	wrap_index: uint
	for r, i in rows {
		if i > 0 {
			if r.start == rows[i - 1].end {
				wrap_index += 1
			} else {
				wrap_index = 0
			}
		}
		copy(new_stops[at:], r.stops)
		end := cell_at + len(r.cells)
		copy(new_cells[cell_at:end], r.cells)
		new_rows[i] = Stored_Row{r.y, r.h, r.start, r.end, at, len(r.stops), wrap_index, {cell_at, end}}
		cell_at = end
		at += len(r.stops)
	}
	layout_free(s)
	bump_stat(&s.stats.installs)
	s.layout = Layout{rows = new_rows, stops = new_stops, media = new_media, cells = new_cells, grid = total_cells > 0, epoch = s.epoch, ok = true}
	s.row_revision += 1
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
	stops := stops_at_byte(s, row, b)
	found := false
	best: Stop
	for st in stops {
		// A platform range may place the caret inside a shaped cluster. Use
		// the preceding legal stop, preserving the usual affinity tie break.
		// Equal metadata can still carry distinct x values; use the lower x so
		// the vertical goal does not depend on the order supplied by a shaper.
		if st.byte <= b && (!found || st.byte > best.byte ||
			(st.byte == best.byte && ((best.secondary && !st.secondary) ||
			(best.secondary == st.secondary && (st.ordinal < best.ordinal ||
			(st.ordinal == best.ordinal && st.x < best.x)))))) {
			best, found = st, true
		}
	}
	// A row can start inside a cluster and have no stop at or before the
	// requested byte. Use its earliest stop instead of inventing x = 0.
	if !found {
		for st in stops {
			if !found || st.byte < best.byte ||
				(st.byte == best.byte && ((best.secondary && !st.secondary) ||
				(best.secondary == st.secondary && (st.ordinal < best.ordinal ||
				(st.ordinal == best.ordinal && st.x < best.x))))) {
				best, found = st, true
			}
		}
	}
	return best.x, found
}

@(private)
pick_in_row :: proc(s: ^State, row: int, x: f64, y := f64(0)) -> (b: uint, ok: bool) {
	stops := row_stops(s, s.layout.rows[row])
	cells := row_cells(s, row)
	if i := cell_at(cells, x, y - s.layout.rows[row].y); i >= 0 {
		part := cells[i].stops
		stops = stops[part[0]:part[1]]
	}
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
	b, _ := pick_in_row(s, row_for_y(s, y), x, y)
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
	was_dragging := s.dragging
	// Orphaned continuations are ignored, including their coordinates. They
	// cannot sample geometry or affect an existing selection.
	if phase != .Down && !was_dragging {
		return {}
	}
	// A release ends capture even when its coordinates cannot be sampled.
	if phase == .Up {
		s.dragging = false
	}
	if _, ok := lattice_key(x); !ok {
		return Result{err = .Invalid_Data}
	}
	if _, ok := lattice_key(y); !ok {
		return Result{err = .Invalid_Data}
	}
	// A valid new down supersedes capture even if layout is unavailable.
	if phase == .Down {
		s.dragging = false
	}
	if !layout_current(s) {
		return Result{err = .Needs_Layout, needs_layout = true}
	}
	b, _ := pick_in_row(s, row_for_y(s, y), x, y)
	switch phase {
	case .Down:
		sel, _ := dv.selection(&s.view)
		anchor := sel.anchor if shift else b
		r := set_sel(s, document.Selection{anchor, b})
		if r.err != .None {
			return r
		}
		hop_clear(s)
		s.pref_ok = false
		s.focused = true
		s.vim = {}
		s.dragging = true
		r.redraw = true
		return r
	case .Drag:
		if !s.dragging {
			return {}
		}
		sel, _ := dv.selection(&s.view)
		r := set_sel(s, document.Selection{sel.anchor, b})
		if r.err == .None {
			s.pref_ok = false
		}
		return r
	case .Up:
		if !was_dragging {
			return {}
		}
		sel, _ := dv.selection(&s.view)
		r := set_sel(s, document.Selection{sel.anchor, b})
		if r.err == .None {
			s.pref_ok = false
		}
		return r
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
	old_x, old_ok := s.pref_x, s.pref_ok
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
	if s.layout.grid {
		head = grid_vertical(s, row, head, down, count)
	} else if target != row {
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
	if r.err != .None {
		s.pref_x, s.pref_ok = old_x, old_ok
	}
	return r
}

// row_edge moves the head to the start or end of its visual row.
@(private)
row_edge :: proc(s: ^State, end: bool, extend: bool) -> Result {
	if !layout_current(s) {
		return Result{consumed = true, needs_layout = true, err = .Needs_Layout}
	}
	sel, _ := dv.selection(&s.view)
	row := row_of_byte(s, sel.head)
	head := edge_stop(stops_at_byte(s, row, sel.head), end)
	anchor := sel.anchor if extend else head
	r := set_sel(s, document.Selection{anchor, head})
	if r.err == .None {
		s.pref_ok = false
	}
	return r
}

// set_viewport sets the visible height. scroll_to moves the top; both use the model's
// clamping and anchor handling.
set_viewport :: proc(h: ^Host, height: f32) -> Error {
	s, e := enter(h)
	if e != .None {
		return e
	}
	defer leave(s)
	// Keep the compatibility setter coherent with the sampled metrics. A
	// configured height change invalidates shaped rows just like configure.
	if s.configured && height != s.metrics.height {
		if math.is_nan(height) || math.is_inf(height) || height < 1 { return .Invalid_Data }
		if s.row_revision == max(u64) { return .Overflow }
		if err := dv.set_viewport_height(&s.view, height); err != .None { return from_dv(err) }
		s.metrics.height = height
		s.sample_open = false
		staged_layout_free(s)
		s.row_revision += 1
		layout_free(s)
		s.pref_ok = false
		dv.invalidate(&s.view)
		return .None
	}
	return from_dv(dv.set_viewport_height(&s.view, height))
}

scroll_to :: proc(h: ^Host, y: f32) -> Error {
	s, e := enter(h)
	if e != .None {
		return e
	}
	defer leave(s)
	s.initial_top = false // explicit user scroll wins over the fresh-bind policy
	return from_dv(dv.scroll_to(&s.view, y))
}

// scroll_top reports the model’s clamped document-space viewport offset.
// Like other Host queries, it is unavailable during reentry or without a source.
scroll_top :: proc(h: ^Host) -> (f32, bool) {
	if h == nil || h.s == nil || h.s.busy {
		return 0, false
	}
	return dv.scroll_top(&h.s.view)
}

// total_height and viewport_height are the measured extent and the bound view
// height. Like scroll_top they are plain reads with no scroll or invalidation.
total_height :: proc(h: ^Host) -> (f32, bool) {
	if h == nil || h.s == nil || h.s.busy {
		return 0, false
	}
	return dv.total_height(&h.s.view)
}

viewport_height :: proc(h: ^Host) -> (f32, bool) {
	if h == nil || h.s == nil || h.s.busy {
		return 0, false
	}
	return dv.viewport_height(&h.s.view)
}

// pending_anchor, entry_at_line and entry_extent are value reads of the model's
// logical scroll position. Entry reads are false for sources without entries.
pending_anchor :: proc(h: ^Host) -> (dv.Anchor, bool) {
	if h == nil || h.s == nil || h.s.busy {
		return {}, false
	}
	return dv.pending_anchor(&h.s.view)
}

entry_at_line :: proc(h: ^Host, line: uint) -> (id: u64, rel: uint, ok: bool) {
	if h == nil || h.s == nil || h.s.busy {
		return
	}
	return dv.entry_at_line(&h.s.view, line)
}

entry_extent :: proc(h: ^Host, id: u64) -> (first, count: uint, ok: bool) {
	if h == nil || h.s == nil || h.s.busy {
		return
	}
	return dv.entry_extent(&h.s.view, id)
}

// An explicit relative scroll must reach the model even when it clamps to the
// current position, so that a pending anchor correction is cancelled.
scroll_by :: proc(h: ^Host, delta: f32) -> Error {
	s, e := enter(h)
	if e != .None {
		return e
	}
	defer leave(s)
	if math.is_nan(delta) || math.is_inf(delta) {
		return .Invalid_Data
	}
	top, ok := dv.scroll_top(&s.view)
	if !ok {
		return .Missing_Source
	}
	s.initial_top = false
	// Compute in f64 and saturate before narrowing; the model then clamps to
	// its actual content extent without an intermediate f32 overflow.
	target := clamp(f64(top) + f64(delta), -3.4028234663852886e38, 3.4028234663852886e38)
	return from_dv(dv.scroll_to(&s.view, f32(target)))
}
