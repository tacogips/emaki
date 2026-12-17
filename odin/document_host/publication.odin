package document_host

import "core:math"
import dv "../document_view"
import "../heightmap"
import "../lasso"

// Metrics are the initial shaping inputs. More presentation inputs will be
// needed before this can serve as the complete native Surface contract.
Metrics :: struct {
	width, height, scale: f32,
}

// A ticket is a value, never a borrowed pointer. Serial numbers are never
// reused within a Host lifetime, including after an explicit invalidation.
Ticket :: struct {
	lifetime, epoch, generation, revision, serial: u64,
}

configure :: proc(h: ^Host, m: Metrics) -> Error {
	s, err := enter(h)
	if err != .None { return err }
	defer leave(s)
	if math.is_nan(m.width) || math.is_inf(m.width) || m.width < 1 ||
	   math.is_nan(m.height) || math.is_inf(m.height) || m.height < 1 ||
	   math.is_nan(m.scale) || math.is_inf(m.scale) || m.scale <= 0 {
		return .Invalid_Config
	}
	if s.configured && s.metrics == m { return .None }
	if s.row_revision == max(u64) { return .Overflow }
	// The model update can fail; do not retire the previous configuration or
	// its ticket until the model has accepted the new viewport.
	if e := dv.set_viewport_height(&s.view, m.height); e != .None {
		return from_dv(e)
	}
	s.metrics = m
	s.configured = true
	s.sample_open = false
	staged_layout_free(s)
	s.row_revision += 1
	layout_free(s)
	s.pref_ok = false
	dv.invalidate(&s.view)
	return .None
}

// Sampling supersedes an older attempt even when the inputs are unchanged.
sample :: proc(h: ^Host) -> (Ticket, Error) {
	s, err := enter(h)
	if err != .None { return {}, err }
	defer leave(s)
	if _, ok := dv.text(&s.view); !ok { return {}, .Missing_Source }
	if !s.configured { return {}, .Invalid_Config }
	if s.sample_serial == max(u64) { return {}, .Overflow }
	s.sample_serial += 1
	s.sample_open = true
	s.sample_installed = false
	// A measurement can advance the model generation without changing the
	// shape inputs. Retain that staged copy only for precisely that state.
	if !s.staged_layout.ok || s.staged_reuse_generation != dv.generation(&s.view) ||
	   s.staged_reuse_revision != s.row_revision {
		staged_layout_free(s)
	}
	dv.invalidate(&s.view)
	return Ticket{s.lifetime, s.epoch, dv.generation(&s.view), s.row_revision, s.sample_serial}, .None
}

// Check freshness before a future staging or publication operation touches
// any state. Generation also rejects changes made through existing Host APIs.
@(private)
ticket_current_locked :: proc(s: ^State, ticket: Ticket) -> bool {
	return s.sample_open && ticket.serial != 0 && ticket.serial == s.sample_serial &&
		ticket.lifetime == s.lifetime && ticket.epoch == s.epoch &&
		ticket.generation == dv.generation(&s.view) && ticket.revision == s.row_revision
}

ticket_current :: proc(h: ^Host, ticket: Ticket) -> bool {
	if h == nil || h.s == nil || h.s.busy { return false }
	return ticket_current_locked(h.s, ticket)
}

@(private)
staged_layout_free :: proc(s: ^State) {
	if s.staged_layout.ok {
		delete(s.staged_layout.rows, s.allocator)
		delete(s.staged_layout.stops, s.allocator)
	}
	s.staged_layout = {}
	s.sample_installed = false
	s.staged_reuse_generation = 0
	s.staged_reuse_revision = 0
}

// Until media bands are represented in the staged index, each logical line's
// measured height must be exactly the contiguous span occupied by its rows.
// Check before calling the model so a bad batch cannot alter its heightmap.
@(private)
staged_heights_match :: proc(s: ^State, updates: []heightmap.Text_Update) -> bool {
	count, ok := dv.line_count(&s.view)
	if !ok || uint(len(updates)) != count { return false }
	rows := s.staged_layout.rows
	ri := 0
	top: f64
	for u, i in updates {
		if u.line != uint(i) || ri >= len(rows) { return false }
		lr, valid := dv.line_range(&s.view, u.line)
		if !valid || rows[ri].start != lr.from || rows[ri].y != top { return false }
		bottom := top
		for ri < len(rows) {
			r := rows[ri]
			if r.y != bottom || r.end > lr.to { return false }
			bottom = r.y + r.h
			ri += 1
			if r.end == lr.to { break }
		}
		if rows[ri - 1].end != lr.to || f64(u.height) != bottom - top { return false }
		top = bottom
	}
	return ri == len(rows)
}

