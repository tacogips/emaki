#+test
package emaki_workspace_decision

import "core:testing"

@(test)
invalid_tier_and_exhausted_serial :: proc(t: ^testing.T) {
	storage: [1]Pane
	st := init(storage[:], []u64{1}, 1)
	fx := apply(&st, Input{op = .Tier, id = 1, arg = 3})
	testing.expect_value(t, fx, QUIET)
	testing.expect_value(t, storage[0].tier, 0)
	_ = apply(&st, Input{op = .Tier, id = 1, arg = 2})
	storage[0].issued = ~u64(0)
	fx = apply(&st, Input{op = .Draw, id = 1, arg = 1})
	testing.expect_value(t, fx, QUIET)
	testing.expect_value(t, storage[0].x, u64(0))
	testing.expect_value(t, storage[0].issued, ~u64(0))
}

@(test)
last_representable_ticket_can_retire :: proc(t: ^testing.T) {
	storage: [1]Pane
	st := init(storage[:], []u64{1}, 1)
	_ = apply(&st, Input{op = .Tier, id = 1, arg = 2})
	limit := u64(~uint(0) >> 1)
	storage[0].issued = limit - 1
	storage[0].retired = limit - 1
	fx := apply(&st, Input{op = .Draw, id = 1, arg = 1})
	testing.expect_value(t, fx.pin, limit)
	testing.expect_value(t, apply(&st, Input{op = .Draw, id = 1, arg = 1}), QUIET)
	_ = apply(&st, Input{op = .Close, id = 1})
	fx = apply(&st, Input{op = .Finish, id = 1, arg = int(limit)})
	testing.expect_value(t, fx.done, 1)
	testing.expect_value(t, fx.release, u64(1))
	testing.expect(t, storage[0].freed)
}

@(test)
fallback_skips_absent_keys :: proc(t: ^testing.T) {
	rows := [?]Row{{0, "absent"}, {7, "live"}}
	testing.expect_value(t, choose("missing", rows[:]), u64(7))
}
