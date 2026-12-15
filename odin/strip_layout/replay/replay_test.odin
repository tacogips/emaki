package main

// Checks the replay itself. A hand-reduced trace over every op family replays
// correctly with no leaks; then one expected value at a time is mutated in the
// init row and in later rows across each output family and the replay must
// fail at exactly that step with a State_Mismatch on the exact field, with the
// expected and actual values in the diff. Unknown ops, missing fields, wrong
// types, unknown inputs and a second init are rejected.

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import q "../../../vendor/raven/quint-odin"

Row :: struct {
	op:     string,
	a, b:   string, // JSON lists
	x, y:   int,
	z, w:   int,
	out:    string, // JSON list
	status: int,
}

good_rows :: proc() -> []Row {
	rows := make([]Row, 19, context.temp_allocator)
	rows[0] = {"init", "[]", "[]", 0, 0, 0, 0, "[]", 0}
	rows[1] = {"stack", "[1,1]", "[]", 500, 0, 0, 0, "[248,248]", 0}
	rows[2] = {"stack", "[1,2,7]", "[]", 308, 0, 0, 0, "[80,80,140]", 0}
	rows[3] = {"drag", "[2,2]", "[]", 0, 100, 404, 0, "[3,1]", 0}
	rows[4] = {"join", "[1,3]", "[]", 0, 0, 0, 0, "[2]", 0}
	rows[5] = {"transition", "[0,24,600,100]", "[8,24,600,44]", 90, 0, 0, 0, "[7,24,600,51]", 0}
	rows[6] = {"camera", "[100,3,100]", "[]", 2, 0, 0, 0, "[100,0,100,1]", 0}
	rows[7] = {"exit", "[600,600,600]", "[]", 1200, 45, 0, 2, "[2666,733,733,11,45,3,2,0,2,600]", 0}
	rows[8] = {"tiers", "[600,600,600]", "[]", 600, 0, 1, 0, "[0,1,2]", 0}
	rows[9] = {"snap", "[600,600,600]", "[]", 600, 2600, 0, 0, "[1]", 0}
	rows[10] = {"wheel", "[0,1]", "[1,1,0,0]", 0, 0, 0, 0, "[1,40]", 0}
	rows[11] = {"fail", "[]", "[]", 0, 0, 0, 0, "[0]", 3}
	rows[12] = {"fail", "[]", "[]", 1, 0, 0, 0, "[0]", 2}
	rows[13] = {"fail", "[]", "[]", 2, 0, 0, 0, "[0]", 1}
	rows[14] = {"tset", "[5,10,1,10,9,10]", "[9,20,1,10,5,30,7,20]", 0, 0, 0, 0, "[2,5,10,30,9,10,20]", 0}
	rows[15] = {"tkeys", "[9,1,1,0,4,2,2,0]", "[4,2,3,2,1,2,2,0,8,0]", 0, 0, 0, 0, "[3,1,2,3,2,8,0]", 0}
	rows[16] = {"interrupt", "[1,1,3,1,1,3]", "[]", 428, 90, 0, 0, "[12800,19200,6400,18400,18400,2,1,7900,6400,0]", 0}
	rows[17] = {"tierchg", "[600,600,600]", "[]", 600, 0, 1, 600, "[1800,600,1200,1,3,3,1,1,2,0,3,1]", 0}
	rows[18] = {"tset", "[1,0]", "[2,0,2,5]", 0, 0, 0, 0, "[]", 2}
	return rows
}

trace_json :: proc(rows: []Row) -> string {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, `{"#meta":{"source":"hand-reduced from layout.qnt"},"vars":["op","inp","out","status"],"states":[`)
	for r, i in rows {
		if i > 0 {
			strings.write_string(&sb, ",\n")
		}
		fmt.sbprintf(
			&sb,
			`{{"#meta":{{"index":%d}},"op":"%s","inp":{{"a":%s,"b":%s,"x":%d,"y":%d,"z":%d,"w":%d}},"out":%s,"status":%d}}`,
			i,
			r.op,
			r.a,
			r.b,
			r.x,
			r.y,
			r.z,
			r.w,
			r.out,
			r.status,
		)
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
	testing.expect(t, ok)
	finish(t, &f, track)
}

// expect_mismatch replays a mutated trace and requires State_Mismatch at
// `step` with a diff on `field` carrying the given expected and actual text.
expect_mismatch :: proc(t: ^testing.T, rows: []Row, step: int, field, expected, actual: string, loc := #caller_location) {
	ok, f, track := run_trace(t, trace_json(rows))
	testing.expect(t, !ok, loc = loc)
	testing.expect_value(t, f.kind, q.Failure_Kind.State_Mismatch, loc = loc)
	testing.expect_value(t, f.step, step, loc = loc)
	found := false
	for d in f.diffs {
		if d.field == field {
			found = true
			testing.expect_value(t, d.expected, expected, loc = loc)
			testing.expect_value(t, d.actual, actual, loc = loc)
		}
	}
	testing.expectf(t, found, "no diff for field %s", field, loc = loc)
	finish(t, &f, track)
}

