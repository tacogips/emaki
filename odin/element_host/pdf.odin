package element_host

// pdf.odin: the "pdf-page" and "pdf-book" handlers on one renderer table.
//
// File access stays with the Provider: the handler never opens paths, infers access from an
// extension or retains a raster. A mount parses the key payload with page.embed_spec, acquires
// one lease through the provider (registry allocator) and keeps it until retire. Each draw
// renders the selected page through page.Page_Source with the request allocator.

import "base:runtime"
import "../page"
import "../page_catalog"

Pdf_Slot :: struct {
	allocator: runtime.Allocator,
	lease:     Lease,
	source_id: u64,
	count:     u32,
	lo, hi:    u32,
	kind:      page.Embed_Kind,
	view:      page.Embed_View,
	crop:      Maybe(page.Norm_Rect),
}

// Pdf_Mounted describes one mount to a renderer that composes this one. Everything is
// borrowed: source lives as long as the slot's lease, that is until retire. name is the
// source name of the spec, a slice of the key payload given to the mount, and is valid only
// as long as that payload is.
Pdf_Mounted :: struct {
	source:    page.Page_Source,
	name:      string,
	source_id: u64,
	count:     u32,
	lo, hi:    u32,
	kind:      page.Embed_Kind,
	view:      page.Embed_View,
	crop:      Maybe(page.Norm_Rect),
}

// pdf_init embeds a stable Renderer in pdf. It allocates nothing and leaves pdf unchanged on
// error. pdf and provider must stay valid until every registration ends.
pdf_init :: proc(pdf: ^Pdf_Renderer, provider: Provider) -> Error {
	if pdf == nil {
		return .Invalid
	}
	if pdf.ready {
		return .In_Use
	}
	if provider.acquire == nil || provider.drop == nil {
		return .Invalid
	}
	pdf^ = Pdf_Renderer {
		renderer = Renderer {
			user = pdf,
			draw = pdf_draw,
			mount = pdf_mount,
			draw_element = pdf_draw_element,
			retire = pdf_retire,
		},
		provider = provider,
		ready = true,
	}
	return .None
}

// pdf_destroy discards the value. It must not be registered anywhere any more.
pdf_destroy :: proc(pdf: ^Pdf_Renderer) {
	if pdf != nil {
		pdf^ = {}
	}
}

@(private)
pdf_draw :: proc(user: rawptr, kind, payload: string, req: Request) -> (Result, Error) {
	return {}, .Needs_Context
}

@(private)
acquire_error :: proc(e: Error) -> Error {
	#partial switch e {
	case .Invalid_Source, .Unavailable, .Backend, .Overflow, .Out_Of_Memory, .Cancelled:
		return e
	}
	return .Callback
}

@(private)
lease_complete :: proc(l: Lease) -> bool {
	t := l.source.table
	return l.handle != nil && t != nil && t.source_id != nil && t.page_count != nil && t.page_meta != nil && t.render != nil
}

