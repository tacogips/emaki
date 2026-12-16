#+build darwin
package main

// Replay of emphasis/cache.qnt ITF traces against the PRODUCTION row-ink cache.
//
// Every transition is decided by the real `terminal_view` operations: view_row_entry,
// entry_ensure_sprites, view_resize (scale), view_scroll, view_evict, view_release_rows,
// view_collect and view_destroy, on a real Metal renderer (Gekko gputest) with a real
// terminal session. The driver does NOT reimplement cache policy. It decodes only the action
// inputs to choose which operation to call and then compares every model variable with what
// the production objects report:
//
//   geometry/ink/live/style/scale of each key  <- Row_Entry of the production cache
//   retired, created, moved, shaped, raster    <- len(view.retired) and view.stats
//   faults                                     <- a forwarding allocator that fails the next
//                                                 nonzero allocation once (armed immediately
//                                                 before entry_ensure_sprites, disarmed after)
//   destroyed                                  <- driver mirror: the collect return value and,
//                                                 at close, the live owners it observed first
//
// Mirrors (they have no production object): the pen requested by the fixture (it toggles
// SGR attributes on freshly borrowed session spans) and the scroll position; the guard that
// a scale change needs at most one live image mirrors the model's own enabling condition.
//
// Limits: upload is observed through view.stats.sprites_made (one per successful upload), so
// a raster that succeeded followed by an upload that failed is not distinguished from one
// that failed earlier; both leave created/raster unchanged. Vector-level raster failures
// are covered by the native tests, not here.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "../../../document"
import gt "../../../../vendor/gekko/gputest"
import window "../../../../vendor/gekko/window"
import q "../../../../vendor/raven/quint-odin"
import term "../.."
import view "../../view"

VARS := []string {
	"op", "ok", "in_k", "in_n", "in_fault",
	"geom0", "ink0", "live0", "style0", "isc0",
	"geom1", "ink1", "live1", "style1", "isc1",
	"pen", "scale", "pos", "retired", "created", "moved", "destroyed",
	"shaped", "raster", "upload", "faults", "closed",
}

LW :: 400.0
FIXTURE_ROWS :: 48
KEY_GAP :: 32 // document rows between the two keys (> viewport + 2 * EVICT_MARGIN)

Action :: struct {
	op:       string,
	in_k:     int,
	in_n:     int,
	in_fault: bool,
}

