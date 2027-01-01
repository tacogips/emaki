#+build darwin
package main

// Independent real-implementation replay of odin/strip_window/window.qnt ITF traces.
//
// Each trace builds a fresh production Host (headless: no AppKit window, no Metal) with a
// recording environment and a counting text backend, using the production Lifecycle. Nothing
// from the expected state ever initializes or repairs the actual state; the only inputs are
// the decoded action fields (op, a, c, b).
//
// How each action reaches the production code:
//   change     host_damage (content only) or lc_changed with the host's display request for the
//              descriptor-only and both variants, exactly as host_metrics_apply and the child
//              damage path call it
//   resize     the production host_resize with valid or zero-extent metrics (pixel sizes vary
//              per call so every resize is a real change)
//   busy       host_begin_attempt entered while the host is held: the nested-draw path
//   begin, prepare, cancel, encode, reconcile, complete, tick, drain, timeout, teardown
//              the lifecycle procedures the draw, completion and close hooks call
//   close, fail  host_close and host_fail
//
// After every action the full post-state is read back (lifecycle fields) and compared with the
// model's. The independent lc_invariants is also checked.

import "core:fmt"
import "core:mem"
import "core:os"
import gtext "../../../vendor/gekko/text"
import q "../../../vendor/raven/quint-odin"
import strip "../../strip"
import ctl "../../strip_controller"
import win ".."

SLOTS :: 2

Slot_E :: struct {
	ss:  int,
	inc: int,
	seq: int,
	ser: int,
	sub: bool,
}

