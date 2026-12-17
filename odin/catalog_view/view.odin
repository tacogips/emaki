#+build darwin
// view.odin: an embeddable page catalog that shares one Registry and one Page_Bitmap_Cache with
// readers. Port of crates/emaki-pdf-gpui/src/catalog_view.rs at emaki 6937479 on top of the
// reviewed geometry in odin/page_catalog. Geometry is never reimplemented here: every layout,
// hit, focus-range and gesture decision is a call into page_catalog, and the pure queries the
// view adds (window_slot, focus_step, nearest_offset) live in nav.odin and are proved in Lean.
//
// Ownership
//   * The caller owns an Owner (zeroed, stable address). init/replace allocate the View and hand
//     out a generation checked Handle. close and replace invalidate every older handle and
//     capture id; the generation is never reused (the Owner keeps the tombstone).
//   * The view owns exactly one cache consumer and one mailbox subscription. It releases only
//     those. It never polls the cache, pops drops, retires tickets or touches a reader.
//   * Frames come from rd.prepare_pages and are owned by the host (submit, abort, retire). The
//     view only remembers at most Limits.max_live_frames ids to bound its own budget.
//   * Slices in State and in a LassoDone event borrow view storage and expire at the next
//     mutating entry.
//
// Threading: serialized and non-reentrant on the owner thread, by contract (not enforced).
package catalog_view

import "base:runtime"
import "core:math"
import grid "../page_catalog"
import pg "../page"
import pc "../pdf_cache"
import rd "../pdf_reader"
import gfx "../../vendor/gekko/gpu"

Error :: enum u8 {
	None,
	Bad_Input,
	Stale, // handle or capture of an older generation, closed or foreign
	Capacity, // a Limits bound would be exceeded
	Allocation,
	Overflow,
	Cache,
	Geometry,
	Device,
	Paths,
	Text,
	Injected,
}

Key :: enum u8 {
	Left,
	Right,
	Up,
	Down,
	Enter,
	Escape,
	Other, // every key the host does not map: bubbles
}

Bounds :: struct {
	x, y, width, height: f64,
}

Limits :: struct {
	max_cells:       int, // visible pages including overscan
	max_highlights:  int,
	max_rects:       int, // total highlight rectangles
	max_points:      int, // lasso samples
	max_live_frames: int,
}

DEFAULT_LIMITS :: Limits {
	max_cells       = 4096,
	max_highlights  = 4096,
	max_rects       = 16384,
	max_points      = 4096,
	max_live_frames = 3,
}

CARD_DEFAULT :: f64(160)
GAP :: f64(8)
FALLBACK_ASPECT :: f64(0.75)
LINE_POINTS :: f64(40)
THUMB_MAX_EDGE :: f64(720)

// Owner is opaque. Start from Owner{}.
Owner :: struct {
	self:       ^Owner,
	generation: u64, // last issued generation, nonwrapping
	view:       ^View, // nil when closed
}

Handle :: struct {
	owner:      ^Owner,
	generation: u64,
}

// Zero serial means "no capture".
Capture_Id :: struct {
	owner:      ^Owner,
	generation: u64,
	serial:     u64,
}

Event_Kind :: enum u8 {
	None,
	Page_Activated,
	Lasso_Done,
}

Event :: struct {
	owner:      ^Owner, // identity of the emitting Owner; extract rejects a foreign one
	kind:       Event_Kind,
	generation: u64,
	source_id:  u64,
	page:       u32,
	serial:     u64, // Lasso_Done only
	points:     []pg.Norm_Pt, // Lasso_Done only; borrows view storage until the next mutation
}

Result :: struct {
	err:             Error,
	consumed:        bool,
	request_focus:   bool,
	invalidate:      bool,
	capture:         Capture_Id, // nonzero serial: the host should capture the pointer
	release_capture: bool,
	reason:          grid.Reason,
	event:           Event,
}

Cell :: struct {
	page:   u32,
	aspect: f64,
	rect:   grid.Rect, // full page rectangle, pane local; valid only when ok
	ok:     bool,
}

@(private)
Cell_Key :: struct {
	key: pc.Cache_Key,
	ok:  bool,
}

State :: struct {
	generation:     u64,
	source_id:      u64,
	doc:            grid.Document,
	mode:           grid.Mode,
	visible:        bool,
	has_layout:     bool,
	frame:          u64,
	pane:           Bounds,
	scroll:         f64,
	max_scroll:     f64,
	focus:          u32,
	has_focus:      bool,
	hover:          u32,
	has_hover:      bool,
	capture:        Capture_Id,
	dirty:          bool,
	notifications:  int,
	span:           grid.Page_Range, // visible pages including overscan
	cells:          []Cell, // borrowed
	wanted:         []pc.Cache_Key, // borrowed: last published demand
	token:          rd.Token, // mailbox subscription
	effective_clip: gfx.Rect, // outer clip in target coordinates (empty before a pane exists)
	samples:        []pg.Norm_Pt, // borrowed: active lasso samples, empty when idle
	live_frames:    int,
	meta_reads:     int, // owner-side metadata reads since init
	layouts:        int,
	prepares:       int,
}

@(private)
Completion :: struct {
	valid:      bool,
	owner:      ^Owner,
	notes:      int, // mailbox.notifications when recorded
	generation: u64,
	source_id:  u64,
	serial:     u64,
	page:       u32,
	count:      int,
}

View :: struct {
	self:          ^View,
	owner:         ^Owner,
	generation:    u64,
	allocator:     runtime.Allocator,
	registry:      ^rd.Registry,
	cache:         ^pc.Page_Bitmap_Cache,
	source:        pg.Page_Source,
	source_id:     u64,
	consumer_off:  bool, // dormant cache keys must be cleared before enabling this consumer
	meta_stale:    bool, // cells hold fallback aspects: metadata was deferred while hidden or clipped
	count:         u32,
	limits:        Limits,
	consumer:      pc.Consumer_Id,
	token:         rd.Token,
	mailbox:       rd.Mailbox,
	pane:          Bounds,
	has_pane:      bool,
	target:        rd.Frame_Params,
	has_target:    bool,
	card:          f64,
	visible:       bool,
	mode:          grid.Mode,
	requested:     grid.Page_Range,
	doc:           grid.Document,
	scroll:        f64,
	max_scroll:    f64,
	focus:         u32,
	has_focus:     bool,
	hover:         u32,
	has_hover:     bool,
	layout:        grid.Layout,
	has_layout:    bool,
	frame:         u64,
	span:          grid.Page_Range,
	cells:         [dynamic]Cell, // reusable, capacity limits.max_cells
	demand:        [dynamic]pc.Cache_Key, // reusable, last published demand
	descs:         [dynamic]rd.Page_Desc, // reusable prepare scratch
	ckeys:         [dynamic]Cell_Key, // reusable, parallel to cells
	staged:        [dynamic]pc.Cache_Key, // reusable demand staging
	cap_origin:    grid.Point, // pane origin when the active capture began
	gesture:      grid.Gesture, // bound at a stable heap address
	storage:       []pg.Norm_Pt,
	highlights:    []pg.Page_Highlight, // owned deep copy sorted by (page, ordinal)
	rect_total:    int,
	frames:        [dynamic]rd.Frame_Id, // capacity limits.max_live_frames
	dirty:         bool,
	completion:    Completion,
	meta_reads:    int,
	layouts:       int,
	prepares:      int,
}

