#+build darwin
// frame.odin: Metal frame preparation, encoding, submission and ticket lifetime.
//
// A Ticket is one prepared frame. `reader_prepare` replaces the cache demand, probes the cache
// and transfers exactly one Image_Lease per drawn page into the ticket; everything it draws
// (quads, image ops, label sprites, prepared paths) is owned by the ticket and independent of
// reader storage. The host then calls, in order:
//   ticket_encode  on its active encoder (no clear, endEncoding, commit, wait or readback here)
//   ticket_submit  before it commits the command buffer (registers the completion handler)
//   registry_retire_done  on the owner thread, to retire tickets whose command buffer reached
//                 a terminal status (success or GPU error)
// or ticket_abort for a frame that is never submitted. A submitted ticket stays live, with
// its leases, until its command buffer completes: cache flush, eviction, hide and reader
// release never retire it. Host painters, device and the image allocator must outlive the
// last retirement.
//
// Headless mode: with a nil Gpu a ticket still holds leases and counts as a frame but draws
// nothing; ticket_submit(t, nil) and ticket_complete_manual then stand in for the command
// buffer. The replay and the lifetime tests use it.
package pdf_reader

import "base:intrinsics"
import "base:runtime"
import "core:strconv"
import page "../page"
import pc "../pdf_cache"
import vp "../pdf_viewport"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

IMAGE_SOURCE :: #load("image.metal", string)

// Per-draw constants copied with setVertexBytes. Mirrors the MSL `ImageConstants`.
Image_Constants :: struct #align (16) {
	rect: [4]f32,
	box:  [4]f32,
}
#assert(size_of(Image_Constants) == 32)
#assert(offset_of(Image_Constants, box) == 16)

LABEL_SIZE :: f64(16)
LABEL_LINE_HEIGHT :: f64(20)
LABEL_OFFSET :: f64(8)
STROKE_WIDTH :: f64(2)
PAPER_RGBA :: [4]f32{0.9, 0.9, 0.9, 1}
LABEL_RGBA :: [4]f32{0.3, 0.3, 0.3, 1}

// Test hooks. All zero in production.
Gpu_Inject :: struct {
	fail_pipeline:  bool, // gpu_init fails at pipeline creation
	fail_step_at:   int, // the n-th GPU build step (1-based, across the Gpu) fails
	fail_encode_at: int, // ticket_encode fails before the n-th span (1-based)
}

// Borrowed Gekko painters plus the package-local sampled image pipeline. The renderer and
// both painters must be ready and outlive the Gpu and every ticket that uses it.
Gpu :: struct {
	renderer:     ^metal.Renderer,
	path_painter: ^paths.Painter,
	text_painter: ^text.Painter,
	pipeline:     ^MTL.RenderPipelineState,
	inject:       Gpu_Inject,
	steps:        int,
	detail_buf:   [256]u8,
	detail_len:   int,
	ready:        bool,
}

gpu_detail :: proc(g: ^Gpu) -> string {
	if g == nil || g.detail_len <= 0 || g.detail_len > len(g.detail_buf) {
		return ""
	}
	return string(g.detail_buf[:g.detail_len])
}

@(private)
set_detail :: proc(g: ^Gpu, e: ^NS.Error) {
	g.detail_len = 0
	if e == nil {
		return
	}
	desc := e->localizedDescription()
	if desc == nil {
		return
	}
	msg := string(desc->odinString())
	n := min(len(msg), len(g.detail_buf))
	copy(g.detail_buf[:n], msg[:n])
	g.detail_len = n
}

