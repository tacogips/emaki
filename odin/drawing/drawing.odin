// Package drawing is the embedded vector drawing canvas: freehand, rectangle,
// ellipse, line, arrow and text shapes, camera pan/zoom conversions, topmost
// bounding-box hit testing and exact undo/redo history. Port of
// crates/emaki-core/src/canvas.rs and proofs/Emaki/Canvas.lean at commit
// 6937479. It has no window, renderer, JSON, file or rich dependency; the
// persistence layer uses canvas_restore and the borrowed views. See design.md
// (frozen API) and implementation.md.
//
// Ownership: Canvas_Doc is an owner. Initialize a zeroed owner with
// canvas_init or canvas_restore and release it with canvas_destroy. The
// allocator is stored with the owner and must outlive it. All inputs are
// borrowed for the call and deep-copied when retained. Views (shapes and their
// nested data) expire on the next successful structural mutation, undo, redo
// or destruction. A live owner must never be shallow-copied into another.
//
// Failure: every fallible procedure either succeeds or leaves the owner and all
// earlier borrows untouched. Allocating steps are staged first; the commit
// phase cannot fail. Undo and redo never allocate.
//
// History is one edit sequence with a cursor instead of full snapshots. Edits
// before the cursor are applied, later ones are redoable. Payloads move between
// the list and the entries; they are never cloned for history.
package drawing

import history "../history_cursor"
import "base:runtime"
import "core:math"
import "core:slice"
import "core:unicode/utf8"

#assert(size_of(int) == 8, "drawing assumes a 64-bit int")

ID_MAX :: max(u64)

Rgba :: [4]f32

Opt :: struct($T: typeid) {
	present: bool,
	value:   T,
}

Pt :: struct {
	x, y: f32,
}

BBox :: struct {
	min_x, min_y, max_x, max_y: f32,
}

Draw_Tool :: enum u8 {
	Select,
	Pen,
	Rect,
	Ellipse,
	Line,
	Arrow,
}

Freehand :: struct {
	points: []Pt,
}

Rect :: struct {
	a, b: Pt,
}

Ellipse :: struct {
	a, b: Pt,
}

Line :: struct {
	a, b: Pt,
}

Arrow :: struct {
	a, b: Pt,
}

Text :: struct {
	origin: Pt,
	w, h:   f32,
	label:  string,
}

Shape_Kind :: union {
	Freehand,
	Rect,
	Ellipse,
	Line,
	Arrow,
	Text,
}

Shape :: struct {
	id:           u64,
	kind:         Shape_Kind,
	stroke:       Rgba,
	fill:         Opt(Rgba),
	stroke_width: f32,
}

Canvas_Camera :: struct {
	pan_x, pan_y, zoom: f32,
}

Error :: enum u8 {
	None,
	Duplicate_Id,
	Id_Exhausted,
	Invalid_Utf8,
	Invalid_Data,
	Overflow,
	Out_Of_Memory,
}

// Private storage. Callers must not read or write it.
@(private)
Edit_Kind :: enum u8 {
	Add,
	Delete,
	Clear,
}

// One history entry. Add and Delete use shape/holds: an applied Add and an
// undone Delete own nothing, the opposite state holds the removed shape. Clear
// swaps the whole list buffer with items/count in both directions.
@(private)
Edit :: struct {
	kind:  Edit_Kind,
	holds: bool,
	index: int,
	shape: Shape,
	items: []Shape,
	count: int,
}

@(private)
Store :: struct {
	allocator:  runtime.Allocator,
	items:      []Shape, // buffer: len is the capacity, [0, count) are live
	count:      int,
	edits:      []Edit, // buffer: len is the capacity, [0, edit_count) are live
	edit_count: int,
	cursor:     int, // edits before it are applied
	next_id:    u64,
	revision:   u64,
	ready:      bool,
}