DEFAULT_RESULT :: Result{}

// ---------------------------------------------------------------------------
// Errors and handles

@(private)
map_rd :: proc(e: rd.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Bad_Input:
		return .Bad_Input
	case .Bad_Geometry:
		return .Geometry
	case .Released:
		return .Stale
	case .Allocation:
		return .Allocation
	case .Overflow:
		return .Overflow
	case .Metal:
		return .Device
	case .Paths:
		return .Paths
	case .Text:
		return .Text
	case .Cache:
		return .Cache
	case .Injected:
		return .Injected
	}
	return .Bad_Input
}

@(private)
map_res :: proc(r: pg.Resource_Error) -> Error {
	return map_rd(rd.error_from_resource(r))
}

// view_of validates the handle before any internal pointer is followed.
@(private)
view_of :: proc(h: Handle) -> ^View {
	o := h.owner
	if o == nil || o.self != o || h.generation == 0 || o.generation != h.generation {
		return nil
	}
	v := o.view
	if v == nil || v.self != v || v.generation != h.generation {
		return nil
	}
	return v
}

@(private)
capture_live :: proc(v: ^View, c: Capture_Id) -> bool {
	if c.owner != v.owner || c.generation != v.generation || c.serial == 0 {
		return false
	}
	gs, ok := grid.gesture_state(&v.gesture)
	return ok && gs.active && gs.capture.serial == c.serial
}

// Every mutating entry invalidates the completion record first: the lasso samples it refers
// to live in storage the next gesture entry may overwrite.
@(private)
begin :: proc(v: ^View) {
	v.completion = {}
}

// A registry notification since the completion was recorded invalidates it.
@(private)
completion_fresh :: proc(v: ^View) -> bool {
	return v.completion.valid && v.completion.notes == v.mailbox.notifications
}

// ---------------------------------------------------------------------------
// Construction

@(private)
free_highlights :: proc(v: ^View) {
	for h in v.highlights {
		delete(h.rects, v.allocator)
	}
	delete(v.highlights, v.allocator)
	v.highlights = nil
	v.rect_total = 0
}

@(private)
view_free :: proc(v: ^View) {
	a := v.allocator
	free_highlights(v)
	delete(v.cells)
	delete(v.demand)
	delete(v.descs)
	delete(v.ckeys)
	delete(v.staged)
	delete(v.frames)
	delete(v.storage, a)
	v.self = nil
	free(v, a)
}

@(private)
source_valid :: proc(s: pg.Page_Source) -> bool {
	t := s.table
	return t != nil && t.source_id != nil && t.page_count != nil && t.page_meta != nil && t.text_layer != nil && t.image_regions != nil && t.render != nil
}

@(private)
limits_valid :: proc(l: Limits) -> bool {
	return l.max_cells > 0 && l.max_highlights >= 0 && l.max_rects >= 0 && l.max_points > 0 && l.max_live_frames > 0
}

// Build a fully registered view for generation `gen` without publishing it.
@(private)
view_build :: proc(o: ^Owner, reg: ^rd.Registry, source: pg.Page_Source, limits: Limits, gen: u64, allocator: runtime.Allocator) -> (v: ^View, err: Error) {
	node, nerr := new(View, allocator)
	if nerr != .None {
		return nil, .Allocation
	}
	node.allocator = allocator
	node.limits = limits
	cells, c1 := make([dynamic]Cell, 0, limits.max_cells, allocator)
	demand, c2 := make([dynamic]pc.Cache_Key, 0, limits.max_cells, allocator)
	descs, c3 := make([dynamic]rd.Page_Desc, 0, limits.max_cells, allocator)
	frames, c4 := make([dynamic]rd.Frame_Id, 0, limits.max_live_frames, allocator)
	storage, c5 := make([]pg.Norm_Pt, limits.max_points, allocator)
	ckeys, c6 := make([dynamic]Cell_Key, 0, limits.max_cells, allocator)
	staged, c7 := make([dynamic]pc.Cache_Key, 0, limits.max_cells, allocator)
	node.cells = cells
	node.demand = demand
	node.descs = descs
	node.frames = frames
	node.storage = storage
	node.ckeys = ckeys
	node.staged = staged
	if c1 != .None || c2 != .None || c3 != .None || c4 != .None || c5 != .None || c6 != .None || c7 != .None {
		view_free(node)
		return nil, .Allocation
	}
	count := pg.page_source_page_count(source)
	node.self = node
	node.owner = o
	node.generation = gen
	node.registry = reg
	node.cache = reg.cache
	node.source = source
	node.source_id = pg.page_source_id(source)
	node.count = count
	node.card = CARD_DEFAULT
	node.visible = true
	node.mode = .Browse
	node.requested = grid.Page_Range{0, count}
	node.doc = grid.document(gen, count, node.requested)
	if count > 0 {
		node.focus, node.has_focus = grid.clamp_focus(node.doc, 0)
	}
	node.dirty = true
	if !grid.gesture_init(&node.gesture, .Browse, node.doc, node.storage) {
		view_free(node)
		return nil, .Bad_Input
	}
	if berr := rd.registry_bind(reg, source); berr != .None {
		view_free(node)
		return nil, map_rd(berr)
	}
	consumer, cres := pc.cache_register(reg.cache, source)
	if cres != .None {
		rd.registry_unbind(reg, node.source_id)
		view_free(node)
		return nil, map_res(cres)
	}
	node.consumer = consumer
	tok, serr := rd.registry_subscribe_mailbox(reg, &node.mailbox)
	if serr != .None {
		rd.registry_release_consumer(reg, consumer)
		rd.registry_unbind(reg, node.source_id)
		view_free(node)
		return nil, map_rd(serr)
	}
	node.token = tok
	return node, .None
}

// Tear down exactly this view's registrations. Frames already prepared keep their own leases.
@(private)
view_destroy :: proc(v: ^View) {
	rd.registry_unsubscribe(v.registry, v.token)
	rd.registry_release_consumer(v.registry, v.consumer)
	rd.registry_unbind(v.registry, v.source_id)
	view_free(v)
}