// Compile the image pipeline for BGRA8Unorm single-sample attachments with straight-alpha
// source-over blending (the same blend state as the Gekko quad pipeline).
gpu_init :: proc(g: ^Gpu, renderer: ^metal.Renderer, pp: ^paths.Painter, tp: ^text.Painter) -> Error {
	if g == nil {
		return .Bad_Input
	}
	inject := g.inject
	g^ = {}
	g.inject = inject
	if renderer == nil || renderer.state != .Ready || renderer.device == nil || pp == nil || tp == nil {
		return .Bad_Input
	}
	// Both painters must be ready and built on the same device as the renderer.
	if !pp.ready || !tp.ready || pp.renderer == nil || tp.renderer == nil {
		return .Bad_Input
	}
	if pp.renderer.device != renderer.device || tp.renderer.device != renderer.device {
		return .Metal
	}
	if g.inject.fail_pipeline {
		return .Metal
	}
	NS.scoped_autoreleasepool()
	device := renderer.device
	src := NS.String.alloc()->initWithOdinString(IMAGE_SOURCE)
	if src == nil {
		return .Metal
	}
	library, lib_err := device->newLibraryWithSource(src, nil)
	src->release()
	if library == nil {
		set_detail(g, lib_err)
		return .Metal
	}
	vfn := library->newFunctionWithName(NS.AT("image_vertex"))
	ffn := library->newFunctionWithName(NS.AT("image_fragment"))
	library->release()
	if vfn == nil || ffn == nil {
		if vfn != nil {
			vfn->release()
		}
		if ffn != nil {
			ffn->release()
		}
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
	att->setSourceRGBBlendFactor(.SourceAlpha)
	att->setSourceAlphaBlendFactor(.One)
	att->setDestinationRGBBlendFactor(.OneMinusSourceAlpha)
	att->setDestinationAlphaBlendFactor(.OneMinusSourceAlpha)
	pipe_err: ^NS.Error
	pipeline := device->newRenderPipelineStateWithDescriptor_error(desc, &pipe_err)
	desc->release()
	vfn->release()
	ffn->release()
	if pipeline == nil {
		set_detail(g, pipe_err)
		return .Metal
	}
	g.renderer = renderer
	g.path_painter = pp
	g.text_painter = tp
	g.pipeline = pipeline
	g.ready = true
	return .None
}

// Releases the pipeline only. Retire every ticket first; the renderer and painters are
// returned to their owner afterwards.
gpu_destroy :: proc(g: ^Gpu) {
	if g == nil {
		return
	}
	if g.pipeline != nil {
		NS.scoped_autoreleasepool()
		g.pipeline->release()
	}
	g^ = {}
}

@(private)
gpu_step :: proc(g: ^Gpu) -> Error {
	g.steps += 1
	if g.inject.fail_step_at > 0 && g.steps == g.inject.fail_step_at {
		return .Injected
	}
	return .None
}

// ---------------------------------------------------------------------------
// Tickets

Ticket_State :: enum u8 {
	Prepared,
	Submitted,
}

GPU_PENDING :: 0
GPU_OK :: 1
GPU_ERR :: 2

@(private)
Lease_Rec :: struct {
	key:   pc.Cache_Key,
	lease: pc.Image_Lease,
}

// One sampled page image. The texture is borrowed from leases[lease].
@(private)
Image_Op :: struct {
	texture: ^MTL.Texture,
	lease:   int,
	rect:    metal.Rect, // whole page rectangle, logical
	box:     metal.Pixel_Box, // scissor in target pixels
}

@(private)
Op_Kind :: enum u8 {
	Quads,
	Images,
	Sprites,
	Paths,
}

@(private)
Span :: struct {
	kind:         Op_Kind,
	first, count: int,
}

// Logical target size, pixel size and the inherited clip, all of the host's target.
Frame_Params :: struct {
	logical: [2]f64,
	pixels:  [2]int,
	clip:    metal.Rect,
}

Ticket :: struct {
	self:         ^Ticket,
	allocator:    runtime.Allocator,
	reg:          ^Registry,
	cache:        ^pc.Page_Bitmap_Cache,
	gpu:          ^Gpu,
	state:        Ticket_State,
	encoded:      bool,
	gpu_state:    int, // atomic: GPU_PENDING until the command buffer is terminal
	block:        ^NS.Block,
	logical:      [2]f64,
	pixels:       [2]int,
	target:       paths.Target,
	leases:       [dynamic]Lease_Rec,
	quads:        [dynamic]metal.Quad,
	images:       [dynamic]Image_Op,
	sprite_draws: [dynamic]text.Draw,
	sprites:      [dynamic]^text.Sprite,
	prepared:     [dynamic]^paths.Prepared,
	path_draws:   [dynamic]paths.Draw,
	spans:        [dynamic]Span,
}

// Number of leases the ticket holds and number of image ops it will draw.
ticket_leases :: proc(t: ^Ticket) -> int {
	return len(t.leases)
}

ticket_image_ops :: proc(t: ^Ticket) -> int {
	return len(t.images)
}

ticket_state :: proc(t: ^Ticket) -> Ticket_State {
	return t.state
}

// Image lease of one drawn page, for tests that must observe lease identity.
ticket_lease_image :: proc(t: ^Ticket, i: int) -> (pc.Image_Lease, pc.Cache_Key) {
	return t.leases[i].lease, t.leases[i].key
}

@(private)
ticket_new :: proc(reg: ^Registry, gpu: ^Gpu, p: Frame_Params, allocator: runtime.Allocator) -> (t: ^Ticket, err: Error) {
	node, aerr := new(Ticket, allocator)
	if aerr != .None {
		return nil, .Allocation
	}
	node.self = node
	node.allocator = allocator
	node.reg = reg
	node.cache = reg.cache
	node.gpu = gpu
	node.logical = p.logical
	node.pixels = p.pixels
	node.target = paths.Target {
		logical = p.logical,
		pixels  = p.pixels,
	}
	node.leases = make([dynamic]Lease_Rec, 0, 0, allocator)
	node.quads = make([dynamic]metal.Quad, 0, 0, allocator)
	node.images = make([dynamic]Image_Op, 0, 0, allocator)
	node.sprite_draws = make([dynamic]text.Draw, 0, 0, allocator)
	node.sprites = make([dynamic]^text.Sprite, 0, 0, allocator)
	node.prepared = make([dynamic]^paths.Prepared, 0, 0, allocator)
	node.path_draws = make([dynamic]paths.Draw, 0, 0, allocator)
	node.spans = make([dynamic]Span, 0, 0, allocator)
	reg.live_tickets += 1
	return node, .None
}

// Release every owned resource exactly once: leases, prepared paths, sprites, the completion
// block and the ticket itself.
@(private)
ticket_free :: proc(t: ^Ticket) {
	a := t.allocator
	reg := t.reg
	for &rec in t.leases {
		pc.image_release(&rec.lease)
		reg.live_leases -= 1
	}
	for pr in t.prepared {
		paths.prepared_destroy(pr)
		free(pr, a)
	}
	for sp in t.sprites {
		text.sprite_destroy(sp)
		free(sp, a)
	}
	if t.block != nil {
		t.block->release()
		t.block = nil
	}
	delete(t.leases)
	delete(t.quads)
	delete(t.images)
	delete(t.sprite_draws)
	delete(t.sprites)
	delete(t.prepared)
	delete(t.path_draws)
	delete(t.spans)
	reg.live_tickets -= 1
	t.self = nil
	free(t, a)
}

// Abandon an unsubmitted ticket: releases everything immediately. After a failed or partial
// encode the host must discard its command buffer first. A submitted ticket is not abortable.
ticket_abort :: proc(t: ^Ticket) -> bool {
	ensure(t.self == t, "ticket is not live")
	if t.state != .Prepared {
		return false
	}
	t.reg.tickets_aborted += 1
	ticket_free(t)
	return true
}

// Completion handler of the command buffer. Runs on a Metal thread and only stores the
// terminal status; the owner thread retires the ticket.
@(private)
ticket_complete_cb :: proc "c" (user: rawptr, cmd: ^MTL.CommandBuffer) {
	context = runtime.default_context()
	t := (^Ticket)(user)
	ok := cmd->status() == .Completed
	intrinsics.atomic_store_explicit(&t.gpu_state, GPU_OK if ok else GPU_ERR, .Release)
}

// Stand-in for the completion handler of a headless ticket.
ticket_complete_manual :: proc(t: ^Ticket, ok: bool) {
	intrinsics.atomic_store_explicit(&t.gpu_state, GPU_OK if ok else GPU_ERR, .Release)
}

// Register the ticket for retirement. Call before committing `cmd`. A Gpu ticket requires a
// successfully encoded ticket and a command buffer; a headless one takes none. Reserved
// storage first, handler second, so a failure leaves the ticket abortable.
ticket_submit :: proc(t: ^Ticket, cmd: ^MTL.CommandBuffer) -> Error {
	ensure(t.self == t, "ticket is not live")
	if t.state != .Prepared {
		return .Bad_Input
	}
	if t.gpu != nil && (!t.encoded || cmd == nil) {
		return .Bad_Input
	}
	if t.gpu != nil && cmd->device() != t.gpu.renderer.device {
		return .Metal
	}
	reg := t.reg
	if reserve(&reg.inflight, len(reg.inflight) + 1) != .None {
		return .Allocation
	}
	if cmd != nil {
		blk := NS.Block_createLocalWithParam(t, ticket_complete_cb)
		if blk == nil {
			return .Metal
		}
		t.block = blk
		cmd->addCompletedHandler(auto_cast blk) // copied by Metal
	}
	t.state = .Submitted
	append(&reg.inflight, t)
	reg.tickets_submitted += 1
	return .None
}

// Retire every submitted ticket whose command buffer is terminal (also after a GPU error).
// Owner thread only; each ticket is retired exactly once.
registry_retire_done :: proc(reg: ^Registry) -> int {
	retired := 0
	i := len(reg.inflight)
	for i > 0 {
		i -= 1
		t := reg.inflight[i]
		if intrinsics.atomic_load_explicit(&t.gpu_state, .Acquire) != GPU_PENDING {
			ordered_remove(&reg.inflight, i)
			reg.tickets_retired += 1
			ticket_free(t)
			retired += 1
		}
	}
	return retired
}

// ---------------------------------------------------------------------------
// Preparation

@(private)
rect_intersect :: proc "contextless" (a, b: metal.Rect) -> metal.Rect {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.width, b.x + b.width)
	y1 := min(a.y + a.height, b.y + b.height)
	return metal.Rect{x0, y0, max(x1 - x0, 0.0), max(y1 - y0, 0.0)}
}

