// Package drawing_input is the interaction logic of the drawing canvas: typed
// commands for toolbar, layout bounds, pointer, focus loss, cancellation and
// read-only mode, converted to edits on a drawing.Canvas_Doc. Port of the
// non-painting parts of crates/emaki-gpui/src/kit/draw_canvas.rs at commit
// 6937479. No paint, window, widget, file or callback code lives here.
//
// Ownership: a Controller binds one live document at stable addresses on one
// serialized event stream. It owns only its point buffer. State.path and the
// Freehand points of a Preview borrow that buffer until the next successful
// mutating dispatch or destroy. See design.md (frozen API, invariants) and
// implementation.md.
//
// Failure: every error preserves the whole pre-state (bounds, token counter,
// both captures, previous point, path pointer and contents, document). Staged
// allocations are the only fallible step and happen before any publication.
package drawing_input

import "base:runtime"
import "core:math"
import d "../drawing"

#assert(size_of(int) == 8, "drawing_input assumes a 64-bit int")

Bounds :: struct {
	origin, size: d.Pt,
}

Set_Bounds :: struct {
	bounds: d.Opt(Bounds),
}

Set_Editable :: struct {
	editable: bool,
}

Set_Tool :: struct {
	tool: d.Draw_Tool,
}

Swatch :: enum u8 {
	Cyan,
	Green,
	Red,
}

Set_Color :: struct {
	color: Swatch,
}

Action :: enum u8 {
	Thin,
	Thick,
	Undo,
	Redo,
	Zoom_Out,
	Zoom_In,
}

Toolbar :: struct {
	action: Action,
}

Button :: enum u8 {
	Left,
	Middle,
}

Down :: struct {
	button:   Button,
	position: d.Pt,
}

Move :: struct {
	capture:  u64,
	position: d.Pt,
}

Up :: struct {
	button:   Button,
	capture:  u64,
	position: d.Pt,
}

Cancel :: struct {}

Focus_Lost :: struct {}

Command :: union {
	Set_Bounds,
	Set_Editable,
	Set_Tool,
	Set_Color,
	Toolbar,
	Down,
	Move,
	Up,
	Cancel,
	Focus_Lost,
}

Event :: enum u8 {
	Changed,
	Redraw,
	Request_Focus,
}

Events :: bit_set[Event;u8]

Result :: struct {
	events:   Events,
	added_id: d.Opt(u64),
	err:      d.Error,
}

Preview :: struct {
	kind:         d.Shape_Kind,
	stroke:       d.Rgba,
	fill:         d.Opt(d.Rgba),
	stroke_width: f32,
}

State :: struct {
	editable:     bool,
	bounds:       d.Opt(Bounds),
	left, middle: u64,
	start:        d.Pt,
	current:      d.Pt,
	path:         []d.Pt,
	previous:     d.Pt,
}

Controller :: struct {
	doc:       ^d.Canvas_Doc,
	allocator: runtime.Allocator,
	counter:   u64, // last issued capture token, never reset
	editable:  bool,
	bounds:    d.Opt(Bounds),
	left:      u64,
	middle:    u64,
	start:     d.Pt,
	current:   d.Pt,
	previous:  d.Pt,
	buf:       []d.Pt, // owned; len is the capacity
	used:      int, // [0, used) is the published Pen path
	ready:     bool,
}

// Implementation constants, not part of the frozen surface. The package tests
// share them; the replay driver declares its own copies.
@(private)
POINT_LIMIT :: max(int) / size_of(d.Pt)
@(private)
INITIAL_CAPACITY :: 8

@(private)
ZOOM_STEP :: f32(0.2)
@(private)
PREVIEW_ALPHA :: f32(0.85)
@(private)
FILL_ALPHA :: f32(0.18)

// ---------------------------------------------------------------------------
// Numeric helpers (drawing keeps its own private)

@(private)
finite :: #force_inline proc "contextless" (x: f32) -> bool {
	return abs(x) <= math.F32_MAX // false for NaN and both infinities
}

@(private)
pt_finite :: #force_inline proc "contextless" (p: d.Pt) -> bool {
	return finite(p.x) && finite(p.y)
}

@(private)
channel :: proc "contextless" (v: u8) -> f32 {
	return f32(v) / 255 // run-time f32 division, as Rust Rgba::from_u8
}

