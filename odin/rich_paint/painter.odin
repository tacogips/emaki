#+build darwin
package rich_paint

// Painter lifecycle and the parent-facing frame API.
//
//   painter_init -> begin_frame -> prepare_panel* -> encode_panel* -> submit | abort
//   -> complete(token) after the GPU reached a terminal status -> painter_destroy
//
// The parent owns the command buffer, the render pass, the encoder boundaries, the
// commit and the completion handler. A frame is single threaded; completion
// notifications must be queued to the owner thread before calling complete.

import ga "../../vendor/gekko/atlas"
import "core:sync"
import gpu "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"

// Monotonic painter identities: a destroyed painter's handles never match a later painter
// that happens to live at the same address.
@(private = "file")
owner_counter: u64

Media_Op :: struct {
	id:      u64,
	slot:    gpu.Rect,
	clip:    gpu.Rect,
	clip_px: gpu.Pixel_Box,
}

Panel_Rec :: struct {
	span_first, span_count: int,
	provider:               Media_Provider,
}

// Per-slot storage, reused (capacity retained) from frame to frame. Operations are
// stored by index so growth never invalidates anything.
Frame_Rec :: struct {
	binding: Frame_Binding,
	submitted: Token,
	command: ^gpu.Command,
	renderer: ^gpu.Renderer,
	renderer_snapshot: gpu.Renderer,
	clear_pass: bool,
	clear_color: gpu.Clear_Color,
	target:  ^gpu.Texture,
	logical: [2]f64,
	pixels:  [2]int,
	scale:   [2]f64,
	quads:   [dynamic]gpu.Quad,
	draws:   [dynamic]Sprite_Draw,
	medias:  [dynamic]Media_Op,
	spans:   [dynamic]Span,
	panels:  [dynamic]Panel_Rec,
}

Media_Index :: struct {
	id:    u64,
	index: int,
}

// A hold protects all writable atlas pages until command disposition is known.
// Its identity is populated by the scoped owner when that protocol is installed.
Painter_Hold_Kind :: enum {None, Uncertain, Quarantine}
Painter_Hold :: struct {
	kind: Painter_Hold_Kind,
	frame: Frame_Handle,
	owner, serial: u64,
}

// Painter must stay at a stable address and be destroyed after every frame completed.
Painter :: struct {
	allocator:     A,
	renderer:      ^gpu.Renderer,
	tp:            ^text.Painter,
	limits:        Limits,
	ledger:        Ledger,
	frames:        []Frame_Rec,
	fonts:         [dynamic]Font_Rec,
	label_fonts:   [dynamic]Label_Font,
	entries:       [dynamic]^Entry,
	free_ids:      [dynamic]u32,
	index:         map[Cache_Key]u32,
	clock:         u64,
	stats:         Stats,
	scratch_pages: [dynamic]u32, // distinct atlas pages of the panel being prepared
	face_fonts:    [dynamic]u32,
	media_index:   [dynamic]Media_Index,
	raw_index:     [dynamic]Media_Index,
	pipeline:      ga.Pipeline,
	textures:      []ga.Texture, // stable GPU slots, indexed by the page ledger
	pages:         [dynamic]Atlas_Page,
	dim:           i32, // page edge in texels
	page_bytes:    u64,
	live_pages:    int,
	cold_hit:      bool, // the panel being prepared rastered something
	leaked_ids:    int, // entry ids lost to a failed free-list append (never expected)
	faults:        Faults, // test-only fault injection
	traversing:    bool, // excludes reentrant painter mutation during callbacks
	hold:          Painter_Hold,
	ready:         bool,
}

@(private)
painter_excluded :: proc(p: ^Painter) -> bool {
	return p.traversing || p.hold.kind != .None
}

