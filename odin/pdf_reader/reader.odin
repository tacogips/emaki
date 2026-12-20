#+build darwin
// reader.odin: state, input transitions and lifecycle of the embeddable PDF reader.
//
// Port of the state machine of crates/emaki-pdf-gpui/src/reader_view.rs at emaki 6937479.
// The host routes input and owns the window, the focus, the redraw scheduling and the Metal
// pass; the reader owns its heightmap, drag storage, a deep copy of the highlights, one cache
// consumer and one subscription. See design.md for every invariant referenced below.
//
// Ownership and allocation:
//   * A Reader has a stable address (it is registered in the Registry) and is noncopyable;
//     every procedure traps on a copy or an uninitialized value.
//   * Reader-owned fallible changes stage a replacement, free partial results on error and
//     keep the previous value. The heightmap is built with hm.try_init_heights, so a failed
//     height, sparse-entry or prefix allocation is reported as Allocation and the previous map
//     stays live; so is the staging array in front of it.
//   * Setters never emit PageChanged. Only wheel and keyboard navigation return events.
//   * An owned Event must be destroyed with `event_destroy`.
package pdf_reader

import "base:runtime"
import hm "../heightmap"
import page "../page"
import pc "../pdf_cache"
import vp "../pdf_viewport"

Event_Kind :: enum u8 {
	None,
	Selection_Extracted,
	Page_Changed,
}

// An owned event. `selection` is valid only for Selection_Extracted and is moved out of the
// reader; `pageno` is the new page for Page_Changed and the anchor page for a selection.
Event :: struct {
	// Normalized drag bounds survive even when the hit list includes an
	// image, whose own extent may be much larger than the selected area.
	region: page.Norm_Rect,
	kind:      Event_Kind,
	pageno:    u32,
	selection: page.Selection_Extracted,
}

event_destroy :: proc(e: ^Event) {
	if e.kind == .Selection_Extracted {
		page.selection_destroy(&e.selection)
	}
	e^ = {}
}

// Result of one input transition.
//   consumed:   the reader consumed the input (the host stops propagation)
//   propagate:  keys only: the key keeps propagating regardless of navigation
//   focus:      the host should focus the reader
//   invalidate: the host should redraw
//   navigated:  keys only: a page navigation happened
Input_Result :: struct {
	consumed:   bool,
	propagate:  bool,
	focus:      bool,
	invalidate: bool,
	navigated:  bool,
	event:      Event,
	err:        Error,
}

@(private)
Drag :: struct {
	active: bool,
	pageno: u32,
	points: [dynamic]page.Norm_Pt, // anchor page, normalized
}

Reader :: struct {
	demand_uncertain: bool, // last request may have changed the cache before failing
	live_prev, live_next: ^Reader, // linked only after successful initialization
	self:          ^Reader, // identity: detects copies and uninitialized values
	allocator:     runtime.Allocator,
	source:        page.Page_Source,
	source_id:     u64,
	cache:         ^pc.Page_Bitmap_Cache,
	registry:      ^Registry,
	consumer:      pc.Consumer_Id,
	has_consumer:  bool,
	token:         Token,
	subscribed:    bool,
	released:      bool,
	layout:        Layout,
	tool:          Tool,
	zoom:          u32,
	count:         u32, // page count snapshot, immutable
	lo, hi:        u32, // active range [lo, hi); empty ranges keep lo as a sentinel
	cur:           u32, // current page (valid only inside the range)
	hmap:          hm.Heightmap,
	scroll_y:      f32,
	has_bounds:    bool,
	bounds:        Rect,
	visible:       bool,
	prefetch:      bool,
	highlights:    []page.Page_Highlight, // deep copy, owned
	drag:          Drag,
	dirty:         bool,
	demand:        [dynamic]pc.Cache_Key, // last published demand
	notifications: int,
}