Exp_S :: struct {
	phase:     int,
	gen:       int,
	dsc:       int,
	demand:    int,
	ack:       int,
	has_prep:  bool,
	pgen:      int,
	pdsc:      int,
	slots:     [SLOTS]Slot_E,
	next_inc:  int,
	created:   int,
	released:  int,
	cache_wait: int,
	deferred:  bool,
	req:       bool,
	susp:      bool,
	wakes:     int,
	failed:    bool,
	pinned:    bool,
	violation: bool,
	pg:        int,
	// Controller-facing scenario fields, read from the second (seeded) production host.
	dl:        int, // pending wheel deadline, 0 none
	arms:      int,
	cancels:   int,
	svc:       int,
	cap:       bool, // window capture held
	rep:       int, // synthetic pairs delivered
	rdrop:     int, // synthetic pairs dropped
	sl:        bool, // scenario host live
	act:       bool, // window active
	tm:        int, // last accepted clock value (echo of the inputs)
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

Fake :: struct {
	displays: int,
}

State :: struct {
	h:       ^win.Host,
	fake:    ^Fake,
	op:      string,
	ok:      bool,
	pg:      int, // generation before the last step
	ready:   bool,
	tick:    int, // makes every resize a distinct metrics sample
	// The scenario host: a second production host with four panes, one committed frame and
	// an active window, driven by the controller-facing ops only.
	sh:      ^win.Host,
	sfake:   ^Fake,
	sseq:    u32, // window submission sequence of the scenario host
	ptok:    u64, // physical event tokens
	tm:      int, // last accepted clock value echoed from the inputs
	old_tok: ctl.Timer_Token, // the token a wheel update superseded
	has_old: bool,
}

VARS := []string{"op", "a", "c", "b", "st", "ok"}
S_FIELDS := []string {
	"phase",
	"gen",
	"dsc",
	"demand",
	"ack",
	"hasPrep",
	"pgen",
	"pdsc",
	"slots",
	"nextInc",
	"created",
	"released",
	"cacheWait",
	"deferred",
	"req",
	"susp",
	"wakes",
	"failed",
	"pinned",
	"violation",
	"pg",
	"dl",
	"arms",
	"cancels",
	"svc",
	"cap",
	"rep",
	"rdrop",
	"sl",
	"act",
	"tm",
}
SLOT_FIELDS := []string{"ss", "inc", "seq", "ser", "sub"}
OPS :: [?]string {
	"init",
	"change",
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
	"wheel",
	"timer",
	"stale",
	"rdown",
	"rup",
	"sdraw",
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
	s.cache_wait = int_field(rec, "cacheWait") or_return
	s.deferred = bool_field(rec, "deferred") or_return
	s.req = bool_field(rec, "req") or_return
	s.susp = bool_field(rec, "susp") or_return
	s.wakes = int_field(rec, "wakes") or_return
	s.failed = bool_field(rec, "failed") or_return
	s.pinned = bool_field(rec, "pinned") or_return
	s.violation = bool_field(rec, "violation") or_return
	s.pg = int_field(rec, "pg") or_return
	s.dl = int_field(rec, "dl") or_return
	s.arms = int_field(rec, "arms") or_return
	s.cancels = int_field(rec, "cancels") or_return
	s.svc = int_field(rec, "svc") or_return
	s.cap = bool_field(rec, "cap") or_return
	s.rep = int_field(rec, "rep") or_return
	s.rdrop = int_field(rec, "rdrop") or_return
	s.sl = bool_field(rec, "sl") or_return
	s.act = bool_field(rec, "act") or_return
	s.tm = int_field(rec, "tm") or_return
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
	case "init", "busy", "tick", "close", "fail", "drain", "timeout", "teardown":
		return Uses{}, true
	case "wheel", "timer", "stale", "rdown", "sdraw":
		return Uses{c = true}, true
	case "rup":
		return Uses{a_hi = 5, c = true}, true
	case "prepare", "resize":
		return Uses{b = true}, true
	case "change":
		return Uses{a_hi = 2}, true
	case "reconcile":
		return Uses{a_hi = 3}, true
	case "begin":
		return Uses{a_lo = 1, a_hi = 3, b = true}, true
	case "cancel", "encode":
		return Uses{a_hi = 1, b = true}, true
	case "complete":
		return Uses{a_hi = 1, c = true, b = true}, true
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
// The recording environment

fake_display :: proc(user: rawptr) {
	(^Fake)(user).displays += 1
}

fake_make :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: win.Text_Made, ok: bool) {
	return win.Text_Made{sprite = gtext.Sprite{ready = true}, bytes = 64, ascent = 10, descent = 3, advance = 7}, true
}

fake_destroy_sprite :: proc(user: rawptr, sprite: ^gtext.Sprite) {}

METRICS :: win.Metrics_In {
	width    = 960,
	height   = 600,
	scale    = 1,
	pixel_w  = 960,
	pixel_h  = 600,
	revision = 1,
}

// ---------------------------------------------------------------------------
// The actual state in the model's terms

snapshot :: proc(s: ^State) -> Exp_S {
	lc := &s.h.lc
	e: Exp_S
	e.phase = int(lc.phase)
	e.gen = int(lc.gen)
	e.dsc = int(lc.dsc)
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
	e.cache_wait = int(lc.cache_wait)
	e.deferred = lc.deferred
	e.req = lc.req
	e.susp = lc.susp
	e.wakes = int(lc.wakes)
	e.failed = lc.failed
	e.pinned = lc.pinned
	e.violation = lc.violation
	e.pg = s.pg
	if s.sh != nil {
		sh := s.sh
		if sh.sched.has {
			e.dl = int(sh.sched.deadline)
		}
		e.arms = sh.cnt.arms
		e.cancels = sh.cnt.cancels
		e.svc = sh.cnt.timer_services
		e.cap = sh.win_capture
		e.rep = sh.cnt.replays
		e.rdrop = sh.cnt.replays_dropped
		e.sl = win.host_live(sh)
		e.act = sh.active
	}
	e.tm = s.tm
	return e
}

// ---------------------------------------------------------------------------
// Implementation steps

// Destroys the host. A pinned or occupied lifecycle (a trace that ended mid-flight) is
// completed first: this is cleanup, never part of a replayed step.
drop_host :: proc(s: ^State) {
	drop_one(s.h)
	s.h = nil
	drop_one(s.sh)
	s.sh = nil
	if s.fake != nil {
		free(s.fake)
		s.fake = nil
	}
	if s.sfake != nil {
		free(s.sfake)
		s.sfake = nil
	}
}

// Completes every unfinished slot, then destroys and frees one host.
drop_one :: proc(h: ^win.Host) {
	if h == nil {
		return
	}
	h.busy = false
	lc := &h.lc
	for i in 0 ..< SLOTS {
		if lc.slots[i].state == .Reserved {
			win.lc_cancel_draw(lc, i, true)
		} else if lc.slots[i].state != .Free {
			_ = win.host_complete(h, i, lc.slots[i].inc, true)
		}
	}
	lc.pinned = false
	h.leaked = false
	_ = win.host_destroy(h)
	free(h)
}

fake_env :: proc(f: ^Fake) -> win.Env {
	return win.Env {
		user = f,
		display = fake_display,
		text = win.Text_Backend{user = f, make = fake_make, destroy = fake_destroy_sprite},
	}
}

// One committed frame on the scenario host: begin, encode, end, reconcile, complete. It
// republishes the hits a pixel-only resize invalidated.
scenario_draw :: proc(s: ^State, now: u64) -> bool {
	h := s.sh
	s.sseq += 1
	att, idx := win.host_begin_attempt(h, now, s.sseq, h.metrics)
	if att != .Go {
		return false
	}
	if !win.host_encoded(h, idx) {
		win.host_encode_failed(h, idx, now)
		win.host_end_attempt(h, now)
		return false
	}
	win.host_end_attempt(h, now)
	win.host_reconcile(h, s.sseq)
	for i in 0 ..< SLOTS {
		if h.lc.slots[i].state == .Submitted {
			_ = win.host_complete(h, i, h.lc.slots[i].inc, true)
		}
	}
	return true
}

// A seeded, measured, active host with one committed frame: the fixture of the host tests
// (960 x 600, four one-third panes, focus on column 0, hits published).
setup_scenario :: proc(s: ^State) -> bool {
	f := new(Fake)
	h := new(win.Host)
	if win.host_init(h, fake_env(f), win.host_default_config()) != .Ok {
		free(h)
		free(f)
		return false
	}
	s.sh = h
	s.sfake = f
	s.sseq = 0
	s.has_old = false
	win.host_resize(h, METRICS, 0)
	for _ in 0 ..< 4 {
		reg := win.Registration {
			kind  = .Custom,
			title = "t",
			width = strip.proportion(1, 3),
		}
		if _, st := win.host_add_pane(h, reg, 0); st != .Ok {
			return false
		}
	}
	if win.host_command(h, strip.cmd_focus_column(0), 0) != .Ok {
		return false
	}
	win.host_focus(h, true, 0)
	return scenario_draw(s, 0)
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || !valid_inputs(a) {
		return false
	}
	drop_host(s)
	f := new(Fake)
	h := new(win.Host)
	env := fake_env(f)
	if win.host_init(h, env, win.host_default_config()) != .Ok {
		free(h)
		free(f)
		return false
	}
	// The model starts from the lifecycle's own opening state; the metrics the host already
	// knows are recorded without touching the lifecycle so the first resize is a real change.
	h.metrics = METRICS
	h.have_metrics = true
	s.h = h
	s.fake = f
	s.ready = true
	s.op = "init"
	s.ok = true
	s.pg = int(h.lc.gen)
	s.tick = 0
	s.tm = 0
	s.ptok = 0
	if !setup_scenario(s) {
		drop_host(s)
		s.ready = false
		return false
	}
	return true
}

metrics_for :: proc(s: ^State, valid: bool) -> win.Metrics_In {
	s.tick += 1
	m := METRICS
	m.pixel_w = 1000 + s.tick
	m.pixel_h = 600
	if !valid {
		// Descriptor-only suspension. Logical bounds changes also trigger a controller measurement.
		m.pixel_h = 0
	}
	return m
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
	before := s.fake.displays
	ok := false
	switch a.op {
	case "change":
		switch a.a {
		case 0:
			win.host_damage(h)
		case:
			if win.lc_changed(lc, a.a != 1, a.a != 0) {
				win.host_request_display(h)
			}
		}
		ok = s.fake.displays > before
	case "resize":
		win.host_resize(h, metrics_for(s, a.b), 0)
		ok = s.fake.displays > before
	case "busy":
		h.busy = true
		att, _ := win.host_begin_attempt(h, 0, 0, METRICS)
		h.busy = false
		ok = att == .Nested
	case "begin":
		d, _ := win.lc_begin_draw(lc, u32(a.a), a.b)
		ok = d == .Go
	case "prepare":
		win.lc_prepared(lc, a.b)
		ok = true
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
		win.host_close(h)
		ok = true
	case "fail":
		win.host_fail(h)
		ok = true
	case "drain":
		ok = win.lc_drain(lc)
	case "timeout":
		win.lc_timeout(lc)
		ok = true
	case "teardown":
		ok = lc.phase == .Drained && win.host_destroy(h)
	case "wheel", "timer", "stale", "rdown", "rup", "sdraw":
		sok, handled := apply_scenario(s, a)
		if !handled {
			return false
		}
		ok = sok
		if ok && a.op != "stale" {
			s.tm = a.c // the controller clock advanced to the input's time
		}
	case:
		return false
	}
	s.op = a.op
	s.ok = ok
	return true
}

// The controller-facing ops, applied to the scenario host through its public procedures:
// the same wheel, timer, pointer, focus, resize and close entry points the native hooks call.
// The only substituted facts are the clock value and the physical event tokens. Whether the
// step took effect is read from what the production host did (counters and state), never
// from the expectation.
SCENARIO_POS :: [2]f64{400, 100} // over the middle pane of the four-pane fixture

apply_scenario :: proc(s: ^State, a: Action) -> (ok: bool, handled: bool) {
	h := s.sh
	if h == nil {
		return false, false
	}
	now := u64(a.c)
	switch a.op {
	case "wheel":
		if h.sched.has {
			s.old_tok = h.sched.token
			s.has_old = true
		}
		arms := h.cnt.arms
		_ = win.host_wheel(h, win.Wheel_In{pos = {10, 100}, dx = -100, precise = true}, now)
		return h.sched.has && h.cnt.arms == arms + 1, true
	case "timer":
		svc := h.cnt.timer_services
		win.host_timer(h, now)
		return h.cnt.timer_services == svc + 1, true
	case "stale":
		if !s.has_old {
			return false, true
		}
		res := ctl.timer(&h.ctl, s.old_tok, now)
		return res.status == .Stale, true
	case "rdown":
		s.ptok += 1
		_ = win.host_pointer(
			h,
			win.Pointer_In{phase = .Down, button = .Right, pos = SCENARIO_POS, click_count = 1, token = s.ptok},
			now,
		)
		return h.win_capture, true
	case "rup":
		return apply_release(s, a.a, now), true
	case "sdraw":
		return scenario_draw(s, now), true
	}
	return false, false
}

// The release variants: the plain click, a pan, and the three late arrivals that exercise the
// unwind order (a blur, a pixel-only resize or a close latched while the up is retained).
apply_release :: proc(s: ^State, v: int, now: u64) -> bool {
	h := s.sh
	up := win.Pointer_In{phase = .Up, button = .Right, pos = SCENARIO_POS, click_count = 1}
	replays, dropped := h.cnt.replays, h.cnt.replays_dropped
	switch v {
	case 0:
		_ = win.host_pointer(h, up, now)
		return !h.win_capture && h.cnt.replays == replays + 1 && h.cnt.replays_dropped == dropped
	case 1:
		moved := win.Pointer_In{phase = .Move, button = .Right, pos = {460, 100}, any_button = true}
		_ = win.host_pointer(h, moved, now)
		up.pos = {460, 100}
		_ = win.host_pointer(h, up, now)
		return !h.win_capture && h.cnt.replays == replays && h.cnt.replays_dropped == dropped
	case 3:
		h.busy = true // a dispatch is running: the up is retained, the blur latched
		_ = win.host_pointer(h, up, now)
		win.host_focus(h, false, now)
		win.host_leave(h, now)
		return !h.win_capture && !h.active && h.cnt.replays == replays && h.cnt.replays_dropped == dropped
	case 4:
		m := h.metrics
		m.pixel_w += 1 // pixel-only: the logical size is unchanged, hits are invalidated
		m.revision += 1
		h.busy = true
		_ = win.host_pointer(h, up, now)
		win.host_resize(h, m, now)
		win.host_leave(h, now)
		return !h.win_capture && h.cnt.replays == replays && h.cnt.replays_dropped == dropped + 1
	case 5:
		h.busy = true
		_ = win.host_pointer(h, up, now)
		win.host_close(h)
		win.host_leave(h, now)
		return !win.host_live(h) && h.pend_up == nil && h.cnt.replays == replays && h.cnt.replays_dropped == dropped
	}
	return false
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
	ok = f(diffs, "cacheWait", e.cache_wait, a.cache_wait) && ok
	ok = f(diffs, "deferred", e.deferred, a.deferred) && ok
	ok = f(diffs, "req", e.req, a.req) && ok
	ok = f(diffs, "susp", e.susp, a.susp) && ok
	ok = f(diffs, "wakes", e.wakes, a.wakes) && ok
	ok = f(diffs, "failed", e.failed, a.failed) && ok
	ok = f(diffs, "pinned", e.pinned, a.pinned) && ok
	ok = f(diffs, "violation", e.violation, a.violation) && ok
	ok = f(diffs, "pg", e.pg, a.pg) && ok
	ok = f(diffs, "dl", e.dl, a.dl) && ok
	ok = f(diffs, "arms", e.arms, a.arms) && ok
	ok = f(diffs, "cancels", e.cancels, a.cancels) && ok
	ok = f(diffs, "svc", e.svc, a.svc) && ok
	ok = f(diffs, "cap", e.cap, a.cap) && ok
	ok = f(diffs, "rep", e.rep, a.rep) && ok
	ok = f(diffs, "rdrop", e.rdrop, a.rdrop) && ok
	ok = f(diffs, "sl", e.sl, a.sl) && ok
	ok = f(diffs, "act", e.act, a.act) && ok
	ok = f(diffs, "tm", e.tm, a.tm) && ok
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
	if s.sh != nil {
		sinv, swhy := win.lc_invariants(&s.sh.lc)
		ok = q.check_field(diffs, fmt.tprintf("scenario lc_invariants(%s)", swhy), true, sinv) && ok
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
