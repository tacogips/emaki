package main

// Replay of odin/viewer_source/viewer_source.qnt ITF traces through the public
// production decisions of odin/viewer_source (step, capture and resolve) and the
// placement rule of odin/document_view, the same procedures the native viewer calls.
// The only inputs are the decoded operation and its recorded inputs. Expected fields
// are compared, never copied into an actual. This package imports neither
// document_host, Gekko nor Darwin.

import "core:mem"
import "core:os"
import dv "../../../odin/document_view"
import vs "../../../odin/viewer_source"
import q "../../../vendor/raven/quint-odin"

VARS := []string {
	"op", "version", "metricsOk", "busy", "aBottom", "aLine", "aOff", "pubSerial", "current",
	"n", "vp", "top", "phase", "failed", "inCall", "work", "hasVer", "ver", "pending",
	"pBottom", "pLine", "pOff", "serial", "commits", "refusals", "redraws", "fx", "den",
	"capBottom", "capLine", "capOff", "target", "preTerminal", "preInCall", "preHas",
	"preVer", "prePending", "preBottom", "preLine", "preOff", "preSerial",
	"aHas", "aId", "aRel", "eHas", "eId", "eFirst", "eCount", "pHas", "pId", "pRel",
	"capHas", "capId", "capRel", "preEntry", "preId", "preRel",
	"saF", "saStart", "saEnd", "saOff", "shF", "shStart", "shEnd", "shOff",
	"selKept", "selA", "selH",
}

Inputs :: struct {
	op:         string,
	version:    u64,
	metrics_ok, busy: bool,
	anchor:     vs.Anchor,
	pub_serial: u64,
	current:    bool,
	n, vp, top: int,
	e_has:      bool,
	e_id:       u64,
	e_first, e_count: uint,
	sel_anchor, sel_head: Endpoint,
}

// Where one retained endpoint's entry sits in the new feed.
Endpoint :: struct {
	found:              bool,
	start, end, offset: uint,
}

Expected :: struct {
	using in_:               Inputs,
	phase:                   int,
	failed, in_call:         bool,
	work:                    int,
	has_ver:                 bool,
	ver:                     u64,
	pending:                 bool,
	p_bottom:                bool,
	p_line, p_off:           int,
	serial:                  u64,
	commits, refusals, redraws: int,
	fx, den:                 int,
	cap_bottom:              bool,
	cap_line, cap_off:       int,
	target:                  int,
	pre_terminal, pre_in_call, pre_has: bool,
	pre_ver:                 u64,
	pre_pending, pre_bottom: bool,
	pre_line, pre_off:       int,
	pre_serial:              u64,
	sel_kept:                bool,
	sel_a, sel_h:            u64,
	p_has, cap_has, pre_entry: bool,
	p_id, cap_id, pre_id:    u64,
	p_rel, cap_rel, pre_rel: int,
}

decode_inputs :: proc(row: q.Record) -> (r: Inputs, err: q.Decode_Error) {
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.version = q.expect_int(q.field_value(row, "version"), u64) or_return
	r.metrics_ok = q.expect_bool(q.field_value(row, "metricsOk")) or_return
	r.busy = q.expect_bool(q.field_value(row, "busy")) or_return
	r.anchor.bottom = q.expect_bool(q.field_value(row, "aBottom")) or_return
	line := q.expect_int(q.field_value(row, "aLine"), u64) or_return
	r.anchor.line = uint(line)
	off := q.expect_int(q.field_value(row, "aOff"), int) or_return
	r.anchor.offset = f32(off)
	r.pub_serial = q.expect_int(q.field_value(row, "pubSerial"), u64) or_return
	r.current = q.expect_bool(q.field_value(row, "current")) or_return
	r.n = q.expect_int(q.field_value(row, "n"), int) or_return
	r.vp = q.expect_int(q.field_value(row, "vp"), int) or_return
	r.top = q.expect_int(q.field_value(row, "top"), int) or_return
	r.anchor.has_entry = q.expect_bool(q.field_value(row, "aHas")) or_return
	r.anchor.id = q.expect_int(q.field_value(row, "aId"), u64) or_return
	rel := q.expect_int(q.field_value(row, "aRel"), u64) or_return
	r.anchor.rel = uint(rel)
	r.e_has = q.expect_bool(q.field_value(row, "eHas")) or_return
	r.e_id = q.expect_int(q.field_value(row, "eId"), u64) or_return
	first := q.expect_int(q.field_value(row, "eFirst"), u64) or_return
	count := q.expect_int(q.field_value(row, "eCount"), u64) or_return
	r.e_first, r.e_count = uint(first), uint(count)
	r.sel_anchor = decode_endpoint(row, "saF", "saStart", "saEnd", "saOff") or_return
	r.sel_head = decode_endpoint(row, "shF", "shStart", "shEnd", "shOff") or_return
	return r, nil
}

