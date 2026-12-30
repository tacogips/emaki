#+build darwin
// Package pdf_embed: interactive "pdf-page" and "pdf-book" embeds for an external host.
//
// The package composes element_host (admission, revisions, mounts, retirement), the PDF
// renderer of element_host for page pixels and pdf_reader for hosted books. It owns no
// cache, renderer or document. See design.md for the contract. All operations run on one
// owner thread and a callback that re-enters the same Embeds value gets .Busy.
//
// A book hosts either a pdf_reader.Reader or, for `view=catalog`, a catalog_view child
// (catalog.odin). A cropped book reads a derived source from the shared, refcounted crop
// adapter (crop.odin) that the host's Derive callback names. Without that callback a cropped
// book resolves to an explicit fallback and never ignores its crop.
package pdf_embed

import "base:runtime"
import cv "../catalog_view"
import eh "../element_host"
import page "../page"
import pcat "../page_catalog"
import pc "../pdf_cache"
import rd "../pdf_reader"

Error :: enum u8 {
	None,
	Invalid, // nil receiver, bad argument or wrong kind of slot
	Busy, // re-entry during an operation
	Closed, // not initialized or destroyed
	In_Use, // already initialized
	Stale, // token, capture or frame of an older binding
	Hidden, // not effectively visible
	No_Layout, // geometry was not provided
	Out_Of_Range,
	Overflow,
	Out_Of_Memory,
	Backend, // a source, reader or renderer refused
	Pending, // teardown with pending GPU leases
	No_Gpu, // init received no host GPU resources
}

// Token is a checked opaque handle for the current binding of one slot.
Token :: struct {
	host: eh.Host,
	uid:  u64,
	igen: u64,
}

// Capture identifies one gesture. The zero value means none.
Capture :: struct {
	uid:    u64,
	serial: u64,
}

Fallback :: struct {
	err:    eh.Error,
	reason: eh.Placeholder_Reason,
	label:  string, // static
}

Resolved :: struct {
	token:      Token,
	kind:       page.Embed_Kind,
	element_id: u64,
	source_id:  u64,
	lo, hi:     u32, // absolute half-open range
}

// Resolution carries either a current token or an explicit fallback.
Resolution :: struct {
	ok:       bool,
	resolved: Resolved,
	fallback: Fallback,
}

Input :: struct {
	consumed:     bool,
	dirty:        bool,
	focus:        bool,
	capture:      Capture,
	activated:    Maybe(u32), // absolute page
	page_changed: Maybe(u32), // absolute page
	selection:    Maybe(page.Selection_Extracted), // caller runs page.selection_destroy
	err:          Error,
}

Snapshot :: struct {
	kind:             page.Embed_Kind,
	element_id:       u64,
	source_id:        u64,
	lo, hi:           u32,
	page:             u32, // absolute current page
	tool:             rd.Tool,
	visible:          bool, // effective visibility
	has_layout:       bool,
	capture_active:   bool,
	points:           int,
	can_scroll_up:    bool,
	can_scroll_down:  bool,
	highlights:       int,
	content, visible_rect: Rect,
}

Choose :: enum u8 {
	Done,
	Deferred,
}

// Slot_State names the child of a mounted slot. It is published only once that child is set
// up, and Empty is the state before that and after the child closed.
Slot_State :: enum u8 {
	Empty,
	Page, // "pdf-page": no child
	Reader, // "pdf-book": reader
	Catalog, // "pdf-book" with view=catalog: catalog_owner and catalog
}

Slot :: struct {
	e:             ^Embeds,
	allocator:     runtime.Allocator,
	host:          eh.Host,
	uid:           u64,
	igen:          u64,
	element_id:    u64,
	pdf_mount:     rawptr, // opaque element_host mount
	source:        page.Page_Source, // borrowed from the lease until retire; the original
	child_source:  page.Page_Source, // what a book child reads: source, or the crop adapter's
	crop_adapter:  ^Crop_Adapter, // cropped book: one reference of the shared adapter
	source_id:     u64, // the original source, also for a cropped book
	state:         Slot_State,
	count:         u32,
	lo, hi:        u32,
	crop:          page.Norm_Rect,
	host_visible:  bool,
	slot_visible:  bool,
	tool:          rd.Tool,
	has_layout:    bool,
	content:       Rect, // uncut fitted content
	clip:          Rect, // visible clip of the content
	slot_rect:     Rect,
	cap_serial:    u64,
	cap_active:    bool,
	points:        [dynamic]page.Norm_Pt, // page tool: absolute page samples
	highlights:    []page.Page_Highlight,
	reader:        rd.Reader, // book: stable address, noncopyable
	catalog_owner: cv.Owner, // book view=catalog: stable address inside the slot
	catalog:       cv.Handle,
	catalog_cap:   cv.Capture_Id, // child capture of the active gesture
	scale:         f64, // catalog book: device pixel ratio of the last layout
	host_target:   Maybe(Host_Target), // catalog book: caller target frame of the last layout
	vis_failed:    bool, // the child refused a visibility transition: fail closed
	target_page:   u32, // book: chosen absolute page
	pending_target: bool, // book: choice waits for visibility and layout
	paint_gen:     u64, // changes with every state a prepared GPU frame snapshots, see gpu.odin
}

