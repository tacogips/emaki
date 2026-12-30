#+build darwin
package document_host_native

import dh ".."
import "../../document"
import gpu "../../../vendor/gekko/gpu"

@(private)
picked_range :: proc(s: ^Surface, i: int, stream: bool, body_size: uint) -> (document.Range, bool) {
	part := s.picked.ranges[i]
	li := uint(part.id)
	if stream {
		first, _, ok := dh.entry_extent(s.host, part.id)
		if !ok {return {}, false}
		li = first
	}
	line, ok := dh.line(s.host, li)
	if !ok || line.range.from > body_size {return {}, false}
	limit := body_size - line.range.from if stream else line.range.to - line.range.from
	if part.from >= part.to || part.to > limit {return {}, false}
	return {line.range.from + part.from, line.range.from + part.to}, true
}

@(private)
action_selection_end :: proc(s: ^Surface) -> (uint, bool) {
	if len(s.picked.text) != 0 {
		snap, ok := dh.snapshot(s.host)
		body, have := dh.text(s.host)
		if !ok || !have || len(s.picked.ranges) == 0 {return 0, false}
		end: uint
		for _, i in s.picked.ranges {
			part, found := picked_range(s, i, snap.kind == .Stream || snap.kind == .Entries, uint(len(body)))
			if !found {return 0, false}
			end = max(end, part.to)
		}
		return end, true
	}
	sel, ok := dh.selection_bytes(s.host)
	return sel.head, ok && sel.anchor != sel.head
}

@(private)
surface_action_prepare :: proc(s: ^Surface, pane: gpu.Rect) {
	snap, ok := dh.snapshot(s.host)
	if !ok || snap.stroke.phase != .Idle || s.has_anchor || pane.height < 24 {return}
	end, selected := action_selection_end(s)
	if !selected {return}
	x, top, _, bottom, _, visible := surface_bounds16(s, {location = byte_to_units16(s.host, end)})
	if !visible || bottom <= 0 || top >= f64(s.height) {return}
	ink := surface_ink(s)
	sprite := overlay_sprite(s, s.action_label, ink.action_text)
	if sprite == nil {return}
	w := f64(sprite.sprite.width)/f64(s.scale) + 16
	if w > pane.width {return}
	origin := s.overlay_frame.origin
	y := bottom + origin.y + 4
	if y + 24 > pane.y + pane.height {y = top + origin.y - 28}
	r := gpu.Rect{clamp(x + origin.x, pane.x, pane.x + pane.width - w),
	              clamp(y, pane.y, pane.y + pane.height - 24), w, 24}
	s.action_draw = {sprite = &sprite.sprite, baseline = {r.x + 8, r.y + 17}, clip = r}
	s.action_rect, s.action_stamp = r, s.stamp
}

@(private)
action_contains :: proc(s: ^Surface, x, y: f64) -> bool {
	if !s.has_stamp || s.action_stamp != s.stamp || !rect_has(s.action_rect, x, y) {return false}
	_, current := dh.frame(s.host, s.stamp)
	return current
}

@(private)
viewer_receive_selection :: proc(a: ^Viewer) -> bool {
	action := a.options.action
	if action.receive == nil || a.acting {return false}
	s := &a.act.s
	body, ok := dh.text(s.host)
	if !ok {return false}
	out := Selected{in_source = surface_markup(s) == nil}
	single: [1]document.Range
	if s.picked.text != "" {
		snap, live := dh.snapshot(s.host)
		if !live || len(s.picked.ranges) == 0 {return false}
		out.picked, out.text = true, s.picked.text
		ranges, err := make([]document.Range, len(s.picked.ranges), context.temp_allocator)
		if err != nil {return false}
		for &r, i in ranges {
			converted, found := picked_range(s, i, snap.kind == .Stream || snap.kind == .Entries, uint(len(body)))
			if !found {return false}
			r = converted
		}
		out.ranges = ranges
	} else {
		sel, live := dh.selection_bytes(s.host)
		lo, hi := min(sel.anchor, sel.head), max(sel.anchor, sel.head)
		if !live || lo == hi || hi > uint(len(body)) {return false}
		single[0] = {lo, hi}
		out.text, out.ranges = body[lo:hi], single[:]
	}
	a.acting = true
	viewer_work(a, true)
	defer {
		viewer_work(a, false)
		a.acting = false
	}
	action.receive(action.user, out)
	return true
}
