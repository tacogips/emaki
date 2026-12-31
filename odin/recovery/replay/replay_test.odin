#+test
#+build darwin
package main

import "core:testing"
import q "../../../vendor/raven/quint-odin"

@(test)
replay_reports_wrong_body :: proc(t: ^testing.T) {
	s: State
	if !testing.expect(t, apply_init(&s, {"init", 0, 0})) do return
	defer cleanup(&s)
	expected := Expected{
		next_body = 2, next_lease = 3, next_name = 2, next_stamp = 2,
		procs = {{live = true, lease = 1}, {live = true, lease = 2}},
	}
	expected.rows[1] = {1, 0, 1}
	expected.owed[1] = true
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	if !testing.expect(t, compare(&s, expected, &diffs)) do return
	expected.rows[1].body = 6
	testing.expect(t, !compare(&s, expected, &diffs))
	if testing.expect_value(t, len(diffs), 1) do testing.expect_value(t, diffs[0].field, "st.recs")
}

@(test)
replay_reports_wrong_want :: proc(t: ^testing.T) {
	s: State
	if !testing.expect(t, apply_init(&s, {"init", 0, 0})) do return
	defer cleanup(&s)
	if !testing.expect(t, apply_step(&s, {"choose", 1, 1})) do return
	expected := Expected{
		next_body = 2, next_lease = 3, next_name = 2, next_stamp = 2,
		procs = {{live = true, lease = 1, want = 2, want_body = 1, want_stamp = 1}, {live = true, lease = 2}},
	}
	expected.rows[1] = {1, 0, 1}
	expected.owed[1] = true
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	testing.expect(t, !compare(&s, expected, &diffs))
	if testing.expect_value(t, len(diffs), 1) do testing.expect_value(t, diffs[0].field, "st.procs")
}