Embeds :: struct {
	self:        ^Embeds,
	allocator:   runtime.Allocator,
	user:        eh.Provider,
	cache:       ^pc.Page_Bitmap_Cache,
	reg:         ^rd.Registry,
	registry:    eh.Registry,
	pdf:         eh.Pdf_Renderer,
	renderer:    eh.Renderer,
	slots:       [dynamic]^Slot,
	derive:      Derive, // derived source IDs of cropped books
	adapters:    [dynamic]^Crop_Adapter, // shared crop adapters, see crop.odin
	next_uid:    u64,
	busy:        bool,
	want_pixels: bool,
	acquires:    int,
	drops:       int,
	gpu:         ^rd.Gpu, // borrowed host GPU resources, nil for a headless value
	frames:      [dynamic]^Gpu_Frame, // live GPU frames, see gpu.odin
	next_frame:  u64,
	page_live:   int, // Page frames holding a texture until poll retires them
	gstats:      Gpu_Stats,
	inject:      Gpu_Inject,
}

// ---------------------------------------------------------------------------
// Forwarding provider and renderer callbacks

@(private)
fwd_acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	e := cast(^Embeds)user
	lease, err := e.user.acquire(e.user.user, src, allocator)
	if lease.handle != nil {
		e.acquires += 1
	}
	return lease, err
}

@(private)
fwd_drop :: proc(user: rawptr, handle: rawptr) {
	e := cast(^Embeds)user
	e.drops += 1
	e.user.drop(e.user.user, handle)
}

@(private)
cb_draw :: proc(user: rawptr, kind, payload: string, req: eh.Request) -> (eh.Result, eh.Error) {
	return {}, .Needs_Context
}

@(private)
slot_free :: proc(s: ^Slot) {
	delete(s.points)
	free_copy(s.highlights, s.allocator)
	allocator := s.allocator
	free(s, allocator)
}

