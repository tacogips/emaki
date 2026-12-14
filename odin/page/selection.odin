// selection.odin: lasso selection over a text layer and image regions.
//
// A lasso is a closed polygon of normalized points. Validity: at least three points and a
// nonzero signed shoelace sum (accumulated in i128, so any slice of u16 points is exact;
// cancelling self-crossings are rejected, either winding is accepted).
//
// A box (word or image region) is hit when it overlaps the closed polygon: any box corner or
// the integer midpoint is inside, any polygon vertex is inside the closed box, or any box
// edge intersects any polygon edge. All predicates are inclusive and exact (i128
// orientation). Boxes are normalized with min/max so a reversed raw rectangle is read as the
// box between its two corners. Degenerate boxes are kept.
//
// Hits keep input order. Each hit word is expanded to its sentence inside its block, spans
// of one block are sorted and merged (never across blocks), every word overlapping a merged
// span contributes its rectangle (also unhit words), and the exact expanded slices are joined
// with one LF. A valid lasso may hit nothing and still returns a selection.
package page

import "base:runtime"
import "core:slice"
import "core:unicode/utf8"

Lasso_Ctx :: struct {
	source_rev: u64,
	abs_page:   u32,
	embed_id:   Maybe(u64),
}

// A (block id, byte range) pair.
Block_Range :: struct {
	block_id:   u32,
	start, end: uint,
}

// Owner of every nested buffer, independent of the layer, regions and polygon it was
// computed from. Release with selection_destroy.
Selection_Extracted :: struct {
	allocator:       runtime.Allocator,
	source_rev:      u64,
	abs_page:        u32,
	embed_id:        Maybe(u64),
	raw_ranges:      [dynamic]Block_Range, // hit words, original ranges, input order
	expanded_ranges: [dynamic]Block_Range, // merged sentence spans, block then interval order
	text:            string, // expanded slices joined with LF
	rects:           [dynamic]Norm_Rect,
	image_regions:   [dynamic]Image_Region, // overlapping regions, input order
	crop_rect:       Maybe(Norm_Rect),
}

selection_destroy :: proc(s: ^Selection_Extracted) {
	delete(s.raw_ranges)
	delete(s.expanded_ranges)
	if s.text != "" {
		delete(s.text, s.allocator)
	}
	delete(s.rects)
	delete(s.image_regions)
	s^ = {}
}

// ---------------------------------------------------------------------------
// Exact geometry (i64 coordinates, i128 products)

V2 :: struct {
	x, y: i64,
}

v2_of :: proc(p: Norm_Pt) -> V2 {
	return V2{i64(p.x), i64(p.y)}
}

// Sign of the cross product (b-a) x (c-a).
orient :: proc(a, b, c: V2) -> int {
	v := i128(b.x - a.x) * i128(c.y - a.y) - i128(b.y - a.y) * i128(c.x - a.x)
	if v > 0 {
		return 1
	}
	if v < 0 {
		return -1
	}
	return 0
}

// p lies in the bounding box of segment ab (call only for collinear points).
in_segment_box :: proc(a, b, p: V2) -> bool {
	return min(a.x, b.x) <= p.x && p.x <= max(a.x, b.x) && min(a.y, b.y) <= p.y && p.y <= max(a.y, b.y)
}

point_on_segment :: proc(a, b, p: V2) -> bool {
	return orient(a, b, p) == 0 && in_segment_box(a, b, p)
}

// Closed segments ab and cd share a point. Degenerate (point) segments are handled.
segments_intersect :: proc(a, b, c, d: V2) -> bool {
	d1 := orient(c, d, a)
	d2 := orient(c, d, b)
	d3 := orient(a, b, c)
	d4 := orient(a, b, d)
	if d1 * d2 < 0 && d3 * d4 < 0 {
		return true
	}
	if d1 == 0 && in_segment_box(c, d, a) {
		return true
	}
	if d2 == 0 && in_segment_box(c, d, b) {
		return true
	}
	if d3 == 0 && in_segment_box(a, b, c) {
		return true
	}
	if d4 == 0 && in_segment_box(a, b, d) {
		return true
	}
	return false
}

// Inside the closed polygon (even-odd rule): true on any edge, otherwise the parity of
// edges crossing the ray to +x. An edge straddles the point when its y range, taken
// half-open at the upper end, contains p.y; the cross sign decides which side.
point_in_polygon :: proc(p: V2, poly: []Norm_Pt) -> bool {
	n := len(poly)
	inside := false
	for i in 0 ..< n {
		j := i + 1
		if j == n {
			j = 0
		}
		a := v2_of(poly[i])
		b := v2_of(poly[j])
		if point_on_segment(a, b, p) {
			return true
		}
		cross := i128(b.x - a.x) * i128(p.y - a.y) - i128(p.x - a.x) * i128(b.y - a.y)
		if a.y <= p.y && p.y < b.y {
			if cross > 0 {
				inside = !inside
			}
		} else if b.y <= p.y && p.y < a.y {
			if cross < 0 {
				inside = !inside
			}
		}
	}
	return inside
}

