#+build darwin
// Package pdf_source is a native macOS PDF page source built from CoreGraphics (document
// bytes, geometry, raster, image placements) and PDFKit (page and region text, match, text range and word
// geometry). It implements Emaki's page.Page_Source callbacks. Only Odin and public system
// frameworks are used.
//
// Thread model: see design.md. Any number of threads may call a live Source concurrently. CG
// access (scanning, drawing) is serialized per source by cg_mu, PDFKit access (lazy creation,
// pages, selections) by kit_mu, and supplied text by text_mu. These locks are never nested.
// The owner stops new calls and joins all users before close. Shared allocators must support
// concurrent use. Allocators used while copying or querying text must not call back into it.
package pdf_source

import pdf "../../vendor/odin-pdf"

import "base:runtime"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import page "../page"

// One owning handle. Pass by value as a borrow; never close a copy.
Source :: struct {
	state: rawptr,
}

Open_Error :: enum u8 {
	None,
	Invalid_Document,
	Locked,
	Invalid_Page_Count,
	Missing_Page,
	Backend,
}

// New policy: one output is bounded to 256 MiB.
MAX_RASTER_SIDE :: u32(32_768)
MAX_RASTER_PIXELS :: u64(67_108_864)

// Private state published only when complete, at a stable heap address.
@(private)
State :: struct {
	allocator: runtime.Allocator,
	id:        u64,
	sha:       Maybe([32]u8),
	document: pdf.Document,
	// Immutable by-value borrow taken at open before publication; never closed. Outline reads
	// it so it cannot race the lazy PDFKit field written into `document` under kit_mu.
	outline_doc: pdf.Document,
	pages:    []Page_Info, // immutable after open
	table:     page.Page_Source_Table,
	cg_mu:     sync.Mutex,
	// atomic, counted by test builds only: outline found cg_mu held, and outline got inside it.
	outline_contended: int,
	outline_entered:   int,
	kit_mu:    sync.Mutex,
	kit_state: u8, // 0 untried, 1 available, 2 unavailable
	text_mu: sync.Mutex,
	supplied: []^Layer_Owner, // lifetime: state owns the table and each populated slot
	text_rev: u64, // atomic; writes serialized by text_mu
}

@(private)
KIT_UNTRIED :: u8(0)
@(private)
KIT_READY :: u8(1)
@(private)
KIT_UNAVAILABLE :: u8(2)

// Immutable per-page facts cached at open.
@(private)
Page_Info :: struct {
	meta:     page.Page_Meta, // zero size when geometry is unusable
	usable:   bool,
	box_kind: Box_Kind,
	box:      Rect, // effective box in PDF user space
	w, h:     f64, // displayed size promoted from the f32 metadata
	t:        Affine, // page space to bottom-left display space
}

// Private injection points for tests and replay. Zero value means production behaviour.
@(private)
Hooks :: struct {
	before_lock: ^sync.Wait_Group, // test-only rendezvous after bitmap allocation
	page_count:       proc(actual: uint) -> uint,
	fail_srgb:        bool,
	fail_context:     bool,
	fail_kit_create:  bool,
	after_lock:       proc(), // render: after the CG lock and the second cancellation check
	after_draw:       proc(), // render: after drawing, before the last cancellation check
	range_step:       proc(),
	// lifetime: the calling test owns this rendezvous until the worker has joined.
	range_before_lock: ^sync.Wait_Group,
	fail_scan_nil:    bool, // scan: behave as if CGPDFOperatorTableCreate returned nil
}

// Per thread, so a test that injects a failure cannot disturb another thread's calls.
@(private)
@(thread_local)
hooks: Hooks

@(private)
state_of :: proc(raw: rawptr) -> ^State {
	return cast(^State)raw
}