@(private)
resource_error :: proc(res: page.Resource_Error) -> eh.Error {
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
cb_mount :: proc(user: rawptr, ctx: eh.Context, allocator: runtime.Allocator) -> (rawptr, eh.Error) {
	e := cast(^Embeds)user
	handle, mounted, err := eh.pdf_mount_described(&e.pdf, ctx, allocator)
	if err != .None {
		return nil, err
	}
	retire_pdf := true
	defer if retire_pdf {
		e.pdf.renderer.retire(e.pdf.renderer.user, handle)
	}
	t := mounted.source.table
	if t.text_layer == nil || t.image_regions == nil {
		return nil, .Invalid_Source
	}
	s, merr := new(Slot, allocator)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	s.e = e
	s.allocator = allocator
	s.host = ctx.host
	s.element_id = ctx.key.id
	s.pdf_mount = handle
	s.source = mounted.source
	s.source_id = mounted.source_id
	s.count = mounted.count
	s.lo = mounted.lo
	s.hi = mounted.hi
	s.crop = FULL_CROP
	s.host_visible = true
	s.slot_visible = true
	s.target_page = mounted.lo
	s.points = make([dynamic]page.Norm_Pt, 0, 0, allocator)
	book := mounted.kind == .Pdf_Book
	crop_book := false
	if c, ok := mounted.crop.?; ok {
		s.crop = c
		if book {
			// A cropped book needs a derived source. Without one it fails visibly.
			crop_book = true
			if e.derive.id == nil {
				slot_free(s)
				return nil, .Invalid_Spec
			}
		}
	}
	if !crop_valid(s.crop) {
		slot_free(s)
		return nil, .Invalid_Spec
	}
	if e.next_uid == max(u64) {
		slot_free(s)
		return nil, .Overflow
	}
	s.child_source = s.source
	if !crop_book && crop_original_conflicts(e, s.source_id) {
		slot_free(s)
		return nil, .Invalid_Source
	}
	if !book {
		s.state = .Page
	} else {
		if e.reg == nil || e.cache == nil {
			slot_free(s)
			return nil, .Unavailable
		}
		if crop_book {
			ad, aerr := crop_acquire(e, mounted.name, mounted.source, s.crop)
			if aerr != .None {
				slot_free(s)
				return nil, aerr
			}
			s.crop_adapter = ad
			s.child_source = ad.source
		}
		cerr := catalog_mount(s, e.reg, allocator) if mounted.view == .Catalog else reader_mount(s, allocator)
		if cerr != .None {
			crop_release(s)
			slot_free(s)
			return nil, cerr
		}
	}
	e.next_uid += 1
	s.uid = e.next_uid
	s.igen = 1
	if _, aerr := append(&e.slots, s); aerr != nil {
		child_close(s)
		crop_release(s)
		slot_free(s)
		return nil, .Out_Of_Memory
	}
	retire_pdf = false
	return s, .None
}

// reader_mount opens the Reader child over the leased source for the absolute range
// [lo, hi). On failure nothing stays open.
@(private)
reader_mount :: proc(s: ^Slot, allocator: runtime.Allocator) -> eh.Error {
	if rerr := rd.reader_init(&s.reader, s.e.cache, s.e.reg, s.child_source, allocator); rerr != .None {
		return .Out_Of_Memory if rerr == .Allocation else .Backend
	}
	if rd.reader_set_range(&s.reader, s.lo, s.hi) != .None {
		rd.reader_release(&s.reader)
		return .Backend
	}
	s.state = .Reader
	return .None
}

// child_close closes the child of the slot exactly once. It is the cache barrier of the
// slot's crop reference, so it runs before crop_release.
@(private)
child_close :: proc(s: ^Slot) {
	switch s.state {
	case .Reader:
		rd.reader_release(&s.reader)
	case .Catalog:
		catalog_release(s)
	case .Empty, .Page:
	}
	s.state = .Empty
}

// slot_kind is the public kind of a published slot.
@(private)
slot_kind :: proc(s: ^Slot) -> page.Embed_Kind {
	return .Pdf_Page if s.state == .Page else .Pdf_Book
}

@(private)
cb_retire :: proc(user: rawptr, slot_ptr: rawptr) {
	e := cast(^Embeds)user
	s := cast(^Slot)slot_ptr
	for i in 0 ..< len(e.slots) {
		if e.slots[i] == s {
			ordered_remove(&e.slots, i)
			break
		}
	}
	// Invalidate first so no token or capture survives the release below.
	s.uid = 0
	s.igen += 1
	s.cap_active = false
	child_close(s)
	// Closing the child above is the cache barrier of this reference. The shared crop
	// state is released only after it.
	crop_release(s)
	e.pdf.renderer.retire(e.pdf.renderer.user, s.pdf_mount)
	slot_free(s)
}

@(private)
cb_draw_element :: proc(user: rawptr, ctx: eh.Context, slot_ptr: rawptr, req: eh.Request) -> (eh.Result, eh.Error) {
	e := cast(^Embeds)user
	s := cast(^Slot)slot_ptr
	if e.want_pixels {
		return e.pdf.renderer.draw_element(e.pdf.renderer.user, ctx, s.pdf_mount, req)
	}
	if s.state == .Page {
		if req.index != 0 {
			return {}, .Out_Of_Range
		}
	} else if req.index >= u64(s.hi - s.lo) {
		return {}, .Out_Of_Range
	}
	return eh.Result{tag = .Token, token = s.uid}, .None
}

@(private)
cb_visibility :: proc(user: rawptr, slot_ptr: rawptr, visible: bool) {
	s := cast(^Slot)slot_ptr
	s.host_visible = visible
	s.igen += 1
	cancel_capture(s)
	sync_visible(s)
}

// ---------------------------------------------------------------------------
// Lifecycle

// init registers one interactive renderer for both kinds. e must keep its address until
// destroy. cache and reg may be nil when only pages are used. derive supplies the source ID
// of a cropped book and may be zero, which leaves such books as an explicit fallback. It
// must return a stable, collision free ID per original source ID and crop.
//
// gpu is the host's ready rd.Gpu. It must outlive e and every frame prepared from it. Without
// it prepare returns .No_Gpu while the CPU frames and all input calls still work.
init :: proc(e: ^Embeds, allocator: runtime.Allocator, provider: eh.Provider, cache: ^pc.Page_Bitmap_Cache = nil, reg: ^rd.Registry = nil, derive: Derive = {}, gpu: ^rd.Gpu = nil) -> Error {
	if e == nil {
		return .Invalid
	}
	if e.self != nil {
		return .In_Use
	}
	if allocator.procedure == nil || provider.acquire == nil || provider.drop == nil {
		return .Invalid
	}
	if (cache == nil) != (reg == nil) {
		return .Invalid
	}
	if gpu != nil && !gpu.ready {
		return .Invalid
	}
	e^ = {}
	e.allocator = allocator
	e.user = provider
	e.cache = cache
	e.reg = reg
	e.derive = derive
	e.gpu = gpu
	if eh.init(&e.registry, allocator) != .None {
		e^ = {}
		return .Out_Of_Memory
	}
	if eh.pdf_init(&e.pdf, eh.Provider{user = e, acquire = fwd_acquire, drop = fwd_drop}) != .None {
		eh.destroy(&e.registry)
		e^ = {}
		return .Invalid
	}
	e.renderer = eh.Renderer {
		user         = e,
		draw         = cb_draw,
		mount        = cb_mount,
		draw_element = cb_draw_element,
		retire       = cb_retire,
		visibility   = cb_visibility,
	}
	e.slots = make([dynamic]^Slot, 0, 0, allocator)
	e.adapters = make([dynamic]^Crop_Adapter, 0, 0, allocator)
	e.frames = make([dynamic]^Gpu_Frame, 0, 0, allocator)
	if eh.register(&e.registry, "pdf-page", &e.renderer) != .None {
		eh.pdf_destroy(&e.pdf)
		eh.destroy(&e.registry)
		delete(e.slots)
		delete(e.adapters)
		delete(e.frames)
		e^ = {}
		return .Out_Of_Memory
	}
	if eh.register(&e.registry, "pdf-book", &e.renderer) != .None {
		eh.unregister(&e.registry, "pdf-page")
		eh.pdf_destroy(&e.pdf)
		eh.destroy(&e.registry)
		delete(e.slots)
		delete(e.adapters)
		delete(e.frames)
		e^ = {}
		return .Out_Of_Memory
	}
	e.self = e
	return .None
}

@(private)
enter :: proc(e: ^Embeds) -> Error {
	if e == nil {
		return .Invalid
	}
	if e.self != e {
		return .Closed
	}
	if e.busy {
		return .Busy
	}
	e.busy = true
	return .None
}

@(private)
leave :: proc(e: ^Embeds) {
	e.busy = false
}

// pending counts GPU work that still holds leases: Book tickets and frames of the registry
// plus the Page frames that hold an uploaded texture.
pending :: proc(e: ^Embeds) -> int {
	if e == nil {
		return 0
	}
	n := e.page_live
	if e.reg != nil {
		_, inflight, live := rd.registry_pending(e.reg)
		n += inflight + live
	}
	return n
}

// The class of a failed page job. .None never reaches the caller as an error.
@(private)
poll_error :: proc(res: page.Resource_Error) -> Error {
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

// poll drains finished GPU work. It returns the number of leases still pending. A frame that
// was prepared but never submitted or aborted stays pending until the caller resolves it.
poll :: proc(e: ^Embeds) -> (left: int, err: Error) {
	if err = enter(e); err != .None {
		return 0, err
	}
	defer leave(e)
	gpu_retire_pages(e)
	if e.reg == nil {
		return pending(e), .None
	}
	if _, res := rd.registry_poll(e.reg); res != .None {
		return pending(e), poll_error(res)
	}
	rd.registry_retire_done(e.reg)
	return pending(e), .None
}

// destroy closes the remaining hosts and then the renderer. It refuses while GPU
// leases are pending and changes nothing in that case.
destroy :: proc(e: ^Embeds) -> Error {
	if e == nil {
		return .Invalid
	}
	if e.self == nil {
		return .None
	}
	if e.busy {
		return .Busy
	}
	if pending(e) > 0 {
		return .Pending
	}
	e.busy = true
	eh.destroy(&e.registry)
	eh.pdf_destroy(&e.pdf)
	delete(e.slots)
	delete(e.adapters)
	delete(e.frames)
	e^ = {}
	return .None
}

open :: proc(e: ^Embeds) -> (eh.Host, Error) {
	if err := enter(e); err != .None {
		return {}, err
	}
	defer leave(e)
	h, herr := eh.open(&e.registry)
	return h, host_error(herr)
}

report :: proc(e: ^Embeds, h: eh.Host, rev: u64, keys: []eh.Key) -> Error {
	if err := enter(e); err != .None {
		return err
	}
	defer leave(e)
	return host_error(eh.report(&e.registry, h, rev, keys))
}

set_host_visible :: proc(e: ^Embeds, h: eh.Host, rev: u64, visible: bool) -> Error {
	if err := enter(e); err != .None {
		return err
	}
	defer leave(e)
	return host_error(eh.set_visible(&e.registry, h, rev, visible))
}

release :: proc(e: ^Embeds, h: eh.Host) -> Error {
	if err := enter(e); err != .None {
		return err
	}
	defer leave(e)
	return host_error(eh.release(&e.registry, h))
}

@(private)
host_error :: proc(err: eh.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Stale, .Closed:
		return .Stale
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Busy:
		return .Busy
	case .Hidden:
		return .Hidden
	}
	return .Invalid
}

// ---------------------------------------------------------------------------
// Resolution

fallback_of :: proc(err: eh.Error) -> Fallback {
	reason: eh.Placeholder_Reason
	#partial switch err {
	case .Missing:
		reason = .Missing
	case .Needs_Context:
		reason = .Needs_Context
	case .Invalid_Spec:
		reason = .Invalid_Spec
	case .Invalid_Source:
		reason = .Invalid_Source
	case .Unavailable:
		reason = .Unavailable
	case .Out_Of_Range:
		reason = .Out_Of_Range
	case .Backend:
		reason = .Backend
	case:
		reason = .Callback
	}
	return Fallback{err = err, reason = reason, label = eh.placeholder_label(reason)}
}