// At least three points and a nonzero signed shoelace sum (closing last to first).
lasso_polygon_valid :: proc(poly: []Norm_Pt) -> bool {
	n := len(poly)
	if n < 3 {
		return false
	}
	area2: i128 = 0
	for i in 0 ..< n {
		j := i + 1
		if j == n {
			j = 0
		}
		area2 += i128(poly[i].x) * i128(poly[j].y) - i128(poly[j].x) * i128(poly[i].y)
	}
	return area2 != 0
}

// Inclusive overlap of a box with a polygon, matching emaki_core::lasso::overlaps: fewer
// than three vertices never overlap, and the raw box is used as given (no min/max swap), so a
// reversed box fails the contains test and only its corner/center/edge probes can hit.
rect_overlaps_polygon :: proc(r: Norm_Rect, poly: []Norm_Pt) -> bool {
	if len(poly) < 3 {
		return false
	}
	x0 := i64(r.x0)
	x1 := i64(r.x1)
	y0 := i64(r.y0)
	y1 := i64(r.y1)

	corners := [4]V2{{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}}
	for c in corners {
		if point_in_polygon(c, poly) {
			return true
		}
	}
	if point_in_polygon(V2{(x0 + x1) / 2, (y0 + y1) / 2}, poly) {
		return true
	}
	for pt in poly {
		v := v2_of(pt)
		if x0 <= v.x && v.x <= x1 && y0 <= v.y && v.y <= y1 {
			return true
		}
	}
	n := len(poly)
	for i in 0 ..< n {
		j := i + 1
		if j == n {
			j = 0
		}
		a := v2_of(poly[i])
		b := v2_of(poly[j])
		for k in 0 ..< 4 {
			l := (k + 1) % 4
			if segments_intersect(a, b, corners[k], corners[l]) {
				return true
			}
		}
	}
	return false
}

// ---------------------------------------------------------------------------
// Sentence expansion

is_terminator :: proc(r: rune) -> bool {
	switch r {
	case '.', '!', '?', '。', '！', '？', '\n':
		return true
	}
	return false
}

// Unicode White_Space (what Rust's trim_start removes).
is_white_space :: proc(r: rune) -> bool {
	switch r {
	case 0x09 ..= 0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000 ..= 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
		return true
	}
	return false
}

// Greatest scalar boundary <= off; offsets at or past the end map to the end (EOF).
floor_boundary :: proc(text: string, off: uint) -> int {
	n := len(text)
	if off >= uint(n) {
		return n
	}
	i := int(off)
	for i > 0 && (text[i] & 0xC0) == 0x80 {
		i -= 1
	}
	return i
}

// Expand the (possibly unvalidated) byte range [s0, e0) to its sentence: both offsets are
// floored to scalar boundaries (t raised to at least f), the start moves left while the
// preceding scalar is not a terminator, the end scans right through the first terminator
// (inclusive) or EOF starting at the last scalar of the hit (or t when empty) and is at
// least t. Leading Unicode White_Space is trimmed; trailing whitespace, LF and empty spans
// are preserved. Never slices at an unsafe offset.
expand_sentence :: proc(text: string, s0, e0: uint) -> (start, end: int) {
	f := floor_boundary(text, s0)
	t := floor_boundary(text, e0)
	if t < f {
		t = f
	}
	start = f
	for start > 0 {
		r, w := utf8.decode_last_rune_in_string(text[:start])
		if is_terminator(r) {
			break
		}
		start -= w
	}
	pos := t
	if f < t {
		_, lw := utf8.decode_last_rune_in_string(text[:t])
		pos = t - lw
	}
	end = pos
	for end < len(text) {
		r, w := utf8.decode_rune_in_string(text[end:])
		end += w
		if is_terminator(r) {
			break
		}
	}
	if end < t {
		end = t
	}
	for start < end {
		r, w := utf8.decode_rune_in_string(text[start:end])
		if !is_white_space(r) {
			break
		}
		start += w
	}
	return
}

// ---------------------------------------------------------------------------
// Selection

Span :: struct {
	start, end: int,
}

span_less :: proc(a, b: Span) -> bool {
	return a.start < b.start
}

