package main

// Checks the replay itself: a correct trace passes with no leaks, and a
// deliberately altered expected row fails with the right field diff. The
// altered trace under odin/strip/tests is the retained regression case for the
// comparison. Unknown ops and malformed rows are rejected.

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
	testing.expect_value(t, f.step, 1)
	found := false
	for d in f.diffs {
		if d.field == "st.cam" {
			found = true
			testing.expect_value(t, d.expected, "5")
			testing.expect_value(t, d.actual, "0")
		}
	}
	testing.expect(t, found, "the st.cam field diff is reported")
	finish(t, &f, track)
}

@(test)
test_unknown_op_is_rejected :: proc(t: ^testing.T) {
	// Same trace with the op of step 1 renamed: the implementation must refuse
	// the action instead of guessing.
	bad, _ := replace_first(GOOD, `"op":"insert"`, `"op":"teleport"`)
	ok, f, track := run_trace(t, bad)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.Action_Rejected)
	finish(t, &f, track)
}

@(test)
test_malformed_row_is_rejected :: proc(t: ^testing.T) {
	// A missing input field is a decode failure, not a default.
	bad, _ := replace_first(GOOD, `"vp":200`, `"vq":200`)
	ok, f, track := run_trace(t, bad)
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