@(private)
rect_empty :: proc "contextless" (r: metal.Rect) -> bool {
	return !(r.width > 0) || !(r.height > 0)
}

@(private)
to_metal_rect :: proc "contextless" (r: Rect) -> metal.Rect {
	return metal.Rect{f64(r.x), f64(r.y), f64(r.width), f64(r.height)}
}

// Thumbnail and full keys of one page. The full width uses the device scale of the target.
@(private)
page_keys :: proc(r: ^Reader, pn: u32, scale: f32) -> (thumb, full: pc.Cache_Key) {
	b := page_rect(&r.hmap, r.zoom, r.scroll_y, pn, r.bounds)
	thumb = pc.Cache_Key {
		source_id = r.source_id,
		page      = pn,
		lod       = .Thumbnail,
		width_px  = THUMBNAIL_WIDTH,
	}
	full = pc.Cache_Key {
		source_id = r.source_id,
		page      = pn,
		lod       = .Page,
		width_px  = lod_pixels(b.width, b.height, scale),
	}
	return
}

// Visible pairs first (thumbnail, then full, ascending pages), then, when prefetch is on, the
// missing immediate neighbors of the keep window clipped to the active range, once each, in
// ascending order. The cache sorts jobs itself; list order carries no priority.
@(private)
demand_keys :: proc(r: ^Reader, cands: []u32, scale: f32, out: ^[dynamic]pc.Cache_Key) -> Error {
	clear(out)
	for p in cands {
		thumb, full := page_keys(r, p, scale)
		if _, e := append(out, thumb, full); e != .None {
			return .Allocation
		}
	}
	if !r.prefetch || len(cands) == 0 {
		return .None
	}
	win, ok := vp.keep_window(cands, r.count)
	if !ok {
		return .None
	}
	first := max(win.first, r.lo)
	last := min(win.last, r.hi - 1)
	for p := first; p <= last; p += 1 {
		listed := false
		for c in cands {
			if c == p {
				listed = true
				break
			}
		}
		if !listed {
			thumb, full := page_keys(r, p, scale)
			if _, e := append(out, thumb, full); e != .None {
				return .Allocation
			}
		}
		if p == last {
			break
		}
	}
	return .None
}

