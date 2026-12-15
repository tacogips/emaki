package emaki_bento_grid

// Logical frame: pixel-independent rectangles, row hit testing and the
// standalone drop classifier.

// metrics_valid rejects non-finite, non-positive and overflowing metrics.
@(private)
metrics_valid :: proc(m: Metrics) -> bool {
	if !finite(m.x) || !finite(m.y) || !finite(m.width) || !finite(m.min_column_width) || !finite(m.column_gap) || !finite(m.row_gap) {
		return false
	}
	if m.width <= 0 || m.min_column_width <= 0 || m.column_gap < 0 || m.row_gap < 0 {
		return false
	}
	right := m.x + m.width
	if !finite(right) || !(right > m.x) {
		return false
	}
	if !finite(2 * m.min_column_width + m.column_gap) {
		return false
	}
	return true
}

// is_narrow reports single-column presentation: forced, or too narrow for two
// columns of the minimum width plus the gap.
@(private)
is_narrow :: proc(m: Metrics) -> bool {
	return m.force_single || !(m.width >= 2 * m.min_column_width + m.column_gap)
}

// emit_visual appends one visual row holding s0 (and s1 when s1 >= 0, a wide
// pair). Both cells stretch to the row height. It returns the row bottom.
@(private)
emit_visual :: proc(f: ^Frame, b: ^Bank, m: Metrics, placeholder: int, s0, s1: int, logical: int, y: f32) -> (bottom: f32, ok: bool) {
	h := b.height[s0]
	count := 1
	if s1 >= 0 {
		count = 2
		if b.height[s1] > h {
			h = b.height[s1]
		}
	}
	bottom = y + h
	if !finite(bottom) || !(bottom > y) {
		return 0, false
	}
	if f.nvrows >= len(f.vrows) || f.ncells + count > len(f.cells) {
		return 0, false
	}
	f.vrows[f.nvrows] = Visual_Row {
		rect        = Rect{m.x, y, m.width, h},
		first       = f.ncells,
		count       = count,
		logical_row = logical,
	}
	if s1 < 0 {
		f.cells[f.ncells] = Cell {
			id          = b.ids[s0],
			rect        = Rect{m.x, y, m.width, h},
			row         = f.nvrows,
			logical_row = logical,
			placeholder = s0 == placeholder,
		}
	} else {
		cw := (m.width - m.column_gap) / 2
		x2 := m.x + cw + m.column_gap
		if !finite(cw) || !finite(x2) || !(cw > 0) || !finite(m.x + cw) || !(m.x + cw > m.x) || x2 < m.x + cw || !finite(x2 + cw) || !(x2 + cw > x2) {
			return 0, false
		}
		f.cells[f.ncells] = Cell {
			id          = b.ids[s0],
			rect        = Rect{m.x, y, cw, h},
			row         = f.nvrows,
			logical_row = logical,
			placeholder = s0 == placeholder,
		}
		f.cells[f.ncells + 1] = Cell {
			id          = b.ids[s1],
			rect        = Rect{x2, y, cw, h},
			row         = f.nvrows,
			logical_row = logical,
			placeholder = s1 == placeholder,
		}
	}
	f.ncells += count
	f.nvrows += 1
	return bottom, true
}

