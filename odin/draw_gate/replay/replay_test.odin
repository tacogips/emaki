#+test
package main

import "core:testing"
import q "../../../vendor/raven/quint-odin"

@(test)
replay_reports_a_wrong_deadline :: proc(t: ^testing.T) {
	s: State
	testing.expect(t, apply_init(&s, {op = .Init}))
	testing.expect(t, apply_step(&s, {op = .Refuse}))
	want := s
	want.g.at += 1
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	testing.expect(t, !compare(&s, {st = want}, &diffs))
	testing.expect_value(t, len(diffs), 1)
}
