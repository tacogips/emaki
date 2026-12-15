package chart_view

// Ownership and retirement of the one in-flight painter frame.
//
// This is pure data and procedures: no Metal, no allocation. The painter calls these
// procedures for every decision about occupancy, generation and retirement, and the
// tests drive the same procedures, so metal_notes/Lifetime.lean and metal_notes/lifetime.qnt
// describe this code and not a copy of it. Every procedure either performs one atomic
// transition or refuses and changes nothing.
//
// Vocabulary (identical in Lifetime.lean and lifetime.qnt):
//   acquired   number of reserved generations; the outstanding generation is `gen`
//   retired    number of retirements; at most one per acquisition
//   occupancy  acquired - retired, always 0 or 1
//   seq        the Gekko window submission sequence the encoded attempt would have
//
// A frame is reusable only after abandonment (unsubmitted) or terminal GPU evidence.

Phase :: enum u8 {
	Idle, // zero value: occupancy 0
	Reserved, // generation taken, staging in progress
	Prepared, // staged, not yet encoded
	Encoded, // frozen; whether Gekko committed it is not yet known
	Submitted, // reconciled as committed; completion outstanding
	Faulted, // GPU error, timeout or protocol violation: storage retained until close
}

Retire_Reason :: enum u8 {
	None,
	Stage_Failed, // staging failed; nothing was published
	Discarded, // prepared and never encoded
	Encode_Aborted, // encoding failed; the host abandoned the whole command buffer
	Abandoned, // encoded, but Gekko never committed it
	Completed, // terminal successful GPU evidence
	Closed_Unsubmitted, // closed while reserved or prepared
	Closed_Drained, // closed after the window drain barrier (faulted, or still in flight)
}

Life_Result :: enum u8 {
	Ok,
	Stale, // token generation is not the outstanding one
	Wrong_Owner, // token belongs to another painter
	Wrong_Phase, // no transition from the current phase
	Busy, // occupancy is 1: no reservation
	Closed, // admissions stopped
	Overflow, // the generation counter would wrap
	Protocol, // submitted count contradicts the encoded sequence
	Bad_Argument,
}

Token :: struct {
	owner: uintptr,
	gen:   u64,
}

Life :: struct {
	owner:    uintptr, // identity of the painter that owns this record
	phase:    Phase,
	closed:   bool,
	gen:      u64,
	seq:      u32,
	acquired: u64,
	retired:  u64,
	reason:   Retire_Reason, // reason of the most recent retirement
	dirty:    bool, // work was dropped (stage failure or abandonment): redraw
	stale:    u64, // rejected tokens
	faults:   u64,
	lifetime_failure: bool, // a Faulted frame exists or existed
}

life_init :: proc(l: ^Life, owner: uintptr) {
	l^ = Life {
		owner = owner,
	}
}

life_occupancy :: proc(l: ^Life) -> u64 {
	return l.acquired - l.retired
}

// life_safe is the executable form of the invariants proved in Lifetime.lean.
life_safe :: proc(l: ^Life) -> bool {
	if l.gen != l.acquired || l.retired > l.acquired || l.acquired - l.retired > 1 {
		return false
	}
	if (l.phase == .Idle) != (l.acquired == l.retired) {
		return false
	}
	if (l.phase == .Encoded || l.phase == .Submitted) && l.seq < 1 {
		return false
	}
	return true
}

// life_verify checks owner, generation and phase of a token without changing the frame.
// A stale or foreign token is counted.
life_verify :: proc(l: ^Life, t: Token, want: Phase) -> Life_Result {
	if t.owner != l.owner {
		l.stale += 1
		return .Wrong_Owner
	}
	if l.phase == .Idle || t.gen != l.gen {
		l.stale += 1
		return .Stale
	}
	if l.phase != want {
		return .Wrong_Phase
	}
	return .Ok
}

@(private = "file")
life_retire :: proc(l: ^Life, why: Retire_Reason, redo: bool) {
	l.phase = .Idle
	l.retired += 1
	l.reason = why
	if redo {
		l.dirty = true
	}
}

// Reserves the one generation. Occupancy must be 0.
life_reserve :: proc(l: ^Life) -> (t: Token, r: Life_Result) {
	if l.closed {
		return {}, .Closed
	}
	if l.phase != .Idle {
		return {}, .Busy
	}
	if l.gen == max(u64) {
		return {}, .Overflow
	}
	l.gen += 1
	l.acquired += 1
	l.phase = .Reserved
	return Token{owner = l.owner, gen = l.gen}, .Ok
}

