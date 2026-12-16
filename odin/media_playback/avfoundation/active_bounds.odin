package avfoundation

import mp ".."

// active_bounds validates CoreVideo's allocation dimensions before forming a
// slice from the already-adjusted active base address. offset is relative to
// the allocation; span is relative to that active base.
active_bounds :: proc(w, h: u32, left, right, top, bottom, pitch, size: u64) -> (offset, span: u64, err: mp.Error) {
	if w == 0 || h == 0 {
		return 0, 0, .Metadata
	}
	width := u128(left) + u128(w) + u128(right)
	height := u128(top) + u128(h) + u128(bottom)
	limit := u128(max(int))
	if width > limit || height > limit || 4*width > limit || u128(pitch) > limit || u128(size) > limit {
		return 0, 0, .Overflow
	}
	if u128(pitch) < 4*width {
		return 0, 0, .Metadata
	}
	start := u128(top)*u128(pitch) + 4*u128(left)
	need := (u128(h)-1)*u128(pitch) + 4*u128(w)
	if start > u128(size) || need > u128(size)-start {
		return 0, 0, .Truncated
	}
	return u64(start), u64(need), .None
}
