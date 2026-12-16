package editor_video_decisions

// The owner serializes access to each counter. Issuing max(u64) is valid;
// subsequent attempts fail permanently without wrapping or changing it.
// Process-wide lifetime uniqueness additionally requires a single shared,
// synchronized counter owned by the host implementation.
Identity_Counter :: struct {
	last: u64,
	exhausted: bool,
}

issue_identity :: proc(counter: ^Identity_Counter) -> (u64, bool) {
	if counter.exhausted {return 0, false}
	if counter.last == max(u64) {
		counter.exhausted = true
		return 0, false
	}
	counter.last += 1
	return counter.last, true
}

// A draining slot has lost authority even while its resources remain alive.
// The caller must separately check thread ownership and reentrancy.
current_identity :: proc(host, incarnation: u64, state: Slot_State, requested_host, requested_incarnation: u64) -> bool {
	return host != 0 && incarnation != 0 && host == requested_host &&
		incarnation == requested_incarnation && (state == .Live || state == .Failed)
}
