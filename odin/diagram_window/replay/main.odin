#+build darwin
package main

// Independent real-implementation replay of odin/diagram_window/window.qnt ITF traces.
//
// Each trace builds a fresh production Host (headless: no AppKit window, no Metal) from the
// smoke fixture: the real builtin catalog, one edit.Session, input.Controller, presenter and
// the production Lifecycle. Nothing from the expected state ever initializes or repairs the
// actual state; the only inputs are the decoded action fields (op, a, c, b).
//
// How each action reaches the production code (nothing is applied to the session, the
// lifecycle or the presenter behind the hooks' back):
//   edit, undo, redo   the production host_key hook with a synthetic key (H or V flips the
//                      selected element, Cmd+Z, Cmd+Shift+Z): translate plan, read-only and
//                      authority checks, dispatch through input.Controller and the real
//                      edit.Session, then host_after, which observes the generation and the
//                      overlay revision and calls lc_changed
//   overlay            the same hook with Cmd+A, a real selection event that changes the
//                      controller's overlay revision
//   resize             the production host_resize hook with valid or zero-extent metrics
//   busy               host_draw_nested, the path of a draw callback that finds the host busy
//   prepare            compose_prepare: input.frame_build, the key check against the live
//                      session and presenter_assemble (Metal view preparation is the only
//                      absent step in a headless host); a failed preparation is the lifecycle
//                      procedure alone, since no Metal view exists to fail
//   begin, cancel, encode, reconcile, complete, tick,
//   close, fail, drain, timeout, teardown
//                      the lifecycle procedures the draw, completion and close hooks call
//   save, save_busy    lc_save_begin / lc_save_end with the verdict of the file layer; the
//                      baseline text is refreshed from the real session exactly as host_save
//                      does after a verified replacement
//
// After every action the full post-state is read back (lifecycle fields, the element width
// from the session, the baseline width parsed from the host's baseline text, the history
// depths) and compared with the model's. The independent lc_invariants is also checked.
//
// Memory: values decoded for a step live in the driver's per-step arena. The host and its
// owners use context.allocator, which run_cli wraps in a tracking allocator; cleanup frees
// everything on every exit path.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import win ".."
import catalog "../../diagram_catalog"
import watch "../../diagram_watch"
import edit "../../diagram_edit"
import codec "../../diagram_io"
import input "../../diagram_input"
import window "../../../vendor/gekko/window"
import q "../../../vendor/raven/quint-odin"

SLOTS :: 2

Slot_E :: struct {
	ss:   int,
	inc:  int,
	seq:  int,
	ser:  int,
	sub:  bool,
}

Exp_S :: struct {
	phase:     int,
	gen:       int,
	dsc:       int,
	editable:  bool,
	demand:    int,
	ack:       int,
	has_prep:  bool,
	pgen:      int,
	pdsc:      int,
	slots:     [SLOTS]Slot_E,
	next_inc:  int,
	created:   int,
	released:  int,
	deferred:  bool,
	req:       bool,
	susp:      bool,
	wakes:     int,
	failed:    bool,
	pinned:    bool,
	violation: bool,
	clean:     bool,
	baseline:  int,
	save_off:  bool,
	saving:    bool,
	w:         int,
	bw:        int,
	undo_len:  int,
	redo_len:  int,
	pg:        int,
	pa:        bool,
	pphase:    int,
	pw:        int,
	pundo:     int,
	predo:     int,
	pclean:    bool,
	pbaseline: int,
}

Action :: struct {
	op: string,
	a:  int,
	c:  int,
	b:  bool,
}

Expected :: struct {
	action: Action,
	st:     Exp_S,
	ok:     bool,
}

// The scripted external library behind the replay host: two alternating, mutually compatible
// definitions of one shape. A reload action flips to the other one and runs the real
// host_watch_tick on a fake monotonic clock, so Pass 1, parse, merge, compatibility,
// staging, Pass 2, bind and commit are the production path.
Repl_Fake :: struct {
	bytes:     [2]string,
	allocator: mem.Allocator,
	variant: int,
	now:     u64,
}

REPL_INTERVAL :: u64(250_000_000)

