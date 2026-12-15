package page_catalog

// Catalog geometry: metrics, layout, centered aspect fit, visible rows,
// paint rectangles, hit tests, normalization and the wheel boundary policy.
//
// One coordinate system. Everything is viewport-local logical pixels, x right
// and y down. layout, page_rect, hit_candidate, page_hit and the gesture all
// use the SAME translated stride origins:
//   X(j) = f64(j) * dx             (dx = card + gap)
//   Y(j) = f64(j) * dy - scroll_y  (dy = cell_h + gap)
// each operation rounded separately. The host subtracts the viewport origin
// once, divides device distances by one finite positive scale for input and
// layout, and scales returned edges once for paint.
//
// Cost: every query is O(1) time and space. No allocation, no callbacks.
// Slices passed in (catalog_hit, on_down) are borrowed for the call only.

import "core:math"
import "../page"

EXTENT_MAX :: f64(4503599627370496) // 2^52 logical pixels
MIN_CARD :: f64(120)
MAX_CARD :: f64(360)
COLS_LIMIT :: f64(4294967296) // 2^32

Point :: struct {
	x, y: f64,
}

// Closed rectangle in viewport coordinates.
Rect :: struct {
	left, top, right, bottom: f64,
}

Grid_Metrics :: struct {
	card, gap: f64,
	cols:      u32,
	cell_h:    f64,
}

Viewport :: struct {
	width, height, scroll_y: f64,
}

// Layout is an immutable value. Every query re-validates it by recomputing the
// canonical metrics and viewport and requiring exact equality, so a forged or
// stale record fails closed.
Layout :: struct {
	doc:      Document,
	viewport: Viewport,
	metrics:  Grid_Metrics,
	frame:    u64,
}

// Hit carries an absolute page ID, its full paint rectangle and fractional
// page-local coordinates in [0, 1].
Hit :: struct {
	page:  u32,
	rect:  Rect,
	local: Point,
}

@(private)
finite :: proc(x: f64) -> bool {
	return page.finite_f64(x)
}

@(private)
finite_point :: proc(p: Point) -> bool {
	return finite(p.x) && finite(p.y)
}

@(private)
rect_finite :: proc(r: Rect) -> bool {
	return finite(r.left) && finite(r.top) && finite(r.right) && finite(r.bottom)
}

@(private)
stride_x :: proc(m: Grid_Metrics) -> f64 {
	return m.card + m.gap
}

@(private)
stride_y :: proc(m: Grid_Metrics) -> f64 {
	return m.cell_h + m.gap
}

// X(j) and Y(j): separate multiplications and subtraction.
@(private)
x_origin :: proc(j: u64, dx: f64) -> f64 {
	return f64(j) * dx
}

@(private)
y_origin :: proc(j: u64, dy, scroll_y: f64) -> f64 {
	t := f64(j) * dy
	return t - scroll_y
}

// grid_metrics clamps card to [120, 360], gap to at least zero and computes
// cols = max(1, floor((width + gap) / (card + gap))). Unlike the Rust
// reference a width <= 0 is rejected (the reference forced one column).
grid_metrics :: proc(width, card, gap: f64) -> (m: Grid_Metrics, ok: bool) {
	if !finite(width) || !finite(card) || !finite(gap) || !(width > 0) || width > EXTENT_MAX {
		return {}, false
	}
	c := min(max(card, MIN_CARD), MAX_CARD)
	g := gap
	if g <= 0 {
		g = 0 // canonical +0 (also maps -0)
	}
	cell_h := (c * 4) / 3
	dx := c + g
	dy := cell_h + g
	if !finite(cell_h) || !finite(dx) || !finite(dy) || dx < c || dy < cell_h || dy > EXTENT_MAX {
		return {}, false
	}
	qf := math.floor((width + g) / dx)
	if !finite(qf) || qf < 0 || qf >= COLS_LIMIT {
		return {}, false
	}
	cols := max(u32(qf), 1)
	if f64(cols) * dx > EXTENT_MAX {
		return {}, false
	}
	return Grid_Metrics{card = c, gap = g, cols = cols, cell_h = cell_h}, true
}