// resolve returns the current token of a reported key or an explicit fallback.
// local selects the page of a book and must be zero for a page.
resolve :: proc(e: ^Embeds, ctx: eh.Context, local: u64) -> Resolution {
	if err := enter(e); err != .None {
		return Resolution{fallback = Fallback{err = .Callback, reason = .Callback, label = eh.placeholder_label(.Callback)}}
	}
	defer leave(e)
	e.want_pixels = false
	res, err := eh.render_element(&e.registry, ctx, eh.Request{width = 1, height = 1, index = local, allocator = e.allocator})
	defer eh.result_destroy(&res)
	if err != .None {
		return Resolution{fallback = fallback_of(err)}
	}
	s := find_uid(e, res.token)
	if s == nil || s.host != ctx.host || s.element_id != ctx.key.id {
		return Resolution{fallback = fallback_of(.Callback)}
	}
	return Resolution {
		ok = true,
		resolved = Resolved{token = Token{s.host, s.uid, s.igen}, kind = slot_kind(s), element_id = s.element_id, source_id = s.source_id, lo = s.lo, hi = s.hi},
	}
}

@(private)
find_uid :: proc(e: ^Embeds, uid: u64) -> ^Slot {
	if uid == 0 {
		return nil
	}
	for s in e.slots {
		if s.uid == uid {
			return s
		}
	}
	return nil
}

@(private)
slot_of :: proc(e: ^Embeds, t: Token) -> ^Slot {
	s := find_uid(e, t.uid)
	if s == nil || s.igen != t.igen || s.host != t.host {
		return nil
	}
	return s
}

@(private)
effective :: proc(s: ^Slot) -> bool {
	return s.host_visible && s.slot_visible && !s.vis_failed
}

@(private)
sync_visible :: proc(s: ^Slot) {
	switch s.state {
	case .Catalog:
		catalog_sync_visible(s)
	case .Reader:
		rd.reader_set_visible(&s.reader, effective(s))
		if s.pending_target && effective(s) && s.has_layout {
			apply_target(s)
		}
	case .Empty, .Page:
	}
}

@(private)
cancel_capture :: proc(s: ^Slot) {
	s.cap_active = false
	clear(&s.points)
	switch s.state {
	case .Reader:
		rd.reader_cancel_drag(&s.reader)
	case .Catalog:
		catalog_cancel(s)
	case .Empty, .Page:
	}
}

// ---------------------------------------------------------------------------
// Slot state

set_visible :: proc(e: ^Embeds, t: Token, visible: bool) -> Error {
	if err := enter(e); err != .None {
		return err
	}
	defer leave(e)
	s := slot_of(e, t)
	if s == nil {
		return .Stale
	}
	if s.slot_visible != visible {
		s.slot_visible = visible
		cancel_capture(s)
		sync_visible(s)
	}
	return .None
}

