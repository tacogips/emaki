// Package drawing_view_lifecycle is the pure slot lifecycle of odin/drawing_view.
//
// One Slot is the state of one caller-owned Frame: Empty, Ready or Held. `step` is the
// only transition function. The native adapter in `drawing_view` computes each outcome
// (staging result, preflight result) with real Metal and Gekko work and then asks `step`
// for the state change; the Quint replay drives `step` from decoded model inputs. There is
// no IO, allocation, pointer or Metal type here, so the model, the replay and production
// share exactly one reducer. See ../design.md "Ownership, failure and replay" and
// ../frame.qnt.
package drawing_view_lifecycle

// Same members and order as drawing_view.Error (checked by a static assertion there).
Error :: enum u8 {
	None,
	Bad_Input,
	Not_Ready,
	Busy,
	Stale,
	Limit,
	Allocation,
	Paths,
	Text,
	Metal,
}

Phase :: enum u8 {
	Empty,
	Ready,
	Held,
}

Op :: enum u8 {
	Prepare,
	Encode,
	Done,
	Destroy,
}

// `payload` is a symbolic identity: the ordinal of the acquisition that produced the
// current payload, zero when there is none. `acquired - released` is the number of live
// payloads and must equal one exactly when `payload != 0`.
Slot :: struct {
	phase:    Phase,
	payload:  u64,
	serial:   u64, // last issued ticket; never decreases, survives destroy
	ticket:   u64, // live ticket while Held, else zero
	acquired: u64,
	released: u64,
}

// Every input of one transition.
//   Prepare: `outcome` is the staging result (None = a candidate is ready to adopt).
//   Encode:  `outcome` is the preflight result, `empty` says the payload has no work and
//            `late` is the error found after the first encoder setter.
//   Done:    `ticket` is the submission's ticket.
Input :: struct {
	op:      Op,
	outcome: Error,
	late:    Error,
	empty:   bool,
	ticket:  u64,
}

// `release_old` tells the adapter to release the previous payload now (Prepare, Destroy).
// `adopt` tells it to install the staged candidate (Prepare). `ticket` is the live
// submission ticket, nonzero only when the slot entered Held; a nonzero ticket may
// accompany a late error and the caller must still retire it with Done.
Result :: struct {
	err:         Error,
	ticket:      u64,
	release_old: bool,
	adopt:       bool,
}

// Applies `in_` to `s`. `ceiling` is the largest ticket that may be issued (max(u64) in
// production, small in the model). Rejections never change `s`.
step :: proc "contextless" (s: ^Slot, in_: Input, ceiling: u64) -> (r: Result) {
	switch in_.op {
	case .Prepare:
		if s.phase == .Held {
			return Result{err = .Busy}
		}
		if in_.outcome != .None {
			return Result{err = in_.outcome}
		}
		had := s.payload != 0
		if had {
			s.released += 1
		}
		s.acquired += 1
		s.payload = s.acquired
		s.phase = .Ready
		return Result{release_old = had, adopt = true}
	case .Encode:
		switch s.phase {
		case .Empty:
			return Result{err = .Not_Ready}
		case .Held:
			return Result{err = .Busy}
		case .Ready:
		}
		if in_.outcome != .None {
			return Result{err = in_.outcome}
		}
		if in_.empty {
			return {}
		}
		if s.serial >= ceiling {
			return Result{err = .Limit}
		}
		s.serial += 1
		s.ticket = s.serial
		s.phase = .Held
		return Result{err = in_.late, ticket = s.ticket}
	case .Done:
		if s.phase != .Held || in_.ticket == 0 || in_.ticket != s.ticket {
			return Result{err = .Stale}
		}
		s.ticket = 0
		s.phase = .Ready
		return {}
	case .Destroy:
		if s.phase == .Held {
			return Result{err = .Busy}
		}
		had := s.payload != 0
		if had {
			s.released += 1
		}
		s.payload = 0
		s.phase = .Empty
		return Result{release_old = had}
	}
	return Result{err = .Bad_Input}
}

// The model's `safe` invariant restated for production tests: balanced ownership and a
// ticket only while Held.
slot_consistent :: proc "contextless" (s: Slot) -> bool {
	live := s.acquired - s.released
	if s.released > s.acquired || live > 1 {return false}
	if (s.payload != 0) != (live == 1) {return false}
	if (s.phase == .Empty) != (s.payload == 0) {return false}
	if (s.phase == .Held) != (s.ticket != 0) {return false}
	if s.ticket > s.serial {return false}
	return true
}
