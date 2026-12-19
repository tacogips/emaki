#+build darwin
package rich_editor

// Pure frame-slot accounting for the window adapter. No Metal, no allocation: the production
// adapter (window.odin) and the replay runner drive exactly these procedures, so editor.qnt
// describes this code and not a copy of it.
//
// A draw reserves a slot BEFORE any work, marks it encoded when the render pass was written
// and the completion block attached, and later reconciles it against Gekko's submitted
// counter: Gekko may abandon a frame after draw returned true. Only a confirmed submission
// transfers its painter pins (rp.submit); an abandoned one is aborted. Completion retires a
// submitted slot exactly once. Every procedure either performs one atomic transition or
// refuses and changes nothing.

SLOT_COUNT :: 2

Slot_State :: enum u8 {
	Free,
	Reserved, // claimed by a draw; nothing encoded yet
	Encoded, // encoded and a completion attached; whether Gekko committed it is unknown
	Submitted, // reconciled as committed; its completion is outstanding
}

Frame_Slot :: struct {
	state: Slot_State,
	inc:   u64, // unique incarnation while occupied
	seq:   u32, // Gekko submission sequence
	gen:   u64, // panel damage generation the frame covers
}

Frames :: struct {
	single: bool,
	stale_retry_used: bool,
	slots:    [SLOT_COUNT]Frame_Slot,
	next_inc: u64,
	created:  u64, // encoded obligations
	released: u64, // retired obligations (completed or abandoned)
	deferred: bool, // damage waits for capacity: wake once on return
	closing:  bool,
	failed:   bool,
}

Complete_Result :: enum u8 {
	Ignored, // stale incarnation, duplicate or unoccupied
	Done,
}

Slot_Set :: bit_set[0 ..< SLOT_COUNT]

// Decide one display wake after accounting for outstanding frames. Invalid
// viewports retain panel damage but cannot retain an obsolete capacity wake.
display_wake :: proc(f: ^Frames, valid, dirty, fresh: bool) -> bool {
	if !valid || f.failed || f.closing {f.deferred = false; return false}
	occupied := frames_occupied(f)
	if occupied >= SLOT_COUNT || f.single && occupied > 0 {
		if dirty || fresh {f.deferred = true}
		return false
	}
	if f.deferred {f.deferred = false; return true}
	return (dirty && occupied == 0) || fresh
}

frames_reserve :: proc(f: ^Frames) -> (int, bool) {
	if f.closing || f.failed || f.next_inc == max(u64) {
		return -1, false
	}
	for i in 0 ..< SLOT_COUNT {
		if f.single && i > 0 {break}
		if f.slots[i].state == .Free {
			f.next_inc += 1
			f.slots[i] = Frame_Slot{state = .Reserved, inc = f.next_inc}
			return i, true
		}
	}
	f.deferred = true
	return -1, false
}

// Reserved slot to Encoded. Exactly one release obligation is created.
frames_encoded :: proc(f: ^Frames, idx: int, seq: u32, gen: u64) -> bool {
	if idx < 0 || idx >= SLOT_COUNT || f.slots[idx].state != .Reserved || f.created == max(u64) {
		return false
	}
	f.slots[idx].state = .Encoded
	f.slots[idx].seq = seq
	f.slots[idx].gen = gen
	f.created += 1
	return true
}

// Cancel a reserved slot before encoding: no obligation exists.
frames_cancel :: proc(f: ^Frames, idx: int) {
	if idx >= 0 && idx < SLOT_COUNT && f.slots[idx].state == .Reserved {
		f.slots[idx] = {}
	}
}

// Called after a stale pre-encode reservation has been cancelled.
// An abandoned command, an input event or a display tick proves no progress.
frames_retry_stale :: proc(f: ^Frames) -> bool {
	if !f.single || f.failed || f.closing || !frames_drained(f) {return false}
	if f.stale_retry_used {
		f.deferred = false
		f.failed = true
		return false
	}
	f.stale_retry_used,f.deferred = true,true
	return true
}

// reconcile classifies Encoded slots after the draw that encoded them has unwound. `submitted`
// is Gekko's submitted count: a sequence up to it was committed. Anything else was abandoned
// (including a close between draw and commit) and is retired here.
frames_reconcile :: proc(f: ^Frames, submitted: u32) -> (confirmed, abandoned: Slot_Set) {
	for i in 0 ..< SLOT_COUNT {
		s := &f.slots[i]
		if s.state != .Encoded {
			continue
		}
		if s.seq <= submitted { // sequences are 1-based: Gekko's submitted counter covers it
			s.state = .Submitted
			f.stale_retry_used = false
			confirmed += {i}
		} else {
			f.released += 1
			s^ = {}
			abandoned += {i}
		}
	}
	return
}

// A completion proves the buffer was committed: Encoded is confirmed first.
frames_confirm :: proc(f: ^Frames, idx: int, inc: u64) -> bool {
	if idx < 0 || idx >= SLOT_COUNT {
		return false
	}
	s := &f.slots[idx]
	if s.inc != inc || (s.state != .Encoded && s.state != .Submitted) {
		return false
	}
	f.stale_retry_used = false
	s.state = .Submitted
	return true
}

frames_complete :: proc(f: ^Frames, idx: int, inc: u64) -> Complete_Result {
	if idx < 0 || idx >= SLOT_COUNT {
		return .Ignored
	}
	s := &f.slots[idx]
	if s.inc != inc || s.state != .Submitted || f.released >= f.created {
		return .Ignored
	}
	f.released += 1
	s^ = {}
	return .Done
}

frames_occupied :: proc(f: ^Frames) -> int {
	n := 0
	for s in f.slots {
		if s.state != .Free {
			n += 1
		}
	}
	return n
}

frames_outstanding :: proc(f: ^Frames) -> u64 {
	return f.created - f.released
}

// Teardown is legal only with every slot free and no outstanding obligation.
frames_drained :: proc(f: ^Frames) -> bool {
	return frames_occupied(f) == 0 && frames_outstanding(f) == 0
}

frames_close :: proc(f: ^Frames) {
	f.closing = true
}