set_tool :: proc(e: ^Embeds, t: Token, tool: rd.Tool) -> Error {
	if err := enter(e); err != .None {
		return err
	}
	defer leave(e)
	s := slot_of(e, t)
	if s == nil {
		return .Stale
	}
	cancel_capture(s)
	s.paint_gen += 1
	s.tool = tool
	switch s.state {
	case .Reader:
		if rd.reader_set_tool(&s.reader, tool) != .None {
			return .Backend
		}
	case .Catalog:
		return catalog_set_tool(s, tool)
	case .Empty, .Page:
	}
	return .None
}

// layout provides the slot rectangle and the visible clip in logical points.
// A page fits its crop inside the slot. A changed geometry cancels a capture.
// The scale is the device pixel ratio of the target and only a catalog book uses it.
layout :: proc(e: ^Embeds, t: Token, slot: Rect, clip: Rect, scale: f64 = 1, host: Maybe(Host_Target) = nil) -> Error {
	if err := enter(e); err != .None {
		return err
	}
	defer leave(e)
	s := slot_of(e, t)
	if s == nil {
		return .Stale
	}
	if !rect_has_area(slot) || !rect_finite(clip) {
		cancel_capture(s)
		s.has_layout = false
		return .Invalid
	}
	if s.state != .Page {
		if s.has_layout && s.slot_rect == slot && s.clip == clip && (s.state != .Catalog || (s.scale == scale && s.host_target == host)) {
			return .None
		}
		cancel_capture(s)
		v := rect_intersect(slot, clip)
		if s.state == .Catalog {
			s.paint_gen += 1 // a changed host target frame retires prepared frames
			if cerr := catalog_layout(s, slot, clip, scale, host); cerr != .None {
				return cerr
			}
			s.slot_rect, s.clip, s.content, s.scale, s.host_target = slot, clip, v, scale, host
			s.has_layout = true
			if s.pending_target && catalog_ready(s) {
				apply_target(s)
			}
			return .None
		}
		if rd.reader_set_bounds(&s.reader, true, rd.Rect{v.x, v.y, v.w, v.h}) != .None {
			return .Invalid
		}
		s.slot_rect, s.clip, s.content = slot, clip, v
		s.has_layout = true
		if s.pending_target && effective(s) {
			apply_target(s)
		}
		return .None
	}
	meta, ok := page.page_source_page_meta(s.source, s.lo)
	if !ok || !(meta.width > 0) || !(meta.height > 0) {
		return .Backend
	}
	cw := meta.width * f32(s.crop.x1 - s.crop.x0) / 10000
	ch := meta.height * f32(s.crop.y1 - s.crop.y0) / 10000
	content, fit := fit_content(slot, cw, ch)
	if !fit {
		cancel_capture(s)
		s.has_layout = false
		return .Invalid
	}
	vis := rect_intersect(content, clip)
	if !s.has_layout || s.content != content || s.clip != vis {
		cancel_capture(s)
	}
	s.slot_rect, s.content, s.clip = slot, content, vis
	s.has_layout = true
	return .None
}

// set_highlights replaces the highlights with a copy. An empty slice clears them.
set_highlights :: proc(e: ^Embeds, t: Token, hs: []page.Page_Highlight) -> Error {
	if err := enter(e); err != .None {
		return err
	}
	defer leave(e)
	s := slot_of(e, t)
	if s == nil {
		return .Stale
	}
	fresh, ok := copy_highlights(hs, s.allocator)
	if !ok {
		return .Out_Of_Memory
	}
	// A cropped book child lives in crop space. The caller's highlights stay full page.
	child_hs := hs
	if s.crop_adapter != nil {
		projected, pok := project_highlights(hs, s.crop, s.allocator)
		if !pok {
			free_copy(fresh, s.allocator)
			return .Out_Of_Memory
		}
		child_hs = projected
	}
	defer if s.crop_adapter != nil {
		free_copy(child_hs, s.allocator)
	}
	switch s.state {
	case .Reader:
		if rd.reader_set_highlights(&s.reader, child_hs) != .None {
			free_copy(fresh, s.allocator)
			return .Backend
		}
	case .Catalog:
		if cerr := catalog_highlights(s, child_hs); cerr != .None {
			free_copy(fresh, s.allocator)
			return cerr
		}
	case .Empty, .Page:
	}
	free_copy(s.highlights, s.allocator)
	s.highlights = fresh
	s.paint_gen += 1
	return .None
}

@(private)
copy_highlights :: proc(hs: []page.Page_Highlight, allocator: runtime.Allocator) -> (out: []page.Page_Highlight, ok: bool) {
	if len(hs) == 0 {
		return nil, true
	}
	out, _ = make([]page.Page_Highlight, len(hs), allocator)
	if out == nil {
		return nil, false
	}
	for h, i in hs {
		out[i] = h
		out[i].rects = nil
		if len(h.rects) > 0 {
			rs, err := make([]page.Norm_Rect, len(h.rects), allocator)
			if err != nil {
				// free_copy releases the copied rects and the outer slice exactly once.
				free_copy(out[:i], allocator)
				return nil, false
			}
			copy(rs, h.rects)
			out[i].rects = rs
		}
	}
	return out, true
}

@(private)
free_copy :: proc(hs: []page.Page_Highlight, allocator: runtime.Allocator) {
	for h in hs {
		if h.rects != nil {
			delete(h.rects, allocator)
		}
	}
	if hs != nil {
		delete(hs, allocator)
	}
}

