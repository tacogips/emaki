package emaki_strip

// Integer horizontal geometry. Every coordinate is a u64 and every sum
// saturates at MAX_COORD; products and quotients use u128 and are exact before
// they saturate. Nothing here allocates.

MAX_COORD :: max(u64)

@(private)
sat_add :: #force_inline proc "contextless" (a, b: u64) -> u64 {
	if a > MAX_COORD - b {
		return MAX_COORD
	}
	return a + b
}

@(private)
sat_sub :: #force_inline proc "contextless" (a, b: u64) -> u64 {
	if a > b {
		return a - b
	}
	return 0
}

// resolve_width is max(min_width, fixed) or
// max(min_width, min(MAX_COORD, floor(viewport * num / den))). A zero
// denominator uses the viewport. An unknown kind contributes a width of zero,
// so it resolves to min_width; apply rejects such specs before storing them.
resolve_width :: proc "contextless" (spec: Width_Spec, viewport, min_width: u64) -> u64 {
	w: u64
	switch spec.kind {
	case .Fixed:
		w = spec.fixed
	case .Proportion:
		if spec.den == 0 {
			w = viewport
		} else {
			q := u128(viewport) * u128(spec.num) / u128(spec.den)
			w = q > u128(MAX_COORD) ? MAX_COORD : u64(q)
		}
	}
	return max(min_width, w)
}

@(private)
stack_width :: #force_inline proc "contextless" (st: ^Stack, viewport, min_width: u64) -> u64 {
	if st.maximized {
		return max(min_width, viewport)
	}
	return resolve_width(st.width, viewport, min_width)
}

// column_width is the resolved (unclipped) width of column i.
column_width :: proc(s: ^Strip, i: u64, viewport: u64) -> (w: u64, ok: bool) {
	if !valid(s) || i >= u64(s.ncols) {
		return 0, false
	}
	return stack_width(&s.cols[i], viewport, s.min_width), true
}

// strip_width is the final saturated prefix, including the trailing gap.
// It is zero for an empty strip.
strip_width :: proc(s: ^Strip, viewport: u64) -> u64 {
	if !valid(s) {
		return 0
	}
	left: u64
	for i in 0 ..< s.ncols {
		right := sat_add(left, stack_width(&s.cols[i], viewport, s.min_width))
		left = sat_add(right, s.gap)
	}
	return left
}

// col_left is the left edge of column i. For i at or beyond the column count
// it is the strip width, as in the Rust reference. One forward scan; never
// call it per row (use scan_columns or visible_columns).
col_left :: proc(s: ^Strip, i: u64, viewport: u64) -> u64 {
	if !valid(s) {
		return 0
	}
	left: u64
	n := u64(s.ncols)
	for j: u64 = 0; j < n && j < i; j += 1 {
		right := sat_add(left, stack_width(&s.cols[j], viewport, s.min_width))
		left = sat_add(right, s.gap)
	}
	return left
}

// col_right is the clipped right edge of column i; for i at or beyond the
// column count it is the strip width (the Rust "no column" case).
col_right :: proc(s: ^Strip, i: u64, viewport: u64) -> u64 {
	_, r, _ := column_bounds(s, i, viewport)
	return r
}

// column_bounds returns both edges in one pass. `exists` is false (and both
// edges equal the strip width) when i is not a column.
column_bounds :: proc(s: ^Strip, i: u64, viewport: u64) -> (left, right: u64, exists: bool) {
	if !valid(s) {
		return 0, 0, false
	}
	n := u64(s.ncols)
	for j: u64 = 0; j < n; j += 1 {
		r := sat_add(left, stack_width(&s.cols[j], viewport, s.min_width))
		if j == i {
			return left, r, true
		}
		left = sat_add(r, s.gap)
	}
	return left, left, false
}

// target_camera_x is the automatic camera target for the span [left, right).
// See design.md: a span at least as wide as the viewport aligns to its left
// edge; otherwise Always centers, OnOverflow centers only when the span is not
// contained in [camera, camera + viewport), and Never scrolls by the minimum.
// For a fitting span the result t satisfies t <= left and right <= sat(t+viewport).
target_camera_x :: proc "contextless" (mode: Center_Mode, left, right, viewport, camera: u64) -> u64 {
	w := sat_sub(right, left)
	if w >= viewport {
		return left
	}
	view_end := sat_add(camera, viewport)
	centered := sat_sub(left, (viewport - w) / 2)
	left_over := left < camera
	right_over := right > view_end
	switch mode {
	case .Always:
		return centered
	case .On_Overflow:
		return centered if (left_over || right_over) else camera
	case .Never:
		if left_over {
			return left
		}
		if right_over {
			return sat_sub(right, viewport)
		}
		return camera
	}
	return camera
}

