#+build darwin
package pdf_embed

// crop.odin: the refcounted shared crop adapter of cropped "pdf-book" slots.
//
// A Reader or catalog_view child only knows page.Page_Source. For a cropped book it is given
// a derived source that serves the crop of every page of the original source. The adapter is
//
//   * keyed by the derived source ID that the host supplies through Derive,
//   * shared by every slot with the same ID, whatever its own range or element_host mount,
//   * owner of its own provider lease of the original, so no slot mount outlives its state,
//   * freed by the last slot reference only after that slot closed its child. Closing the
//     last child of a derived ID is the final pdf_cache consumer barrier: it returns after
//     every queued or running worker call has finished.
//
// The adapter keeps absolute page indices. Metadata is the cropped page extent. A render of
// a requested raster renders the full page with checked dimensions, takes the outward rounded
// crop pixels (page.norm_rect_to_px) and fits them to the exact requested raster. Text layers
// and image regions are deliberately absent, so a child never extracts from a full-page
// layer. Gestures come back in crop-relative [0, 10000] space and are mapped to the full page
// with crop_point before pdf_embed extracts against the original source.
//
// Worker threads only read the immutable fields below. Reference counts and the adapter list
// belong to the owner thread.

import "base:runtime"
import eh "../element_host"
import page "../page"
import rd "../pdf_reader"

// Hosts supply a stable, collision free source ID per original source ID and crop.
Derive_Id :: #type proc(user: rawptr, source_id: u64, crop: page.Norm_Rect) -> (id: u64, ok: bool)

Derive :: struct {
	user: rawptr,
	id:   Derive_Id,
}

// Largest full page raster a crop render may request, per edge and in pixels.
CROP_MAX_EDGE :: u64(16384)
CROP_MAX_CELLS :: u64(1 << 26)

Crop_Adapter :: struct {
	allocator: runtime.Allocator,
	id:        u64, // derived source ID
	base:      page.Page_Source, // the adapter's own lease of the original
	base_id:   u64,
	crop:      page.Norm_Rect,
	handle:    rawptr, // provider lease handle of base
	refs:      int, // owner thread only
	source:    page.Page_Source, // what the children use
}

@(private)
crop_table := page.Page_Source_Table {
	source_id     = crop_source_id,
	page_count    = crop_page_count,
	page_meta     = crop_page_meta,
	text_layer    = crop_text_layer,
	image_regions = crop_image_regions,
	render        = crop_render,
}

// crop_adapters counts the live shared adapters and their slot references.
crop_adapters :: proc(e: ^Embeds) -> (adapters, refs: int) {
	if e == nil || e.self != e {
		return
	}
	for ad in e.adapters {
		refs += ad.refs
	}
	return len(e.adapters), refs
}

// ---------------------------------------------------------------------------
// Source callbacks. They may run on the cache worker.

@(private)
crop_state :: proc(raw: rawptr) -> ^Crop_Adapter {
	return cast(^Crop_Adapter)raw
}

@(private)
crop_source_id :: proc(raw: rawptr) -> u64 {
	return crop_state(raw).id
}

@(private)
crop_page_count :: proc(raw: rawptr) -> u32 {
	return page.page_source_page_count(crop_state(raw).base)
}

@(private)
crop_page_meta :: proc(raw: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	ad := crop_state(raw)
	m, ok := page.page_source_page_meta(ad.base, pg)
	if !ok || !page.finite_f32(m.width) || !page.finite_f32(m.height) || !(m.width > 0) || !(m.height > 0) {
		return {}, false
	}
	w := m.width * f32(ad.crop.x1 - ad.crop.x0) / 10000
	h := m.height * f32(ad.crop.y1 - ad.crop.y0) / 10000
	if !page.finite_f32(w) || !page.finite_f32(h) || !(w > 0) || !(h > 0) {
		return {}, false
	}
	m.width, m.height = w, h
	return m, true
}

@(private)
crop_text_layer :: proc(raw: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	return {}, false, .None
}

@(private)
crop_image_regions :: proc(raw: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}