// choose_page selects a local page of a book. A hidden or unlaid slot defers the choice.
choose_page :: proc(e: ^Embeds, t: Token, local: u32) -> (Choose, Error) {
	if err := enter(e); err != .None {
		return .Done, err
	}
	defer leave(e)
	s := slot_of(e, t)
	if s == nil {
		return .Done, .Stale
	}
	if s.state == .Page {
		if local != 0 {
			return .Done, .Invalid
		}
		return .Done, .None
	}
	n := s.hi - s.lo
	if local >= n {
		return .Done, .Out_Of_Range
	}
	old_target, old_pending := s.target_page, s.pending_target
	s.target_page = s.lo + local
	s.pending_target = true
	if s.state == .Catalog {
		if !catalog_ready(s) {
			return .Deferred, .None
		}
		c, err := apply_target(s)
		if err != .None {
			// A failed navigation keeps the old choice.
			s.target_page, s.pending_target = old_target, old_pending
		}
		return c, err
	}
	if !effective(s) || !s.has_layout {
		return .Deferred, .None
	}
	return apply_target(s)
}

@(private)
apply_target :: proc(s: ^Slot) -> (Choose, Error) {
	s.paint_gen += 1
	if s.state == .Catalog {
		if err := catalog_apply_target(s); err != .None {
			return .Done, err
		}
		s.pending_target = false
		return .Done, .None
	}
	s.pending_target = false
	if !rd.reader_go_to_page(&s.reader, s.target_page) {
		return .Done, .Backend
	}
	if rd.reader_snapshot(&s.reader).cur != s.target_page {
		return .Done, .Backend
	}
	return .Done, .None
}

// ---------------------------------------------------------------------------
// Input

@(private)
slot_page :: proc(s: ^Slot) -> u32 {
	switch s.state {
	case .Reader:
		return rd.reader_snapshot(&s.reader).cur
	case .Catalog:
		return catalog_page(s)
	case .Empty, .Page:
	}
	return s.lo
}

can_scroll :: proc(e: ^Embeds, t: Token, dir: rd.Scroll_Dir) -> bool {
	if enter(e) != .None {
		return false
	}
	defer leave(e)
	s := slot_of(e, t)
	if s == nil || !effective(s) {
		return false
	}
	if s.state == .Catalog {
		return catalog_can_scroll(s, dir)
	}
	if s.state != .Reader {
		return false
	}
	return rd.reader_can_scroll(&s.reader, dir)
}

// scroll forwards a wheel delta to a book. Blocked motion bubbles with consumed false.
scroll :: proc(e: ^Embeds, t: Token, delta_y: f32, unit: rd.Scroll_Unit) -> (out: Input) {
	if err := enter(e); err != .None {
		out.err = err
		return
	}
	defer leave(e)
	s := slot_of(e, t)
	if s == nil {
		out.err = .Stale
		return
	}
	if s.state == .Catalog && effective(s) {
		out = catalog_scroll(s, delta_y, unit)
		if out.consumed {
			s.paint_gen += 1
		}
		return
	}
	if s.state != .Reader || !effective(s) {
		return
	}
	r := rd.reader_scroll(&s.reader, delta_y, unit)
	if r.consumed {
		s.paint_gen += 1
	}
	return from_reader(s, r)
}

@(private)
from_reader :: proc(s: ^Slot, r: rd.Input_Result) -> (out: Input) {
	res := r
	out.consumed = res.consumed
	out.dirty = res.invalidate
	out.focus = res.focus
	if res.err != .None {
		out.err = .Backend
	}
	#partial switch res.event.kind {
	case .Page_Changed:
		out.page_changed = res.event.pageno
	case .Selection_Extracted:
		sel := res.event.selection
		sel.embed_id = s.element_id
		sel.source_rev = s.source_id
		out.selection = sel
		res.event.selection = {}
	}
	rd.event_destroy(&res.event)
	return
}

down :: proc(e: ^Embeds, t: Token, x, y: f32) -> (out: Input) {
	if err := enter(e); err != .None {
		out.err = err
		return
	}
	defer leave(e)
	s := slot_of(e, t)
	if s == nil {
		out.err = .Stale
		return
	}
	// A catalog needs Browse presses to activate a page. Other children ignore them.
	if !effective(s) || !s.has_layout || (s.tool == .Browse && s.state != .Catalog) {
		return
	}
	if s.cap_active {
		cancel_capture(s)
	}
	if s.cap_serial == max(u64) {
		out.err = .Overflow
		return
	}
	if s.state == .Catalog {
		return catalog_down(s, x, y)
	}
	if s.state == .Reader {
		r := rd.reader_mouse_down(&s.reader, {x, y})
		out = from_reader(s, r)
		if rd.reader_snapshot(&s.reader).drag_active {
			s.cap_serial += 1
			s.cap_active = true
			out.capture = Capture{s.uid, s.cap_serial}
		}
		return
	}
	if !rect_contains(s.clip, x, y) || !rect_has_area(s.clip) {
		return
	}
	pt, ok := sample_to_page(s.content, s.crop, x, y, false)
	if !ok {
		return
	}
	clear(&s.points)
	if _, aerr := append(&s.points, pt, pt); aerr != nil {
		clear(&s.points)
		out.err = .Out_Of_Memory
		return
	}
	s.cap_serial += 1
	s.cap_active = true
	out.capture = Capture{s.uid, s.cap_serial}
	out.consumed, out.dirty, out.focus = true, true, true
	return
}

