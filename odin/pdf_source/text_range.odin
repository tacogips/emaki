#+private
#+build darwin
package pdf_source

import "base:runtime"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import "core:unicode"
import "core:unicode/utf8"
import page "../page"

column_gap :: proc(prev, next: Bounds) -> bool {
	return same_row(prev, next) && next.x0 - prev.x1 > max(bounds_height(prev), bounds_height(next))
}

Marker :: struct {
	// lifetime: the source owns pg under kit_mu and the range call's autorelease pool.
	pg: ^PDFPage,
	info: Page_Info,
	// lifetime: range_boxes owns the decoded text and its boundary map until marking ends.
	d: Decoded,
	units: int,
	// lifetime: the caller owns out and cancel through return.
	out: []page.Norm_Rect,
	cancel: ^page.Cancel_Token,
	count: int,
	status: page.Boxes_Status,
}

marker_put :: proc(m: ^Marker, r: Rect) -> bool {
	rect, visible := fragment_norm(m.info, r)
	if !visible do return true
	if m.count == len(m.out) {
		m.status = .More
		return false
	}
	m.out[m.count] = rect
	m.count += 1
	return true
}

// Borrowed until the current autorelease pool drains. All marker selections use this path.
marker_select :: proc(m: ^Marker, lo, hi: int) -> ^PDFSelection {
	if hooks.range_step != nil do hooks.range_step()
	if cancelled(m.cancel) {
		m.status = .Cancelled
		return nil
	}
	a, aok := boundary_of_byte(m.d.boundaries, lo)
	b, bok := boundary_of_byte(m.d.boundaries, hi)
	if !aok || !bok do return nil
	start, end := m.d.boundaries[a].unit, m.d.boundaries[b].unit
	if start < 0 || end <= start || end > m.units do return nil
	return kit_page_selection_range(m.pg, NS.Range{NS.UInteger(start), NS.UInteger(end - start)})
}

mark_bounds :: proc(m: ^Marker, b: Bounds) -> bool {
	return marker_put(m, {Point{b.x0, b.y0}, Size{b.x1-b.x0, b.y1-b.y0}})
}

// Return the next ink word in one clipped line, in byte coordinates.
line_word :: proc(text: string, pos: ^int, end: int) -> (lo, hi: int) {
	for pos^ < end {
		r, width := utf8.decode_rune_in_string(text[pos^:end])
		if !unicode.is_space(r) do break
		pos^ += width
	}
	lo = pos^
	for pos^ < end {
		r, width := utf8.decode_rune_in_string(text[pos^:end])
		if unicode.is_space(r) do break
		pos^ += width
	}
	return lo, pos^
}

// Clip reported ranges (PDFKit can expand them at ligatures) and group word bounds
// only if they expose a gutter. For ordinary lines preserve PDFKit's line bounds.
mark_line :: proc(m: ^Marker, line: ^PDFSelection, start, end: int) -> bool {
	lo, hi := end, start
	for k in 0 ..< kit_selection_range_count(line, m.pg) {
		r := kit_selection_range(line, k, m.pg)
		if r.length == 0 || r.location >= NS.UInteger(end) do continue
		stop := int(r.location) + int(min(r.length, NS.UInteger(end) - r.location))
		a := max(start, int(r.location))
		if a < stop do lo, hi = min(lo, a), max(hi, stop)
	}
	if lo >= hi do return true

	raw := kit_selection_bounds(line, m.pg)
	a, aok := boundary_of_unit(m.d.boundaries, lo)
	b, bok := boundary_of_unit(m.d.boundaries, hi)
	if !aok || !bok do return marker_put(m, raw)
	pos, byte_end := m.d.boundaries[a].byte, m.d.boundaries[b].byte
	word_lo, word_hi := line_word(m.d.text, &pos, byte_end)
	probe := pos
	next_lo, next_hi := line_word(m.d.text, &probe, byte_end)
	if word_lo == word_hi do return true
	if next_lo == next_hi do return marker_put(m, raw)

	group, prev: Bounds
	have, split := false, false
	for word_lo < word_hi {
		{
			NS.scoped_autoreleasepool()
			word := marker_select(m, word_lo, word_hi)
			if m.status == .Cancelled do return false
			if word != nil {
				r := kit_selection_bounds(word, m.pg)
				x, y := r.origin.x, r.origin.y
				box := Bounds{x, y, x + r.size.width, y + r.size.height}
				if finite(box.x0) && finite(box.y0) && finite(box.x1) && finite(box.y1) &&
				   box.x0 < box.x1 && box.y0 < box.y1 {
					if !have {
						have = true
						group = box
					} else if column_gap(prev, box) {
						if !mark_bounds(m, group) do return false
						split = true
						group = box
					} else {
						group = bounds_union(group, box)
					}
					prev = box
				}
			}
		}
		word_lo, word_hi = line_word(m.d.text, &pos, byte_end)
	}
	if split do return mark_bounds(m, group)
	return marker_put(m, raw)
}

mark_interval :: proc(m: ^Marker, lo, hi: int) -> bool {
	NS.scoped_autoreleasepool()
	sel := marker_select(m, lo, hi)
	if sel == nil do return m.status != .Cancelled
	a, _ := boundary_of_byte(m.d.boundaries, lo)
	b, _ := boundary_of_byte(m.d.boundaries, hi)
	start, end := m.d.boundaries[a].unit, m.d.boundaries[b].unit
	lines := kit_selection_lines(sel)
	if lines == nil do return true
	for i in 0 ..< ns_array_count(lines) {
		line := ns_array_at(lines, i)
		if line != nil && !mark_line(m, line, start, end) do return false
	}
	return true
}

