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
	key: u64,
	active: bool,
	width,height: u32,
	bitmap: page.Rgba_Bitmap,
	texture: ^gpu.Texture,
}

Set :: struct {
	items: [MAX_IMAGES]Item,
	sources: [MAX_IMAGES]int,
	count,cursor: int,
	hits,uploads: u64,
	bytes: u64,
	painter: images.Painter,
	ready: bool,
}

// Nonzero keys identify immutable resources within this Set only. Start a
// fresh set or call clear before assigning keys from a different document.
cached :: proc(s: ^Set, key: u64) -> (id: u64, width,height: u32) {
	if s == nil || key == 0 || s.count >= MAX_IMAGES {return}
	for &item,i in s.items {
		if item.key != key {continue}
		s.hits += 1
		item.active = true
		s.sources[s.count] = i
		s.count += 1
		return u64(s.count),item.width,item.height
	}
	return
}

@(private)
discard :: proc(s: ^Set, item: ^Item) {
	s.bytes -= u64(item.width)*u64(item.height)*4
	gpu.release_texture(&item.texture)
	page.bitmap_destroy(&item.bitmap)
	item^ = {}
}

// Invalidate all slot IDs, keeping keyed bitmaps and textures available.
// No old slot may be encoded after this point.
begin_view :: proc(s: ^Set) {
	for &item in s.items {
		if item.key == 0 && item.width != 0 {discard(s,&item)}
		item.active = false
	}
	s.count = 0
}

// The ring skips every entry pinned by this view. If the worst-case
// thumbnail cannot fit, give the decoder the exact remaining budget.
@(private)
reserve :: proc(s: ^Set) -> int {
	free_index := -1
	for item,i in s.items {
		if item.width == 0 {free_index = i;break}
	}
	for _ in 0..<MAX_IMAGES {
		if free_index >= 0 && MAX_BYTES-s.bytes >= 1120*1120*4 {break}
		i := s.cursor
		s.cursor = (i+1)%MAX_IMAGES
		item := &s.items[i]
		if item.active || item.width == 0 {continue}
		discard(s,item)
		free_index = i
	}
	return free_index
}

add :: proc(s: ^Set, encoded: []byte, key: u64 = 0) -> (id: u64, width,height: u32) {
	if s == nil || s.count >= MAX_IMAGES {return}
	if key != 0 {
		id,width,height = cached(s,key)
		if id != 0 {return}
	}
	index := reserve(s)
	if index < 0 {return}
	bm,ok := page_images.thumbnail(encoded,1120,MAX_BYTES-s.bytes)
	if !ok {return}
	s.sources[s.count] = index
	s.items[index] = {key=key,active=true,bitmap=bm,width=bm.width,height=bm.height}
	s.bytes += u64(len(bm.pixels))
	s.count += 1
	return u64(s.count),bm.width,bm.height
}

// Give a second element its own slot ID without decoding or uploading again.
reuse :: proc(s: ^Set, original: u64) -> (id: u64, width,height: u32) {
	if s == nil || original == 0 || original > u64(s.count) || s.count >= MAX_IMAGES {return}
	index := s.sources[int(original)-1]
	s.sources[s.count] = index
	s.count += 1
	return u64(s.count),s.items[index].width,s.items[index].height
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
	item := &s.items[s.sources[int(req.id)-1]]
	if item.texture == nil {
		bm := &item.bitmap
		tex,err := images.upload_rgba8(device,int(bm.width),int(bm.height),4*int(bm.width),bm.pixels)
		if err != .None {return false}
		item.texture = tex
		s.uploads += 1
		page.bitmap_destroy(bm)
	}
	draws := [1]images.Draw{{texture=item.texture,bounds=fit(req.slot,item.width,item.height),clip=req.clip}}
	return images.emit_draws(&s.painter,enc,req.target,req.logical,draws[:]) == .None
}

// Reset between documents, outside any paint callback. Keep the pipeline
// warm for the next document on the same renderer.
clear :: proc(s: ^Set) {
	for &item in s.items {
		if item.width != 0 {discard(s,&item)}
	}
	s.count,s.cursor = 0,0
}

destroy :: proc(s: ^Set) {
	clear(s)
	if s.ready {images.painter_destroy(&s.painter)}
	s^ = {}
}

// Block slots may span the entire column. Fit to the full slot before
// clipping so scrolling never changes the scale or the image origin.
@(private)
fit :: proc(slot: gpu.Rect, width,height: u32) -> gpu.Rect {
	scale := min(slot.width/f64(width),slot.height/f64(height))
	w,h := f64(width)*scale,f64(height)*scale
	return {slot.x+(slot.width-w)/2,slot.y+(slot.height-h)/2,w,h}
}
