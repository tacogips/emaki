#+build darwin
package pdf_embed

// gpu.odin: the Gekko backed prepare, encode, submit and abort lifecycle of one embed.
//
// A frame handle is single use and belongs to the caller's pass:
//
//   prepare  snapshots the binding and the paint state of one slot and acquires every
//            resource the frame needs: a Page uploads its decoded RGBA through a Gekko image,
//            a Reader book prepares one rd.Ticket and a catalog book one rd.Frame_Id.
//   encode   draws into the caller's active encoder. It checks freshness first.
//   submit   registers retirement before the caller commits its command buffer. It checks
//            freshness again. The caller never aborts a submitted frame.
//   abort    releases an unsubmitted frame. After a failed or partial encode the caller must
//            discard its command buffer before aborting.
//   poll     retires finished Page frames and, through the registry, Book tickets.
//
// A stale frame is discarded by the call that notices it and answers .Stale. The caller then
// discards its command buffer, which may hold an earlier encode of that frame. Submitted work
// may still retire but never supplies a later frame. A Book frame owns no texture here: the
// registry holds its leases until the command buffer completes. A Page frame holds its
// uploaded texture until poll sees a terminal command buffer. destroy refuses with .Pending
// while any frame exists.

import "base:intrinsics"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import cv "../catalog_view"
import eh "../element_host"
import rd "../pdf_reader"
import gfx "../gekko/gpu"
import gi "../gekko/images"

// Largest raster edge of a frame target, equal to the image painter limit.
GPU_MAX_EDGE :: 16384

// Frame_Handle names one prepared frame. The zero value names none.
Frame_Handle :: struct {
	id: u64,
}

// Gpu_Stats counts the lifecycle of the frames of one Embeds value. Every texture upload is
// balanced by a texture release once the value is drained.
Gpu_Stats :: struct {
	prepared:         int,
	submitted:        int,
	retired:          int, // Page frames retired by poll
	aborted:          int, // aborted by the caller or discarded because they went stale
	stale:            int, // frames discarded by a freshness check
	uploads:          int, // upload attempts, including injected failures
	upload_failures:  int,
	texture_releases: int,
}

// Gpu_Inject holds test hooks. All zero in production.
Gpu_Inject :: struct {
	fail_upload_at: int, // the n-th upload attempt (1-based, across the Embeds value) fails
}

@(private)
Frame_Kind :: enum u8 {
	Page,
	Reader,
	Catalog,
}

@(private)
Frame_State :: enum u8 {
	Prepared, // nothing encoded yet
	Encoded,
	Poisoned, // a partial encode: only abort is allowed
	Submitted, // Page frames only, until poll retires them
}

@(private)
Gpu_Frame :: struct {
	e:         ^Embeds,
	allocator: runtime.Allocator,
	id:        u64,
	kind:      Frame_Kind,
	state:     Frame_State,
	token:     Token,
	paint_gen: u64,
	slot_rect: Rect,
	clip:      Rect,
	content:   Rect,
	params:    rd.Frame_Params,
	// Page
	texture:   ^gfx.Texture, // owned +1 until the frame is freed
	image:     gi.Draw,
	has_image: bool,
	quads:     [dynamic]gfx.Quad,
	gpu_state: int, // atomic: rd.GPU_PENDING until the command buffer is terminal
	block:     ^NS.Block,
	// Book
	ticket:    ^rd.Ticket,
	frame_id:  rd.Frame_Id,
}

// gpu_stats returns the lifecycle counters.
gpu_stats :: proc(e: ^Embeds) -> Gpu_Stats {
	if e == nil {
		return {}
	}
	return e.gstats
}

// gpu_inject installs the test hooks. The upload counter is not reset.
gpu_inject :: proc(e: ^Embeds, inject: Gpu_Inject) -> Error {
	if err := enter(e); err != .None {
		return err
	}
	defer leave(e)
	e.inject = inject
	return .None
}

@(private)
finite_f64 :: proc(v: f64) -> bool {
	return v - v == 0
}