@(private)
swatch_color :: proc "contextless" (s: Swatch) -> d.Rgba {
	switch s {
	case .Cyan:
		return d.Rgba{channel(136), channel(192), channel(208), channel(255)}
	case .Green:
		return d.Rgba{channel(163), channel(190), channel(140), channel(255)}
	case .Red:
		return d.Rgba{channel(191), channel(97), channel(106), channel(255)}
	}
	return {}
}

@(private)
valid_bounds :: proc "contextless" (b: Bounds) -> bool {
	if !pt_finite(b.origin) || !pt_finite(b.size) {
		return false
	}
	if !(b.size.x > 0) || !(b.size.y > 0) {
		return false
	}
	fx := b.origin.x + b.size.x
	fy := b.origin.y + b.size.y
	return finite(fx) && finite(fy) && fx > b.origin.x && fy > b.origin.y
}

@(private)
valid_tool :: #force_inline proc "contextless" (t: d.Draw_Tool) -> bool {
	return u8(t) <= u8(d.Draw_Tool.Arrow)
}

// ---------------------------------------------------------------------------
// Point storage

// next_capacity_in picks the replacement capacity for a buffer of capacity cap
// holding used points that must take one more. Doubling from INITIAL_CAPACITY,
// saturating at limit, refusing with .Overflow when no larger size exists.
@(private)
next_capacity_in :: proc "contextless" (cap, used, limit: int) -> (newcap: int, err: d.Error) {
	if used < 0 || used == max(int) {
		return 0, .Overflow
	}
	need := used + 1
	switch {
	case cap <= 0:
		newcap = min(INITIAL_CAPACITY, limit)
	case cap >= limit:
		return 0, .Overflow
	case cap > limit / 2:
		newcap = limit
	case:
		newcap = cap * 2
	}
	if newcap < need {
		return 0, .Overflow
	}
	return newcap, .None
}

// stage_append writes p after the published prefix without publishing it. It
// either uses spare capacity (staged == nil) or fills a larger replacement.
// Nothing observable changes until commit_append.
@(private)
stage_append :: proc(c: ^Controller, p: d.Pt) -> (candidate, staged: []d.Pt, err: d.Error) {
	if c.used < len(c.buf) {
		c.buf[c.used] = p
		return c.buf[:c.used + 1], nil, .None
	}
	newcap := next_capacity_in(len(c.buf), c.used, POINT_LIMIT) or_return
	nb, merr := make([]d.Pt, newcap, c.allocator)
	if merr != nil {
		return nil, nil, .Out_Of_Memory
	}
	copy(nb, c.buf[:c.used])
	nb[c.used] = p
	return nb[:c.used + 1], nb, .None
}

// adopt installs a staged buffer; the previous one is freed. Cannot fail.
@(private)
adopt :: proc(c: ^Controller, staged: []d.Pt) {
	if staged == nil {
		return
	}
	if len(c.buf) > 0 {
		delete(c.buf, c.allocator)
	}
	c.buf = staged
}

@(private)
commit_append :: proc(c: ^Controller, staged: []d.Pt) {
	adopt(c, staged)
	c.used += 1
}

@(private)
drop_left :: proc "contextless" (c: ^Controller) {
	c.left = 0
	c.start = {}
	c.current = {}
	c.used = 0
}

@(private)
issue_token :: proc "contextless" (c: ^Controller) -> (token: u64, err: d.Error) {
	if c.counter == max(u64) {
		return 0, .Overflow
	}
	return c.counter + 1, .None
}

// ---------------------------------------------------------------------------
// Conversion

@(private)
Convert :: enum u8 {
	Ok,
	No_Bounds,
	Failed,
}

@(private)
convert :: proc "contextless" (c: ^Controller, position: d.Pt) -> (point: d.Pt, status: Convert) {
	if !c.bounds.present {
		return {}, .No_Bounds
	}
	if !pt_finite(position) {
		return {}, .Failed
	}
	o := c.bounds.value.origin
	lx := position.x - o.x
	ly := position.y - o.y
	if !finite(lx) || !finite(ly) {
		return {}, .Failed
	}
	cam := c.doc.camera
	if !finite(cam.zoom) || !(cam.zoom > 0) {
		return {}, .Failed
	}
	w, ok := d.screen_to_world(cam, d.Pt{lx, ly})
	if !ok {
		return {}, .Failed
	}
	return w, .Ok
}

