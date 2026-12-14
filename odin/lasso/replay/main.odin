package main

// Independent real-controller replay of odin/lasso/session.qnt ITF traces.
//
// Every trace gets a fresh lasso.Controller built only from decoded action
// inputs (op, ihas, isr, ifr, isn, iblk, iold). Nothing from the expected
// state initializes or repairs the controller. The typed dispatch calls the
// production operations (controller_start/move/release/publish/tick/escape)
// with concrete fixtures: local samples (0,0), (100,0) then (100,100); the
// surface is built from the frame and snapshot revisions (0 = absent, 1 and
// 2 select the fixture contents of session.qnt) and iblk (the snapshot holds
// block 7). After init and every action the post-state is observed from the
// controller and from the events it returned, and compared with phase, token,
// stored samples, ticks, start revision, the step's terminal event (including
// the extracted selection content) and the per-token terminal-event history.
//
// Memory: values decoded for a step live in the driver's per-step arena. The
// controller and every emitted selection use context.allocator, wrapped by
// run_cli in a tracking allocator; cleanup releases everything.

import "core:mem"
import "core:os"
import lasso ".."
import q "../../../vendor/raven/quint-odin"

VARS := []string{"op", "ihas", "isr", "ifr", "isn", "iblk", "iold", "s"}
S_FIELDS := []string{"phase", "token", "n", "ticks", "srev", "ev", "hist"}
EV_FIELDS := []string{"k", "tok", "why", "sel"}
MAX_TOK :: 3

// Fixtures by revision: index 0 is revision 1, index 1 is revision 2.
TARGETS := [2][1]lasso.Target {
	{{box = {60, 10, 70, 20}, kind = .Text, id = 7, from = 0, to = 1}},
	{{box = {60, 10, 70, 20}, kind = .Text, id = 7, from = 5, to = 6}},
}
BLOCKS := [2][1]lasso.Block{{{7, "One. Two."}}, {{7, "Uno. Dos."}}}

Action :: struct {
	op:                                   string,
	ihas, isr, ifr, isn, iblk, iold:      int,
}

Ev :: struct {
	k, tok, why, sel: int,
}

Obs :: struct {
	phase, token, n, ticks, srev: int,
	ev:                           Ev,
	hist:                         []int,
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
	s.phase = q.expect_int(q.field_value(rec, "phase"), int) or_return
	s.token = q.expect_int(q.field_value(rec, "token"), int) or_return
	s.n = q.expect_int(q.field_value(rec, "n"), int) or_return
	s.ticks = q.expect_int(q.field_value(rec, "ticks"), int) or_return
	s.srev = q.expect_int(q.field_value(rec, "srev"), int) or_return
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
	r.ihas = q.expect_int(q.field_value(row, "ihas"), int) or_return
	r.isr = q.expect_int(q.field_value(row, "isr"), int) or_return
	r.ifr = q.expect_int(q.field_value(row, "ifr"), int) or_return
	r.isn = q.expect_int(q.field_value(row, "isn"), int) or_return
	r.iblk = q.expect_int(q.field_value(row, "iblk"), int) or_return
	r.iold = q.expect_int(q.field_value(row, "iold"), int) or_return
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
	c:      lasso.Controller,
	up:     bool,
	op:     string, // a literal from the dispatch table
	sample: int, // index of the next local sample of the current stroke
	ev:     Ev, // terminal event of the last step, derived from the controller
	hist:   [MAX_TOK]int,
	inputs: Action, // echoed from the action; compared against the trace
}

sample_at :: proc(j: int) -> lasso.Point {
	switch j {
	case 0:
		return lasso.Point{0, 0}
	case 1:
		return lasso.Point{100, 0}
	}
	return lasso.Point{100, 100}
}

