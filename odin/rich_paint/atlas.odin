#+build darwin
package rich_paint

// Bounded Metal atlas pages with region sampling.
//
// The painter owns up to `max_atlas_pages` square BGRA8 page textures of `atlas_page_dim`
// texels, created on the borrowed Gekko renderer's MTLDevice. Every glyph or label raster
// is one region of one page (shelf.odin) and a sprite draw samples only inside its region
// (atlas.metal), so neighbouring regions never bleed.
//
// Lifetime. A ledger "page" IS an atlas page: preparing a panel pins every page it
// draws from until its frame is retired. A page is
//   * created   (texture allocated, ledger resident) when no page has room and the budget allows;
//   * reset     (shelves cleared, every region of the page dropped, texture kept) only while
//               it has zero pins and is not used by the panel under construction;
//   * released  (texture freed, ledger evicted) only by painter_trim / painter_destroy,
//               again only with zero pins.
// Regions are written once by the CPU (replaceRegion), and only into a page no SUBMITTED
// frame pins: the command buffer of a submitted frame may be executing, and a CPU write
// into a texture the GPU is reading is a data race even for fresh texels. New regions of
// an open frame's panels may share a page (nothing has been committed yet); once the frame
// is submitted, misses go to other pages until it completes. Reset and release overwrite
// or free referenced texels and are refused while pinned at all (paint.qnt: inv_epoch,
// inv_write; Paint.lean: Atlas).

import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import metal "../../vendor/gekko/metal"
import text "../../vendor/gekko/text"

ATLAS_SOURCE :: #load("atlas.metal", string)

NO_PAGE :: max(u32)

// Per-draw constants copied with setVertexBytes. Mirrors MSL `AtlasConstants`.
Atlas_Constants :: struct #align (16) {
	rect:   [4]f32, // left, top, right, bottom of the sprite in NDC
	origin: [2]i32, // sprite top-left in target pixels
	size:   [2]i32, // region size in texels
	atlas:  [2]i32, // region top-left in the page
	pad:    [2]i32,
}
#assert(size_of(Atlas_Constants) == 48)
#assert(offset_of(Atlas_Constants, rect) == 0)
#assert(offset_of(Atlas_Constants, origin) == 16)
#assert(offset_of(Atlas_Constants, size) == 24)
#assert(offset_of(Atlas_Constants, atlas) == 32)

// 85 * 48 = 4080 bytes: strictly below Metal's 4096-byte setVertexBytes limit.
ATLAS_BATCH_CAP :: 85
#assert(size_of([ATLAS_BATCH_CAP]Atlas_Constants) == 4080)
#assert(size_of([ATLAS_BATCH_CAP + 1]Atlas_Constants) > 4096)

// One placed region draw, fully resolved at prepare time. Everything the encoder needs.
Sprite_Draw :: struct {
	page:    u32,
	atlas:   [2]i32, // region top-left in the page
	size:    [2]i32, // region size
	origin:  [2]i32, // target pixel of the region top-left
	scissor: [4]u32, // visible half-open pixel box: left, top, right, bottom
}

Atlas_Page :: struct {
	texture:   ^MTL.Texture, // nil: slot unused or released
	shelves:   [dynamic]Shelf,
	next_y:    i32,
	regions:   int,
	last_used: u64,
	held:      bool, // referenced by the panel being prepared
}

// Test-only fault injection: n > 0 counts down and fails on reaching zero.
Faults :: struct {
	page_create: int,
	write:       int,
}

fault_hit :: proc(n: ^int) -> bool {
	if n^ > 0 {
		n^ -= 1
		return n^ == 0
	}
	return false
}

Atlas_Info :: struct {
	pages:         int, // live page textures
	bytes:         u64, // their total size
	regions:       int,
	taken_texels:  u64, // texels covered by shelves up to their cursor
	shelf_texels:  u64, // texels of every shelf band row (cursor to end of row included)
	capacity:      u64, // pages * dim * dim
}

