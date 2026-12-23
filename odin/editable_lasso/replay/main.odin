package main

// Independent replay of odin/editable_lasso/editable.qnt ITF traces through
// the public editable_lasso operations.
//
// Every trace gets a fresh Attachment built only from decoded action inputs
// (op, isrc, ireq). Nothing from the expected state initializes or repairs the
// attachment. The driver owns a source revision (the owner an edit advances)
// and the fixture texts. After init and every action the post-state is
// observed from the attachment (presence, stamp, live frame, block text, phase,
// token, ticks, stored samples, pending request, wake count, tried stamp) and
// from the sink (deliveries and the step's terminal event, including the real
// extracted selection bytes), then compared with the model.
//
// Limits. The owner here is a counter, not a workspace pane. Real pane edits
// and real Gekko painting are covered by the darwin consumer, not here.

import "core:mem"
import "core:os"
import el ".."
import "../../lasso"
import q "../../../vendor/raven/quint-odin"

VARS := []string{"op", "isrc", "ireq", "s"}
S_FIELDS := []string{"life", "epoch", "surf", "pub", "psrc", "osrc", "phase", "n", "ticks", "tok", "armed", "seq", "wakes", "tried", "dels", "ev", "hist"}
EV_FIELDS := []string{"k", "tok", "why", "sel"}
MAX_TOK :: 3

TEXT := [3]string{"Aé猫. Next.", "Aé猫! Next.", "Aé猫? Next."}

Action :: struct {
	op:         string,
	isrc, ireq: int,
}

Ev :: struct {
	k, tok, why, sel: int,
}

Obs :: struct {
	life, epoch, surf, pub, psrc, osrc, phase, n, ticks, tok, armed, seq, wakes, tried, dels: int,
	ev:   Ev,
	hist: []int,
}

Expected :: struct {
	action: Action,
	st:     Obs,
}

decode_ev :: proc(v: q.Value) -> (e: Ev, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, EV_FIELDS) or_return
	e.k = q.expect_int(q.field_value(rec, "k"), int) or_return
	e.tok = q.expect_int(q.field_value(rec, "tok"), int) or_return
	e.why = q.expect_int(q.field_value(rec, "why"), int) or_return
	e.sel = q.expect_int(q.field_value(rec, "sel"), int) or_return
	return e, nil
}

