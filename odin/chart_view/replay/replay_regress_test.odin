package main

import "core:mem"
import "core:strings"
import "core:testing"
import ci "../interaction"
import q "../../../vendor/raven/quint-odin"

// Round 3 regressions (review-r2.md R2-M1, R2-H1): observation faults seen while a step
// ran (pre-state, effects) must survive `compare`, and the pre-state mode comes from the
// chart rather than from a cache.

has_observation :: proc(diffs: []q.Field_Diff, msg: string) -> bool {
	for d in diffs {
		if d.field == "observation" && d.actual == msg {
			return true
		}
	}
	return false
}

@(test)
test_pre_state_fault_survives_compare_and_compare_is_idempotent :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	s: State
	if !fresh(t, &s, init_of(20, 300, labels_of(0, 1, 2), 1)) {return}
	// Inject fractional tooltip travel before the step and restore it before comparison.
	// The pinned viewport would normalize an injected scroll offset.
	s.c.tt_travel = 10.5
	if !act(t, &s, "leave") {
		cleanup(&s)
		return
	}
	testing.expect(t, len(s.step_bad) > 0, "apply_step recorded the pre-state fault")
	if len(s.step_bad) == 0 {
		cleanup(&s)
		return
	}
	s.c.tt_travel = 0
	recorded := strings.clone(s.step_bad[0], context.temp_allocator)

	e := Expected {
		action = Action{op = "leave"},
	}
	diffs := make([dynamic]q.Field_Diff, context.temp_allocator)
	testing.expect(t, !compare(&s, e, &diffs), "a pre-state fault must fail the comparison")
	testing.expectf(t, has_observation(diffs[:], recorded), "fault %q lost: %v", recorded, diffs[:])
	testing.expect_value(t, len(s.bad), 0)
	first := len(diffs)

	clear(&diffs)
	testing.expect(t, !compare(&s, e, &diffs), "second compare still fails")
	testing.expectf(t, has_observation(diffs[:], recorded), "fault %q lost on the second compare", recorded)
	testing.expect_value(t, len(diffs), first)

	cleanup(&s)
	testing.expectf(t, len(track.allocation_map) == 0, "%d leaked allocations", len(track.allocation_map))
	testing.expectf(t, len(track.bad_free_array) == 0, "%d bad frees", len(track.bad_free_array))
}

@(test)
test_effect_fault_survives_compare :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s, init_of(20, 300, labels_of(0), 0)) {return}
	defer cleanup(&s)
	// effects_of records more effects than the model's bound; keep_bad moves it to step_bad.
	effs: [MAX_EFFS + 1]ci.Effect
	for i in 0 ..< len(effs) {
		effs[i] = ci.Edge_Pan{direction = 1}
	}
	r := effects_of(&s, effs[:])
	testing.expect_value(t, r.n, MAX_EFFS)
	testing.expect_value(t, len(s.bad), 1)
	keep_bad(&s)
	testing.expect_value(t, len(s.bad), 0)
	testing.expect_value(t, len(s.step_bad), 1)

	want := snap_of(t, &s)
	e := Expected {
		action = Action{op = "init"},
		st     = want,
		pre    = want,
	}
	diffs := make([dynamic]q.Field_Diff, context.temp_allocator)
	testing.expect(t, !compare(&s, e, &diffs), "an effect overflow must fail the comparison")
	testing.expectf(t, has_observation(diffs[:], s.step_bad[0]), "effect fault lost: %v", diffs[:])
}

@(test)
test_a_new_step_discards_the_previous_steps_faults :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s, init_of(20, 300, labels_of(0, 1), 1)) {return}
	defer cleanup(&s)
	s.c.tt_travel = 10.5
	if !act(t, &s, "leave") {return}
	testing.expect(t, len(s.step_bad) > 0)
	s.c.tt_travel = 0
	if !act(t, &s, "leave") {return}
	testing.expectf(t, len(s.step_bad) == 0, "stale faults kept: %v", s.step_bad[:])
}

@(test)
test_pre_mode_is_read_from_the_chart_not_a_cache :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s, init_of(20, 300, labels_of(0, 1), 2)) {return}
	defer cleanup(&s)
	// Corrupt the fixture before the step: the pre snapshot must carry what the chart has.
	s.c.fixture.scroll_mode = .None
	if !act(t, &s, "leave") {return}
	testing.expect_value(t, s.pre.mode, 0)
	want := snap_of(t, &s)
	e := Expected {
		action = Action{op = "leave"},
		st     = want,
		pre    = want,
	}
	e.pre.mode = 2 // what the model expects from the unmodified fixture
	diffs := make([dynamic]q.Field_Diff, context.temp_allocator)
	testing.expect(t, !compare(&s, e, &diffs), "a fixture changed before the step is detected in pre")
	found := false
	for d in diffs {
		if d.field == "pre.mode" {
			found = true
		}
	}
	testing.expectf(t, found, "pre.mode diff missing: %v", diffs[:])
}

@(test)
test_undeclared_top_level_field_is_rejected_by_the_parser :: proc(t: ^testing.T) {
	good := strings.clone(trace_json(good_rows()))
	defer delete(good)
	src, _ := strings.replace(good, `"cons":false}`, `"cons":false,"extra":1}`, 1, context.temp_allocator)
	testing.expect(t, src != good)
	tr: q.Trace
	err := q.parse_trace(&tr, transmute([]byte)src, context.temp_allocator)
	testing.expect(t, err != nil, "the parser rejects a field absent from vars")
}