@(test)
test_mutated_outputs_fail_at_the_intended_step :: proc(t: ^testing.T) {
	Mut :: struct {
		step:     int,
		out:      string,
		expected: string, // %v of the mutated expected list
		actual:   string, // %v of the real list
	}
	muts := [?]Mut {
		{0, "[1]", "[1]", "[]"}, // init row
		{1, "[248,247]", "[248, 247]", "[248, 248]"},
		{2, "[80,80,141]", "[80, 80, 141]", "[80, 80, 140]"},
		{3, "[3,2]", "[3, 2]", "[3, 1]"},
		{4, "[3]", "[3]", "[2]"},
		{5, "[7,24,600,52]", "[7, 24, 600, 52]", "[7, 24, 600, 51]"},
		{6, "[100,0,100,0]", "[100, 0, 100, 0]", "[100, 0, 100, 1]"},
		{7, "[2666,733,733,11,45,3,2,0,2,601]", "[2666, 733, 733, 11, 45, 3, 2, 0, 2, 601]", "[2666, 733, 733, 11, 45, 3, 2, 0, 2, 600]"},
		{8, "[0,1,1]", "[0, 1, 1]", "[0, 1, 2]"},
		{9, "[0]", "[0]", "[1]"},
		{10, "[1,41]", "[1, 41]", "[1, 40]"},
		{11, "[1]", "[1]", "[0]"},
		{14, "[2,5,10,30,9,10,21]", "[2, 5, 10, 30, 9, 10, 21]", "[2, 5, 10, 30, 9, 10, 20]"},
		{15, "[3,1,2,3,2,8,1]", "[3, 1, 2, 3, 2, 8, 1]", "[3, 1, 2, 3, 2, 8, 0]"},
		{
			16,
			"[12800,19200,6400,18400,18400,2,1,7901,6400,0]",
			"[12800, 19200, 6400, 18400, 18400, 2, 1, 7901, 6400, 0]",
			"[12800, 19200, 6400, 18400, 18400, 2, 1, 7900, 6400, 0]",
		},
		{17, "[1800,600,1200,1,3,3,1,1,2,0,3,2]", "[1800, 600, 1200, 1, 3, 3, 1, 1, 2, 0, 3, 2]", "[1800, 600, 1200, 1, 3, 3, 1, 1, 2, 0, 3, 1]"},
	}
	for m in muts {
		rows := good_rows()
		rows[m.step].out = m.out
		expect_mismatch(t, rows, m.step, "out", m.expected, m.actual)
	}
}

@(test)
test_mutated_status_and_length_fail :: proc(t: ^testing.T) {
	rows := good_rows()
	rows[11].status = 0
	expect_mismatch(t, rows, 11, "status", "0", "3")
	rows = good_rows()
	rows[13].status = 3
	expect_mismatch(t, rows, 13, "status", "3", "1")
	rows = good_rows()
	rows[18].status = 0 // a duplicate keyed id is rejected, not an empty success
	expect_mismatch(t, rows, 18, "status", "0", "2")
	rows = good_rows()
	rows[18].out = "[0]"
	expect_mismatch(t, rows, 18, "out", "[0]", "[]")
	rows = good_rows()
	rows[1].out = "[248,248,0]" // one element too long
	expect_mismatch(t, rows, 1, "out", "[248, 248, 0]", "[248, 248]")
	rows = good_rows()
	rows[1].out = "[]" // one list shorter
	expect_mismatch(t, rows, 1, "out", "[]", "[248, 248]")
}

@(test)
test_unknown_op_is_rejected :: proc(t: ^testing.T) {
	rows := good_rows()
	rows[2].op = "teleport"
	ok, f, track := run_trace(t, trace_json(rows))
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Action_Rejected)
	testing.expect_value(t, f.step, 2)
	finish(t, &f, track)
}

@(test)
test_second_init_and_invalid_inputs_are_rejected :: proc(t: ^testing.T) {
	rows := good_rows()
	rows[3].op = "init"
	ok, f, track := run_trace(t, trace_json(rows))
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Action_Rejected)
	finish(t, &f, track)

	// A camera action outside {0, 1, 2} is not guessed.
	rows = good_rows()
	rows[6].x = 7
	ok, f, track = run_trace(t, trace_json(rows))
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Action_Rejected)
	finish(t, &f, track)

	// A negative drag index is out of range.
	rows = good_rows()
	rows[3].x = -1
	ok, f, track = run_trace(t, trace_json(rows))
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Action_Rejected)
	finish(t, &f, track)
}

@(test)
test_malformed_rows_are_decode_failures :: proc(t: ^testing.T) {
	// Replay clears temporary storage between steps. Keep the source for all mutations.
	good := strings.clone(trace_json(good_rows()))
	defer delete(good)
	// A missing input field.
	missing, found := replace_first(good, `,"w":0}`, `}`)
	testing.expect(t, found)
	ok, f, track := run_trace(t, missing)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Decode)
	finish(t, &f, track)

	// A wrong type: a string where a list belongs.
	wrong, found2 := replace_first(good, `"a":[1,1]`, `"a":"x"`)
	testing.expect(t, found2)
	ok, f, track = run_trace(t, wrong)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Decode)
	finish(t, &f, track)

	// An extra unknown field.
	extra, found3 := replace_first(good, `"w":0}`, `"w":0,"extra":1}`)
	testing.expect(t, found3)
	ok, f, track = run_trace(t, extra)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Decode)
	finish(t, &f, track)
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
