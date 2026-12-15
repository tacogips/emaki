package main

// Checks the replay itself. A hand-derived trace over every state-machine op
// family plus both scripted ops replays correctly with no leaks; then one
// expected value at a time is mutated in the init row and in every later row
// and the replay must fail at exactly that step with a State_Mismatch on the
// exact field, with the expected and actual values in the diff. Unknown ops,
// illegal codes, a second init, missing or extra fields and wrong types are
// rejected. The trace exercises the real controller (a click replay, a
// delayed wheel settlement and its stale timer, capture ownership, visibility
// notifications, the divider and glide scripts), so a mutation of the
// controller itself shows up as a mismatch against these rows.

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import q "../../../vendor/raven/quint-odin"

Row :: struct {
	op:     string,
	t:      int,
	x:      int,
	y:      int,
	z:      int,
	out:    []int,
	status: int,
}

ints :: proc(vs: ..int) -> []int {
	r := make([]int, len(vs), context.temp_allocator)
	copy(r, vs)
	return r
}

good_rows :: proc() -> []Row {
	rows := make([]Row, 18, context.temp_allocator)
	rows[0] = {"init", 0, 0, 0, 0, ints(0, 0, 0, -1, 0, -1, -1, 0, 0, 0, 0, 0, 0, 0, -9), 0}
	rows[1] = {"add", 0, 0, 0, 0, ints(1, 0, 0, -1, 0, -1, -1, 1, 0, 0, 0, 0, 0, 0, 0, -9), 0}
	rows[2] = {"add", 0, 0, 0, 0, ints(1, 0, 0, -1, 0, -1, -1, 2, 1, 0, 0, 0, 0, 0, 0, 1, -9), 0}
	rows[3] = {"add", 0, 0, 0, 0, ints(1, 0, 0, -1, 0, -1, -1, 3, 2, 600, 0, 0, 0, 0, 0, 1, 2, -9), 0}
	rows[4] = {"frame", 0, 0, 0, 0, ints(0, 0, 0, -1, 0, -1, -1, 3, 2, 600, 600, 0, 0, 0, 0, 1, 2, -9, 0, 1, 1, 0, 2, 0), 0}
	rows[5] = {"wheel", 3200, 50, 0, 0, ints(1, 0, 0, -1, 1, 1, 3350, 3, 2, 600, 550, 0, 0, 0, 0, 1, 2, -9), 0}
	rows[6] = {"timer", 3350, 1, 0, 0, ints(1, 0, 0, -1, 0, -1, -1, 3, 1, 600, 550, 0, 0, 0, 0, 1, 2, -9), 0}
	rows[7] = {"timer", 3400, 1, 0, 0, ints(0, 0, 0, -1, 0, -1, -1, 3, 1, 600, 550, 0, 0, 0, 0, 1, 2, -9), 5}
	rows[8] = {"key", 3500, 5, 0, 0, ints(0, 0, 0, -1, 0, -1, -1, 3, 1, 600, 550, 0, 0, 0, 0, 1, 2, -9), 0}
	rows[9] = {"add", 3500, 0, 0, 0, ints(0, 0, 0, -1, 0, -1, -1, 3, 1, 600, 550, 0, 0, 0, 0, 1, 2, -9), 3}
	rows[10] = {"frame", 3500, 0, 0, 0, ints(0, 0, 0, -1, 0, -1, -1, 3, 1, 600, 600, 0, 0, 0, 0, 1, 2, -9), 0}
	rows[11] = {"down", 6600, 1, 0, 0, ints(1, 1, 0, -1, 0, -1, -1, 3, 1, 600, 600, 0, 1, 1, 0, 1, 2, -9), 0}
	rows[12] = {"up", 6610, 1, 0, 0, ints(1, 2, 1, 1, 0, -1, -1, 3, 1, 600, 600, 0, 0, 0, 0, 1, 2, -9), 0}
	rows[13] = {"divider", 6610, 124, 0, 0, ints(1500, 500), 0}
	rows[14] = {"glide", 6610, 0, 0, 0, ints(1, 1, 1, 1), 0}
	rows[15] = {"deactivate", 6700, 0, 0, 0, ints(0, 0, 0, -1, 0, -1, -1, 3, 1, 600, 600, 0, 0, 0, 0, 1, 2, -9), 0}
	// A Left press on the header strip of the focused column holds capture; its
	// release over the same header is a click that changes nothing here.
	rows[16] = {"hdown", 6710, 0, 0, 0, ints(1, 1, 0, -1, 0, -1, -1, 3, 1, 600, 600, 0, 0, 0, 0, 1, 2, -9), 0}
	rows[17] = {"hup", 6720, 0, 0, 0, ints(1, 2, 0, -1, 0, -1, -1, 3, 1, 600, 600, 0, 0, 0, 0, 1, 2, -9), 0}
	return rows
}