// init creates a catalog over a borrowed page source. The source table and state must outlive
// the last release of the cache consumer, and the registry must be the one every reader of the
// cache uses. Never calls reader_init: no document wide map is built.
init :: proc(o: ^Owner, reg: ^rd.Registry, source: pg.Page_Source, limits: Limits = DEFAULT_LIMITS, allocator := context.allocator) -> (h: Handle, err: Error) {
	if o == nil || (o.self != nil && o.self != o) || reg == nil || reg.self != reg || !source_valid(source) || !limits_valid(limits) {
		return {}, .Bad_Input
	}
	if o.view != nil {
		return {}, .Bad_Input // live: close first
	}
	if !rd.registry_owns_consumers(reg) || !rd.registry_source_compatible(reg, source) {
		return {}, .Bad_Input // conflicting live binding of the same source id
	}
	if o.generation == max(u64) {
		return {}, .Overflow
	}
	gen := o.generation + 1
	v, berr := view_build(o, reg, source, limits, gen, allocator)
	if berr != .None {
		return {}, berr
	}
	o.self = o
	o.generation = gen
	o.view = v
	return Handle{owner = o, generation = gen}, .None
}

// replace swaps the source transactionally: the new consumer and subscription exist before
// the old ones are released, so a same-source replacement keeps a consumer alive throughout.
// Pane, target, card, visibility and mode survive; document state, highlights, scroll, focus,
// hover and captures reset. On error the old view is untouched.
replace :: proc(h: Handle, source: pg.Page_Source) -> (nh: Handle, err: Error) {
	old := view_of(h)
	if old == nil {
		return {}, .Stale
	}
	if !source_valid(source) {
		return {}, .Bad_Input
	}
	if !rd.registry_owns_consumers(old.registry) || !rd.registry_source_compatible(old.registry, source) {
		return {}, .Bad_Input
	}
	o := old.owner
	if o.generation == max(u64) {
		return {}, .Overflow
	}
	gen := o.generation + 1
	nv, berr := view_build(o, old.registry, source, old.limits, gen, old.allocator)
	if berr != .None {
		return {}, berr
	}
	nv.pane, nv.has_pane = old.pane, old.has_pane
	nv.target, nv.has_target = old.target, old.has_target
	nv.card = old.card
	nv.visible = old.visible
	if !old.visible {
		pc.cache_set_visible(nv.cache, nv.consumer, false)
	}
	if nv.mode != old.mode {
		if out := grid.set_mode(&nv.gesture, old.mode); out.kind == .Invalid {
			view_destroy(nv)
			return {}, .Bad_Input
		}
		nv.mode = old.mode
	}
	if cerr := commit_layout(nv, 0); cerr != .None {
		view_destroy(nv)
		return {}, cerr
	}
	// Preserve the live-frame budget across replacement: frames the host still owns keep counting.
	prune_frames(old)
	for fid in old.frames {
		append(&nv.frames, fid) // old.frames <= max_live_frames == capacity of nv.frames
	}
	o.generation = gen
	o.view = nv
	view_destroy(old)
	return Handle{owner = o, generation = gen}, .None
}

// close invalidates the handle and every capture id, releases only this view's consumer and
// subscription and frees its buffers. Exactly one close succeeds. Published frames are not
// aborted: the host still owns them.
close :: proc(h: Handle) -> bool {
	v := view_of(h)
	if v == nil {
		return false
	}
	v.owner.view = nil
	view_destroy(v)
	return true
}

// ---------------------------------------------------------------------------
// Geometry

// Metrics for keyboard arithmetic: before the first pane the width is the card default and the
// height zero.
@(private)
geometry :: proc(v: ^View) -> (m: grid.Grid_Metrics, d, height, max_scroll: f64, ok: bool) {
	width := v.pane.width if v.has_pane && v.pane.width > 0 else CARD_DEFAULT
	height = v.pane.height if v.has_pane else 0
	met, mok := grid.grid_metrics(width, v.card, GAP)
	if !mok {
		return {}, 0, 0, 0, false
	}
	rows, rok := grid.row_count(v.doc, met.cols)
	if !rok {
		return {}, 0, 0, 0, false
	}
	d = met.cell_h + met.gap
	max_scroll = max(0, f64(rows) * d - height)
	return met, d, height, max_scroll, true
}

@(private)
rect_intersect :: proc(a, b: gfx.Rect) -> gfx.Rect {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.width, b.x + b.width)
	y1 := min(a.y + a.height, b.y + b.height)
	return gfx.Rect{x0, y0, max(x1 - x0, 0.0), max(y1 - y0, 0.0)}
}

@(private)
rect_empty :: proc(r: gfx.Rect) -> bool {
	return !(r.width > 0) || !(r.height > 0)
}

// The outer clip in target coordinates: target rectangle intersect inherited clip intersect
// pane. Before a target is known only the pane applies.
@(private)
outer_clip :: proc(v: ^View) -> gfx.Rect {
	if !v.has_pane {
		return {}
	}
	pane := gfx.Rect{v.pane.x, v.pane.y, v.pane.width, v.pane.height}
	if !v.has_target {
		return pane
	}
	t := gfx.Rect{0, 0, v.target.logical.x, v.target.logical.y}
	return rect_intersect(rect_intersect(t, v.target.clip), pane)
}

// Pane local point of a target space position, or ok=false when the half-open outer clip does
// not contain it or the position is not finite.
@(private)
local_point :: proc(v: ^View, pos: grid.Point) -> (p: grid.Point, ok: bool) {
	if !pg.finite_f64(pos.x) || !pg.finite_f64(pos.y) || !v.has_pane {
		return {}, false
	}
	o := outer_clip(v)
	if rect_empty(o) || !(pos.x >= o.x && pos.x < o.x + o.width && pos.y >= o.y && pos.y < o.y + o.height) {
		return {}, false
	}
	return grid.Point{pos.x - v.pane.x, pos.y - v.pane.y}, true
}

// Input is live only when the view is visible, laid out and the outer clip is nonempty.
@(private)
input_live :: proc(v: ^View) -> bool {
	return v.visible && v.has_layout && !rect_empty(outer_clip(v))
}

@(private)
aspect_of :: proc(v: ^View, id: u32) -> f64 {
	v.meta_reads += 1
	meta, ok := pg.page_source_page_meta(v.source, id)
	if !ok {
		return FALLBACK_ASPECT
	}
	w, h := f64(meta.width), f64(meta.height)
	if pg.finite_f64(w) && pg.finite_f64(h) && w > 0 && h > 0 {
		a := w / h
		if pg.finite_f64(a) && a > 0 {
			return a
		}
	}
	return FALLBACK_ASPECT
}

@(private)
same_geometry :: proc(a, b: grid.Layout) -> bool {
	return a.doc == b.doc && a.viewport == b.viewport && a.metrics == b.metrics
}