Part_Iterator :: struct {
	// lifetime: the range call owns the run array and decoded text.
	runs: []Run,
	text: string,
	next: int, // -1 for end, -2 for the entire page
}

part_next :: proc(it: ^Part_Iterator) -> (lo, hi: int, present: bool) {
	switch it.next {
	case -1:
		return 0, 0, false
	case -2:
		it.next = -1
		return 0, len(it.text), true
	case:
		r := it.runs[it.next]
		it.next = r.next
		return r.start, r.end, true
	}
}

range_joinable :: proc(text: string, end, start: int) -> bool {
	if end > start do return false
	for r in text[end:start] {
		if r == '\n' || r == '\r' || !unicode.is_space(r) do return false
	}
	return true
}

// Returns More or Cancelled through the marker when a selection stops the walk.
mark_parts :: proc(m: ^Marker, parts: Part_Iterator, first, last: int) {
	it := parts
	before, pending_lo, pending_hi := 0, 0, 0
	for lo, hi, has := part_next(&it); has; lo, hi, has = part_next(&it) {
		a, b, after := page.ink_cut(it.text[lo:hi], before, first, last)
		before = after
		if a == b do continue
		start, end := lo + a, lo + b
		if pending_lo == pending_hi {
			pending_lo, pending_hi = start, end
		} else if range_joinable(it.text, pending_hi, start) {
			pending_hi = end
		} else {
			if !mark_interval(m, pending_lo, pending_hi) do return
			pending_lo, pending_hi = start, end
		}
	}
	if pending_lo < pending_hi do mark_interval(m, pending_lo, pending_hi)
}

supplied_range :: proc(st: ^State, index: u32, place: page.Text_Place, out: []page.Norm_Rect,
	cancel: ^page.Cancel_Token) -> (int, page.Boxes_Status, bool) {
	sync.mutex_lock(&st.text_mu)
	defer sync.mutex_unlock(&st.text_mu)
	if cancelled(cancel) do return 0, .Cancelled, true
	owner := supplied_at(st, index)
	if owner == nil do return 0, .Unsupported, false
	meta := st.pages[index].meta
	count, status := page.layer_text_boxes({blocks = owner.blocks}, place, {meta.width, meta.height}, out, cancel)
	return count, status, true
}

range_boxes :: proc(st: ^State, index: u32, place: page.Text_Place, out: []page.Norm_Rect,
	cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (int, page.Boxes_Status, page.Resource_Error) {
	if cancelled(cancel) do return 0, .Cancelled, .None
	first, last, valid := page.text_ink_range(place)
	if valid != .Ok do return 0, valid, .None
	if int(index) >= len(st.pages) do return 0, .Bad_Page, .None
	if count, status, supplied := supplied_range(st, index, place, out, cancel); supplied {
		return count, status, .None
	}

	NS.scoped_autoreleasepool()
	if hooks.range_before_lock != nil do sync.wait_group_done(hooks.range_before_lock)
	sync.mutex_lock(&st.kit_mu)
	defer sync.mutex_unlock(&st.kit_mu)
	if cancelled(cancel) do return 0, .Cancelled, .None
	pg := kit_page_locked(st, index)
	if pg == nil do return 0, .No_Text, .None
	d, units, has, res := ns_decode(kit_page_string(pg), allocator)
	if res != .None do return 0, .Unsupported, res
	if !has do return 0, .No_Text, .None
	defer delete(units, allocator)
	defer decoded_destroy(&d, allocator)
	if !page.ink_left(d.text) do return 0, .No_Text, .None

	info := st.pages[index]
	parts: Layer_Parts
	defer layer_parts_destroy(&parts)
	it := Part_Iterator{text = d.text, next = -2}
	if place.of == .Block {
		stopped: bool
		err: page.Resource_Error
		parts, stopped, err = layer_parts(pg, info, d, units, cancel, allocator)
		if err != .None do return 0, .Unsupported, err
		if stopped || cancelled(cancel) do return 0, .Cancelled, .None
		if uint(place.block) >= uint(len(parts.paras)) do return 0, .Text_Differs, .None
		it.runs, it.next = parts.runs[:], parts.paras[place.block].head
	}

	rest := place.text
	walk := it
	for lo, hi, has_part := part_next(&walk); has_part; lo, hi, has_part = part_next(&walk) {
		if cancelled(cancel) do return 0, .Cancelled, .None
		if !page.ink_take(&rest, d.text[lo:hi]) do return 0, .Text_Differs, .None
	}
	if page.ink_left(rest) do return 0, .Text_Differs, .None
	if cancelled(cancel) do return 0, .Cancelled, .None
	if !info.usable do return 0, .No_Boxes, .None

	m := Marker{pg = pg, info = info, d = d, units = len(units), out = out, cancel = cancel}
	mark_parts(&m, it, first, last)
	if m.status == .Cancelled || cancelled(cancel) do return 0, .Cancelled, .None
	if m.status == .More do return m.count, .More, .None
	return m.count, .No_Boxes if m.count == 0 else .Ok, .None
}