// The fake, or nothing: a refused allocation releases what was built.
repl_fake_make :: proc(allocator := context.allocator) -> (^Repl_Fake, bool) {
	f, err := new(Repl_Fake, allocator)
	if err != nil {
		return nil, false
	}
	f.allocator = allocator
	asset := catalog.BUILTIN_FLOWCHART_JSONL
	first := strings.index_byte(asset, '\n')
	rest := asset[first + 1:]
	second := strings.index_byte(rest, '\n')
	line, lined := strings.replace(rest[:second + 1], "flowchart/rect", "custom/rect", 1, allocator)
	f.bytes[0] = line if lined else ""
	renamed, ok := strings.replace(line, `"name":"Rect"`, `"name":"Rect Two"`, 1, allocator)
	f.bytes[1] = renamed if ok else ""
	// Both substitutions match the asset, so each must have allocated.
	if !lined || !ok {
		repl_fake_free(f)
		return nil, false
	}
	return f, true
}

repl_fake_free :: proc(f: ^Repl_Fake) {
	if f == nil {return}
	delete(f.bytes[0], f.allocator)
	delete(f.bytes[1], f.allocator)
	free(f, f.allocator)
}

repl_ident :: proc(f: ^Repl_Fake) -> watch.Ident {
	return watch.Ident{dev = 1, ino = 1, size = i64(len(f.bytes[f.variant])), mtime_s = i64(f.variant) + 1}
}

repl_read :: proc(data: rawptr, path: string, limit: u64, a: mem.Allocator) -> (bytes: []byte, id: watch.Ident, st: watch.Read_Status) {
	f := (^Repl_Fake)(data)
	src := f.bytes[f.variant]
	out, err := make([]byte, len(src), a)
	if err != nil {return nil, {}, .Allocation}
	copy(out, src)
	return out, repl_ident(f), .Ok
}

repl_stat :: proc(data: rawptr, path: string) -> (id: watch.Ident, st: watch.Read_Status) {
	return repl_ident((^Repl_Fake)(data)), .Ok
}

State :: struct {
	fake:  ^Repl_Fake,
	// Where the fake is allocated; the context allocator when unset.
	fake_allocator: mem.Allocator,
	h:     ^win.Host,
	op:    string,
	ok:    bool,
	pg:    int, // generation before the last step
	pa:    bool, // edit authority before the last step
	// Document, history and baseline projection before the last step, read from the real host.
	pphase:    int,
	pw:        int,
	pundo:     int,
	predo:     int,
	pclean:    bool,
	pbaseline: int,
	ready: bool,
}

// Records the prior-state ghosts from the actual host snapshot, never from the expectation.
capture_prior :: proc(s: ^State) {
	h := s.h
	lc := &h.lc
	s.pg = int(lc.gen)
	s.pa = win.lc_may_edit(lc)
	s.pphase = int(lc.phase)
	snap := edit.snapshot(&h.sess)
	s.pw = element_width(snap.doc)
	info := edit.history_info(&h.sess, false)
	s.pundo = info.undo_depth
	s.predo = info.redo_depth
	s.pclean = lc.clean
	s.pbaseline = int(lc.baseline)
}

VARS := []string{"op", "a", "c", "b", "st", "ok"}
S_FIELDS := []string {
	"phase",
	"gen",
	"dsc",
	"editable",
	"demand",
	"ack",
	"hasPrep",
	"pgen",
	"pdsc",
	"slots",
	"nextInc",
	"created",
	"released",
	"deferred",
	"req",
	"susp",
	"wakes",
	"failed",
	"pinned",
	"violation",
	"clean",
	"baseline",
	"saveOff",
	"saving",
	"w",
	"bw",
	"undo",
	"redo",
	"pg",
	"pa",
	"pphase",
	"pw",
	"pundo",
	"predo",
	"pclean",
	"pbaseline",
}
SLOT_FIELDS := []string{"ss", "inc", "seq", "ser", "sub"}
OPS :: [?]string {
	"init",
	"edit",
	"undo",
	"redo",
	"overlay",
	"reload",
	"resize",
	"busy",
	"begin",
	"prepare",
	"cancel",
	"encode",
	"reconcile",
	"complete",
	"tick",
	"close",
	"fail",
	"drain",
	"timeout",
	"teardown",
	"save",
	"save_busy",
}