// build_frame lays out the visible members of the given rows into f. Hidden
// members are filtered and emptied rows vanish. In wide mode a surviving pair
// shares one visual row; in narrow mode (and for singles) every card has its
// own full-width row. Rows and cells keep the logical row they came from. The
// slot `placeholder` (or -1) is flagged. f is only meaningful on success.
@(private)
build_frame :: proc(f: ^Frame, b: ^Bank, order: []int, lens: []u8, nrows: int, m: Metrics, placeholder: int) -> bool {
	f.ncells = 0
	f.nvrows = 0
	f.height = 0
	if !metrics_valid(m) {
		return false
	}
	narrow := is_narrow(m)
	f.narrow = narrow
	y := m.y
	first := true
	pos := 0
	last_bottom := m.y
	for r in 0 ..< nrows {
		l := int(lens[r])
		vis: [2]int
		nv := 0
		for k in 0 ..< l {
			s := order[pos + k]
			if !b.hidden[s] {
				vis[nv] = s
				nv += 1
			}
		}
		pos += l
		if nv == 0 {
			continue
		}
		pair := !narrow && nv == 2
		per := nv
		if pair {
			per = 1
		}
		for v in 0 ..< per {
			if !first {
				next := last_bottom + m.row_gap
				if !finite(next) || (m.row_gap > 0 && !(next > last_bottom)) {
					return false
				}
				y = next
			}
			first = false
			s0 := vis[v]
			s1 := -1
			if pair {
				s1 = vis[1]
			}
			bottom, ok := emit_visual(f, b, m, placeholder, s0, s1, r, y)
			if !ok {
				return false
			}
			last_bottom = bottom
		}
	}
	f.height = last_bottom - m.y
	return finite(f.height)
}

// grid_set_metrics publishes new geometry. It invalidates active hits, so any
// session is retired. Identical metrics are a successful no-op.
grid_set_metrics :: proc(g: ^Grid, expected: u64, m: Metrics) -> Outcome {
	if s := check_revision(g, expected); s != .Ok {
		return {s, false}
	}
	if !metrics_valid(m) {
		return {.Invalid_Geometry, false}
	}
	if m == g.metrics {
		return {.Ok, false}
	}
	b := &g.live
	if !build_frame(&g.frame_stage, b, b.order, b.lens, b.nrows, m, -1) {
		return {.Invalid_Geometry, false}
	}
	if !can_bump(g) {
		return {.Exhausted, false}
	}
	g.metrics = m
	g.frame, g.frame_stage = g.frame_stage, g.frame
	g.revision += 1
	g.session = {}
	return {.Ok, true}
}

// ---------------------------------------------------------------------------
// Hits

// frame_hit_row returns the visual row whose half-open bounds contain the
// point, or -1. Vertical gaps and outside points miss; the horizontal gutter
// between two cells belongs to the row.
@(private)
frame_hit_row :: proc(f: ^Frame, px, py: f32) -> int {
	for i in 0 ..< f.nvrows {
		r := f.vrows[i].rect
		if px >= r.x && px < r.x + r.w && py >= r.y && py < r.y + r.h {
			return i
		}
	}
	return -1
}

// frame_hit_cell returns the cell whose half-open rectangle contains the
// point, or -1.
@(private)
frame_hit_cell :: proc(f: ^Frame, px, py: f32) -> int {
	row := frame_hit_row(f, px, py)
	if row < 0 {
		return -1
	}
	vr := f.vrows[row]
	for k in 0 ..< vr.count {
		c := f.cells[vr.first + k].rect
		if px >= c.x && px < c.x + c.w && py >= c.y && py < c.y + c.h {
			return vr.first + k
		}
	}
	return -1
}

// classify_drop turns row-relative coordinates in [0,1]^2 and the one or two
// displayed non-dragged ids of the row into a placement anchored on the first
// candidate. Invalid coordinates, no candidates or more than two give no
// placement. Tests run in order: y < 0.22 before, y > 0.78 after, then left or
// right for one candidate (x < 0.5 is left) and before or after for two
// (y < 0.5 is before).
classify_drop :: proc(x, y: f32, candidates: []u64) -> (p: Placement, ok: bool) {
	n := len(candidates)
	if n < 1 || n > 2 {
		return {}, false
	}
	if !finite(x) || !finite(y) || x < 0 || x > 1 || y < 0 || y > 1 {
		return {}, false
	}
	a := candidates[0]
	if y < 0.22 {
		return Placement{.Before_Row_Of, a}, true
	}
	if y > 0.78 {
		return Placement{.After_Row_Of, a}, true
	}
	if n == 1 {
		if x < 0.5 {
			return Placement{.Left_Of, a}, true
		}
		return Placement{.Right_Of, a}, true
	}
	if y < 0.5 {
		return Placement{.Before_Row_Of, a}, true
	}
	return Placement{.After_Row_Of, a}, true
}
