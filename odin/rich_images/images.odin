#+build darwin
package rich_images

// One serial owner, one document and one renderer. Prepare pixels before
// layout. Upload each visible bitmap once on the window's retained command
// buffer. No archive, file or decoder is touched from the paint callback.
import "../page"
import "../page_images"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"
import images "../../vendor/gekko/images"

MAX_IMAGES :: 64
MAX_BYTES :: 64 << 20

@(private)
Item :: struct {
	bitmap: page.Rgba_Bitmap,
	texture: ^gpu.Texture,
}

Set :: struct {
	items: [MAX_IMAGES]Item,
	count: int,
	bytes: u64,
	painter: images.Painter,
	ready: bool,
}

add :: proc(s: ^Set, encoded: []byte) -> (id: u64, width,height: u32) {
	if s == nil || s.count >= MAX_IMAGES || s.bytes >= MAX_BYTES {return}
	bm,ok := page_images.thumbnail(encoded,1120,MAX_BYTES-s.bytes)
	if !ok {return}
	s.items[s.count].bitmap = bm
	s.bytes += u64(len(bm.pixels))
	s.count += 1
	return u64(s.count),bm.width,bm.height
}

provider :: proc(s: ^Set) -> rp.Media_Provider {
	return {user=s,draw=draw}
}

@(private)
draw :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Request) -> bool {
	s := (^Set)(user)
	if s == nil || req == nil || req.id == 0 || req.id > u64(s.count) {return false}
	device := gpu.borrow_device(req.renderer)
	if !s.ready {
		p,err := images.painter_create(device)
		if err != .None {return false}
		s.painter,s.ready = p,true
	}
	item := &s.items[int(req.id)-1]
	if item.texture == nil {
		bm := &item.bitmap
		tex,err := images.upload_rgba8(device,int(bm.width),int(bm.height),4*int(bm.width),bm.pixels)
		if err != .None {return false}
		item.texture = tex
		page.bitmap_destroy(bm)
	}
	draws := [1]images.Draw{{texture=item.texture,bounds=req.slot,clip=req.clip}}
	return images.emit_draws(&s.painter,enc,req.target,req.logical,draws[:]) == .None
}

// Reset between documents, outside any paint callback. Keep the pipeline
// warm for the next document on the same renderer.
clear :: proc(s: ^Set) {
	for &item in s.items[:s.count] {
		gpu.release_texture(&item.texture)
		page.bitmap_destroy(&item.bitmap)
	}
	s.count,s.bytes = 0,0
}

destroy :: proc(s: ^Set) {
	clear(s)
	if s.ready {images.painter_destroy(&s.painter)}
	s^ = {}
}
