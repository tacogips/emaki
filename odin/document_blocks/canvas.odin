#+build darwin
package document_blocks

// Read-only canvases, painted from the copies Blocks owns. The camera belongs to Blocks;
// the caller's document is never written.

import native "../document_host/native"
import d "../drawing"
import dv "../drawing_view"
import rich "../rich"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"

@(private)
BAR_COLOR :: rp.Color{0.86, 0.87, 0.89, 1}
@(private)
PAPER_COLOR :: rp.Color{1, 1, 1, 1}

// The copy with this id, else an empty one with the element title. Nil: no memory.
@(private)
canvas_for :: proc(b: ^Blocks, id: u64, title: string) -> ^d.Canvas_Doc {
	for c in b.current {
		if c.id == id {return c}
	}
	c, err := new(d.Canvas_Doc, b.allocator)
	if err != nil {return nil}
	if d.canvas_init(c, id, title, b.allocator) != .None {
		free(c, b.allocator)
		return nil
	}
	if _, aerr := append(&b.current, c); aerr != nil {
		d.canvas_destroy(c)
		free(c, b.allocator)
		return nil
	}
	return c
}

@(private)
draw_canvas :: proc(b: ^Blocks, request: ^native.Block_Request, canvas: rich.Canvas) {
	slot := request.media.slot
	bar := gpu.Rect{slot.x, slot.y, slot.width, min(CANVAS_BAR, slot.height)}
	body := gpu.Rect{slot.x, slot.y + bar.height, slot.width, slot.height - bar.height}
	native.emit_block_quad(request, rp.rect_intersect(body, request.media.clip), PAPER_COLOR)
	doc := canvas_for(b, canvas.canvas_id, canvas.title)
	clip := rp.rect_intersect(body, request.media.clip)
	if doc != nil && !rp.rect_empty(clip) && painters(b, request.renderer) {
		x, err := new(Drawing, b.allocator)
		if err == nil {
			if _, aerr := append(&b.drawings, x); aerr != nil {
				free(x, b.allocator)
			} else {
				input := dv.Prepare_Input {
					doc      = doc,
					camera   = doc.camera,
					viewport = body,
					clip     = clip,
					target   = {request.media.logical, request.media.pixels},
				}
				p := dv.Painters{request.renderer, &b.paths, &b.text}
				if dv.frame_prepare(&x.frame, p, input, b.allocator) == .None {
					// The submission is recorded even on a late failure.
					x.submission, _ = dv.frame_encode(&x.frame, request.encoder, request.target, input.target)
				}
				gpu.set_clip(request.encoder, request.media.pixels, request.media.clip_px)
			}
		}
	}
	draw_bar(b, request, bar)
}

@(private)
draw_bar :: proc(b: ^Blocks, request: ^native.Block_Request, bar: gpu.Rect) {
	quad :: proc(request: ^native.Block_Request, r: gpu.Rect, color: rp.Color) {
		native.emit_block_quad(request, rp.rect_intersect(r, request.media.clip), color)
	}
	quad(request, bar, BAR_COLOR)
	minus := bar.x + bar.width - 2 * CANVAS_BAR
	plus := bar.x + bar.width - CANVAS_BAR
	quad(request, {minus + 7, bar.y + 11, 10, 2}, LABEL_COLOR)
	quad(request, {plus + 7, bar.y + 11, 10, 2}, LABEL_COLOR)
	quad(request, {plus + 11, bar.y + 7, 2, 10}, LABEL_COLOR)
}