// layout builds the canonical immutable Layout. scroll_y is clamped to at
// least zero (negative zero becomes +0). Frame and revision accept all u64.
layout :: proc(doc: Document, vp: Viewport, card, gap: f64, frame: u64) -> (l: Layout, ok: bool) {
	if !document_valid(doc) {
		return {}, false
	}
	m, mok := grid_metrics(vp.width, card, gap)
	if !mok {
		return {}, false
	}
	if !finite(vp.height) || !finite(vp.scroll_y) || vp.height < 0 {
		return {}, false
	}
	h := vp.height
	if h == 0 {
		h = 0 // canonical +0
	}
	s := vp.scroll_y
	if s <= 0 {
		s = 0
	}
	if !finite(s + h) || s + h > EXTENT_MAX {
		return {}, false
	}
	rows := rows_of(document_len(doc), u64(m.cols))
	if f64(rows) * stride_y(m) > EXTENT_MAX {
		return {}, false
	}
	return Layout{doc = doc, viewport = Viewport{vp.width, h, s}, metrics = m, frame = frame}, true
}

// layout_valid recomputes the canonical layout and requires exact equality.
layout_valid :: proc(l: Layout) -> bool {
	c, ok := layout(l.doc, l.viewport, l.metrics.card, l.metrics.gap, l.frame)
	return ok && c.doc == l.doc && c.viewport == l.viewport && c.metrics == l.metrics && c.frame == l.frame
}

// fit_page centers an aspect (width / height) page in a w x h cell and returns
// cell-local edges. Fits by width for aspect >= w/h, otherwise by height. An
// infinite ratio selects height and a zero ratio selects width. Fully filled
// axes are exact (0 and the extent).
fit_page :: proc(w, h, aspect: f64) -> (r: Rect, ok: bool) {
	if !finite(w) || !finite(h) || !finite(aspect) || !(w > 0) || !(h > 0) || !(aspect > 0) {
		return {}, false
	}
	ratio := w / h
	fw, fh: f64
	if aspect >= ratio {
		fw = w
		fh = min(h, w / aspect)
	} else {
		fw = min(w, h * aspect)
		fh = h
	}
	if !finite(fw) || !finite(fh) || !(fw > 0) || !(fh > 0) {
		return {}, false
	}
	left := (w - fw) / 2
	top := (h - fh) / 2
	right := min(left + fw, w)
	bottom := min(top + fh, h)
	out := Rect{left, top, right, bottom}
	if !rect_finite(out) || !(out.left < out.right) || !(out.top < out.bottom) {
		return {}, false
	}
	return out, true
}

// Cell is one stride cell in viewport coordinates.
@(private)
Cell :: struct {
	ox, oy, nx, ny, right, bottom: f64,
}

// cell_of computes the cell of local index i (caller has checked i < n). The
// cell right and bottom are nx and ny when gap == 0, otherwise capped by
// ox + card and oy + cell_h.
@(private)
cell_of :: proc(l: Layout, i: u64) -> (c: Cell, ok: bool) {
	cols := u64(l.metrics.cols)
	col := i % cols
	row := i / cols
	dx := stride_x(l.metrics)
	dy := stride_y(l.metrics)
	s := l.viewport.scroll_y
	c.ox = x_origin(col, dx)
	c.nx = x_origin(col + 1, dx)
	c.oy = y_origin(row, dy, s)
	c.ny = y_origin(row + 1, dy, s)
	if l.metrics.gap == 0 {
		c.right = c.nx
		c.bottom = c.ny
	} else {
		c.right = min(c.ox + l.metrics.card, c.nx)
		c.bottom = min(c.oy + l.metrics.cell_h, c.ny)
	}
	if !finite(c.ox) || !finite(c.oy) || !finite(c.nx) || !finite(c.ny) || !finite(c.right) || !finite(c.bottom) {
		return {}, false
	}
	if !(c.ox < c.right) || !(c.right <= c.nx) || !(c.oy < c.bottom) || !(c.bottom <= c.ny) {
		return {}, false
	}
	return c, true
}

// page_rect is the full paint/hit/capture rectangle of absolute page id with
// the host-supplied aspect, before viewport clipping. It fails for a page
// outside the range, an invalid layout or aspect, or when translation
// collapses an edge.
page_rect :: proc(l: Layout, id: u32, aspect: f64) -> (r: Rect, ok: bool) {
	if !layout_valid(l) {
		return {}, false
	}
	idx, mok := local_page(l.doc, id)
	if !mok {
		return {}, false
	}
	return rect_of(l, u64(idx), aspect)
}

