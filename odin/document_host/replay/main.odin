package main

// Replay input and publication ITF traces. A publication stamp is identified
// by the sample that published it, independently of the view's pass serial.
//
// ITF is decoded here with core:encoding/json only. The replay never imports vendor/raven.
// Each trace starts from the zero Vim_State. Only the decoded action fields (op, key, ctrl) reach
// the production reducer `document_host.vim_step`. The projected state (phase, count, digits), the
// previous phase and the effect (action, motion, count) are derived from the returned Vim_Step and
// compared with the trace after initialization and after every step. Nothing from the expected
// state is ever copied into the implementation.
//
// Run: python3 -B odin/document_host/check.py   (quint test --backend rust writes the traces).

import dh ".."
import dv "../../document_view"
import "../../heightmap"
import "../../lasso"
import "../../stream"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"

VARS := []string{"op", "key", "ctrl", "pre", "phase", "count", "digits", "act", "motion", "mcount"}

Row :: struct {
	op:                  string,
	key:                 int,
	ctrl:                bool,
	pre, phase, count:   int,
	digits:              bool,
	act, motion, mcount: int,
}

Coverage :: struct {
	traces, steps, moves, denied, consumed, doc_start, capped, ctrl_redo, reject_g, reject_arg: int,
}

coverage: Coverage

State :: struct {
	ready: bool,
	vim:   dh.Vim_State,
	pre:   dh.Vim_Phase,
	step:  dh.Vim_Step,
	op:    string,
	key:   int,
	ctrl:  bool,
}

Failure :: struct {
	kind:  string, // READ, PARSE, BAD_TRACE, DECODE, ACTION_REJECTED or STATE_MISMATCH
	step:  int,
	field: string,
	text:  string,
}

fail :: proc(f: ^Failure, kind: string, step: int, field, text: string) -> bool {
	f^ = Failure{kind, step, field, text}
	return false
}

int_of :: proc(v: json.Value) -> (n: int, ok: bool) {
	obj, is_obj := v.(json.Object)
	if !is_obj || len(obj) != 1 {
		return 0, false
	}
	big, has := obj["#bigint"]
	if !has {
		return 0, false
	}
	str, is_str := big.(json.String)
	if !is_str || len(str) == 0 || len(str) > 10 {
		return 0, false
	}
	for c in str {
		if c < '0' || c > '9' {
			return 0, false
		}
	}
	out := 0
	for c in str {
		out = out * 10 + int(c - '0')
	}
	return out, true
}

decode_row :: proc(v: json.Value, f: ^Failure, step: int) -> (r: Row, ok: bool) {
	obj, is_obj := v.(json.Object)
	if !is_obj {
		return r, fail(f, "DECODE", step, "", "state is not an object")
	}
	// Exactly the model variables plus #meta; an unknown or missing variable is a decode error.
	for k in obj {
		known := k == "#meta"
		for name in VARS {
			known = known || k == name
		}
		if !known {
			return r, fail(f, "DECODE", step, "schema", "unexpected field")
		}
	}
	for name in VARS {
		if name not_in obj {
			return r, fail(f, "DECODE", step, name, "missing field")
		}
	}
	op, op_ok := obj["op"].(json.String)
	ctrl, ctrl_ok := obj["ctrl"].(json.Boolean)
	digits, digits_ok := obj["digits"].(json.Boolean)
	if !op_ok || !ctrl_ok || !digits_ok {
		return r, fail(f, "DECODE", step, "op/ctrl/digits", "wrong type")
	}
	r.op, r.ctrl, r.digits = op, bool(ctrl), bool(digits)
	Dst :: struct {
		name: string,
		dst:  ^int,
	}
	ints := [?]Dst {
		{"key", &r.key},
		{"pre", &r.pre},
		{"phase", &r.phase},
		{"count", &r.count},
		{"act", &r.act},
		{"motion", &r.motion},
		{"mcount", &r.mcount},
	}
	for e in ints {
		n, nok := int_of(obj[e.name])
		if !nok {
			return r, fail(f, "DECODE", step, e.name, "not a #bigint")
		}
		e.dst^ = n
	}
	return r, true
}

apply_init :: proc(s: ^State, r: Row) -> bool {
	if r.op != "init" || r.key != 0 || r.ctrl {
		return false
	}
	s^ = State {
		ready = true,
		op    = "init",
	}
	coverage.traces += 1
	return true
}