// Staging failed after a reservation: nothing was published, the dirty state is kept so
// the caller retries.
life_stage_failed :: proc(l: ^Life, t: Token) -> Life_Result {
	if r := life_verify(l, t, .Reserved); r != .Ok {
		return r
	}
	life_retire(l, .Stage_Failed, true)
	return .Ok
}

life_staged :: proc(l: ^Life, t: Token) -> Life_Result {
	if r := life_verify(l, t, .Reserved); r != .Ok {
		return r
	}
	l.phase = .Prepared
	return .Ok
}

life_discard :: proc(l: ^Life, t: Token) -> Life_Result {
	if r := life_verify(l, t, .Prepared); r != .Ok {
		return r
	}
	life_retire(l, .Discarded, false)
	return .Ok
}

// Encoding failed: the host abandons the entire command buffer, so nothing reaches the GPU.
life_encode_aborted :: proc(l: ^Life, t: Token) -> Life_Result {
	if r := life_verify(l, t, .Prepared); r != .Ok {
		return r
	}
	life_retire(l, .Encode_Aborted, true)
	return .Ok
}

// The encode finished. `seq` is the submission number the host's attempt would have. The
// frame is frozen from here on.
life_encoded :: proc(l: ^Life, t: Token, seq: u32) -> Life_Result {
	if seq < 1 {
		return .Bad_Argument
	}
	if r := life_verify(l, t, .Prepared); r != .Ok {
		return r
	}
	l.phase = .Encoded
	l.seq = seq
	return .Ok
}

// Reconciles an encoded or submitted frame after the draw hook has unwound. `submitted` is
// the window's committed count, `settled` its gpu_snapshot.settled and `failed` whether
// any GPU error was recorded. Never infers retirement from a delta in finished.
life_reconcile :: proc(l: ^Life, submitted: u32, settled: bool, failed: bool) -> Life_Result {
	switch l.phase {
	case .Idle, .Reserved, .Prepared, .Faulted:
		return .Wrong_Phase
	case .Encoded:
		if submitted == l.seq - 1 {
			life_retire(l, .Abandoned, true)
			return .Ok
		}
		if submitted != l.seq {
			l.phase = .Faulted
			l.faults += 1
			l.lifetime_failure = true
			return .Protocol
		}
		l.phase = .Submitted
		fallthrough
	case .Submitted:
		if failed {
			l.phase = .Faulted
			l.faults += 1
			l.lifetime_failure = true
			return .Ok
		}
		if settled {
			life_retire(l, .Completed, false)
		}
		return .Ok
	}
	return .Wrong_Phase
}

// Terminal GPU evidence of the matching generation (offscreen waitUntilCompleted).
life_complete :: proc(l: ^Life, t: Token, ok: bool) -> Life_Result {
	if t.owner != l.owner {
		l.stale += 1
		return .Wrong_Owner
	}
	if l.phase == .Idle || t.gen != l.gen {
		l.stale += 1
		return .Stale
	}
	if l.phase != .Encoded && l.phase != .Submitted {
		return .Wrong_Phase
	}
	if ok {
		life_retire(l, .Completed, false)
	} else {
		l.phase = .Faulted
		l.faults += 1
		l.lifetime_failure = true
	}
	return .Ok
}

// A bounded wait expired. The frame stays occupied and its storage retained.
life_timeout :: proc(l: ^Life) -> Life_Result {
	if l.phase != .Encoded && l.phase != .Submitted {
		return .Wrong_Phase
	}
	l.phase = .Faulted
	l.faults += 1
	l.lifetime_failure = true
	return .Ok
}

// Stops admissions. `drained` is true only after the window's drain barrier proved every
// committed handler finished (Gekko window_cleanup calls close after that point).
// Without the barrier an encoded, submitted or faulted frame stays occupied.
life_close :: proc(l: ^Life, drained: bool) -> Life_Result {
	l.closed = true
	switch l.phase {
	case .Idle:
	case .Reserved, .Prepared:
		life_retire(l, .Closed_Unsubmitted, false)
	case .Encoded, .Submitted, .Faulted:
		if drained {
			life_retire(l, .Closed_Drained, false)
		}
	}
	return .Ok
}

// True when the frame storage may be released or reused.
life_reusable :: proc(l: ^Life) -> bool {
	return l.phase == .Idle
}