Frame_Builder :: struct {
	r:      ^Reader,
	t:      ^Ticket,
	g:      ^Gpu,
	lw, lh: f64,
	scale2: [2]f64,
}

@(private)
push_span :: proc(t: ^Ticket, kind: Op_Kind, first: int) -> Error {
	n := len(t.spans)
	if n > 0 && t.spans[n - 1].kind == kind {
		t.spans[n - 1].count += 1
		return .None
	}
	if _, e := append(&t.spans, Span{kind, first, 1}); e != .None {
		return .Allocation
	}
	return .None
}

@(private)
push_quad :: proc(b: ^Frame_Builder, bounds, clip: metal.Rect, rgba: [4]f32) -> Error {
	if e := gpu_step(b.g); e != .None {
		return e
	}
	if rect_empty(bounds) || rect_empty(clip) || !(rgba[3] > 0) {
		return .None
	}
	t := b.t
	if _, e := append(&t.quads, metal.Quad{bounds = bounds, clip = clip, rgba = rgba}); e != .None {
		return .Allocation
	}
	return push_span(t, .Quads, len(t.quads) - 1)
}

// Sprite of the decimal page label at (+8, +8), size 16, line height 20. The sprite, its
// shaping and the bitmap are owned or released here; storage is reserved before any upload.
@(private)
push_label :: proc(b: ^Frame_Builder, pn: u32, origin: [2]f64, clip: metal.Rect) -> Error {
	if e := gpu_step(b.g); e != .None {
		return e
	}
	t := b.t
	a := t.allocator
	if reserve(&t.sprites, len(t.sprites) + 1) != .None || reserve(&t.sprite_draws, len(t.sprite_draws) + 1) != .None {
		return .Allocation
	}
	digits: [16]u8
	label := strconv.write_int(digits[:], i64(pn) + 1, 10)
	line: text.Line
	if e := text.line_init(&line, label, "", LABEL_SIZE, a); e != .None {
		return .Text
	}
	defer text.line_destroy(&line)
	m := text.line_metrics(&line)
	bm: text.Bitmap
	if e := text.rasterize(&bm, &line, LABEL_RGBA, b.scale2, a); e != .None {
		return .Text
	}
	defer text.bitmap_destroy(&bm)
	sp, aerr := new(text.Sprite, a)
	if aerr != .None {
		return .Allocation
	}
	if e := text.upload(sp, b.g.text_painter, &bm); e != .None {
		free(sp, a)
		return .Text
	}
	// Capacity was reserved above.
	append(&t.sprites, sp)
	append(
		&t.sprite_draws,
		text.Draw{sprite = sp, baseline = {origin.x + LABEL_OFFSET, text.baseline_y(m, origin.y + LABEL_OFFSET, LABEL_LINE_HEIGHT)}, clip = clip},
	)
	return push_span(t, .Sprites, len(t.sprite_draws) - 1)
}