// Read-only view for hosts and the replay. Slices borrow reader storage until the next
// transition.
Snapshot :: struct {
	layout:          Layout,
	tool:            Tool,
	zoom:            u32,
	count:           u32,
	lo, hi, cur:     u32,
	scroll_y:        f32,
	has_bounds:      bool,
	bounds:          Rect,
	visible:         bool,
	prefetch:        bool,
	highlights:      int,
	drag_active:     bool,
	drag_page:       u32,
	drag_points:     []page.Norm_Pt,
	dirty:           bool,
	demand:          []pc.Cache_Key,
	subscribed:      bool,
	has_consumer:    bool,
	released:        bool,
	notifications:   int,
	total_height:    f32,
}

reader_snapshot :: proc(r: ^Reader) -> Snapshot {
	ensure(r.self == r, "reader is not initialized or was copied")
	s := Snapshot {
		layout        = r.layout,
		tool          = r.tool,
		zoom          = r.zoom,
		count         = r.count,
		lo            = r.lo,
		hi            = r.hi,
		cur           = r.cur,
		scroll_y      = r.scroll_y,
		has_bounds    = r.has_bounds,
		bounds        = r.bounds,
		visible       = r.visible,
		prefetch      = r.prefetch,
		highlights    = len(r.highlights),
		drag_active   = r.drag.active,
		drag_page     = r.drag.pageno,
		drag_points   = r.drag.points[:],
		dirty         = r.dirty,
		demand        = r.demand[:],
		subscribed    = r.subscribed,
		has_consumer  = r.has_consumer,
		released      = r.released,
		notifications = r.notifications,
	}
	if !r.released {
		s.total_height = hm.total_height(&r.hmap)
	}
	return s
}

@(private)
check_live :: proc(r: ^Reader) -> Error {
	ensure(r.self == r, "reader is not initialized or was copied")
	if r.released {
		return .Released
	}
	return .None
}

// ---------------------------------------------------------------------------
// Lifecycle

// Register one consumer and one subscription. Initial state: Continuous, Browse, visible,
// zoom 100, page and scroll zero, no bounds, no drag, no highlights, range [0, N). Nothing
// is published on failure: every staged allocation and the consumer are unwound.
reader_init :: proc(r: ^Reader, cache: ^pc.Page_Bitmap_Cache, reg: ^Registry, source: page.Page_Source, allocator := context.allocator) -> Error {
	if r == nil || cache == nil || reg == nil || reg.self != reg || reg.cache != cache || source.table == nil {
		return .Bad_Input
	}
	// Re-initializing a live reader would leak its resources and leave a dangling pointer in
	// the registry. A zeroed or released reader may be initialized again.
	ensure(!(r.self == r && !r.released), "reader_init on a live reader")
	r^ = {}
	count := page.page_source_page_count(source)
	sid := page.page_source_id(source)
	m, merr := build_map(source, count, DEFAULT_ZOOM, allocator)
	if merr != .None {
		return merr
	}
	// Non-allocating conflict check first (cache_register traps on a conflicting binding);
	// the allocating bind happens after the consumer exists so a bind failure unwinds like a
	// subscription failure.
	if !registry_source_compatible(reg, source) {
		hm.destroy(&m)
		return .Bad_Input
	}
	consumer, cres := pc.cache_register(cache, source)
	if cres != .None {
		hm.destroy(&m)
		return error_from_resource(cres)
	}
	if berr := registry_bind(reg, source); berr != .None {
		pc.cache_release_consumer(cache, consumer)
		reg.consumer_releases += 1
		registry_flush(reg)
		hm.destroy(&m)
		return berr
	}
	r.self = r
	r.allocator = allocator
	r.source = source
	r.source_id = sid
	r.cache = cache
	r.registry = reg
	r.consumer = consumer
	r.has_consumer = true
	r.layout = .Continuous
	r.tool = .Browse
	r.zoom = DEFAULT_ZOOM
	r.count = count
	r.lo = 0
	r.hi = count
	r.cur = 0
	r.hmap = m
	r.visible = true
	r.prefetch = true
	r.dirty = true
	tok, serr := registry_subscribe(reg, r)
	if serr != .None {
		pc.cache_release_consumer(cache, consumer)
		registry_unbind(reg, sid, true)
		reg.consumer_releases += 1
		registry_flush(reg)
		hm.destroy(&r.hmap)
		r^ = {}
		return serr
	}
	r.live_next = reg.readers
	if reg.readers != nil {
		reg.readers.live_prev = r
	}
	reg.readers = r
	r.token = tok
	r.subscribed = true
	return .None
}