// Measure only the currently sampled staged rows. A changing or nonfinal
// pass requires a new ticket; the copied rows can survive that resample when
// neither the source nor shaping revision has changed. A rejected update does
// not consume the ticket or replace the staged rows.
measure :: proc(h: ^Host, ticket: Ticket, updates: []heightmap.Text_Update, final: bool) -> (bool, Error) {
	s, err := enter(h)
	if err != .None { return false, err }
	defer leave(s)
	if !ticket_current_locked(s, ticket) { return false, .Obsolete }
	if !s.staged_layout.ok { return false, .Needs_Layout }
	if !staged_heights_match(s, updates) { return false, .Invalid_Data }
	changed, current, e := dv.measure(&s.view, ticket.generation, updates, final)
	if e != .None { return false, from_dv(e) }
	if changed || !final {
		s.sample_open = false
		s.staged_reuse_generation = current
		s.staged_reuse_revision = s.row_revision
		layout_free(s)
		s.pref_ok = false
		return true, .None
	}
	// Only a stable final measurement may make staged navigation visible.
	// Transfer ownership without allocating, after the model accepts the pass.
	layout_free(s)
	s.layout = s.staged_layout
	s.layout_measured = true
	s.staged_layout = {}
	s.staged_reuse_generation = 0
	s.staged_reuse_revision = 0
	s.pref_ok = false
	return false, .None
}

// Stage one complete row set for the sampled source. Existing navigation
// remains usable until a stable final measurement activates staging.
// Rejected tickets and failed validation leave both layouts untouched.
stage_rows :: proc(h: ^Host, ticket: Ticket, rows: []Row) -> Error {
	s, err := enter(h)
	if err != .None { return err }
	defer leave(s)
	if !ticket_current_locked(s, ticket) { return .Obsolete }
	if s.sample_installed { return .Invalid_Data }
	// Both row edges must be reachable, regardless of bidirectional visual order.
	for row in rows {
		has_start, has_end := false, false
		for stop in row.stops {
			if stop.byte == row.start { has_start = true }
			if stop.byte == row.end { has_end = true }
		}
		if !has_start || !has_end { return .Invalid_Data }
	}
	active := s.layout
	active_measured := s.layout_measured
	s.layout = {}
	revision, pref_ok := s.row_revision, s.pref_ok
	err = install_rows_locked(s, rows)
	staged := s.layout
	s.layout = active
	s.layout_measured = active_measured
	s.row_revision, s.pref_ok = revision, pref_ok
	if err != .None { return err }
	staged_layout_free(s)
	s.staged_layout = staged
	s.sample_installed = true
	// A superseding sample with the same inputs may reuse these owned rows,
	// even before the first measurement. No borrowed input survives staging.
	s.staged_reuse_generation = dv.generation(&s.view)
	s.staged_reuse_revision = s.row_revision
	return .None
}

invalidate :: proc(h: ^Host) -> Error {
	s, err := enter(h)
	if err != .None { return err }
	defer leave(s)
	if s.row_revision == max(u64) { return .Overflow }
	s.sample_open = false
	staged_layout_free(s)
	s.row_revision += 1
	layout_free(s)
	s.pref_ok = false
	return from_dv(dv.invalidate(&s.view))
}

// Geometry is borrowed for the synchronous publication call. Row byte ranges
// must come from the stable, measured navigation index for this ticket.
Geometry :: struct {
	viewport: lasso.Box,
	rows: []dv.Layout_Row,
}

Stamp :: struct {
	lifetime, epoch, generation, revision, serial, combined: u64,
}