apply_step :: proc(s: ^State, r: Row) -> bool {
	if !s.ready || r.op != "key" || r.key < 0x20 || r.key > 0x10FFFF {
		return false
	}
	s.pre = s.vim.phase
	s.step = dh.vim_step(s.vim, rune(r.key), r.ctrl)
	s.vim = s.step.state
	s.op, s.key, s.ctrl = "key", r.key, r.ctrl
	coverage.steps += 1
	switch s.step.action {
	case .Consumed:
		coverage.consumed += 1
	case .Denied:
		coverage.denied += 1
	case .Move:
		coverage.moves += 1
	}
	if s.step.action == .Move && s.step.motion == .Doc_Start {
		coverage.doc_start += 1
	}
	if s.vim.count == dh.COUNT_MAX {
		coverage.capped += 1
	}
	if r.ctrl && r.key == 'r' {
		coverage.ctrl_redo += 1
	}
	if s.pre == .Reject_G {
		coverage.reject_g += 1
	}
	if s.pre == .Reject_Argument {
		coverage.reject_arg += 1
	}
	return true
}

b2i :: proc(b: bool) -> int {
	return 1 if b else 0
}

// compare reports the first differing projected field. Implementation values come only from s.
compare :: proc(s: ^State, e: Row, f: ^Failure, step: int) -> bool {
	Check :: struct {
		name:     string,
		expected: int,
		actual:   int,
	}
	checks := [?]Check {
		{"key", e.key, s.key},
		{"ctrl", b2i(e.ctrl), b2i(s.ctrl)},
		{"pre", e.pre, int(s.pre)},
		{"phase", e.phase, int(s.vim.phase)},
		{"count", e.count, int(s.vim.count)},
		{"digits", b2i(e.digits), b2i(s.vim.digits)},
		{"act", e.act, int(s.step.action)},
		{"motion", e.motion, int(s.step.motion)},
		{"mcount", e.mcount, int(s.step.count)},
	}
	if e.op != s.op {
		return fail(f, "STATE_MISMATCH", step, "op", fmt.aprintf("expected %q actual %q", e.op, s.op))
	}
	for c in checks {
		if c.expected != c.actual {
			return fail(f, "STATE_MISMATCH", step, c.name, fmt.aprintf("expected %d actual %d", c.expected, c.actual))
		}
	}
	return true
}

// ITF may reorder declarations. Each declared variable must occur exactly once.
valid_schema :: proc(vars: json.Array, names: []string) -> bool {
	if len(vars) != len(names) {
		return false
	}
	for name in names {
		count := 0
		for v in vars {
			key, ok := v.(json.String)
			if !ok {
				return false
			}
			if key == name {
				count += 1
			}
		}
		if count != 1 {
			return false
		}
	}
	return true
}

replay_trace :: proc(path: string, f: ^Failure) -> bool {
	data, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil {
		return fail(f, "READ", 0, "", path)
	}
	defer delete(data)
	root, perr := json.parse(data, .JSON, false, context.allocator)
	if perr != .None {
		return fail(f, "PARSE", 0, "", path)
	}
	defer json.destroy_value(root)
	obj, is_obj := root.(json.Object)
	if !is_obj {
		return fail(f, "BAD_TRACE", 0, "", "root is not an object")
	}
	vars, vars_ok := obj["vars"].(json.Array)
	states, states_ok := obj["states"].(json.Array)
	if !vars_ok || !states_ok || len(states) < 2 || !valid_schema(vars, VARS) {
		return fail(f, "BAD_TRACE", 0, "", "invalid schema or fewer than two states")
	}
	st := State{}
	for v, i in states {
		row, ok := decode_row(v, f, i)
		if !ok {
			return false
		}
		if i == 0 {
			if !apply_init(&st, row) {
				return fail(f, "ACTION_REJECTED", i, "op", "init rejected")
			}
		} else if !apply_step(&st, row) {
			return fail(f, "ACTION_REJECTED", i, "op", "step rejected")
		}
		if !compare(&st, row, f, i) {
			return false
		}
	}
	return true
}

coverage_ok :: proc(c: Coverage) -> bool {
	return c.moves > 0 && c.denied > 0 && c.consumed > 0 && c.doc_start > 0 && c.ctrl_redo > 0 && c.reject_g > 0 && c.reject_arg > 0
}

REQUIRE_COVERAGE_AT :: 20 // traces

