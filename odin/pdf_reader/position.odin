#+build darwin
package pdf_reader

import "core:math"
import vp "../pdf_viewport"

// A borrowed reader's logical position. The host must verify the source
// identity separately before applying this value to another reader.
Position :: struct {
	page, zoom: u32,
	offset: f32,
}

reader_position :: proc(r: ^Reader) -> (Position, bool) {
	if check_live(r) != .None || !in_range(r.cur,r.lo,r.hi) {return {},false}
	top := slot_start(&r.hmap,r.cur)
	return {r.cur,r.zoom,max(f32(0),r.scroll_y-top)},true
}

// Apply after the host has chosen the destination zoom and viewport.
// Like reader_go_to_page this is silent and does not take a cache lease.
reader_restore_position :: proc(r: ^Reader, pos: Position) -> Error {
	if e := check_live(r); e != .None {return e}
	if !in_range(pos.page,r.lo,r.hi) || vp.clamp_zoom(pos.zoom) != pos.zoom ||
	   !finite(pos.offset) || pos.offset < 0 || r.drag.active {return .Bad_Input}
	top := slot_start(&r.hmap,pos.page)
	next := slot_start(&r.hmap,pos.page+1)
	if !(top < next) {return .Bad_Geometry}
	end := next if r.layout == .Single else slot_start(&r.hmap,r.hi)
	limit := end - (r.bounds.height if r.has_bounds else 0)
	// Scale only the offset, not the fixed gaps of the preceding pages.
	candidate := f32(f64(top) + f64(pos.offset)*f64(r.zoom)/f64(pos.zoom))
	if !finite(candidate) {return .Bad_Geometry}
	last := math.nextafter(next,top)
	r.scroll_y = max(top,min(last,min(limit,candidate)))
	r.cur = pos.page
	r.dirty = true
	return .None
}