decode_endpoint :: proc(row: q.Record, found, start, end, offset: string) -> (r: Endpoint, err: q.Decode_Error) {
	r.found = q.expect_bool(q.field_value(row, found)) or_return
	s := q.expect_int(q.field_value(row, start), u64) or_return
	e := q.expect_int(q.field_value(row, end), u64) or_return
	o := q.expect_int(q.field_value(row, offset), u64) or_return
	r.start, r.end, r.offset = uint(s), uint(e), uint(o)
	return r, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Inputs, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	return decode_inputs(row)
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.in_ = decode_inputs(row) or_return
	i :: q.expect_int
	f :: q.field_value
	r.phase = i(f(row, "phase"), int) or_return
	r.failed = q.expect_bool(f(row, "failed")) or_return
	r.in_call = q.expect_bool(f(row, "inCall")) or_return
	r.work = i(f(row, "work"), int) or_return
	r.has_ver = q.expect_bool(f(row, "hasVer")) or_return
	r.ver = i(f(row, "ver"), u64) or_return
	r.pending = q.expect_bool(f(row, "pending")) or_return
	r.p_bottom = q.expect_bool(f(row, "pBottom")) or_return
	r.p_line = i(f(row, "pLine"), int) or_return
	r.p_off = i(f(row, "pOff"), int) or_return
	r.serial = i(f(row, "serial"), u64) or_return
	r.commits = i(f(row, "commits"), int) or_return
	r.refusals = i(f(row, "refusals"), int) or_return
	r.redraws = i(f(row, "redraws"), int) or_return
	r.fx = i(f(row, "fx"), int) or_return
	r.den = i(f(row, "den"), int) or_return
	r.cap_bottom = q.expect_bool(f(row, "capBottom")) or_return
	r.cap_line = i(f(row, "capLine"), int) or_return
	r.cap_off = i(f(row, "capOff"), int) or_return
	r.target = i(f(row, "target"), int) or_return
	r.pre_terminal = q.expect_bool(f(row, "preTerminal")) or_return
	r.pre_in_call = q.expect_bool(f(row, "preInCall")) or_return
	r.pre_has = q.expect_bool(f(row, "preHas")) or_return
	r.pre_ver = i(f(row, "preVer"), u64) or_return
	r.pre_pending = q.expect_bool(f(row, "prePending")) or_return
	r.pre_bottom = q.expect_bool(f(row, "preBottom")) or_return
	r.pre_line = i(f(row, "preLine"), int) or_return
	r.pre_off = i(f(row, "preOff"), int) or_return
	r.pre_serial = i(f(row, "preSerial"), u64) or_return
	r.sel_kept = q.expect_bool(f(row, "selKept")) or_return
	r.sel_a = i(f(row, "selA"), u64) or_return
	r.sel_h = i(f(row, "selH"), u64) or_return
	r.p_has = q.expect_bool(f(row, "pHas")) or_return
	r.p_id = i(f(row, "pId"), u64) or_return
	r.p_rel = i(f(row, "pRel"), int) or_return
	r.cap_has = q.expect_bool(f(row, "capHas")) or_return
	r.cap_id = i(f(row, "capId"), u64) or_return
	r.cap_rel = i(f(row, "capRel"), int) or_return
	r.pre_entry = q.expect_bool(f(row, "preEntry")) or_return
	r.pre_id = i(f(row, "preId"), u64) or_return
	r.pre_rel = i(f(row, "preRel"), int) or_return
	return r, nil
}

// Everything the replay observed. Each field is produced by a production call.
State :: struct {
	ready:      bool,
	in_:        Inputs,
	st:         vs.State,
	fx:         vs.Effect,
	den:        vs.Denial,
	cap:        vs.Anchor,
	target:     f32,
	pre:        vs.State,
	pre_term:   bool,
	sel_kept:   bool,
	sel_a, sel_h: uint,
}

// Uniform geometry from the recorded inputs: line i starts at 10*i. With e_has
// one entry covers e_count lines from e_first.
Uniform :: struct {
	starts: []f32,
	in_:    Inputs,
}