// Invalidate the subscription first, stop input, release the consumer exactly once, free the
// local storage and leave an inert handle. Idempotent. Submitted tickets stay valid: they
// hold their own image leases. Queued drops are flushed through the host's shared sink.
reader_release :: proc(r: ^Reader) -> bool {
	ensure(r.self == r, "reader is not initialized or was copied")
	if r.released {
		return false
	}
	if r.subscribed {
		registry_unsubscribe(r.registry, r.token)
	}
	r.subscribed = false
	r.token = {}
	r.released = true
	reader_cancel_drag(r)
	reg := r.registry
	if r.live_prev != nil {
		r.live_prev.live_next = r.live_next
	} else {
		reg.readers = r.live_next
	}
	if r.live_next != nil {
		r.live_next.live_prev = r.live_prev
	}
	r.live_prev, r.live_next = nil, nil
	if r.has_consumer {
		r.has_consumer = false
		pc.cache_release_consumer(r.cache, r.consumer)
		registry_unbind(reg, r.source_id, true)
		reg.consumer_releases += 1
	}
	if len(r.demand) > 0 {registry_pressure_reduced(reg)}
	if r.demand_uncertain { wake_reconciled(reg) }
	registry_flush(reg)
	hm.destroy(&r.hmap)
	free_highlights(r.highlights, r.allocator)
	delete(r.drag.points)
	delete(r.demand)
	keep_self := r.self
	keep_reg := r.registry
	r^ = {}
	r.self = keep_self
	r.registry = keep_reg
	r.released = true
	return true
}

// Remove the reader from fan-out without touching the consumer. Idempotent.
reader_unsubscribe :: proc(r: ^Reader) -> bool {
	if check_live(r) != .None || !r.subscribed {
		return false
	}
	r.subscribed = false
	registry_unsubscribe(r.registry, r.token)
	r.token = {}
	return true
}

// Called by the registry. Only marks the reader dirty.
reader_notify :: proc(r: ^Reader) {
	if r.self != r || r.released {
		return
	}
	r.notifications += 1
	r.dirty = true
}

reader_take_dirty :: proc(r: ^Reader) -> bool {
	ensure(r.self == r, "reader is not initialized or was copied")
	d := r.dirty
	r.dirty = false
	return d
}

reader_cancel_drag :: proc(r: ^Reader) {
	r.drag.active = false
	r.drag.pageno = 0
	if r.drag.points != nil {
		clear(&r.drag.points)
	}
}

// ---------------------------------------------------------------------------
// Setters

reader_set_layout :: proc(r: ^Reader, layout: Layout) -> Error {
	if e := check_live(r); e != .None {
		return e
	}
	r.layout = layout
	r.dirty = true
	return .None
}

// Every tool assignment cancels the drag.
reader_set_tool :: proc(r: ^Reader, tool: Tool) -> Error {
	if e := check_live(r); e != .None {
		return e
	}
	r.tool = tool
	reader_cancel_drag(r)
	r.dirty = true
	return .None
}

reader_set_prefetch :: proc(r: ^Reader, on: bool) -> Error {
	if e := check_live(r); e != .None {
		return e
	}
	r.prefetch = on
	r.dirty = true
	return .None
}

// The host rectangle in logical points. Absent bounds produce no demand and no draw.
reader_set_bounds :: proc(r: ^Reader, has: bool, b: Rect) -> Error {
	if e := check_live(r); e != .None {
		return e
	}
	if has {
		if !finite(b.x) || !finite(b.y) || !finite(b.width) || !finite(b.height) || b.width < 0 || b.height < 0 {
			return .Bad_Input
		}
		if !finite(b.x + b.width) || !finite(b.y + b.height) {
			return .Bad_Input
		}
	}
	r.has_bounds = has
	r.bounds = b if has else Rect{}
	r.dirty = true
	return .None
}

