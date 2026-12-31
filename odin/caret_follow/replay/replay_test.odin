#+test
package main

import "core:testing"
import q "../../../vendor/raven/quint-odin"

@(test)
replay_reports_a_wrong_count :: proc(t: ^testing.T) {
	s: State
	testing.expect(t, apply_init(&s, {op = .Init}))
	testing.expect(t, apply_step(&s, {op = .Mark}))
	testing.expect(t, apply_step(&s, {op = .Present}))
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	testing.expect(t, !compare(&s, {marked = true, open = true, seen = 0, tells = 2}, &diffs))
	testing.expect_value(t, len(diffs), 1)
}
