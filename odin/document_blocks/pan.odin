#+build darwin
package document_blocks

import "core:math"
import d "../drawing"
import native "../document_host/native"
import dh "../document_host"
import rich "../rich"
import gpu "../../vendor/gekko/gpu"

@(private)
Canvas_Pan :: struct {
	// lifetime: the Surface borrows Blocks and clears this capture before detaching.
	surface: ^native.Surface,
	element, canvas: u64,
	x, y: f64,
}

@(private)
canvas_at :: proc(b: ^Blocks, s: ^native.Surface, x, y: f64) -> (element: u64, canvas: rich.Canvas, body: gpu.Rect, ok: bool) {
	el, slot, _, hit := media_at(b, s, x, y)
	if !hit || y < slot.y + CANVAS_BAR {return}
	canvas, ok = el.media.(rich.Canvas)
	if !ok {return}
	return el.id, canvas, {slot.x, slot.y + CANVAS_BAR, slot.width, slot.height - CANVAS_BAR}, true
}

@(private)
hook_pan :: proc(user: rawptr, s: ^native.Surface, phase: native.Block_Pan, x, y: f64) -> bool {
	// lifetime: Surface holds this Blocks borrow until hook_detach.
	b := (^Blocks)(user)
	if b == nil || b.self != b || b.surface != s {return false}
	if phase == .End || phase == .Cancel {
		held := b.pan.surface == s
		b.pan = {}
		return held
	}
	if phase == .Begin {
		if b.pan.surface != nil || s.has_anchor {return false}
		element, canvas, _, ok := canvas_at(b, s, x, y)
		if !ok || canvas_for(b, canvas.canvas_id, canvas.title) == nil {return false}
		b.pan = {s, element, canvas.canvas_id, x, y}
		return true
	}
	held := b.pan
	if held.surface != s {return false}
	snap, live := dh.snapshot(s.host)
	elements, ready := dh.rich_elements(s.host)
	el, present := element_of(elements, held.element)
	canvas, is_canvas := el.media.(rich.Canvas)
	if !live || snap.source_epoch != b.epoch || !ready || !present || !is_canvas || canvas.canvas_id != held.canvas {
		b.pan = {}
		return false
	}
	doc := canvas_for(b, canvas.canvas_id, canvas.title)
	if doc == nil || doc.camera.zoom <= 0 {return false}
	pan_x := f64(doc.camera.pan_x) - (x - held.x) / f64(doc.camera.zoom)
	pan_y := f64(doc.camera.pan_y) - (y - held.y) / f64(doc.camera.zoom)
	if !(abs(pan_x) <= f64(math.F32_MAX) && abs(pan_y) <= f64(math.F32_MAX)) {return false}
	doc.camera.pan_x, doc.camera.pan_y = f32(pan_x), f32(pan_y)
	b.pan.x, b.pan.y = x, y
	return true
}

@(private)
hook_pinch :: proc(user: rawptr, s: ^native.Surface, x, y, change: f64) -> bool {
	// lifetime: Surface holds this Blocks borrow until hook_detach.
	b := (^Blocks)(user)
	_, canvas, body, ok := canvas_at(b, s, x, y)
	if !ok || b.pan.surface != nil || s.has_anchor {return false}
	doc := canvas_for(b, canvas.canvas_id, canvas.title)
	return doc != nil && d.zoom_at(&doc.camera, {f32(x - body.x), f32(y - body.y)}, f32(1 + change))
}