// Normalize to a half-open range; keep page and scroll when the page stays in range,
// otherwise move to lo and its line start. Cancel a drag whose anchor left the range.
reader_set_range :: proc(r: ^Reader, start, end: u32) -> Error {
	if e := check_live(r); e != .None {
		return e
	}
	lo, hi := normalize_range(start, end, r.count)
	r.lo = lo
	r.hi = hi
	if !in_range(r.cur, lo, hi) {
		r.cur = lo
		r.scroll_y = slot_start(&r.hmap, lo)
	}
	if r.drag.active && !in_range(r.drag.pageno, lo, hi) {
		reader_cancel_drag(r)
	}
	r.dirty = true
	return .None
}

// Valid go-to sets the page and its line start; an invalid target is ignored. No event.
reader_go_to_page :: proc(r: ^Reader, p: u32) -> bool {
	if check_live(r) != .None || !in_range(p, r.lo, r.hi) {
		return false
	}
	r.cur = p
	r.scroll_y = slot_start(&r.hmap, p)
	r.dirty = true
	return true
}

// Clamp to [25, 400], rebuild the heightmap in staging, then keep the top slot and the
// scaled offset inside it. Nothing changes on error.
reader_set_zoom :: proc(r: ^Reader, pct: u32) -> Error {
	if e := check_live(r); e != .None {
		return e
	}
	nz := vp.clamp_zoom(pct)
	oz := r.zoom
	m, merr := build_map(r.source, r.count, nz, r.allocator)
	if merr != .None {
		return merr
	}
	ns: f32
	if r.count > 0 {
		line, _ := hm.line_at_height(&r.hmap, r.scroll_y)
		top := u32(line)
		off := r.scroll_y - slot_start(&r.hmap, top)
		ns = slot_start(&m, top) + off * f32(nz) / f32(oz)
	} else {
		ns = r.scroll_y * f32(nz) / f32(oz)
	}
	if !finite(ns) {
		hm.destroy(&m)
		return .Bad_Geometry
	}
	hm.destroy(&r.hmap)
	r.hmap = m
	r.zoom = nz
	r.scroll_y = ns
	r.dirty = true
	return .None
}

// Replace the highlights with a deep copy. Colors outside [0, 1] reject the whole
// replacement; malformed rectangles are skipped at paint time.
reader_set_highlights :: proc(r: ^Reader, hs: []page.Page_Highlight) -> Error {
	if e := check_live(r); e != .None {
		return e
	}
	fresh, e := copy_highlights(hs, r.allocator)
	if e != .None {
		return e
	}
	free_highlights(r.highlights, r.allocator)
	r.highlights = fresh
	r.dirty = true
	return .None
}

// Visibility reaches the cache at once. Hiding cancels input and replaces the demand with the
// empty set; showing only schedules a fresh preparation (visibility alone starts no jobs).
reader_set_visible :: proc(r: ^Reader, v: bool) -> Error {
	if e := check_live(r); e != .None {
		return e
	}
	if v && !r.visible && r.demand_uncertain {
		// Keep the consumer outside the union while removing stale keys.
		if err := publish_demand(r, nil); err != .None { return err }
	}
	if v && !r.visible {
		if res := registry_protect_incoming(r.registry, r.demand[:]); res != .None {
			return error_from_resource(res)
		}
	}
	r.visible = v
	pc.cache_set_visible(r.cache, r.consumer, v)
	r.dirty = true
	if !v {
		reader_cancel_drag(r)
		err := publish_demand(r, nil)
		// Also cover staging failures that precede cache_request.
		if err != .None { r.demand_uncertain = true }
		return err
	}
	return .None
}

