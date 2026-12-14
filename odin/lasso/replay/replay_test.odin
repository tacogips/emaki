package main

// Checks the replay itself: a correct trace passes with no leaks, and a
// deliberately altered expected row fails with the right field diff. The
// altered trace under odin/lasso/tests is the retained regression case for
// the comparison.

import "core:mem"
import "core:testing"
import q "../../../vendor/raven/quint-odin"

GOOD :: #load("../tests/immediate.itf.json", string)
ALTERED :: #load("../tests/altered-selection.itf.json", string)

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
test_altered_selection_row_fails_comparison :: proc(t: ^testing.T) {
	ok, f, track := run_trace(t, ALTERED)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.State_Mismatch)
	testing.expect_value(t, f.step, 3)
	found := false
	for d in f.diffs {
		if d.field == "s.ev.sel" {
			found = true
			testing.expect_value(t, d.expected, "2")
			testing.expect_value(t, d.actual, "1")
		}
	}
	testing.expect(t, found, "the s.ev.sel field diff is reported")
	finish(t, &f, track)
}
