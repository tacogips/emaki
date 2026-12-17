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
	if math.is_nan(m.width) || math.is_inf(m.width) || m.width <= 0 ||
	   math.is_nan(m.height) || math.is_inf(m.height) || m.height <= 0 ||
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
	s.staged_reuse_generation = 0
	s.staged_reuse_revision = 0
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
	for row in geometry.rows {
		found := false
		for indexed in s.layout.rows {
			if row.from == indexed.start && row.to == indexed.end {
				found = true
				break
			}
		}
		if !found { return {}, .Invalid_Data }
	}
	sel, sel_ok := dv.selection(&s.view)
	scroll, scroll_ok := dv.scroll_top(&s.view)
	if !sel_ok || !scroll_ok { return {}, .Unavailable }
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

// The borrowed frame remains valid only until the model retires the pair.
frame :: proc(h: ^Host, stamp: Stamp) -> (lasso.Frame, bool) {
	if h == nil || h.s == nil || h.s.busy { return {}, false }
	s := h.s
	if stamp.lifetime != s.lifetime || stamp.epoch != s.epoch ||
	   stamp.generation != dv.generation(&s.view) || stamp.revision != s.row_revision ||
	   stamp.serial != s.publication_live.pass_serial || stamp.combined != s.publication_revision {
		return {}, false
	}
	return dv.frame(&s.view, s.publication_live)
}
