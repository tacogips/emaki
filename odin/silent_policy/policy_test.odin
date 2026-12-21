#+test
package silent_policy

import "core:testing"

all_facts :: Facts{true, true, true, true, true, true, true, true, true, true, true}

ready :: proc() -> Life {
	l, _, _ := step({}, .Turn_Begin, all_facts)
	return l
}

@(test)
admission_exclusions :: proc(t: ^testing.T) {
	for bits in 0 ..< 32 {
		i := Admission_Input{driver = bits & 1 != 0, unattended = bits & 2 != 0, activate = bits & 4 != 0, excluded = bits & 8 != 0, reading = bits & 16 != 0}
		a := admit(i)
		if a == .Driven {
			testing.expect(t, i.driver && i.unattended && !i.activate && !i.excluded && !i.reading)
		}
		if i.unattended && i.activate {testing.expect_value(t, a, Admission.Reject_Mixed)}
		if !i.driver && !(i.unattended && i.activate) {testing.expect_value(t, a, Admission.Plain)}
		if i.driver && i.unattended && !i.activate && !i.excluded && !i.reading {testing.expect_value(t, a, Admission.Driven)}
	}
}

@(test)
delivery_requires_every_fact :: proc(t: ^testing.T) {
	l := ready()
	testing.expect_value(t, decide(l, all_facts), Denial.None)
	testing.expect_value(t, decide(l, {}), Denial.No_Driver)
	for i in 0 ..< 10 { // the first ten facts gate delivery; settled does not
		f := all_facts
		(^[11]bool)(&f)[i] = false
		testing.expect(t, decide(l, f) != .None)
	}
}

@(test)
terminal_suppresses_forever :: proc(t: ^testing.T) {
	for ev in ([3]Event{.Stop, .Fail, .Quiesce}) {
		l, _, _ := step(ready(), ev, all_facts)
		l, _, _ = step(l, .Driver_Return, all_facts)
		l, _, _ = step(l, .Turn_End, all_facts)
		l, _, _ = step(l, .Turn_Begin, all_facts)
		_, fx, d := step(l, .Deliver, all_facts)
		testing.expect_value(t, fx, Effect.Refused)
		testing.expect_value(t, d, Denial.Terminal)
	}
}

@(test)
one_delivery_per_turn_and_no_reentry :: proc(t: ^testing.T) {
	l, fx, _ := step(ready(), .Deliver, all_facts)
	testing.expect_value(t, fx, Effect.Run_Driver)
	_, fx2, d2 := step(l, .Deliver, all_facts)
	testing.expect_value(t, fx2, Effect.Refused)
	testing.expect_value(t, d2, Denial.Reentry)
	_, _, d3 := step(l, .Turn_Begin, all_facts)
	testing.expect_value(t, d3, Denial.Reentry)
	l, _, _ = step(l, .Driver_Return, all_facts)
	_, _, d4 := step(l, .Deliver, all_facts)
	testing.expect_value(t, d4, Denial.Duplicate)
	l, _, _ = step(l, .Turn_End, all_facts)
	l, _, _ = step(l, .Turn_Begin, all_facts)
	_, fx5, _ := step(l, .Deliver, all_facts)
	testing.expect_value(t, fx5, Effect.Run_Driver)
}

@(test)
grant_follows_the_callback :: proc(t: ^testing.T) {
	l, _, _ := step(ready(), .Deliver, all_facts)
	testing.expect(t, grant_open(l))
	s, _, _ := step(l, .Stop, all_facts)
	testing.expect(t, !grant_open(s))
	r, _, _ := step(l, .Driver_Return, all_facts)
	testing.expect(t, !grant_open(r))
}

@(test)
busy_retry_makes_progress_once :: proc(t: ^testing.T) {
	l, _, _ := step({}, .Busy_Draw, {})
	l, _, _ = step(l, .Busy_Draw, {})
	testing.expect(t, l.retry)
	n, fx, _ := step(l, .Settle, Facts{settled = true, gpu_ok = true})
	testing.expect_value(t, fx, Effect.Request_Display)
	testing.expect_value(t, n.wakes, 1)
	testing.expect(t, !n.retry)
	_, fx2, _ := step(n, .Settle, Facts{settled = true, gpu_ok = true})
	testing.expect_value(t, fx2, Effect.None)
	_, fx3, _ := step(l, .Settle, Facts{gpu_ok = true})
	testing.expect_value(t, fx3, Effect.None)
	f, fx4, _ := step(l, .Settle, Facts{settled = true})
	testing.expect_value(t, fx4, Effect.Refused)
	testing.expect(t, f.failed && !f.retry)
	s, _, _ := step(l, .Stop, {})
	testing.expect(t, !s.retry)
	b, _, _ := step(s, .Busy_Draw, {})
	testing.expect(t, !b.retry)
}