Canvas_Doc :: struct {
	id:           u64,
	title:        string,
	tool:         Draw_Tool,
	active_color: Rgba,
	stroke_width: f32,
	camera:       Canvas_Camera,
	selected_id:  Opt(u64),
	store:        Store, // private
}

// ---------------------------------------------------------------------------
// Numeric helpers

@(private)
finite :: #force_inline proc "contextless" (x: f32) -> bool {
	return abs(x) <= math.F32_MAX // false for NaN and both infinities
}

@(private)
pt_finite :: #force_inline proc "contextless" (p: Pt) -> bool {
	return finite(p.x) && finite(p.y)
}

@(private)
rgba_finite :: proc "contextless" (c: Rgba) -> bool {
	return finite(c[0]) && finite(c[1]) && finite(c[2]) && finite(c[3])
}

@(private)
opt_rgba_finite :: proc "contextless" (o: Opt(Rgba)) -> bool {
	return !o.present || rgba_finite(o.value)
}

@(private)
camera_finite :: proc "contextless" (c: Canvas_Camera) -> bool {
	return finite(c.pan_x) && finite(c.pan_y) && finite(c.zoom)
}

// ---------------------------------------------------------------------------
// Geometry

camera_default :: proc "contextless" () -> Canvas_Camera {
	return Canvas_Camera{0, 0, 1}
}

bbox_from_corners :: proc "contextless" (a, b: Pt) -> (box: BBox, ok: bool) {
	if !pt_finite(a) || !pt_finite(b) {
		return {}, false
	}
	return BBox{min(a.x, b.x), min(a.y, b.y), max(a.x, b.x), max(a.y, b.y)}, true
}

bbox_contains :: proc "contextless" (box: BBox, p: Pt, pad: f32) -> bool {
	if !finite(box.min_x) || !finite(box.min_y) || !finite(box.max_x) || !finite(box.max_y) {
		return false
	}
	if !pt_finite(p) || !finite(pad) {
		return false
	}
	lo_x := box.min_x - pad
	hi_x := box.max_x + pad
	lo_y := box.min_y - pad
	hi_y := box.max_y + pad
	if !finite(lo_x) || !finite(hi_x) || !finite(lo_y) || !finite(hi_y) {
		return false
	}
	return p.x >= lo_x && p.x <= hi_x && p.y >= lo_y && p.y <= hi_y
}

bbox :: proc "contextless" (kind: Shape_Kind) -> (box: BBox, ok: bool) {
	switch k in kind {
	case nil:
		return {}, false
	case Freehand:
		if len(k.points) == 0 {
			return {}, false
		}
		first := k.points[0]
		if !pt_finite(first) {
			return {}, false
		}
		box = BBox{first.x, first.y, first.x, first.y}
		for p in k.points[1:] {
			if !pt_finite(p) {
				return {}, false
			}
			box.min_x = min(box.min_x, p.x)
			box.min_y = min(box.min_y, p.y)
			box.max_x = max(box.max_x, p.x)
			box.max_y = max(box.max_y, p.y)
		}
		return box, true
	case Rect:
		return bbox_from_corners(k.a, k.b)
	case Ellipse:
		return bbox_from_corners(k.a, k.b)
	case Line:
		return bbox_from_corners(k.a, k.b)
	case Arrow:
		return bbox_from_corners(k.a, k.b)
	case Text:
		if !pt_finite(k.origin) || !finite(k.w) || !finite(k.h) {
			return {}, false
		}
		box = BBox{k.origin.x, k.origin.y, k.origin.x + k.w, k.origin.y + k.h}
		if !finite(box.max_x) || !finite(box.max_y) {
			return {}, false
		}
		return box, true
	}
	return {}, false
}

// ---------------------------------------------------------------------------
// Camera

