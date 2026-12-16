package editor_video_decisions

// Resource owners enforce these decisions; this value-only transition does not
// acquire, release, or validate the identity of any resource.
Slot_State :: enum { Free, Starting, Live, Failed, Draining }
Slot_Action :: enum { Admit, Setup_Ok, Setup_Failed, Unavailable, Revoke, Retry, Drained }

// A failed slot may retain its poster during cleanup. The caller excludes that
// retained poster from cleanup_debt until revocation starts its cancellation.
slot_transition :: proc(state: Slot_State, action: Slot_Action, cleanup_debt: bool) -> (Slot_State, bool) {
	switch action {
	case .Admit:
		if state == .Free {return .Starting, true}
	case .Setup_Ok:
		if state == .Starting {return .Live, true}
	case .Setup_Failed:
		if state == .Starting {return .Failed, true}
	case .Unavailable:
		if state == .Live {return .Failed, true}
	case .Revoke:
		if state == .Live || state == .Failed {return .Draining, true}
	case .Retry:
		if state == .Failed && !cleanup_debt {return .Draining, true}
	case .Drained:
		if state == .Draining && !cleanup_debt {return .Free, true}
	}
	return state, false
}