// commit_layout recomputes the single canonical layout for the requested scroll. Everything
// fallible (layout, capacity) is checked before the previous state is replaced, so an error
// leaves the view as it was. The frame counter advances only when the geometry changed.
@(private)
commit_layout :: proc(v: ^View, scroll: f64) -> Error {
	if !v.has_pane || !(v.pane.width > 0) {
		if v.has_layout || len(v.cells) > 0 {
			if v.frame == max(u64) {
				return .Overflow
			}
			v.has_layout = false
			clear(&v.cells)
			v.span = {}
			v.has_hover = false
			v.frame += 1
		}
		_, _, _, ms, ok := geometry(v)
		if ok {
			v.max_scroll = ms
			v.scroll = min(max(scroll, 0), ms)
		}
		v.dirty = true
		return .None
	}
	m, d, height, ms, gok := geometry(v)
	if !gok {
		return .Geometry
	}
	_ = d
	s := scroll
	if !(s > 0) {
		s = 0
	}
	s = min(s, ms)
	next, lok := grid.layout(v.doc, grid.Viewport{v.pane.width, height, s}, v.card, GAP, v.frame)
	if !lok {
		return .Geometry
	}
	_ = m
	// Metadata is read only while the view can show it; hidden or fully clipped cells use the
	// fallback aspect and are refreshed once the view becomes visible and unclipped.
	defer_meta := !v.visible || rect_empty(outer_clip(v))
	if v.has_layout && same_geometry(v.layout, next) && !(v.meta_stale && !defer_meta) {
		v.scroll = s
		v.max_scroll = ms
		return .None
	}
	if v.frame == max(u64) {
		return .Overflow
	}
	next.frame = v.frame + 1
	span, sok := grid.visible_pages(next)
	if !sok {
		return .Geometry
	}
	n := int(u64(span.end) - u64(span.start))
	if n > v.limits.max_cells {
		return .Capacity
	}
	// Commit. Nothing below can fail.
	resize(&v.cells, n)
	for i in 0 ..< n {
		id := span.start + u32(i)
		aspect := FALLBACK_ASPECT if defer_meta else aspect_of(v, id)
		r, rok := grid.page_rect(next, id, aspect)
		v.cells[i] = Cell{page = id, aspect = aspect, rect = r, ok = rok}
	}
	v.meta_stale = defer_meta
	v.layout = next
	v.has_layout = true
	v.frame = next.frame
	v.span = span
	v.scroll = s
	v.max_scroll = ms
	v.has_hover = false
	v.dirty = true
	v.layouts += 1
	return .None
}

// ---------------------------------------------------------------------------
// Setters

set_viewport :: proc(h: Handle, pane: Bounds, target: rd.Frame_Params) -> (err: Error) {
	v := view_of(h)
	if v == nil {
		return .Stale
	}
	if !pg.finite_f64(pane.x) || !pg.finite_f64(pane.y) || !pg.finite_f64(pane.width) || !pg.finite_f64(pane.height) || pane.width < 0 || pane.height < 0 || !pg.finite_f64(pane.x + pane.width) || !pg.finite_f64(pane.y + pane.height) {
		return .Bad_Input
	}
	c := target.clip
	if !pg.finite_f64(target.logical.x) || !pg.finite_f64(target.logical.y) || !(target.logical.x > 0) || !(target.logical.y > 0) || target.pixels.x <= 0 || target.pixels.y <= 0 {
		return .Bad_Input
	}
	if !pg.finite_f64(c.x) || !pg.finite_f64(c.y) || !pg.finite_f64(c.width) || !pg.finite_f64(c.height) || c.width < 0 || c.height < 0 || !pg.finite_f64(c.x + c.width) || !pg.finite_f64(c.y + c.height) {
		return .Bad_Input
	}
	sx, sy := f64(target.pixels.x) / target.logical.x, f64(target.pixels.y) / target.logical.y
	fx, fy := f64(f32(sx)), f64(f32(sy))
	if !pg.finite_f64(sx) || !pg.finite_f64(sy) || !pg.finite_f64(fx) || !pg.finite_f64(fy) || !(fx > 0) || !(fy > 0) {
		return .Bad_Input
	}
	// A rejected call leaves the pending completion untouched.
	saved_completion := v.completion
	defer if err != .None {v.completion = saved_completion}
	begin(v)
	// An identical target does not change the hit transform or require repainting.
	// Still expire a borrowed completion above, as for every successful mutation.
	if v.has_pane && v.has_target && v.pane == pane && v.target == target && !v.meta_stale {
		return .None
	}
	op, ohp, ot, oht := v.pane, v.has_pane, v.target, v.has_target
	old_clip := outer_clip(v)
	old_frame := v.frame
	v.pane, v.has_pane, v.target, v.has_target = pane, true, target, true
	if old_frame == max(u64) && (outer_clip(v) != old_clip || op.x != pane.x || op.y != pane.y) {
		v.pane, v.has_pane, v.target, v.has_target = op, ohp, ot, oht
		return .Overflow
	}
	if lerr := commit_layout(v, v.scroll); lerr != .None {
		v.pane, v.has_pane, v.target, v.has_target = op, ohp, ot, oht
		return lerr
	}
	// The hit clip or origin may change even when the layout does not: retire Browse captures.
	if v.frame == old_frame && (outer_clip(v) != old_clip || op.x != pane.x || op.y != pane.y) {
		v.frame += 1
		if v.has_layout {
			v.layout.frame = v.frame // the retained layout must carry the advanced frame
		}
	}
	v.has_hover = false
	v.dirty = true
	// An empty clip cannot contribute thumbnail demand. Withdraw immediately,
	// rather than retaining the old window until the next paint.
	if rect_empty(outer_clip(v)) {
		_ = publish(v, nil)
	}
	return .None
}

set_card_size :: proc(h: Handle, logical: f64) -> (err: Error) {
	v := view_of(h)
	if v == nil {
		return .Stale
	}
	if !pg.finite_f64(logical) {
		return .Bad_Input
	}
	saved_completion := v.completion
	defer if err != .None {v.completion = saved_completion}
	begin(v)
	old := v.card
	v.card = min(max(logical, grid.MIN_CARD), grid.MAX_CARD)
	if lerr := commit_layout(v, v.scroll); lerr != .None {
		v.card = old
		return lerr
	}
	return .None
}

set_range :: proc(h: Handle, pages: grid.Page_Range) -> (err: Error) {
	v := view_of(h)
	if v == nil {
		return .Stale
	}
	saved_completion := v.completion
	defer if err != .None {v.completion = saved_completion}
	begin(v)
	old_doc, old_req, old_focus, old_has := v.doc, v.requested, v.focus, v.has_focus
	v.requested = pages
	v.doc = grid.document(v.generation, v.count, pages)
	if f, ok := grid.clamp_focus(v.doc, v.focus if v.has_focus else v.doc.pages.start); ok {
		v.focus, v.has_focus = f, true
	} else {
		v.has_focus = false
	}
	if lerr := commit_layout(v, v.scroll); lerr != .None {
		v.doc, v.requested, v.focus, v.has_focus = old_doc, old_req, old_focus, old_has
		return lerr
	}
	// Even an equal document disarms a capture.
	grid.set_document(&v.gesture, v.doc)
	v.dirty = true
	if v.doc.pages.start == v.doc.pages.end {
		_ = publish(v, nil)
	}
	return .None
}