// ---------------------------------------------------------------------------
// Publication model replay (publication.qnt): drives real Host sample/stage/
// measure/publish/invalidate/bind transitions and compares every projected
// field after each step. Expected values never enter the driver state.

VARS_PUB := []string {
	"op", "old", "serial", "prevSerial", "gen", "version", "open", "installed", "staged", "measured",
	"settled", "stampSerial", "err", "again", "effect", "metrics", "moved", "stroke", "token", "ticks", "selLen",
	"key", "hopActive", "hopCount", "selAnchor", "selHead",
}

Pub_Row :: struct {
	op:                                                 string,
	old, open, installed, staged, measured, settled, again:        bool,
	serial, prev_serial, gen, stamp_serial, err:        int,
	effect:                                             string,
	metrics, token, ticks, sel_len, version:                     int,
	stroke:                                             string,
	key, hop_count, sel_anchor, sel_head:                int,
	moved, hop_active:                                         bool,
}

Pub_Coverage :: struct {
	traces, steps, published, obsolete, changed, replaced: int,
	refreshed, resized, lasso_emitted, hop_jumps:         int,
}

pub_coverage: Pub_Coverage

Pub_State :: struct {
	stamp: dh.Stamp,
	ready:                                                bool,
	h:                                                    dh.Host,
	cur, prev:                                            dh.Ticket,
	serial, prev_serial, gen, stamp_serial, err:          int,
	open, installed, staged, measured, settled, again:                bool,
	op, effect:                                           string,
	old:                                                  bool,
	metrics, token, ticks, sel_len, version:              int,
	stroke:                                               string,
	key, hop_count, sel_anchor, sel_head:                int,
	moved, hop_active:                                         bool,
	body:                                                string,
}

pub_err_code :: proc(e: dh.Error) -> int {
	#partial switch e {
	case .None:
		return 0
	case .Obsolete:
		return 1
	case .Needs_Layout:
		return 2
	case .Invalid_Data:
		return 3
	case .Read_Only:
		return 4
	case:
		return 9
	}
}

decode_row_pub :: proc(v: json.Value, f: ^Failure, step: int) -> (r: Pub_Row, ok: bool) {
	obj, is_obj := v.(json.Object)
	if !is_obj {
		return r, fail(f, "DECODE", step, "", "state is not an object")
	}
	for k in obj {
		known := k == "#meta"
		for name in VARS_PUB {
			known = known || k == name
		}
		if !known {
			return r, fail(f, "DECODE", step, "schema", "unexpected field")
		}
	}
	for name in VARS_PUB {
		if name not_in obj {
			return r, fail(f, "DECODE", step, name, "missing field")
		}
	}
	op, op_ok := obj["op"].(json.String)
	effect, effect_ok := obj["effect"].(json.String)
	stroke_s, stroke_ok := obj["stroke"].(json.String)
	if !op_ok || !effect_ok || !stroke_ok {
		return r, fail(f, "DECODE", step, "op/effect/stroke", "wrong type")
	}
	r.op, r.effect, r.stroke = op, effect, stroke_s
	bools := [?]struct {
		name: string,
		dst:  ^bool,
	}{
		{"old", &r.old}, {"open", &r.open}, {"installed", &r.installed}, {"staged", &r.staged},
		{"measured", &r.measured}, {"settled", &r.settled}, {"again", &r.again}, {"moved", &r.moved}, {"hopActive", &r.hop_active},
	}
	for b in bools {
		val, bok := obj[b.name].(json.Boolean)
		if !bok {
			return r, fail(f, "DECODE", step, b.name, "wrong type")
		}
		b.dst^ = val
	}
	ints := [?]struct {
		name: string,
		dst:  ^int,
	}{
		{"serial", &r.serial}, {"prevSerial", &r.prev_serial}, {"gen", &r.gen}, {"version", &r.version},
		{"stampSerial", &r.stamp_serial}, {"err", &r.err},
		{"metrics", &r.metrics}, {"token", &r.token}, {"ticks", &r.ticks}, {"selLen", &r.sel_len},
		{"key", &r.key}, {"hopCount", &r.hop_count}, {"selAnchor", &r.sel_anchor}, {"selHead", &r.sel_head},
	}
	for e in ints {
		n, nok := int_of(obj[e.name])
		if !nok {
			return r, fail(f, "DECODE", step, e.name, "not a #bigint")
		}
		e.dst^ = n
	}
	return r, true
}

