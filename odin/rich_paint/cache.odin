#+build darwin
package rich_paint

// Region cache over the atlas pages (atlas.odin). One entry is one glyph or label raster
// at one device scale, pen phase and color. Entries are immutable and shared; they live
// exactly as long as their page keeps its contents (a page reset drops them). Pins are
// per page and held by the ledger from prepare until the frame retires.

import "core:strconv"
import "core:strings"
import text "../../vendor/gekko/text"

Entry_Kind :: enum u8 {
	Glyph,
	Label,
}

// All fields are plain integers without padding, so the default struct hash is exact.
// The device scale is the full f64 bit pattern: Gekko compares scales with a 1e-9
// tolerance, so a coarser key could hand out a raster that preflight rejects.
Cache_Key :: struct {
	kind:  u8,
	px:    u8,
	py:    u8,
	_pad:  u8,
	font:  u32, // painter font id (glyph) or label font id (label)
	glyph: u64, // glyph ID, or the decimal line number of a label
	sx:    u64, // f64 bits of the device scale
	sy:    u64,
	color: [4]u32, // f32 bits of the straight RGBA baked into the raster
}
#assert(size_of(Cache_Key) == 48)

Entry :: struct {
	key:     Cache_Key,
	metrics: text.Metrics, // labels only
	used:    u64,
	page:    u32, // NO_PAGE: no ink
	x, y:    i32, // region top-left in the page
	width:   i32,
	height:  i32,
	left:    i32, // pixel offset from the snapped baseline pen to the region top-left
	top:     i32,
}

Label_Font :: struct {
	family: string, // owned
	size:   f32,
}

// canon_f32 maps -0.0 to +0.0 so equal colors share one key.
@(private = "file")
canon_f32 :: proc "contextless" (v: f32) -> u32 {
	if v == 0 {
		return 0
	}
	return transmute(u32)v
}

@(private = "file")
canon_f64 :: proc "contextless" (v: f64) -> u64 {
	if v == 0 {
		return 0
	}
	return transmute(u64)v
}

make_key :: proc(kind: Entry_Kind, font: u32, glyph: u64, phase: [2]int, scale: [2]f64, color: Color) -> Cache_Key {
	k: Cache_Key
	k.kind = u8(kind)
	k.px = u8(phase.x)
	k.py = u8(phase.y)
	k.font = font
	k.glyph = glyph
	k.sx = canon_f64(scale.x)
	k.sy = canon_f64(scale.y)
	for i in 0 ..< 4 {
		k.color[i] = canon_f32(color[i])
	}
	return k
}

// cache_touch marks an entry as used by the panel under construction. The distinct list
// of pages in scratch_pages becomes the panel's pin set.
cache_touch :: proc(p: ^Painter, e: ^Entry) -> Error {
	p.clock += 1
	e.used = p.clock
	if e.page == NO_PAGE {
		return .None
	}
	pg := &p.pages[e.page]
	pg.last_used = p.clock
	if pg.held {
		return .None
	}
	if _, err := append(&p.scratch_pages, e.page); err != nil {
		return .Out_Of_Memory
	}
	pg.held = true
	return .None
}

cache_release_holds :: proc(p: ^Painter) {
	for id in p.scratch_pages {
		if int(id) < len(p.pages) {
			p.pages[id].held = false
		}
	}
	clear(&p.scratch_pages)
}

// cache_remove forgets one entry. Its page contents are not touched.
cache_remove :: proc(p: ^Painter, id: u32) {
	e := p.entries[id]
	if e == nil {
		return
	}
	delete_key(&p.index, e.key)
	p.entries[id] = nil
	if e.page != NO_PAGE && int(e.page) < len(p.pages) {
		p.pages[e.page].regions -= 1
	}
	free(e, p.allocator)
	// Capacity for every possible id was reserved at init, so this cannot allocate.
	if _, err := append(&p.free_ids, id); err != nil {
		p.leaked_ids += 1
	}
	p.stats.evictions += 1
}

