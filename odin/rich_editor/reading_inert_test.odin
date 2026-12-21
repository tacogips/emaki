#+build darwin
#+test
package rich_editor

// Unattended eligibility: a pure decision over observed inputs (mirrors
// `decide'` in tests/reading_session/Session.lean), independent of actual focus.

import "core:testing"

inert_good :: proc() -> Inert_Observation {
	return Inert_Observation{observed = true, process_inert = true, service_active = true, depth_zero = true}
}

@(test)
session_inert_decision :: proc(t: ^testing.T) {
	testing.expect_value(t, session_inert_decide(inert_good()), Inert_Verdict.Eligible)
	// Missing observations never establish eligibility.
	for gate in 0 ..< 3 {
		o := inert_good()
		switch gate {
		case 0: o.observed = false
		case 1: o.service_active = false
		case 2: o.depth_zero = false
		}
		testing.expect_value(t, session_inert_decide(o), Inert_Verdict.Unobserved)
	}
	// Each safety input alone is a violation.
	for gate in 0 ..< 7 {
		o := inert_good()
		switch gate {
		case 0: o.visible = true
		case 1: o.key = true
		case 2: o.main = true
		case 3: o.effective_focus = true
		case 4: o.host_active = true
		case 5: o.panel_focused = true
		case 6: o.process_inert = false
		}
		testing.expect_value(t, session_inert_decide(o), Inert_Verdict.Violated)
	}
	// A violation wins over a missing observation.
	o := inert_good()
	o.service_active = false
	o.key = true
	testing.expect_value(t, session_inert_decide(o), Inert_Verdict.Violated)
	// Eligibility gates credit; actual focus alone does not.
	s := Session_State{n = 1}
	x := vec_sample(s, 1)
	x.eligible = false
	x.active = true
	testing.expect(t, !session_eligible(s, x))
	x.eligible = true
	x.active = false
	testing.expect(t, session_eligible(s, x))
}

@(test)
session_unattended_focus_violation_latches :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "第一章", 1, false) {return}
	defer fixture_destroy(t, &f)
	sess: Reading_Session
	_ = session_init_state(&sess.state, 1)
	h := Host{panel = &f.p, session = &sess, unattended = true, busy = true}
	host_focus(nil, &h, true) // even a transient acquisition is a violation
	testing.expect(t, !h.active && h.failed && sess.state.failed)
	testing.expect(t, sess.inert_violated && sess.ever_focus)
	testing.expect_value(t, sess.cause, Session_Cause.Interrupted)
	host_focus(nil, &h, false) // a later loss cannot clear the latch
	testing.expect(t, sess.inert_violated && sess.state.failed)
	// Timers are never created for an unattended host.
	timer_ensure(&h)
	testing.expect(t, h.timer == nil)
}