@(private)
frame_params_valid :: proc(p: rd.Frame_Params) -> bool {
	if !finite_f64(p.logical[0]) || !finite_f64(p.logical[1]) || !(p.logical[0] > 0) || !(p.logical[1] > 0) {
		return false
	}
	if p.pixels[0] <= 0 || p.pixels[1] <= 0 || p.pixels[0] > GPU_MAX_EDGE || p.pixels[1] > GPU_MAX_EDGE {
		return false
	}
	c := p.clip
	return finite_f64(c.x) && finite_f64(c.y) && finite_f64(c.width) && finite_f64(c.height) && c.width >= 0 && c.height >= 0
}

@(private)
rd_error :: proc(err: rd.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Allocation:
		return .Out_Of_Memory
	case .Overflow:
		return .Overflow
	case .Bad_Input:
		return .Invalid
	}
	return .Backend
}

@(private)
to_gfx :: proc(r: Rect) -> gfx.Rect {
	return gfx.Rect{f64(r.x), f64(r.y), f64(r.w), f64(r.h)}
}

@(private)
gfx_intersect :: proc(a, b: gfx.Rect) -> gfx.Rect {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.width, b.x + b.width)
	y1 := min(a.y + a.height, b.y + b.height)
	return gfx.Rect{x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

@(private)
find_frame :: proc(e: ^Embeds, id: u64) -> (f: ^Gpu_Frame, index: int) {
	if id == 0 {
		return nil, -1
	}
	for g, i in e.frames {
		if g.id == id {
			return g, i
		}
	}
	return nil, -1
}

// frame_release frees the wrapper and the Page resources it owns. A Book ticket or frame is
// aborted or submitted by the caller of this procedure first.
@(private)
frame_release :: proc(f: ^Gpu_Frame) {
	e := f.e
	if f.texture != nil {
		gfx.release_texture(&f.texture)
		e.gstats.texture_releases += 1
	}
	if f.block != nil {
		f.block->release()
		f.block = nil
	}
	delete(f.quads)
	allocator := f.allocator
	free(f, allocator)
}

// frame_drop removes the record at index and releases an unsubmitted frame exactly once.
@(private)
frame_drop :: proc(e: ^Embeds, f: ^Gpu_Frame, index: int) {
	ordered_remove(&e.frames, index)
	switch f.kind {
	case .Page:
		e.page_live -= 1
	case .Reader:
		rd.ticket_abort(f.ticket)
	case .Catalog:
		rd.frame_abort(f.frame_id)
	}
	e.gstats.aborted += 1
	frame_release(f)
}

// gpu_fresh tells whether the binding and the paint state of the frame are still current.
@(private)
gpu_fresh :: proc(e: ^Embeds, f: ^Gpu_Frame) -> bool {
	s := slot_of(e, f.token)
	return s != nil && effective(s) && s.has_layout && s.paint_gen == f.paint_gen && s.slot_rect == f.slot_rect && s.clip == f.clip && s.content == f.content
}

@(private)
gpu_frame_complete :: proc "c" (user: rawptr, cmd: ^gfx.Command) {
	context = runtime.default_context()
	f := (^Gpu_Frame)(user)
	ok := gfx.completed(cmd)
	intrinsics.atomic_store_explicit(&f.gpu_state, rd.GPU_OK if ok else rd.GPU_ERR, .Release)
}

// gpu_retire_pages releases the texture of every submitted Page frame whose command buffer
// reached a terminal status, also after a GPU error. Owner thread only.
@(private)
gpu_retire_pages :: proc(e: ^Embeds) {
	i := len(e.frames)
	for i > 0 {
		i -= 1
		f := e.frames[i]
		if f.kind != .Page || f.state != .Submitted {
			continue
		}
		if intrinsics.atomic_load_explicit(&f.gpu_state, .Acquire) == rd.GPU_PENDING {
			continue
		}
		ordered_remove(&e.frames, i)
		e.page_live -= 1
		e.gstats.retired += 1
		frame_release(f)
	}
}

// prepare snapshots the current binding of a slot and acquires the frame resources. The
// params are the host target: logical size, pixel size and inherited clip. A catalog book
// takes its target from layout and ignores them. A Page needs ctx, the context of the
// reported key, to decode its pixels.
prepare :: proc(e: ^Embeds, t: Token, ctx: eh.Context, params: rd.Frame_Params) -> (h: Frame_Handle, err: Error) {
	if err = enter(e); err != .None {
		return
	}
	defer leave(e)
	if e.gpu == nil {
		return {}, .No_Gpu
	}
	s := slot_of(e, t)
	if s == nil {
		return {}, .Stale
	}
	if !effective(s) {
		return {}, .Hidden
	}
	if !s.has_layout {
		return {}, .No_Layout
	}
	if !frame_params_valid(params) {
		return {}, .Invalid
	}
	if e.next_frame == max(u64) {
		return {}, .Overflow
	}
	if reserve(&e.frames, len(e.frames) + 1) != nil {
		return {}, .Out_Of_Memory
	}
	f, merr := new(Gpu_Frame, e.allocator)
	if merr != nil {
		return {}, .Out_Of_Memory
	}
	f.e = e
	f.allocator = e.allocator
	f.token = t
	f.params = params
	f.paint_gen = s.paint_gen
	f.slot_rect = s.slot_rect
	f.clip = s.clip
	f.content = s.content
	switch {
	case s.kind == .Pdf_Page:
		f.kind = .Page
		err = prepare_page(e, f, ctx)
	case s.has_catalog:
		f.kind = .Catalog
		id, cerr := cv.prepare(s.catalog, e.gpu)
		err = catalog_error(cerr)
		f.frame_id = id
	case s.has_reader:
		f.kind = .Reader
		ticket, rerr := rd.reader_prepare(&s.reader, e.gpu, params, e.allocator)
		err = rd_error(rerr)
		f.ticket = ticket
	case:
		err = .Invalid
	}
	if err != .None {
		frame_release(f)
		return {}, err
	}
	e.next_frame += 1
	f.id = e.next_frame
	// Capacity was reserved above.
	append(&e.frames, f)
	e.gstats.prepared += 1
	if f.kind == .Page {
		e.page_live += 1
	}
	return Frame_Handle{f.id}, .None
}

// prepare_page renders the cropped page, uploads it and projects the matching highlights.
// The host result is destroyed once its bytes were copied into the texture. On failure the
// frame holds nothing.
@(private)
prepare_page :: proc(e: ^Embeds, f: ^Gpu_Frame, ctx: eh.Context) -> Error {
	p := f.params
	scale := f32(max(f64(p.pixels[0]) / p.logical[0], f64(p.pixels[1]) / p.logical[1]))
	fr, ferr := frame_prepare_locked(e, f.token, ctx, scale)
	if ferr != .None {
		return ferr
	}
	defer frame_destroy(&fr)
	bm := fr.pixels.pdf.bitmap
	if bm.width == 0 || bm.height == 0 || bm.width > GPU_MAX_EDGE || bm.height > GPU_MAX_EDGE {
		return .Overflow
	}
	w, h := int(bm.width), int(bm.height)
	if len(bm.pixels) != 4 * w * h {
		return .Backend
	}
	visible := to_gfx(fr.visible)
	f.has_image = rect_has_area(fr.visible)
	for o in fr.overlay {
		if !gfx.color_valid(o.rgba) {
			return .Invalid
		}
		if !(o.rgba[3] > 0) || !f.has_image {
			continue
		}
		bounds := to_gfx(o.rect)
		eff := gfx_intersect(bounds, visible)
		if !(eff.width > 0) || !(eff.height > 0) || !gfx.rect_valid(bounds) {
			continue
		}
		if _, aerr := append(&f.quads, gfx.Quad{bounds = bounds, clip = eff, rgba = o.rgba}); aerr != nil {
			return .Out_Of_Memory
		}
	}
	e.gstats.uploads += 1
	if e.inject.fail_upload_at > 0 && e.gstats.uploads == e.inject.fail_upload_at {
		e.gstats.upload_failures += 1
		return .Backend
	}
	tex, uerr := gi.upload_rgba8(gfx.borrow_device(e.gpu.renderer), w, h, 4 * w, bm.pixels)
	if uerr != .None || tex == nil {
		e.gstats.upload_failures += 1
		return .Backend
	}
	f.texture = tex
	f.content = fr.content
	f.image = gi.Draw {
		texture = tex,
		bounds  = to_gfx(fr.content),
		clip    = visible,
		alpha   = .Straight,
	}
	return .None
}

// encode draws the frame into the caller's active encoder over the target. A stale frame is
// discarded and answers .Stale. After any other error the caller keeps the frame: partial
// tells whether commands may already be encoded, in which case the caller discards its
// command buffer and aborts.
encode :: proc(e: ^Embeds, h: Frame_Handle, enc: ^gfx.Encoder, target: ^gfx.Texture) -> (err: Error, partial: bool) {
	if err = enter(e); err != .None {
		return
	}
	defer leave(e)
	f, index := find_frame(e, h.id)
	if f == nil {
		return .Stale, false
	}
	if f.state != .Prepared {
		return .Invalid, false
	}
	if !gpu_fresh(e, f) {
		e.gstats.stale += 1
		frame_drop(e, f, index)
		return .Stale, false
	}
	if enc == nil || target == nil {
		return .Invalid, false
	}
	switch f.kind {
	case .Page:
		err, partial = encode_page(e, f, enc, target)
	case .Reader:
		rerr: rd.Error
		rerr, partial = rd.ticket_encode(f.ticket, enc, target)
		err = rd_error(rerr)
	case .Catalog:
		rerr: rd.Error
		rerr, partial = rd.frame_encode(f.frame_id, enc, target)
		err = rd_error(rerr)
	}
	if partial {
		f.state = .Poisoned
	} else if err == .None {
		f.state = .Encoded
	}
	return
}

@(private)
encode_page :: proc(e: ^Embeds, f: ^Gpu_Frame, enc: ^gfx.Encoder, target: ^gfx.Texture) -> (err: Error, partial: bool) {
	g := e.gpu
	extent, valid := gfx.encoder_extent(g.renderer, enc, target)
	if !valid {
		return .Backend, false
	}
	if extent != f.params.pixels {
		return .Invalid, false
	}
	draws := [1]gi.Draw{f.image}
	if f.has_image {
		if gi.validate_draws(&g.image_painter, target, f.params.logical, draws[:]) != .None {
			return .Backend, false
		}
		if gi.emit_draws(&g.image_painter, enc, target, f.params.logical, draws[:]) != .None {
			return .Backend, true
		}
	}
	gfx.emit_quads(g.renderer, enc, f.params.logical, f.params.pixels, f.quads[:], nil)
	return .None, false
}

// submit registers the retirement of an encoded frame. Call it before committing cmd. A stale
// frame is discarded and answers .Stale. After another error the frame stays encoded and
// abortable. A Book frame is handed to the registry and its handle is consumed. A Page frame
// stays pending until poll sees its command buffer finish.
submit :: proc(e: ^Embeds, h: Frame_Handle, cmd: ^gfx.Command) -> Error {
	if err := enter(e); err != .None {
		return err
	}
	defer leave(e)
	f, index := find_frame(e, h.id)
	if f == nil {
		return .Stale
	}
	if f.state != .Encoded {
		return .Invalid
	}
	if !gpu_fresh(e, f) {
		e.gstats.stale += 1
		frame_drop(e, f, index)
		return .Stale
	}
	if cmd == nil || !gfx.owns_command(e.gpu.renderer, cmd) {
		return .Invalid
	}
	switch f.kind {
	case .Page:
		blk := NS.Block_createLocalWithParam(f, gpu_frame_complete)
		if blk == nil {
			return .Backend
		}
		f.block = blk
		if !gfx.on_complete(cmd, blk) {
			return .Backend
		}
		f.state = .Submitted
	case .Reader:
		if rerr := rd.ticket_submit(f.ticket, cmd); rerr != .None {
			return rd_error(rerr)
		}
		hand_over(e, f, index)
	case .Catalog:
		if rerr := rd.frame_submit(f.frame_id, cmd); rerr != .None {
			return rd_error(rerr)
		}
		hand_over(e, f, index)
	}
	e.gstats.submitted += 1
	return .None
}

// hand_over drops the record of a Book frame whose lease the registry owns from now on.
@(private)
hand_over :: proc(e: ^Embeds, f: ^Gpu_Frame, index: int) {
	ordered_remove(&e.frames, index)
	frame_release(f)
}

// abort releases an unsubmitted frame. It reports false for a submitted, stale or unknown
// handle. After a failed or partial encode, discard the command buffer first.
abort :: proc(e: ^Embeds, h: Frame_Handle) -> bool {
	if enter(e) != .None {
		return false
	}
	defer leave(e)
	f, index := find_frame(e, h.id)
	if f == nil || f.state == .Submitted {
		return false
	}
	frame_drop(e, f, index)
	return true
}
