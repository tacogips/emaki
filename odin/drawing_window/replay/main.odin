#+build darwin
package main

// Independent real-implementation replay of odin/drawing_window/window.qnt ITF traces.
//
// Each trace builds a fresh production Host (headless: no AppKit window, no Metal) over the
// built-in demo: the real document owner, drawing_input.Controller, layout and the production
// Lifecycle. Nothing from the expected state ever initializes or repairs the actual state;
// the only inputs are the decoded action fields (op, a, c, b).
//
// How each action reaches the production code (nothing is applied to the document, the
// lifecycle or the layout behind the hooks' back):
//   stroke        the production pointer hook: Down, Drag and Up with the Rect tool (commit), or
//                 Down, Drag and the Escape key (cancelled)
//   zoom, tool    a click on the real toolbar cell through the pointer hook (press, release,
//                 activation); zoom toggles between Zoom_Plus and Zoom_Minus by the observed
//                 camera, tool toggles Rect and Ellipse
//   undo, redo    the production key hook with Cmd-Z and Cmd-Shift-Z
//   resize        the production host_resize hook with valid or zero-extent metrics (every call
//                 differs from the previous sample, so it is never coalesced as a repeat)
//   busy          host_draw_nested, the path of a draw callback that finds the host busy
//   prepare       the lifecycle stamp alone: a headless host has no Metal view to prepare
//   begin, cancel, encode, reconcile, complete, tick, fail, drain, timeout, teardown
//                 the lifecycle procedures the draw, completion and close hooks call
//   close         lc_request_close, the decision the host's close hook asks for
//   save, save_busy
//                 lc_save_begin / lc_save_end with the verdict of the file layer; the baseline
//                 snapshot is refreshed from the real document exactly as host_save does after
//                 a verified replacement
//
// After every action the full post-state is read back (lifecycle fields, the shape count and
// camera of the live canvas, the baseline shape count and camera decoded from the document's
// canonical baseline bytes, the history depths, the layout validity) and compared with the
// model's. The independent lc_invariants is also checked.
//
// Memory: values decoded for a step live in the driver's per-step arena. The host and its
// owners use context.allocator, which run_cli wraps in a tracking allocator; cleanup frees
// everything on every exit path.

import "core:fmt"
import "core:mem"
import "core:os"
import win ".."
import d "../../drawing"
import c "../../rich_codec"
import window "../../../vendor/gekko/window"
import q "../../../vendor/raven/quint-odin"

SLOTS :: 2
MODEL_BIG :: 1000000 // the model's ceiling for the production limit (max(u64))
SMALL_LIMIT :: 6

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
	lim:       int,
	vl:        bool,
	w:         int,
	bw:        int,
	cam:       int,
	bcam:      int,
	undo_len:  int,
	redo_len:  int,
	discard:   bool,
	vetoes:    int,
	pg:        int,
	pa:        bool,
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

