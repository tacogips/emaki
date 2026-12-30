#+build darwin
package editor_video

// Posters read from disk. A document path is opened only when media_access accepts it below
// a configured root; a refused or broken poster counts as none. Two residents with one path
// may load it twice.

import ma "../media_access"
import media "../media_layout"
import page "../page"
import rp "../rich_paint"
import rm "../rich_media"
import gpu "../../vendor/gekko/gpu"
import gimg "../../vendor/gekko/images"

@(private)
Poster_State :: enum u8 {None, Loading, Ready}

@(private)
Poster :: struct {
	state:   Poster_State,
	path:    string, // owned by the host allocator
	bitmap:  page.Rgba_Bitmap, // kept so another renderer can upload it again
	texture: ^gpu.Texture,
}

@(private)
poster_open :: proc(h: ^Host, s: ^Resident, src: string) {
	if h.roots.count == 0 {return}
	path, why := ma.check(&h.roots, src, h.allocator)
	if why != .None {return}
	// lifetime: the worker is joined in close, after every resident is Free.
	if !h.loader.open && !rm.open(&h.loader, h.allocator) {
		delete(path, h.allocator)
		return
	}
	s.poster_picture = {state = .Loading, path = path}
}

@(private)
poster_loading :: proc(s: ^Resident) -> bool {
	return s.poster_picture.state == .Loading && (s.key.state == .Live || s.key.state == .Failed)
}

// True when a result arrived, so the slot must be drawn again.
@(private)
poster_poll :: proc(h: ^Host, s: ^Resident) -> bool {
	source := rm.source(&h.loader)
	picture := source.poll(source.user, s.poster_picture.path)
	switch picture.state {
	case .Loading:
		return false
	case .Ready:
		s.poster_picture.bitmap = picture.bitmap
		s.poster_picture.state = .Ready
		s.token = {}
	case .Failed:
		poster_release(h, s)
	}
	return true
}

// Forget the request of a resident that lost its authority.
@(private)
poster_drop :: proc(h: ^Host, s: ^Resident) {
	if s.poster_picture.state != .Loading {return}
	source := rm.source(&h.loader)
	source.drop(source.user, s.poster_picture.path)
	delete(s.poster_picture.path, h.allocator)
	s.poster_picture = {}
}

@(private)
poster_release :: proc(h: ^Host, s: ^Resident) {
	poster_drop(h, s)
	if s.poster_picture.path == "" {return}
	gpu.release_texture(&s.poster_picture.texture)
	page.bitmap_destroy(&s.poster_picture.bitmap)
	delete(s.poster_picture.path, h.allocator)
	s.poster_picture = {}
}

// The loaded poster fitted into the area above the controls.
@(private)
draw_poster :: proc(h: ^Host, s: ^Resident, enc: ^gpu.Encoder, draw: ^rp.Media_Draw) -> bool {
	p := &s.poster_picture
	if p.state != .Ready || !paint_images(h, draw.renderer) {return false}
	if p.texture == nil {
		b := &p.bitmap
		texture, err := gimg.upload_rgba8(gpu.borrow_device(draw.renderer), int(b.width), int(b.height), 4 * int(b.width), b.pixels)
		if err != .None {return false}
		p.texture = texture
	}
	content := content_rect(draw.slot)
	fitted, ok := media.contain({content.x, content.y, content.width, content.height}, p.bitmap.width, p.bitmap.height)
	if !ok {return false}
	clip := rp.rect_intersect(draw.clip, content)
	if rp.rect_empty(clip) {return true}
	draws := [1]gimg.Draw{{texture = p.texture, bounds = {fitted.x, fitted.y, fitted.width, fitted.height}, clip = clip}}
	drawn := gimg.emit_draws(&h.paint.images, enc, draw.target, draw.logical, draws[:]) == .None
	gpu.set_clip(enc, draw.pixels, draw.clip_px)
	return drawn
}

// The slot above the control strip, as poster_batch computes it.
@(private)
content_rect :: proc(slot: gpu.Rect) -> gpu.Rect {
	content := slot
	if content.width >= 48 && content.height >= 32 {content.height -= 20}
	return content
}