Expected :: struct {
	action:  Action,
	ok:      bool,
	geom:    [2]int,
	ink:     [2]bool,
	live:    [2]bool,
	style:   [2]int,
	isc:     [2]int,
	pen:     int,
	scale:   int,
	pos:     int,
	retired: int,
	created: int,
	moved:   int,
	destroyed: int,
	shaped:  int,
	raster:  int,
	upload:  int,
	faults:  int,
	closed:  bool,
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	f :: q.field_value
	r.op = q.expect_string(f(row, "op")) or_return
	r.in_k = q.expect_int(f(row, "in_k"), int) or_return
	r.in_n = q.expect_int(f(row, "in_n"), int) or_return
	r.in_fault = q.expect_bool(f(row, "in_fault")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	f :: q.field_value
	i :: proc(row: q.Record, n: string) -> (int, q.Decode_Error) {
		return q.expect_int(q.field_value(row, n), int)
	}
	r.action = decode_action(row, a) or_return
	r.ok = q.expect_bool(f(row, "ok")) or_return
	r.geom[0] = i(row, "geom0") or_return
	r.geom[1] = i(row, "geom1") or_return
	r.ink[0] = q.expect_bool(f(row, "ink0")) or_return
	r.ink[1] = q.expect_bool(f(row, "ink1")) or_return
	r.live[0] = q.expect_bool(f(row, "live0")) or_return
	r.live[1] = q.expect_bool(f(row, "live1")) or_return
	r.style[0] = i(row, "style0") or_return
	r.style[1] = i(row, "style1") or_return
	r.isc[0] = i(row, "isc0") or_return
	r.isc[1] = i(row, "isc1") or_return
	r.pen = i(row, "pen") or_return
	r.scale = i(row, "scale") or_return
	r.pos = i(row, "pos") or_return
	r.retired = i(row, "retired") or_return
	r.created = i(row, "created") or_return
	r.moved = i(row, "moved") or_return
	r.destroyed = i(row, "destroyed") or_return
	r.shaped = i(row, "shaped") or_return
	r.raster = i(row, "raster") or_return
	r.upload = i(row, "upload") or_return
	r.faults = i(row, "faults") or_return
	r.closed = q.expect_bool(f(row, "closed")) or_return
	return r, nil
}

// A forwarding allocator that fails the next nonzero allocation once when armed. Frees and
// zero-size requests always forward.
Switch :: struct {
	backing:  runtime.Allocator,
	armed:    bool,
	consumed: int,
}

switch_proc :: proc(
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
	sw := (^Switch)(data)
	if sw.armed && size > 0 {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			sw.armed = false
			sw.consumed += 1
			return nil, .Out_Of_Memory
		}
	}
	return sw.backing.procedure(sw.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

State :: struct {
	gpu:       gt.Fixture,
	sess:      term.Session,
	v:         view.View,
	sw:        Switch,
	rows:      [2]uint, // document rows of the two keys
	pen:       int,
	pos:       int,
	scale:     int,
	rev:       u64,
	destroyed: int,
	closed:    bool,
	started:   bool, // the view and renderer were built
	sess_up:   bool,
	action:    Action,
	ok:        bool,
	last:      view.Stats, // statistics kept after the view is destroyed
}

fixture_output :: proc() -> string {
	b := make([dynamic]u8, 0, 2048, context.temp_allocator)
	for i in 0 ..< FIXTURE_ROWS {
		s := "\x1b[31mrow "
		append(&b, ..transmute([]u8)s)
		append(&b, u8('a' + i % 26), u8('a' + i / 26), '\x1b', '[', '0', 'm', '\n')
	}
	return string(b[:])
}

row_has_span :: proc(s: ^term.Session, row: uint) -> bool {
	doc := term.session_document(s)
	r := document.document_line_range(doc, row)
	for sp in term.session_spans(s) {
		if sp.from < r.to && sp.to > r.from {
			return true
		}
	}
	return false
}

metrics_for :: proc(s: ^State, scale: int) -> window.Metrics {
	row_h := s.v.row_h
	h := math.ceil(view.HEADER_H + 2 * view.PAD + 2.5 * row_h) // integral: exact pixels at 1x and 2x
	s.rev += 1
	return window.Metrics {
		width    = LW,
		height   = h,
		scale    = f64(scale),
		pixel_w  = int(LW) * scale,
		pixel_h  = int(h) * scale,
		revision = s.rev,
	}
}

// goto_pos scrolls so that the key at `pos` is visible and the other key lies outside the
// retained interval (more than EVICT_MARGIN rows away). The wheel event is applied once.
goto_pos :: proc(s: ^State, pos: int) -> bool {
	want := f64(s.rows[pos]) * s.v.row_h
	delta := want - s.v.scroll_y
	if delta != 0 {
		view.view_scroll(&s.v, window.Scroll{dy = -delta, precise = true})
	}
	key, other := s.rows[pos], s.rows[1 - pos]
	if !(key >= s.v.first && key < s.v.end) || s.v.end - s.v.first > 4 {
		return false
	}
	lo := s.v.first - min(s.v.first, view.EVICT_MARGIN)
	return other < lo || other >= s.v.end + view.EVICT_MARGIN
}

// set_pen toggles the fixture attributes on freshly borrowed spans of the two key rows.
set_pen :: proc(s: ^State, pen: int) {
	doc := term.session_document(&s.sess)
	spans := term.session_spans(&s.sess)
	for k in 0 ..< 2 {
		r := document.document_line_range(doc, s.rows[k])
		for &sp in spans {
			if sp.from < r.to && sp.to > r.from {
				if pen == 1 {
					sp.pen.attrs += {.Italic, .Bold}
				} else {
					sp.pen.attrs -= {.Italic, .Bold}
				}
			}
		}
	}
	s.pen = pen
}

init_fail :: proc(step: string) -> bool {
	fmt.eprintfln("replay init failed: %s", step)
	return false
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	s.action = a
	s.ok = true
	if gt.init(&s.gpu) != gt.Status.Ok {
		return init_fail("gputest init")
	}
	if term.session_init(&s.sess, term.Config{cwd = "/work/proj", home = "/home/u", generation = 1}) != term.Error.None {
		return init_fail("session_init")
	}
	s.sess_up = true
	term.session_set_focus(&s.sess, true)
	term.session_insert_text(&s.sess, "echo hi")
	req, st, _ := term.session_submit(&s.sess, 1)
	if st != term.Submit_Status.Dispatched {
		return init_fail("session_submit")
	}
	cs, _ := term.session_complete(
		&s.sess,
		term.Completion{generation = req.generation, serial = req.serial, kind = req.kind, stdout = fixture_output()},
	)
	term.request_destroy(&req)
	if cs != term.Complete_Status.Applied {
		return init_fail("session_complete")
	}
	s.sw.backing = context.allocator
	if !view.view_init(&s.v, &s.sess, runtime.Allocator{procedure = switch_proc, data = &s.sw}) {
		return init_fail("view_init")
	}
	s.v.retire_cap = 1
	if !view.view_attach_renderer(&s.v, gt.renderer(&s.gpu)) {
		return init_fail("view_attach_renderer")
	}
	s.started = true
	// The two keys: the first styled document row and the one KEY_GAP rows below it.
	first := uint(0)
	for !row_has_span(&s.sess, first) {
		first += 1
		if first >= view.view_rows(&s.v) {
			return init_fail("no styled document row")
		}
	}
	s.rows = {first, first + KEY_GAP}
	if s.rows[1] >= view.view_rows(&s.v) || !row_has_span(&s.sess, s.rows[1]) {
		fmt.eprintfln("rows=%v document rows=%d", s.rows, view.view_rows(&s.v))
		return init_fail("second key row missing or unstyled")
	}
	s.scale = 1
	if !view.view_resize(&s.v, metrics_for(s, 1)) {
		return init_fail("view_resize")
	}
	if !goto_pos(s, 0) {
		fmt.eprintfln("rows=%v first=%d end=%d scroll_y=%v", s.rows, s.v.first, s.v.end, s.v.scroll_y)
		return init_fail("goto_pos(0)")
	}
	return true
}

live_images :: proc(s: ^State) -> (n: int) {
	for k in 0 ..< 2 {
		if e, ok := s.v.cache[s.rows[k]]; ok && (e.sprite.ready || e.sprite.texture != nil) {
			n += 1
		}
	}
	return
}

lookup :: proc(s: ^State, k: int) -> ^view.Row_Entry {
	return view.view_row_entry(&s.v, s.rows[k])
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	s.action = a
	s.ok = true
	if a.in_k < 0 || a.in_k > 1 {
		return false
	}
	if s.closed {
		// After close only close itself is meaningful; everything else is refused.
		if a.op == "close" {
			return true
		}
		switch a.op {
		case "lookup", "build", "restyle", "rescale", "scroll", "evict", "clear", "collect":
			s.ok = false
			return true
		}
		return false
	}
	switch a.op {
	case "lookup":
		s.ok = lookup(s, a.in_k) != nil
	case "build":
		e := lookup(s, a.in_k)
		s.ok = e != nil
		if e != nil {
			s.sw.armed = a.in_fault
			s.ok = view.entry_ensure_sprites(&s.v, e)
			s.sw.armed = false // disarm on return even when unused
		}
	case "restyle":
		if a.in_n < 0 || a.in_n > 1 {
			return false
		}
		set_pen(s, a.in_n)
	case "rescale":
		if a.in_n != 1 && a.in_n != 2 {
			return false
		}
		if live_images(s) > 1 {
			s.ok = false // the model enables a scale change only when pins cannot race
		} else if a.in_n != s.scale {
			s.ok = view.view_resize(&s.v, metrics_for(s, a.in_n))
			if s.ok {
				s.scale = a.in_n
			}
		}
	case "scroll":
		if a.in_n < 0 || a.in_n > 1 {
			return false
		}
		if !goto_pos(s, a.in_n) {
			return false
		}
		s.pos = a.in_n
	case "evict":
		view.view_evict(&s.v)
	case "clear":
		view.view_release_rows(&s.v)
	case "collect":
		snap := window.Gpu_Snapshot{settled = true}
		if a.in_fault {
			snap.failed = 1
		}
		s.destroyed += view.view_collect(&s.v, snap)
	case "close":
		live := live_images(s)
		s.destroyed += live + len(s.v.retired)
		s.last = s.v.stats
		s.ok = view.view_destroy(&s.v)
		if s.ok {
			s.closed = true
		} else {
			return false
		}
	case:
		return false
	}
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	c :: q.check_field
	ok = c(diffs, "op", e.action.op, s.action.op) && ok
	ok = c(diffs, "in_k", e.action.in_k, s.action.in_k) && ok
	ok = c(diffs, "in_n", e.action.in_n, s.action.in_n) && ok
	ok = c(diffs, "in_fault", e.action.in_fault, s.action.in_fault) && ok
	ok = c(diffs, "ok", e.ok, s.ok || s.action.op == "init") && ok
	stats := s.last if s.closed else s.v.stats
	names_g := [2]string{"geom0", "geom1"}
	names_i := [2]string{"ink0", "ink1"}
	names_l := [2]string{"live0", "live1"}
	names_s := [2]string{"style0", "style1"}
	names_c := [2]string{"isc0", "isc1"}
	for k in 0 ..< 2 {
		geom, style, isc := 0, 0, 0
		ink, live := false, false
		if !s.closed {
			if ent, found := s.v.cache[s.rows[k]]; found {
				geom = 2 if ent.invalid else 1
				ink = ent.sprite_ok
				live = ent.sprite.ready || ent.sprite.texture != nil
				if len(ent.pieces) > 0 && .Italic in ent.pieces[0].pen.attrs {
					style = 1
				}
				isc = int(ent.scale.x)
			}
		}
		ok = c(diffs, names_g[k], e.geom[k], geom) && ok
		ok = c(diffs, names_i[k], e.ink[k], ink) && ok
		ok = c(diffs, names_l[k], e.live[k], live) && ok
		ok = c(diffs, names_s[k], e.style[k], style) && ok
		ok = c(diffs, names_c[k], e.isc[k], isc) && ok
	}
	retired := 0 if s.closed else len(s.v.retired)
	ok = c(diffs, "pen", e.pen, s.pen) && ok
	ok = c(diffs, "scale", e.scale, s.scale) && ok
	ok = c(diffs, "pos", e.pos, s.pos) && ok
	ok = c(diffs, "retired", e.retired, retired) && ok
	ok = c(diffs, "created", e.created, int(stats.sprites_made)) && ok
	ok = c(diffs, "moved", e.moved, int(stats.sprites_retired)) && ok
	ok = c(diffs, "destroyed", e.destroyed, s.destroyed) && ok
	ok = c(diffs, "shaped", e.shaped, int(stats.rows_shaped)) && ok
	ok = c(diffs, "raster", e.raster, int(stats.rows_rasterized)) && ok
	ok = c(diffs, "upload", e.upload, int(stats.sprites_made)) && ok
	ok = c(diffs, "faults", e.faults, s.sw.consumed) && ok
	ok = c(diffs, "closed", e.closed, s.closed) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	if s.started && !s.closed {
		view.view_destroy(&s.v)
	}
	if s.sess_up {
		term.session_destroy(&s.sess)
	}
	gt.destroy(&s.gpu)
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "emphasis-cache",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	os.exit(q.run_cli(driver))
}
