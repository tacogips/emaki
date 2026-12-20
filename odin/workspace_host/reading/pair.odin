#+build darwin
// Reader and catalog share one PDF cache, source identity and retirement queue.
// The caller owns the source and keeps it live until close returns true.
package reading

import dec "../decision"
import pg "../../page"
import pc "../../pdf_cache"
import rd "../../pdf_reader"
import cv "../../catalog_view"
import gfx "../../../vendor/gekko/gpu"

// Keep the owner at a stable address across close/reopen. The catalog's
// generation and the registry's frame serials must survive both operations.
Pair :: struct {
	self:     ^Pair,
	cache:    pc.Page_Bitmap_Cache,
	registry: rd.Registry,
	reader:   rd.Reader,
	owner:    cv.Owner,
	catalog:  cv.Handle,
}

init :: proc(p: ^Pair, src: pg.Page_Source, device: ^gfx.Device, allocator := context.allocator) -> bool {
	if p == nil || p.self != nil || src.table == nil || pg.page_source_page_count(src) == 0 {return false}
	if pc.cache_init(&p.cache, {max_entries = 64, max_bytes = 128*1024*1024}, device, allocator) != .None {return false}
	if rd.registry_init(&p.registry, &p.cache, {}, allocator) != .None {
		pc.cache_shutdown(&p.cache)
		return false
	}
	if rd.reader_init(&p.reader, &p.cache, &p.registry, src, allocator) != .None {
		rd.registry_destroy(&p.registry)
		pc.cache_shutdown(&p.cache)
		return false
	}
	handle, err := cv.init(&p.owner, &p.registry, src, allocator = allocator)
	if err != .None {
		rd.reader_release(&p.reader)
		rd.registry_destroy(&p.registry)
		pc.cache_shutdown(&p.cache)
		return false
	}
	p.catalog = handle
	p.self = p
	return true
}

// The host focuses the existing Reader only on success. A queued event
// can outlive its catalog even when the next document has the same bytes.
activate :: proc(p: ^Pair, event: cv.Event) -> bool {
	if p == nil || !dec.accept_page(p.self == p, event.kind == .Page_Activated,
		event.owner == p.catalog.owner, p.catalog.generation, event.generation,
		p.reader.source_id, event.source_id, event.page, p.reader.count) {return false}
	return rd.reader_go_to_page(&p.reader, event.page)
}

// Before closing either consumer, require all prepared frames to be aborted
// or finished and all submissions retired on the owning thread.
close :: proc(p: ^Pair) -> bool {
	if p == nil || p.self == nil {return true}
	if p.self != p {return false}
	subs, submitted, prepared := rd.registry_pending(&p.registry)
	if !dec.can_close_pair(subs, submitted, prepared) {return false}
	if !cv.close(p.catalog) {return false}
	rd.reader_release(&p.reader)
	rd.registry_flush(&p.registry)
	rd.registry_destroy(&p.registry)
	pc.cache_shutdown(&p.cache)
	p.catalog = {}
	p.self = nil
	return true
}
