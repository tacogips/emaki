#+build darwin
package emaki_drawing_window

// Checked arithmetic of the window host. Mirrors the definitions in Window.lean
// (`succWithin`, `addWithin`, `mulWithin`): every function either returns the exact mathematical result
// and true, or returns zero and false without any narrowing or wrap. Callers publish
// nothing when the second result is false.

// Checked successor of a u64 revision, serial or incarnation under `limit`: the successor
// must not exceed the limit.
succ_u64 :: proc "contextless" (x, limit: u64) -> (u64, bool) {
	if x >= limit {
		return 0, false
	}
	return x + 1, true
}

// Checked successor of the Gekko u32 sequence.
succ_u32 :: proc "contextless" (x: u32) -> (u32, bool) {
	if x == max(u32) {
		return 0, false
	}
	return x + 1, true
}

// a + b <= limit, evaluated without overflow: a <= limit and b <= limit - a.
add_within :: proc "contextless" (a, b, limit: u64) -> (u64, bool) {
	if a > limit || b > limit - a {
		return 0, false
	}
	return a + b, true
}

// a * b <= limit, evaluated without overflow: a == 0 or b <= limit / a.
mul_within :: proc "contextless" (a, b, limit: u64) -> (u64, bool) {
	if a == 0 {
		return 0, true
	}
	if b > limit / a {
		return 0, false
	}
	return a * b, true
}

// Number of backing bytes of a w x h BGRA8 target, or false past `limit`.
bgra_bytes :: proc "contextless" (w, h: int, limit: u64) -> (u64, bool) {
	if w < 0 || h < 0 {
		return 0, false
	}
	px, ok := mul_within(u64(w), u64(h), limit)
	if !ok {
		return 0, false
	}
	return mul_within(px, 4, limit)
}