@(private)
capture_ok :: proc(s: ^Slot, c: Capture) -> bool {
	return s.cap_active && c.uid == s.uid && c.serial == s.cap_serial && c.serial != 0
}

move :: proc(e: ^Embeds, t: Token, c: Capture, x, y: f32) -> (out: Input) {
	if err := enter(e); err != .None {
		out.err = err
		return
	}
	defer leave(e)
	s := slot_of(e, t)
	if s == nil {
		out.err = .Stale
		return
	}
	if !capture_ok(s, c) || !effective(s) || !s.has_layout {
		return
	}
	if !page.finite_f32(x) || !page.finite_f32(y) {
		cancel_capture(s)
		out.dirty = true
		return
	}
	if s.state == .Catalog {
		return catalog_move(s, x, y)
	}
	if s.state == .Reader {
		r := rd.reader_mouse_move(&s.reader, {x, y})
		out = from_reader(s, r)
		return
	}
	pt, _ := sample_to_page(s.content, s.crop, x, y, true)
	if !append_sample(s, pt) {
		cancel_capture(s)
		out.consumed, out.dirty, out.err = true, true, .Out_Of_Memory
		return
	}
	out.consumed, out.dirty = true, true
	return
}

@(private)
append_sample :: proc(s: ^Slot, pt: page.Norm_Pt) -> bool {
	if s.tool == .Text_Drag {
		resize(&s.points, 1)
		_, aerr := append(&s.points, pt)
		return aerr == nil
	}
	if len(s.points) >= MAX_POINTS {
		s.points[len(s.points) - 1] = pt
		return true
	}
	_, aerr := append(&s.points, pt)
	return aerr == nil
}

up :: proc(e: ^Embeds, t: Token, c: Capture, x, y: f32) -> (out: Input) {
	if err := enter(e); err != .None {
		out.err = err
		return
	}
	defer leave(e)
	s := slot_of(e, t)
	if s == nil {
		out.err = .Stale
		return
	}
	if !capture_ok(s, c) {
		return
	}
	if !effective(s) || !s.has_layout {
		cancel_capture(s)
		return
	}
	if s.state == .Catalog {
		if !page.finite_f32(x) || !page.finite_f32(y) {
			cancel_capture(s)
			out.consumed, out.dirty = true, true
			return
		}
		return catalog_up(s, x, y)
	}
	if s.state == .Reader {
		s.cap_active = false
		if page.finite_f32(x) && page.finite_f32(y) {
			rd.reader_mouse_move(&s.reader, {x, y})
		}
		if s.crop_adapter != nil {
			return crop_reader_up(s)
		}
		r := rd.reader_mouse_up(&s.reader)
		return from_reader(s, r)
	}
	if !page.finite_f32(x) || !page.finite_f32(y) {
		cancel_capture(s)
		out.consumed, out.dirty = true, true
		return
	}
	pt, _ := sample_to_page(s.content, s.crop, x, y, true)
	if !append_sample(s, pt) {
		cancel_capture(s)
		out.consumed, out.dirty, out.err = true, true, .Out_Of_Memory
		return
	}
	// Clear capture before extraction.
	buf: [4]page.Norm_Pt
	poly: []page.Norm_Pt
	pts := s.points[:]
	if s.tool == .Text_Drag && len(pts) >= 2 {
		buf = rd.drag_rect_polygon(pts[0], pts[len(pts) - 1])
		poly = buf[:]
	} else {
		poly = pts
	}
	owned, merr := make([]page.Norm_Pt, len(poly), s.allocator)
	if merr != nil {
		cancel_capture(s)
		out.consumed, out.dirty, out.err = true, true, .Out_Of_Memory
		return
	}
	defer delete(owned, s.allocator)
	copy(owned, poly)
	s.cap_active = false
	clear(&s.points)
	out.consumed, out.dirty = true, true
	sel, ok, err := extract(s, owned)
	if err != .None {
		out.err = err
		return
	}
	if ok {
		out.selection = sel
	}
	return
}

@(private)
extract :: proc(s: ^Slot, poly: []page.Norm_Pt) -> (sel: page.Selection_Extracted, ok: bool, err: Error) {
	doc := pcat.document(0, s.count, pcat.Page_Range{s.lo, s.hi})
	abs, found := pcat.absolute_page(doc, 0)
	if !found {
		return {}, false, .Out_Of_Range
	}
	return extract_abs(s, abs, poly)
}

// extract_abs selects against the original source and an absolute page. The polygon is in
// full page coordinates. The selection carries the slot element ID and the original source.
@(private)
extract_abs :: proc(s: ^Slot, abs: u32, poly: []page.Norm_Pt) -> (sel: page.Selection_Extracted, ok: bool, err: Error) {
	layer_lease, has, lres := page.page_source_text_layer(s.source, abs, s.allocator)
	defer page.text_layer_lease_release(&layer_lease)
	if lres != .None {
		return {}, false, .Out_Of_Memory
	}
	region_lease, rres := page.page_source_image_regions(s.source, abs, s.allocator)
	defer page.image_region_lease_release(&region_lease)
	if rres != .None {
		return {}, false, .Out_Of_Memory
	}
	layer: Maybe(page.Text_Layer)
	if has {
		layer = layer_lease.layer
	}
	out, sok, sres := page.select_lasso(layer, region_lease.regions, poly, page.Lasso_Ctx{source_rev = s.source_id, abs_page = abs, embed_id = s.element_id}, s.allocator)
	if sres != .None {
		return {}, false, .Out_Of_Memory
	}
	return out, sok, .None
}