// Stage the new published demand, replace the cache demand and swap on success. On a request
// error the staged copy is freed and the previous record stays (the cache may already have
// changed; the next complete request reconciles it).
publish_demand :: proc(r: ^Reader, keys: []pc.Cache_Key) -> Error {
	staged, aerr := make([dynamic]pc.Cache_Key, 0, len(keys), r.allocator)
	if aerr != .None {
		return .Allocation
	}
	append(&staged, ..keys)
	if r.visible {
		if res := registry_protect_incoming(r.registry, keys); res != .None {
			delete(staged)
			return error_from_resource(res)
		}
	}
	if res := pc.cache_request(r.cache, r.consumer, keys); res != .None {
		r.demand_uncertain = true
		delete(staged)
		return error_from_resource(res)
	}
	changed := registry_window_change(r.registry, r.demand[:], staged[:])
	delete(r.demand)
	r.demand = staged
	if changed || r.demand_uncertain {
		r.demand_uncertain = false
		wake_reconciled(r.registry)
	}
	return .None
}

@(private)
copy_highlights :: proc(src: []page.Page_Highlight, allocator: runtime.Allocator) -> (out: []page.Page_Highlight, err: Error) {
	for h in src {
		if !color_valid(h.rgba) {
			return nil, .Bad_Input
		}
	}
	if len(src) == 0 {
		return nil, .None
	}
	buf, aerr := make([]page.Page_Highlight, len(src), allocator)
	if aerr != .None {
		return nil, .Allocation
	}
	for h, i in src {
		buf[i] = h
		buf[i].rects = nil
		if len(h.rects) > 0 {
			rects, rerr := make([]page.Norm_Rect, len(h.rects), allocator)
			if rerr != .None {
				// make zeroes unfilled slots. Free the entire allocation once.
				free_highlights(buf, allocator)
				return nil, .Allocation
			}
			copy(rects, h.rects)
			buf[i].rects = rects
		}
	}
	return buf, .None
}

@(private)
free_highlights :: proc(hs: []page.Page_Highlight, allocator: runtime.Allocator) {
	for h in hs {
		delete(h.rects, allocator)
	}
	delete(hs, allocator)
}

// ---------------------------------------------------------------------------
// Scrolling

// The range that bounds scrolling: [page, page + 1) in Single, the active range otherwise.
// Empty ranges (and a current page outside the range) cannot scroll.
scroll_range :: proc(r: ^Reader) -> (start, end: u32, ok: bool) {
	if r.layout == .Single {
		if in_range(r.cur, r.lo, r.hi) {
			return r.cur, r.cur + 1, true
		}
		return 0, 0, false
	}
	if r.lo < r.hi {
		return r.lo, r.hi, true
	}
	return 0, 0, false
}

reader_can_scroll :: proc(r: ^Reader, dir: Scroll_Dir) -> bool {
	if check_live(r) != .None {
		return false
	}
	start, end, ok := scroll_range(r)
	if !ok {
		return false
	}
	h: f32
	if r.has_bounds {
		h = r.bounds.height
	}
	switch dir {
	case .Up:
		return r.scroll_y > slot_start(&r.hmap, start)
	case .Down:
		return r.scroll_y + h < slot_start(&r.hmap, end)
	}
	return false
}

// Wheel input. Lines convert at 40 points per line; a positive delta scrolls up. Only when
// scrolling is allowed the input is consumed and the scroll is clamped to the ordered limits;
// blocked input is left to the parent. The top page is recomputed and PageChanged is emitted
// once on change.
reader_scroll :: proc(r: ^Reader, delta_y: f32, unit: Scroll_Unit) -> (res: Input_Result) {
	if e := check_live(r); e != .None {
		res.err = e
		return
	}
	delta := delta_y * PIXELS_PER_LINE if unit == .Lines else delta_y
	if !finite(delta) {
		return
	}
	dir := Scroll_Dir.Up if delta > 0 else Scroll_Dir.Down
	if !reader_can_scroll(r, dir) {
		return
	}
	start, end, _ := scroll_range(r)
	h: f32
	if r.has_bounds {
		h = r.bounds.height
	}
	low, high := vp.scroll_limits(&r.hmap, start, end, h)
	ns := r.scroll_y - delta
	if ns < low {
		ns = low
	}
	if ns > high {
		ns = high
	}
	r.scroll_y = ns
	line, _ := hm.line_at_height(&r.hmap, ns)
	// With a zero or sub-ULP viewport height the high limit is S(end), whose line is `end`.
	// scroll_range guarantees start < end, so the last page of the scroll range is end - 1.
	// (Single: end - 1 == cur, so wheel scrolling never leaves the current page.)
	top := min(u32(line), end - 1)
	if top != r.cur {
		r.cur = top
		res.event = Event {
			kind   = .Page_Changed,
			pageno = top,
		}
	}
	r.dirty = true
	res.consumed = true
	res.invalidate = true
	return
}

