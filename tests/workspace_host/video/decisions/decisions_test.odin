#+test
package workspace_video_decisions_test

import "core:testing"
import d "emaki:workspace_host/video/decisions"

advance :: d.advance
publishable :: d.publishable
init :: d.init
step :: d.step
demand :: d.demand
pump_allowed :: d.pump_allowed
Input :: d.Input
Effect :: d.Effect

@(test)
epoch_saturates_without_wrap :: proc(t: ^testing.T) {
	testing.expect_value(t, advance(1), u64(2))
	testing.expect_value(t, advance(max(u64)-1), max(u64))
	testing.expect_value(t, advance(max(u64)), u64(0))
	testing.expect_value(t, advance(0), u64(0))
	testing.expect(t, !publishable(0, 0, false, true))
	testing.expect(t, !publishable(1, 2, false, true))
	testing.expect(t, !publishable(2, 2, true, true))
	testing.expect(t, !publishable(2, 2, false, false))
	testing.expect(t, publishable(2, 2, false, true))
}

@(test)
one_capture_then_draw :: proc(t: ^testing.T) {
	s := init()
	step(&s, {op = .Observe, generation = 7})
	gate := Input{op = .Gate, eligible = true, visible = true}
	testing.expect_value(t, step(&s, gate), Effect.Capture)
	testing.expect_value(t, step(&s, gate), Effect.Defer)
	step(&s, {op = .Observe, generation = 8})
	testing.expect_value(t, step(&s, {op = .Capture_Done, ok = true}), Effect.Reject)
	testing.expect_value(t, step(&s, {op = .Wake}), Effect.Wake)
	testing.expect_value(t, step(&s, {op = .Wake}), Effect.None)
	// The input made the capture stale, yet the next draw still proceeds.
	testing.expect_value(t, step(&s, gate), Effect.Draw)
	testing.expect_value(t, step(&s, gate), Effect.Capture)
}

@(test)
failed_capture_is_not_retried :: proc(t: ^testing.T) {
	s := init()
	step(&s, {op = .Observe, generation = 3})
	gate := Input{op = .Gate, eligible = true, visible = true}
	testing.expect_value(t, step(&s, gate), Effect.Capture)
	testing.expect_value(t, step(&s, {op = .Capture_Done}), Effect.Reject)
	testing.expect_value(t, step(&s, gate), Effect.Draw)
	testing.expect_value(t, step(&s, {op = .Append, clear = true}), Effect.Matte)
	testing.expect_value(t, step(&s, gate), Effect.Draw)
	testing.expect(t, !demand(s) && pump_allowed(s))
}

@(test)
debts_survive_close :: proc(t: ^testing.T) {
	s := init()
	step(&s, {op = .Observe, generation = 3})
	testing.expect_value(t, step(&s, {op = .Append, current = true, clear = true}), Effect.Encode)
	testing.expect_value(t, step(&s, {op = .Encoded, receipt = true, eligible = true}), Effect.Keep)
	step(&s, {op = .Close})
	testing.expect(t, s.region == .Appended && demand(s))
	testing.expect_value(t, step(&s, {op = .Retire, submitted = true, success = true}), Effect.Report_Success)
	testing.expect_value(t, step(&s, {op = .Retire, submitted = true, success = true}), Effect.None)
	testing.expect_value(t, step(&s, {op = .Poll}), Effect.None)
	testing.expect_value(t, step(&s, {op = .Poll, ok = true}), Effect.Released)
	testing.expect_value(t, step(&s, {op = .Poll, ok = true}), Effect.None)
	testing.expect(t, !demand(s) && !s.owed)
}
