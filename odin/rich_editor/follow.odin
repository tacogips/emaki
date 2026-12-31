#+build darwin
package rich_editor

import cf "../caret_follow"
import ime "../gekko/ime"
import rl "../rich_layout"

@(private)
host_disposition :: proc(user: rawptr, sequence: u32, committed: bool) {
	// lifetime: run_window_impl pins the host through the last disposition.
	h := (^Host)(user)
	if !committed || h == nil || h.failed || h.frames.closing || .Session not_in h.up {return}
	_ = cf.presented(&h.follow, rawptr(h.native.view))
}

@(private)
edge_caret :: proc(p: ^Panel, byte_offset: uint) -> (rl.Rect, bool) {
	if !p.ready || !is_current(p) {return {}, false}
	origin := window_origin(p)
	clip := p.text_clip
	view := rl.view(&p.plan)
	for &row, i in view.rows {
		// Use the same primary stops and point rounding as ime_bounds_window.
		for stop in row.ime.stops {
			if stop.offset != byte_offset {continue}
			rect := rl.row_ime_rect(view, i)
			caret := ime.Rect{f64(origin.x + f32(stop.x)), f64(origin.y + f32(rect.y)), 0, f64(rect.h)}
			r, ok := cf.clamp_visible(caret, {clip.x, clip.y, clip.width, clip.height})
			return {f32(r.x), f32(r.y), f32(r.w), f32(r.h)}, ok
		}
	}
	return {}, false
}