// set_zoom clamps to [0.2, 4]. NaN and infinities are rejected and leave the
// camera unchanged.
set_zoom :: proc "contextless" (camera: ^Canvas_Camera, zoom: f32) -> Error {
	if !finite(zoom) {
		return .Invalid_Data
	}
	camera.zoom = clamp(zoom, f32(0.2), f32(4.0))
	return .None
}

world_to_screen :: proc "contextless" (camera: Canvas_Camera, p: Pt) -> (out: Pt, ok: bool) {
	if !camera_finite(camera) || !pt_finite(p) {
		return {}, false
	}
	dx := p.x - camera.pan_x
	dy := p.y - camera.pan_y
	if !finite(dx) || !finite(dy) {
		return {}, false
	}
	x := dx * camera.zoom
	y := dy * camera.zoom
	if !finite(x) || !finite(y) {
		return {}, false
	}
	return Pt{x, y}, true
}

screen_to_world :: proc "contextless" (camera: Canvas_Camera, p: Pt) -> (out: Pt, ok: bool) {
	if !camera_finite(camera) || !pt_finite(p) || camera.zoom == 0 {
		return {}, false
	}
	qx := p.x / camera.zoom
	qy := p.y / camera.zoom
	if !finite(qx) || !finite(qy) {
		return {}, false
	}
	x := qx + camera.pan_x
	y := qy + camera.pan_y
	if !finite(x) || !finite(y) {
		return {}, false
	}
	return Pt{x, y}, true
}

// ---------------------------------------------------------------------------
// Allocation helpers

@(private)
clone_slice :: proc($T: typeid, src: []T, a: runtime.Allocator) -> (out: []T, err: Error) {
	n := len(src)
	if n == 0 {
		return nil, .None
	}
	if n > max(int) / size_of(T) {
		return nil, .Overflow
	}
	buf, merr := make([]T, n, a)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	copy(buf, src)
	return buf, .None
}

@(private)
clone_string :: proc(src: string, a: runtime.Allocator) -> (out: string, err: Error) {
	n := len(src)
	if n == 0 {
		return "", .None
	}
	buf, merr := make([]u8, n, a)
	if merr != nil {
		return "", .Out_Of_Memory
	}
	copy(buf, transmute([]u8)src)
	return string(buf), .None
}

@(private)
clone_kind :: proc(kind: Shape_Kind, a: runtime.Allocator) -> (out: Shape_Kind, err: Error) {
	switch k in kind {
	case nil:
		return nil, .Invalid_Data
	case Freehand:
		pts := clone_slice(Pt, k.points, a) or_return
		return Freehand{pts}, .None
	case Rect:
		return k, .None
	case Ellipse:
		return k, .None
	case Line:
		return k, .None
	case Arrow:
		return k, .None
	case Text:
		label := clone_string(k.label, a) or_return
		return Text{k.origin, k.w, k.h, label}, .None
	}
	return nil, .Invalid_Data
}

@(private)
free_kind :: proc(kind: Shape_Kind, a: runtime.Allocator) {
	switch k in kind {
	case Freehand:
		if len(k.points) > 0 {
			delete(k.points, a)
		}
	case Text:
		if len(k.label) > 0 {
			delete(k.label, a)
		}
	case nil:
	case Rect, Ellipse, Line, Arrow:
	}
}

@(private)
shape_free :: proc(s: ^Shape, a: runtime.Allocator) {
	free_kind(s.kind, a)
	s^ = {}
}

// Validate a kind for retention: nil, nonfinite numbers, malformed UTF-8.
@(private)
validate_kind :: proc(kind: Shape_Kind) -> Error {
	switch k in kind {
	case nil:
		return .Invalid_Data
	case Freehand:
		for p in k.points {
			if !pt_finite(p) {
				return .Invalid_Data
			}
		}
	case Rect:
		if !pt_finite(k.a) || !pt_finite(k.b) {
			return .Invalid_Data
		}
	case Ellipse:
		if !pt_finite(k.a) || !pt_finite(k.b) {
			return .Invalid_Data
		}
	case Line:
		if !pt_finite(k.a) || !pt_finite(k.b) {
			return .Invalid_Data
		}
	case Arrow:
		if !pt_finite(k.a) || !pt_finite(k.b) {
			return .Invalid_Data
		}
	case Text:
		if !pt_finite(k.origin) || !finite(k.w) || !finite(k.h) {
			return .Invalid_Data
		}
		if !utf8.valid_string(k.label) {
			return .Invalid_Utf8
		}
	}
	return .None
}

