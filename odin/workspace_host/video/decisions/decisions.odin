// Value decisions of the workspace video mount. No platform, GPU or media
// imports, so replay runs the same procedures the Darwin mount calls.
package workspace_video_decisions

// Zero is the permanent exhausted value. It never wraps.
advance :: proc "contextless" (epoch: u64) -> u64 {
	if epoch == 0 || epoch == max(u64) {return 0}
	return epoch + 1
}

publishable :: proc "contextless" (ticket, epoch: u64, closed, eligible: bool) -> bool {
	return epoch != 0 && ticket == epoch && !closed && eligible
}

// The single region record. Appended sits in an unterminated window command.
Region :: enum u8 {
	Vacant,
	Appended,
	Completed,
	Failed,
}

State :: struct {
	epoch:      u64, // authority, advanced on every invalidation
	generation: u64, // last observed panel generation
	attempted:  u64, // generation that already had its one capture
	failed:     u64, // generation whose region encode must not be retried
	capture:    u64, // epoch ticket of the pending capture, zero when none
	region:     Region,
	owed:       bool, // a redraw is owed
	woke:       bool, // the owed redraw was already requested
	deferred:   bool, // the previous gate started a capture
	closing:    bool,
}

Op :: enum u8 {
	Observe, // generation
	Gate, // eligible, visible, current
	Capture_Done, // ok
	Append, // current, clear
	Encoded, // receipt, eligible
	Retire, // success, submitted
	Poll, // ok (not busy), eligible (publishable)
	Wake,
	Close,
}

Input :: struct {
	op:         Op,
	generation: u64,
	eligible:   bool,
	visible:    bool,
	current:    bool,
	clear:      bool,
	receipt:    bool,
	submitted:  bool,
	success:    bool,
	ok:         bool,
}

Effect :: enum u8 {
	None,
	Draw,
	Defer,
	Capture, // start one capture, then defer
	Accept, // the capture may publish
	Reject,
	Matte,
	Encode,
	Keep, // commit the appended region with its frame
	Abandon, // never submit this window command
	Report_Discard,
	Report_Success,
	Report_Failure,
	Released,
	Wake,
}

init :: proc "contextless" () -> State {
	return {epoch = 1}
}

idle :: proc "contextless" (s: State) -> bool {
	return s.capture == 0 && s.region == .Vacant
}

// Service is needed while work is outstanding or an owed redraw is not requested.
demand :: proc "contextless" (s: State) -> bool {
	return !idle(s) || (s.owed && !s.woke && !s.closing)
}

// Playback advances only after the previous presentation had its chance.
pump_allowed :: proc "contextless" (s: State) -> bool {
	return !s.closing && idle(s) && !s.owed
}

step :: proc "contextless" (s: ^State, in_: Input) -> Effect {
	switch in_.op {
	case .Observe:
		if in_.generation != s.generation {
			s.generation = in_.generation
			s.epoch = advance(s.epoch)
		}
	case .Gate:
		s.woke = false
		if s.closing {
			s.deferred = false
			return .Draw
		}
		if !idle(s^) {
			s.owed = true
			return .Defer
		}
		consecutive := s.deferred
		s.deferred = false
		s.owed = false
		if !consecutive && in_.eligible && in_.visible && !in_.current &&
		   s.attempted != s.generation && s.epoch != 0 {
			s.capture = s.epoch
			s.attempted = s.generation
			s.deferred = true
			s.owed = true
			return .Capture
		}
		return .Draw
	case .Capture_Done:
		if s.capture == 0 {return .None}
		accept := publishable(s.capture, s.epoch, s.closing, in_.ok)
		s.capture = 0
		// The deferred frame must still be drawn, with the matte on failure.
		if !s.closing {s.owed = true}
		return .Accept if accept else .Reject
	case .Append:
		if s.closing || !idle(s^) || s.epoch == 0 {return .Matte}
		if !in_.current {
			if s.attempted != s.generation {s.owed = true}
			return .Matte
		}
		if !in_.clear || s.failed == s.generation {return .Matte}
		return .Encode
	case .Encoded:
		if s.closing || !idle(s^) {return .Matte}
		if !in_.receipt {
			s.failed = s.generation
			return .Matte
		}
		s.region = .Appended
		if !publishable(s.epoch, s.epoch, s.closing, in_.eligible) {
			s.failed = s.generation
			return .Abandon
		}
		return .Keep
	case .Retire:
		if s.region != .Appended {return .None}
		if !in_.submitted {
			s.region = .Vacant
			if !s.closing {s.owed = true}
			return .Report_Discard
		}
		s.region = .Completed if in_.success else .Failed
		return .Report_Success if in_.success else .Report_Failure
	case .Poll:
		if s.region != .Completed && s.region != .Failed {return .None}
		if !in_.ok {return .None}
		s.region = .Vacant
		if !in_.eligible && !s.closing {s.owed = true}
		return .Released
	case .Wake:
		if s.owed && !s.woke && idle(s^) && !s.closing {
			s.woke = true
			return .Wake
		}
	case .Close:
		if !s.closing {
			s.closing = true
			s.epoch = advance(s.epoch)
			s.owed = false
			s.woke = false
			s.deferred = false
		}
	}
	return .None
}
