package video_host_decisions

// Pure executable decisions for the ordered video host. This package is the
// production transition function behind odin/video_host: it mirrors the Lean
// `step`/`releases`/`publish` contract in proofs/VideoHost.lean and the
// Quint `applyEvent`/`act` protocol in host.qnt exactly, with no device,
// platform or allocation dependencies. Components of Key are lossless tuple
// encodings compared by value, never hashes.

Key :: struct {
	lifetime, surface, frame, batch: u64,
	layout, damage, placements:      u64,
}

// Quint phases 0..7 in declaration order.
Phase :: enum int {
	Idle       = 0,
	Recording  = 1,
	Uncertain  = 2,
	Submitted  = 3,
	Discarded  = 4,
	Succeeded  = 5,
	Failed     = 6,
	Gone       = 7,
}

// Lean facts. advance maps Idle/Gone to themselves (no fact applies).
Fact :: enum int {
	Authorize = 0,
	Abandon   = 1,
	Submit    = 2,
	Success   = 3,
	Error     = 4,
	Drained   = 5,
}

advance :: proc(p: Phase, f: Fact) -> Phase {
	switch p {
	case .Recording:
		#partial switch f {
		case .Authorize: return .Uncertain
		case .Abandon: return .Discarded
		case: return p
		}
	case .Uncertain:
		#partial switch f {
		case .Abandon: return .Discarded
		case .Submit: return .Submitted
		case .Success: return .Succeeded
		case .Error: return .Failed
		case: return p
		}
	case .Submitted:
		#partial switch f {
		case .Success: return .Succeeded
		case .Error: return .Failed
		case: return p
		}
	case .Discarded, .Succeeded, .Failed:
		if f == .Drained {return .Gone}
		return p
	case .Idle, .Gone:
		return p
	}
	return p
}

// step filters stale supplied identities: only the exact owner key advances.
step :: proc(owner, supplied: Key, p: Phase, f: Fact) -> Phase {
	if owner != supplied {return p}
	return advance(p, f)
}

releases :: proc(owner, supplied: Key, p: Phase, f: Fact) -> bool {
	return p != .Gone && step(owner, supplied, p, f) == .Gone
}

publish :: proc(owner, supplied, live: Key, p: Phase, f: Fact, token, pass_ok, open_now: bool) -> bool {
	return releases(owner, supplied, p, f) && p == .Succeeded && owner == live && token && pass_ok && open_now
}

admit_drain :: proc(pinned, retired: bool) -> bool {
	return !pinned && retired
}

Key_Event :: struct {
	key:  Key,
	fact: Fact,
}

Observation :: struct {
	key:      Key,
	fact:     Fact,
	live:     Key,
	token:    bool,
	pass_ok:  bool,
	open_now: bool,
}

count_releases :: proc(owner: Key, p: Phase, events: []Key_Event) -> int {
	n := 0
	phase := p
	for e in events {
		if releases(owner, e.key, phase, e.fact) {n += 1}
		phase = step(owner, e.key, phase, e.fact)
	}
	return n
}

count_publications :: proc(owner: Key, p: Phase, events: []Observation) -> int {
	n := 0
	phase := p
	for e in events {
		if publish(owner, e.key, e.live, phase, e.fact, e.token, e.pass_ok, e.open_now) {n += 1}
		phase = step(owner, e.key, phase, e.fact)
	}
	return n
}

// ---------------------------------------------------------------------------
// Quint protocol (host.qnt applyEvent/act). State fields compare by value;
// accepted is "state changed", published is the drained-step pulse.

State :: struct {
	phase:                                            int,
	serial, seq, submitted:                           int,
	layout, damage, surface:                          int,
	saved_layout, saved_damage, saved_surface:        int,
	closing, veto, pinned, token:                     bool,
	releases, creates, outcome:                       int,
}

initial_state :: proc() -> State {
	return {layout = 1, damage = 1, surface = 1}
}