// Append the rectangles of the merged interval and remember its text piece.
emit_interval :: proc(sel: ^Selection_Extracted, block: Text_Block, sp: Span, pieces: ^[dynamic]string) -> Resource_Error {
	_, e1 := append(&sel.expanded_ranges, Block_Range{block_id = block.id, start = uint(sp.start), end = uint(sp.end)})
	if e1 != .None {
		return resource_from_alloc(e1)
	}
	for w in block.words {
		if word_overlaps_span(w, uint(sp.start), uint(sp.end)) {
			_, e2 := append(&sel.rects, w.rect)
			if e2 != .None {
				return resource_from_alloc(e2)
			}
		}
	}
	_, e3 := append(pieces, block.text[sp.start:sp.end])
	if e3 != .None {
		return resource_from_alloc(e3)
	}
	return .None
}

select_text :: proc(sel: ^Selection_Extracted, lay: Text_Layer, poly: []Norm_Pt) -> Resource_Error {
	alloc := sel.allocator
	pieces := make([dynamic]string, 0, 0, alloc)
	defer delete(pieces)

	for block in lay.blocks {
		spans := make([dynamic]Span, 0, 0, alloc)
		defer delete(spans)
		for w in block.words {
			if !rect_overlaps_polygon(w.rect, poly) {
				continue
			}
			_, e1 := append(&sel.raw_ranges, Block_Range{block_id = block.id, start = w.start, end = w.end})
			if e1 != .None {
				return resource_from_alloc(e1)
			}
			es, ee := expand_sentence(block.text, w.start, w.end)
			_, e2 := append(&spans, Span{es, ee})
			if e2 != .None {
				return resource_from_alloc(e2)
			}
		}
		if len(spans) == 0 {
			continue
		}
		slice.sort_by(spans[:], span_less)
		cur := spans[0]
		for k in 1 ..< len(spans) {
			nx := spans[k]
			if nx.start <= cur.end {
				cur.end = max(cur.end, nx.end)
			} else {
				if r := emit_interval(sel, block, cur, &pieces); r != .None {
					return r
				}
				cur = nx
			}
		}
		if r := emit_interval(sel, block, cur, &pieces); r != .None {
			return r
		}
	}

	// Join with one LF between entries; every sum is checked first.
	total := 0
	for p, i in pieces {
		ok := true
		if i > 0 {
			total, ok = checked_add(total, 1)
			if !ok {
				return .Overflow
			}
		}
		total, ok = checked_add(total, len(p))
		if !ok {
			return .Overflow
		}
	}
	if total > 0 {
		buf, ae := make([]u8, total, alloc)
		if ae != .None {
			return resource_from_alloc(ae)
		}
		at := 0
		for p, i in pieces {
			if i > 0 {
				buf[at] = '\n'
				at += 1
			}
			copy(buf[at:], p)
			at += len(p)
		}
		sel.text = string(buf)
	}
	return .None
}

select_fill :: proc(sel: ^Selection_Extracted, layer: Maybe(Text_Layer), regions: []Image_Region, poly: []Norm_Pt) -> Resource_Error {
	if lay, has := layer.?; has {
		if r := select_text(sel, lay, poly); r != .None {
			return r
		}
	}
	image_hit := false
	for reg in regions {
		if rect_overlaps_polygon(reg.rect, poly) {
			image_hit = true
			_, e := append(&sel.image_regions, reg)
			if e != .None {
				return resource_from_alloc(e)
			}
		}
	}
	if !image_hit {
		if box, has := norm_bounding_box(poly); has && norm_rect_has_area(box) {
			sel.crop_rect = box
		}
	}
	return .None
}

// Select with a lasso polygon. Returns ok == false with res == .None for an invalid polygon
// (no allocation). On a resource failure all partial output is released and res != .None.
// Every accepted polygon returns a selection, possibly empty. Inputs are only borrowed.
select_lasso :: proc(layer: Maybe(Text_Layer), regions: []Image_Region, poly: []Norm_Pt, ctx: Lasso_Ctx, allocator := context.allocator) -> (sel: Selection_Extracted, ok: bool, res: Resource_Error) {
	if !lasso_polygon_valid(poly) {
		return {}, false, .None
	}
	sel = Selection_Extracted {
		allocator       = allocator,
		source_rev      = ctx.source_rev,
		abs_page        = ctx.abs_page,
		embed_id        = ctx.embed_id,
		raw_ranges      = make([dynamic]Block_Range, 0, 0, allocator),
		expanded_ranges = make([dynamic]Block_Range, 0, 0, allocator),
		rects           = make([dynamic]Norm_Rect, 0, 0, allocator),
		image_regions   = make([dynamic]Image_Region, 0, 0, allocator),
	}
	res = select_fill(&sel, layer, regions, poly)
	if res != .None {
		selection_destroy(&sel)
		return {}, false, res
	}
	return sel, true, .None
}