@(private)
resource_error :: proc(res: page.Resource_Error) -> Error {
	switch res {
	case .None:
		return .None
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Out_Of_Memory
}

@(private)
pdf_mount :: proc(user: rawptr, ctx: Context, allocator: runtime.Allocator) -> (rawptr, Error) {
	handle, _, err := pdf_mount_described(cast(^Pdf_Renderer)user, ctx, allocator)
	return handle, err
}

// pdf_mount_described is the mount of the renderer with its description. It parses the spec
// once and acquires one lease, which retire drops. On error nothing is kept.
pdf_mount_described :: proc(pdf: ^Pdf_Renderer, ctx: Context, allocator: runtime.Allocator) -> (handle: rawptr, mounted: Pdf_Mounted, err: Error) {
	if pdf == nil || !pdf.ready {
		return nil, {}, .Invalid
	}
	slot, merr := new(Pdf_Slot, allocator)
	if merr != nil {
		return nil, {}, .Out_Of_Memory
	}
	spec, serr, res := page.pdf_embed_spec_parse_named(ctx.key.kind, ctx.key.payload, allocator)
	if res != .None {
		free(slot, allocator)
		return nil, {}, resource_error(res)
	}
	if serr != .None {
		free(slot, allocator)
		return nil, {}, .Invalid_Spec
	}
	defer page.pdf_embed_spec_destroy(&spec)
	lease, aerr := pdf.provider.acquire(pdf.provider.user, page.pdf_embed_spec_src(spec), allocator)
	if aerr != .None {
		if lease.handle != nil {
			pdf.provider.drop(pdf.provider.user, lease.handle)
		}
		free(slot, allocator)
		return nil, {}, acquire_error(aerr)
	}
	if !lease_complete(lease) {
		if lease.handle != nil {
			pdf.provider.drop(pdf.provider.user, lease.handle)
		}
		free(slot, allocator)
		return nil, {}, .Invalid_Source
	}
	count := page.page_source_page_count(lease.source)
	lo, hi, rerr := page.pdf_embed_spec_resolve(spec, count)
	if rerr != .None || lo >= hi {
		pdf.provider.drop(pdf.provider.user, lease.handle)
		free(slot, allocator)
		return nil, {}, .Out_Of_Range
	}
	slot.allocator = allocator
	slot.lease = lease
	slot.source_id = page.page_source_id(lease.source)
	slot.count = count
	slot.lo = lo
	slot.hi = hi
	switch b in spec.body {
	case page.Pdf_Embed_Page:
		slot.kind = .Pdf_Page
		slot.crop = b.crop
	case page.Pdf_Embed_Book:
		slot.kind = .Pdf_Book
		slot.view = b.view
		slot.crop = b.crop
	case nil:
	}
	// The grammar keeps src verbatim as the start of the payload, so the name can be
	// borrowed from the payload after the parsed spec is destroyed.
	mounted = Pdf_Mounted {
		source    = lease.source,
		name      = ctx.key.payload[:len(page.pdf_embed_spec_src(spec))],
		source_id = slot.source_id,
		count     = count,
		lo        = lo,
		hi        = hi,
		kind      = slot.kind,
		view      = slot.view,
		crop      = slot.crop,
	}
	return slot, mounted, .None
}

@(private)
pdf_retire :: proc(user: rawptr, slot_ptr: rawptr) {
	pdf := cast(^Pdf_Renderer)user
	slot := cast(^Pdf_Slot)slot_ptr
	pdf.provider.drop(pdf.provider.user, slot.lease.handle)
	free(slot, slot.allocator)
}

@(private)
pdf_draw_element :: proc(user: rawptr, ctx: Context, slot_ptr: rawptr, req: Request) -> (Result, Error) {
	slot := cast(^Pdf_Slot)slot_ptr
	if slot.kind == .Pdf_Page {
		if req.index != 0 {
			return {}, .Out_Of_Range
		}
	} else if req.index >= u64(slot.hi - slot.lo) {
		return {}, .Out_Of_Range
	}
	doc := page_catalog.document(ctx.rev, slot.count, page_catalog.Page_Range{slot.lo, slot.hi})
	abs, ok := page_catalog.absolute_page(doc, req.index)
	if !ok {
		return {}, .Out_Of_Range
	}
	meta, mok := page.page_source_page_meta(slot.lease.source, abs)
	if !mok || !finite_positive(meta.width) || !finite_positive(meta.height) {
		return {}, .Invalid_Source
	}
	if cancelled(req) {
		return {}, .Cancelled
	}
	bm, rerr, res := page.page_source_render(slot.lease.source, abs, req.width, req.height, req.cancel, req.allocator)
	if res != .None {
		page.bitmap_destroy(&bm)
		page.render_error_destroy(&rerr)
		return {}, resource_error(res)
	}
	if rerr.kind != .None {
		kind := rerr.kind
		page.bitmap_destroy(&bm)
		page.render_error_destroy(&rerr)
		#partial switch kind {
		case .Cancelled:
			return {}, .Cancelled
		case .Page_Out_Of_Range:
			return {}, .Out_Of_Range
		}
		return {}, .Backend
	}
	page.render_error_destroy(&rerr)
	if cancelled(req) {
		page.bitmap_destroy(&bm)
		return {}, .Cancelled
	}
	cells := u64(bm.width) * u64(bm.height)
	if bm.width != req.width || bm.height != req.height || bm.pixels == nil || cells > u64(max(int)) / 4 || len(bm.pixels) != int(cells) * 4 {
		page.bitmap_destroy(&bm)
		return {}, .Backend
	}
	crop := page.Px_Rect{0, 0, req.width, req.height}
	cropped := false
	if c, has := slot.crop.?; has {
		px := page.norm_rect_to_px(c, req.width, req.height)
		if px.x0 >= px.x1 || px.y0 >= px.y1 || px.x1 > req.width || px.y1 > req.height {
			page.bitmap_destroy(&bm)
			return {}, .Invalid_Spec
		}
		cw := px.x1 - px.x0
		ch := px.y1 - px.y0
		cb, cres := page.bitmap_init(cw, ch, req.allocator)
		if cres != .None {
			page.bitmap_destroy(&bm)
			return {}, resource_error(cres)
		}
		row_bytes := int(cw) * 4
		stride := int(req.width) * 4
		for y in 0 ..< int(ch) {
			from := (int(px.y0) + y) * stride + int(px.x0) * 4
			copy(cb.pixels[y * row_bytes:(y + 1) * row_bytes], bm.pixels[from:from + row_bytes])
		}
		page.bitmap_destroy(&bm)
		bm = cb
		crop = px
		cropped = true
	}
	out := Result {
		tag = .Pdf,
		pdf = Pdf_Pixels {
			bitmap = bm,
			index = u64(abs),
			source_id = slot.source_id,
			meta = meta,
			view = slot.view,
			lo = slot.lo,
			hi = slot.hi,
			crop = crop,
			cropped = cropped,
		},
	}
	return out, .None
}

// Resolve a range using the same grant and validation as a mounted element.
// Only the half-open page numbers escape this short metadata lease.
pdf_range :: proc(provider: Provider, key: Key, allocator: runtime.Allocator) -> (page_catalog.Page_Range, Error) {
	if allocator.procedure == nil {return {},.Invalid}
	pdf: Pdf_Renderer
	if err := pdf_init(&pdf,provider); err != .None {return {},err}
	defer pdf_destroy(&pdf)
	ptr, err := pdf_mount(&pdf,{key=key},allocator)
	if err != .None {return {},err}
	defer pdf_retire(&pdf,ptr)
	slot := (^Pdf_Slot)(ptr)
	return {slot.lo,slot.hi},.None
}