@(private)
crop_cancelled :: proc(cancel: ^page.Cancel_Token) -> bool {
	return cancel != nil && page.cancel_token_is_cancelled(cancel^)
}

@(private)
crop_render :: proc(raw: rawptr, pg, w, h: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	ad := crop_state(raw)
	if crop_cancelled(cancel) {
		return {}, page.Render_Error{kind = .Cancelled}, .None
	}
	dx := u64(ad.crop.x1 - ad.crop.x0)
	dy := u64(ad.crop.y1 - ad.crop.y0)
	if w == 0 || h == 0 || dx == 0 || dy == 0 {
		return {}, page.Render_Error{kind = .Backend}, .None
	}
	// The smallest full raster whose crop has at least the requested size.
	fw := (u64(w) * 10000 + dx - 1) / dx
	fh := (u64(h) * 10000 + dy - 1) / dy
	if fw > CROP_MAX_EDGE || fh > CROP_MAX_EDGE || fw * fh > CROP_MAX_CELLS {
		return {}, page.Render_Error{kind = .Backend}, .None
	}
	full, rerr, res := page.page_source_render(ad.base, pg, u32(fw), u32(fh), cancel, allocator)
	if res != .None {
		page.bitmap_destroy(&full)
		page.render_error_destroy(&rerr)
		return {}, {}, res
	}
	if rerr.kind != .None {
		page.bitmap_destroy(&full)
		return {}, rerr, .None
	}
	page.render_error_destroy(&rerr)
	cells := u64(full.width) * u64(full.height)
	if full.width != u32(fw) || full.height != u32(fh) || cells > u64(max(int)) / 4 || len(full.pixels) != int(cells) * 4 {
		page.bitmap_destroy(&full)
		return {}, page.Render_Error{kind = .Backend}, .None
	}
	if crop_cancelled(cancel) {
		page.bitmap_destroy(&full)
		return {}, page.Render_Error{kind = .Cancelled}, .None
	}
	px := page.norm_rect_to_px(ad.crop, u32(fw), u32(fh))
	if px.x0 >= px.x1 || px.y0 >= px.y1 || px.x1 > u32(fw) || px.y1 > u32(fh) {
		page.bitmap_destroy(&full)
		return {}, page.Render_Error{kind = .Backend}, .None
	}
	out, ores := page.bitmap_init(w, h, allocator)
	if ores != .None {
		page.bitmap_destroy(&full)
		return {}, {}, ores
	}
	cw := u64(px.x1 - px.x0)
	ch := u64(px.y1 - px.y0)
	stride := int(fw) * 4
	for y in 0 ..< int(h) {
		sy := int(px.y0) + int(u64(y) * ch / u64(h))
		for x in 0 ..< int(w) {
			sx := int(px.x0) + int(u64(x) * cw / u64(w))
			from := sy * stride + sx * 4
			to := (y * int(w) + x) * 4
			copy(out.pixels[to:to + 4], full.pixels[from:from + 4])
		}
	}
	page.bitmap_destroy(&full)
	return out, {}, .None
}

// ---------------------------------------------------------------------------
// Acquisition and release (owner thread)

@(private)
acquire_error :: proc(err: eh.Error) -> eh.Error {
	#partial switch err {
	case .Invalid_Source, .Unavailable, .Backend, .Overflow, .Out_Of_Memory, .Cancelled:
		return err
	}
	return .Callback
}

@(private)
lease_complete :: proc(l: eh.Lease) -> bool {
	t := l.source.table
	return l.handle != nil && t != nil && t.source_id != nil && t.page_count != nil && t.page_meta != nil && t.render != nil
}

@(private)
find_adapter :: proc(e: ^Embeds, id: u64) -> ^Crop_Adapter {
	for ad in e.adapters {
		if ad.id == id {
			return ad
		}
	}
	return nil
}

// derived_id_conflicts reports an ID that is not collision free: equal to the original, to
// another live original or derived ID of a different identity, or live in the registry
// without belonging to an adapter.
@(private)
derived_id_conflicts :: proc(e: ^Embeds, id, base_id: u64) -> bool {
	if id == base_id {
		return true
	}
	for ad in e.adapters {
		if ad.base_id == id || ad.id == base_id {
			return true
		}
	}
	for s in e.slots {
		if s.source_id == id {
			return true
		}
	}
	return find_adapter(e, id) == nil && rd.registry_source_live(e.reg, id)
}

