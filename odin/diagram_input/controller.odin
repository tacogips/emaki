#+build darwin
// controller.odin: lifecycle, binding, synchronization, cancellation and ownership helpers.
//
// Ownership. Everything the controller retains (tool shape, selected IDs, move targets, copied
// port references, draft bytes, adjustment values) is copied into `Controller.allocator`.
// Event strings, snapshot pointers, evaluation slices and query buffers are never retained.
// Per-call work (prepared scene, scratch, ops and nested data) lives in a call-local Scope
// region that is released before the call returns.
package emaki_diagram_input

import dg "../diagram"
import cat "../diagram_catalog"
import edit "../diagram_edit"
import "core:mem"

// ---------------------------------------------------------------------------------------
// Owned strings, lists and values
// ---------------------------------------------------------------------------------------

own_str :: proc(a: mem.Allocator, s: string) -> (string, bool) {
	return edit.cl_str(a, s)
}

free_str :: proc(a: mem.Allocator, s: string) {
	if len(s) > 0 {mem.free_bytes(transmute([]byte)s, a)}
}

list_free :: proc(a: mem.Allocator, l: ^[dynamic]string) {
	for s in l^ {
		free_str(a, s)
	}
	delete(l^)
	l^ = nil
}

// First index whose element is >= id, and whether it is equal.
sel_find :: proc(l: []string, id: string) -> (int, bool) {
	lo := 0
	hi := len(l)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if l[mid] < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo, lo < len(l) && l[lo] == id
}

// Checked sizes. Every slice, list and reserve is guarded so an oversized count reports
// .Capacity before any allocator call (same bound as diagram_presenter: a quarter of the
// address space in bytes).
MAX_ALLOC_BYTES :: max(int) / 4

count_fits :: proc(n, elem_size: int) -> bool {
	return n >= 0 && elem_size > 0 && n <= MAX_ALLOC_BYTES / elem_size
}

add_count :: proc(a, b: int) -> (int, bool) {
	if a < 0 || b < 0 || a > max(int) - b {return 0, false}
	return a + b, true
}

make_slice :: proc($T: typeid, n: int, a: mem.Allocator) -> (s: []T, st: Status) {
	if !count_fits(n, size_of(T)) {return nil, .Capacity}
	out, err := make([]T, n, a)
	if err != nil {return nil, .Allocation}
	return out, .Ok
}

make_list :: proc($T: typeid, reserve_n: int, a: mem.Allocator) -> (l: [dynamic]T, st: Status) {
	if !count_fits(reserve_n, size_of(T)) {return nil, .Capacity}
	out, err := make([dynamic]T, 0, reserve_n, a)
	if err != nil {return nil, .Allocation}
	return out, .Ok
}

// Deep copy with spare capacity so staged insertions normally do not allocate again.
sel_clone :: proc(a: mem.Allocator, src: []string) -> (out: [dynamic]string, st: Status) {
	n, ok := add_count(len(src), 4)
	if !ok {return nil, .Capacity}
	arr, mst := make_list(string, n, a)
	if mst != .Ok {return nil, mst}
	for s in src {
		cp, cok := own_str(a, s)
		if !cok {
			list_free(a, &arr)
			return nil, .Allocation
		}
		append(&arr, cp)
	}
	return arr, .Ok
}

// Inserts a copy of `id` keeping byte order and uniqueness. On failure `l` is unchanged.
sel_insert :: proc(a: mem.Allocator, l: ^[dynamic]string, id: string) -> Status {
	idx, found := sel_find(l[:], id)
	if found {return .Ok}
	n, ok := add_count(len(l), 1)
	if !ok || !count_fits(n, size_of(string)) {return .Capacity}
	cp, cok := own_str(a, id)
	if !cok {return .Allocation}
	if inserted, err := inject_at(l, idx, cp); err != nil || !inserted {
		free_str(a, cp)
		return .Allocation
	}
	return .Ok
}

sel_clear :: proc(a: mem.Allocator, l: ^[dynamic]string) {
	for s in l^ {
		free_str(a, s)
	}
	clear(l)
}

adj_clone :: proc(a: mem.Allocator, src: []dg.Adj_Entry) -> ([]dg.Adj_Entry, Status) {
	if len(src) == 0 {return nil, .Ok}
	out, mst := make_slice(dg.Adj_Entry, len(src), a)
	if mst != .Ok {return nil, mst}
	for i in 0 ..< len(src) {
		n, ok := own_str(a, src[i].name)
		if !ok {
			for j in 0 ..< i {
				free_str(a, out[j].name)
			}
			delete(out, a)
			return nil, .Allocation
		}
		out[i] = dg.Adj_Entry {
			name  = n,
			value = src[i].value,
		}
	}
	return out, .Ok
}