set_mode :: proc(h: Handle, mode: grid.Mode) -> Error {
	v := view_of(h)
	if v == nil {
		return .Stale
	}
	if mode != .Browse && mode != .Select {
		return .Bad_Input
	}
	saved_completion := v.completion
	begin(v)
	if out := grid.set_mode(&v.gesture, mode); out.kind == .Invalid {
		v.completion = saved_completion
		return .Bad_Input
	}
	v.mode = mode
	v.dirty = true
	return .None
}

// Hiding cancels the gesture and hover and withdraws the cache demand. Showing only marks the
// view dirty: demand is published by the next prepare.
set_visible :: proc(h: Handle, visible: bool) -> Error {
	v := view_of(h)
	if v == nil {
		return .Stale
	}
	if visible && v.meta_stale && !v.visible {
		// Deferred metadata is read before any state changes, so a failure leaves the view
		// exactly as it was.
		saved := v.completion
		v.visible = true
		if err := commit_layout(v, v.scroll); err != .None {
			v.visible = false
			v.completion = saved
			return err
		}
	}
	begin(v)
	v.visible = visible
	// A consumer disabled by a failed protection stays disabled: its unprotected demand must not
	// rejoin the cache union until publish re-establishes protection and re-enables it.
	// consumer_off survives hide and show: the core may still hold unprotected demand for this
	// consumer, and only a successful non-empty publish re-enables it.
	if !v.consumer_off {
		pc.cache_set_visible(v.cache, v.consumer, visible)
	}
	v.dirty = true
	if !visible {
		grid.on_escape(&v.gesture)
		v.has_hover = false
		v.mailbox.waiting_for_readers = false
		// The cache retains its own copy. Hide removes public demand immediately
		// without issuing a request that could dispatch work for another view.
		if len(v.demand) > 0 {
			v.consumer_off = true
			clear(&v.demand)
		}
	}
	return .None
}

// Deep copy, validate and order by (page, original ordinal). Records outside the range stay
// for a later range. Nothing changes on error.
set_highlights :: proc(h: Handle, hs: []pg.Page_Highlight) -> Error {
	v := view_of(h)
	if v == nil {
		return .Stale
	}
	if len(hs) > v.limits.max_highlights {
		return .Capacity
	}
	total := 0
	for hl in hs {
		if !rd.color_valid(hl.rgba) {
			return .Bad_Input
		}
		// Check before addition: the configured limit may itself be max(int).
		if len(hl.rects) > v.limits.max_rects - total {
			return .Capacity
		}
		total += len(hl.rects)
	}
	fresh: []pg.Page_Highlight
	if len(hs) > 0 {
		buf, aerr := make([]pg.Page_Highlight, len(hs), v.allocator)
		if aerr != .None {
			return .Allocation
		}
		for hl, i in hs {
			buf[i] = hl
			buf[i].rects = nil
			if len(hl.rects) > 0 {
				rects, rerr := make([]pg.Norm_Rect, len(hl.rects), v.allocator)
				if rerr != .None {
					for done in buf[:i] {
						delete(done.rects, v.allocator)
					}
					delete(buf, v.allocator)
					return .Allocation
				}
				copy(rects, hl.rects)
				buf[i].rects = rects
			}
		}
		// Stable insertion sort by page: equal pages keep their original ordinal.
		for i in 1 ..< len(buf) {
			x := buf[i]
			j := i
			for j > 0 && buf[j - 1].page > x.page {
				buf[j] = buf[j - 1]
				j -= 1
			}
			buf[j] = x
		}
		fresh = buf
	}
	begin(v) // every fallible step is behind us
	free_highlights(v)
	v.highlights = fresh
	v.rect_total = total
	v.dirty = true
	return .None
}

// ---------------------------------------------------------------------------
// Observation

snapshot :: proc(h: Handle) -> (s: State, err: Error) {
	v := view_of(h)
	if v == nil {
		return {}, .Stale
	}
	s = State {
		generation    = v.generation,
		source_id     = v.source_id,
		doc           = v.doc,
		mode          = v.mode,
		visible       = v.visible,
		has_layout    = v.has_layout,
		frame         = v.frame,
		pane          = v.pane,
		scroll        = v.scroll,
		max_scroll    = v.max_scroll,
		focus         = v.focus,
		has_focus     = v.has_focus,
		hover         = v.hover,
		has_hover     = v.has_hover,
		dirty         = v.dirty || v.mailbox.dirty,
		notifications = v.mailbox.notifications,
		span          = v.span,
		cells         = v.cells[:],
		wanted        = v.demand[:] if !v.consumer_off else nil,
		token         = v.token,
		effective_clip = outer_clip(v),
		live_frames  = len(v.frames),
		meta_reads    = v.meta_reads,
		layouts       = v.layouts,
		prepares      = v.prepares,
	}
	if gs, ok := grid.gesture_state(&v.gesture); ok && gs.active {
		s.capture = Capture_Id{owner = v.owner, generation = v.generation, serial = gs.capture.serial}
		s.samples = gs.points
	}
	return s, .None
}

// Returns and clears the previous dirty bit (own changes and registry notifications).
take_dirty :: proc(h: Handle) -> (dirty: bool, err: Error) {
	v := view_of(h)
	if v == nil {
		return false, .Stale
	}
	// This is a mutating entry even when the dirty bit is already clear.
	// Expire the borrowed lasso completion before returning to the caller.
	begin(v)
	dirty = v.dirty || v.mailbox.dirty
	v.dirty = false
	v.mailbox.dirty = false
	return dirty, .None
}

// ---------------------------------------------------------------------------
// Scrolling

can_scroll :: proc(h: Handle, dir: rd.Scroll_Dir) -> (can: bool, err: Error) {
	v := view_of(h)
	if v == nil {
		return false, .Stale
	}
	if dir != .Up && dir != .Down {
		return false, .Bad_Input
	}
	if !input_live(v) {
		return false, .None
	}
	sign := f64(1) if dir == .Up else f64(-1)
	return grid.wheel_consumes(-v.scroll, v.max_scroll, sign), .None
}

// Wheel bubbling follows Rust: consume only when the clamp can move, decided before applying.
wheel :: proc(h: Handle, pos: grid.Point, dy: f64, unit: rd.Scroll_Unit, hovered: bool) -> (res: Result) {
	v := view_of(h)
	if v == nil {
		res.err = .Stale
		return
	}
	if !input_live(v) || !hovered {
		return
	}
	if _, in_clip := local_point(v, pos); !in_clip {
		return
	}
	if unit != .Pixels && unit != .Lines {
		res.err = .Bad_Input
		return
	}
	delta := dy * LINE_POINTS if unit == .Lines else dy
	if !pg.finite_f64(dy) || !pg.finite_f64(delta) {
		return
	}
	if !grid.wheel_consumes(-v.scroll, v.max_scroll, delta) {
		return
	}
	saved_completion := v.completion
	target := min(max(v.scroll - delta, 0), v.max_scroll)
	if err := commit_layout(v, target); err != .None {
		v.completion = saved_completion
		res.err = err
		return
	}
	begin(v)
	res.consumed = true
	res.invalidate = true
	return
}