// Grow a buffer to hold n more elements; the stage is empty until committed.
@(private)
grown_cap :: proc "contextless" (cur: int, size: int) -> (newcap: int, err: Error) {
	newcap = max(4, cur)
	if cur > max(int) / 2 {
		return 0, .Overflow
	}
	newcap = max(newcap, cur * 2)
	if newcap > max(int) / size {
		return 0, .Overflow
	}
	return newcap, .None
}

@(private)
stage_items :: proc(s: ^Store) -> (stage: []Shape, grown: bool, err: Error) {
	if s.count < len(s.items) {
		return nil, false, .None
	}
	newcap := grown_cap(len(s.items), size_of(Shape)) or_return
	merr: runtime.Allocator_Error
	stage, merr = make([]Shape, newcap, s.allocator)
	if merr != nil {
		return nil, false, .Out_Of_Memory
	}
	return stage, true, .None
}

@(private)
stage_edits :: proc(s: ^Store) -> (stage: []Edit, grown: bool, err: Error) {
	if s.cursor < len(s.edits) {
		return nil, false, .None
	}
	newcap := grown_cap(len(s.edits), size_of(Edit)) or_return
	merr: runtime.Allocator_Error
	stage, merr = make([]Edit, newcap, s.allocator)
	if merr != nil {
		return nil, false, .Out_Of_Memory
	}
	return stage, true, .None
}

// Infallible commits of staged buffers. Headers are copied; payload ownership
// stays with the single live owner of each header.
@(private)
commit_items :: proc(s: ^Store, stage: []Shape, grown: bool) {
	if !grown {
		return
	}
	copy(stage, s.items[:s.count])
	if len(s.items) > 0 {
		delete(s.items, s.allocator)
	}
	s.items = stage
}

@(private)
commit_edits :: proc(s: ^Store, stage: []Edit, grown: bool) {
	if !grown {
		return
	}
	copy(stage, s.edits[:s.edit_count])
	if len(s.edits) > 0 {
		delete(s.edits, s.allocator)
	}
	s.edits = stage
}

@(private)
abort_stage :: proc(stage: []$T, grown: bool, a: runtime.Allocator) {
	if grown {
		delete(stage, a)
	}
}

@(private)
edit_release :: proc(e: ^Edit, a: runtime.Allocator) {
	switch e.kind {
	case .Add, .Delete:
		if e.holds {
			shape_free(&e.shape, a)
		}
	case .Clear:
		for i in 0 ..< e.count {
			shape_free(&e.items[i], a)
		}
		if len(e.items) > 0 {
			delete(e.items, a)
		}
	}
	e^ = {}
}

// Drop the redoable suffix, owned payloads and buffers only.
@(private)
prune_redo :: proc(s: ^Store) {
	for i in s.cursor ..< s.edit_count {
		edit_release(&s.edits[i], s.allocator)
	}
	s.edit_count = s.cursor
}

// Capacity is guaranteed by the history invariants (see design.md).
@(private)
list_insert :: proc(s: ^Store, idx: int, shape: Shape) {
	assert(s.count < len(s.items) && idx >= 0 && idx <= s.count)
	copy(s.items[idx + 1:s.count + 1], s.items[idx:s.count])
	s.items[idx] = shape
	s.count += 1
}

