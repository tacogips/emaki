package main

// Checks the replay itself. A hand-traced model trace over both modalities
// replays correctly with no leaks. Then one expected field at a time is
// mutated, in the initial state and in later ones, and the replay must fail at
// exactly that step with a State_Mismatch whose diff names that field.
// Unknown ops, a missing or second init, out-of-range enum tags, non-canonical
// unused inputs, missing or extra fields, wrong types and empty traces are
// rejected with the intended failure kind.

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import q "../../../vendor/raven/quint-odin"

R :: struct {
	op:      string,
	inp:     string,
	status:  string,
	changed: string,
	cat:     string,
	rows:    string,
	hid:     string,
	rev:     string,
	issued:  string,
	metric:  string,
	sess:    string,
	cells:   string,
	pcells:  string,
	ghost:   string,
	prev:    string,
}

ZS :: `{"act":false,"mode":0,"drag":0,"tok":0,"rev":0,"hasT":false,"tk":0,"ta":0,"px":0,"py":0,"gx":0,"gy":0,"sw":0,"sh":0}`

in_json :: proc(id, anchor, kind, x, y, metric, rev, tok: int, cat, raw, ids: string) -> string {
	return fmt.tprintf(
		`{{"id":%d,"anchor":%d,"kind":%d,"x":%d,"y":%d,"metric":%d,"rev":%d,"tok":%d,"cat":%s,"raw":%s,"ids":%s}}`,
		id,
		anchor,
		kind,
		x,
		y,
		metric,
		rev,
		tok,
		cat,
		raw,
		ids,
	)
}

sess_json :: proc(act: bool, mode, drag, tok, rev: int, has_t: bool, tk, ta, px, py, gx, gy, sw, sh: int) -> string {
	return fmt.tprintf(
		`{{"act":%v,"mode":%d,"drag":%d,"tok":%d,"rev":%d,"hasT":%v,"tk":%d,"ta":%d,"px":%d,"py":%d,"gx":%d,"gy":%d,"sw":%d,"sh":%d}}`,
		act,
		mode,
		drag,
		tok,
		rev,
		has_t,
		tk,
		ta,
		px,
		py,
		gx,
		gy,
		sw,
		sh,
	)
}

cell_json :: proc(id, x, y, w, h, ph: int) -> string {
	return fmt.tprintf(`{{"id":%d,"x":%d,"y":%d,"w":%d,"h":%d,"ph":%d}}`, id, x, y, w, h, ph)
}

cells3 :: proc(a, b, c: string) -> string {
	return fmt.tprintf("[%s,%s,%s]", a, b, c)
}

prev_json :: proc(cat, rows, hid: string, rev: int, act: bool, tok, drag, issued: int) -> string {
	return fmt.tprintf(
		`{{"cat":%s,"rows":%s,"hid":%s,"rev":%d,"act":%v,"tok":%d,"drag":%d,"issued":%d}}`,
		cat,
		rows,
		hid,
		rev,
		act,
		tok,
		drag,
		issued,
	)
}