adj_free :: proc(a: mem.Allocator, adj: []dg.Adj_Entry) {
	if len(adj) == 0 {return}
	for e in adj {
		free_str(a, e.name)
	}
	delete(adj, a)
}

adj_equal :: proc(x, y: []dg.Adj_Entry) -> bool {
	if len(x) != len(y) {return false}
	for i in 0 ..< len(x) {
		if x[i].name != y[i].name || x[i].value != y[i].value {return false}
	}
	return true
}

port_own :: proc(a: mem.Allocator, el, port: string) -> (p: Port_Own, st: Status) {
	e, ok1 := own_str(a, el)
	if !ok1 {return {}, .Allocation}
	pt, ok2 := own_str(a, port)
	if !ok2 {
		free_str(a, e)
		return {}, .Allocation
	}
	return Port_Own{has = true, el = e, port = pt}, .Ok
}

port_free :: proc(a: mem.Allocator, p: ^Port_Own) {
	free_str(a, p.el)
	free_str(a, p.port)
	p^ = Port_Own{}
}

drag_destroy :: proc(a: mem.Allocator, d: ^Drag) {
	free_str(a, d.id)
	free_str(a, d.shape)
	adj_free(a, d.adj)
	list_free(a, &d.ids)
	port_free(a, &d.source)
	port_free(a, &d.target)
	d^ = Drag{}
}

draft_destroy :: proc(a: mem.Allocator, d: ^Draft) {
	free_str(a, d.id)
	free_str(a, d.slot)
	delete(d.text)
	d^ = Draft{}
}

finite2 :: proc(p: [2]f64) -> bool {
	return dg.is_finite(p.x) && dg.is_finite(p.y)
}

// ---------------------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------------------

// `revision_floor` continues the overlay revision of a previous controller for the same view
// (the view's revision namespace outlives controllers). A fresh view starts at zero.
controller_init :: proc(c: ^Controller, allocator: mem.Allocator, revision_floor: u64 = 0) -> Status {
	if c == nil || allocator.procedure == nil {return .Invalid_Argument}
	c^ = Controller {
		allocator   = allocator,
		ready       = true,
		camera      = dg.camera_default(),
		overlay_rev = revision_floor,
	}
	return .Ok
}

// Releases everything. Safe on a zero value and when repeated. Report controller_revision
// beforehand if a successor controller must continue the counter.
controller_destroy :: proc(c: ^Controller) {
	if c == nil {return}
	if c.ready {
		drag_destroy(c.allocator, &c.drag)
		draft_destroy(c.allocator, &c.draft)
		list_free(c.allocator, &c.selected)
		free_str(c.allocator, c.tool_shape)
	}
	c^ = Controller{}
}

controller_revision :: proc(c: ^Controller) -> u64 {
	return c.overlay_rev
}

// The interaction serial of the current (or last) press; pass it back as an event token.
controller_token :: proc(c: ^Controller) -> u64 {
	return c.serial
}

controller_camera :: proc(c: ^Controller) -> dg.Diagram_Camera {
	return c.camera
}

controller_selection :: proc(c: ^Controller) -> []string {
	return c.selected[:]
}

// The host retires the view and restarts its revision namespace after exhaustion.
controller_retire_view :: proc(c: ^Controller, new_floor: u64 = 0) {
	c.overlay_rev = new_floor
	c.exhausted = false
}

// Checked successor for the overlay revision. At the maximum nothing wraps: the controller is
// marked exhausted and frames are refused until the view is retired.
touch :: proc(c: ^Controller) {
	if c.overlay_rev == max(u64) {
		c.exhausted = true
		return
	}
	c.overlay_rev += 1
}

// Publishes one revision for all overlay changes of the call that just ended.
finish :: proc(c: ^Controller) {
	if c.dirty {
		c.dirty = false
		touch(c)
	}
}

// Cancels the pointer gesture and the draft without committing. Never allocates.
cancel_all :: proc(c: ^Controller) {
	if c.drag.kind != .None || c.draft.active {c.dirty = true}
	drag_destroy(c.allocator, &c.drag)
	draft_destroy(c.allocator, &c.draft)
	c.has_sample = false
}