trace_json :: proc(rows: []Row) -> string {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, `{"#meta":{"source":"hand-derived from controller.qnt"},"vars":["op","inp","out","status","m"],"states":[`)
	for r, i in rows {
		if i > 0 {
			strings.write_string(&sb, ",\n")
		}
		fmt.sbprintf(&sb, `{{"#meta":{{"index":%d}},"op":"%s","inp":{{"t":%d,"x":%d,"y":%d,"z":%d}},"out":[`, i, r.op, r.t, r.x, r.y, r.z)
		for v, k in r.out {
			if k > 0 {
				strings.write_string(&sb, ",")
			}
			fmt.sbprintf(&sb, "%d", v)
		}
		fmt.sbprintf(&sb, `],"status":%d,"m":{{}}}}`, r.status)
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
	testing.expectf(t, ok, "failure: kind %v step %d diffs %v", f.kind, f.step, f.diffs)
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

// Every row's expected observation is perturbed one element at a time, at a
// different position per row (including the init row), so each family of the
// real controller output is covered: result flags, pending token and deadline,
// counts, focus, camera, visual position, phase, ownership, IDs, visibility
// changes and both scripted outputs.
@(test)
test_mutated_outputs_fail_at_the_intended_step_and_field :: proc(t: ^testing.T) {
	n := len(good_rows())
	for step in 0 ..< n {
		rows := good_rows()
		k := (step * 5 + 1) % len(rows[step].out)
		actual := fmt.aprintf("%v", rows[step].out)
		rows[step].out[k] += 1
		expected := fmt.aprintf("%v", rows[step].out)
		expect_mismatch(t, rows, step, "out", expected, actual)
		delete(actual)
		delete(expected)
	}
}

@(test)
test_mutated_status_and_length_fail :: proc(t: ^testing.T) {
	rows := good_rows()
	rows[7].status = 0
	expect_mismatch(t, rows, 7, "status", "0", "5")
	rows = good_rows()
	rows[9].status = 0
	expect_mismatch(t, rows, 9, "status", "0", "3")
	rows = good_rows()
	rows[5].status = 5
	expect_mismatch(t, rows, 5, "status", "5", "0")
	rows = good_rows()
	rows[13].out = ints(1500, 500, 0) // one element too long
	expect_mismatch(t, rows, 13, "out", "[1500, 500, 0]", "[1500, 500]")
	rows = good_rows()
	rows[14].out = ints() // one list shorter
	expect_mismatch(t, rows, 14, "out", "[]", "[1, 1, 1, 1]")
	// A header press that no longer releases capture on its release is rejected.
	rows = good_rows()
	rows[17].out[1] = 0
	expect_mismatch(t, rows, 17, "out", "[1, 0, 0, -1, 0, -1, -1, 3, 1, 600, 600, 0, 0, 0, 0, 1, 2, -9]", "[1, 2, 0, -1, 0, -1, -1, 3, 1, 600, 600, 0, 0, 0, 0, 1, 2, -9]")
	// A glide that stops the layout clock reports 0 for the last scripted element.
	rows = good_rows()
	rows[14].out[3] = 0
	expect_mismatch(t, rows, 14, "out", "[1, 1, 1, 0]", "[1, 1, 1, 1]")
}

// A changed input is dispatched to the real controller, so its observable
// effect diverges from the recorded expectation at that very row.
@(test)
test_mutated_input_changes_the_real_observation :: proc(t: ^testing.T) {
	rows := good_rows()
	rows[5].x = 51 // wheel by 51: the visual position becomes 549, not 550
	actual := "[1, 0, 0, -1, 1, 1, 3350, 3, 2, 600, 549, 0, 0, 0, 0, 1, 2, -9]"
	expected := "[1, 0, 0, -1, 1, 1, 3350, 3, 2, 600, 550, 0, 0, 0, 0, 1, 2, -9]"
	expect_mismatch(t, rows, 5, "out", expected, actual)
}

@(test)
test_unknown_op_and_illegal_codes_are_rejected :: proc(t: ^testing.T) {
	rows := good_rows()
	rows[2].op = "teleport"
	ok, f, track := run_trace(t, trace_json(rows))
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Action_Rejected)
	testing.expect_value(t, f.step, 2)
	finish(t, &f, track)

	// An unmapped key code is not guessed.
	rows = good_rows()
	rows[8].x = 9
	ok, f, track = run_trace(t, trace_json(rows))
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Action_Rejected)
	testing.expect_value(t, f.step, 8)
	finish(t, &f, track)

	// An unmapped button code.
	rows = good_rows()
	rows[11].x = 2
	ok, f, track = run_trace(t, trace_json(rows))
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Action_Rejected)
	finish(t, &f, track)

	// A terminal flag outside {0, 1}.
	rows = good_rows()
	rows[5].z = 2
	ok, f, track = run_trace(t, trace_json(rows))
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Action_Rejected)
	finish(t, &f, track)

	// A negative time and a negative pane ID.
	rows = good_rows()
	rows[1].t = -1
	ok, f, track = run_trace(t, trace_json(rows))
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Action_Rejected)
	finish(t, &f, track)
}