pub_apply_init :: proc(s: ^Pub_State, r: Pub_Row) -> bool {
	if r.op != "init" || r.old || r.serial != 0 || r.open || r.staged || r.measured || r.settled || r.again ||
	   r.stroke != "idle" || r.token != 0 || r.ticks != 0 || r.sel_len != 0 || r.metrics != 0 ||
	   r.hop_active || r.key != 0 || r.hop_count != 0 || r.sel_anchor != 0 || r.sel_head != 0 {
		return false
	}
	s^ = Pub_State{ready = true, op = "init", effect = "none", stroke = "idle", body = "one two three"}
	if dh.host_init(&s.h) != .None {
		return false
	}
	if dh.bind(&s.h, []stream.Entry_View{{id = 1, content = "one two three"}}).err != .None {
		return false
	}
	if dh.dispatch(&s.h, dh.Focus(true)).err != .None {
		return false
	}
	if dh.configure(&s.h, {width = 100, height = 50, scale = 1}) != .None {
		return false
	}
	pub_coverage.traces += 1
	return true
}

// pub_sync_hop mirrors hop activity from the production Hop state.
pub_sync_hop :: proc(s: ^Pub_State) {
	targets, ok := dh.hop_targets(&s.h)
	s.hop_active = ok
	s.hop_count = len(targets) if ok else 0
}

// pub_sync_sel mirrors the directed selection bytes from production.
pub_sync_sel :: proc(s: ^Pub_State) {
	sel, ok := dh.selection_bytes(&s.h)
	if ok {
		s.sel_anchor = int(sel.anchor)
		s.sel_head = int(sel.head)
	}
}

// pub_sync_stroke mirrors stroke/token/ticks from the production snapshot.
pub_sync_stroke :: proc(s: ^Pub_State) {
	snap, ok := dh.snapshot(&s.h)
	if !ok {
		return
	}
	switch snap.stroke.phase {
	case .Idle:
		s.stroke = "idle"
	case .Drawing:
		s.stroke = "drawing"
	case .Pending:
		s.stroke = "pending"
	case:
		s.stroke = "idle"
	}
	s.token = int(snap.stroke.token)
	s.ticks = int(snap.stroke.ticks)
}