atlas_pipeline_init :: proc(p: ^Painter) -> Error {
	NS.scoped_autoreleasepool()
	device := p.renderer.device
	src := NS.String.alloc()->initWithOdinString(ATLAS_SOURCE)
	if src == nil {
		return .Metal
	}
	library, _ := device->newLibraryWithSource(src, nil)
	src->release()
	if library == nil {
		return .Metal
	}
	vfn := library->newFunctionWithName(NS.AT("atlas_vertex"))
	ffn := library->newFunctionWithName(NS.AT("atlas_fragment"))
	library->release()
	if vfn == nil || ffn == nil {
		if vfn != nil {vfn->release()}
		if ffn != nil {ffn->release()}
		return .Metal
	}
	desc := MTL.RenderPipelineDescriptor.alloc()->init()
	if desc == nil {
		vfn->release()
		ffn->release()
		return .Metal
	}
	desc->setVertexFunction(vfn)
	desc->setFragmentFunction(ffn)
	desc->setRasterSampleCount(1)
	att := desc->colorAttachments()->object(0)
	att->setPixelFormat(metal.PIXEL_FORMAT)
	att->setBlendingEnabled(true)
	att->setRgbBlendOperation(.Add)
	att->setAlphaBlendOperation(.Add)
	// Premultiplied source-over, the same as Gekko sprites.
	att->setSourceRGBBlendFactor(.One)
	att->setSourceAlphaBlendFactor(.One)
	att->setDestinationRGBBlendFactor(.OneMinusSourceAlpha)
	att->setDestinationAlphaBlendFactor(.OneMinusSourceAlpha)
	pipe_err: ^NS.Error
	pipeline := device->newRenderPipelineStateWithDescriptor_error(desc, &pipe_err)
	desc->release()
	vfn->release()
	ffn->release()
	if pipeline == nil {
		return .Metal
	}
	p.pipeline = pipeline
	return .None
}

// page_texture_create allocates one page texture. +1 owned by the caller.
@(private = "file")
page_texture_create :: proc(p: ^Painter) -> ^MTL.Texture {
	NS.scoped_autoreleasepool()
	device := p.renderer.device
	dim := NS.UInteger(p.dim)
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(metal.PIXEL_FORMAT, dim, dim, false)
	if td == nil {
		return nil
	}
	td->setUsage({.ShaderRead})
	// Regions are written with replaceRegion: shared on unified memory, managed otherwise.
	mode := MTL.StorageMode.Shared if bool(device->hasUnifiedMemory()) else MTL.StorageMode.Managed
	td->setStorageMode(mode)
	return device->newTextureWithDescriptor(td)
}

@(private = "file")
page_undo_append :: proc(p: ^Painter, appended: bool) {
	if appended {
		last := pop(&p.pages)
		delete(last.shelves)
	}
}

// atlas_page_create makes a page slot resident. Fails without changing any state.
@(private = "file")
atlas_page_create :: proc(p: ^Painter) -> (slot: u32, err: Error) {
	if p.live_pages >= p.limits.max_atlas_pages || u64(p.live_pages + 1) > p.limits.max_cache_bytes / p.page_bytes {
		return 0, .Limit
	}
	idx := -1
	for pg, i in p.pages {
		if pg.texture == nil {
			idx = i
			break
		}
	}
	appended := false
	if idx < 0 {
		if len(p.pages) >= p.limits.max_atlas_pages {
			return 0, .Limit
		}
		if _, aerr := append(&p.pages, Atlas_Page{shelves = make([dynamic]Shelf, 0, 0, p.allocator)}); aerr != nil {
			return 0, .Out_Of_Memory
		}
		idx = len(p.pages) - 1
		appended = true
	}
	if fault_hit(&p.faults.page_create) {
		page_undo_append(p, appended)
		return 0, .Metal
	}
	tex := page_texture_create(p)
	if tex == nil {
		page_undo_append(p, appended)
		return 0, .Metal
	}
	if lerr := ledger_load(&p.ledger, u32(idx)); lerr != .None {
		tex->release()
		page_undo_append(p, appended)
		return 0, lerr
	}
	fresh := &p.pages[idx]
	fresh.texture = tex
	fresh.next_y = 0
	fresh.regions = 0
	fresh.held = false
	clear(&fresh.shelves)
	p.live_pages += 1
	p.stats.page_creates += 1
	return u32(idx), .None
}