// ---------------------------------------------------------------------------
// Keyboard

@(private)
apply_outcome :: proc(v: ^View, out: grid.Outcome, res: ^Result) {
	res.reason = out.reason
	switch out.kind {
	case .None:
	case .Activate:
		res.event = Event {
			owner      = v.owner,
			kind       = .Page_Activated,
			generation = v.generation,
			source_id  = v.source_id,
			page       = out.page,
			serial     = out.serial,
		}
		res.consumed = true
		res.invalidate = true
	case .Lasso_Done:
		v.completion = Completion {
			valid      = true,
			owner      = v.owner,
			notes      = v.mailbox.notifications,
			generation = v.generation,
			source_id  = v.source_id,
			serial     = out.serial,
			page       = out.page,
			count      = len(out.points),
		}
		res.event = Event {
			owner      = v.owner,
			kind       = .Lasso_Done,
			generation = v.generation,
			source_id  = v.source_id,
			page       = out.page,
			serial     = out.serial,
			points     = out.points,
		}
		res.consumed = true
		res.invalidate = true
	case .Cancelled, .Overflow, .Invalid:
		res.consumed = true
		res.invalidate = true
	}
	// A retired capture removes its overlay (lasso stroke, press highlight): repaint.
	if out.kind != .None {
		v.dirty = true
	}
}

key :: proc(h: Handle, k: Key, focused: bool) -> (res: Result) {
	v := view_of(h)
	if v == nil {
		res.err = .Stale
		return
	}
	// Unfocused or hidden input bubbles before argument checks.
	if !focused || !v.visible || k == .Other {
		return
	}
	if k > .Other {
		res.err = .Bad_Input
		return
	}
	switch k {
	case .Escape:
		begin(v)
		out := grid.on_escape(&v.gesture)
		if out.kind == .Cancelled {
			res.release_capture = true
		}
		apply_outcome(v, out, &res)
		return
	case .Enter:
		if !v.has_focus {
			return
		}
		if v.mode != .Browse {
			return // Select Enter is inert: it never retires the capture or a completion
		}
		begin(v)
		had, _ := grid.gesture_state(&v.gesture)
		out := grid.on_key_enter(&v.gesture, v.doc, v.focus)
		now, _ := grid.gesture_state(&v.gesture)
		if had.active && !now.active {
			res.release_capture = true
		}
		apply_outcome(v, out, &res)
		return
	case .Left, .Right, .Up, .Down:
		if !v.has_focus {
			return
		}
		m, d, height, ms, ok := geometry(v)
		if !ok {
			res.err = .Geometry
			return
		}
		next, sok := focus_step(v.doc, m.cols, v.focus, Dir(k))
		if !sok {
			res.err = .Bad_Input
			return
		}
		scroll := v.scroll
		if v.has_layout && height > 0 {
			row, rok := row_of(v.doc, m.cols, next)
			if rok {
				scroll = nearest_offset(v.scroll, row, d, height, ms)
			}
		}
		if scroll != v.scroll {
			if err := commit_layout(v, scroll); err != .None {
				res.err = err
				return
			}
		}
		begin(v)
		v.focus = next
		v.dirty = true
		res.consumed = true
		res.invalidate = true
		return
	case .Other:
	}
	return
}

// ---------------------------------------------------------------------------
// Pointer

@(private)
hit_at :: proc(v: ^View, p: grid.Point) -> (found: grid.Hit, ok: bool) {
	if !v.has_layout {
		return {}, false
	}
	cand, cok := grid.hit_candidate(v.layout, p)
	if !cok {
		return {}, false
	}
	slot, sok := window_slot(v.span, cand, len(v.cells))
	if !sok || !v.cells[slot].ok {
		return {}, false
	}
	return grid.page_hit(v.layout, cand, v.cells[slot].aspect, p)
}

// hit returns the page hit at a target space position, honoring the outer clip.
hit :: proc(h: Handle, pos: grid.Point) -> (hit_: grid.Hit, ok: bool, err: Error) {
	v := view_of(h)
	if v == nil {
		return {}, false, .Stale
	}
	if !input_live(v) {
		return {}, false, .None
	}
	p, pok := local_point(v, pos)
	if !pok {
		return {}, false, .None
	}
	hi, hok := hit_at(v, p)
	return hi, hok, .None
}

@(private)
set_hover :: proc(v: ^View, p: grid.Point, in_clip: bool, res: ^Result) {
	old, old_has := v.hover, v.has_hover
	v.has_hover = false
	if in_clip {
		if hi, ok := hit_at(v, p); ok {
			v.hover, v.has_hover = hi.page, true
		}
	}
	if v.has_hover != old_has || (v.has_hover && v.hover != old) {
		res.invalidate = true
		v.dirty = true
	}
}

pointer_down :: proc(h: Handle, pos: grid.Point) -> (res: Result) {
	v := view_of(h)
	if v == nil {
		res.err = .Stale
		return
	}
	if !input_live(v) {
		return
	}
	begin(v)
	had, _ := grid.gesture_state(&v.gesture)
	p, in_clip := local_point(v, pos)
	if !in_clip {
		// A new press retires the previous one even on a miss.
		grid.on_down_aspect(&v.gesture, v.layout, grid.Point{-1, -1}, 0)
		if had.active {
			res.release_capture = true
			res.invalidate = true
			v.dirty = true
		}
		set_hover(v, p, false, &res)
		return
	}
	// Row focus includes blank space after the last card within the content strides.
	_, d, _, _, gok := geometry(v)
	if gok && p.y >= 0 && p.y + v.scroll < f64(rows_total(v)) * d {
		res.request_focus = true
	}
	aspect := f64(0)
	if cand, cok := grid.hit_candidate(v.layout, p); cok {
		if slot, sok := window_slot(v.span, cand, len(v.cells)); sok && v.cells[slot].ok {
			aspect = v.cells[slot].aspect
		}
	}
	out := grid.on_down_aspect(&v.gesture, v.layout, p, aspect)
	if had.active {
		res.release_capture = true
		res.invalidate = true // the retired stroke must be cleared even on a gutter miss
		v.dirty = true
	}
	res.reason = out.reason
	if out.kind == .Invalid || out.kind == .Overflow {
		res.consumed = true
		res.invalidate = true
		set_hover(v, p, true, &res)
		return
	}
	if gs, ok := grid.gesture_state(&v.gesture); ok && gs.active {
		v.focus, v.has_focus = gs.capture.page, true
		v.cap_origin = grid.Point{v.pane.x, v.pane.y}
		res.capture = Capture_Id{owner = v.owner, generation = v.generation, serial = gs.capture.serial}
		res.consumed = true
		res.invalidate = true
		res.release_capture = false
		v.dirty = true
	}
	set_hover(v, p, true, &res)
	return
}