@(private)
rect_of :: proc(l: Layout, idx: u64, aspect: f64) -> (r: Rect, ok: bool) {
	c, cok := cell_of(l, idx)
	if !cok {
		return {}, false
	}
	f, fok := fit_page(l.metrics.card, l.metrics.cell_h, aspect)
	if !fok {
		return {}, false
	}
	out: Rect
	if f.left == 0 && f.right == l.metrics.card {
		out.left = c.ox
		out.right = c.right
	} else {
		out.left = c.ox + f.left
		out.right = min(c.ox + f.right, c.right)
	}
	if f.top == 0 && f.bottom == l.metrics.cell_h {
		out.top = c.oy
		out.bottom = c.bottom
	} else {
		out.top = c.oy + f.top
		out.bottom = min(c.oy + f.bottom, c.bottom)
	}
	if !rect_finite(out) || !(out.left < out.right) || !(out.top < out.bottom) {
		return {}, false
	}
	return out, true
}

// hit_candidate returns the absolute page owning the viewport point's stride
// cell (possibly in a gutter or letterbox). Ownership is [origin, next) on both
// axes, so a shared zero-gap seam belongs to the next cell. Points outside
// [0,width) x [0,height), nonfinite points, partial-row holes and columns or
// rows past the grid fail.
hit_candidate :: proc(l: Layout, p: Point) -> (id: u32, ok: bool) {
	if !layout_valid(l) || !finite_point(p) {
		return 0, false
	}
	v := l.viewport
	if !(p.x >= 0 && p.x < v.width && p.y >= 0 && p.y < v.height) {
		return 0, false
	}
	n := document_len(l.doc)
	if n == 0 {
		return 0, false
	}
	cols := u64(l.metrics.cols)
	rows := rows_of(n, cols)
	dx := stride_x(l.metrics)
	dy := stride_y(l.metrics)
	s := v.scroll_y
	ex := math.floor(p.x / dx)
	ey := math.floor((p.y + s) / dy)
	if !finite(ex) || !finite(ey) || ex < 0 || ey < 0 || ex > f64(cols) || ey > f64(rows) {
		return 0, false
	}
	col := u64(ex)
	row := u64(ey)
	// Correct the rounded quotients against the real adjacent stride origins.
	for _ in 0 ..< 2 {
		if col > 0 && x_origin(col, dx) > p.x {
			col -= 1
		}
		if col < cols && x_origin(col + 1, dx) <= p.x {
			col += 1
		}
		if row > 0 && y_origin(row, dy, s) > p.y {
			row -= 1
		}
		if row < rows && y_origin(row + 1, dy, s) <= p.y {
			row += 1
		}
	}
	if col >= cols || row >= rows {
		return 0, false
	}
	// The final origins must bracket the point or the estimate was out of reach.
	if x_origin(col, dx) > p.x || x_origin(col + 1, dx) <= p.x {
		return 0, false
	}
	if y_origin(row, dy, s) > p.y || y_origin(row + 1, dy, s) <= p.y {
		return 0, false
	}
	idx := row * cols + col
	if idx >= n {
		return 0, false
	}
	id = u32(u64(l.doc.pages.start) + idx)
	return id, true
}

// fraction is (v - lo) / (hi - lo) in [0, 1] with exact endpoints. Comparisons
// precede the subtraction so extreme finite points cannot overflow.
@(private)
fraction :: proc(v, lo, hi: f64) -> f64 {
	if v <= lo {
		return 0
	}
	if v >= hi {
		return 1
	}
	return min(max((v - lo) / (hi - lo), 0), 1)
}

// page_hit hits page id with its host-supplied aspect. The candidate at p must
// equal id, and p must lie inside the CLOSED page rectangle (both fitted edges
// included, as in Rust). Gutters, letterboxes and a bad aspect miss.
page_hit :: proc(l: Layout, id: u32, aspect: f64, p: Point) -> (h: Hit, ok: bool) {
	cand, cok := hit_candidate(l, p)
	if !cok || cand != id {
		return {}, false
	}
	r, rok := page_rect(l, id, aspect)
	if !rok {
		return {}, false
	}
	if !(p.x >= r.left && p.x <= r.right && p.y >= r.top && p.y <= r.bottom) {
		return {}, false
	}
	return Hit{page = id, rect = r, local = Point{fraction(p.x, r.left, r.right), fraction(p.y, r.top, r.bottom)}}, true
}