// One quad per well-formed rectangle projected onto the truncated logical page size and
// translated by the fractional page origin.
@(private)
push_rects :: proc(b: ^Frame_Builder, rects: []page.Norm_Rect, rect: Rect, clip: metal.Rect, rgba: [4]f32) -> Error {
	pw := trunc_u32(fmax(rect.width, 1))
	ph := trunc_u32(fmax(rect.height, 1))
	for nr in rects {
		if !page.norm_rect_is_well_formed(nr) {
			continue
		}
		px := page.norm_rect_to_px(nr, pw, ph)
		bounds := metal.Rect {
			f64(rect.x) + f64(px.x0),
			f64(rect.y) + f64(px.y0),
			f64(px.x1) - f64(px.x0),
			f64(px.y1) - f64(px.y0),
		}
		if e := push_quad(b, bounds, clip, rgba); e != .None {
			return e
		}
	}
	return .None
}

// The open stroke of the drag polygon at 2 logical points. Zero-length segments are skipped
// and no closing edge is added. Prepared geometry and the draw record are owned by the ticket.
@(private)
push_stroke :: proc(b: ^Frame_Builder, rect: Rect, clip: metal.Rect) -> Error {
	if e := gpu_step(b.g); e != .None {
		return e
	}
	t := b.t
	r := b.r
	a := t.allocator
	buf: [4]page.Norm_Pt
	poly := drag_polygon(r, &buf)
	cmds, cerr := make([dynamic]paths.Command, 0, len(poly), a)
	if cerr != .None {
		return .Allocation
	}
	defer delete(cmds)
	last: paths.Point
	for p in poly {
		pt := paths.Point{f64(rect.x + rect.width * (f32(p.x) / 10000)), f64(rect.y + rect.height * (f32(p.y) / 10000))}
		if len(cmds) > 0 && pt == last {
			continue
		}
		verb := paths.Verb.Line if len(cmds) > 0 else paths.Verb.Move
		// Capacity len(poly) is reserved above, but an allocator failure must never be dropped.
		if _, aerr := append(&cmds, paths.Command{verb = verb, p = {pt, {}, {}}}); aerr != .None {
			return .Allocation
		}
		last = pt
	}
	if len(cmds) < 2 {
		return .None
	}
	if reserve(&t.prepared, len(t.prepared) + 1) != .None || reserve(&t.path_draws, len(t.path_draws) + 1) != .None {
		return .Allocation
	}
	pr, aerr := new(paths.Prepared, a)
	if aerr != .None {
		return .Allocation
	}
	if perr := paths.prepare(b.g.path_painter, t.target, cmds[:], paths.stroke_style(STROKE_WIDTH), pr, a); perr != .None {
		free(pr, a)
		return .Paths
	}
	append(&t.prepared, pr)
	append(&t.path_draws, paths.Draw{prepared = pr, clip = clip, color = SELECTION_STROKE()})
	return push_span(t, .Paths, len(t.path_draws) - 1)
}

