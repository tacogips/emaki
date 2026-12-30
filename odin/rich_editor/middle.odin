#+build darwin
package rich_editor

import d "../drawing"
import rp "../rich_paint"
import ui "../../vendor/gekko/ui"

middle_event :: proc(p: ^Panel, ev: Event, r: ^Result, damage: ^bool) {
	if p.blocks == nil {return}
	if ev.kind == .Middle_Down {
		if p.dragging || p.blocks.gesture.active || !p.vp_valid {return}
		if ensure_layout(p) != .None {return}
		r.handled, damage^, r.err = blocks_press(p, ev.x, ev.y, free = true)
		damage^ |= p.blocks.gesture.active
		return
	}
	if !gesture_live(p) || !p.blocks.gesture.stamp.free {return}
	r.handled = true
	held := p.blocks.gesture.stamp
	if ev.kind == .Middle_Cancel {
		damage^ = blocks_cancel(p)
		return
	}
	block, current := canvas_current(p, held)
	if !current {
		r.handled = false
		damage^ = blocks_cancel(p)
		return
	}
	if ev.kind == .Middle_Drag {
		damage^, r.err = blocks_drag(p, held, ev.x, ev.y)
	} else {
		_, damage^, r.err = blocks_release(p, held, ev.x, ev.y)
	}
	block.saved = block.doc.camera
}

pinch_event :: proc(p: ^Panel, ev: Event, r: ^Result, damage: ^bool) {
	if p.blocks == nil || !p.vp_valid || !finite64(ev.change) || ev.change <= -1 {return}
	if ensure_layout(p) != .None {return}
	req, canvas, hit := canvas_hit(p, ev.x, ev.y)
	if !hit {return}
	body := canvas_layout(req.slot).body
	if !ui.area_contains(rp.rect_intersect(body, req.clip), ev.x, ev.y) {return}
	block := canvas_block(p.blocks, canvas)
	if block == nil {return}
	r.handled = true
	if ev.change == 0 || p.blocks.gesture.active || p.dragging {return}
	before := block.doc.camera
	if d.zoom_at(&block.doc.camera, {f32(ev.x - body.x), f32(ev.y - body.y)}, f32(1 + ev.change)) {
		block.saved = block.doc.camera
		damage^ = block.doc.camera != before
	}
}