// painter_init borrows a ready renderer and Gekko text painter (same device) and owns
// bounded scratch and cache storage allocated from `allocator`.
painter_init :: proc(p: ^Painter, renderer: ^gpu.Renderer, tp: ^text.Painter, allocator: A, limits := DEFAULT_LIMITS) -> Error {
	if p == nil || renderer == nil || tp == nil || allocator.procedure == nil {
		return .Bad_Input
	}
	if p.ready && painter_excluded(p) {
		return .Busy
	}
	if limits.max_frames <= 0 || limits.max_panels <= 0 || limits.max_cache_entries <= 0 || limits.max_cache_entries > MAX_CACHE_ENTRIES ||
	   limits.max_cache_bytes == 0 || limits.max_fonts <= 0 || limits.max_span <= 0 || limits.max_ops <= 0 {
		return .Bad_Input
	}
	if limits.atlas_page_dim < MIN_ATLAS_DIM || limits.atlas_page_dim > MAX_ATLAS_DIM || limits.max_atlas_pages <= 0 || limits.max_atlas_pages > MAX_ATLAS_PAGES {
		return .Bad_Input
	}
	page_bytes := u64(limits.atlas_page_dim) * u64(limits.atlas_page_dim) * 4
	if page_bytes > limits.max_cache_bytes {
		return .Bad_Input // not even one page fits the budget
	}
	if !gpu.ready(renderer) || tp.renderer != renderer || !tp.ready {
		return .Not_Ready
	}
	p^ = {}
	p.allocator = allocator
	p.renderer = renderer
	p.tp = tp
	p.limits = limits
	p.dim = i32(limits.atlas_page_dim)
	p.page_bytes = page_bytes
	owner := sync.atomic_add(&owner_counter, 1) + 1
	if err := ledger_init(&p.ledger, allocator, owner, limits.max_frames, limits.max_panels, limits.max_atlas_pages, limits.max_atlas_pages, max(u64) - 1); err != .None {
		p^ = {}
		return err
	}
	frames, ferr := make([]Frame_Rec, limits.max_frames, allocator)
	if ferr != nil {
		ledger_destroy(&p.ledger)
		p^ = {}
		return .Out_Of_Memory
	}
	p.frames = frames
	for &f in p.frames {
		f.quads = make([dynamic]gpu.Quad, 0, 0, allocator)
		f.draws = make([dynamic]Sprite_Draw, 0, 0, allocator)
		f.medias = make([dynamic]Media_Op, 0, 0, allocator)
		f.spans = make([dynamic]Span, 0, 0, allocator)
		f.panels = make([dynamic]Panel_Rec, 0, 0, allocator)
	}
	p.fonts = make([dynamic]Font_Rec, 0, 0, allocator)
	p.label_fonts = make([dynamic]Label_Font, 0, 0, allocator)
	p.entries = make([dynamic]^Entry, 0, 0, allocator)
	p.free_ids = make([dynamic]u32, 0, 0, allocator)
	p.scratch_pages = make([dynamic]u32, 0, 0, allocator)
	p.face_fonts = make([dynamic]u32, 0, 0, allocator)
	p.media_index = make([dynamic]Media_Index, 0, 0, allocator)
	p.raw_index = make([dynamic]Media_Index, 0, 0, allocator)
	p.pages = make([dynamic]Atlas_Page, 0, 0, allocator)
	p.index = make(map[Cache_Key]u32, 0, allocator)
	// One free-list slot per possible entry id (max_cache_entries <= MAX_CACHE_ENTRIES), so
	// dropping regions never allocates and never loses an id.
	if reserve(&p.free_ids, limits.max_cache_entries) != nil || reserve(&p.pages, limits.max_atlas_pages) != nil {
		painter_release(p)
		return .Out_Of_Memory
	}
	if err := atlas_pipeline_init(p); err != .None {
		painter_release(p)
		return err
	}
	p.ready = true
	return .None
}

@(private)
painter_release :: proc(p: ^Painter) {
	for &f in p.frames {
		delete(f.quads)
		delete(f.draws)
		delete(f.medias)
		delete(f.spans)
		delete(f.panels)
	}
	delete(p.frames, p.allocator)
	fonts_destroy(p)
	cache_destroy(p)
	atlas_destroy(p)
	delete(p.face_fonts)
	delete(p.media_index)
	delete(p.raw_index)
	ledger_destroy(&p.ledger)
	p^ = {}
}

// painter_destroy fails with .Pinned (changing nothing) while a frame is open or
// submitted but not yet completed: the GPU may still read cache textures.
painter_destroy :: proc(p: ^Painter) -> Error {
	if p == nil || !p.ready {
		return .None
	}
	if painter_excluded(p) || !ledger_idle(&p.ledger) {
		return .Pinned
	}
	painter_release(p)
	return .None
}

painter_stats :: proc(p: ^Painter) -> Stats {
	if p == nil {
		return {}
	}
	return p.stats
}

// painter_cache_bytes reports the bytes of all live atlas page textures and the number of
// cached regions.
painter_cache_bytes :: proc(p: ^Painter) -> (bytes: u64, entries: int) {
	if p == nil || !p.ready {
		return 0, 0
	}
	return u64(p.live_pages) * p.page_bytes, len(p.index)
}

@(private)
frame_rec :: proc(p: ^Painter, slot: u32) -> ^Frame_Rec {
	return &p.frames[slot]
}