// Focused Single handles pageup and pagedown inside [lo, hi). The key always keeps
// propagating; `navigated` reports whether a navigation happened.
reader_key :: proc(r: ^Reader, key: string, focused: bool) -> (res: Input_Result) {
	res.propagate = true
	if e := check_live(r); e != .None {
		res.err = e
		return
	}
	if !focused || r.layout != .Single || !in_range(r.cur, r.lo, r.hi) {
		return
	}
	target, ok := vp.key_page(key, r.cur, r.hi)
	if !ok || target < r.lo {
		return
	}
	r.cur = target
	r.scroll_y = slot_start(&r.hmap, target)
	r.dirty = true
	res.navigated = true
	res.invalidate = true
	res.event = Event {
		kind   = .Page_Changed,
		pageno = target,
	}
	return
}

// ---------------------------------------------------------------------------
// Pointer input

@(private)
view_h :: proc(r: ^Reader) -> f32 {
	return r.bounds.height if r.has_bounds else 0
}

// The pages hit-tested and drawn: the valid current page in Single, otherwise the visible
// slots intersected with the range. Hidden, missing or zero-area views produce none.
candidates :: proc(r: ^Reader, out: ^[dynamic]u32) -> Error {
	clear(out)
	if !r.visible || !r.has_bounds || !(r.bounds.width > 0) || !(r.bounds.height > 0) {
		return .None
	}
	if r.layout == .Single {
		if in_range(r.cur, r.lo, r.hi) {
			if _, aerr := append(out, r.cur); aerr != .None {
				return .Allocation
			}
		}
		return .None
	}
	first, end := visible_pages(&r.hmap, r.scroll_y, r.bounds.height)
	a := max(first, r.lo)
	b := min(end, r.hi)
	for p := a; p < b; p += 1 {
		if _, aerr := append(out, p); aerr != .None {
			return .Allocation
		}
	}
	return .None
}

// Left down: always requests focus. For a tool with a hit on a candidate page, starts the
// drag [p, p] on that page, consumes the input and invalidates.
reader_mouse_down :: proc(r: ^Reader, pos: [2]f32) -> (res: Input_Result) {
	if e := check_live(r); e != .None {
		res.err = e
		return
	}
	res.focus = true
	if r.tool == .Browse || !r.visible || !r.has_bounds || !finite(pos.x) || !finite(pos.y) {
		return
	}
	if !rect_contains(r.bounds, pos) {
		return
	}
	cands := make([dynamic]u32, 0, 0, r.allocator)
	defer delete(cands)
	if e := candidates(r, &cands); e != .None {
		res.err = e
		return
	}
	for p in cands {
		b := page_rect(&r.hmap, r.zoom, r.scroll_y, p, r.bounds)
		if !rect_contains(b, pos) {
			continue
		}
		pt := page.norm_pt_from_local(pos.x - b.x, pos.y - b.y, b.width, b.height)
		if r.drag.points == nil {
			r.drag.points = make([dynamic]page.Norm_Pt, 0, 0, r.allocator)
		}
		if reserve(&r.drag.points, 2) != .None {
			res.err = .Allocation
			return
		}
		clear(&r.drag.points)
		append(&r.drag.points, pt, pt)
		r.drag.active = true
		r.drag.pageno = p
		r.dirty = true
		res.consumed = true
		res.invalidate = true
		return
	}
	return
}