@(private)
make_page_info :: proc(pg: Rawref) -> Page_Info {
	info := Page_Info {
		meta = page.Page_Meta{kind = page.source_kind_pdf()},
	}
	crop := CGPDFPageGetBoxRect(pg, i32(Box_Kind.Crop))
	media := CGPDFPageGetBoxRect(pg, i32(Box_Kind.Media))
	kind, box := select_box(crop, media)
	raw_rotation := CGPDFPageGetRotationAngle(pg)
	w, h, ok := display_size(box, raw_rotation)
	if !ok {
		return info
	}
	pw, ph := f64(w), f64(h)
	t := CGPDFPageGetDrawingTransform(pg, i32(kind), Rect{Point{0, 0}, Size{pw, ph}}, 0, true)
	if !affine_invertible(t) {
		return info
	}
	info.meta.width, info.meta.height = w, h
	info.usable = true
	info.box_kind = kind
	info.box = box
	info.w, info.h = pw, ph
	info.t = t
	return info
}

@(private)
state_destroy :: proc(st: ^State) {
	pdf.close(&st.document)
	allocator := st.allocator
	for o in st.supplied {
		if o != nil {layer_owner_release(o)}
	}
	delete(st.supplied, allocator)
	delete(st.pages, allocator)
	free(st, allocator)
}

// Open a PDF from caller-supplied bytes. The bytes are copied; the caller may overwrite or
// free them after return. content_sha is the caller's digest of bytes and is not verified.
// On failure the result Source is zero.
open_bytes :: proc(bytes: []u8, allocator := context.allocator, content_sha: Maybe([32]u8) = nil) -> (source: Source, err: Open_Error, res: page.Resource_Error) {
	NS.scoped_autoreleasepool()
	if len(bytes) == 0 {
		return {}, .Invalid_Document, .None
	}
	st, nerr := new(State, allocator)
	if nerr != nil {
		return {}, .None, page.resource_from_alloc(nerr)
	}
	if st == nil { return {}, .None, .Out_Of_Memory }
	st.allocator = allocator
	st.id = fnv1a_64(bytes)
	st.sha = content_sha
	doc, facts := pdf.open_bytes(bytes, {allow_unlocked_encrypted=true})
	st.document = doc
	st.outline_doc = doc
	if facts.status != .Ok {
		state_destroy(st)
		if facts.status == .Encrypted {return {}, .Locked, .None}
		if facts.status == .No_Memory {return {}, .Backend, .None}
		return {}, .Invalid_Document, .None
	}
	count := uint(facts.page_count)
	if hooks.page_count != nil {
		count = hooks.page_count(count)
	}
	// Validate before allocating metadata.
	if count == 0 || u64(count) > u64(max(u32)) {
		state_destroy(st)
		return {}, .Invalid_Page_Count, .None
	}
	if count > uint(max(int)) / size_of(Page_Info) {
		state_destroy(st)
		return {}, .None, .Overflow
	}
	pages, perr := make([]Page_Info, int(count), allocator)
	if perr != nil {
		state_destroy(st)
		return {}, .None, page.resource_from_alloc(perr)
	}
	if raw_data(pages) == nil {
		state_destroy(st)
		return {}, .None, .Out_Of_Memory
	}
	st.pages = pages
	for i in 0 ..< int(count) {
		pg := pdf.darwin_cg_page(&st.document, u32(i) + 1)
		if pg == nil {
			state_destroy(st)
			return {}, .Missing_Page, .None
		}
		st.pages[i] = make_page_info(pg)
	}
	st.table = page.Page_Source_Table {
		source_id     = cb_source_id,
		page_count    = cb_page_count,
		page_meta     = cb_page_meta,
		text_layer    = cb_text_layer,
		image_regions = cb_image_regions,
		render        = cb_render,
		text_boxes    = cb_text_boxes,
	}
	return Source{state = st}, .None, .None
}

