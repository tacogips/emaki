package video_pass_decisions

// The painter hold is distinct from command disposition. In particular a
// failed transfer cannot release an open frame until the command is terminal.
Disposition :: enum {
	Recording,
	Uncertain,
	Submitted_With_Token,
	Submitted_No_Token,
	Terminal,
	Discarded,
}

Painter_Hold :: enum {
	None,
	Uncertain,
	Quarantine,
}

Disposition_State :: struct {
	phase: Disposition,
	hold: Painter_Hold,
	token: bool,
	sticky_failure: bool,
	painter_retired: bool,
	retirement_failed: bool,
}

Disposition_Action :: enum {
	Authorize,
	Discard_Proof,
	Submit_Transferred,
	Submit_Transfer_Failed,
	Terminal_Retired,
	Terminal_Retirement_Failed,
	Discard_Retired,
}

// A refused action leaves the entire state untouched. Terminal_Retired means
// the owner has already proved terminal status and retired the exact frame;
// this pure decision does not itself verify or perform either operation.
@(private)
disposition_valid :: proc(s: Disposition_State) -> bool {
	switch s.phase {
	case .Recording:
		return s.hold == .None && !s.token && !s.sticky_failure && !s.painter_retired && !s.retirement_failed
	case .Uncertain:
		return s.hold == .Uncertain && !s.token && !s.sticky_failure && !s.painter_retired && !s.retirement_failed
	case .Submitted_With_Token:
		return s.hold == .None && s.token && !s.sticky_failure && !s.painter_retired && !s.retirement_failed
	case .Submitted_No_Token:
		return s.hold == .Quarantine && !s.token && s.sticky_failure && !s.painter_retired
	case .Terminal:
		return s.hold == .None && !s.token && s.painter_retired && !s.retirement_failed
	case .Discarded:
		return !s.token && !s.sticky_failure && !s.retirement_failed &&
			((!s.painter_retired && (s.hold == .None || s.hold == .Uncertain)) ||
			(s.painter_retired && s.hold == .None))
	case:
		return false
	}
}

disposition_step :: proc(s: ^Disposition_State, action: Disposition_Action) -> bool {
	if s == nil || !disposition_valid(s^) {return false}
	switch action {
	case .Authorize:
		if s.phase != .Recording || s.hold != .None || s.token || s.painter_retired {return false}
		s.phase = .Uncertain
		s.hold = .Uncertain
	case .Discard_Proof:
		// A command can be definitely abandoned before authorization as well
		// as after the painter has been frozen for a possible submission.
		if !((s.phase == .Recording && s.hold == .None) ||
			(s.phase == .Uncertain && s.hold == .Uncertain)) || s.token || s.painter_retired {return false}
		s.phase = .Discarded
	case .Discard_Retired:
		// Proof that the command cannot execute is distinct from successful
		// retirement of the exact painter frame. Keep the hold until both.
		if s.phase != .Discarded || (s.hold != .None && s.hold != .Uncertain) || s.token || s.painter_retired {return false}
		s.hold = .None
		s.painter_retired = true
	case .Submit_Transferred:
		if s.phase != .Uncertain || s.hold != .Uncertain {return false}
		s.phase = .Submitted_With_Token
		s.hold = .None
		s.token = true
	case .Submit_Transfer_Failed:
		if s.phase != .Uncertain || s.hold != .Uncertain {return false}
		s.phase = .Submitted_No_Token
		s.hold = .Quarantine
		s.sticky_failure = true
	case .Terminal_Retired:
		if s.phase == .Submitted_With_Token && s.token && s.hold == .None {
			s.token = false
		} else if s.phase == .Submitted_No_Token && !s.token && s.hold == .Quarantine && !s.retirement_failed {
			s.hold = .None
		} else {
			return false
		}
		s.phase = .Terminal
		s.painter_retired = true
	case .Terminal_Retirement_Failed:
		if s.phase != .Submitted_No_Token || s.hold != .Quarantine || s.token || s.retirement_failed {return false}
		// Keep the quarantine and pins and refuse a second retirement attempt.
		s.retirement_failed = true
	case:
		return false
	}
	return true
}