cancel :: proc(e: ^Embeds, t: Token) -> Input {
	out: Input
	if err := enter(e); err != .None {
		out.err = err
		return out
	}
	defer leave(e)
	s := slot_of(e, t)
	if s == nil {
		out.err = .Stale
		return out
	}
	if s.cap_active {
		out.consumed, out.dirty = true, true
	}
	cancel_capture(s)
	return out
}

snapshot :: proc(e: ^Embeds, t: Token) -> (snap: Snapshot, err: Error) {
	if err = enter(e); err != .None {
		return
	}
	defer leave(e)
	s := slot_of(e, t)
	if s == nil {
		return {}, .Stale
	}
	snap = Snapshot {
		kind           = slot_kind(s),
		element_id     = s.element_id,
		source_id      = s.source_id,
		lo             = s.lo,
		hi             = s.hi,
		page           = slot_page(s),
		tool           = s.tool,
		visible        = effective(s),
		has_layout     = s.has_layout,
		capture_active = s.cap_active,
		points         = len(s.points),
		highlights     = len(s.highlights),
		content        = s.content,
		visible_rect   = s.clip,
	}
	#partial switch s.state {
	case .Reader:
		snap.points = len(rd.reader_snapshot(&s.reader).drag_points)
		snap.can_scroll_up = rd.reader_can_scroll(&s.reader, .Up)
		snap.can_scroll_down = rd.reader_can_scroll(&s.reader, .Down)
	case .Catalog:
		if st, serr := cv.snapshot(s.catalog); serr == .None {
			snap.points = len(st.samples)
		}
		snap.can_scroll_up = effective(s) && catalog_can_scroll(s, .Up)
		snap.can_scroll_down = effective(s) && catalog_can_scroll(s, .Down)
	}
	return
}

// ---------------------------------------------------------------------------
// Page paint

Overlay :: struct {
	id:   u64,
	rect: Rect, // logical, same transform as the content
	rgba: [4]f32,
}

// Frame is one decoded page paint. The visible rectangle clips the content and the overlay.
Frame :: struct {
	allocator: runtime.Allocator,
	token:     Token,
	pixels:    eh.Result, // owned, destroy through frame_destroy
	content:   Rect,
	visible:   Rect,
	overlay:   [dynamic]Overlay,
}

frame_destroy :: proc(f: ^Frame) {
	eh.result_destroy(&f.pixels)
	delete(f.overlay)
	f^ = {}
}

// frame_prepare renders the cropped page and projects the matching highlights.
frame_prepare :: proc(e: ^Embeds, t: Token, ctx: eh.Context, scale: f32) -> (f: Frame, err: Error) {
	if err = enter(e); err != .None {
		return
	}
	defer leave(e)
	return frame_prepare_locked(e, t, ctx, scale)
}

// frame_prepare_locked is frame_prepare inside an operation that already entered e.
@(private)
frame_prepare_locked :: proc(e: ^Embeds, t: Token, ctx: eh.Context, scale: f32) -> (f: Frame, err: Error) {
	s := slot_of(e, t)
	if s == nil {
		return {}, .Stale
	}
	if s.state != .Page {
		return {}, .Invalid
	}
	// The context must belong to the resolved slot, or its pixels would carry another element.
	if ctx.host != s.host || ctx.key.id != s.element_id {
		return {}, .Stale
	}
	if !effective(s) {
		return {}, .Hidden
	}
	if !s.has_layout || !(scale > 0) || !page.finite_f32(scale) {
		return {}, .No_Layout
	}
	nw := f64(s.crop.x1 - s.crop.x0)
	nh := f64(s.crop.y1 - s.crop.y0)
	fw := f64(s.content.w) * f64(scale) * 10000 / nw
	fh := f64(s.content.h) * f64(scale) * 10000 / nh
	maxe := f64(rd.MAX_RASTER_EDGE)
	if fw > maxe || fh > maxe {
		k := maxe / max(fw, fh)
		fw, fh = fw * k, fh * k
	}
	w := u32(max(1, int(fw + 0.5)))
	h := u32(max(1, int(fh + 0.5)))
	e.want_pixels = true
	res, rerr := eh.render_element(&e.registry, ctx, eh.Request{width = w, height = h, index = 0, allocator = e.allocator})
	e.want_pixels = false
	if rerr != .None {
		eh.result_destroy(&res)
		return {}, .Backend
	}
	// A mounted slot may have been replaced while drawing. Check the binding again.
	if slot_of(e, t) != s {
		eh.result_destroy(&res)
		return {}, .Stale
	}
	f = Frame {
		allocator = e.allocator,
		token     = t,
		pixels    = res,
		content   = s.content,
		visible   = s.clip,
		overlay   = make([dynamic]Overlay, 0, 0, e.allocator),
	}
	for hl in s.highlights {
		if hl.page != s.lo {
			continue
		}
		for r in hl.rects {
			cr, ok := page_rect_to_content(s.content, s.crop, r)
			if !ok {
				continue
			}
			if _, aerr := append(&f.overlay, Overlay{hl.id, cr, hl.rgba}); aerr != nil {
				frame_destroy(&f)
				return {}, .Out_Of_Memory
			}
		}
	}
	return f, .None
}

// frame_fresh reports whether the frame still belongs to the current binding.
frame_fresh :: proc(e: ^Embeds, f: ^Frame) -> bool {
	if e == nil || f == nil || e.self != e {
		return false
	}
	s := slot_of(e, f.token)
	return s != nil && effective(s) && s.has_layout && s.content == f.content && s.clip == f.visible
}
