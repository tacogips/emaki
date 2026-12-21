package main

// Checks the replay itself: a correct trace passes, and deliberately altered
// expected rows fail with the right field diff. The altered selection trace under
// odin/hop/tests is the retained regression case for the comparison.

import "core:mem"
import "core:testing"
import q "../../../vendor/raven/quint-odin"

GOOD :: #load("../tests/jump-immediate.itf.json", string)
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

RUST_GOOD :: #load("../tests/rust-27-ja.itf.json", string)
RUST_NARROWED :: #load("../tests/altered-rust-narrowed.itf.json", string)
RUST_JUMP :: #load("../tests/altered-rust-jump.itf.json", string)

@(test)
test_rust_policy_trace_replays_against_production_session :: proc(t: ^testing.T) {
	ok, f, track := run_trace(t, RUST_GOOD)
	testing.expect(t, ok)
	finish(t, &f, track)
}

@(test)
test_rust_altered_narrowed_text_fails_at_suffix_field :: proc(t: ^testing.T) {
	ok, f, track := run_trace(t, RUST_NARROWED)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.State_Mismatch)
	testing.expect_value(t, f.step, 2)
	found := false
	for d in f.diffs {
		if d.field == "s.sf" {
			found = true
		}
		testing.expect(t, d.field == "s.sf", "only the suffix field differs")
	}
	testing.expect(t, found, "the s.sf field diff is reported")
	finish(t, &f, track)
}

@(test)
test_rust_altered_jump_byte_fails_at_result_field :: proc(t: ^testing.T) {
	ok, f, track := run_trace(t, RUST_JUMP)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.State_Mismatch)
	testing.expect_value(t, f.step, 3)
	found := false
	for d in f.diffs {
		if d.field == "s.res.b" {
			found = true
			testing.expect_value(t, d.expected, "54")
			testing.expect_value(t, d.actual, "52")
		}
	}
	testing.expect(t, found, "the s.res.b field diff is reported")
	finish(t, &f, track)
}

@(test)
test_altered_selection_row_fails_comparison :: proc(t: ^testing.T) {
	ok, f, track := run_trace(t, ALTERED)
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.State_Mismatch)
	testing.expect_value(t, f.step, 1)
	found := false
	for d in f.diffs {
		if d.field == "s.sel" {
			found = true
			testing.expect_value(t, d.expected, "4")
			testing.expect_value(t, d.actual, "3")
		}
	}
	testing.expect(t, found, "the s.sel field diff is reported")
	finish(t, &f, track)
}
