#+build darwin
package document_pdf

// Exact integer rules behind the mounted panel. Rectangles are half open in
// whole logical points, so a shared edge belongs to exactly one side. The
// Lean file proofs/Verified.lean states the same functions. The floating point
// conversion and the GPU completion stay native checks.

// Irect is the half open box [x0, x1) x [y0, y1). It is empty when x1 <= x0 or
// y1 <= y0.
Irect :: struct {
	x0, y0, x1, y1: i64,
}

// Largest magnitude of a coordinate the panel accepts. Sums of two admitted
// values never overflow i64.
COORD_LIMIT :: i64(1) << 40

irect_empty :: proc(r: Irect) -> bool {
	return r.x1 <= r.x0 || r.y1 <= r.y0
}

irect_valid :: proc(r: Irect) -> bool {
	for v in ([4]i64{r.x0, r.y0, r.x1, r.y1}) {
		if v < -COORD_LIMIT || v > COORD_LIMIT {
			return false
		}
	}
	return true
}

// irect_intersect returns the common box. A disjoint pair gives the canonical
// empty box at the larger lower corner.
irect_intersect :: proc(a, b: Irect) -> Irect {
	x0, y0 := max(a.x0, b.x0), max(a.y0, b.y0)
	x1, y1 := min(a.x1, b.x1), min(a.y1, b.y1)
	if x1 <= x0 || y1 <= y0 {
		return Irect{x0, y0, x0, y0}
	}
	return Irect{x0, y0, x1, y1}
}

// irect_translate moves the box. It refuses a result outside the coordinate
// limit instead of wrapping.
irect_translate :: proc(r: Irect, dx, dy: i64) -> (Irect, bool) {
	if !irect_valid(r) || dx < -COORD_LIMIT || dx > COORD_LIMIT || dy < -COORD_LIMIT || dy > COORD_LIMIT {
		return {}, false
	}
	out := Irect{r.x0 + dx, r.y0 + dy, r.x1 + dx, r.y1 + dy}
	return out, irect_valid(out)
}

irect_contains :: proc(r: Irect, x, y: i64) -> bool {
	return x >= r.x0 && x < r.x1 && y >= r.y0 && y < r.y1
}

// Admit is the placement of one slot in target space. full is the pane local
// slot translated once by the panel origin. visible is the published clip,
// translated the same way and cut by the pane and target.
Admit :: struct {
	full:    Irect,
	visible: Irect,
	ok:      bool,
}

// admit_slot translates the full slot and the published clip by the panel
// origin once and intersects the clip with the slot, the pane and the target.
admit_slot :: proc(slot, published, pane, target: Irect, ox, oy: i64) -> Admit {
	full, ok1 := irect_translate(slot, ox, oy)
	pub, ok2 := irect_translate(published, ox, oy)
	if !ok1 || !ok2 || irect_empty(full) || !irect_valid(pane) || !irect_valid(target) {
		return {}
	}
	vis := irect_intersect(irect_intersect(full, pub), irect_intersect(pane, target))
	return Admit{full = full, visible = vis, ok = true}
}

// to_local is the inverse translation of a target point into pane local
// coordinates. It refuses overflow.
to_local :: proc(x, y, ox, oy: i64) -> (lx, ly: i64, ok: bool) {
	if x < -COORD_LIMIT || x > COORD_LIMIT || y < -COORD_LIMIT || y > COORD_LIMIT || ox < -COORD_LIMIT || ox > COORD_LIMIT || oy < -COORD_LIMIT || oy > COORD_LIMIT {
		return 0, 0, false
	}
	return x - ox, y - oy, true
}

// advance_generation is the checked monotone counter. It never wraps.
advance_generation :: proc(g: u64) -> (u64, bool) {
	if g == max(u64) {
		return g, false
	}
	return g + 1, true
}

// Receipt is the pair of panel generation and release state a frame, capture
// or draw carries.
Receipt :: struct {
	generation: u64,
	released:   bool,
}

// receipt_valid accepts only the exact current generation of a live panel.
receipt_valid :: proc(r, current: Receipt) -> bool {
	return !r.released && !current.released && r.generation == current.generation
}
