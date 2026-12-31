#+build darwin
package emaki_workspace_host

import "base:runtime"
import "core:strings"

import "../drawing"
import input "../drawing_input"
import "../recovery"
import codec "../rich_codec"

@(private)
Draw_Stamp :: struct {revision: u64, camera: drawing.Canvas_Camera}

@(private)
draw_stamp :: proc(b: ^Pane_Box) -> Draw_Stamp {
	return {drawing.revision(&b.doc), b.doc.camera}
}

@(private)
draw_capture :: proc(b: ^Pane_Box, generation: u64, out: ^recovery.Snapshot, allocator: runtime.Allocator) -> recovery.Capture {
	if !b.draw_ready do return .Later
	doc, err := new(drawing.Canvas_Doc, allocator)
	if err != nil do return .Failed
	copy_err, _ := drawing.canvas_restore(doc, b.doc.id, b.doc.title, b.doc.camera, drawing.shapes(&b.doc), allocator)
	if copy_err != .None {
		free(doc, allocator)
		return .Failed
	}
	// lifetime: the snapshot owns the cloned document until draw_release.
	out^ = {generation = generation, data = doc, encode = draw_encode, release = draw_release}
	return .Ready
}

@(private)
draw_encode :: proc(data: rawptr, allocator: runtime.Allocator) -> (string, bool) {
	doc := (^drawing.Canvas_Doc)(data)
	encoded: codec.Encoded
	defer codec.encoded_destroy(&encoded)
	view := codec.Doc_View{doc_format = "rich", canvases = ([^]drawing.Canvas_Doc)(doc)[:1]}
	if codec.encode(&encoded, view, allocator).code != .None do return "", false
	body, err := strings.clone(codec.json(&encoded), allocator)
	return body, err == nil
}

@(private)
draw_release :: proc(data: rawptr, allocator: runtime.Allocator) {
	doc := (^drawing.Canvas_Doc)(data)
	drawing.canvas_destroy(doc)
	free(doc, allocator)
}

@(private)
draw_restore :: proc(b: ^Pane_Box, row: ^recovery.Record) -> bool {
	if !b.draw_ready || row.marked != "" do return false
	envelope: codec.Doc_Envelope
	defer codec.destroy(&envelope)
	if codec.decode(&envelope, row.committed, b.allocator).code != .None do return false
	view := codec.view(&envelope)
	if len(view.canvases) != 1 || view.text != "" ||
	   len(view.spans) != 0 || len(view.blocks) != 0 || len(view.elements) != 0 {
		return false
	}
	src := &view.canvases[0]
	next: drawing.Canvas_Doc
	defer drawing.canvas_destroy(&next)
	err, _ := drawing.canvas_restore(&next, b.doc.id, b.doc.title, src.camera, drawing.shapes(src), b.allocator)
	if err != .None do return false
	next.tool, next.active_color, next.stroke_width = b.doc.tool, b.doc.active_color, b.doc.stroke_width
	test: input.Controller
	if input.init(&test, &next, b.ctrl.editable, b.allocator) != .None do return false
	input.destroy(&test)

	bounds, counter, editable := b.ctrl.bounds, b.ctrl.counter, b.ctrl.editable
	input.destroy(&b.ctrl)
	drawing.canvas_destroy(&b.doc)
	b.doc = next
	next = {}
	// lifetime: the pane owns the document at a stable address until the controller is destroyed.
	err = input.init(&b.ctrl, &b.doc, editable, b.allocator)
	assert(err == .None)
	b.ctrl.counter = counter
	_ = input.dispatch(&b.ctrl, input.Set_Bounds{bounds})
	return true
}