good_rows :: proc() -> []R {
	rows := make([]R, 9, context.temp_allocator)
	none := in_json(0, 0, 0, 0, 0, 0, 0, 0, "[]", "[]", "[]")
	cat3 := "[1,2,3]"
	singles := "[[1],[2],[3]]"
	narrow := cells3(cell_json(1, 0, 0, 1, 10, 0), cell_json(2, 0, 10, 1, 20, 0), cell_json(3, 0, 30, 1, 30, 0))
	wide := cells3(cell_json(1, 10, 20, 208, 10, 0), cell_json(2, 10, 36, 208, 20, 0), cell_json(3, 10, 62, 208, 30, 0))
	pair := cells3(cell_json(2, 10, 20, 208, 20, 0), cell_json(3, 10, 46, 100, 30, 0), cell_json(1, 118, 46, 100, 30, 0))
	pair_preview := cells3(cell_json(2, 10, 20, 208, 20, 0), cell_json(3, 10, 46, 100, 30, 0), cell_json(1, 118, 46, 100, 30, 1))
	ptr_preview := cells3(cell_json(2, 10, 20, 208, 20, 0), cell_json(1, 10, 46, 208, 10, 0), cell_json(3, 10, 62, 208, 30, 1))
	empty_prev := prev_json("[]", "[]", "[]", 0, false, 0, 0, 0)

	rows[0] = R{"init", none, "0", "false", "[]", "[]", "[]", "0", "0", "3", ZS, "[]", "[]", "[]", empty_prev}
	rows[1] = R {
		"load",
		in_json(0, 0, 0, 0, 0, 0, 0, 0, cat3, singles, "[]"),
		"0",
		"true",
		cat3,
		singles,
		"[]",
		"1",
		"0",
		"3",
		ZS,
		narrow,
		"[]",
		"[]",
		empty_prev,
	}
	rows[2] = R {
		"metrics",
		in_json(0, 0, 0, 0, 0, 0, 1, 0, "[]", "[]", "[]"),
		"0",
		"true",
		cat3,
		singles,
		"[]",
		"2",
		"0",
		"0",
		ZS,
		wide,
		"[]",
		"[]",
		prev_json(cat3, singles, "[]", 1, false, 0, 0, 0),
	}
	rows[3] = R {
		"begin_kb",
		in_json(1, 0, 0, 0, 0, 0, 2, 0, "[]", "[]", "[]"),
		"0",
		"false",
		cat3,
		singles,
		"[]",
		"2",
		"1",
		"0",
		sess_json(true, 1, 1, 1, 2, false, 0, 0, 0, 0, 0, 0, 0, 0),
		wide,
		"[]",
		"[]",
		prev_json(cat3, singles, "[]", 2, false, 0, 0, 0),
	}
	rows[4] = R {
		"move_kb",
		in_json(0, 3, 3, 0, 0, 0, 2, 1, "[]", "[]", "[]"),
		"0",
		"true",
		cat3,
		singles,
		"[]",
		"2",
		"1",
		"0",
		sess_json(true, 1, 1, 1, 2, true, 3, 3, 0, 0, 0, 0, 0, 0),
		wide,
		pair_preview,
		"[]",
		prev_json(cat3, singles, "[]", 2, true, 1, 1, 1),
	}
	rows[5] = R {
		"commit_kb",
		in_json(0, 0, 0, 0, 0, 0, 2, 1, "[]", "[]", "[]"),
		"0",
		"true",
		cat3,
		"[[2],[3,1]]",
		"[]",
		"3",
		"1",
		"0",
		ZS,
		pair,
		"[]",
		"[]",
		prev_json(cat3, singles, "[]", 2, true, 1, 1, 1),
	}
	rows[6] = R {
		"begin_ptr",
		in_json(0, 0, 0, 20, 50, 0, 3, 0, "[]", "[]", "[]"),
		"0",
		"false",
		cat3,
		"[[2],[3,1]]",
		"[]",
		"3",
		"2",
		"0",
		sess_json(true, 0, 3, 2, 3, false, 0, 0, 20, 50, 10, 4, 100, 30),
		pair,
		"[]",
		"[10,46,100,30]",
		prev_json(cat3, "[[2],[3,1]]", "[]", 3, false, 0, 0, 1),
	}
	rows[7] = R {
		"move_ptr",
		in_json(0, 0, 0, 60, 70, 0, 3, 2, "[]", "[]", "[]"),
		"0",
		"true",
		cat3,
		"[[2],[3,1]]",
		"[]",
		"3",
		"2",
		"0",
		sess_json(true, 0, 3, 2, 3, true, 1, 1, 60, 70, 10, 4, 100, 30),
		pair,
		ptr_preview,
		"[50,66,100,30]",
		prev_json(cat3, "[[2],[3,1]]", "[]", 3, true, 2, 3, 2),
	}
	rows[8] = R {
		"cancel",
		in_json(0, 0, 0, 0, 0, 0, 3, 2, "[]", "[]", "[]"),
		"0",
		"false",
		cat3,
		"[[2],[3,1]]",
		"[]",
		"3",
		"2",
		"0",
		ZS,
		pair,
		"[]",
		"[]",
		prev_json(cat3, "[[2],[3,1]]", "[]", 3, true, 2, 3, 2),
	}
	return rows
}

