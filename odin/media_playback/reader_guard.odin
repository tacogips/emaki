package media_playback

// Pure cooperative-reader guard decisions. These procedures are the production
// form of ReaderGuard.decide and ReaderGuard.callback in
// reader_guard/proofs/ReaderGuard.lean: no allocation, clocks, globals or
// native access. Only the opening thread may operate on a native reader;
// cancellation is cooperative, so a local read can finish after a signal and
// its result is then discarded at the guarded Leave/Emit decision.

Reader_Phase :: enum u8 {
	Ready,
	Reading,
	Closing,
	Dead,
}

Reader_Op :: enum u8 {
	Enter,
	Leave,
	Emit,
	Close,
	Destroy,
}

Reader_Effect :: enum u8 {
	Reject,
	Read,
	Accept,
	Discard,
	Publish,
	Drain,
	Release,
	Cancel_Release,
}

Reader_Handle :: enum u8 {
	Live,
	Signalled,
	Released,
}

reader_decide :: proc(
	p: Reader_Phase,
	op: Reader_Op,
	owner, stopped, drained, running: bool,
) -> (Reader_Phase, Reader_Effect) {
	if !owner {
		return p, .Reject
	}
	switch p {
	case .Ready:
		switch op {
		case .Enter:
			if stopped {
				return p, .Discard
			}
			return .Reading, .Read
		case .Emit:
			if stopped {
				return p, .Discard
			}
			return p, .Publish
		case .Close:
			return .Closing, .Drain
		case .Leave, .Destroy:
			return p, .Reject
		}
	case .Reading:
		if op == .Leave {
			if stopped {
				return .Ready, .Discard
			}
			return .Ready, .Accept
		}
		return p, .Reject
	case .Closing:
		if op == .Destroy && drained {
			if running {
				return .Dead, .Cancel_Release
			}
			return .Dead, .Release
		}
		return p, .Reject
	case .Dead:
		return p, .Reject
	}
	return p, .Reject
}

// reader_callback is the interrupt-cell handle transition. A false result
// authorizes no reference drop; a released handle never drops again.
reader_callback :: proc(h: Reader_Handle, drop_ref: bool) -> (Reader_Handle, bool) {
	if h == .Released {
		return .Released, false
	}
	if drop_ref {
		return .Released, true
	}
	return .Signalled, false
}