@(private)
list_remove :: proc(s: ^Store, idx: int) -> (shape: Shape) {
	assert(idx >= 0 && idx < s.count)
	shape = s.items[idx]
	copy(s.items[idx:s.count - 1], s.items[idx + 1:s.count])
	s.items[s.count - 1] = {}
	s.count -= 1
	return shape
}

// Rust Rgba::from_u8: v as f32 / 255.0 evaluated in f32 at run time.
@(private)
channel_u8 :: proc "contextless" (v: u8) -> f32 {
	return f32(v) / 255
}

@(private)
set_defaults :: proc "contextless" (c: ^Canvas_Doc, id: u64) {
	c.id = id
	c.tool = .Pen
	c.active_color = Rgba{channel_u8(136), channel_u8(192), channel_u8(208), channel_u8(255)}
	c.stroke_width = 2.5
	c.camera = camera_default()
	c.selected_id = {}
}

// ---------------------------------------------------------------------------
// Lifetime

// canvas_init matches Rust CanvasDoc::new (next ID 1). Pass a zeroed owner.
canvas_init :: proc(c: ^Canvas_Doc, id: u64, title: string, allocator := context.allocator) -> Error {
	ensure(!c.store.ready, "canvas already initialized; call canvas_destroy first")
	if !utf8.valid_string(title) {
		return .Invalid_Utf8
	}
	t := clone_string(title, allocator) or_return
	c^ = {}
	set_defaults(c, id)
	c.title = t
	c.store.allocator = allocator
	c.store.next_id = 1
	c.store.ready = true
	return .None
}

@(private)
Id_Pair :: struct {
	id:    u64,
	index: int,
}

// Duplicate scan in input order plus next-ID computation. Reports the repeat
// with the least second index, then rejects ID_MAX.
@(private)
check_ids :: proc(items: []Shape, a: runtime.Allocator) -> (next: u64, dup: u64, err: Error) {
	n := len(items)
	switch n {
	case 0:
		return 1, 0, .None
	case 1:
		if items[0].id == ID_MAX {
			return 0, 0, .Id_Exhausted
		}
		return items[0].id + 1, 0, .None
	}
	if n > max(int) / size_of(Id_Pair) {
		return 0, 0, .Overflow
	}
	pairs, merr := make([]Id_Pair, n, a)
	if merr != nil {
		return 0, 0, .Out_Of_Memory
	}
	defer delete(pairs, a)
	for it, i in items {
		pairs[i] = Id_Pair{it.id, i}
	}
	slice.sort_by(pairs, proc(x, y: Id_Pair) -> bool {
		return x.id < y.id || (x.id == y.id && x.index < y.index)
	})
	best := -1
	for i in 1 ..< n {
		if pairs[i].id == pairs[i - 1].id && (best < 0 || pairs[i].index < best) {
			best = pairs[i].index
		}
	}
	if best >= 0 {
		return 0, items[best].id, .Duplicate_Id
	}
	top := pairs[n - 1].id
	if top == ID_MAX {
		return 0, 0, .Id_Exhausted
	}
	return top + 1, 0, .None
}

@(private)
validate_item :: proc(it: Shape) -> Error {
	validate_kind(it.kind) or_return
	if !rgba_finite(it.stroke) || !opt_rgba_finite(it.fill) || !finite(it.stroke_width) {
		return .Invalid_Data
	}
	return .None
}