decode_state :: proc(v: q.Value, a: mem.Allocator) -> (s: Obs, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	s.life = q.expect_int(q.field_value(rec, "life"), int) or_return
	s.epoch = q.expect_int(q.field_value(rec, "epoch"), int) or_return
	s.surf = q.expect_int(q.field_value(rec, "surf"), int) or_return
	s.pub = q.expect_int(q.field_value(rec, "pub"), int) or_return
	s.psrc = q.expect_int(q.field_value(rec, "psrc"), int) or_return
	s.osrc = q.expect_int(q.field_value(rec, "osrc"), int) or_return
	s.phase = q.expect_int(q.field_value(rec, "phase"), int) or_return
	s.n = q.expect_int(q.field_value(rec, "n"), int) or_return
	s.ticks = q.expect_int(q.field_value(rec, "ticks"), int) or_return
	s.tok = q.expect_int(q.field_value(rec, "tok"), int) or_return
	s.armed = q.expect_int(q.field_value(rec, "armed"), int) or_return
	s.seq = q.expect_int(q.field_value(rec, "seq"), int) or_return
	s.wakes = q.expect_int(q.field_value(rec, "wakes"), int) or_return
	s.tried = q.expect_int(q.field_value(rec, "tried"), int) or_return
	s.dels = q.expect_int(q.field_value(rec, "dels"), int) or_return
	s.ev = decode_ev(q.field_value(rec, "ev")) or_return
	list := q.expect_list(q.field_value(rec, "hist")) or_return
	s.hist = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		s.hist[i] = q.expect_int(item, int) or_return
	}
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.isrc = q.expect_int(q.field_value(row, "isrc"), int) or_return
	r.ireq = q.expect_int(q.field_value(row, "ireq"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_state(q.field_value(row, "s"), a) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	a:     el.Attachment,
	up:    bool,
	base:  u64, // lifetime of the first attachment of this trace
	osrc:  int, // the owner's source revision, advanced only by edit
	op:    string,
	step:  Action,
	ev:    Ev, // terminal event of the last step, derived from the sink
	count: int, // cumulative deliveries
	hist:  [MAX_TOK]int,
}

inputs_for :: proc(src: int) -> el.Inputs {
	return el.Inputs {
		source = u64(src),
		layout = 1,
		pass = 1,
		heights = 1,
		font = 1,
		gutter = 34,
		bounds = {0, 0, 400, 200},
		clip = {0, 0, 400, 200},
		extent = {400, 200},
		pixels = {800, 400},
		scale = 2,
	}
}

sample_at :: proc(j: int) -> lasso.Point {
	switch j {
	case 0:
		return {0, 0}
	case 1:
		return {200, 0}
	case 2:
		return {200, 200}
	}
	return {0, 200}
}

why_code :: proc(r: lasso.Cancel_Reason) -> int {
	switch r {
	case .None:
		return 0
	case .Escape:
		return 1
	case .Invalid_Polygon:
		return 2
	case .Stale_Layout:
		return 3
	}
	return -1
}

// Content code from the real extracted bytes and ranges: 1..3 for the three
// fixture sentences (byte range 0..7 of block 1), 9 for anything else.
content_code :: proc(sel: lasso.Selection) -> int {
	if len(sel.ranges) != 1 || len(sel.media) != 0 || !sel.has_crop || sel.ranges[0] != (lasso.Text_Range{1, 0, 7}) {
		return 9
	}
	switch sel.text {
	case "Aé猫.":
		return 1
	case "Aé猫!":
		return 2
	case "Aé猫?":
		return 3
	}
	return 9
}

sink :: proc(user: rawptr, ev: ^lasso.Event) {
	s := (^State)(user)
	s.count += 1
	switch ev.kind {
	case .None:
	case .Emitted:
		s.ev = Ev{1, int(ev.token), 0, content_code(ev.selection)}
	case .Cancelled:
		s.ev = Ev{2, int(ev.token), why_code(ev.reason), 0}
	}
	if ev.token >= 1 && ev.token <= MAX_TOK {
		s.hist[ev.token - 1] += 1
	}
}

attach :: proc(s: ^State) -> bool {
	if el.attach(&s.a, context.allocator, el.Sink{s, sink}) != .None {
		return false
	}
	s.up = true
	return true
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || a.isrc != 0 || a.ireq != 0 {
		return false
	}
	if !attach(s) {
		return false
	}
	s.base = s.a.lifetime
	s.op = "init"
	s.step = a
	return true
}

publish_fixture :: proc(s: ^State, src: int) -> el.Error {
	tg := [1]lasso.Target{{box = {30, 20, 60, 40}, kind = .Text, id = 1, from = 3, to = 6}}
	bl := [2]lasso.Block{{0, "前"}, {1, TEXT[src]}}
	return el.publish(&s.a, inputs_for(src), inputs_for(s.osrc), tg[:], bl[:])
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.up || a.isrc < 0 || a.isrc > 2 || a.ireq < 0 || a.ireq > 2 {
		return false
	}
	s.ev = {}
	s.step = a
	s.op = a.op
	now := inputs_for(s.osrc)
	c := &s.a.controller
	switch a.op {
	case "down":
		busy := lasso.controller_phase(c) == .Drawing
		err := el.down(&s.a, now, sample_at(0))
		if err != (.Busy if busy else .None) {
			return false
		}
	case "move":
		if el.move(&s.a, sample_at(len(lasso.controller_points(c)))) != .None {
			return false
		}
	case "up":
		if el.up(&s.a, now, sample_at(len(lasso.controller_points(c)))) != .None {
			return false
		}
	case "publish":
		err := publish_fixture(s, a.isrc)
		if err != .None && !(err == .Invalid_Data && a.isrc != s.osrc) {
			return false
		}
	case "notice":
		if el.publication_changed(&s.a, now) != .None {
			return false
		}
	case "prepared":
		req: el.Request
		switch a.ireq {
		case 0:
			r, ok := el.wake_pending(&s.a)
			req = r if ok else el.Request{s.a.lifetime, 0}
		case 1:
			req = el.Request{s.a.lifetime, s.a.armed + 7}
		case 2:
			req = el.Request{s.a.lifetime - 1, s.a.armed}
		}
		if el.prepared_frame(&s.a, now, req) != .None {
			return false
		}
	case "escape":
		if el.escape(&s.a) != .None {
			return false
		}
	case "blur":
		if el.blur(&s.a) != .None {
			return false
		}
	case "revoke":
		if el.revoke(&s.a) != .None {
			return false
		}
	case "edit":
		s.osrc += 1
	case "reattach":
		el.detach(&s.a)
		s.up = false
		if !attach(s) {
			return false
		}
		s.hist = {}
	case:
		return false
	}
	return true
}

b2i :: proc(b: bool) -> int {
	return 1 if b else 0
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	x := e.st
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	ok = q.check_field(diffs, "isrc", e.action.isrc, s.step.isrc) && ok
	ok = q.check_field(diffs, "ireq", e.action.ireq, s.step.ireq) && ok
	ok = q.check_field(diffs, "s.osrc", x.osrc, s.osrc) && ok
	now := inputs_for(s.osrc)
	st, present := el.stamp(&s.a)
	_, fst, live := el.frame(&s.a, now)
	txt := 0
	if live {
		text, tok := el.block_text(&s.a, now, fst, 1)
		if tok {
			for t, i in TEXT {
				if text == t {
					txt = i + 1
				}
			}
		}
	}
	want_live := x.pub == 1 && x.psrc == x.osrc
	want_txt := x.psrc + 1 if want_live else 0
	// Presence and identity first: the intended first mismatch of a missing
	// revision or lifetime check is the live frame right after an edit.
	ok = q.check_field(diffs, "s.pub", x.pub, b2i(present)) && ok
	ok = q.check_field(diffs, "s.live", b2i(want_live), b2i(live)) && ok
	ok = q.check_field(diffs, "s.txt", want_txt, txt) && ok
	ok = q.check_field(diffs, "s.life", x.life, int(s.a.lifetime - s.base) + 1) && ok
	ok = q.check_field(diffs, "s.epoch", x.epoch, int(s.a.epoch)) && ok
	ok = q.check_field(diffs, "s.surf", x.surf, int(s.a.surface)) && ok
	if present {
		ok = q.check_field(diffs, "s.stamp", x.surf, int(st.surface)) && ok
	}
	ok = q.check_field(diffs, "s.phase", x.phase, int(el.phase(&s.a))) && ok
	ok = q.check_field(diffs, "s.tok", x.tok, int(el.token(&s.a))) && ok
	ok = q.check_field(diffs, "s.n", x.n, len(lasso.controller_points(&s.a.controller))) && ok
	ok = q.check_field(diffs, "s.ticks", x.ticks, int(el.ticks(&s.a))) && ok
	req, armed := el.wake_pending(&s.a)
	ok = q.check_field(diffs, "s.armed", x.armed, int(req.seq) if armed else 0) && ok
	ok = q.check_field(diffs, "s.seq", x.seq, int(s.a.seq)) && ok
	ok = q.check_field(diffs, "s.wakes", x.wakes, int(s.a.wakes)) && ok
	tried := int(s.a.stamp_tried.surface) if s.a.tried_valid else 0
	ok = q.check_field(diffs, "s.tried", x.tried, tried) && ok
	ok = q.check_field(diffs, "s.dels", x.dels, s.count) && ok
	ok = q.check_field(diffs, "s.ev.k", x.ev.k, s.ev.k) && ok
	ok = q.check_field(diffs, "s.ev.tok", x.ev.tok, s.ev.tok) && ok
	ok = q.check_field(diffs, "s.ev.why", x.ev.why, s.ev.why) && ok
	ok = q.check_field(diffs, "s.ev.sel", x.ev.sel, s.ev.sel) && ok
	ok = q.check_list(diffs, "s.hist", x.hist, s.hist[:]) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	if s.up {
		el.detach(&s.a)
	}
	s^ = {}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "editable_lasso",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = apply_init,
		apply_step = apply_step,
		compare = compare,
		action_name = action_name,
		cleanup = cleanup,
	}
}

main :: proc() {
	os.exit(q.run_cli(driver()))
}