// shape_for applies the Rust gesture_to_shape rules to validated samples.
@(private)
shape_for :: proc "contextless" (tool: d.Draw_Tool, start, end: d.Pt, path: []d.Pt) -> (kind: d.Shape_Kind, ok: bool) {
	switch tool {
	case .Select:
		return nil, false
	case .Pen:
		if len(path) >= 2 {
			return d.Freehand{path}, true
		}
		return nil, false
	case .Rect:
		if start.x != end.x && start.y != end.y {
			return d.Rect{start, end}, true
		}
		return nil, false
	case .Ellipse:
		if start.x != end.x && start.y != end.y {
			return d.Ellipse{start, end}, true
		}
		return nil, false
	case .Line:
		return d.Line{start, end}, true
	case .Arrow:
		return d.Arrow{start, end}, true
	}
	return nil, false
}

// gesture_to_shape returns the shape a finished gesture creates. Invalid
// tool or nonfinite endpoint or path point gives (nil, .Invalid_Data); an
// ordinarily ineligible gesture gives (nil, .None). The Pen shape borrows path.
gesture_to_shape :: proc(tool: d.Draw_Tool, start, end: d.Pt, path: []d.Pt) -> (kind: d.Shape_Kind, err: d.Error) {
	if !valid_tool(tool) || !pt_finite(start) || !pt_finite(end) {
		return nil, .Invalid_Data
	}
	for p in path {
		if !pt_finite(p) {
			return nil, .Invalid_Data
		}
	}
	k, _ := shape_for(tool, start, end, path)
	return k, .None
}

// ---------------------------------------------------------------------------
// Lifetime and queries

// init binds a live document. Pass a zeroed controller. Needs no allocation.
init :: proc(c: ^Controller, doc: ^d.Canvas_Doc, editable: bool, allocator := context.allocator) -> d.Error {
	ensure(c != nil && !c.ready, "controller already bound; call destroy first")
	if doc == nil || d.next_shape_id(doc) == 0 {
		return .Invalid_Data
	}
	if !valid_tool(doc.tool) || !finite(doc.active_color[0]) || !finite(doc.active_color[1]) ||
	   !finite(doc.active_color[2]) || !finite(doc.active_color[3]) || !finite(doc.stroke_width) {
		return .Invalid_Data
	}
	cam := doc.camera
	if !finite(cam.pan_x) || !finite(cam.pan_y) || !finite(cam.zoom) || !(cam.zoom > 0) {
		return .Invalid_Data
	}
	c^ = {}
	c.doc = doc
	c.allocator = allocator
	c.editable = editable
	c.ready = true
	return .None
}

// destroy releases controller storage only and resets to zero. Repeatable.
destroy :: proc(c: ^Controller) {
	if c == nil {
		return
	}
	if c.ready && len(c.buf) > 0 {
		delete(c.buf, c.allocator)
	}
	c^ = {}
}

state :: proc "contextless" (c: ^Controller) -> (s: State) {
	if c == nil || !c.ready {
		return {}
	}
	s.editable = c.editable
	s.bounds = c.bounds
	s.left = c.left
	s.middle = c.middle
	s.start = c.start
	s.current = c.current
	s.previous = c.previous
	if c.left != 0 && c.used > 0 {
		s.path = c.buf[:c.used]
	}
	return s
}

world :: proc "contextless" (c: ^Controller, position: d.Pt) -> (point: d.Pt, ok: bool) {
	if c == nil || !c.ready {
		return {}, false
	}
	p, st := convert(c, position)
	if st != .Ok {
		return {}, false
	}
	return p, true
}

preview :: proc "contextless" (c: ^Controller) -> (value: Preview, ok: bool) {
	if c == nil || !c.ready || c.left == 0 {
		return {}, false
	}
	kind, eligible := shape_for(c.doc.tool, c.start, c.current, c.buf[:c.used])
	if !eligible {
		return {}, false
	}
	col := c.doc.active_color
	return Preview{kind, d.Rgba{col[0], col[1], col[2], PREVIEW_ALPHA}, {}, c.doc.stroke_width}, true
}