// crop_original_conflicts reports an original ID that equals a live derived ID.
@(private)
crop_original_conflicts :: proc(e: ^Embeds, id: u64) -> bool {
	for ad in e.adapters {
		if ad.id == id {
			return true
		}
	}
	return false
}

// crop_acquire returns the shared adapter for the crop of base and counts one reference.
// src is the exact source string of the key. Nothing is retained on failure.
@(private)
crop_acquire :: proc(e: ^Embeds, src: string, base: page.Page_Source, crop: page.Norm_Rect) -> (ad: ^Crop_Adapter, err: eh.Error) {
	if e.derive.id == nil {
		return nil, .Invalid_Spec
	}
	base_id := page.page_source_id(base)
	id, ok := e.derive.id(e.derive.user, base_id, crop)
	if !ok {
		return nil, .Unavailable
	}
	if derived_id_conflicts(e, id, base_id) {
		return nil, .Invalid_Source
	}
	if shared := find_adapter(e, id); shared != nil {
		if shared.base_id != base_id || shared.crop != crop || shared.base.state != base.state || shared.base.table != base.table {
			return nil, .Invalid_Source
		}
		if shared.refs == max(int) {
			return nil, .Overflow
		}
		shared.refs += 1
		return shared, .None
	}
	if aerr := reserve(&e.adapters, len(e.adapters) + 1); aerr != nil {
		return nil, .Out_Of_Memory
	}
	lease, lerr := e.user.acquire(e.user.user, src, e.allocator)
	if lease.handle != nil {
		e.acquires += 1
	}
	if lerr != .None {
		if lease.handle != nil {
			fwd_drop(e, lease.handle)
		}
		return nil, acquire_error(lerr)
	}
	if !lease_complete(lease) || page.page_source_id(lease.source) != base_id || lease.source.state != base.state || lease.source.table != base.table {
		fwd_drop(e, lease.handle)
		return nil, .Invalid_Source
	}
	node, merr := new(Crop_Adapter, e.allocator)
	if merr != nil {
		fwd_drop(e, lease.handle)
		return nil, .Out_Of_Memory
	}
	node.allocator = e.allocator
	node.id = id
	node.base = lease.source
	node.base_id = base_id
	node.crop = crop
	node.handle = lease.handle
	node.refs = 1
	node.source = page.Page_Source{state = node, table = &crop_table}
	append(&e.adapters, node)
	return node, .None
}

// crop_unref drops one reference. The last one drops the lease and frees the state. It must
// run after the closing of the child of the reference, which is the cache barrier.
@(private)
crop_unref :: proc(e: ^Embeds, ad: ^Crop_Adapter) {
	ad.refs -= 1
	if ad.refs > 0 {
		return
	}
	for i in 0 ..< len(e.adapters) {
		if e.adapters[i] == ad {
			unordered_remove(&e.adapters, i)
			break
		}
	}
	fwd_drop(e, ad.handle)
	free(ad, ad.allocator)
}

// crop_release lets go of the slot's reference once.
@(private)
crop_release :: proc(s: ^Slot) {
	ad := s.crop_adapter
	if ad == nil {
		return
	}
	s.crop_adapter = nil
	s.child_source = {}
	crop_unref(s.e, ad)
}

// ---------------------------------------------------------------------------
// Coordinates

// crop_polygon maps crop-relative gesture points to full page points. The result is owned.
@(private)
crop_polygon :: proc(pts: []page.Norm_Pt, crop: page.Norm_Rect, allocator: runtime.Allocator) -> (out: []page.Norm_Pt, ok: bool) {
	if len(pts) == 0 {
		return nil, true
	}
	buf, err := make([]page.Norm_Pt, len(pts), allocator)
	if err != nil {
		return nil, false
	}
	for p, i in pts {
		buf[i] = crop_point(p, crop)
	}
	return buf, true
}

