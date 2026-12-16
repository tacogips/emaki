#+test
package decisions

import "core:testing"

@(test)
test_decisions_boundaries :: proc(t: ^testing.T) {
	testing.expect_value(t, submit_gate(false, false, 1), Gate.Blocked)
	testing.expect_value(t, submit_gate(true, true, 1), Gate.Blocked)
	testing.expect_value(t, submit_gate(true, false, 0), Gate.Empty)
	testing.expect_value(t, submit_gate(true, false, 1), Gate.Send)
	id, after, ok := issue(max(u64)-1)
	testing.expect(t, ok && id == max(u64)-1 && after == max(u64))
	id, after, ok = issue(max(u64))
	testing.expect(t, !ok && id == 0 && after == max(u64))
	testing.expect(t, live(true, true, true) && !live(true, false, true))
	testing.expect_value(t, settle_submit(true, true), Action.Publish)
	testing.expect_value(t, settle_submit(false, true), Action.Clear)
	testing.expect_value(t, settle_submit(false, false), Action.Discard)
	limit := u64(max(i64))/20
	points, valid := extent(limit, 0)
	testing.expect(t, valid && points == limit*20)
	points, valid = extent(limit, 1)
	testing.expect(t, !valid && points == 0)
	points, valid = extent(max(u64), max(u64))
	testing.expect(t, !valid && points == 0)
	upper, lower := split(max(u32))
	testing.expect(t, upper == max(u32)/2 && lower == upper+1)
	testing.expect_value(t, clamp_top(5, 10, 3, false), 5)
	testing.expect_value(t, clamp_top(9, 10, 3, false), 7)
	testing.expect_value(t, clamp_top(0, 10, 3, true), 7)
	testing.expect_value(t, clamp_top(9, 3, 10, false), 0)
	testing.expect_value(t, retire(true, true, true, false, false), Release.Abandon)
	testing.expect_value(t, retire(true, true, true, false, true), Release.Complete)
	testing.expect_value(t, retire(false, true, true, false, true), Release.Hold)
}