// Everything one candidate page draws, in paint order: paper, image or label, highlights,
// live sentence preview, open stroke. `outer` is reader ∩ inherited clip ∩ target, `eff` that
// intersected with the page.
@(private)
build_page :: proc(b: ^Frame_Builder, pn: u32, rect: Rect, outer, eff: metal.Rect, lease_idx: int) -> Error {
	r := b.r
	t := b.t
	g := b.g
	page_rect_f := to_metal_rect(rect)
	if e := push_quad(b, page_rect_f, outer, PAPER_RGBA); e != .None {
		return e
	}
	if lease_idx >= 0 {
		if e := gpu_step(g); e != .None {
			return e
		}
		tex := pc.image_texture(t.leases[lease_idx].lease)
		if tex == nil || tex->device() != g.renderer.device {
			return .Metal
		}
		box, vis := metal.quad_pixel_box(metal.Quad{bounds = eff, clip = eff, rgba = {0, 0, 0, 1}}, b.lw, b.lh, t.pixels.x, t.pixels.y)
		if vis {
			// Capacity of images and spans is reserved by the caller before acquiring leases.
			append(&t.images, Image_Op{texture = tex, lease = lease_idx, rect = page_rect_f, box = box})
			if e := push_span(t, .Images, len(t.images) - 1); e != .None {
				return e
			}
		}
	} else if e := push_label(b, pn, {page_rect_f.x, page_rect_f.y}, eff); e != .None {
		return e
	}
	for h in r.highlights {
		if h.page != pn {
			continue
		}
		if e := push_rects(b, h.rects, rect, eff, quantize_color(h.rgba)); e != .None {
			return e
		}
	}
	if r.drag.active && r.drag.pageno == pn {
		sel, ok, serr := reader_selection(r)
		if serr != .None {
			return serr
		}
		if ok {
			e := push_rects(b, sel.rects[:], rect, eff, SELECTION_FILL())
			page.selection_destroy(&sel)
			if e != .None {
				return e
			}
		}
		if e := push_stroke(b, rect, eff); e != .None {
			return e
		}
	}
	return .None
}

