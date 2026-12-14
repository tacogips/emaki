#+build darwin
package metalview

// Candidate-row arithmetic. These definitions mirror proofs/Verified.lean
// (`Win`, `mk`, `lookup`, `reuse_iff`, `hit_offset`) one for one, on uint rows.

Window :: struct {
	first: uint, // F
	to:    uint, // T, exclusive
}

// `heightmap.visible_range` for `n` lines with top owner `a` and bottom owner `b`
// (Lean `mk`). Production code takes the heightmap's own (from, to) through
// `window_from_range`; this form is the executable model the tests compare it with.
window_make :: proc(n, a, b: uint) -> Window {
	return Window{a, min(n, max(a, b + 1))}
}

// Accepts the heightmap's (from, to) only when F <= T <= N holds, so F + i < N
// for every slot and no subtraction below can wrap.
window_from_range :: proc(n, from, to: uint) -> (w: Window, ok: bool) {
	if from > to || to > n {
		return {}, false
	}
	return Window{from, to}, true
}

window_count :: proc(w: Window) -> uint {
	return w.to - w.first // T >= F by construction
}

// Slot of document row `r`, only for F <= r < T (Lean `lookup`).
window_lookup :: proc(w: Window, r: uint) -> (slot: uint, ok: bool) {
	if w.first <= r && r < w.to {
		return r - w.first, true
	}
	return 0, false
}

// Row of slot `i` (caller checks i < count).
window_row :: proc(w: Window, i: uint) -> uint {
	return w.first + i
}

// Slot of the old window that may serve new slot `i` after a shift (Lean `reuse_iff`).
window_reuse_slot :: proc(old, next: Window, i: uint) -> (j: uint, ok: bool) {
	if i >= window_count(next) {
		return 0, false
	}
	return window_lookup(old, window_row(next, i))
}

// A local hit `k` inside source interval [p, q): p <= p + k <= q (Lean `hit_offset`).
// k > q - p is rejected.
hit_source_offset :: proc(p, q, k: uint) -> (off: uint, ok: bool) {
	if p > q || k > q - p {
		return 0, false
	}
	return p + k, true
}
