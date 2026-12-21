#+test
package silent_policy

import "core:testing"

@(test)
gpu_error_is_terminal_and_clears_retry :: proc(t: ^testing.T) {
	l, _, _ := step({}, .Busy_Draw, {})
	testing.expect(t, l.retry)
	l, _, _ = step(l, .Gpu_Error, {})
	testing.expect(t, l.failed && !l.retry && l.phase == .Stopping)
	testing.expect(t, terminal(l))
	// No wake and no delivery can follow, even with every fact true.
	n, fx, _ := step(l, .Settle, Facts{settled = true, gpu_ok = true})
	testing.expect_value(t, fx, Effect.None)
	testing.expect_value(t, n.wakes, 0)
	l, _, _ = step(l, .Turn_End, all_facts)
	_, fx2, d := step(l, .Turn_Begin, all_facts)
	testing.expect_value(t, fx2, Effect.Refused)
	testing.expect_value(t, d, Denial.Terminal)
}

@(test)
delivery_requires_an_open_turn_and_right_window :: proc(t: ^testing.T) {
	// Deliver without Turn_Begin is refused as not-in-service.
	_, fx, d := step({}, .Deliver, all_facts)
	testing.expect_value(t, fx, Effect.Refused)
	testing.expect_value(t, d, Denial.Not_Service)
	// A turn for another window never opens.
	f := all_facts
	f.right = false
	l, fx2, d2 := step({}, .Turn_Begin, f)
	testing.expect_value(t, fx2, Effect.Refused)
	testing.expect_value(t, d2, Denial.Wrong_Window)
	testing.expect(t, !l.in_turn)
	// Turn_End closes the grant even if the driver never returned.
	l, _, _ = step(ready(), .Deliver, all_facts)
	l, _, _ = step(l, .Turn_End, all_facts)
	testing.expect(t, !grant_open(l) && !l.in_turn)
}

@(test)
terminal_outranks_every_other_denial :: proc(t: ^testing.T) {
	l, _, _ := step(ready(), .Quiesce, all_facts)
	testing.expect_value(t, decide(l, {}), Denial.Terminal)
	l.in_driver = true
	l.served = true
	testing.expect_value(t, decide(l, {}), Denial.Terminal)
	testing.expect(t, !grant_open(l))
}

@(test)
admission_reports_the_documented_rejection :: proc(t: ^testing.T) {
	testing.expect_value(t, admit({driver = true, unattended = true, activate = true}), Admission.Reject_Mixed)
	testing.expect_value(t, admit({unattended = true, activate = true}), Admission.Reject_Mixed)
	testing.expect_value(t, admit({driver = true, activate = true}), Admission.Reject_Activation)
	testing.expect_value(t, admit({driver = true}), Admission.Reject_Unattended)
	testing.expect_value(t, admit({driver = true, unattended = true, excluded = true, reading = true}), Admission.Reject_Config)
	testing.expect_value(t, admit({driver = true, unattended = true, reading = true}), Admission.Reject_Reading)
	// Without a driver a reading or excluded run is untouched.
	testing.expect_value(t, admit({unattended = true, reading = true, excluded = true}), Admission.Plain)
	for a in Admission {
		testing.expect_value(t, admitted(a), a == .Plain || a == .Driven)
	}
}
