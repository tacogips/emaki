#+build darwin
package document_blocks

// Pictures and posters. A document string reaches the loader only as the path
// media_access accepted, and a failure is sticky until the document is replaced.

import ma "../media_access"
import page "../page"
import ri "../rich_images"
import rm "../rich_media"

@(private)
Bitmap :: page.Rgba_Bitmap

@(private)
source_of :: proc(b: ^Blocks, src: string) -> ^Source {
	for x in b.sources {
		if x.src == src {return x}
	}
	return nil
}

// Called once per visible element inside one ri view. Nil: no memory, retried next view.
@(private)
source_use :: proc(b: ^Blocks, src: string) {
	x := source_of(b, src)
	if x == nil {
		fresh, err := new(Source, b.allocator)
		if err != nil {return}
		copied, ok := clone(b, src)
		if !ok {
			free(fresh, b.allocator)
			return
		}
		path, why := ma.check(&b.roots, src, b.allocator)
		if why == .Out_Of_Memory {
			delete(copied, b.allocator)
			free(fresh, b.allocator)
			return
		}
		b.keys += 1
		fresh^ = {src = copied, path = path, key = b.keys, refusal = why}
		if _, aerr := append(&b.sources, fresh); aerr != nil {
			source_free(b, fresh)
			return
		}
		x = fresh
	}
	if x.seen {return} // a second element shares the slot of this view
	x.seen = true
	if x.refusal != .None || x.reason != .None {return}
	if id, _, _ := ri.cached(&b.images, x.key); id != 0 {
		x.slot = id
		return
	}
	if b.images.count >= ri.MAX_IMAGES {return}
	if !x.ready {source_poll(b, x)}
	if !x.ready {return}
	id, ok := ri.adopt(&b.images, &x.bitmap, x.key)
	if !ok {
		page.bitmap_destroy(&x.bitmap)
		x.reason = .Limit
	}
	x.ready = false
	x.slot = id
}

@(private)
source_poll :: proc(b: ^Blocks, x: ^Source) {
	loader := rm.source(&b.loader)
	picture := loader.poll(loader.user, x.path)
	switch picture.state {
	case .Loading:
		x.requested = true
	case .Ready:
		x.bitmap, x.ready, x.requested = picture.bitmap, true, false
	case .Failed:
		x.reason, x.requested = picture.reason, false
	}
}

// Forget the work nobody wants: requests and undelivered bitmaps of sources out of view.
@(private)
sources_leave :: proc(b: ^Blocks) {
	for x in b.sources {
		if x.seen {continue}
		source_stop(b, x)
	}
}

@(private)
source_stop :: proc(b: ^Blocks, x: ^Source) {
	if x.requested {
		loader := rm.source(&b.loader)
		loader.drop(loader.user, x.path)
		x.requested = false
	}
	if x.ready {
		page.bitmap_destroy(&x.bitmap)
		x.ready = false
	}
}

@(private)
source_free :: proc(b: ^Blocks, x: ^Source) {
	source_stop(b, x)
	delete(x.src, b.allocator)
	delete(x.path, b.allocator)
	free(x, b.allocator)
}