State :: struct {
	h:     ^win.Host,
	op:    string,
	ok:    bool,
	pg:    int, // generation before the last step
	pa:    bool, // edit authority before the last step
	base:  int, // shapes of the demo canvas at open: the model counts from zero
	rv:    int, // valid resize samples so far (alternates the size)
	ri:    int, // invalid resize samples so far (alternates the height)
	ready: bool,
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
	"lim",
	"vl",
	"w",
	"bw",
	"cam",
	"bcam",
	"undo",
	"redo",
	"discard",
	"vetoes",
	"pg",
	"pa",
}
SLOT_FIELDS := []string{"ss", "inc", "seq", "ser", "sub"}
OPS :: [?]string {
	"init",
	"stroke",
	"zoom",
	"tool",
	"undo",
	"redo",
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

// The model keeps the count stacks; only their depths are observable in the controller.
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
	s.lim = int_field(rec, "lim") or_return
	s.vl = bool_field(rec, "vl") or_return
	s.w = int_field(rec, "w") or_return
	s.bw = int_field(rec, "bw") or_return
	s.cam = int_field(rec, "cam") or_return
	s.bcam = int_field(rec, "bcam") or_return
	s.undo_len = decode_depth(q.field_value(rec, "undo")) or_return
	s.redo_len = decode_depth(q.field_value(rec, "redo")) or_return
	s.discard = bool_field(rec, "discard") or_return
	s.vetoes = int_field(rec, "vetoes") or_return
	s.pg = int_field(rec, "pg") or_return
	s.pa = bool_field(rec, "pa") or_return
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
	case "prepare", "resize", "close":
		return Uses{b = true}, true
	case "init": // a: 0 production limit, 1 limit 6; b: editable
		return Uses{a_hi = 1, b = true}, true
	case "stroke": // 0 commit, 1 cancelled
		return Uses{a_hi = 1}, true
	case "save":
		return Uses{a_hi = 3}, true
	case "reconcile":
		return Uses{a_hi = 3}, true
	case "begin":
		return Uses{a_lo = 1, a_hi = 3, b = true}, true
	case "cancel", "encode":
		return Uses{a_hi = 1, b = true}, true
	case "complete":
		return Uses{a_hi = 1, c = true, b = true}, true
	case "zoom", "tool", "undo", "redo", "busy", "tick", "fail", "drain", "timeout", "teardown", "save_busy":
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

// The camera of the toolbar's zoom toggled once is 1; the identity zoom is 0.
camera_step :: proc(cam: d.Canvas_Camera) -> int {
	return 1 if cam.zoom > 1 else 0
}

shape_total :: proc(h: ^win.Host) -> int {
	return len(d.shapes(win.host_canvas(h)))
}

// The shape count and camera stored in the document's canonical baseline bytes.
baseline_content :: proc(h: ^win.Host) -> (shapes: int, cam: int, ok: bool) {
	canon := c.json(&h.doc.canon)
	if len(canon) == 0 {
		return -1, -1, false
	}
	env: c.Doc_Envelope
	if err := c.decode(&env, canon, context.allocator); err.code != .None {
		return -1, -1, false
	}
	defer c.destroy(&env)
	view := c.view(&env)
	if len(view.canvases) == 0 {
		return -1, -1, false
	}
	return len(d.shapes(&view.canvases[0])), camera_step(view.canvases[0].camera), true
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
	e.lim = MODEL_BIG if lc.limit == max(u64) else int(lc.limit)
	e.vl = h.layout.valid
	e.w = shape_total(h) - s.base
	e.cam = camera_step(win.host_canvas(h).camera)
	bs, bc, bok := baseline_content(h)
	e.bw = bs - s.base if bok else -1
	e.bcam = bc
	e.undo_len, e.redo_len = win.history(h)
	e.discard = lc.discard
	e.vetoes = int(lc.vetoes)
	e.pg = s.pg
	e.pa = s.pa
	return e
}

// ---------------------------------------------------------------------------
// Implementation steps

drop_host :: proc(s: ^State) {
	if s.h != nil {
		win.host_free(s.h)
		s.h = nil
	}
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || !valid_inputs(a) {
		return false
	}
	drop_host(s)
	h, err := win.host_make(.Demo, !a.b)
	if err != nil {
		return false
	}
	if !win.host_open_demo(h) {
		win.host_free(h)
		return false
	}
	// Valid metrics make the layout drawable, and an editable session selects the Rect tool the
	// strokes use. Both go through the production hooks. The lifecycle is then started again, so
	// the model's initial state (generation, descriptor and demand all 1) is exact.
	win.host_resize(nil, h, win.HEADLESS_METRICS)
	if !h.read_only {
		win.press_ctl(h, .Rect)
	}
	limit := u64(0)
	if a.a == 1 {
		limit = SMALL_LIMIT
	}
	if !h.layout.valid || h.lc.phase != .Live || !win.lc_open(&h.lc, h.lc.epoch, !h.read_only, limit) {
		win.host_free(h)
		return false
	}
	h.gen_seq = h.lc.gen
	h.route = .None
	h.display_requests = 0
	s.h = h
	s.ready = true
	s.op = "init"
	s.ok = true
	s.rv = 0
	s.ri = 0
	s.base = shape_total(h)
	s.pg = int(h.lc.gen)
	s.pa = win.lc_may_edit(&h.lc)
	return true
}

generation :: proc(h: ^win.Host) -> u64 {
	return h.lc.gen
}

// A stroke through the pointer hook. The observed result is whether a display was requested.
apply_stroke :: proc(h: ^win.Host, cancelled: bool) -> bool {
	before := h.display_requests
	win.drag_rect_events(h, cancelled)
	return h.display_requests > before
}

// A click on a toolbar cell through the pointer hook (press, release, activation).
apply_click :: proc(h: ^win.Host, ctl: win.Ctl) -> bool {
	before := h.display_requests
	win.press_ctl(h, ctl)
	return h.display_requests > before
}

apply_zoom :: proc(h: ^win.Host) -> bool {
	ctl := win.Ctl.Zoom_Plus
	if camera_step(win.host_canvas(h).camera) == 1 {
		ctl = .Zoom_Minus
	}
	return apply_click(h, ctl)
}

apply_tool :: proc(h: ^win.Host) -> bool {
	ctl := win.Ctl.Rect
	if !h.read_only && win.host_facts(h).tool == .Rect {
		ctl = .Ellipse
	}
	return apply_click(h, ctl)
}

apply_history :: proc(h: ^win.Host, undo: bool) -> bool {
	before := h.display_requests
	if undo {
		_ = win.key(h, window.KEY_Z, {.Command})
	} else {
		_ = win.key(h, window.KEY_Z, {.Command, .Shift})
	}
	return h.display_requests > before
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

// A successful preparation publishes the stamp; a headless host has no Metal view, so the
// stamp is the whole of the step (and a failed preparation changes nothing).
apply_prepare :: proc(h: ^win.Host, good: bool) -> bool {
	win.lc_prepared(&h.lc, good)
	return true
}

// Valid samples alternate the size and invalid samples alternate the height, so each one
// differs from the previous sample and is never treated as a repeat.
metrics_for :: proc(s: ^State, valid: bool) -> window.Metrics {
	m := win.HEADLESS_METRICS
	if valid {
		s.rv += 1
		if s.rv % 2 == 1 {
			m.width = 1040
			m.height = 680
			m.pixel_w = 1040
			m.pixel_h = 680
		}
	} else {
		s.ri += 1
		m.width = 0
		m.pixel_w = 0
		if s.ri % 2 == 0 {
			m.height = 700
			m.pixel_h = 700
		}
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
		fresh: c.Encoded
		if !win.doc_encode_current(&h.doc, &fresh) {
			win.lc_save_end(&h.lc, .Pre_Rename, !win.doc_dirty(&h.doc))
			return false
		}
		c.encoded_destroy(&h.doc.canon)
		h.doc.canon = fresh
	}
	win.lc_save_end(&h.lc, verdict, !win.doc_dirty(&h.doc))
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
	if !s.ready || s.h == nil || s.h.lc.phase == .Destroyed {
		return false
	}
	h := s.h
	lc := &h.lc
	s.pg = int(lc.gen)
	s.pa = win.lc_may_edit(lc)
	ok := false
	switch a.op {
	case "stroke":
		ok = apply_stroke(h, a.a == 1)
	case "zoom":
		ok = apply_zoom(h)
	case "tool":
		ok = apply_tool(h)
	case "undo":
		ok = apply_history(h, true)
	case "redo":
		ok = apply_history(h, false)
	case "resize":
		before := h.display_requests
		win.host_resize(nil, h, metrics_for(s, a.b))
		ok = h.display_requests > before
	case "busy":
		ok = apply_busy(h)
	case "begin":
		dec, _ := win.lc_begin_draw(lc, u32(a.a), a.b)
		ok = dec == .Go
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
		ok = win.lc_request_close(lc, a.b) == .Closed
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
			win.lc_save_end(lc, .Pre_Rename, !win.doc_dirty(&h.doc))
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
	ok = f(diffs, "lim", e.lim, a.lim) && ok
	ok = f(diffs, "vl", e.vl, a.vl) && ok
	ok = f(diffs, "w", e.w, a.w) && ok
	ok = f(diffs, "bw", e.bw, a.bw) && ok
	ok = f(diffs, "cam", e.cam, a.cam) && ok
	ok = f(diffs, "bcam", e.bcam, a.bcam) && ok
	ok = f(diffs, "undo", e.undo_len, a.undo_len) && ok
	ok = f(diffs, "redo", e.redo_len, a.redo_len) && ok
	ok = f(diffs, "discard", e.discard, a.discard) && ok
	ok = f(diffs, "vetoes", e.vetoes, a.vetoes) && ok
	ok = f(diffs, "pg", e.pg, a.pg) && ok
	ok = f(diffs, "pa", e.pa, a.pa) && ok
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
	// The controller stays the one writer bound to live[0] at every step of a session.
	if s.h.lc.phase != .Destroyed {
		ok = q.check_field(diffs, "host_single_authority", true, win.host_single_authority(s.h)) && ok
	}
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