Op :: enum int {
	Begin      = 0,
	Close      = 1,
	Edit       = 2,
	Seek       = 3,
	Resize     = 4,
	Authorize  = 5,
	Discard    = 6,
	Submit     = 7,
	Success    = 8,
	Failure    = 9,
	Fault      = 10,
	Quarantine = 11,
	Pending    = 12,
	Drained    = 13,
}

op_from_string :: proc(name: string) -> (Op, bool) {
	switch name {
	case "begin": return .Begin, true
	case "close": return .Close, true
	case "edit": return .Edit, true
	case "seek": return .Seek, true
	case "resize": return .Resize, true
	case "authorize": return .Authorize, true
	case "discard": return .Discard, true
	case "submit": return .Submit, true
	case "success": return .Success, true
	case "failure": return .Failure, true
	case "fault": return .Fault, true
	case "quarantine": return .Quarantine, true
	case "pending": return .Pending, true
	case "drained": return .Drained, true
	}
	return .Begin, false
}

active :: proc(s: State) -> bool {
	return s.phase > 0 && s.phase < 7
}

fresh :: proc(s: State) -> bool {
	return !s.closing && s.layout == s.saved_layout && s.damage == s.saved_damage && s.surface == s.saved_surface
}

// apply_event mirrors Quint applyEvent then act: accepted = (next != before),
// published = releases increased at this step with outcome 5, token held,
// no veto and fresh live counters.
apply_event :: proc(s: ^State, op: Op, serial: int, mismatch: int, good: bool) -> (accepted, published: bool) {
	before := s^
	n := apply_pure(s^, op, serial, mismatch, good)
	s^ = n
	accepted = n != before
	published = n.releases > before.releases && n.outcome == 5 && n.token && !n.veto && fresh(n)
	return
}

@(private)
apply_pure :: proc(s: State, op: Op, serial: int, mismatch: int, good: bool) -> State {
	// Global events ignore the callback key entirely.
	#partial switch op {
	case .Begin:
		if !active(s) && !s.closing {
			n := s
			n.serial += 1
			n.seq = n.submitted + 1
			n.phase = 1
			n.creates += 1
			n.saved_layout, n.saved_damage, n.saved_surface = n.layout, n.damage, n.surface
			n.veto = !good
			n.token = false
			n.outcome = 0
			return n
		}
		return s
	case .Close:
		n := s
		n.closing = true
		return n
	case .Edit:
		if !s.closing {
			n := s
			n.layout += 1
			n.damage += 1
			return n
		}
		return s
	case .Seek:
		if !s.closing {
			n := s
			n.damage += 1
			return n
		}
		return s
	case .Resize:
		if !s.closing {
			n := s
			n.surface += 1
			return n
		}
		return s
	case:
	}
	if !active(s) || serial != s.serial || mismatch != 0 {
		return s
	}
	#partial switch op {
	case .Authorize:
		if s.phase == 1 && !s.veto {
			n := s
			if good && fresh(s) {
				n.phase = 2
			} else {
				n.veto = true
			}
			return n
		}
	case .Discard:
		if s.phase == 1 || s.phase == 2 {
			n := s
			n.phase, n.outcome = 4, 4
			return n
		}
	case .Submit:
		if s.phase == 2 {
			n := s
			n.phase, n.submitted = 3, n.seq
			n.token = good
			n.veto = n.veto || !good
			return n
		}
	case .Success, .Failure:
		if s.phase == 2 || s.phase == 3 {
			transferred := good if s.phase == 2 else s.token
			terminal := 5 if op == .Success else 6
			n := s
			n.phase, n.submitted, n.token, n.outcome = terminal, n.seq, transferred, terminal
			n.veto = n.veto || !transferred
			return n
		}
	case .Fault:
		if s.phase >= 2 {
			n := s
			n.veto = true
			return n
		}
	case .Quarantine:
		if s.phase >= 4 {
			n := s
			n.pinned, n.veto = true, true
			return n
		}
	case .Drained:
		if s.phase >= 4 && !s.pinned {
			n := s
			n.phase = 7
			n.releases += 1
			n.veto = n.veto || !good
			return n
		}
	case:
	}
	return s
}
