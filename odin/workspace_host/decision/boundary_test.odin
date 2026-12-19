#+test
package emaki_workspace_decision

import "core:testing"

@(test)
invalid_tier_and_exhausted_serial :: proc(t: ^testing.T) {
	storage: [1]Pane
	st := init(storage[:], []u64{1}, 1)
	fx := fixture_step(&st, Input{op = .tier, id = 1, arg = 3})
	testing.expect_value(t, fx, QUIET)
	testing.expect_value(t, storage[0].tier, 0)
	_ = fixture_step(&st, Input{op = .tier, id = 1, arg = 2})
	storage[0].issued, storage[0].retired = max(u64), max(u64)
	exhausted := apply(&st,.draw,1,1,1,0)
	testing.expect(t, exhausted.limit && st.stopped && exhausted.blur == 1)
	testing.expect_value(t, storage[0].x, u64(0))
	testing.expect_value(t, storage[0].issued, ~u64(0))
}

@(test)
last_representable_ticket_can_retire :: proc(t: ^testing.T) {
	storage: [1]Pane
	st := init(storage[:], []u64{1}, 1)
	_ = fixture_step(&st, Input{op = .tier, id = 1, arg = 2})
	limit := max(u64)
	storage[0].issued, storage[0].retired = limit-1, limit-1
	storage[0].bridge_gone = true
	fx := apply(&st,.draw,1,1,7,0)
	testing.expect_value(t, fx.pin, limit)
	testing.expect(t, apply(&st,.draw,1,1,8,0).limit && st.stopped)
	_ = apply(&st,.close,1,0,0,0)
	_ = apply(&st,.permit,1,0,0,0)
	fx = apply(&st,.retire,1,i128(limit),7,2)
	testing.expect_value(t, fx.done, 1)
	testing.expect_value(t, fx.release, u64(1))
	testing.expect(t, storage[0].freed)
}

@(test)
fallback_skips_absent_keys :: proc(t: ^testing.T) {
	rows := [?]Row{{0, "absent"}, {7, "live"}}
	testing.expect_value(t, choose("missing", rows[:]), u64(7))
}
