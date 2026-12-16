package video_pass_decisions

// Axis intervals are half-open. Destination edges are left unchanged so a
// clipped video still samples from its original, potentially negative origin.
Axis :: struct {
	lo, hi: i64,
}

AXIS_LIMIT :: i64(1 << 52)

// clip_axis accepts only destination edges for which subtraction and later
// reconstruction are exact in i64. Parent and target are pixel coordinates.
clip_axis :: proc(destination, parent: Axis, target: i64) -> (Axis, bool) {
	if destination.lo < -AXIS_LIMIT || destination.hi > AXIS_LIMIT ||
	   destination.lo >= destination.hi || target < 0 || target > 16384 ||
	   parent.lo < 0 || parent.lo > parent.hi || parent.hi > target {
		return {}, false
	}
	lo := max(destination.lo, parent.lo)
	hi := min(destination.hi, parent.hi)
	if lo >= hi {return {}, false}
	return {lo, hi}, true
}