@(private)
rows_total :: proc(v: ^View) -> u32 {
	m, _, _, _, ok := geometry(v)
	if !ok {
		return 0
	}
	rows, _ := grid.row_count(v.doc, m.cols)
	return rows
}

// A zero capture id is plain hover. A matching id appends a clamped sample. A stale id is
// inert, even for NaN.
pointer_move :: proc(h: Handle, c: Capture_Id, pos: grid.Point) -> (res: Result) {
	v := view_of(h)
	if v == nil {
		res.err = .Stale
		return
	}
	if c.serial == 0 {
		if !input_live(v) {
			return
		}
		if gs, ok := grid.gesture_state(&v.gesture); ok && gs.active {
			return // zero-ID motion during a capture is inert
		}
		begin(v)
		p, in_clip := local_point(v, pos)
		set_hover(v, p, in_clip, &res)
		return
	}
	if !capture_live(v, c) {
		return
	}
	begin(v)
	if !v.has_pane {
		return
	}
	p := grid.Point{pos.x - v.cap_origin.x, pos.y - v.cap_origin.y}
	out := grid.on_move(&v.gesture, c.serial, p)
	if out.kind == .Invalid || out.kind == .Overflow {
		res.release_capture = true
		apply_outcome(v, out, &res)
		return
	}
	if v.mode == .Select {
		res.invalidate = true
		v.dirty = true
	}
	return
}

pointer_up :: proc(h: Handle, c: Capture_Id, pos: grid.Point) -> (res: Result) {
	v := view_of(h)
	if v == nil {
		res.err = .Stale
		return
	}
	if !capture_live(v, c) {
		return
	}
	begin(v)
	if !v.has_pane {
		return
	}
	p := grid.Point{pos.x - v.cap_origin.x, pos.y - v.cap_origin.y}
	out := grid.on_up(&v.gesture, c.serial, p, v.frame)
	res.release_capture = true
	apply_outcome(v, out, &res)
	if out.kind == .Activate && v.mode == .Browse {
		// A finite release outside the outer clip never activates.
		if _, in_clip := local_point(v, pos); !in_clip && pg.finite_f64(pos.x) && pg.finite_f64(pos.y) {
			res.event = {}
			res.consumed = true
		}
	}
	lp, in_clip := local_point(v, pos)
	set_hover(v, lp, in_clip, &res)
	res.invalidate = true
	v.dirty = true
	return
}

pointer_leave :: proc(h: Handle) -> (res: Result) {
	v := view_of(h)
	if v == nil {
		res.err = .Stale
		return
	}
	begin(v)
	if v.has_hover {
		v.has_hover = false
		v.dirty = true
		res.invalidate = true
	}
	return
}

cancel :: proc(h: Handle) -> (res: Result) {
	v := view_of(h)
	if v == nil {
		res.err = .Stale
		return
	}
	begin(v)
	out := grid.on_escape(&v.gesture)
	if out.kind == .Cancelled {
		res.release_capture = true
	}
	apply_outcome(v, out, &res)
	return
}

// ---------------------------------------------------------------------------
// Extraction

// extract completes a LassoDone: it checks the live identity and the stored completion record
// before touching points or calling a provider, consumes the record once and uses the view's
// own saved prefix, never caller supplied slice contents. The result is owned by the
// allocator (page.selection_destroy). An absent selection is (zero, false, None).
extract :: proc(h: Handle, event: Event, allocator := context.allocator) -> (sel: pg.Selection_Extracted, ok: bool, err: Error) {
	v := view_of(h)
	if v == nil {
		return {}, false, .Stale
	}
	c := v.completion
	if event.kind != .Lasso_Done || event.owner != v.owner || c.owner != v.owner || !completion_fresh(v) || c.generation != event.generation || c.source_id != event.source_id || c.serial != event.serial || c.page != event.page || c.generation != v.generation || c.count < 0 || c.count > len(v.storage) {
		return {}, false, .Stale
	}
	v.completion = {}
	poly := v.storage[:c.count]
	layer_lease, has, lres := pg.page_source_text_layer(v.source, c.page, allocator)
	defer pg.text_layer_lease_release(&layer_lease)
	if lres != .None {
		return {}, false, map_res(lres)
	}
	region_lease, rres := pg.page_source_image_regions(v.source, c.page, allocator)
	defer pg.image_region_lease_release(&region_lease)
	if rres != .None {
		return {}, false, map_res(rres)
	}
	layer: Maybe(pg.Text_Layer)
	if has {
		layer = layer_lease.layer
	}
	s, sok, sres := pg.select_lasso(layer, region_lease.regions, poly, pg.Lasso_Ctx{source_rev = v.source_id, abs_page = c.page, embed_id = nil}, allocator)
	if sres != .None {
		return {}, false, map_res(sres)
	}
	return s, sok, .None
}

// ---------------------------------------------------------------------------
// Preparation

// thumb_width is floor(max(1, min(ceil(w*scale), 720*w/max(w,h)))). Nonfinite intermediates
// reject the key.
@(private)
thumb_width :: proc(w, h, scale: f64) -> (px: u32, ok: bool) {
	a := math.ceil(w * scale)
	b := THUMB_MAX_EDGE * w / max(w, h)
	if !pg.finite_f64(a) || !pg.finite_f64(b) {
		return 0, false
	}
	x := max(min(a, b), 1)
	if !(x < 4294967296) {
		return 0, false
	}
	return u32(x), true
}