make_surface :: proc(fr, sn, blk: int) -> lasso.Surface {
	s: lasso.Surface
	if fr > 0 {
		s.frame = lasso.Frame{u64(fr), TARGETS[fr - 1][:]}
	}
	if sn > 0 {
		blocks: []lasso.Block
		if blk == 1 {
			blocks = BLOCKS[sn - 1][:]
		}
		s.snapshot = lasso.Snapshot{u64(sn), blocks}
	}
	return s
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

// Content code of an emitted selection, from the real extracted bytes and
// ranges: 1 "One." (7,0,4), 2 " Dos." (7,4,9), 9 anything else.
content_code :: proc(sel: lasso.Selection) -> int {
	if len(sel.ranges) != 1 || len(sel.media) != 0 || !sel.has_crop {
		return 9
	}
	r := sel.ranges[0]
	if sel.text == "One." && r == (lasso.Text_Range{7, 0, 4}) {
		return 1
	}
	if sel.text == " Dos." && r == (lasso.Text_Range{7, 4, 9}) {
		return 2
	}
	return 9
}

// Records the step's event and consumes its selection.
record :: proc(s: ^State, ev: lasso.Event) {
	s.ev = {}
	switch ev.kind {
	case .None:
	case .Emitted:
		s.ev = Ev{1, int(ev.token), 0, content_code(ev.selection)}
	case .Cancelled:
		s.ev = Ev{2, int(ev.token), why_code(ev.reason), 0}
	}
	if ev.kind != .None && ev.token >= 1 && ev.token <= MAX_TOK {
		s.hist[ev.token - 1] += 1
	}
	sel := ev.selection
	lasso.selection_destroy(&sel)
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || a.ihas != 0 || a.isr != 0 || a.ifr != 0 || a.isn != 0 || a.iblk != 0 || a.iold != 0 {
		return false
	}
	lasso.controller_init(&s.c, context.allocator)
	s.up = true
	s.op = "init"
	s.inputs = a
	return true
}

in_range :: proc(v, hi: int) -> bool {
	return v >= 0 && v <= hi
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.up || !in_range(a.ihas, 1) || !in_range(a.isr, 2) || !in_range(a.ifr, 2) || !in_range(a.isn, 2) || !in_range(a.iblk, 1) || !in_range(a.iold, 1) {
		return false
	}
	s.ev = {}
	s.inputs = a
	c := &s.c
	surface := make_surface(a.ifr, a.isn, a.iblk)
	switch a.op {
	case "start":
		if a.ifr != 0 || a.isn != 0 || a.iblk != 0 || a.iold != 0 || (a.ihas == 0 && a.isr != 0) {
			return false
		}
		point: Maybe(lasso.Point)
		if a.ihas == 1 {
			point = sample_at(0)
		}
		revision: Maybe(u64)
		if a.isr > 0 {
			revision = u64(a.isr)
		}
		before := c.token
		ev, err := lasso.controller_start(c, point, revision)
		if err != .None {
			return false
		}
		if c.token != before {
			s.sample = 1
		}
		record(s, ev)
		s.op = "start"
	case "move":
		if a.isr != 0 || a.ifr != 0 || a.isn != 0 || a.iblk != 0 || a.iold != 0 {
			return false
		}
		point: Maybe(lasso.Point)
		if a.ihas == 1 {
			point = sample_at(s.sample)
		}
		before := len(lasso.controller_points(c))
		if lasso.controller_move(c, point) != .None {
			return false
		}
		if len(lasso.controller_points(c)) > before {
			s.sample += 1
		}
		s.op = "move"
	case "release":
		if a.isr != 0 || a.iold != 0 {
			return false
		}
		last: Maybe(lasso.Point)
		if a.ihas == 1 {
			last = sample_at(s.sample)
		}
		ev, err := lasso.controller_release(c, last, surface)
		if err != .None {
			return false
		}
		record(s, ev)
		s.op = "release"
	case "publish", "tick":
		if a.ihas != 0 || a.isr != 0 || (a.iold == 1 && c.token == 0) {
			return false
		}
		token := c.token
		if a.iold == 1 {
			token -= 1 // the previous stroke's delayed event
		}
		ev: lasso.Event
		err: lasso.Error
		if a.op == "publish" {
			ev, err = lasso.controller_publish(c, token, surface)
			s.op = "publish"
		} else {
			ev, err = lasso.controller_tick(c, token, surface)
			s.op = "tick"
		}
		if err != .None {
			return false
		}
		record(s, ev)
	case "escape":
		if a.ihas != 0 || a.isr != 0 || a.ifr != 0 || a.isn != 0 || a.iblk != 0 || a.iold != 0 {
			return false
		}
		record(s, lasso.controller_escape(c))
		s.op = "escape"
	case:
		return false
	}
	return true
}

observe_srev :: proc(c: ^lasso.Controller) -> int {
	if r, ok := c.start_revision.?; ok {
		return int(r)
	}
	return 0
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	ok = q.check_field(diffs, "ihas", e.action.ihas, s.inputs.ihas) && ok
	ok = q.check_field(diffs, "isr", e.action.isr, s.inputs.isr) && ok
	ok = q.check_field(diffs, "ifr", e.action.ifr, s.inputs.ifr) && ok
	ok = q.check_field(diffs, "isn", e.action.isn, s.inputs.isn) && ok
	ok = q.check_field(diffs, "iblk", e.action.iblk, s.inputs.iblk) && ok
	ok = q.check_field(diffs, "iold", e.action.iold, s.inputs.iold) && ok
	x := e.st
	ok = q.check_field(diffs, "s.phase", x.phase, int(s.c.phase)) && ok
	ok = q.check_field(diffs, "s.token", x.token, int(s.c.token)) && ok
	ok = q.check_field(diffs, "s.n", x.n, len(lasso.controller_points(&s.c))) && ok
	ok = q.check_field(diffs, "s.ticks", x.ticks, int(s.c.ticks)) && ok
	ok = q.check_field(diffs, "s.srev", x.srev, observe_srev(&s.c)) && ok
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
		lasso.controller_destroy(&s.c)
	}
	s^ = {}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "lasso",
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
