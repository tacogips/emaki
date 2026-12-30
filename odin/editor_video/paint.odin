#+build darwin
package editor_video

import gpu "../../vendor/gekko/gpu"
import rp "../rich_paint"

@(private)
Chrome :: struct {
	quads: [16]gpu.Quad,
	count: int,
}

@(private)
add_quad :: proc(batch: ^Chrome, clip, bounds: gpu.Rect, rgba: [4]f32) {
	mask := rp.rect_intersect(bounds, clip)
	if rp.rect_empty(mask) {return}
	batch.quads[batch.count] = {bounds = bounds, clip = mask, rgba = rgba}
	batch.count += 1
}

@(private)
controls :: proc(batch: ^Chrome, req: ^rp.Media_Request, visual: Visual, failed: bool) {
	b := req.slot
	if b.width < 48 || b.height < 32 {return}
	c := req.clip
	y := b.y + b.height - 20
	enabled, pause := transport_enabled(visual)
	add_quad(batch, c, {b.x,y,b.width,20}, {0.09,0.11,0.15,1})
	color := [4]f32{0.40,0.43,0.47,1}
	if enabled {color = {0.96,0.98,1,1}}
	if failed {
		add_quad(batch,c,{b.x+11,y+4,2,7},{1,0.35,0.22,1})
		add_quad(batch,c,{b.x+11,y+13,2,2},{1,0.35,0.22,1})
	} else if pause {
		for k in 0 ..< 2 {add_quad(batch,c,{b.x+8+5*f64(k),y+5,3,10},color)}
	} else {
		for k in 0 ..< 5 {
			add_quad(batch,c,{b.x+8+2*f64(k),y+5+f64(k),2,10-2*f64(k)},color)
		}
	}
	width := b.width-24
	add_quad(batch,c,{b.x+24,y+9,width,2},{0.32,0.35,0.40,1})
	if enabled && visual.duration > 0 && visual.rate > 0 {
		ms := min(u128(visual.position)*1000/u128(visual.rate), u128(visual.duration))
		progress := width*f64(u64(ms))/f64(visual.duration)
		add_quad(batch,c,{b.x+24,y+9,progress,2},{0.2,0.8,1,1})
	}
}

// Called synchronously in the text painter's ordered media pass. The host
// borrows the encoder and the draw for this call only.
@(private)
draw_video :: proc(user: rawptr, enc: ^gpu.Encoder, draw: ^rp.Media_Draw, layout: u64) -> bool {
	h := (^Host)(user)
	if (!available(h) && !capture_callback(h)) || h.closing || h.invalid || draw == nil {return false}
	renderer, req := draw.renderer, &draw.request
	was_busy := h.busy
	h.busy = true
	defer h.busy = was_busy
	visual: Visual
	failed := false
	thumbnail: ^Thumbnail
	resident: ^Resident
	for &s,i in h.residents {
		if s.layout == 0 || s.key.id != req.id {continue}
		if s.layout != layout || s.request != req^ {s.token = {};return true}
		stage(h,i)
		visual, failed, thumbnail = s.visual, s.key.state == .Failed, s.thumbnail
		resident = &s
		break
	}
	batch: Chrome
	add_quad(&batch,req.clip,req.slot,{0.04,0.055,0.08,1})
	gpu.emit_quads(renderer,enc,req.logical,req.pixels,batch.quads[:batch.count],nil)
	pictured := thumbnail != nil
	if thumbnail != nil {
		quads: [32]gpu.Quad
		for first := 0; first < thumbnail.width*thumbnail.height; first += len(quads) {
			n := poster_batch(thumbnail, req, first, &quads)
			gpu.emit_quads(renderer,enc,req.logical,req.pixels,quads[:n],nil)
		}
	} else if resident != nil && visual.stamp.session_id == 0 {
		pictured = draw_poster(h, resident, enc, draw)
	}
	if resident != nil {
		draw_caption(h, resident, enc, draw, pictured || visual.stamp.session_id != 0, failed)
	} else {
		draw_unbound_caption(h, enc, draw, layout)
	}
	batch.count = 0
	controls(&batch, req, visual, failed)
	gpu.emit_quads(renderer,enc,req.logical,req.pixels,batch.quads[:batch.count],nil)
	return gpu.set_clip(enc, req.pixels, req.clip_px)
}