render_row :: proc(r: R, i: int) -> string {
	return fmt.tprintf(
		`{{"#meta":{{"index":%d}},"op":"%s","inp":%s,"status":%s,"changed":%s,"cat":%s,"rows":%s,"hid":%s,"rev":%s,"issued":%s,"metric":%s,"sess":%s,"cells":%s,"pcells":%s,"ghost":%s,"prev":%s}}`,
		i,
		r.op,
		r.inp,
		r.status,
		r.changed,
		r.cat,
		r.rows,
		r.hid,
		r.rev,
		r.issued,
		r.metric,
		r.sess,
		r.cells,
		r.pcells,
		r.ghost,
		r.prev,
	)
}

trace_json :: proc(rows: []R) -> string {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(
		&sb,
		`{"#meta":{"source":"hand-traced from grid.qnt"},"vars":["op","inp","status","changed","cat","rows","hid","rev","issued","metric","sess","cells","pcells","ghost","prev"],"states":[`,
	)
	for r, i in rows {
		if i > 0 {
			strings.write_string(&sb, ",\n")
		}
		strings.write_string(&sb, render_row(r, i))
	}
	strings.write_string(&sb, "]}")
	return strings.to_string(sb)
}

run_trace :: proc(t: ^testing.T, src: string) -> (ok: bool, f: q.Failure, track: ^mem.Tracking_Allocator) {
	track = new(mem.Tracking_Allocator)
	mem.tracking_allocator_init(track, context.allocator)
	context.allocator = mem.tracking_allocator(track)
	tr: q.Trace
	err := q.parse_trace(&tr, transmute([]byte)src, context.allocator)
	testing.expectf(t, err == nil, "trace should parse: %s", q.error_string(err))
	if err != nil {
		return false, {}, track
	}
	ok = q.replay_trace(driver(), &tr, "inline.itf.json", &f)
	q.destroy_trace(&tr)
	return
}

finish :: proc(t: ^testing.T, f: ^q.Failure, track: ^mem.Tracking_Allocator) {
	backing := track.backing
	context.allocator = mem.tracking_allocator(track)
	q.destroy_failure(f)
	testing.expectf(t, len(track.allocation_map) == 0, "%d leaked allocations", len(track.allocation_map))
	testing.expectf(t, len(track.bad_free_array) == 0, "%d bad frees", len(track.bad_free_array))
	mem.tracking_allocator_destroy(track)
	free(track, backing)
}

@(test)
test_good_trace_replays_without_leaks :: proc(t: ^testing.T) {
	ok, f, track := run_trace(t, trace_json(good_rows()))
	if !ok {
		fmt.eprintln(f.detail)
		for d in f.diffs {
			fmt.eprintfln("  %s: expected %s actual %s", d.field, d.expected, d.actual)
		}
	}
	testing.expect(t, ok)
	finish(t, &f, track)
}

// expect_mismatch replays a mutated trace and requires State_Mismatch at
// `step` with a diff on `field`.
expect_mismatch :: proc(t: ^testing.T, rows: []R, step: int, field: string, loc := #caller_location) {
	ok, f, track := run_trace(t, trace_json(rows))
	testing.expect(t, !ok, loc = loc)
	testing.expect_value(t, f.kind, q.Failure_Kind.State_Mismatch, loc = loc)
	testing.expect_value(t, f.step, step, loc = loc)
	found := false
	for d in f.diffs {
		if d.field == field {
			found = true
		}
	}
	testing.expectf(t, found, "no diff for field %s at step %d", field, step, loc = loc)
	finish(t, &f, track)
}

Mutation :: struct {
	step:  int,
	field: string,
	set:   proc(r: ^R),
}