// cache_drop_inkless forgets every entry without a region. Reports whether any existed.
cache_drop_inkless :: proc(p: ^Painter) -> bool {
	any := false
	for e, id in p.entries {
		if e != nil && e.page == NO_PAGE {
			cache_remove(p, u32(id))
			any = true
		}
	}
	return any
}

// cache_insert registers an entry whose region (if any) is already written. Success is
// explicit: the key must be readable from the index afterwards, otherwise every change is
// undone (entries, free ids) and .Out_Of_Memory is returned. The atlas region of a failed
// insert stays an unreferenced hole until its page is reset; no pin or counter changes.
@(private = "file")
cache_insert :: proc(p: ^Painter, rec: ^Entry) -> Error {
	id: u32
	fresh := false
	if n := len(p.free_ids); n > 0 {
		id = p.free_ids[n - 1]
		_ = pop(&p.free_ids)
	} else {
		id = u32(len(p.entries))
		fresh = true
	}
	if fresh {
		if _, aerr := append(&p.entries, rec); aerr != nil { // capacity reserved by cache_reserve
			return .Out_Of_Memory
		}
	} else {
		p.entries[id] = rec
	}
	p.index[rec.key] = id
	if got, ok := p.index[rec.key]; !ok || got != id {
		if fresh {
			_ = pop(&p.entries)
		} else {
			p.entries[id] = nil
			_, _ = append(&p.free_ids, id) // capacity reserved at init; id was just popped from it
		}
		return .Out_Of_Memory
	}
	if rec.page != NO_PAGE {
		p.pages[rec.page].regions += 1
	}
	return .None
}

// cache_reserve makes the next insert allocation-free apart from the entry record.
@(private = "file")
cache_reserve :: proc(p: ^Painter) -> Error {
	if err := atlas_make_entry_room(p); err != .None {
		return err
	}
	if len(p.free_ids) == 0 && len(p.entries) >= p.limits.max_cache_entries {
		return .Limit
	}
	// Odin maps grow once len >= cap * 75 / 100 while reserve() compares raw bucket
	// capacity, so ask for enough buckets that the next insert stays below the threshold.
	if reserve(&p.index, ((len(p.index) + 1) * 100 + 74) / 75 + 1) != nil {
		return .Out_Of_Memory
	}
	if reserve(&p.entries, len(p.entries) + 1) != nil {
		return .Out_Of_Memory
	}
	return .None
}