pub_step :: proc(s: ^Pub_State, r: Pub_Row) -> bool {
	if !s.ready || (r.old && r.op != "publish") || (r.key != 0 && r.op != "key") {
		return false
	}
	n := uint(len(s.body))
	stops := []dh.Stop{{byte = 0, x = 0}, {byte = n, x = 130}}
	rows := []dh.Row{{y = 0, h = 27, start = 0, end = n, stops = stops}}
	updates := []heightmap.Text_Update{{line = 0, height = 27}}
	runs := []dv.Run{{from = 0, to = n, box = lasso.Box{0, 0, 30, 27}}}
	visible := []dv.Layout_Row{{line = 0, from = 0, to = n, box = lasso.Box{0, 0, 30, 27}, runs = runs}}
	s.op, s.old, s.err, s.again, s.effect = r.op, r.old, 0, false, "none"
	s.key = r.key
	switch r.op {
	case "sample":
		s.prev = s.cur
		s.prev_serial = s.serial
		ticket, e := dh.sample(&s.h)
		if e != .None {
			return false
		}
		s.cur = ticket
		s.serial = int(ticket.serial)
		s.installed = false
		s.effect = "sampled"
	case "stage":
		e := dh.stage_rows(&s.h, s.cur, rows)
		s.err = pub_err_code(e)
		#partial switch e {
		case .None:
			s.installed = true
			s.staged = true
			s.measured = false
			s.effect = "staged"
		case .Invalid_Data:
			s.effect = "invalid"
		case .Obsolete:
			s.effect = "obsolete"
		case:
			return false
		}
	case "measure":
		again, e := dh.measure(&s.h, s.cur, updates, true)
		s.err = pub_err_code(e)
		s.again = again && e == .None
		#partial switch e {
		case .None:
			if again {
				s.settled = true
				s.effect = "changed"
				pub_coverage.changed += 1
			} else {
				s.measured = true
				s.staged = false
				s.effect = "stable"
			}
		case .Obsolete:
			s.effect = "obsolete"
		case .Needs_Layout:
			s.effect = "needsLayout"
		case:
			return false
		}
	case "publish":
		tk := s.prev if r.old else s.cur
		stamp, e := dh.publish(&s.h, tk, {viewport = {0, 0, 100, 50}, rows = visible})
		s.err = pub_err_code(e)
		#partial switch e {
		case .None:
			s.stamp = stamp
			s.stamp_serial = int(tk.serial)
			s.effect = "published"
			pub_coverage.published += 1
		case .Obsolete:
			s.effect = "obsolete"
			pub_coverage.obsolete += 1
		case .Needs_Layout:
			s.effect = "needsLayout"
		case:
			return false
		}
	case "invalidate":
		if dh.invalidate(&s.h) != .None {
			return false
		}
		s.staged = false
		s.measured = false
		s.installed = false
		s.effect = "invalidated"
	case "staleRefresh":
		if s.version < 1 { return false }
		res := dh.refresh_entries(&s.h, []stream.Entry_View{{id = 1, content = "old"}}, u64(s.version-1))
		s.err = pub_err_code(res.err)
		if res.err != .Obsolete || res.redraw { return false }
		s.effect = "obsolete"
	case "replace", "refresh":
		s.gen += 1
		s.body = "red blue green" if s.gen % 2 == 1 else "one two three"
		entries := []stream.Entry_View{{id = 1, content = s.body}}
		if r.op == "replace" {
			if dh.bind(&s.h, entries).err != .None { return false }
		} else if dh.refresh_entries(&s.h, entries, u64(s.version+1)).err != .None {
			return false
		}
		s.staged = false
		s.measured = false
		s.settled = false
		s.installed = false
		s.sel_len = 0
		pub_sync_stroke(s)
		if r.op == "replace" {
			s.effect = "replaced"
			pub_coverage.replaced += 1
		} else {
			s.effect = "refreshed"
			pub_coverage.refreshed += 1
		}
	case "resize":
		s.metrics += 1
		if dh.configure(&s.h, {width = 100, height = 50, scale = 1, fit = s.metrics % 2 == 1}) != .None {
			return false
		}
		s.installed = false
		s.staged = false
		s.measured = false
		s.effect = "resized"
		pub_coverage.resized += 1
	case "lassoStart":
		res := dh.lasso_start(&s.h, {-10, -10})
		s.err = pub_err_code(res.err)
		s.sel_len = 0
		s.effect = "drawing"
		pub_sync_stroke(s)
	case "lassoMove":
		was_drawing := s.stroke == "drawing"
		if dh.lasso_move(&s.h, {50, -10}).err != .None { return false }
		res := dh.lasso_move(&s.h, {50, 50})
		s.err = pub_err_code(res.err)
		s.effect = "moved" if was_drawing else "none"
		pub_sync_stroke(s)
	case "lassoRelease", "lassoRetry", "lassoTick":
		was_stroke := s.stroke
		token_now := u64(s.token)
		res: dh.Result
		switch r.op {
		case "lassoRelease":
			res = dh.lasso_release(&s.h, {-10, 50})
		case "lassoRetry":
			res = dh.lasso_retry(&s.h, dh.lifetime(&s.h), token_now, false)
		case:
			res = dh.lasso_retry(&s.h, dh.lifetime(&s.h), token_now, true)
		}
		s.err = pub_err_code(res.err)
		switch res.event.kind {
		case .Emitted:
			s.sel_len = len(res.event.selection.text)
			s.effect = "emitted"
			pub_coverage.lasso_emitted += 1
			lasso.selection_destroy(&res.event.selection)
		case .Cancelled:
			s.sel_len = 0
			s.effect = "cancelled"
		case .None:
			if r.op == "lassoRelease" {
				s.effect = "pending" if was_stroke == "drawing" else "none"
			} else {
				s.effect = "pending" if was_stroke == "pending" else "none"
			}
		}
		pub_sync_stroke(s)
		if s.stroke != "idle" {
			s.sel_len = 0
		}
	case "hopStart":
		res := dh.dispatch(&s.h, dh.Key_Input{rune = 'j', cmd = true})
		s.err = pub_err_code(res.err)
		pub_sync_hop(s)
		if res.err == .Needs_Layout {
			s.effect = "needsLayout"
		} else if s.hop_active {
			s.effect = "hopping"
		} else {
			s.effect = "none"
		}
	case "key":
		was_active := s.hop_active
		prev_head := s.sel_head
		res := dh.dispatch(&s.h, dh.Key_Input{rune = rune(r.key)})
		s.err = pub_err_code(res.err)
		pub_sync_hop(s)
		pub_sync_sel(s)
		if was_active {
			if s.sel_head != prev_head {
				s.effect = "jumped"
				pub_coverage.hop_jumps += 1
			} else {
				s.effect = "hopMiss"
			}
		} else if r.key == 49 {
			s.effect = "consumed"
		} else {
			s.effect = "denied"
		}
	case "escape":
		res := dh.dispatch(&s.h, dh.Key_Input{special = .Escape})
		s.err = pub_err_code(res.err)
		s.effect = "escaped"
		s.sel_len = 0
		pub_sync_hop(s)
		pub_sync_sel(s)
		pub_sync_stroke(s)
	case:
		return false
	}
	if s.err == 1 && r.op != "publish" {
		pub_coverage.obsolete += 1
	}
	pub_sync_stroke(s)
	pub_sync_sel(s)
	pub_sync_hop(s)
	if s.stroke != "drawing" || r.op == "lassoStart" {
		s.moved = false
	} else if r.op == "lassoMove" {
		s.moved = true
	}
	snap, ok := dh.snapshot(&s.h)
	if !ok || int(snap.source_epoch) != s.gen + 1 { return false }
	s.version = int(snap.version)
	// Observe the live ticket and frame after every transition, including stale attempts.
	s.open = dh.ticket_current(&s.h, s.cur)
	if _, live := dh.frame(&s.h, s.stamp); !live {
		s.stamp_serial = 0
	}
	pub_coverage.steps += 1
	return true
}