@(test)
test_each_mutated_field_fails_at_the_intended_step :: proc(t: ^testing.T) {
	muts := [?]Mutation {
		// The initial state.
		{0, "rev", proc(r: ^R) {r.rev = "1"}},
		{0, "metric", proc(r: ^R) {r.metric = "0"}},
		{0, "cat", proc(r: ^R) {r.cat = "[1]"}},
		{0, "sess.act", proc(r: ^R) {r.sess = sess_json(true, 0, 0, 0, 0, false, 0, 0, 0, 0, 0, 0, 0, 0)}},
		// A load: expected ids, row boundaries, hidden set, outcome and counters.
		{1, "cat", proc(r: ^R) {r.cat = "[1,3,2]"}},
		{1, "rows", proc(r: ^R) {r.rows = "[[1,2],[3]]"}},
		{1, "hid", proc(r: ^R) {r.hid = "[2]"}},
		{1, "status", proc(r: ^R) {r.status = "6"}},
		{1, "changed", proc(r: ^R) {r.changed = "false"}},
		{1, "rev", proc(r: ^R) {r.rev = "2"}},
		{1, "issued", proc(r: ^R) {r.issued = "1"}},
		{1, "cells", proc(r: ^R) {r.cells = cells3(cell_json(1, 0, 0, 1, 10, 0), cell_json(2, 0, 10, 1, 21, 0), cell_json(3, 0, 30, 1, 30, 0))}},
		{1, "prev.rev", proc(r: ^R) {r.prev = prev_json("[]", "[]", "[]", 5, false, 0, 0, 0)}},
		// Tampering with an input changes what the real grid does, so the
		// outcome fields disagree with the expectation.
		{1, "cat", proc(r: ^R) {r.inp = in_json(0, 0, 0, 0, 0, 0, 0, 0, "[1,2]", "[[1],[2],[3]]", "[]")}},
		// Metrics and the geometry they imply.
		{2, "metric", proc(r: ^R) {r.metric = "3"}},
		{2, "rev", proc(r: ^R) {r.rev = "3"}},
		{2, "cells", proc(r: ^R) {r.cells = cells3(cell_json(1, 10, 20, 208, 10, 0), cell_json(2, 10, 36, 208, 20, 0), cell_json(3, 10, 61, 208, 30, 0))}},
		// Keyboard begin: token, counters and session.
		{3, "sess.tok", proc(r: ^R) {r.sess = sess_json(true, 1, 1, 2, 2, false, 0, 0, 0, 0, 0, 0, 0, 0)}},
		{3, "sess.drag", proc(r: ^R) {r.sess = sess_json(true, 1, 2, 1, 2, false, 0, 0, 0, 0, 0, 0, 0, 0)}},
		{3, "sess.mode", proc(r: ^R) {r.sess = sess_json(true, 0, 1, 1, 2, false, 0, 0, 0, 0, 0, 0, 0, 0)}},
		{3, "issued", proc(r: ^R) {r.issued = "2"}},
		// Keyboard move: target, placeholder and outcome.
		{4, "sess.hasT", proc(r: ^R) {r.sess = sess_json(true, 1, 1, 1, 2, false, 3, 3, 0, 0, 0, 0, 0, 0)}},
		{4, "sess.tk", proc(r: ^R) {r.sess = sess_json(true, 1, 1, 1, 2, true, 2, 3, 0, 0, 0, 0, 0, 0)}},
		{4, "sess.ta", proc(r: ^R) {r.sess = sess_json(true, 1, 1, 1, 2, true, 3, 2, 0, 0, 0, 0, 0, 0)}},
		{4, "pcells", proc(r: ^R) {r.pcells = cells3(cell_json(2, 10, 20, 208, 20, 0), cell_json(3, 10, 46, 100, 30, 1), cell_json(1, 118, 46, 100, 30, 0))}},
		{4, "pcells", proc(r: ^R) {r.pcells = "[]"}},
		{4, "changed", proc(r: ^R) {r.changed = "false"}},
		{4, "ghost", proc(r: ^R) {r.ghost = "[0,0,0,0]"}},
		{4, "prev.act", proc(r: ^R) {r.prev = prev_json("[1,2,3]", "[[1],[2],[3]]", "[]", 2, false, 1, 1, 1)}},
		// Commit: rows, revision, session end and every witness.
		{5, "rows", proc(r: ^R) {r.rows = "[[2],[3],[1]]"}},
		{5, "rev", proc(r: ^R) {r.rev = "4"}},
		{5, "sess.act", proc(r: ^R) {r.sess = sess_json(true, 1, 1, 1, 2, true, 3, 3, 0, 0, 0, 0, 0, 0)}},
		{5, "prev.drag", proc(r: ^R) {r.prev = prev_json("[1,2,3]", "[[1],[2],[3]]", "[]", 2, true, 1, 2, 1)}},
		{5, "prev.tok", proc(r: ^R) {r.prev = prev_json("[1,2,3]", "[[1],[2],[3]]", "[]", 2, true, 0, 1, 1)}},
		{5, "prev.rows", proc(r: ^R) {r.prev = prev_json("[1,2,3]", "[[1,2],[3]]", "[]", 2, true, 1, 1, 1)}},
		{5, "status", proc(r: ^R) {r.status = "11"}},
		// Pointer begin: grab offset, point, ghost.
		{6, "ghost", proc(r: ^R) {r.ghost = "[10,46,100,31]"}},
		{6, "sess.gx", proc(r: ^R) {r.sess = sess_json(true, 0, 3, 2, 3, false, 0, 0, 20, 50, 9, 4, 100, 30)}},
		{6, "sess.px", proc(r: ^R) {r.sess = sess_json(true, 0, 3, 2, 3, false, 0, 0, 21, 50, 10, 4, 100, 30)}},
		{6, "sess.sh", proc(r: ^R) {r.sess = sess_json(true, 0, 3, 2, 3, false, 0, 0, 20, 50, 10, 4, 100, 29)}},
		{6, "prev.issued", proc(r: ^R) {r.prev = prev_json("[1,2,3]", "[[2],[3,1]]", "[]", 3, false, 0, 0, 2)}},
		// Pointer move: target, ghost and projected placeholder.
		{7, "sess.tk", proc(r: ^R) {r.sess = sess_json(true, 0, 3, 2, 3, true, 0, 1, 60, 70, 10, 4, 100, 30)}},
		{7, "ghost", proc(r: ^R) {r.ghost = "[50,66,100,29]"}},
		{7, "pcells", proc(r: ^R) {r.pcells = cells3(cell_json(2, 10, 20, 208, 20, 0), cell_json(1, 10, 46, 208, 10, 1), cell_json(3, 10, 62, 208, 30, 0))}},
		{7, "cells", proc(r: ^R) {r.cells = "[]"}},
		// Cancel.
		{8, "status", proc(r: ^R) {r.status = "9"}},
		{8, "sess.act", proc(r: ^R) {r.sess = sess_json(true, 0, 3, 2, 3, false, 0, 0, 0, 0, 0, 0, 0, 0)}},
		{8, "prev.rows", proc(r: ^R) {r.prev = prev_json("[1,2,3]", "[[3,1],[2]]", "[]", 3, true, 2, 3, 2)}},
		{8, "rev", proc(r: ^R) {r.rev = "2"}},
	}
	for m in muts {
		rows := good_rows()
		m.set(&rows[m.step])
		expect_mismatch(t, rows, m.step, m.field)
	}
}

