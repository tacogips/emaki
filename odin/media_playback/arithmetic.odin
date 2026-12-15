package media_playback

// Checked slot, time and byte arithmetic. All helpers are pure and are the
// production counterparts of the Lean theorems in proofs/Verified.lean.

// grid_ms is min(2^64-1, floor(1000 * slot / rate)). Rate zero is Metadata.
grid_ms :: proc(slot: u64, rate: u32) -> (u64, Error) {
	if rate == 0 {
		return 0, .Metadata
	}
	v := u128(slot) * 1000 / u128(rate)
	return u64(min(v, u128(max(u64)))), .None
}

// resolution_ms is ceil(1000 / rate); zero rate gives zero.
resolution_ms :: proc(rate: u32) -> u64 {
	if rate == 0 {
		return 0
	}
	return (1000 + u64(rate) - 1) / u64(rate)
}

// next_slot is slot + 1, rejecting max(u64) without wrapping.
next_slot :: proc(slot: u64) -> (u64, Error) {
	if slot == max(u64) {
		return 0, .Overflow
	}
	return slot + 1, .None
}

// estimate_last_slot is min(M, max(0, ceil(duration_ms * rate / 1000) - 1)).
estimate_last_slot :: proc(duration_ms: u64, rate: u32) -> u64 {
	slots := (u128(duration_ms) * u128(rate) + 999) / 1000
	last := slots - 1 if slots > 0 else 0
	return u64(min(last, u128(max(u64))))
}

// seek_slot is min(last_slot, floor(t_ms * rate / 1000)).
seek_slot :: proc(t_ms: u64, rate: u32, last_slot: u64) -> u64 {
	v := u128(t_ms) * u128(rate) / 1000
	return u64(min(v, u128(last_slot)))
}

// position_ms_of is the saturating inverse used by rich.position_ms.
position_ms_of :: proc(slot: u64, rate: u32) -> u64 {
	if rate == 0 {
		return 0
	}
	v := u128(slot) * 1000 / u128(rate)
	return u64(min(v, u128(max(u64))))
}

// layout returns (row bytes, total bytes) of a packed RGBA frame. Both must fit
// int and FRAME_LIMIT.
layout :: proc(w, h: u32) -> (row: int, bytes: int, err: Error) {
	if w == 0 || h == 0 {
		return 0, 0, .Metadata
	}
	r := u128(w) * 4
	t := r * u128(h)
	if t > u128(FRAME_LIMIT) {
		return 0, 0, .Overflow
	}
	return int(r), int(t), .None
}

// native_layout checks a possibly padded input buffer: stride >= 4w and
// (h-1)*stride + 4w <= accessible, all before any pointer arithmetic.
native_layout :: proc(w, h, stride, accessible: u64) -> Error {
	if w == 0 || h == 0 {
		return .Metadata
	}
	row := u128(w) * 4
	if u128(stride) < row {
		return .Metadata
	}
	need := (u128(h) - 1) * u128(stride) + row
	if need > u128(accessible) {
		return .Truncated
	}
	return .None
}

Decision :: enum u8 {
	Wait,
	Show,
	Lookahead,
}

// present_decision: Wait iff elapsed < due; otherwise Lookahead only when the
// frame is unpinned and strictly later than one resolution step.
present_decision :: proc(elapsed, pts, origin, resolution: u64, pinned: bool) -> Decision {
	due := pts - origin if pts > origin else 0
	if elapsed < due {
		return .Wait
	}
	if !pinned && elapsed - due > resolution {
		return .Lookahead
	}
	return .Show
}

// drop_if_newer: only a validated newer frame lets the current frame go unseen.
drop_if_newer :: proc(item: Item_Kind, valid_successor: bool) -> bool {
	return item == .Frame && valid_successor
}
