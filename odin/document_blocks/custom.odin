#+build darwin
package document_blocks

// Registered elements. The registry draws; a PDF raster is uploaded once per element and
// size and kept while the element is visible.

import "core:math"
import native "../document_host/native"
import eh "../element_host"
import rich "../rich"
import gpu "../../vendor/gekko/gpu"
import gimg "../../vendor/gekko/images"

@(private)
drop_raster :: proc(b: ^Blocks, i: int) {
	release_texture(b, &b.rasters[i].texture)
	ordered_remove(&b.rasters, i)
}

// Release the rasters of elements that left the view.
@(private)
rasters_leave :: proc(b: ^Blocks, s: ^native.Surface) {
	for i := len(b.rasters) - 1; i >= 0; i -= 1 {
		visible := false
		for raw in s.pub_raw {
			if raw.id == b.rasters[i].id {visible = true}
		}
		if !visible {drop_raster(b, i)}
	}
}

@(private)
unsupported :: proc(b: ^Blocks, request: ^native.Block_Request, label, kind: string) {
	draw_lines(b, request, request.media.slot, {label, kind}, false)
}

@(private)
draw_raster :: proc(b: ^Blocks, request: ^native.Block_Request, r: Raster) {
	if !painters(b, request.renderer) {
		plain(request, request.media.slot)
		return
	}
	media := request.media
	scale := [2]f64{f64(media.pixels.x) / media.logical.x, f64(media.pixels.y) / media.logical.y}
	bounds := gpu.Rect {
		media.slot.x + f64(r.crop_x) / scale.x,
		media.slot.y + f64(r.crop_y) / scale.y,
		f64(r.bm_width) / scale.x,
		f64(r.bm_height) / scale.y,
	}
	draws := [1]gimg.Draw{{texture = r.texture, bounds = bounds, clip = media.clip}}
	if gimg.emit_draws(&b.pixels, request.encoder, request.target, media.logical, draws[:]) != .None {
		plain(request, media.slot)
	}
	gpu.set_clip(request.encoder, media.pixels, media.clip_px)
}

@(private)
draw_custom :: proc(b: ^Blocks, request: ^native.Block_Request, custom: rich.Custom) {
	missing := eh.placeholder_label(.Missing)
	if !b.has_host || len(custom.kind) == 0 || !b.reported {
		unsupported(b, request, missing, custom.kind)
		return
	}
	media := request.media
	width := math.round(media.slot.width * f64(media.pixels.x) / media.logical.x)
	height := math.round(media.slot.height * f64(media.pixels.y) / media.logical.y)
	if width < 1 || height < 1 || width > f64(max(u16)) || height > f64(max(u16)) {
		plain(request, media.slot)
		return
	}
	w, h := u32(width), u32(height)
	for r in b.rasters {
		if r.id == request.id && r.width == w && r.height == h {
			draw_raster(b, request, r)
			return
		}
	}
	ctx := eh.Context{b.host, b.rev, {request.id, custom.kind, custom.payload}}
	result, err := eh.render_element(b.registry, ctx, {width = w, height = h, allocator = b.allocator})
	defer eh.result_destroy(&result)
	switch result.tag {
	case .Empty:
		if err != .None {
			unsupported(b, request, eh.placeholder_label(.Callback), "")
		} else {
			plain(request, media.slot)
		}
	case .Placeholder:
		unsupported(b, request, result.label, result.kind)
	case .Token:
		tokens := b.tokens
		if tokens.draw == nil || !tokens.draw(tokens.user, request, result.token) {
			unsupported(b, request, missing, custom.kind)
		}
		gpu.set_clip(request.encoder, media.pixels, media.clip_px)
	case .Pdf:
		bm := result.pdf.bitmap
		texture, uerr := gimg.upload_rgba8(gpu.borrow_device(request.renderer), int(bm.width), int(bm.height), 4 * int(bm.width), bm.pixels)
		if uerr != .None {
			unsupported(b, request, eh.placeholder_label(.Backend), "")
			return
		}
		b.uploads += 1
		for i := len(b.rasters) - 1; i >= 0; i -= 1 {
			if b.rasters[i].id == request.id {drop_raster(b, i)}
		}
		r := Raster{request.id, w, h, result.pdf.crop.x0, result.pdf.crop.y0, bm.width, bm.height, texture}
		draw_raster(b, request, r)
		if _, aerr := append(&b.rasters, r); aerr != nil {release_texture(b, &r.texture)}
	}
}