// Drops every selected ID that no longer names an element or connector. Infallible.
filter_selection :: proc(c: ^Controller, doc: ^edit.Doc) {
	keep := 0
	for i in 0 ..< len(c.selected) {
		id := c.selected[i]
		present := false
		for k in 0 ..< len(doc.elements) {
			if doc.elements[k].id == id {
				present = true
				break
			}
		}
		if !present {
			for k in 0 ..< len(doc.connectors) {
				if doc.connectors[k].id == id {
					present = true
					break
				}
			}
		}
		if present {
			c.selected[keep] = id
			keep += 1
		} else {
			free_str(c.allocator, id)
			c.dirty = true
		}
	}
	for len(c.selected) > keep {
		_ = pop(&c.selected)
	}
}

// Discards gestures and drafts captured under an older key and intersects the selection with
// the surviving exact IDs.
invalidate :: proc(c: ^Controller, doc: ^edit.Doc) {
	cancel_all(c)
	filter_selection(c, doc)
	c.dirty = true
}

reset_session_state :: proc(c: ^Controller) {
	cancel_all(c)
	sel_clear(c.allocator, &c.selected)
	free_str(c.allocator, c.tool_shape)
	c.tool_shape = ""
	c.tool = .Select
	c.space_held = false
	c.dirty = true
}

// ---------------------------------------------------------------------------------------
// Binding
// ---------------------------------------------------------------------------------------

// The coherent live view of one binding for the duration of a call.
Live :: struct {
	snap:   edit.Snapshot,
	shapes: ^dg.Shape_Catalog,
}

// Validates a binding without dereferencing anything before it is known to be non-nil.
check_binding :: proc(b: Binding) -> (live: Live, st: Status) {
	if b.session == nil || b.catalog == nil {return {}, .Invalid_Binding}
	if b.session_epoch == 0 || b.catalog_epoch == 0 {return {}, .Invalid_Binding}
	if b.session.current == nil {return {}, .Invalid_Binding}
	snap := edit.snapshot(b.session)
	shapes := cat.view(b.catalog)
	if snap.generation == 0 || snap.doc == nil || snap.geo == nil || shapes == nil {return {}, .Invalid_Binding}
	if snap.catalog != shapes {return {}, .Invalid_Binding}
	if len(b.catalog.meta) != len(shapes.shapes) {return {}, .Invalid_Binding}
	if len(snap.geo.elements) != len(snap.doc.elements) || len(snap.geo.connectors) != len(snap.doc.connectors) {
		return {}, .Invalid_Binding
	}
	return Live{snap = snap, shapes = shapes}, .Ok
}

current_key :: proc(c: ^Controller, live: Live) -> Key {
	return Key{session_epoch = c.binding.session_epoch, generation = live.snap.generation, catalog_epoch = c.binding.catalog_epoch}
}

// Synchronizes with the live session before any event. `drag_stale` and `draft_stale` report
// separately that an active pointer gesture or label draft was discarded because the key
// changed. Synchronization (and explicit cancellation) is the only input mutation a rejected
// event may leave behind.
acquire :: proc(c: ^Controller) -> (live: Live, st: Status, drag_stale, draft_stale: bool) {
	if c == nil || !c.ready {return {}, .Invalid_Argument, false, false}
	if !c.bound {return {}, .Not_Bound, false, false}
	l, s := check_binding(c.binding)
	if s != .Ok {return {}, s, false, false}
	if l.snap.generation != c.gen_seen {
		drag_stale = c.drag.kind != .None
		draft_stale = c.draft.active
		invalidate(c, l.snap.doc)
		c.gen_seen = l.snap.generation
	}
	return l, .Ok, drag_stale, draft_stale
}

// Binds the controller to a host-assembled source. A new session epoch resets all input state
// (selection, tool, Space, gestures). The same session with a newer catalog epoch or a newer
// generation invalidates gestures and intersects the selection. Failure keeps the old binding
// usable. Never allocates.
controller_bind :: proc(c: ^Controller, b: Binding) -> Status {
	if c == nil || !c.ready {return .Invalid_Argument}
	live, st := check_binding(b)
	if st != .Ok {return st}
	if c.bound {
		if b.session_epoch == c.binding.session_epoch {
			if b.session != c.binding.session {return .Invalid_Binding}
			if b.catalog_epoch < c.binding.catalog_epoch {return .Invalid_Binding}
			if b.catalog_epoch == c.binding.catalog_epoch && b.catalog != c.binding.catalog {return .Invalid_Binding}
		}
	}
	if !c.bound || b.session_epoch != c.binding.session_epoch {
		reset_session_state(c)
	} else if b.catalog_epoch != c.binding.catalog_epoch || live.snap.generation != c.gen_seen {
		invalidate(c, live.snap.doc)
	}
	c.binding = b
	c.bound = true
	c.gen_seen = live.snap.generation
	finish(c)
	return .Ok
}

