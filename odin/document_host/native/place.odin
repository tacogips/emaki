#+build darwin
package document_host_native

import "core:math"
import dh ".."
import rl "../../rich_layout"

// The first byte of the top wrapped row in the shown text, and the number
// of points of that row above the document viewport.
Place :: struct {byte: uint, offset: f32}

@(private)
place_valid :: proc(p: Place) -> bool {
	return p.offset >= 0 && !math.is_inf(p.offset)
}

@(private)
place_ready :: proc(s: ^Surface) -> bool {
	if s == nil || !s.prepared || !s.has_stamp || len(s.layout.tops) == 0 {return false}
	_, current := dh.frame(s.host, s.stamp)
	return current
}

surface_place :: proc(s: ^Surface) -> (Place, bool) {
	if !place_ready(s) {return {}, false}
	scroll, ok := dh.scroll_top(s.host)
	if !ok {return {}, false}
	lo, hi := 0, len(s.layout.tops)
	for lo < hi {
		mid := lo + (hi - lo)/2
		if f32(s.layout.tops[mid]) <= scroll {lo = mid + 1}
		else {hi = mid}
	}
	i := max(0, lo - 1)
	line, found := dh.line(s.host, uint(i))
	view := rl.view(&s.layout.plans[i])
	rows := view.rows
	if !found || len(rows) == 0 {return {}, false}
	top := s.layout.tops[i]
	index := 0
	for next in 1 ..< len(rows) {
		if f32(top + f64(rl.row_top(view, next))) > scroll {break}
		index = next
	}
	return {line.range.from + rows[index].visual.bytes.from, max(0, scroll - f32(top + f64(rl.row_top(view, index))))}, true
}

surface_go :: proc(s: ^Surface, p: Place) -> bool {
	if !place_ready(s) || !place_valid(p) {return false}
	lo, hi := 0, len(s.layout.plans)
	for lo < hi {
		mid := lo + (hi - lo)/2
		line, ok := dh.line(s.host, uint(mid))
		if !ok {return false}
		if line.range.from <= p.byte {lo = mid + 1}
		else {hi = mid}
	}
	i := max(0, lo - 1)
	line, found := dh.line(s.host, uint(i))
	view := rl.view(&s.layout.plans[i])
	rows := view.rows
	if !found || len(rows) == 0 {return false}
	base := s.layout.tops[i]
	start := base + f64(rl.row_top(view, 0))
	limit := math.INF_F64
	if i + 1 < len(s.layout.tops) {limit = s.layout.tops[i + 1]}
	byte := min(p.byte, line.range.to) - line.range.from
	for index in 1 ..< len(rows) {
		top := base + f64(rl.row_top(view, index))
		if rows[index].visual.bytes.from > byte {limit = top; break}
		start = top
	}
	y := min(start + f64(p.offset), max(start, limit - 1))
	y = min(y, f64(max(f32)))
	if dh.scroll_to(s.host, f32(y)) != .None {return false}
	_, err := surface_prepare_published(s)
	return err == .None
}