// atlas_drop_regions forgets every entry stored on `page` (and every inkless entry).
@(private = "file")
atlas_drop_regions :: proc(p: ^Painter, page: u32) {
	for e, id in p.entries {
		if e == nil || (e.page != page && e.page != NO_PAGE) {
			continue
		}
		cache_remove(p, u32(id))
	}
}

// atlas_reset_page empties one page for reuse. Refused while pinned or in use by the panel
// being prepared.
atlas_reset_page :: proc(p: ^Painter, page: u32) -> Error {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	if int(page) >= len(p.pages) || p.pages[page].texture == nil {
		return .Stale
	}
	pg := &p.pages[page]
	if pg.held || ledger_pins(&p.ledger, page) != 0 {
		return .Pinned
	}
	if err := ledger_reset(&p.ledger, page); err != .None {
		return err
	}
	atlas_drop_regions(p, page)
	shelf_reset(&pg.shelves, &pg.next_y)
	pg.regions = 0
	p.stats.page_resets += 1
	return .None
}

// atlas_lru_victim picks the least recently used page that may be reset, or -1.
@(private = "file")
atlas_lru_victim :: proc(p: ^Painter) -> int {
	victim := -1
	oldest := max(u64)
	for pg, i in p.pages {
		if pg.texture == nil || pg.held || ledger_pins(&p.ledger, u32(i)) != 0 {
			continue
		}
		if pg.last_used < oldest || victim < 0 {
			oldest = pg.last_used
			victim = i
		}
	}
	return victim
}

// atlas_make_entry_room keeps the number of live regions below max_cache_entries by
// resetting least recently used pages. Inkless entries are dropped first.
atlas_make_entry_room :: proc(p: ^Painter) -> Error {
	for len(p.index) >= p.limits.max_cache_entries {
		if cache_drop_inkless(p) {
			continue
		}
		v := atlas_lru_victim(p)
		if v < 0 {
			return .Limit
		}
		if err := atlas_reset_page(p, u32(v)); err != .None {
			return err
		}
	}
	return .None
}

// atlas_place finds room for a w x h region: an existing page, a new page, or a reset
// page, in that order. Failure changes no region.
atlas_place :: proc(p: ^Painter, w, h: int) -> (page: u32, r: Atlas_Region, err: Error) {
	dim := p.dim
	if w <= 0 || h <= 0 || w > int(dim) || h > int(dim) {
		p.stats.alloc_failures += 1
		return 0, {}, .Limit
	}
	for &pg, i in p.pages {
		// A page a submitted frame references may be executing on the GPU: the CPU never
		// writes into it, not even into fresh texels (tiling and compression make a
		// neighbouring write observable, and managed storage mirrors the whole resource).
		if pg.texture == nil || !ledger_writable(&p.ledger, u32(i)) {
			continue
		}
		reg, ok, aerr := shelf_alloc(&pg.shelves, &pg.next_y, dim, i32(w), i32(h))
		if aerr != .None {
			return 0, {}, aerr
		}
		if ok {
			p.stats.shelf_allocs += 1
			return u32(i), reg, .None
		}
	}
	slot, cerr := atlas_page_create(p)
	if cerr == .None {
		npg := &p.pages[slot]
		nreg, nok, nerr := shelf_alloc(&npg.shelves, &npg.next_y, dim, i32(w), i32(h))
		if nerr != .None {
			return 0, {}, nerr
		}
		if !nok {
			p.stats.alloc_failures += 1
			return 0, {}, .Limit // unreachable: an empty page holds any region up to dim x dim
		}
		p.stats.shelf_allocs += 1
		return slot, nreg, .None
	}
	if cerr != .Limit {
		return 0, {}, cerr
	}
	v := atlas_lru_victim(p)
	if v < 0 {
		p.stats.alloc_failures += 1
		return 0, {}, .Limit
	}
	if rerr := atlas_reset_page(p, u32(v)); rerr != .None {
		return 0, {}, rerr
	}
	vpg := &p.pages[v]
	vreg, vok, verr := shelf_alloc(&vpg.shelves, &vpg.next_y, dim, i32(w), i32(h))
	if verr != .None {
		return 0, {}, verr
	}
	if !vok {
		p.stats.alloc_failures += 1
		return 0, {}, .Limit
	}
	p.stats.shelf_allocs += 1
	return u32(v), vreg, .None
}