// crop_axis_project maps a full page value inside [a, b] to the crop-relative axis. The low
// edge rounds down and the high edge up so a projected rectangle never shrinks.
@(private)
crop_axis_project :: proc(v, a, b: u16, up: bool) -> u16 {
	span := u64(b - a)
	num := u64(v - a) * 10000
	q := (num + span - 1) / span if up else num / span
	return u16(min(q, 10000))
}

// project_highlights intersects every rectangle with the crop and maps it to crop space.
// Highlights without a remaining rectangle are dropped. The result is owned.
@(private)
project_highlights :: proc(hs: []page.Page_Highlight, crop: page.Norm_Rect, allocator: runtime.Allocator) -> (out: []page.Page_Highlight, ok: bool) {
	if len(hs) == 0 {
		return nil, true
	}
	buf, err := make([dynamic]page.Page_Highlight, 0, len(hs), allocator)
	if err != nil {
		return nil, false
	}
	// Both arrays are reserved to their final size, so the appends below never allocate.
	for h in hs {
		rects, rerr := make([dynamic]page.Norm_Rect, 0, len(h.rects), allocator)
		if rerr != nil {
			free_copy(buf[:], allocator)
			return nil, false
		}
		for r in h.rects {
			x0, y0 := max(r.x0, crop.x0), max(r.y0, crop.y0)
			x1, y1 := min(r.x1, crop.x1), min(r.y1, crop.y1)
			if x0 >= x1 || y0 >= y1 {
				continue
			}
			append(&rects, page.Norm_Rect {
				crop_axis_project(x0, crop.x0, crop.x1, false),
				crop_axis_project(y0, crop.y0, crop.y1, false),
				crop_axis_project(x1, crop.x0, crop.x1, true),
				crop_axis_project(y1, crop.y0, crop.y1, true),
			})
		}
		if len(rects) == 0 {
			delete(rects)
			continue
		}
		p := h
		p.rects = rects[:]
		append(&buf, p)
	}
	return buf[:], true
}

// ---------------------------------------------------------------------------
// Gestures

// crop_reader_up ends the drag of a cropped reader book. The child extracted from empty
// layers in crop space and its result is discarded. The gesture comes back from the child
// snapshot, is mapped to the full page and extracted from the original source.
@(private)
crop_reader_up :: proc(s: ^Slot) -> (out: Input) {
	snap := rd.reader_snapshot(&s.reader)
	had := snap.drag_active
	abs := snap.drag_page
	poly: []page.Norm_Pt
	perr := Error.None
	if had {
		buf: [4]page.Norm_Pt
		raw := snap.drag_points
		if snap.tool == .Text_Drag && len(raw) >= 2 {
			buf = rd.drag_rect_polygon(raw[0], raw[len(raw) - 1])
			raw = buf[:]
		}
		ok: bool
		poly, ok = crop_polygon(raw, s.crop, s.allocator)
		if !ok {
			perr = .Out_Of_Memory
		}
	}
	defer delete(poly, s.allocator)
	out = from_reader(s, rd.reader_mouse_up(&s.reader))
	if child, has := out.selection.?; has {
		page.selection_destroy(&child)
		out.selection = nil
	}
	if !had {
		return
	}
	if perr != .None {
		out.consumed, out.dirty, out.err = true, true, perr
		return
	}
	if out.err != .None || len(poly) == 0 {
		return
	}
	sel, ok, err := extract_abs(s, abs, poly)
	if err != .None {
		out.err = err
		return
	}
	if ok {
		out.selection = sel
	}
	return
}

// crop_catalog_selection extracts the lasso of a cropped catalog book from the original.
@(private)
crop_catalog_selection :: proc(s: ^Slot, pts: []page.Norm_Pt, abs: u32) -> (sel: page.Selection_Extracted, ok: bool, err: Error) {
	poly, pok := crop_polygon(pts, s.crop, s.allocator)
	if !pok {
		return {}, false, .Out_Of_Memory
	}
	defer delete(poly, s.allocator)
	if len(poly) == 0 {
		return {}, false, .None
	}
	return extract_abs(s, abs, poly)
}