// ---------------------------------------------------------------------------
// Decoding

decode_slot :: proc(v: q.Value) -> (s: Slot_E, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, SLOT_FIELDS) or_return
	s.ss = q.expect_int(q.field_value(rec, "ss"), int) or_return
	s.inc = q.expect_int(q.field_value(rec, "inc"), int) or_return
	s.seq = q.expect_int(q.field_value(rec, "seq"), int) or_return
	s.ser = q.expect_int(q.field_value(rec, "ser"), int) or_return
	s.sub = q.expect_bool(q.field_value(rec, "sub")) or_return
	return s, nil
}

// The model keeps the width stacks; only their depths are observable in the session.
decode_depth :: proc(v: q.Value) -> (n: int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	for item in list {
		_ = q.expect_int(item, int) or_return
	}
	return len(list), nil
}

decode_snap :: proc(v: q.Value) -> (s: Exp_S, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	int_field :: proc(rec: q.Record, name: string) -> (int, q.Decode_Error) {
		return q.expect_int(q.field_value(rec, name), int)
	}
	bool_field :: proc(rec: q.Record, name: string) -> (bool, q.Decode_Error) {
		return q.expect_bool(q.field_value(rec, name))
	}
	s.phase = int_field(rec, "phase") or_return
	s.gen = int_field(rec, "gen") or_return
	s.dsc = int_field(rec, "dsc") or_return
	s.editable = bool_field(rec, "editable") or_return
	s.demand = int_field(rec, "demand") or_return
	s.ack = int_field(rec, "ack") or_return
	s.has_prep = bool_field(rec, "hasPrep") or_return
	s.pgen = int_field(rec, "pgen") or_return
	s.pdsc = int_field(rec, "pdsc") or_return
	slots := q.expect_list(q.field_value(rec, "slots")) or_return
	if len(slots) != SLOTS {
		return s, q.Decode_Fault{.Type_Mismatch, "slots: expected exactly two entries", 0}
	}
	for item, i in slots {
		s.slots[i] = decode_slot(item) or_return
	}
	s.next_inc = int_field(rec, "nextInc") or_return
	s.created = int_field(rec, "created") or_return
	s.released = int_field(rec, "released") or_return
	s.deferred = bool_field(rec, "deferred") or_return
	s.req = bool_field(rec, "req") or_return
	s.susp = bool_field(rec, "susp") or_return
	s.wakes = int_field(rec, "wakes") or_return
	s.failed = bool_field(rec, "failed") or_return
	s.pinned = bool_field(rec, "pinned") or_return
	s.violation = bool_field(rec, "violation") or_return
	s.clean = bool_field(rec, "clean") or_return
	s.baseline = int_field(rec, "baseline") or_return
	s.save_off = bool_field(rec, "saveOff") or_return
	s.saving = bool_field(rec, "saving") or_return
	s.w = int_field(rec, "w") or_return
	s.bw = int_field(rec, "bw") or_return
	s.undo_len = decode_depth(q.field_value(rec, "undo")) or_return
	s.redo_len = decode_depth(q.field_value(rec, "redo")) or_return
	s.pg = int_field(rec, "pg") or_return
	s.pa = bool_field(rec, "pa") or_return
	s.pphase = int_field(rec, "pphase") or_return
	s.pw = int_field(rec, "pw") or_return
	s.pundo = decode_depth(q.field_value(rec, "pundo")) or_return
	s.predo = decode_depth(q.field_value(rec, "predo")) or_return
	s.pclean = bool_field(rec, "pclean") or_return
	s.pbaseline = int_field(rec, "pbaseline") or_return
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	op := q.expect_string(q.field_value(row, "op")) or_return
	// The driver resets its decode arena between steps; keep only the literal.
	names := OPS
	for literal in names {
		if op == literal {
			r.op = literal
			break
		}
	}
	r.a = q.expect_int(q.field_value(row, "a"), int) or_return
	r.c = q.expect_int(q.field_value(row, "c"), int) or_return
	r.b = q.expect_bool(q.field_value(row, "b")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_snap(q.field_value(row, "st")) or_return
	r.ok = q.expect_bool(q.field_value(row, "ok")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Inputs: which raw fields an op reads. Everything else must be in its reset state.

Uses :: struct {
	a_lo, a_hi: int, // a is in [a_lo, a_hi]; (0, 0) when unused
	c:          bool,
	b:          bool,
}

uses_of :: proc(op: string) -> (u: Uses, known: bool) {
	switch op {
	case "init", "prepare", "resize":
		return Uses{b = true}, true
	case "edit": // 0: flip-x (key H), 1: flip-y (key V)
		return Uses{a_hi = 1}, true
	case "save":
		return Uses{a_hi = 3}, true
	case "reconcile":
		return Uses{a_hi = 3}, true
	case "begin":
		return Uses{a_lo = 1, a_hi = 4, b = true}, true
	case "cancel", "encode":
		return Uses{a_hi = 1, b = true}, true
	case "complete":
		return Uses{a_hi = 1, c = true, b = true}, true
	case "undo", "redo", "overlay", "reload", "busy", "tick", "close", "fail", "drain", "timeout", "teardown", "save_busy":
		return Uses{}, true
	}
	return {}, false
}

valid_inputs :: proc(a: Action) -> bool {
	u, known := uses_of(a.op)
	if !known {
		return false
	}
	if a.a < u.a_lo || a.a > u.a_hi {
		return false
	}
	if !u.c && a.c != 0 {
		return false
	}
	if u.c && a.c < 0 {
		return false
	}
	if !u.b && a.b {
		return false
	}
	return true
}

// ---------------------------------------------------------------------------
// The actual state in the model's terms

// The observable content of the document: the flip state of the one element (bit 0 flip-x,
// bit 1 flip-y), the model's `w`.
element_width :: proc(doc: ^edit.Doc) -> int {
	for el in doc.elements {
		if el.id == win.SMOKE_ELEMENT {
			n := 0
			if el.flip_x {
				n += 1
			}
			if el.flip_y {
				n += 2
			}
			return n
		}
	}
	return -1
}

// The flip state stored in the host's baseline text (the document at the last verified save).
baseline_width :: proc(h: ^win.Host) -> int {
	if len(h.canon) == 0 {
		return -1
	}
	pr: codec.Parse_Result
	codec.parse_doc_jsonl(h.canon, &pr, context.allocator)
	defer codec.parse_result_destroy(&pr)
	if !pr.ok {
		return -1
	}
	return element_width(&pr.doc.doc)
}

snapshot :: proc(s: ^State) -> Exp_S {
	h := s.h
	lc := &h.lc
	e: Exp_S
	e.phase = int(lc.phase)
	e.gen = int(lc.gen)
	e.dsc = int(lc.dsc)
	e.editable = lc.editable
	e.demand = int(lc.demand)
	e.ack = int(lc.ack)
	e.has_prep = lc.has_prep
	e.pgen = int(lc.prep_gen)
	e.pdsc = int(lc.prep_dsc)
	for i in 0 ..< SLOTS {
		x := lc.slots[i]
		e.slots[i] = Slot_E{ss = int(x.state), inc = int(x.inc), seq = int(x.seq), ser = int(x.serial), sub = x.has_sub}
	}
	e.next_inc = int(lc.next_inc)
	e.created = int(lc.created)
	e.released = int(lc.released)
	e.deferred = lc.deferred
	e.req = lc.req
	e.susp = lc.susp
	e.wakes = int(lc.wakes)
	e.failed = lc.failed
	e.pinned = lc.pinned
	e.violation = lc.violation
	e.clean = lc.clean
	e.baseline = int(lc.baseline)
	e.save_off = lc.save_off
	e.saving = lc.saving
	snap := edit.snapshot(&h.sess)
	e.w = element_width(snap.doc)
	e.bw = baseline_width(h)
	info := edit.history_info(&h.sess, false)
	e.undo_len = info.undo_depth
	e.redo_len = info.redo_depth
	e.pg = s.pg
	e.pa = s.pa
	e.pphase = s.pphase
	e.pw = s.pw
	e.pundo = s.pundo
	e.predo = s.predo
	e.pclean = s.pclean
	e.pbaseline = s.pbaseline
	return e
}

// ---------------------------------------------------------------------------
// Implementation steps

drop_host :: proc(s: ^State) {
	if s.h != nil {
		win.host_free(s.h)
		s.h = nil
	}
	repl_fake_free(s.fake)
	s.fake = nil
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || !valid_inputs(a) {
		return false
	}
	drop_host(s)
	h, err := win.host_make(!a.b)
	if err != nil {
		return false
	}
	fake, made := repl_fake_make(s.fake_allocator if s.fake_allocator.procedure != nil else context.allocator)
	if !made {
		win.host_free(h)
		return false
	}
	s.fake = fake
	h.reader = watch.Reader {
		data = s.fake,
		read = repl_read,
		stat = repl_stat,
	}
	h.fake_clock = true
	libs := []string{"replay-lib.jsonl"}
	if !win.host_open_document(h, win.SMOKE_FIXTURE, "replay", libs) {
		win.host_free(h)
		return false
	}
	// Controller state the model abstracts: the canvas viewport and the selection the flip keys
	// act on. Both are set by the real controller before the lifecycle's first observation
	// and the lifecycle is then started again, so the model's initial state is exact.
	_ = input.controller_set_viewport(&h.ctrl, {win.HEADLESS_METRICS.width, win.HEADLESS_METRICS.height})
	sel: input.Outcome
	st := input.handle_event(&h.ctrl, input.Key_Event{cmd = .Select_All}, &sel, h.allocator)
	input.outcome_destroy(&sel)
	if st != .Ok || len(input.controller_selection(&h.ctrl)) != 1 || !win.lc_open(&h.lc, h.binding.session_epoch, !h.read_only) {
		win.host_free(h)
		return false
	}
	s.h = h
	s.ready = true
	s.op = "init"
	s.ok = true
	capture_prior(s)
	return true
}

// One synthetic key through the production key hook. The authority, read-only and
// lifecycle checks are the hook's own; the replay never calls them first.
press :: proc(h: ^win.Host, code: u16, mods: window.Modifiers = {}) {
	_ = win.host_key(nil, h, window.Key{kind = .Down, key_code = code, modifiers = mods})
}

generation :: proc(h: ^win.Host) -> u64 {
	return edit.snapshot(&h.sess).generation
}

// A document change is observed, not asserted: the generation moved.
apply_edit :: proc(h: ^win.Host, k: int) -> bool {
	before := generation(h)
	press(h, window.KEY_H if k == 0 else window.KEY_V)
	return generation(h) != before
}

apply_history :: proc(h: ^win.Host, undo: bool) -> bool {
	before := generation(h)
	if undo {
		press(h, window.KEY_Z, {.Command})
	} else {
		press(h, window.KEY_Z, {.Command, .Shift})
	}
	return generation(h) != before
}

// A display request caused by a real selection event, which changes only the overlay.
apply_overlay :: proc(h: ^win.Host) -> bool {
	before := h.display_requests
	press(h, window.KEY_A, {.Command})
	return h.display_requests > before
}

// A catalog reload through the production transaction: the scripted external file flips to the
// other compatible definition, the fake clock advances one poll interval and host_watch_tick
// runs Pass 1, parse, merge, compatibility, staging, Pass 2, bind and commit.
apply_reload :: proc(s: ^State) -> bool {
	h, f := s.h, s.fake
	f.variant = 1 - f.variant // the external file changes to the other compatible definition
	f.now += REPL_INTERVAL
	h.clock_value = f.now
	if win.host_watch_tick(h, f.now) == .Committed {
		return true
	}
	f.variant = 1 - f.variant // not published: the file is again what the watcher has active
	return false
}

// A draw callback that finds the host busy. The section is entered by hand (an AppKit
// callback during a title update does the same) and left without the unwind wake: the model's
// own `tick` action is that wake.
apply_busy :: proc(h: ^win.Host) -> bool {
	h.redraw_pending = false
	h.busy = true
	_ = win.host_draw_nested(h)
	h.busy = false
	retained := h.redraw_pending
	h.redraw_pending = false
	return retained
}

// The real frame, key check and presenter assembly. `good` false stands for a failed Metal
// view preparation, which a headless host cannot produce: only the lifecycle sees it.
apply_prepare :: proc(h: ^win.Host, good: bool) -> bool {
	if !good {
		win.lc_prepared(&h.lc, false)
		return true
	}
	_, err := win.compose_prepare(h, win.HEADLESS_METRICS, nil)
	return err == .None
}

metrics_for :: proc(valid: bool) -> window.Metrics {
	m := win.HEADLESS_METRICS
	if !valid {
		m.width = 0
		m.pixel_w = 0
	}
	return m
}

apply_save :: proc(h: ^win.Host, code: int) -> bool {
	verdicts := [4]win.Save_Result{.Verified, .Conflict, .Pre_Rename, .Uncertain}
	if code < 0 || code >= len(verdicts) || win.lc_save_begin(&h.lc) != .Granted {
		return false
	}
	verdict := verdicts[code]
	if verdict == .Verified {
		fresh, ok := win.canonical_text(h)
		if !ok {
			win.lc_save_end(&h.lc, .Pre_Rename, h.lc.clean)
			return false
		}
		delete(h.canon, h.allocator)
		h.canon = fresh
	}
	win.lc_save_end(&h.lc, verdict, win.canon_equal(h))
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !valid_inputs(a) {
		return false
	}
	if a.op == "init" {
		if s.h != nil && s.h.lc.phase != .Destroyed {
			return false // reopening is only legal after a full teardown
		}
		return apply_init(s, a)
	}
	if s.h != nil && s.ready {
		capture_prior(s) // a rejected call on a destroyed host still has a prior state
	}
	if !s.ready || s.h == nil || s.h.lc.phase == .Destroyed {
		return false
	}
	h := s.h
	lc := &h.lc
	capture_prior(s)
	ok := false
	switch a.op {
	case "edit":
		ok = apply_edit(h, a.a)
	case "undo":
		ok = apply_history(h, true)
	case "redo":
		ok = apply_history(h, false)
	case "overlay":
		ok = apply_overlay(h)
	case "reload":
		ok = apply_reload(s)
	case "resize":
		before := h.display_requests
		win.host_resize(nil, h, metrics_for(a.b))
		ok = h.display_requests > before
	case "busy":
		ok = apply_busy(h)
	case "begin":
		d, _ := win.lc_begin_draw(lc, u32(a.a), a.b)
		ok = d == .Go
	case "prepare":
		ok = apply_prepare(h, a.b)
	case "cancel":
		was := lc.slots[a.a].state == .Reserved
		if was {
			// A permanent failure (a.b) fails the lifecycle inside lc_cancel_draw itself.
			win.lc_cancel_draw(lc, a.a, !a.b)
		}
		ok = was
	case "encode":
		ok = win.lc_encoded(lc, a.a, a.b)
	case "reconcile":
		_ = win.lc_reconcile(lc, u32(a.a))
		ok = true
	case "complete":
		ok = win.lc_complete(lc, a.a, u64(a.c), a.b) == .Done
	case "tick":
		ok = win.lc_tick(lc)
	case "close":
		win.lc_close(lc)
		ok = true
	case "fail":
		win.lc_fail(lc)
		ok = true
	case "drain":
		ok = win.lc_drain(lc)
	case "timeout":
		win.lc_timeout(lc)
		ok = true
	case "teardown":
		ok = win.lc_teardown(lc)
	case "save":
		ok = apply_save(h, a.a)
	case "save_busy":
		if win.lc_save_begin(lc) != .Granted {
			ok = false
		} else if win.lc_save_begin(lc) != .Busy {
			return false // a nested save must be refused
		} else {
			win.lc_save_end(lc, .Pre_Rename, win.canon_equal(h))
			ok = true
		}
	case:
		return false
	}
	s.op = a.op
	s.ok = ok
	return true
}

// ---------------------------------------------------------------------------
// Comparison

compare_snap :: proc(diffs: ^[dynamic]q.Field_Diff, e: Exp_S, a: Exp_S) -> bool {
	ok := true
	f :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, e, a: $T) -> bool {
		return q.check_field(diffs, fmt.tprintf("st.%s", name), e, a)
	}
	ok = f(diffs, "phase", e.phase, a.phase) && ok
	ok = f(diffs, "gen", e.gen, a.gen) && ok
	ok = f(diffs, "dsc", e.dsc, a.dsc) && ok
	ok = f(diffs, "editable", e.editable, a.editable) && ok
	ok = f(diffs, "demand", e.demand, a.demand) && ok
	ok = f(diffs, "ack", e.ack, a.ack) && ok
	ok = f(diffs, "hasPrep", e.has_prep, a.has_prep) && ok
	ok = f(diffs, "pgen", e.pgen, a.pgen) && ok
	ok = f(diffs, "pdsc", e.pdsc, a.pdsc) && ok
	for i in 0 ..< SLOTS {
		n := fmt.tprintf("slots[%d]", i)
		ok = f(diffs, fmt.tprintf("%s.ss", n), e.slots[i].ss, a.slots[i].ss) && ok
		ok = f(diffs, fmt.tprintf("%s.inc", n), e.slots[i].inc, a.slots[i].inc) && ok
		ok = f(diffs, fmt.tprintf("%s.seq", n), e.slots[i].seq, a.slots[i].seq) && ok
		ok = f(diffs, fmt.tprintf("%s.ser", n), e.slots[i].ser, a.slots[i].ser) && ok
		ok = f(diffs, fmt.tprintf("%s.sub", n), e.slots[i].sub, a.slots[i].sub) && ok
	}
	ok = f(diffs, "nextInc", e.next_inc, a.next_inc) && ok
	ok = f(diffs, "created", e.created, a.created) && ok
	ok = f(diffs, "released", e.released, a.released) && ok
	ok = f(diffs, "deferred", e.deferred, a.deferred) && ok
	ok = f(diffs, "req", e.req, a.req) && ok
	ok = f(diffs, "susp", e.susp, a.susp) && ok
	ok = f(diffs, "wakes", e.wakes, a.wakes) && ok
	ok = f(diffs, "failed", e.failed, a.failed) && ok
	ok = f(diffs, "pinned", e.pinned, a.pinned) && ok
	ok = f(diffs, "violation", e.violation, a.violation) && ok
	ok = f(diffs, "clean", e.clean, a.clean) && ok
	ok = f(diffs, "baseline", e.baseline, a.baseline) && ok
	ok = f(diffs, "saveOff", e.save_off, a.save_off) && ok
	ok = f(diffs, "saving", e.saving, a.saving) && ok
	ok = f(diffs, "w", e.w, a.w) && ok
	ok = f(diffs, "bw", e.bw, a.bw) && ok
	ok = f(diffs, "undo", e.undo_len, a.undo_len) && ok
	ok = f(diffs, "redo", e.redo_len, a.redo_len) && ok
	ok = f(diffs, "pg", e.pg, a.pg) && ok
	ok = f(diffs, "pa", e.pa, a.pa) && ok
	ok = f(diffs, "pphase", e.pphase, a.pphase) && ok
	ok = f(diffs, "pw", e.pw, a.pw) && ok
	ok = f(diffs, "pundo", e.pundo, a.pundo) && ok
	ok = f(diffs, "predo", e.predo, a.predo) && ok
	ok = f(diffs, "pclean", e.pclean, a.pclean) && ok
	ok = f(diffs, "pbaseline", e.pbaseline, a.pbaseline) && ok
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	ok = q.check_field(diffs, "ok", e.ok, s.ok) && ok
	if s.h == nil {
		return false
	}
	ok = compare_snap(diffs, e.st, snapshot(s)) && ok
	inv, why := win.lc_invariants(&s.h.lc)
	ok = q.check_field(diffs, fmt.tprintf("lc_invariants(%s)", why), true, inv) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	drop_host(s)
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "window",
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