// atlas_write copies a bitmap into its region. Synchronous: the bitmap is free afterwards.
atlas_write :: proc(p: ^Painter, page: u32, r: Atlas_Region, bm: ^text.Bitmap) -> Error {
	if fault_hit(&p.faults.write) {
		return .Metal
	}
	if int(page) >= len(p.pages) || p.pages[page].texture == nil || bm == nil ||
	   r.w <= 0 || r.h <= 0 || r.x < 0 || r.y < 0 ||
	   i64(r.x) + i64(r.w) > i64(p.dim) || i64(r.y) + i64(r.h) > i64(p.dim) ||
	   int(r.w) != bm.width || int(r.h) != bm.height {
		return .Bad_Input
	}
	if !ledger_writable(&p.ledger, page) {
		p.stats.write_refusals += 1
		return .Pinned
	}
	region := MTL.Region {
		origin = {NS.UInteger(r.x), NS.UInteger(r.y), 0},
		size   = {NS.UInteger(r.w), NS.UInteger(r.h), 1},
	}
	p.pages[page].texture->replaceRegion_mipmapLevel_withBytes_bytesPerRow(region, 0, raw_data(bm.pixels), NS.UInteger(bm.stride))
	p.stats.uploads += 1
	p.stats.upload_bytes += u64(r.w) * u64(r.h) * 4
	return .None
}

// painter_trim releases the texture of every page that nothing pins. Pinned pages stay.
// It also forgets the regions of the released pages.
painter_trim :: proc(p: ^Painter) -> (released: int) {
	if p == nil || !p.ready {
		return 0
	}
	for i in 0 ..< len(p.pages) {
		pg := &p.pages[i]
		if pg.texture == nil || pg.held || ledger_pins(&p.ledger, u32(i)) != 0 {
			continue
		}
		if ledger_evict(&p.ledger, u32(i)) != .None {
			continue
		}
		atlas_drop_regions(p, u32(i))
		NS.scoped_autoreleasepool()
		pg.texture->release()
		pg.texture = nil
		shelf_reset(&pg.shelves, &pg.next_y)
		pg.regions = 0
		p.live_pages -= 1
		p.stats.page_releases += 1
		released += 1
	}
	if released > 0 {
		cache_drop_inkless(p)
	}
	return
}

atlas_destroy :: proc(p: ^Painter) {
	NS.scoped_autoreleasepool()
	for &pg in p.pages {
		if pg.texture != nil {
			pg.texture->release()
		}
		delete(pg.shelves)
	}
	delete(p.pages)
	p.pages = nil
	if p.pipeline != nil {
		p.pipeline->release()
		p.pipeline = nil
	}
	p.live_pages = 0
}

painter_atlas_info :: proc(p: ^Painter) -> (info: Atlas_Info) {
	if p == nil || !p.ready {
		return
	}
	for pg in p.pages {
		if pg.texture == nil {
			continue
		}
		info.pages += 1
		info.regions += pg.regions
		taken, reserved := shelf_used_area(pg.shelves[:])
		info.taken_texels += taken
		info.shelf_texels += reserved * u64(p.dim)
	}
	info.bytes = u64(info.pages) * p.page_bytes
	info.capacity = u64(info.pages) * u64(p.dim) * u64(p.dim)
	return
}