// cache_store places `bm` (possibly inkless) in the atlas and registers it under `key`.
@(private = "file")
cache_store :: proc(p: ^Painter, key: Cache_Key, bm: ^text.Bitmap, metrics: text.Metrics) -> (e: ^Entry, err: Error) {
	if verr := text.bitmap_validate(bm); verr != .None {
		if verr == .Too_Large {
			return nil, .Limit
		}
		return nil, .Bad_Input
	}
	if err = cache_reserve(p); err != .None {
		return nil, err
	}
	rec, aerr := new(Entry, p.allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	rec.key = key
	rec.metrics = metrics
	rec.page = NO_PAGE
	rec.left = i32(bm.left)
	rec.top = i32(bm.top)
	if !text.bitmap_empty(bm) {
		page, region, perr := atlas_place(p, bm.width, bm.height)
		if perr != .None {
			free(rec, p.allocator)
			return nil, perr
		}
		// Placing may have reset pages and dropped entries; lengths only shrink, so the
		// capacity reserved above still holds and cache_insert picks its id afterwards.
		if werr := atlas_write(p, page, region, bm); werr != .None {
			free(rec, p.allocator)
			return nil, werr
		}
		rec.page = page
		rec.x, rec.y, rec.width, rec.height = region.x, region.y, region.w, region.h
	}
	if ierr := cache_insert(p, rec); ierr != .None {
		free(rec, p.allocator)
		return nil, ierr
	}
	return rec, .None
}

// cache_glyph returns the shared region of one glyph raster, creating it on a miss.
cache_glyph :: proc(
	p: ^Painter,
	font_id: u32,
	glyph: u16,
	phase: [2]int,
	scale: [2]f64,
	color: Color,
) -> (
	e: ^Entry,
	err: Error,
) {
	key := make_key(.Glyph, font_id, u64(glyph), phase, scale, color)
	if id, ok := p.index[key]; ok {
		p.stats.glyph_hits += 1
		e = p.entries[id]
		return e, cache_touch(p, e)
	}
	p.stats.glyph_misses += 1
	p.cold_hit = true
	bm, rerr := raster_glyph(p, font_id, glyph, phase, scale, color)
	if rerr != .None {
		return nil, rerr
	}
	defer text.bitmap_destroy(&bm)
	e, err = cache_store(p, key, &bm, {})
	if err != .None {
		return nil, err
	}
	return e, cache_touch(p, e)
}

label_font :: proc(p: ^Painter, family: string, size: f32) -> (id: u32, err: Error) {
	if !finite32(size) || !(size > 0) || size > 4096 || len(family) > text.MAX_FAMILY_BYTES {
		return 0, .Bad_Input
	}
	for f, i in p.label_fonts {
		if f.size == size && f.family == family {
			return u32(i), .None
		}
	}
	if len(p.label_fonts) >= p.limits.max_fonts {
		return 0, .Limit
	}
	owned, cerr := strings.clone(family, p.allocator)
	if cerr != nil {
		return 0, .Out_Of_Memory
	}
	if _, aerr := append(&p.label_fonts, Label_Font{owned, size}); aerr != nil {
		delete(owned, p.allocator)
		return 0, .Out_Of_Memory
	}
	return u32(len(p.label_fonts) - 1), .None
}

@(private = "file")
label_error :: proc(e: text.Error) -> Error {
	if e == .Allocation {
		return .Out_Of_Memory
	}
	if e == .Too_Large {
		return .Limit
	}
	return .Native
}

// cache_label returns the shaped, rasterized decimal label of `number` (with Gekko line
// metrics). Only the new one-based number is shaped, with the base font.
cache_label :: proc(p: ^Painter, font_id: u32, number: u64, scale: [2]f64, color: Color) -> (e: ^Entry, err: Error) {
	key := make_key(.Label, font_id, number, {0, 0}, scale, color)
	if id, ok := p.index[key]; ok {
		p.stats.glyph_hits += 1
		e = p.entries[id]
		return e, cache_touch(p, e)
	}
	p.stats.glyph_misses += 1
	p.cold_hit = true
	buf: [24]u8
	digits := strconv.write_uint(buf[:], number, 10)
	lf := p.label_fonts[font_id]
	line: text.Line
	if lerr := text.line_init(&line, digits, lf.family, f64(lf.size), p.allocator); lerr != .None {
		return nil, label_error(lerr)
	}
	defer text.line_destroy(&line)
	metrics := text.line_metrics(&line)
	bm: text.Bitmap
	if rerr := text.rasterize(&bm, &line, color, scale, p.allocator); rerr != .None {
		return nil, label_error(rerr)
	}
	defer text.bitmap_destroy(&bm)
	e, err = cache_store(p, key, &bm, metrics)
	if err != .None {
		return nil, err
	}
	return e, cache_touch(p, e)
}

cache_destroy :: proc(p: ^Painter) {
	for e in p.entries {
		if e != nil {
			free(e, p.allocator)
		}
	}
	delete(p.entries)
	delete(p.free_ids)
	delete(p.index)
	delete(p.scratch_pages)
	for f in p.label_fonts {
		delete(f.family, p.allocator)
	}
	delete(p.label_fonts)
	p.entries = nil
	p.free_ids = nil
	p.index = nil
	p.scratch_pages = nil
	p.label_fonts = nil
}