// ---------------------------------------------------------------------------
// Traversal

Column_Span :: struct {
	index: u64,
	left:  u64,
	right: u64, // clipped: sat(left + width)
	width: u64, // resolved width, before clipping
}

// Column_Cursor is a borrowed forward scan. It holds one running prefix and
// resolves each visited column's width exactly once. It expires at the next
// successful apply or release (cursor_next then reports exhaustion) and never
// allocates.
Column_Cursor :: struct {
	strip:    ^Strip,
	epoch:    u64,
	viewport: u64,
	start:    u64,
	end:      u64,
	filter:   bool,
	next:     int, // next column to visit
	left:     u64, // prefix at `next`
	resolved: int, // widths resolved so far
	done:     bool,
}

// scan_columns scans every column in order, including collapsed and saturated
// tails, with running coordinates.
scan_columns :: proc(s: ^Strip, viewport: u64) -> Column_Cursor {
	c: Column_Cursor
	if !valid(s) {
		c.done = true
		return c
	}
	c.strip = s
	c.epoch = s.epoch
	c.viewport = viewport
	return c
}

// visible_columns scans the columns whose nonempty span intersects the
// half-open interval [start, end). The interval must satisfy start < end;
// otherwise ok is false and the cursor yields nothing.
visible_columns :: proc(s: ^Strip, viewport, start, end: u64) -> (c: Column_Cursor, ok: bool) {
	if !valid(s) || start >= end {
		c.done = true
		return c, false
	}
	c = scan_columns(s, viewport)
	c.start = start
	c.end = end
	c.filter = true
	return c, true
}

// cursor_next yields the next span. It returns false when exhausted, when the
// interval is finished, or when the strip changed since the cursor was made.
cursor_next :: proc(c: ^Column_Cursor) -> (span: Column_Span, ok: bool) {
	if c.done {
		return {}, false
	}
	s := c.strip
	if !valid(s) || s.epoch != c.epoch {
		c.done = true
		return {}, false
	}
	for c.next < s.ncols {
		left := c.left
		if c.filter && left >= c.end {
			c.done = true
			return {}, false
		}
		w := stack_width(&s.cols[c.next], c.viewport, s.min_width)
		c.resolved += 1
		right := sat_add(left, w)
		idx := c.next
		c.next += 1
		c.left = sat_add(right, s.gap)
		if !c.filter || (left < right && c.start < right) {
			return Column_Span{index = u64(idx), left = left, right = right, width = w}, true
		}
	}
	c.done = true
	return {}, false
}

// ---------------------------------------------------------------------------
// Overview

OVERVIEW_ZOOM_MIN :: 20
OVERVIEW_ZOOM_MAX :: 100

// overview_extent is the strip interval an overview of the given zoom shows:
// min(MAX_COORD, floor(100 * viewport / zoom)) with zoom clamped to [20, 100].
overview_extent :: proc "contextless" (viewport: u64, zoom_pct: u32) -> u64 {
	z := clamp(zoom_pct, OVERVIEW_ZOOM_MIN, OVERVIEW_ZOOM_MAX)
	q := u128(100) * u128(viewport) / u128(z)
	return q > u128(MAX_COORD) ? MAX_COORD : u64(q)
}

// overview_clamp_position limits an overview scroll position to
// [0, max(0, strip_width - extent)].
overview_clamp_position :: proc(s: ^Strip, viewport: u64, zoom_pct: u32, position: u64) -> u64 {
	e := overview_extent(viewport, zoom_pct)
	return min(position, sat_sub(strip_width(s, viewport), e))
}

// overview_initial_position centers the overview extent on the current
// camera: max(0, camera - floor(max(0, extent - viewport) / 2)), clamped.
// Returns 0 for an invalid handle.
overview_initial_position :: proc(s: ^Strip, viewport: u64, zoom_pct: u32) -> u64 {
	if !valid(s) {
		return 0
	}
	e := overview_extent(viewport, zoom_pct)
	p := sat_sub(s.camera, sat_sub(e, viewport) / 2)
	return min(p, sat_sub(strip_width(s, viewport), e))
}

// overview_range is the half-open strip interval shown at `position`
// (clamped first). Pass it to visible_columns.
overview_range :: proc(s: ^Strip, viewport: u64, zoom_pct: u32, position: u64) -> (start, end: u64) {
	e := overview_extent(viewport, zoom_pct)
	start = overview_clamp_position(s, viewport, zoom_pct, position)
	return start, sat_add(start, e)
}
