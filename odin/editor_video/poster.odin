#+build darwin
package editor_video

import gpu "../../vendor/gekko/gpu"
import rp "../rich_paint"

// Immutable, precomputed RGBA cells. The caller keeps the entries, paths and
// images alive and unchanged until the host has closed. No GPU object is held.
Thumbnail :: struct {
	width, height: int,
	cells: [32*32][4]u8,
}
Preloaded_Poster :: struct { path: string, image: ^Thumbnail }

@(private)
valid_posters :: proc(entries: []Preloaded_Poster) -> bool {
	if len(entries) > 64 {return false}
	for e, i in entries {
		if len(e.path) == 0 || e.image == nil || e.image.width < 1 || e.image.width > 32 ||
		   e.image.height < 1 || e.image.height > 32 {return false}
		for prev in entries[:i] {if prev.path == e.path {return false}}
	}
	return true
}

// Fill a bounded batch in row-major order. Quad bytes are copied by Gekko
// during encoding; neither this stack storage nor the thumbnail is GPU-pinned.
@(private)
poster_batch :: proc(image: ^Thumbnail, req: ^rp.Media_Request, first: int, batch: ^[32]gpu.Quad) -> int {
	if image == nil {return 0}
	content := req.slot
	if content.width >= 48 && content.height >= 32 {content.height -= 20}
	count := 0
	for i := first; i < min(first+len(batch), image.width*image.height); i += 1 {
		x, y := i % image.width, i / image.width
		r := gpu.Rect{content.x + content.width*f64(x)/f64(image.width),
		              content.y + content.height*f64(y)/f64(image.height),
		              content.width/f64(image.width), content.height/f64(image.height)}
		clip := rp.rect_intersect(req.clip, r)
		if rp.rect_empty(clip) {continue}
		c := image.cells[i]
		batch[count] = {bounds = r, clip = clip, rgba = {f32(c[0])/255, f32(c[1])/255, f32(c[2])/255, f32(c[3])/255}}
		count += 1
	}
	return count
}