starts_of :: proc(n: int, allocator := context.temp_allocator) -> []f32 {
	s := make([]f32, n, allocator)
	for k in 0 ..< n {s[k] = f32(10 * k)}
	return s
}

lines_of :: proc(u: ^Uniform) -> vs.Lines {
	return {
		user = u,
		count = uint(len(u.starts)),
		start = proc(user: rawptr, i: uint) -> (f32, bool) {
			u := (^Uniform)(user)
			if i >= uint(len(u.starts)) {return 0, false}
			return u.starts[i], true
		},
		entry_at = proc(user: rawptr, i: uint) -> (u64, uint, bool) {
			a := (^Uniform)(user).in_
			if !a.e_has || i < a.e_first || i >= a.e_first + a.e_count {return 0, 0, false}
			return a.e_id, i - a.e_first, true
		},
		extent = proc(user: rawptr, id: u64) -> (uint, uint, bool) {
			a := (^Uniform)(user).in_
			if !a.e_has || id != a.e_id {return 0, 0, false}
			return a.e_first, a.e_count, true
		},
	}
}

apply_init :: proc(s: ^State, a: Inputs) -> bool {
	if a.op != "init" {return false}
	s^ = State{ready = true, in_ = a, st = vs.start(1)}
	s.pre = s.st
	measure(s, a)
	return true
}

event_of :: proc(op: string) -> (vs.Event, bool) {
	switch op {
	case "attach": return .Attach, true
	case "begin": return .Begin, true
	case "commit": return .Commit, true
	case "abort": return .Abort, true
	case "work_begin": return .Work_Begin, true
	case "work_end": return .Work_End, true
	case "resize": return .Resize, true
	case "scroll": return .Scroll, true
	case "publish": return .Publish, true
	case "stop": return .Stop, true
	case "fail": return .Fail, true
	case "quiesce": return .Quiesce, true
	case "close": return .Close, true
	}
	return {}, false
}

// Capture and resolve on the recorded uniform geometry, with the model's own
// placement rule. The retained correction is resolved while one is pending.
measure :: proc(s: ^State, a: Inputs) {
	u := Uniform{starts = starts_of(a.n), in_ = a}
	g := vs.Geometry{lines = lines_of(&u), viewport = f32(a.vp), total = f32(a.n * 10)}
	c, _ := vs.capture(g, f32(a.top))
	s.cap = c
	correction := s.st.anchor if s.st.pending else a.anchor
	t, _, _, _ := vs.resolve(g, correction, dv.anchor_line)
	s.target = t
	from, to := a.sel_anchor, a.sel_head
	anchor, anchored := dv.resolve_offset(from.found, from.start, from.end, from.offset)
	head, headed := dv.resolve_offset(to.found, to.start, to.end, to.offset)
	s.sel_a, s.sel_h, s.sel_kept = dv.resolve_selection(anchor, anchored, head, headed)
}