// expect_kind replays rows and requires a failure of the given kind and step.
expect_kind :: proc(t: ^testing.T, rows: []R, kind: q.Failure_Kind, step: int, loc := #caller_location) {
	ok, f, track := run_trace(t, trace_json(rows))
	testing.expect(t, !ok, loc = loc)
	testing.expect_value(t, f.kind, kind, loc = loc)
	testing.expect_value(t, f.step, step, loc = loc)
	finish(t, &f, track)
}

@(test)
test_rejected_operation_streams :: proc(t: ^testing.T) {
	rows := good_rows()
	rows[2].op = "teleport"
	expect_kind(t, rows, .Action_Rejected, 2)

	// A second init, and a trace that does not start with init.
	rows = good_rows()
	rows[3].op = "init"
	expect_kind(t, rows, .Action_Rejected, 3)
	rows = good_rows()
	rows[0].op = "load"
	expect_kind(t, rows, .Action_Rejected, 0)

	// An enum tag out of range, and a non-canonical unused input.
	rows = good_rows()
	rows[4].inp = in_json(0, 3, 9, 0, 0, 0, 2, 1, "[]", "[]", "[]")
	expect_kind(t, rows, .Action_Rejected, 4)
	rows = good_rows()
	rows[3].inp = in_json(1, 0, 0, 5, 0, 0, 2, 0, "[]", "[]", "[]")
	expect_kind(t, rows, .Action_Rejected, 3)
	rows = good_rows()
	rows[3].inp = in_json(1, 0, 0, 0, 0, 0, 2, 0, "[7]", "[]", "[]")
	expect_kind(t, rows, .Action_Rejected, 3)
	// A metric preset outside 0..3.
	rows = good_rows()
	rows[2].inp = in_json(0, 0, 0, 0, 0, 7, 1, 0, "[]", "[]", "[]")
	expect_kind(t, rows, .Action_Rejected, 2)
}