// catalog_hit is the convenience wrapper over an aspect array indexed by LOCAL
// index. len(aspects) must equal the range length. The slice is borrowed for
// the call only and only the candidate's entry is read.
catalog_hit :: proc(l: Layout, aspects: []f64, p: Point) -> (h: Hit, ok: bool) {
	if !layout_valid(l) || u64(len(aspects)) != document_len(l.doc) {
		return {}, false
	}
	cand, cok := hit_candidate(l, p)
	if !cok {
		return {}, false
	}
	idx, iok := local_page(l.doc, cand)
	if !iok {
		return {}, false
	}
	return page_hit(l, cand, aspects[idx], p)
}

// to_norm converts page-local fractions to normalized page coordinates: reject
// nonfinite input, clamp to [0, 1], convert once to f32 and call the shared
// page.norm_pt_from_local(x, y, 1, 1). Top left is (0, 0); 1.0 maps to 10000.
to_norm :: proc(local: Point) -> (pt: page.Norm_Pt, ok: bool) {
	if !finite_point(local) {
		return {}, false
	}
	x := min(max(local.x, 0), 1)
	y := min(max(local.y, 0), 1)
	return page.norm_pt_from_local(f32(x), f32(y), 1, 1), true
}

// visible_rows returns the half-open rows intersecting the viewport plus one
// overscan row on each side, clipped to [0, rows]. Empty documents and zero
// height give [0, 0). Integer conversion happens only after f64 clipping to
// [0, rows]; ties are settled against the actual translated row origins.
visible_rows :: proc(l: Layout) -> (span: Row_Span, ok: bool) {
	if !layout_valid(l) {
		return {}, false
	}
	v := l.viewport
	n := document_len(l.doc)
	cols := u64(l.metrics.cols)
	rows := rows_of(n, cols)
	if v.height == 0 || rows == 0 {
		return Row_Span{}, true
	}
	dy := stride_y(l.metrics)
	s := v.scroll_y
	af := min(max(math.floor(s / dy), 0), f64(rows))
	bf := min(max(math.ceil((s + v.height) / dy), 0), f64(rows))
	a := u64(af)
	b := u64(bf)
	// a: first row whose next origin is > 0. b: first row whose origin is >= height.
	for _ in 0 ..< 3 {
		if a > 0 && y_origin(a, dy, s) > 0 {
			a -= 1
		}
		if a < rows && y_origin(a + 1, dy, s) <= 0 {
			a += 1
		}
		if b > 0 && y_origin(b - 1, dy, s) >= v.height {
			b -= 1
		}
		if b < rows && y_origin(b, dy, s) < v.height {
			b += 1
		}
	}
	if b < a {
		b = a
	}
	return expand_rows(a, b, rows), true
}

// visible_pages maps visible_rows to the absolute page demand. Overscan is
// applied once, in rows.
visible_pages :: proc(l: Layout) -> (span: Page_Range, ok: bool) {
	rows, rok := visible_rows(l)
	if !rok {
		return {}, false
	}
	return pages_for_rows(l.doc, l.metrics.cols, rows)
}

// wheel_consumes decides whether the catalog consumes a wheel event or lets it
// bubble. offset_y is the view's SIGNED offset (= -scroll_y at the adapter).
// Consume iff max_offset_y > 0 and either (delta_y > 0 and offset_y < 0) or
// (delta_y < 0 and -offset_y < max_offset_y). Strict comparisons, so a zero or
// negative-zero delta bubbles. Nonfinite inputs bubble.
wheel_consumes :: proc(offset_y, max_offset_y, delta_y: f64) -> bool {
	if !finite(offset_y) || !finite(max_offset_y) || !finite(delta_y) {
		return false
	}
	if !(max_offset_y > 0) {
		return false
	}
	return (delta_y > 0 && offset_y < 0) || (delta_y < 0 && -offset_y < max_offset_y)
}
