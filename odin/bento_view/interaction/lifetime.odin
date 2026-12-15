package bento_interaction

// Ownership and retirement of the one in-flight painter frame.
//
// Pure data and procedures: no Metal, no allocation. The painter calls these procedures for
// every decision about occupancy, generation and retirement, and the tests, the Quint
// replay and the Lean accounting proof (../proofs/View.lean, ../view.qnt) describe this
// code and not a copy of it. Every procedure either performs one atomic transition or
// refuses and changes nothing.
//
// Vocabulary (identical in View.lean and view.qnt):
//   acquired   number of reserved generations; the outstanding generation is `gen`
//   retired    number of retirements; at most one per acquisition
//   occupancy  acquired - retired, always 0 or 1
//   seq        the Gekko window submission sequence the encoded attempt would have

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
	Stage_Failed,
	Discarded,
	Encode_Aborted,
	Abandoned,
	Completed,
	Closed_Unsubmitted,
	Closed_Drained,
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
	owner:            uintptr,
	phase:            Phase,
	closed:           bool,
	gen:              u64,
	seq:              u32,
	acquired:         u64,
	retired:          u64,
	reason:           Retire_Reason,
	dirty:            bool, // work was dropped (stage failure or abandonment): redraw
	stale:            u64,
	faults:           u64,
	lifetime_failure: bool,
}

life_init :: proc(l: ^Life, owner: uintptr) {
	l^ = Life {
		owner = owner,
	}
}

life_occupancy :: proc(l: ^Life) -> u64 {
	return l.acquired - l.retired
}

// life_safe is the executable form of the invariants proved in View.lean.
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

// life_reserve takes the one generation. Occupancy must be 0.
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

life_encode_aborted :: proc(l: ^Life, t: Token) -> Life_Result {
	if r := life_verify(l, t, .Prepared); r != .Ok {
		return r
	}
	life_retire(l, .Encode_Aborted, true)
	return .Ok
}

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

// life_reconcile reconciles an encoded or submitted frame after the draw hook has unwound.
// `submitted` is the window's committed count, `settled` its gpu_snapshot.settled and
// `failed` whether any GPU error was recorded. Retirement is never inferred from a delta
// in finished: only submitted = seq - 1 (never committed) or settled (terminal evidence).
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

// life_complete accepts terminal GPU evidence of the matching generation (an offscreen
// owner's waitUntilCompleted on its exact command buffer).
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

life_timeout :: proc(l: ^Life) -> Life_Result {
	if l.phase != .Encoded && l.phase != .Submitted {
		return .Wrong_Phase
	}
	l.phase = .Faulted
	l.faults += 1
	l.lifetime_failure = true
	return .Ok
}

// life_close stops admissions. `drained` is true only after the window's drain barrier.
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

life_reusable :: proc(l: ^Life) -> bool {
	return l.phase == .Idle
}