compare_pub :: proc(s: ^Pub_State, e: Pub_Row, f: ^Failure, step: int) -> bool {
	Check :: struct {
		name:     string,
		expected: int,
		actual:   int,
	}
	checks := [?]Check {
		{"serial", e.serial, s.serial},
		{"prevSerial", e.prev_serial, s.prev_serial},
		{"gen", e.gen, s.gen},
		{"version", e.version, s.version},
		{"open", b2i(e.open), b2i(s.open)},
		{"installed", b2i(e.installed), b2i(s.installed)},
		{"staged", b2i(e.staged), b2i(s.staged)},
		{"measured", b2i(e.measured), b2i(s.measured)},
		{"settled", b2i(e.settled), b2i(s.settled)},
		{"stampSerial", e.stamp_serial, s.stamp_serial},
		{"err", e.err, s.err},
		{"again", b2i(e.again), b2i(s.again)},
		{"old", b2i(e.old), b2i(s.old)},
		{"metrics", e.metrics, s.metrics},
		{"token", e.token, s.token},
		{"ticks", e.ticks, s.ticks},
		{"selLen", e.sel_len, s.sel_len},
		{"key", e.key, s.key},
		{"moved", b2i(e.moved), b2i(s.moved)},
		{"hopActive", b2i(e.hop_active), b2i(s.hop_active)},
		{"hopCount", e.hop_count, s.hop_count},
		{"selAnchor", e.sel_anchor, s.sel_anchor},
		{"selHead", e.sel_head, s.sel_head},
	}
	if e.op != s.op {
		return fail(f, "STATE_MISMATCH", step, "op", fmt.aprintf("expected %q actual %q", e.op, s.op))
	}
	if e.stroke != s.stroke {
		return fail(f, "STATE_MISMATCH", step, "stroke", fmt.aprintf("expected %q actual %q", e.stroke, s.stroke))
	}
	if e.effect != s.effect {
		return fail(f, "STATE_MISMATCH", step, "effect", fmt.aprintf("expected %q actual %q", e.effect, s.effect))
	}
	for c in checks {
		if c.expected != c.actual {
			return fail(f, "STATE_MISMATCH", step, c.name, fmt.aprintf("expected %d actual %d", c.expected, c.actual))
		}
	}
	return true
}

