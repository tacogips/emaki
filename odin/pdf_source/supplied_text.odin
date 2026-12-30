#+private
#+build darwin
package pdf_source

import "base:runtime"
import "core:sync"
import "core:unicode/utf8"
import page "../page"

// A true final value means the supplied layer owned the query, even on a miss.
supplied_text :: proc(st: ^State, index: u32, a: runtime.Allocator, region := page.Norm_Rect{}, regional := false) -> (string, bool, page.Resource_Error, bool) {
	sync.mutex_lock(&st.text_mu)
	defer sync.mutex_unlock(&st.text_mu)
	o := supplied_at(st, index)
	if o == nil {return "", false, .None, false}
	buf := make([dynamic]u8, 0, 0, a)
	defer delete(buf)
	for b, i in o.blocks {
		if !regional {
			if i > 0 {
				if _, err := append(&buf, u8('\n')); err != nil {return "", false, page.resource_from_alloc(err), true}
			}
			if err := supplied_append(&buf, b.text); err != .None {return "", false, err, true}
			continue
		}
		if err := supplied_region_block(&buf, b, region); err != .None {return "", false, err, true}
	}
	value := string(buf[:])
	if regional {
		value, _ = trim_with_offset(value)
		if value == "" {return "", false, .None, true}
	}
	out, err := clone_exact(value, a)
	return out, err == .None, err, true
}

supplied_append :: proc(buf: ^[dynamic]u8, value: string) -> page.Resource_Error {
	if len(value) > max(int)-len(buf^) {return .Overflow}
	_, err := append(buf, ..transmute([]u8)value)
	return page.resource_from_alloc(err)
}

supplied_region_block :: proc(buf: ^[dynamic]u8, b: page.Text_Block, region: page.Norm_Rect) -> page.Resource_Error {
	previous := ""
	for i := 0; i < len(b.words); {
		w := b.words[i]
		i += 1
		if !supplied_contains(region, w.rect) {continue}
		end := w.end
		for i < len(b.words) && supplied_contains(region, b.words[i].rect) {
			end = max(end, b.words[i].end)
			i += 1
		}
		part, _ := trim_with_offset(b.text[w.start:end])
		if part == "" {continue}
		if previous == "" && len(buf^) > 0 {
			if err := supplied_append(buf, "\n"); err != .None {return err}
		} else if previous != "" && needs_separator(previous, part) {
			if err := supplied_append(buf, " "); err != .None {return err}
		}
		if err := supplied_append(buf, part); err != .None {return err}
		previous = part
	}
	return .None
}

supplied_contains :: proc(region, word: page.Norm_Rect) -> bool {
	x := int(word.x0) + int(word.x1)
	y := int(word.y0) + int(word.y1)
	return 2*int(region.x0) <= x && x < 2*int(region.x1) &&
	       2*int(region.y0) <= y && y < 2*int(region.y1)
}

supplied_matches :: proc(st: ^State, index: u32, query: string, a: runtime.Allocator) -> ([]page.Norm_Rect, page.Resource_Error, bool) {
	sync.mutex_lock(&st.text_mu)
	defer sync.mutex_unlock(&st.text_mu)
	o := supplied_at(st, index)
	if o == nil {return nil, .None, false}
	boxes := make([dynamic]page.Norm_Rect, 0, 0, a)
	defer delete(boxes)
	for b in o.blocks {
		if len(b.words) == 0 {continue}
		if err := supplied_match_block(b, query, &boxes, a); err != .None {return nil, err, true}
	}
	if len(boxes) == 0 {return nil, .None, true}
	out, err := make([]page.Norm_Rect, len(boxes), a)
	if err != nil {return nil, page.resource_from_alloc(err), true}
	copy(out, boxes[:])
	return out, .None, true
}

supplied_match_block :: proc(b: page.Text_Block, query: string, boxes: ^[dynamic]page.Norm_Rect, a: runtime.Allocator) -> page.Resource_Error {
	n := utf8.rune_count_in_string(b.text)
	if n >= max(int)/size_of(Boundary) {return .Overflow}
	boundaries, err := make([]Boundary, n+1, a)
	if err != nil {return page.resource_from_alloc(err)}
	defer delete(boundaries, a)
	units, at := 0, 0
	for r, i in b.text {
		boundaries[at] = {i, units}
		at += 1
		units += 1 if r <= 0xFFFF else 2
	}
	boundaries[n] = {len(b.text), units}
	matches, res := utf16_match_ranges({b.text, boundaries}, query, a)
	if res != .None {return res}
	defer delete(matches, a)
	first := 0
	for m in matches {
		lo, _ := boundary_of_unit(boundaries, m.start)
		hi, _ := boundary_of_unit(boundaries, m.end)
		from, to := uint(boundaries[lo].byte), uint(boundaries[hi].byte)
		for first < len(b.words) && b.words[first].end <= from {first += 1}
		line, previous: page.Norm_Rect
		have := false
		for w in b.words[first:] {
			if w.start >= to {break}
			if w.end <= from {continue}
			r := w.rect
			if have && supplied_same_line(previous, r) {
				line = {min(line.x0,r.x0), min(line.y0,r.y0), max(line.x1,r.x1), max(line.y1,r.y1)}
			} else {
				if have {
					if _, e := append(boxes, line); e != nil {return page.resource_from_alloc(e)}
				}
				line, have = r, true
			}
			previous = r
		}
		if have {
			if _, e := append(boxes, line); e != nil {return page.resource_from_alloc(e)}
		}
	}
	return .None
}

supplied_same_line :: proc(a, b: page.Norm_Rect) -> bool {
	overlap := int(min(a.y1,b.y1))-int(max(a.y0,b.y0))
	height := int(min(a.y1-a.y0,b.y1-b.y0))
	return b.x0 >= a.x0 && 2*overlap >= height
}