@(test)
test_second_init_is_rejected :: proc(t: ^testing.T) {
	rows := good_rows()
	rows[3].op = "init"
	ok, f, track := run_trace(t, trace_json(rows))
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Action_Rejected)
	finish(t, &f, track)

	// The first row must be init with zero inputs.
	rows = good_rows()
	rows[0].t = 1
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
	missing, found := replace_first(good, `,"z":0}`, `}`)
	testing.expect(t, found)
	ok, f, track := run_trace(t, missing)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Decode)
	finish(t, &f, track)

	// A wrong type: a string where a list belongs.
	wrong, found2 := replace_first(good, `"out":[1,0,0,-1,0,-1,-1,1,0,0,0,0,0,0,0,-9]`, `"out":"x"`)
	testing.expect(t, found2)
	ok, f, track = run_trace(t, wrong)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Decode)
	finish(t, &f, track)

	// An extra unknown input field.
	extra, found3 := replace_first(good, `"z":0}`, `"z":0,"extra":1}`)
	testing.expect(t, found3)
	ok, f, track = run_trace(t, extra)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Decode)
	finish(t, &f, track)

	// A missing row variable (the status).
	nostatus, found4 := replace_first(good, `"status":3,"m":{}`, `"m":{}`)
	testing.expect(t, found4)
	// Missing declared variables fail at ITF parsing, before driver decoding.
	trace: q.Trace
	err := q.parse_trace(&trace, transmute([]byte)nostatus, context.allocator)
	defer if err == nil { q.destroy_trace(&trace) }
	testing.expect(t, err != nil && err.?.kind == .Missing_Field && err.?.detail == "status")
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
