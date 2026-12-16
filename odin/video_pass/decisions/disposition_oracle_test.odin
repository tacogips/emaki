#+test
package video_pass_decisions

import "core:testing"

// Expected states are specified independently for each legal protocol prefix.
@(test)
disposition_protocol_oracle :: proc(t: ^testing.T) {
	Case :: struct {
		actions: []Disposition_Action,
		want: Disposition_State,
	}
	cases := []Case{
		{ {}, {} },
		{ {.Discard_Proof}, {phase = .Discarded} },
		{ {.Discard_Proof, .Discard_Retired}, {phase = .Discarded, painter_retired = true} },
		{ {.Authorize}, {phase = .Uncertain, hold = .Uncertain} },
		{ {.Authorize, .Discard_Proof}, {phase = .Discarded, hold = .Uncertain} },
		{ {.Authorize, .Discard_Proof, .Discard_Retired}, {phase = .Discarded, painter_retired = true} },
		{ {.Authorize, .Submit_Transferred}, {phase = .Submitted_With_Token, token = true} },
		{ {.Authorize, .Submit_Transferred, .Terminal_Retired}, {phase = .Terminal, painter_retired = true} },
		{ {.Authorize, .Submit_Transfer_Failed}, {phase = .Submitted_No_Token, hold = .Quarantine, sticky_failure = true} },
		{ {.Authorize, .Submit_Transfer_Failed, .Terminal_Retired}, {phase = .Terminal, sticky_failure = true, painter_retired = true} },
		{ {.Authorize, .Submit_Transfer_Failed, .Terminal_Retirement_Failed}, {phase = .Submitted_No_Token, hold = .Quarantine, sticky_failure = true, retirement_failed = true} },
	}
	allowed := []u8{3, 64, 0, 14, 64, 0, 16, 0, 48, 0, 0}
	for c, i in cases {
		s := Disposition_State{}
		for action in c.actions {
			testing.expect(t, disposition_step(&s, action))
		}
		testing.expect_value(t, s, c.want)
		invalid := s
		testing.expect(t, !disposition_step(&invalid, Disposition_Action(255)))
		testing.expect_value(t, invalid, s)
		for n in 0..<7 {
			candidate := s
			accepted := disposition_step(&candidate, Disposition_Action(n))
			expected := (allowed[i] & (u8(1) << uint(n))) != 0
			testing.expect_value(t, accepted, expected)
			if !expected {
				testing.expect_value(t, candidate, s)
			}
		}
	}
	testing.expect(t, !disposition_step(nil, .Authorize))
}

// Invalid ownership combinations must never be normalized by a later action.
@(test)
disposition_refuses_inconsistent_states :: proc(t: ^testing.T) {
	cases := []Disposition_State{
		{phase = .Uncertain, hold = .Uncertain, token = true},
		{phase = .Uncertain, hold = .Uncertain, sticky_failure = true},
		{phase = .Submitted_With_Token, token = true, painter_retired = true},
		{phase = .Submitted_No_Token, hold = .Quarantine},
		{phase = .Submitted_No_Token, hold = .Quarantine, sticky_failure = true, painter_retired = true},
		{phase = .Discarded, hold = .Quarantine},
		{phase = Disposition(255)},
	}
	for original in cases {
		for n in 0..<7 {
			s := original
			testing.expect(t, !disposition_step(&s, Disposition_Action(n)))
			testing.expect_value(t, s, original)
		}
	}
}

// Enumerate every representable combination and accept only protocol-reachable
// ownership states. Refusal must preserve every field for every action.
@(test)
disposition_unreachable_states_are_inert :: proc(t: ^testing.T) {
	reachable := []Disposition_State{
		{},
		{phase = .Uncertain, hold = .Uncertain},
		{phase = .Submitted_With_Token, token = true},
		{phase = .Submitted_No_Token, hold = .Quarantine, sticky_failure = true},
		{phase = .Submitted_No_Token, hold = .Quarantine, sticky_failure = true, retirement_failed = true},
		{phase = .Terminal, painter_retired = true},
		{phase = .Terminal, sticky_failure = true, painter_retired = true},
		{phase = .Discarded},
		{phase = .Discarded, hold = .Uncertain},
		{phase = .Discarded, painter_retired = true},
	}
	for phase in 0..<6 {
		for hold in 0..<3 {
			for bits in 0..<16 {
				original := Disposition_State{
					phase = Disposition(phase), hold = Painter_Hold(hold),
					token = bits & 1 != 0, sticky_failure = bits & 2 != 0,
					painter_retired = bits & 4 != 0, retirement_failed = bits & 8 != 0,
				}
				known := false
				for valid in reachable {
					if original == valid {known = true; break}
				}
				if known {continue}
				for action in 0..<7 {
					s := original
					testing.expect(t, !disposition_step(&s, Disposition_Action(action)))
					testing.expect_value(t, s, original)
				}
			}
		}
	}
}