// canvas_restore installs the supplied camera and ordered shapes on a fresh
// document. Only .Duplicate_Id gives meaning to duplicate_id.
canvas_restore :: proc(
	c: ^Canvas_Doc,
	id: u64,
	title: string,
	camera: Canvas_Camera,
	items: []Shape,
	allocator := context.allocator,
) -> (
	err: Error,
	duplicate_id: u64,
) {
	ensure(!c.store.ready, "canvas already initialized; call canvas_destroy first")
	next, dup, ierr := check_ids(items, allocator)
	if ierr != .None {
		return ierr, dup
	}
	if !utf8.valid_string(title) {
		return .Invalid_Utf8, 0
	}
	if !camera_finite(camera) {
		return .Invalid_Data, 0
	}
	for it in items {
		if e := validate_item(it); e != .None {
			return e, 0
		}
	}

	n := len(items)
	if n > max(int) / size_of(Shape) {
		return .Overflow, 0
	}
	t, terr := clone_string(title, allocator)
	if terr != .None {
		return terr, 0
	}
	buf: []Shape
	if n > 0 {
		merr: runtime.Allocator_Error
		buf, merr = make([]Shape, n, allocator)
		if merr != nil {
			if len(t) > 0 {
				delete(t, allocator)
			}
			return .Out_Of_Memory, 0
		}
	}
	for it, i in items {
		kind, kerr := clone_kind(it.kind, allocator)
		if kerr != .None {
			for j in 0 ..< i {
				shape_free(&buf[j], allocator)
			}
			if n > 0 {
				delete(buf, allocator)
			}
			if len(t) > 0 {
				delete(t, allocator)
			}
			return kerr, 0
		}
		fill := it.fill
		if !fill.present {
			fill = {}
		}
		buf[i] = Shape{it.id, kind, it.stroke, fill, it.stroke_width}
	}

	c^ = {}
	set_defaults(c, id)
	c.title = t
	c.camera = camera
	c.store.allocator = allocator
	c.store.items = buf
	c.store.count = n
	c.store.next_id = next
	c.store.ready = true
	return .None, 0
}

// canvas_destroy releases everything exactly once and resets the owner. It is
// safe on a zeroed owner.
canvas_destroy :: proc(c: ^Canvas_Doc) {
	s := &c.store
	if !s.ready {
		c^ = {}
		return
	}
	a := s.allocator
	for i in 0 ..< s.count {
		shape_free(&s.items[i], a)
	}
	if len(s.items) > 0 {
		delete(s.items, a)
	}
	for i in 0 ..< s.edit_count {
		edit_release(&s.edits[i], a)
	}
	if len(s.edits) > 0 {
		delete(s.edits, a)
	}
	if len(c.title) > 0 {
		delete(c.title, a)
	}
	c^ = {}
}

// ---------------------------------------------------------------------------
// Queries

// shapes returns the shapes in increasing z-order (a read-only borrow).
shapes :: proc "contextless" (c: ^Canvas_Doc) -> []Shape {
	return c.store.items[:c.store.count]
}

next_shape_id :: proc "contextless" (c: ^Canvas_Doc) -> u64 {
	return c.store.next_id
}

revision :: proc "contextless" (c: ^Canvas_Doc) -> u64 {
	return c.store.revision
}

history_depths :: proc "contextless" (c: ^Canvas_Doc) -> (undo_count, redo_count: int) {
	return c.store.cursor, c.store.edit_count - c.store.cursor
}

// hit_test returns the topmost shape whose box contains pt (zero padding).
hit_test :: proc "contextless" (c: ^Canvas_Doc, pt: Pt) -> Opt(u64) {
	s := &c.store
	for i := s.count - 1; i >= 0; i -= 1 {
		box, ok := bbox(s.items[i].kind)
		if ok && bbox_contains(box, pt, 0) {
			return Opt(u64){true, s.items[i].id}
		}
	}
	return {}
}

// ---------------------------------------------------------------------------
// Edits

