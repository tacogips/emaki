package video_pass_decisions

// next_serial reserves a nonzero identity without reusing a value after
// exhaustion. The owner must retain the counter for its entire lifetime.
next_serial :: proc(counter: ^u64) -> (u64, bool) {
	if counter == nil || counter^ == max(u64) {return 0, false}
	counter^ += 1
	return counter^, true
}
