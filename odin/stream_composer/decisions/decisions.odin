package decisions

// These policies are independent of platform and allocation. IDs are never issued
// at the maximum value, so a successful issue always has a representable successor.
Gate :: enum u8 { Blocked, Empty, Send }
Action :: enum u8 { Publish, Clear, Discard }
Release :: enum u8 { Hold, Complete, Abandon }

submit_gate :: proc(ready, marked: bool, bytes: u64) -> Gate {
	if !ready || marked { return .Blocked }
	if bytes == 0 { return .Empty }
	return .Send
}

issue :: proc(next: u64) -> (id, after: u64, ok: bool) {
	if next == max(u64) { return 0, next, false }
	return next, next + 1, true
}

live :: proc(found, assistant, streaming: bool) -> bool {
	return found && assistant && streaming
}

settle_submit :: proc(ok, residual: bool) -> Action {
	if ok { return .Publish }
	if residual { return .Clear }
	return .Discard
}

extent :: proc(rows, added: u64) -> (points: u64, ok: bool) {
	limit := u64(max(i64)) / 20
	if rows > limit || added > limit - rows { return 0, false }
	return (rows + added) * 20, true
}

split :: proc(height: u32) -> (upper, lower: u32) {
	upper = height / 2
	return upper, height - upper
}

clamp_top :: proc(want, total, viewport: u64, follow: bool) -> u64 {
	maximum: u64
	if total > viewport { maximum = total - viewport }
	if follow || want > maximum { return maximum }
	return want
}

retire :: proc(matches, encoded, reconciled, submitted, completed: bool) -> Release {
	if !matches || !encoded { return .Hold }
	if completed { return .Complete }
	if reconciled && !submitted { return .Abandon }
	return .Hold
}