// Cancels and detaches input before the host destroys the session and then its catalog.
// Queued events afterwards return Not_Bound without effect.
controller_detach :: proc(c: ^Controller) {
	if c == nil || !c.ready {return}
	reset_session_state(c)
	c.bound = false
	c.binding = Binding{}
	c.gen_seen = 0
	finish(c)
}

// Synchronizes with the live session after an external edit, history step or catalog reload
// so previews become ineligible immediately.
controller_sync :: proc(c: ^Controller) -> Status {
	_, st, _, _ := acquire(c)
	if c != nil && c.ready {finish(c)}
	return st
}

controller_set_tool :: proc(c: ^Controller, kind: Tool_Kind, shape: string = "") -> Status {
	if c == nil || !c.ready {return .Invalid_Argument}
	// A tool switch changes the overlay (it cancels): refuse it before any change at exhaustion.
	if c.overlay_rev == max(u64) {return .Revision_Exhausted}
	cp, ok := own_str(c.allocator, shape)
	if !ok {return .Allocation}
	cancel_all(c)
	free_str(c.allocator, c.tool_shape)
	c.tool_shape = cp
	c.tool = kind
	c.dirty = true
	finish(c)
	return .Ok
}

controller_set_editable :: proc(c: ^Controller, editable: bool) {
	if c == nil || !c.ready {return}
	if c.editable == editable {return}
	if !editable {cancel_all(c)}
	c.editable = editable
	c.dirty = true
	finish(c)
}

controller_set_viewport :: proc(c: ^Controller, size: [2]f64) -> Status {
	if c == nil || !c.ready {return .Invalid_Argument}
	if !finite2(size) || size.x < 0 || size.y < 0 {return .Invalid_Input}
	c.viewport = size
	return .Ok
}

controller_set_camera :: proc(c: ^Controller, cam: dg.Diagram_Camera) {
	if c == nil || !c.ready {return}
	c.camera = dg.camera_make(cam.pan_x, cam.pan_y, cam.zoom)
}

// ---------------------------------------------------------------------------------------
// Call-local scope
// ---------------------------------------------------------------------------------------

// Checked call-local region with the prepared scene and scratch. Must stay at one address
// between scope_init and scope_destroy.
Scope :: struct {
	region:   edit.Region,
	ra:       mem.Allocator,
	scene:    dg.Prepared_Scene,
	scene_ok: bool,
	qs:       dg.Query_Scratch,
	es:       dg.Eval_Scratch,
}

SCOPE_CHUNK :: 16384

scope_init :: proc(s: ^Scope, backing: mem.Allocator) {
	s^ = Scope{}
	edit.region_init(&s.region, backing, SCOPE_CHUNK)
	s.ra = edit.region_allocator(&s.region)
	dg.eval_scratch_init(&s.es, s.ra)
	dg.scratch_init(&s.qs, s.ra)
}

scope_destroy :: proc(s: ^Scope) {
	if s.scene_ok {dg.scene_destroy(&s.scene)}
	dg.scratch_destroy(&s.qs)
	dg.eval_scratch_destroy(&s.es)
	edit.region_free(&s.region)
	s^ = Scope{}
}

map_dg :: proc(s: dg.Status) -> Status {
	switch s {
	case .Ok:
		return .Ok
	case .Out_Of_Memory:
		return .Allocation
	case .Overflow:
		return .Capacity
	case .Insufficient_Space, .Scratch_Too_Small:
		return .Geometry
	}
	return .Geometry
}

// Prepared default-scene hit scene over the projection, built once per scope.
scope_scene :: proc(s: ^Scope, live: Live) -> Status {
	if s.scene_ok {return .Ok}
	geo := live.snap.geo
	if st := dg.scene_build(&s.scene, geo, live.shapes, dg.doc_default_scene_id(geo), s.ra); st != .Ok {
		return map_dg(st)
	}
	s.scene_ok = true
	if st := dg.scene_scratch_ensure(&s.scene, &s.qs); st != .Ok {return map_dg(st)}
	return .Ok
}

find_geo_element :: proc(geo: ^dg.Diagram_Doc, id: string) -> int {
	for i in 0 ..< len(geo.elements) {
		if geo.elements[i].id == id {return i}
	}
	return -1
}