@(private)
publish :: proc(v: ^View, keys: []pc.Cache_Key) -> Error {
	if len(keys) > 0 && !rd.registry_owns_consumers(v.registry) {
		return .Cache
	}
	// Do not let even an empty request dispatch work on an unknown demand.
	// Render resident images now and retry only when the registry wakes us.
	if !rd.registry_demands_known(v.registry) {
		pc.cache_set_visible(v.cache, v.consumer, false)
		v.consumer_off = true
		clear(&v.demand)
		v.mailbox.waiting_for_readers = v.visible && len(keys) > 0
		return .None
	}
	v.mailbox.waiting_for_readers = false
	if len(keys) == 0 {
		// Withdraw without dispatching jobs on behalf of another consumer.
		if len(v.demand) > 0 && !v.consumer_off {
			pc.cache_set_visible(v.cache, v.consumer, false)
			v.consumer_off = true
		}
		clear(&v.demand)
		return .None
	}
	if v.consumer_off {
		// Visibility only changes union membership. Dispatch requires cache_request
		// with an enabled consumer. Clear dormant keys first so none can rejoin.
		if res := pc.cache_request(v.cache, v.consumer, nil); res != .None {
			return map_res(res)
		}
		clear(&v.demand)
		pc.cache_set_visible(v.cache, v.consumer, true)
		v.consumer_off = false
	}
	if res := pc.cache_request(v.cache, v.consumer, keys); res != .None {
		// cache_request installs the demand before it can fail, so the core may now hold
		// unprotected demand. Keep this consumer out of the union (infallible, no dispatch).
		pc.cache_set_visible(v.cache, v.consumer, false)
		v.consumer_off = true
		return map_res(res)
	}
	clear(&v.demand)
	append(&v.demand, ..keys) // capacity max_cells reserved at init, keys never exceed it
	// Protect live readers' resident pages from the jobs just started: refresh their recency
	// so every in-flight generation is older (rd.registry_protect_readers). A lookup failure
	// disables this view's contribution without dispatching anything.
	if len(keys) > 0 {
		if _, pres := rd.registry_protect_readers(v.registry); pres != .None {
			// Protection could not be established, so this view must not keep competing for
			// the cache. Disable the consumer infallibly instead of issuing cache_request(nil):
			// a withdrawal would clear shared deferrals and dispatch unrelated peers' jobs.
			// v.demand keeps mirroring the demand held in the core, and the next publish on a
			// visible view re-enables the consumer and replaces that demand.
			pc.cache_set_visible(v.cache, v.consumer, false)
			v.consumer_off = true
			return map_res(pres)
		}
	}
	return .None
}

// prune_frames drops frame ids the registry no longer holds live.
@(private)
prune_frames :: proc(v: ^View) {
	i := 0
	for i < len(v.frames) {
		if _, live := rd.frame_status(v.frames[i]); live {
			i += 1
		} else {
			ordered_remove(&v.frames, i)
		}
	}
}

// prepare builds one frame from the cells of the current layout, then publishes (or
// withdraws) the wanted window; a rejected build leaves demand untouched and a failed
// publish aborts the frame. Missing thumbnails paint paper with the page number, Ready ones the image; nothing
// is rasterized here. Visible keys are requested before overscan. A hidden, empty or clipped
// view prepares an empty frame and requests nothing. The returned id belongs to the host.
prepare :: proc(h: Handle, gpu: ^rd.Gpu) -> (id: rd.Frame_Id, err: Error) {
	v := view_of(h)
	if v == nil {
		return {}, .Stale
	}
	// A rejected prepare leaves a pending completion valid.
	saved_completion := v.completion
	defer if err != .None {v.completion = saved_completion}
	begin(v)
	if !v.has_target {
		v.dirty = true
		return {}, .Bad_Input
	}
	// Validate the device before any cache demand is published.
	if gpu != nil {
		if !gpu.ready {
			return {}, .Bad_Input
		}
		if v.cache.device != gfx.borrow_device(gpu.renderer) {
			return {}, .Device
		}
	}
	prune_frames(v)
	if len(v.frames) >= v.limits.max_live_frames {
		return {}, .Capacity
	}
	if !rd.registry_frame_room(v.registry) {
		if rd.registry_frame_ids_exhausted(v.registry) {
			return {}, .Overflow
		}
		return {}, .Capacity
	}
	clear(&v.descs)
	outer := outer_clip(v)
	active := input_live(v)
	if active {
		scale := f64(v.target.pixels.x) / v.target.logical.x
		// One key per cell, computed once (capacity max_cells reserved at init).
		clear(&v.ckeys)
		for cell in v.cells {
			ck: Cell_Key
			if cell.ok {
				px, kok := thumb_width(cell.rect.right - cell.rect.left, cell.rect.bottom - cell.rect.top, scale)
				if kok {
					ck = Cell_Key{key = pc.Cache_Key{source_id = v.source_id, page = cell.page, lod = .Thumbnail, width_px = px}, ok = true}
				}
			}
			append(&v.ckeys, ck)
		}
		// Visible rows first, then overscan.
		clear(&v.staged)
		for pass in 0 ..< 2 {
			for cell, i in v.cells {
				if !v.ckeys[i].ok {
					continue
				}
				on_screen := cell.rect.top < v.layout.viewport.height && cell.rect.bottom > 0
				if (pass == 0) == on_screen {
					append(&v.staged, v.ckeys[i].key)
				}
			}
		}
		gs, gok := grid.gesture_state(&v.gesture)
		cursor := 0
		for cell, ci in v.cells {
			if !cell.ok {
				continue
			}
			ax0, ax1 := v.pane.x + cell.rect.left, v.pane.x + cell.rect.right
			ay0, ay1 := v.pane.y + cell.rect.top, v.pane.y + cell.rect.bottom
			if !pg.finite_f64(ax0) || !pg.finite_f64(ax1) || !pg.finite_f64(ay0) || !pg.finite_f64(ay1) || !(ax0 < ax1) || !(ay0 < ay1) {
				continue // translation collapse
			}
			abs := gfx.Rect{ax0, ay0, ax1 - ax0, ay1 - ay0}
			eff := rect_intersect(abs, outer)
			if rect_empty(eff) || rect_empty(abs) {
				continue
			}
			d := rd.Page_Desc {
				page   = cell.page,
				bounds = abs,
				clip   = eff,
				hover  = v.has_hover && v.hover == cell.page,
				focus  = v.has_focus && v.focus == cell.page,
			}
			d.key, d.has_key = v.ckeys[ci].key, v.ckeys[ci].ok
			// Forward cursor over the sorted highlights: no scan of the whole list per page.
			for cursor < len(v.highlights) && v.highlights[cursor].page < cell.page {
				cursor += 1
			}
			end := cursor
			for end < len(v.highlights) && v.highlights[end].page == cell.page {
				end += 1
			}
			d.highlights = v.highlights[cursor:end]
			if gok && gs.active && v.mode == .Select && gs.capture.page == cell.page && len(gs.points) > 0 {
				d.stroke = gs.points
			}
			append(&v.descs, d)
		}
	}
	// Build the frame first: a rejected build leaves demand and worker jobs untouched. Demand
	// is published once the frame exists, and a failed publish aborts that frame.
	fid, perr := rd.prepare_pages(v.registry, gpu, v.target, v.descs[:], v.registry.allocator)
	if perr != .None {
		return {}, map_rd(perr)
	}
	// An inactive view withdraws retained demand only after the frame exists.
	if active || len(v.demand) > 0 {
		wanted: []pc.Cache_Key = nil
		if active {
			wanted = v.staged[:]
		}
		if perr2 := publish(v, wanted); perr2 != .None {
			rd.frame_abort(fid)
			return {}, perr2
		}
	}
	// Capacity of frames is max_live_frames and was checked above.
	append(&v.frames, fid)
	v.dirty = false
	v.mailbox.dirty = false
	v.prepares += 1
	return fid, .None
}