// Release everything. Clears the handle; tolerates a nil or zero handle. The owner must have
// joined every user first. All views and Source copies expire here; leases stay valid.
close :: proc(source: ^Source) {
	if source == nil || source.state == nil {
		return
	}
	NS.scoped_autoreleasepool()
	st := state_of(source.state)
	source^ = {}
	state_destroy(st)
}

// Borrowed view backed by the source's own procedure table. A zero Source yields a zero view;
// never dispatch through a zero view.
page_source :: proc(source: Source) -> page.Page_Source {
	if source.state == nil {
		return {}
	}
	st := state_of(source.state)
	return page.Page_Source{state = source.state, table = &st.table}
}

// ---------------------------------------------------------------------------------------
// Table callbacks

@(private)
cb_source_id :: proc(raw: rawptr) -> u64 {
	return state_of(raw).id
}

@(private)
cb_page_count :: proc(raw: rawptr) -> u32 {
	return u32(len(state_of(raw).pages))
}

@(private)
cb_page_meta :: proc(raw: rawptr, index: u32) -> (page.Page_Meta, bool) {
	st := state_of(raw)
	if int(index) >= len(st.pages) {
		return {}, false
	}
	return st.pages[index].meta, true
}

@(private)
cb_text_layer :: proc(raw: rawptr, index: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	return text_layer_lease(state_of(raw), index, allocator)
}

@(private)
cb_image_regions :: proc(raw: rawptr, index: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return image_region_lease(state_of(raw), index, allocator)
}

@(private)
cb_render :: proc(raw: rawptr, index, width_px, height_px: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	return render_page(state_of(raw), index, width_px, height_px, cancel, allocator)
}

// ---------------------------------------------------------------------------------------
// Public text helpers

// Untrimmed page text from the supplied layer or PDFKit. A present empty string has no allocation. Nil or invalid
// encoding is absent. Delete a nonempty text with delete(text, allocator).
extract_page_text :: proc(source: Source, index: u32, allocator := context.allocator) -> (text: string, present: bool, res: page.Resource_Error) {
	if source.state == nil {
		return "", false, .None
	}
	return page_text(state_of(source.state), index, allocator)
}

// Text selected by a normalized top-left region, trimmed of Unicode whitespace; absent when
// empty, malformed or zero-area rectangles, or unavailable native and supplied text.
extract_region_text :: proc(source: Source, index: u32, rect: page.Norm_Rect, allocator := context.allocator) -> (text: string, present: bool, res: page.Resource_Error) {
	if source.state == nil {
		return "", false, .None
	}
	return region_text(state_of(source.state), index, rect, allocator)
}

// Display boxes of every case-insensitive occurrence of query, one per visible line fragment.
// Delete a nonempty result with delete(rects, allocator).
locate_text :: proc(source: Source, index: u32, query: string, allocator := context.allocator) -> (rects: []page.Norm_Rect, res: page.Resource_Error) {
	if source.state == nil {
		return nil, .None
	}
	return locate_matches(state_of(source.state), index, query, allocator)
}

// Return the caller-supplied SHA-256, if any, for the immutable snapshot.
content_sha :: proc(source: Source) -> (sha: [32]u8, ok: bool) {
	if source.state == nil {return {}, false}
	return state_of(source.state).sha.([32]u8)
}

// Immutable binary snapshot used by the renderer. Borrow only until close.
// The result is arbitrary bytes, not UTF-8. Never write through the view.
snapshot_bytes :: proc(source: Source) -> string {
	if source.state == nil { return "" }
	data := state_of(source.state).document.data
	if data == nil { return "" }
	n := CFDataGetLength(data)
	bytes := CFDataGetBytePtr(data)
	if bytes == nil || n <= 0 { return "" }
	return string(bytes[:n])
}

@(private)
cb_text_boxes :: proc(raw: rawptr, index: u32, place: page.Text_Place, out: []page.Norm_Rect,
	cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (int, page.Boxes_Status, page.Resource_Error) {
	return range_boxes(state_of(raw), index, place, out, cancel, allocator)
}