// Installation requires increasing, unique row starts. Locate a visible row
// without scanning the offscreen tail for every row in a publication.
@(private)
indexed_interval :: proc(rows: []Stored_Row, from, to: uint) -> bool {
	lo, hi := 0, len(rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if rows[mid].start < from {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo < len(rows) && rows[lo].start == from && rows[lo].end == to
}

// A current attempt is consumed even when validation or model publication
// fails. An obsolete attempt cannot disturb a later successful publication.
publish :: proc(h: ^Host, ticket: Ticket, geometry: Geometry) -> (Stamp, Error) {
	s, err := enter(h)
	if err != .None { return {}, err }
	defer leave(s)
	if !ticket_current_locked(s, ticket) { return {}, .Obsolete }
	s.sample_open = false
	dv.invalidate(&s.view)
	// A pending staged index supersedes the active one for this attempt. It
	// must reach a stable final measurement before either index can be used
	// for publication. A clean sample may still reuse the active index.
	if s.staged_layout.ok || !layout_current(s) || !s.layout_measured { return {}, .Needs_Layout }
	scroll, scroll_ok := dv.scroll_top(&s.view)
	if !scroll_ok { return {}, .Unavailable }
	viewport := geometry.viewport
	// The viewport is a panel-local clip. An ancestor may reduce it, but it
	// cannot extend the configured panel and expose off-panel targets.
	if viewport.x0 < 0 || viewport.y0 < 0 ||
	   viewport.x1 <= viewport.x0 || viewport.y1 <= viewport.y0 ||
	   f64(viewport.x1) > f64(s.metrics.width) ||
	   f64(viewport.y1) > f64(s.metrics.height) { return {}, .Invalid_Data }
	// The published frame must include every intersecting navigation band.
	// Find its first row by bottom edge, then inspect only the visible window;
	// otherwise a caller could silently omit text while hit testing still sees it.
	indexed := s.layout.rows
	lo, hi := 0, len(indexed)
	visible_top := f64(scroll) + f64(viewport.y0)
	visible_bottom := f64(scroll) + f64(viewport.y1)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if indexed[mid].y + indexed[mid].h <= visible_top { lo = mid + 1 } else { hi = mid }
	}
	first := lo
	for lo < len(indexed) && indexed[lo].y < visible_bottom { lo += 1 }
	if len(geometry.rows) != lo - first { return {}, .Invalid_Data }
	for row, i in geometry.rows {
		band := indexed[first + i]
		if row.from != band.start || row.to != band.end || row.wrap_index != band.wrap_index {
			return {}, .Invalid_Data
		}
	}
	previous_from: uint
	for row, i in geometry.rows {
		// Each installed row has a unique start. Repeated or reordered visible
		// rows would publish duplicate or inconsistent selection targets.
		if i > 0 && row.from <= previous_from { return {}, .Invalid_Data }
		previous_from = row.from
		// A matching byte interval is not enough: the document view uses the
		// supplied logical line to associate targets with model blocks. Reject
		// a forged or stale line number before it can misidentify that text.
		line_range, line_ok := dv.line_range(&s.view, row.line)
		if !line_ok || row.from < line_range.from || row.to > line_range.to {
			return {}, .Invalid_Data
		}
		if !indexed_interval(s.layout.rows, row.from, row.to) { return {}, .Invalid_Data }
		// The same indexed band drives navigation and the published target.
		// Clip before narrowing to i32, so even distant offscreen rows cannot
		// overflow the integer projection. Cover fractional shared edges.
		row_lo, row_hi := 0, len(s.layout.rows)
		for row_lo < row_hi {
			mid := row_lo + (row_hi - row_lo) / 2
			if s.layout.rows[mid].start < row.from { row_lo = mid + 1 } else { row_hi = mid }
		}
		band := s.layout.rows[row_lo]
		top := band.y - f64(scroll)
		bottom := top + band.h
		clipped_top := max(top, f64(viewport.y0))
		clipped_bottom := min(bottom, f64(viewport.y1))
		if clipped_bottom <= clipped_top ||
		   row.box.y0 != i32(math.floor(clipped_top)) ||
		   row.box.y1 != i32(math.ceil(clipped_bottom)) { return {}, .Invalid_Data }
		// The model clips runs independently of their row. Reject malformed or
		// escaping boxes here so a target cannot appear outside its owning row.
		b := row.box
		if b.x1 < b.x0 || b.y1 < b.y0 { return {}, .Invalid_Data }
		for run in row.runs {
			r := run.box
			// This host never owns marked text. The model intentionally omits
			// composing runs from lasso targets, so accepting one here would
			// silently publish a frame that cannot select its visible text.
			if run.composing || r.x1 < r.x0 || r.y1 < r.y0 || r.x0 < b.x0 || r.y0 < b.y0 ||
			   r.x1 > b.x1 || r.y1 > b.y1 { return {}, .Invalid_Data }
		}
	}
	sel, sel_ok := dv.selection(&s.view)
	if !sel_ok { return {}, .Unavailable }
	live := dv.Live {
		lifetime_id = s.lifetime,
		text_revision = ticket.serial,
		pass_serial = ticket.serial,
		generation = ticket.generation,
		doc_version = dv.version(&s.view),
		scroll_y = scroll,
		viewport = geometry.viewport,
		wrap_width = s.metrics.width,
		wrap = true,
		selection = sel,
	}
	pass := dv.Pass{live = live, rows = geometry.rows}
	revision, e := dv.publish(&s.view, live, pass)
	if e != .None { return {}, from_dv(e) }
	s.publication_live = live
	s.publication_revision = revision
	return Stamp{s.lifetime, s.epoch, ticket.generation, s.row_revision, ticket.serial, revision}, .None
}

@(private)
stamp_current :: proc(h: ^Host, stamp: Stamp) -> bool {
	if h == nil || h.s == nil || h.s.busy { return false }
	s := h.s
	if stamp.lifetime != s.lifetime || stamp.epoch != s.epoch ||
	   stamp.generation != dv.generation(&s.view) || stamp.revision != s.row_revision ||
	   stamp.serial != s.publication_live.pass_serial || stamp.combined != s.publication_revision {
		return false
	}
	return true
}

// The borrowed frame remains valid only until the model retires the pair.
frame :: proc(h: ^Host, stamp: Stamp) -> (lasso.Frame, bool) {
	if !stamp_current(h, stamp) { return {}, false }
	s := h.s
	return dv.frame(&s.view, s.publication_live)
}

// The block text is borrowed from the same committed model as the frame. The
// model also checks that the pair remains live, including after invalidation.
block_text :: proc(h: ^Host, stamp: Stamp, id: u64) -> (string, bool) {
	if !stamp_current(h, stamp) { return "", false }
	s := h.s
	return dv.block_text(&s.view, s.publication_live, stamp.combined, id)
}