replay_trace_pub :: proc(path: string, f: ^Failure) -> bool {
	data, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil {
		return fail(f, "READ", 0, "", path)
	}
	defer delete(data)
	root, perr := json.parse(data, .JSON, false, context.allocator)
	if perr != .None {
		return fail(f, "PARSE", 0, "", path)
	}
	defer json.destroy_value(root)
	obj, is_obj := root.(json.Object)
	if !is_obj {
		return fail(f, "BAD_TRACE", 0, "", "root is not an object")
	}
	vars, vars_ok := obj["vars"].(json.Array)
	states, states_ok := obj["states"].(json.Array)
	if !vars_ok || !states_ok || len(states) < 2 || !valid_schema(vars, VARS_PUB) {
		return fail(f, "BAD_TRACE", 0, "", "invalid schema or fewer than two states")
	}
	st: Pub_State
	defer if st.ready {
		dh.host_destroy(&st.h)
	}
	for v, i in states {
		row, ok := decode_row_pub(v, f, i)
		if !ok {
			return false
		}
		if i == 0 {
			if !pub_apply_init(&st, row) {
				return fail(f, "ACTION_REJECTED", i, "op", "init rejected")
			}
		} else if !pub_step(&st, row) {
			return fail(f, "ACTION_REJECTED", i, "op", "step rejected")
		}
		if !compare_pub(&st, row, f, i) {
			return false
		}
	}
	return true
}

pub_coverage_ok :: proc(c: Pub_Coverage) -> bool {
	return c.published > 0 && c.obsolete > 0 && c.changed > 0 && c.replaced > 0 &&
		c.refreshed > 0 && c.resized > 0 && c.lasso_emitted > 0 && c.hop_jumps > 0
}

main :: proc() {
	model := "input"
	args := os.args[1:]
	if len(args) >= 2 && args[0] == "--model" {
		model = args[1]
		args = args[2:]
		if model != "input" && model != "publication" && model != "interaction" {
			fmt.eprintfln("usage: %s [--model input|publication|interaction] TRACE...", os.args[0])
			os.exit(2)
		}
	}
	if len(args) < 1 {
		fmt.eprintfln("usage: %s [--model input|publication|interaction] TRACE...", os.args[0])
		os.exit(2)
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	code := 0
	passed := 0
	for path in args {
		f: Failure
		ok: bool
		switch model {
		case "publication": ok = replay_trace_pub(path, &f)
		case "interaction": ok = replay_interaction(path, &f)
		case: ok = replay_trace(path, &f)
		}
		if ok {
			passed += 1
		} else {
			fmt.printfln("%s: %s step=%d field=%s %s", path, f.kind, f.step, f.field, f.text)
			code = 1
		}
		if f.kind == "STATE_MISMATCH" {
			delete(f.text)
		}
	}
	if model == "interaction" {
		c := interaction_coverage
		fmt.printfln("coverage: traces=%d steps=%d retained=%d reversed=%d copies=%d denied=%d ignored=%d",
			c.traces, c.steps, c.retained, c.reversed, c.copies, c.denied, c.ignored)
	} else if model == "publication" {
		fmt.printfln(
			"coverage: traces=%d steps=%d published=%d obsolete=%d changed=%d replaced=%d refreshed=%d resized=%d lasso=%d hop=%d",
			pub_coverage.traces, pub_coverage.steps, pub_coverage.published,
			pub_coverage.obsolete, pub_coverage.changed, pub_coverage.replaced,
			pub_coverage.refreshed, pub_coverage.resized, pub_coverage.lasso_emitted, pub_coverage.hop_jumps,
		)
	} else {
		fmt.printfln(
			"coverage: traces=%d steps=%d moves=%d denied=%d consumed=%d doc_start=%d capped=%d ctrl_redo=%d reject_g=%d reject_arg=%d",
			coverage.traces,
			coverage.steps,
			coverage.moves,
			coverage.denied,
			coverage.consumed,
			coverage.doc_start,
			coverage.capped,
			coverage.ctrl_redo,
			coverage.reject_g,
			coverage.reject_arg,
		)
	}
	if code == 0 {
		fmt.printfln("Replayed %d traces (document_host_%s) leaks=%d bad_frees=%d", passed, model, len(track.allocation_map), len(track.bad_free_array))
	}
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		fmt.eprintfln("memory error: %d leaked allocations, %d bad frees", len(track.allocation_map), len(track.bad_free_array))
		code = 3
	}
	if code == 0 && model == "publication" && pub_coverage.traces >= REQUIRE_COVERAGE_AT && !pub_coverage_ok(pub_coverage) {
		fmt.eprintln("coverage: a random run left an effect unexercised")
		code = 1
	}
	if code == 0 && model == "input" && coverage.traces >= REQUIRE_COVERAGE_AT && !coverage_ok(coverage) {
		fmt.eprintln("coverage: a random run left an effect unexercised")
		code = 1
	}
	os.exit(code)
}