// Captured move: map against the original page (clamping outside). TextDrag replaces the
// endpoint, Lasso appends. A failed growth leaves the drag as it was.
reader_mouse_move :: proc(r: ^Reader, pos: [2]f32) -> (res: Input_Result) {
	if e := check_live(r); e != .None {
		res.err = e
		return
	}
	if !r.drag.active || !r.has_bounds {
		return
	}
	b := page_rect(&r.hmap, r.zoom, r.scroll_y, r.drag.pageno, r.bounds)
	pt := page.norm_pt_from_local(pos.x - b.x, pos.y - b.y, b.width, b.height)
	if r.tool == .Text_Drag {
		for len(r.drag.points) > 1 {
			pop(&r.drag.points)
		}
	} else if reserve(&r.drag.points, len(r.drag.points) + 1) != .None {
		res.err = .Allocation
		return
	}
	append(&r.drag.points, pt)
	r.dirty = true
	res.consumed = true
	res.invalidate = true
	return
}

// Up and up-out are the same transition: the drag ends once, the last sample forms the
// polygon, and the input is consumed even for a degenerate polygon. A valid polygon (also
// with an empty hit) emits one SelectionExtracted; invalid polygons and resource failures
// emit nothing.
reader_mouse_up :: proc(r: ^Reader) -> (res: Input_Result) {
	if e := check_live(r); e != .None {
		res.err = e
		return
	}
	if !r.drag.active {
		return
	}
	sel, ok, serr := reader_selection(r)
	region: page.Norm_Rect
	if ok {
		buf: [4]page.Norm_Pt
		region, _ = page.norm_bounding_box(drag_polygon(r,&buf))
	}
	pageno := r.drag.pageno
	reader_cancel_drag(r)
	r.dirty = true
	res.consumed = true
	res.invalidate = true
	if serr != .None {
		res.err = serr
		return
	}
	if ok {
		res.event = Event {
			kind      = .Selection_Extracted,
			region    = region,
			pageno    = pageno,
			selection = sel,
		}
	}
	return
}

// The polygon of the active drag: the four rectangle corners for TextDrag with two or more
// samples (stored in `buf`), the raw samples otherwise.
@(private)
drag_polygon :: proc(r: ^Reader, buf: ^[4]page.Norm_Pt) -> []page.Norm_Pt {
	pts := r.drag.points[:]
	if r.tool == .Text_Drag && len(pts) >= 2 {
		buf^ = drag_rect_polygon(pts[0], pts[len(pts) - 1])
		return buf[:]
	}
	return pts
}

// Preview and final extraction: select_lasso over the polygon with the optional text layer
// and image regions of the anchor page. Both source leases are released on every path. The
// result is owned by `r.allocator` and independent of the leases.
reader_selection :: proc(r: ^Reader) -> (sel: page.Selection_Extracted, ok: bool, err: Error) {
	buf: [4]page.Norm_Pt
	poly := drag_polygon(r, &buf)
	layer_lease, has, lres := page.page_source_text_layer(r.source, r.drag.pageno, r.allocator)
	defer page.text_layer_lease_release(&layer_lease)
	if lres != .None {
		return {}, false, error_from_resource(lres)
	}
	region_lease, rres := page.page_source_image_regions(r.source, r.drag.pageno, r.allocator)
	defer page.image_region_lease_release(&region_lease)
	if rres != .None {
		return {}, false, error_from_resource(rres)
	}
	layer: Maybe(page.Text_Layer)
	if has {
		layer = layer_lease.layer
	}
	s, sok, sres := page.select_lasso(
		layer,
		region_lease.regions,
		poly,
		page.Lasso_Ctx{source_rev = r.source_id, abs_page = r.drag.pageno, embed_id = nil},
		r.allocator,
	)
	if sres != .None {
		return {}, false, error_from_resource(sres)
	}
	return s, sok, .None
}