@(test)
test_empty_and_malformed_traces_are_rejected :: proc(t: ^testing.T) {
	// A trace without states is never a pass.
	empty := `{"vars":["op"],"states":[]}`
	ok, f, track := run_trace(t, empty)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Bad_Trace)
	finish(t, &f, track)

	// Truncated JSON is a parse error, not a pass.
	good := strings.clone(trace_json(good_rows()))
	defer delete(good)
	expect_parse_error(t, good[:len(good) / 2])
	expect_parse_error(t, "")
	expect_parse_error(t, "[]")
}

// expect_parse_error requires parse_trace to reject src and release itself.
expect_parse_error :: proc(t: ^testing.T, src: string, loc := #caller_location) {
	tr: q.Trace
	err := q.parse_trace(&tr, transmute([]byte)src, context.allocator)
	testing.expect(t, err != nil, loc = loc)
	if err == nil {
		q.destroy_trace(&tr)
	}
}

replace_first :: proc(s, old, repl: string) -> (out: string, ok: bool) {
	n := len(old)
	for i in 0 ..= len(s) - n {
		if s[i:i + n] == old {
			buf := make([]byte, len(s) - n + len(repl), context.temp_allocator)
			copy(buf, s[:i])
			copy(buf[i:], repl)
			copy(buf[i + len(repl):], s[i + n:])
			return string(buf), true
		}
	}
	return s, false
}

@(test)
test_malformed_rows_are_decode_failures :: proc(t: ^testing.T) {
	// Replay clears temporary storage between steps. Keep the source for all mutations.
	good := strings.clone(trace_json(good_rows()))
	defer delete(good)

	expect_decode :: proc(t: ^testing.T, src: string, loc := #caller_location) {
		ok, f, track := run_trace(t, src)
		testing.expect(t, !ok, loc = loc)
		testing.expect_value(t, f.kind, q.Failure_Kind.Decode, loc = loc)
		finish(t, &f, track)
	}

	// A missing or extra top-level variable violates the declared schema and
	// is rejected when the trace is parsed.
	missing, found := replace_first(good, `"ghost":[],"prev"`, `"prev"`)
	testing.expect(t, found)
	expect_parse_error(t, missing)
	extra, found2 := replace_first(good, `"prev":`, `"extra":1,"prev":`)
	testing.expect(t, found2)
	expect_parse_error(t, extra)

	// An extra unknown field inside a nested record.
	extra_in, found7 := replace_first(good, `"tok":0,"cat"`, `"tok":0,"zzz":1,"cat"`)
	testing.expect(t, found7)
	expect_decode(t, extra_in)

	// A wrong type: a string where an integer belongs, and an integer for a bool.
	wrong, found3 := replace_first(good, `"status":0`, `"status":"x"`)
	testing.expect(t, found3)
	expect_decode(t, wrong)
	wrong2, found4 := replace_first(good, `"changed":false`, `"changed":0`)
	testing.expect(t, found4)
	expect_decode(t, wrong2)

	// A missing input field and a nested session field.
	noinp, found5 := replace_first(good, `"tok":0,"cat"`, `"cat"`)
	testing.expect(t, found5)
	expect_decode(t, noinp)
	nosess, found6 := replace_first(good, `,"sh":0}`, `}`)
	testing.expect(t, found6)
	expect_decode(t, nosess)
}