// ---------------------------------------------------------------------------
// Dispatch

@(private)
invalid :: proc "contextless" () -> Result {
	return Result{err = .Invalid_Data}
}

@(private)
REDRAW :: Events{.Redraw}

dispatch :: proc(c: ^Controller, cmd: Command) -> Result {
	if c == nil || !c.ready {
		return invalid()
	}
	switch v in cmd {
	case nil:
		return invalid()
	case Set_Bounds:
		return do_bounds(c, v)
	case Set_Editable:
		return do_editable(c, v)
	case Set_Tool:
		return do_tool(c, v)
	case Set_Color:
		return do_color(c, v)
	case Toolbar:
		return do_toolbar(c, v)
	case Down:
		return do_down(c, v)
	case Move:
		return do_move(c, v)
	case Up:
		return do_up(c, v)
	case Cancel, Focus_Lost:
		return do_cancel(c)
	}
	return invalid()
}

@(private)
do_bounds :: proc(c: ^Controller, v: Set_Bounds) -> Result {
	if v.bounds.present {
		if !valid_bounds(v.bounds.value) {
			return invalid()
		}
		c.bounds = v.bounds
	} else {
		c.bounds = {}
	}
	return {}
}

@(private)
do_editable :: proc(c: ^Controller, v: Set_Editable) -> Result {
	if c.editable == v.editable {
		return {}
	}
	c.editable = v.editable
	if !v.editable {
		drop_left(c)
	}
	return Result{events = REDRAW}
}

@(private)
do_cancel :: proc(c: ^Controller) -> Result {
	was_left := c.left != 0
	drop_left(c)
	c.middle = 0
	c.previous = {}
	if was_left {
		return Result{events = REDRAW}
	}
	return {}
}

@(private)
do_tool :: proc(c: ^Controller, v: Set_Tool) -> Result {
	if !valid_tool(v.tool) {
		return invalid()
	}
	if !c.editable {
		return {}
	}
	if c.doc.tool != v.tool {
		drop_left(c)
		c.doc.tool = v.tool
	}
	return Result{events = REDRAW}
}

@(private)
do_color :: proc(c: ^Controller, v: Set_Color) -> Result {
	if u8(v.color) > u8(Swatch.Red) {
		return invalid()
	}
	if !c.editable {
		return {}
	}
	c.doc.active_color = swatch_color(v.color)
	return Result{events = REDRAW}
}

@(private)
do_toolbar :: proc(c: ^Controller, v: Toolbar) -> Result {
	if u8(v.action) > u8(Action.Zoom_In) {
		return invalid()
	}
	switch v.action {
	case .Zoom_Out, .Zoom_In:
		delta := ZOOM_STEP if v.action == .Zoom_In else -ZOOM_STEP
		next := c.doc.camera.zoom + delta
		if d.set_zoom(&c.doc.camera, next) != .None {
			return invalid()
		}
		return Result{events = REDRAW}
	case .Thin, .Thick, .Undo, .Redo:
	}
	if !c.editable {
		return {}
	}
	switch v.action {
	case .Thin:
		c.doc.stroke_width = clamp(c.doc.stroke_width + -1, f32(1), f32(20))
		return Result{events = REDRAW}
	case .Thick:
		c.doc.stroke_width = clamp(c.doc.stroke_width + 1, f32(1), f32(20))
		return Result{events = REDRAW}
	case .Undo, .Redo:
		drop_left(c)
		moved := d.undo(c.doc) if v.action == .Undo else d.redo(c.doc)
		if moved {
			return Result{events = {.Changed, .Redraw}}
		}
		return Result{events = REDRAW}
	case .Zoom_Out, .Zoom_In:
	}
	return {}
}

