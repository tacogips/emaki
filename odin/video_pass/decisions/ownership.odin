package video_pass_decisions

// Compare owner-supplied opaque identities without touching a released
// command. The caller checks the complete batch key independently.
command_matches :: proc(expected, supplied: uintptr) -> bool {
	return expected != 0 && expected == supplied
}

// The GPU can issue work and then report an error closing the pass.
// Conversely an empty region reports success without acquiring a pin.
draw_bound :: proc(issued, ok: bool) -> bool {
	return issued
}

Release :: enum {Wait, Abort, Complete, Release_Terminal}

release_effect :: proc(s: Disposition_State, terminal: bool) -> Release {
	if !disposition_valid(s) || s.painter_retired || s.retirement_failed {return .Wait}
	if s.phase == .Discarded {return .Abort}
	if !terminal {return .Wait}
	if s.phase == .Submitted_With_Token {return .Complete}
	if s.phase == .Submitted_No_Token {return .Release_Terminal}
	return .Wait
}