// add_shape appends a deep copy of kind with the active color, the supplied
// fill and max(stroke_width, 1). Fails before the ID counter reaches ID_MAX.
add_shape :: proc(c: ^Canvas_Doc, kind: Shape_Kind, fill: Opt(Rgba)) -> (id: u64, err: Error) {
	s := &c.store
	ensure(s.ready, "canvas not initialized")
	if s.next_id == ID_MAX {
		return 0, .Id_Exhausted
	}
	validate_kind(kind) or_return
	if !opt_rgba_finite(fill) || !rgba_finite(c.active_color) || !finite(c.stroke_width) {
		return 0, .Invalid_Data
	}

	// Stage everything fallible off-owner.
	cloned := clone_kind(kind, s.allocator) or_return
	item_stage, item_grown, ierr := stage_items(s)
	if ierr != .None {
		free_kind(cloned, s.allocator)
		return 0, ierr
	}
	edit_stage, edit_grown, eerr := stage_edits(s)
	if eerr != .None {
		abort_stage(item_stage, item_grown, s.allocator)
		free_kind(cloned, s.allocator)
		return 0, eerr
	}

	// Commit: cannot fail.
	commit_items(s, item_stage, item_grown)
	commit_edits(s, edit_stage, edit_grown)
	prune_redo(s)
	id = s.next_id
	f := fill
	if !f.present {
		f = {}
	}
	idx := s.count
	list_insert(s, idx, Shape{id, cloned, c.active_color, f, max(c.stroke_width, f32(1))})
	s.edits[s.cursor] = Edit{kind = .Add, index = idx}
	s.cursor += 1
	s.edit_count = s.cursor
	s.revision += 1
	s.next_id += 1
	return id, .None
}

delete_shape :: proc(c: ^Canvas_Doc, id: u64) -> (changed: bool, err: Error) {
	s := &c.store
	ensure(s.ready, "canvas not initialized")
	idx := -1
	for i in 0 ..< s.count {
		if s.items[i].id == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		return false, .None
	}
	edit_stage, edit_grown := stage_edits(s) or_return

	commit_edits(s, edit_stage, edit_grown)
	prune_redo(s)
	shape := list_remove(s, idx)
	s.edits[s.cursor] = Edit{kind = .Delete, holds = true, index = idx, shape = shape}
	s.cursor += 1
	s.edit_count = s.cursor
	s.revision += 1
	if c.selected_id.present && c.selected_id.value == id {
		c.selected_id = {}
	}
	return true, .None
}

clear :: proc(c: ^Canvas_Doc) -> (changed: bool, err: Error) {
	s := &c.store
	ensure(s.ready, "canvas not initialized")
	if s.count == 0 {
		return false, .None
	}
	edit_stage, edit_grown := stage_edits(s) or_return

	commit_edits(s, edit_stage, edit_grown)
	prune_redo(s)
	s.edits[s.cursor] = Edit{kind = .Clear, items = s.items, count = s.count}
	s.items = nil
	s.count = 0
	s.cursor += 1
	s.edit_count = s.cursor
	s.revision += 1
	c.selected_id = {}
	return true, .None
}

@(private)
swap_list :: proc "contextless" (s: ^Store, e: ^Edit) {
	s.items, e.items = e.items, s.items
	s.count, e.count = e.count, s.count
}

undo :: proc(c: ^Canvas_Doc) -> bool {
	s := &c.store
	index, next, ok := history.seek(s.cursor, s.edit_count, .Undo)
	if !ok {
		return false
	}
	e := &s.edits[index]
	switch e.kind {
	case .Add:
		e.shape = list_remove(s, e.index)
		e.holds = true
	case .Delete:
		list_insert(s, e.index, e.shape)
		e.shape = {}
		e.holds = false
	case .Clear:
		swap_list(s, e)
	}
	s.cursor = next
	s.revision += 1
	return true
}

redo :: proc(c: ^Canvas_Doc) -> bool {
	s := &c.store
	index, next, ok := history.seek(s.cursor, s.edit_count, .Redo)
	if !ok {
		return false
	}
	e := &s.edits[index]
	switch e.kind {
	case .Add:
		list_insert(s, e.index, e.shape)
		e.shape = {}
		e.holds = false
	case .Delete:
		e.shape = list_remove(s, e.index)
		e.holds = true
	case .Clear:
		swap_list(s, e)
	}
	s.cursor = next
	s.revision += 1
	return true
}