@(private)
do_down :: proc(c: ^Controller, v: Down) -> Result {
	if u8(v.button) > u8(Button.Middle) || !pt_finite(v.position) {
		return invalid()
	}
	switch v.button {
	case .Middle:
		if c.middle != 0 {
			return {}
		}
		token, terr := issue_token(c)
		if terr != .None {
			return Result{err = terr}
		}
		c.counter = token
		c.middle = token
		c.previous = v.position
		return {}
	case .Left:
		focus := Events{.Request_Focus}
		if !c.editable || c.left != 0 || !c.bounds.present {
			return Result{events = focus}
		}
		p, st := convert(c, v.position)
		if st != .Ok {
			return invalid()
		}
		tool := c.doc.tool
		if tool == .Select {
			c.doc.selected_id = d.hit_test(c.doc, p)
			return Result{events = focus + REDRAW}
		}
		token, terr := issue_token(c)
		if terr != .None {
			return Result{err = terr}
		}
		staged: []d.Pt
		if tool == .Pen {
			err: d.Error
			_, staged, err = stage_append(c, p) // used is 0 while left is idle
			if err != .None {
				return Result{err = err}
			}
		}
		// Commit: cannot fail.
		if tool == .Pen {
			commit_append(c, staged)
		}
		c.counter = token
		c.left = token
		c.start = p
		c.current = p
		return Result{events = focus + REDRAW}
	}
	return invalid()
}

@(private)
do_move :: proc(c: ^Controller, v: Move) -> Result {
	if !pt_finite(v.position) {
		return invalid()
	}
	if c.middle != 0 {
		if v.capture != c.middle {
			return {}
		}
		return pan(c, v.position)
	}
	if c.left == 0 || v.capture != c.left || !c.bounds.present {
		return {}
	}
	p, st := convert(c, v.position)
	if st != .Ok {
		return invalid()
	}
	if c.doc.tool == .Pen {
		_, staged, err := stage_append(c, p)
		if err != .None {
			return Result{err = err}
		}
		commit_append(c, staged)
	}
	c.current = p
	return Result{events = REDRAW}
}

// pan stages both axes before assigning either.
@(private)
pan :: proc(c: ^Controller, position: d.Pt) -> Result {
	zoom := c.doc.camera.zoom
	if !finite(zoom) || !(zoom > 0) {
		return invalid()
	}
	dx := position.x - c.previous.x
	dy := position.y - c.previous.y
	if !finite(dx) || !finite(dy) {
		return invalid()
	}
	qx := dx / zoom
	qy := dy / zoom
	if !finite(qx) || !finite(qy) {
		return invalid()
	}
	nx := c.doc.camera.pan_x - qx
	ny := c.doc.camera.pan_y - qy
	if !finite(nx) || !finite(ny) {
		return invalid()
	}
	c.doc.camera.pan_x = nx
	c.doc.camera.pan_y = ny
	c.previous = position
	return Result{events = REDRAW}
}

@(private)
do_up :: proc(c: ^Controller, v: Up) -> Result {
	if u8(v.button) > u8(Button.Middle) || !pt_finite(v.position) {
		return invalid()
	}
	if v.capture == 0 {
		return {}
	}
	if v.button == .Middle {
		if v.capture == c.middle {
			c.middle = 0
			c.previous = {}
		}
		return {}
	}
	if v.capture != c.left {
		return {}
	}
	if !c.editable {
		drop_left(c)
		return Result{events = REDRAW}
	}
	end := c.current
	if c.bounds.present {
		p, st := convert(c, v.position)
		if st != .Ok {
			return invalid()
		}
		end = p
	}
	tool := c.doc.tool
	candidate := c.buf[:c.used]
	staged: []d.Pt
	if tool == .Pen && c.used > 0 && c.buf[c.used - 1] != end {
		err: d.Error
		candidate, staged, err = stage_append(c, end)
		if err != .None {
			return Result{err = err}
		}
	}
	kind, eligible := shape_for(tool, c.start, end, candidate)
	if !eligible {
		if staged != nil {
			delete(staged, c.allocator)
		}
		drop_left(c)
		return Result{events = REDRAW}
	}
	fill: d.Opt(d.Rgba)
	_, is_rect := kind.(d.Rect)
	_, is_ellipse := kind.(d.Ellipse)
	if is_rect || is_ellipse {
		col := c.doc.active_color
		fill = {true, d.Rgba{col[0], col[1], col[2], FILL_ALPHA}}
	}
	id, aerr := d.add_shape(c.doc, kind, fill)
	if aerr != .None {
		if staged != nil {
			delete(staged, c.allocator)
		}
		return Result{err = aerr}
	}
	adopt(c, staged)
	drop_left(c)
	return Result{events = {.Changed, .Redraw}, added_id = {true, id}}
}