apply_step :: proc(s: ^State, a: Inputs) -> bool {
	if !s.ready {return false}
	e, known := event_of(a.op)
	if !known {return false}
	s.pre = s.st
	s.pre_term = vs.terminal(s.st)
	s.in_ = a
	s.st, s.fx, s.den = vs.step(s.st, e, {version = a.version, metrics_ok = a.metrics_ok, busy = a.busy,
		anchor = a.anchor, serial = a.pub_serial, current = a.current})
	measure(s, a)
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	c :: q.check_field
	ok = c(diffs, "op", e.op, s.in_.op) && ok
	ok = c(diffs, "version", e.version, s.in_.version) && ok
	ok = c(diffs, "metricsOk", e.metrics_ok, s.in_.metrics_ok) && ok
	ok = c(diffs, "busy", e.busy, s.in_.busy) && ok
	ok = c(diffs, "n", e.n, s.in_.n) && ok
	ok = c(diffs, "vp", e.vp, s.in_.vp) && ok
	ok = c(diffs, "top", e.top, s.in_.top) && ok
	ok = c(diffs, "eHas", e.e_has, s.in_.e_has) && ok
	ok = c(diffs, "eId", e.e_id, s.in_.e_id) && ok
	ok = c(diffs, "eFirst", int(e.e_first), int(s.in_.e_first)) && ok
	ok = c(diffs, "eCount", int(e.e_count), int(s.in_.e_count)) && ok
	st := s.st
	ok = c(diffs, "pHas", e.p_has, st.anchor.has_entry) && ok
	ok = c(diffs, "pId", e.p_id, st.anchor.id) && ok
	ok = c(diffs, "pRel", e.p_rel, int(st.anchor.rel)) && ok
	ok = c(diffs, "capHas", e.cap_has, s.cap.has_entry) && ok
	ok = c(diffs, "capId", e.cap_id, s.cap.id) && ok
	ok = c(diffs, "capRel", e.cap_rel, int(s.cap.rel)) && ok
	ok = c(diffs, "preEntry", e.pre_entry, s.pre.anchor.has_entry) && ok
	ok = c(diffs, "preId", e.pre_id, s.pre.anchor.id) && ok
	ok = c(diffs, "preRel", e.pre_rel, int(s.pre.anchor.rel)) && ok
	ok = c(diffs, "phase", e.phase, int(st.phase)) && ok
	ok = c(diffs, "failed", e.failed, st.failed) && ok
	ok = c(diffs, "inCall", e.in_call, st.in_call) && ok
	ok = c(diffs, "work", e.work, int(st.work)) && ok
	ok = c(diffs, "hasVer", e.has_ver, st.has_version) && ok
	ok = c(diffs, "ver", e.ver, st.version) && ok
	ok = c(diffs, "pending", e.pending, st.pending) && ok
	ok = c(diffs, "pBottom", e.p_bottom, st.anchor.bottom) && ok
	ok = c(diffs, "pLine", e.p_line, int(st.anchor.line)) && ok
	ok = c(diffs, "pOff", e.p_off, int(st.anchor.offset)) && ok
	ok = c(diffs, "serial", e.serial, st.serial) && ok
	ok = c(diffs, "commits", e.commits, int(st.commits)) && ok
	ok = c(diffs, "refusals", e.refusals, int(st.refusals)) && ok
	ok = c(diffs, "redraws", e.redraws, int(st.redraws)) && ok
	ok = c(diffs, "fx", e.fx, int(s.fx)) && ok
	ok = c(diffs, "den", e.den, int(s.den)) && ok
	ok = c(diffs, "capBottom", e.cap_bottom, s.cap.bottom) && ok
	ok = c(diffs, "capLine", e.cap_line, int(s.cap.line)) && ok
	ok = c(diffs, "capOff", e.cap_off, int(s.cap.offset)) && ok
	ok = c(diffs, "target", e.target, int(s.target)) && ok
	ok = c(diffs, "preTerminal", e.pre_terminal, s.pre_term) && ok
	ok = c(diffs, "preInCall", e.pre_in_call, s.pre.in_call) && ok
	ok = c(diffs, "preHas", e.pre_has, s.pre.has_version) && ok
	ok = c(diffs, "preVer", e.pre_ver, s.pre.version) && ok
	ok = c(diffs, "prePending", e.pre_pending, s.pre.pending) && ok
	ok = c(diffs, "preBottom", e.pre_bottom, s.pre.anchor.bottom) && ok
	ok = c(diffs, "preLine", e.pre_line, int(s.pre.anchor.line)) && ok
	ok = c(diffs, "preOff", e.pre_off, int(s.pre.anchor.offset)) && ok
	ok = c(diffs, "preSerial", e.pre_serial, s.pre.serial) && ok
	ok = c(diffs, "saF", e.sel_anchor.found, s.in_.sel_anchor.found) && ok
	ok = c(diffs, "saStart", int(e.sel_anchor.start), int(s.in_.sel_anchor.start)) && ok
	ok = c(diffs, "saEnd", int(e.sel_anchor.end), int(s.in_.sel_anchor.end)) && ok
	ok = c(diffs, "saOff", int(e.sel_anchor.offset), int(s.in_.sel_anchor.offset)) && ok
	ok = c(diffs, "shF", e.sel_head.found, s.in_.sel_head.found) && ok
	ok = c(diffs, "shStart", int(e.sel_head.start), int(s.in_.sel_head.start)) && ok
	ok = c(diffs, "shEnd", int(e.sel_head.end), int(s.in_.sel_head.end)) && ok
	ok = c(diffs, "shOff", int(e.sel_head.offset), int(s.in_.sel_head.offset)) && ok
	ok = c(diffs, "selKept", e.sel_kept, s.sel_kept) && ok
	ok = c(diffs, "selA", e.sel_a, u64(s.sel_a)) && ok
	ok = c(diffs, "selH", e.sel_h, u64(s.sel_h)) && ok
	return ok
}

action_name :: proc(a: Inputs) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Inputs) {
		name            = "viewer-source",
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
