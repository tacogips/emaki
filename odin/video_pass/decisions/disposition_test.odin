#+test
package video_pass_decisions

import "core:testing"

@(test)
disposition_quarantine_until_terminal :: proc(t: ^testing.T) {
	s := Disposition_State{}
	testing.expect(t, disposition_step(&s, .Authorize))
	testing.expect(t, disposition_step(&s, .Submit_Transfer_Failed))
	testing.expect_value(t, s.hold, Painter_Hold.Quarantine)
	testing.expect(t, s.sticky_failure && !s.token && !s.painter_retired)
	before := s
	testing.expect(t, !disposition_step(&s, .Discard_Proof))
	testing.expect_value(t, s, before)
	testing.expect(t, !disposition_step(&s, .Submit_Transferred))
	testing.expect_value(t, s, before)
	testing.expect(t, disposition_step(&s, .Terminal_Retirement_Failed))
	testing.expect(t, s.retirement_failed && s.hold == .Quarantine)
	testing.expect(t, !disposition_step(&s, .Terminal_Retired))
	testing.expect(t, !s.painter_retired && s.hold == .Quarantine)
	success := before
	testing.expect(t, disposition_step(&success, .Terminal_Retired))
	testing.expect(t, success.painter_retired && success.sticky_failure && success.hold == .None)
}

@(test)
disposition_discard_and_token_paths :: proc(t: ^testing.T) {
	discard := Disposition_State{}
	testing.expect(t, disposition_step(&discard, .Authorize))
	testing.expect(t, disposition_step(&discard, .Discard_Proof))
	testing.expect(t, discard.phase == .Discarded && !discard.painter_retired && discard.hold == .Uncertain)
	testing.expect(t, disposition_step(&discard, .Discard_Retired))
	testing.expect(t, discard.painter_retired && discard.hold == .None)
	submitted := Disposition_State{}
	testing.expect(t, disposition_step(&submitted, .Authorize))
	testing.expect(t, disposition_step(&submitted, .Submit_Transferred))
	testing.expect(t, submitted.token && !submitted.painter_retired)
	testing.expect(t, disposition_step(&submitted, .Terminal_Retired))
	testing.expect(t, !submitted.token && submitted.painter_retired)
	testing.expect(t, !disposition_step(&submitted, .Terminal_Retired))
}