// Prepare one frame. Replaces the cache demand (also with the empty set), probes the cache
// and builds the ticket. On any error the unpublished frame is discarded and nothing leaks;
// the demand replacement may already have reached the cache (the next complete request
// reconciles it). `gpu` may be nil for a headless ticket that only holds leases.
reader_prepare :: proc(r: ^Reader, gpu: ^Gpu, p: Frame_Params, allocator := context.allocator) -> (t: ^Ticket, err: Error) {
	if e := check_live(r); e != .None {
		return nil, e
	}
	if gpu != nil && !gpu.ready {
		return nil, .Bad_Input
	}
	// A device-backed Gpu must sample textures of its own device: a headless cache or a cache
	// on another device is rejected before anything is requested or leased.
	if gpu != nil && r.cache.device != gpu.renderer.device {
		return nil, .Metal
	}
	if !page.finite_f64(p.logical.x) || !page.finite_f64(p.logical.y) || !(p.logical.x > 0) || !(p.logical.y > 0) || p.pixels.x <= 0 || p.pixels.y <= 0 {
		return nil, .Bad_Input
	}
	if !page.finite_f64(p.clip.x) || !page.finite_f64(p.clip.y) || !page.finite_f64(p.clip.width) || !page.finite_f64(p.clip.height) {
		return nil, .Bad_Input
	}
	if p.clip.width < 0 || p.clip.height < 0 || !page.finite_f64(p.clip.x + p.clip.width) || !page.finite_f64(p.clip.y + p.clip.height) {
		return nil, .Bad_Input
	}
	sx := f64(p.pixels.x) / p.logical.x
	sy := f64(p.pixels.y) / p.logical.y
	scale := f32(sx)
	if !page.finite_f64(sx) || !page.finite_f64(sy) || !finite(scale) || !(scale > 0) || !(sy > 0) {
		return nil, .Bad_Input
	}

	cands := make([dynamic]u32, 0, 0, allocator)
	defer delete(cands)
	if e := candidates(r, &cands); e != .None {
		return nil, e
	}
	keys := make([dynamic]pc.Cache_Key, 0, 0, allocator)
	defer delete(keys)
	if e := demand_keys(r, cands[:], scale, &keys); e != .None {
		return nil, e
	}
	tk, terr := ticket_new(r.registry, gpu, p, allocator)
	if terr != .None {
		return nil, terr
	}
	if e := publish_demand(r, keys[:]); e != .None {
		ticket_free(tk)
		return nil, e
	}
	if e := fill_ticket(r, tk, gpu, p, cands[:], scale, sx, sy); e != .None {
		ticket_free(tk)
		return nil, e
	}
	if gpu != nil {
		if perr := paths.validate_draws(gpu.path_painter, tk.target, tk.path_draws[:]); perr != .None {
			ticket_free(tk)
			return nil, .Paths
		}
	}
	r.dirty = false
	r.registry.tickets_prepared += 1
	return tk, .None
}

@(private)
fill_ticket :: proc(r: ^Reader, t: ^Ticket, gpu: ^Gpu, p: Frame_Params, cands: []u32, scale: f32, sx, sy: f64) -> Error {
	b := Frame_Builder {
		r  = r,
		t  = t,
		g  = gpu,
		lw = p.logical.x,
		lh = p.logical.y,
	}
	b.scale2 = {sx, sy}
	target_rect := metal.Rect{0, 0, p.logical.x, p.logical.y}
	outer := rect_intersect(rect_intersect(to_metal_rect(r.bounds), p.clip), target_rect)
	for pn in cands {
		rect := page_rect(&r.hmap, r.zoom, r.scroll_y, pn, r.bounds)
		eff := rect_intersect(to_metal_rect(rect), outer)
		if rect_empty(eff) {
			continue
		}
		// Capacity first, so a lease can never be orphaned by a failed append.
		if reserve(&t.leases, len(t.leases) + 1) != .None || reserve(&t.images, len(t.images) + 1) != .None {
			return .Allocation
		}
		thumb, full := page_keys(r, pn, scale)
		lease_idx := -1
		look, lease, lres := pc.cache_get(r.cache, full)
		if lres != .None {
			return error_from_resource(lres)
		}
		key := full
		if look != .Ready {
			look, lease, lres = pc.cache_get(r.cache, thumb)
			if lres != .None {
				return error_from_resource(lres)
			}
			key = thumb
		}
		if look == .Ready {
			append(&t.leases, Lease_Rec{key = key, lease = lease})
			r.registry.live_leases += 1
			lease_idx = len(t.leases) - 1
		}
		if gpu == nil {
			continue
		}
		if e := build_page(&b, pn, rect, outer, eff, lease_idx); e != .None {
			return e
		}
	}
	return .None
}

// ---------------------------------------------------------------------------
// Encoding