// begin_frame validates the actual parent attachment with Gekko's pass validation
// before the parent opens the encoder, and reserves a frame slot. `descriptor` is
// the render pass the parent will open; `clear_pass` states whether it clears.
// The target texture and command buffer stay owned by the parent and must outlive
// the frame (until complete or abort).
begin_frame :: proc(
	p: ^Painter,
	cmd: ^gpu.Command,
	descriptor: ^gpu.Pass,
	target: ^gpu.Texture,
	logical_size: [2]f64,
	clear_pass := false,
	clear_color := gpu.Clear_Color{0, 0, 0, 1},
) -> (
	Frame_Handle,
	Error,
) {
	if p == nil || !p.ready {
		return {}, .Not_Ready
	}
	if painter_excluded(p) {
		return {}, .Busy
	}
	if cmd == nil || descriptor == nil || target == nil {
		return {}, .Bad_Input
	}
	if err := text.validate_pass_descriptor(p.tp, cmd, descriptor, target, logical_size, clear_pass, clear_color); err != .None {
		if err == .Metal || err == .Not_Ready {
			return {}, Error.Metal
		}
		return {}, Error.Bad_Input
	}
	extent := gpu.target_size(target)
	w, h := extent.x, extent.y
	scale, ok := text.scale_for_target(logical_size.x, logical_size.y, w, h)
	if !ok {
		return {}, .Bad_Input
	}
	handle, err := ledger_begin(&p.ledger)
	if err != .None {
		return {}, err
	}
	fr := frame_rec(p, handle.slot)
	clear(&fr.quads)
	clear(&fr.draws)
	clear(&fr.medias)
	clear(&fr.spans)
	clear(&fr.panels)
	fr.target = target
	fr.command = cmd
	fr.renderer = p.renderer
	fr.renderer_snapshot = p.renderer^
	fr.clear_pass = clear_pass
	fr.clear_color = clear_color
	fr.logical = logical_size
	fr.pixels = {w, h}
	fr.scale = scale
	return handle, .None
}

// submit transfers every pin of the encoded panels to one token. The parent commits
// the command buffer after submit succeeds. Nothing here allocates, so it cannot fail
// for lack of memory. A poisoned frame must be aborted instead.
submit :: proc(p: ^Painter, frame: Frame_Handle) -> (Token, Error) {
	if p == nil || !p.ready {
		return {}, .Not_Ready
	}
	if painter_excluded(p) {
		return {}, .Busy
	}
	if _,e := ledger_frame(&p.ledger,frame); e == .None && frame_rec(p,frame.slot).binding.owner != 0 {return {}, .Busy}
	token, err := ledger_submit(&p.ledger, frame)
	return token, err
}

// abort discards an open or poisoned frame. The parent guarantees the command buffer
// will never execute (it is never committed, or was never enqueued).
abort :: proc(p: ^Painter, frame: Frame_Handle) -> Error {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	if painter_excluded(p) {
		return .Busy
	}
	if _,e := ledger_frame(&p.ledger,frame); e == .None && frame_rec(p,frame.slot).binding.owner != 0 {return .Busy}
	return abort_locked(p,frame)
}

@(private)
abort_locked :: proc(p: ^Painter,frame: Frame_Handle) -> Error {
	err := ledger_abort(&p.ledger, frame)
	if err == .None {
		p.stats.aborted += 1
		frame_clear(p, frame.slot)
	}
	return err
}

// complete retires a submitted frame exactly once, after the command buffer reached
// a terminal status (success or failure). Duplicate, stale and foreign tokens are
// rejected without changing ownership.
complete :: proc(p: ^Painter, token: Token) -> Error {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	if painter_excluded(p) {
		return .Busy
	}
	if _,e := ledger_frame(&p.ledger,Frame_Handle{token.owner,token.slot,token.gen}); e == .None && frame_rec(p,token.slot).binding.owner != 0 {return .Busy}
	return complete_locked(p,token)
}

@(private)
complete_locked :: proc(p: ^Painter,token: Token) -> Error {
	err := ledger_complete(&p.ledger, token)
	if err == .None {
		p.stats.retired += 1
		frame_clear(p, token.slot)
	}
	return err
}

@(private)
frame_clear :: proc(p: ^Painter, slot: u32) {
	fr := frame_rec(p, slot)
	clear(&fr.quads)
	clear(&fr.draws)
	clear(&fr.medias)
	clear(&fr.spans)
	clear(&fr.panels)
	fr.target = nil
	fr.command = nil
	fr.binding = {}
	fr.submitted = {}
	fr.renderer = nil
	fr.renderer_snapshot = {}
	fr.clear_pass = false
	fr.clear_color = {}
}
