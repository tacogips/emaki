package main

// Checks the replay itself: a correct trace passes with no leaks, and a
// deliberately altered expected row fails with the right field diff. The
// altered trace under odin/strip_gesture/tests is the retained regression case
// for the comparison. Unknown ops, malformed rows, out-of-range or noncanonical
// inputs and an illegal action sequence are rejected.

import "core:mem"
import "core:testing"
import q "../../../vendor/raven/quint-odin"

GOOD :: #load("../tests/basic.itf.json", string)
ALTERED :: #load("../tests/altered-camera.itf.json", string)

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

expect_rejected :: proc(t: ^testing.T, src: string, kind: q.Failure_Kind) {
	ok, f, track := run_trace(t, src)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, kind)
	finish(t, &f, track)
}

@(test)
test_correct_trace_replays_without_leaks :: proc(t: ^testing.T) {
	ok, f, track := run_trace(t, GOOD)
	testing.expect(t, ok)
	finish(t, &f, track)
}

@(test)
test_altered_camera_row_fails_comparison :: proc(t: ^testing.T) {
	ok, f, track := run_trace(t, ALTERED)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.State_Mismatch)
	testing.expect_value(t, f.step, 2)
	found := false
	for d in f.diffs {
		if d.field == "st.cam" {
			found = true
			testing.expect_value(t, d.expected, "215")
			testing.expect_value(t, d.actual, "210")
		}
	}
	testing.expect(t, found, "the st.cam field diff is reported")
	testing.expect_value(t, len(f.diffs), 1)
	finish(t, &f, track)
}

@(test)
test_mutated_outcome_and_click_rows_fail :: proc(t: ^testing.T) {
	// The settle payload, the consumption flag and the click result are all compared.
	bad, ok := replace_first(GOOD, `"res":{"k":7,"v":210}`, `"res":{"k":7,"v":211}`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .State_Mismatch)
	bad, ok = replace_first(GOOD, `"consumed":true`, `"consumed":false`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .State_Mismatch)
	bad, ok = replace_first(GOOD, `"clk":{"valid":true,"h1":1,"h2":1}`, `"clk":{"valid":false,"h1":1,"h2":1}`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .State_Mismatch)
	bad, ok = replace_first(GOOD, `"hist":[{"t":0,"c":210}]`, `"hist":[{"t":1,"c":210}]`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .State_Mismatch)
}

@(test)
test_unknown_op_is_rejected :: proc(t: ^testing.T) {
	// The implementation must refuse the action instead of guessing.
	bad, ok := replace_first(GOOD, `"op":"down"`, `"op":"teleport"`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .Action_Rejected)
}

@(test)
test_illegal_sequences_are_rejected :: proc(t: ^testing.T) {
	// A second init row.
	bad, ok := replace_first(GOOD, `"op":"down"`, `"op":"init"`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .Action_Rejected)
	// The first row is not init.
	bad, ok = replace_first(GOOD, `"op":"init"`, `"op":"cancel"`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .Action_Rejected)
}

@(test)
test_out_of_range_and_noncanonical_inputs_are_rejected :: proc(t: ^testing.T) {
	bad, ok := replace_first(GOOD, `"btn":1`, `"btn":7`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .Action_Rejected)
	// An unused input field must be the canonical zero: init does not use dt.
	bad, ok = replace_first(GOOD, `"dt":0`, `"dt":5`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .Action_Rejected)
	// A move needs a positive scale.
	bad, ok = replace_first(GOOD, `"x":-10,"y":0,"t":0,"cam":200,"scale":1`, `"x":-10,"y":0,"t":0,"cam":200,"scale":0`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .Action_Rejected)
	// A pane ID above the u64 range.
	bad, ok = replace_first(GOOD, `"ida":1`, `"ida":-1`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .Action_Rejected)
}

@(test)
test_malformed_row_is_rejected :: proc(t: ^testing.T) {
	// A missing input field is a decode failure, not a default.
	bad, ok := replace_first(GOOD, `"rx":0`, `"rq":0`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .Decode)
	// An extra field is a decode failure too.
	bad, ok = replace_first(GOOD, `"clk":{"valid":false,"h1":-1,"h2":-1}`, `"clk":{"valid":false,"h1":-1,"h2":-1,"extra":0}`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .Decode)
	// A wrongly typed field.
	bad, ok = replace_first(GOOD, `"over":true`, `"over":1`)
	testing.expect(t, ok)
	expect_rejected(t, bad, .Decode)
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
test_matching_down_does_not_reclaim :: proc(t: ^testing.T) {
	ok, f, track := run_trace(t, #load("../tests/cancel-no-reclaim.itf.json", string))
	testing.expect(t, ok)
	finish(t, &f, track)
}