@(private)
emit_images :: proc(g: ^Gpu, enc: ^MTL.RenderCommandEncoder, t: ^Ticket, first, count: int) {
	w, h := t.pixels.x, t.pixels.y
	lw, lh := t.logical.x, t.logical.y
	sx, sy := f64(w) / lw, f64(h) / lh
	enc->setRenderPipelineState(g.pipeline)
	for i in first ..< first + count {
		op := t.images[i]
		consts := Image_Constants {
			rect = {
				f32(2 * op.rect.x / lw - 1),
				f32(1 - 2 * op.rect.y / lh),
				f32(2 * (op.rect.x + op.rect.width) / lw - 1),
				f32(1 - 2 * (op.rect.y + op.rect.height) / lh),
			},
			box  = {f32(op.rect.x * sx), f32(op.rect.y * sy), f32(op.rect.width * sx), f32(op.rect.height * sy)},
		}
		enc->setScissorRect(
			MTL.ScissorRect {
				x = NS.UInteger(op.box.left),
				y = NS.UInteger(op.box.top),
				width = NS.UInteger(op.box.right - op.box.left),
				height = NS.UInteger(op.box.bottom - op.box.top),
			},
		)
		enc->setVertexBytes(([^]byte)(&consts)[:size_of(Image_Constants)], 0)
		enc->setFragmentTexture(op.texture, 0)
		enc->drawPrimitives(.TriangleStrip, 0, 4)
	}
	// Restore the agreed full scissor for the next span and the host.
	enc->setScissorRect(MTL.ScissorRect{x = 0, y = 0, width = NS.UInteger(w), height = NS.UInteger(h)})
}

// Validate everything, then emit the spans in paint order into the host's active encoder
// (full-target viewport, default raster state). Errors found by validation leave the encoder
// untouched. `partial` is true when a failure happened after commands were issued: the host
// must discard its command buffer before aborting the ticket. On success only the actually
// drawn keys are marked painted, then the cache is flushed once through the shared sink.
ticket_encode :: proc(t: ^Ticket, enc: ^MTL.RenderCommandEncoder, target: ^MTL.Texture) -> (err: Error, partial: bool) {
	ensure(t.self == t, "ticket is not live")
	g := t.gpu
	// A ticket encodes once: a second call would re-mark keys and re-flush.
	if t.state != .Prepared || t.encoded || g == nil || !g.ready || enc == nil || target == nil {
		return .Bad_Input, false
	}
	device := g.renderer.device
	if enc->device() != device || target->device() != device {
		return .Metal, false
	}
	if target->pixelFormat() != metal.PIXEL_FORMAT || target->sampleCount() != 1 || .RenderTarget not_in target->usage() {
		return .Metal, false
	}
	if int(target->width()) != t.pixels.x || int(target->height()) != t.pixels.y {
		return .Bad_Input, false
	}
	for op in t.images {
		if op.texture == nil || op.texture->device() != device {
			return .Metal, false
		}
	}
	if verr := text.validate_draws(g.text_painter, target, t.logical, t.sprite_draws[:]); verr != .None {
		return .Text, false
	}
	if perr := paths.validate_draws(g.path_painter, t.target, t.path_draws[:]); perr != .None {
		return .Paths, false
	}
	for span, i in t.spans {
		if g.inject.fail_encode_at > 0 && i + 1 == g.inject.fail_encode_at {
			return .Injected, i > 0
		}
		switch span.kind {
		case .Quads:
			metal.emit_quads(g.renderer, enc, t.logical, t.pixels, t.quads[span.first:span.first + span.count], nil)
		case .Images:
			emit_images(g, enc, t, span.first, span.count)
		case .Sprites:
			if e := text.emit_draws(g.text_painter, enc, target, t.logical, t.sprite_draws[span.first:span.first + span.count]); e != .None {
				return .Text, true
			}
		case .Paths:
			if e := paths.emit_paths(g.path_painter, enc, t.target, t.path_draws[span.first:span.first + span.count]); e != .None {
				return .Paths, true
			}
		}
	}
	for op in t.images {
		pc.cache_mark_painted(t.cache, t.leases[op.lease].key)
	}
	registry_flush(t.reg)
	t.encoded = true
	return .None, false
}
