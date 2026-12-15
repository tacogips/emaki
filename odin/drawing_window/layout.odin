#+build darwin
package emaki_drawing_window

// One layout for paint, hit testing, controller bounds and the smoke driver. Pure: the
// layout is a function of the logical content size only. Cells and the canvas use
// half-open intervals [x, x + w) x [y, y + h). Controls flow left to right in a fixed
// order and wrap onto further rows on narrow windows; the remaining positive rectangle
// below the toolbar and status line is the canvas.

import "core:math"
import d "../drawing"
import g "../drawing_input"
import layout "../../vendor/gekko/layout"

WINDOW_WIDTH :: 1100.0
WINDOW_HEIGHT :: 720.0
MIN_CONTENT_W :: 360.0
MIN_CONTENT_H :: 240.0

MARGIN :: 8.0
GAP :: 6.0
CELL_H :: 30.0
STATUS_H :: 24.0
TEXT_PT :: 13.0
MAX_COORD :: 1.0e7

Ctl :: enum u8 {
	Select,
	Pen,
	Rect,
	Ellipse,
	Line,
	Arrow,
	Cyan,
	Green,
	Red,
	Width_Minus,
	Width_Plus,
	Zoom_Minus,
	Zoom_Plus,
	Undo,
	Redo,
	Save,
}

CTL_COUNT :: len(Ctl)

ctl_label :: proc(c: Ctl) -> string {
	switch c {
	case .Select:
		return "Select"
	case .Pen:
		return "Pen"
	case .Rect:
		return "Rect"
	case .Ellipse:
		return "Ellipse"
	case .Line:
		return "Line"
	case .Arrow:
		return "Arrow"
	case .Cyan:
		return "Cyan"
	case .Green:
		return "Green"
	case .Red:
		return "Red"
	case .Width_Minus:
		return "Width -"
	case .Width_Plus:
		return "Width +"
	case .Zoom_Minus:
		return "Zoom -"
	case .Zoom_Plus:
		return "Zoom +"
	case .Undo:
		return "Undo"
	case .Redo:
		return "Redo"
	case .Save:
		return "Save"
	}
	return "?"
}

ctl_cell_width :: proc(c: Ctl) -> f64 {
	switch c {
	case .Select, .Pen, .Rect, .Ellipse, .Line, .Arrow:
		return 56
	case .Cyan, .Green, .Red:
		return 74
	case .Width_Minus, .Width_Plus, .Zoom_Minus, .Zoom_Plus:
		return 68
	case .Undo, .Redo, .Save:
		return 54
	}
	return 0
}

Box :: struct {
	x, y, w, h: f64,
}

box_contains :: proc "contextless" (b: Box, x, y: f64) -> bool {
	return x >= b.x && x < b.x + b.w && y >= b.y && y < b.y + b.h
}

Layout :: struct {
	size:         [2]f64, // logical content size the layout was built for
	cells:        [CTL_COUNT]Box,
	visible:      [CTL_COUNT]bool, // false when the cell cannot fit even alone
	rows:         int,
	status:       Box,
	toolbar_h:    f64, // bottom edge of the status line plus the margin
	canvas:       Box,
	canvas_valid: bool, // positive area
	valid:        bool,
}

finite_pos :: proc "contextless" (v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v) && v > 0 && v <= MAX_COORD
}

// A usable logical content size.
size_ok :: proc "contextless" (w, h: f64) -> bool {
	return finite_pos(w) && finite_pos(h)
}

// Finite pointer coordinates in a bounded range.
point_ok :: proc "contextless" (x, y: f64) -> bool {
	return !math.is_nan(x) && !math.is_inf(x) && !math.is_nan(y) && !math.is_inf(y) && abs(x) <= MAX_COORD && abs(y) <= MAX_COORD
}

// Indices of the fixed Gekko tree (parents precede children).
@(private = "file")
N_ROOT :: 0 // Stretch column assigned the viewport
@(private = "file")
N_BAR :: 1 // inset column holding the toolbar row and the status line
@(private = "file")
N_ROW :: 2 // wrapping toolbar row
@(private = "file")
N_STATUS :: 3
@(private = "file")
N_CANVAS :: 4 // zero basis, grows into the remainder
@(private = "file")
N_FIRST_CELL :: 5
@(private = "file")
N_COUNT :: N_FIRST_CELL + CTL_COUNT

// Exact tick (1/256 point) to logical points.
@(private = "file")
tick_f64 :: proc "contextless" (t: i64) -> f64 {
	return f64(t) / 256
}

layout_compute :: proc(w, h: f64) -> (l: Layout) {
	l.size = {w, h}
	if !size_ok(w, h) {
		return
	}
	// Gekko places the fixed tree below; only the logical size domain, the visibility and
	// the residual extents are decided here, from the raw f64 size.
	nodes: [N_COUNT]layout.Node
	work: [N_COUNT]layout.Work
	results: [N_COUNT]layout.Result

	nodes[N_ROOT] = layout.Node {
		kind   = .Column,
		parent = -1,
		align  = .Stretch,
	}
	nodes[N_BAR] = layout.Node {
		kind   = .Column,
		parent = N_ROOT,
		insets = {MARGIN, MARGIN, MARGIN, MARGIN},
		gap    = GAP,
		align  = .Stretch,
	}
	nodes[N_ROW] = layout.Node {
		kind   = .Row,
		parent = N_BAR,
		gap    = GAP,
		wrap   = true,
		align  = .Start,
	}
	nodes[N_STATUS] = layout.Node {
		kind   = .Leaf,
		parent = N_BAR,
		y      = {mode = .Explicit, explicit_size = STATUS_H},
	}
	nodes[N_CANVAS] = layout.Node {
		kind   = .Leaf,
		parent = N_ROOT,
		grow   = 1,
	}
	for c in Ctl {
		nodes[N_FIRST_CELL + int(c)] = layout.Node {
			kind   = .Leaf,
			parent = N_ROW,
			x      = {mode = .Explicit, explicit_size = ctl_cell_width(c)},
			y      = {mode = .Explicit, explicit_size = CELL_H},
		}
	}

	// Floor before Gekko quantizes; at least one point so tiny positive sizes stay valid.
	view_w := max(1.0, math.floor(w))
	view_h := max(1.0, math.floor(h))
	pub := layout.publication_make(results[:])
	req := layout.Request {
		nodes    = nodes[:],
		viewport = {0, 0, view_w, view_h},
		scale    = 1,
		primary  = .X,
	}
	diag := layout.update(req, work[:], &pub)
	placed := layout.view(pub)
	if diag.code != .None || len(placed) != N_COUNT {
		return Layout{size = {w, h}}
	}

	l.valid = true
	for c in Ctl {
		r := placed[N_FIRST_CELL + int(c)].logical
		cell := Box{tick_f64(r.left), tick_f64(r.top), tick_f64(r.width), tick_f64(r.height)}
		l.cells[c] = cell
		l.visible[c] = cell.x + cell.w <= w
	}
	l.rows = 1 + placed[N_FIRST_CELL + CTL_COUNT - 1].line
	st := placed[N_STATUS].logical
	l.status = Box{tick_f64(st.left), tick_f64(st.top), max(w - 2 * MARGIN, 0), tick_f64(st.height)}
	bar := placed[N_BAR].logical
	l.toolbar_h = tick_f64(bar.top + bar.height)
	cv := placed[N_CANVAS].logical
	canvas_h := h - l.toolbar_h
	l.canvas = Box{tick_f64(cv.left), tick_f64(cv.top), w, max(canvas_h, 0)}
	l.canvas_valid = canvas_h > 0 && w > 0
	return
}

// The control whose half-open cell holds the point, if any.
layout_hit :: proc "contextless" (l: ^Layout, x, y: f64) -> (c: Ctl, ok: bool) {
	if !l.valid {
		return {}, false
	}
	for ctl in Ctl {
		if l.visible[ctl] && box_contains(l.cells[ctl], x, y) {
			return ctl, true
		}
	}
	return {}, false
}

layout_in_canvas :: proc "contextless" (l: ^Layout, x, y: f64) -> bool {
	return l.valid && l.canvas_valid && box_contains(l.canvas, x, y)
}

// Cell center for synthetic clicks. Half-open cells make it strictly inside.
cell_center :: proc "contextless" (b: Box) -> (x, y: f64) {
	return b.x + b.w / 2, b.y + b.h / 2
}

// The controller bounds for the canvas, absent for an empty canvas.
canvas_bounds :: proc "contextless" (l: ^Layout) -> d.Opt(g.Bounds) {
	if !l.valid || !l.canvas_valid {
		return {}
	}
	return {true, g.Bounds{{f32(l.canvas.x), f32(l.canvas.y)}, {f32(l.canvas.w), f32(l.canvas.h)}}}
}

// What a control does, independent of how it is reached.
Ctl_Action :: union {
	g.Set_Tool,
	g.Set_Color,
	g.Toolbar,
	Save_Request,
}

Save_Request :: struct {}

ctl_action :: proc(c: Ctl) -> Ctl_Action {
	switch c {
	case .Select:
		return g.Set_Tool{.Select}
	case .Pen:
		return g.Set_Tool{.Pen}
	case .Rect:
		return g.Set_Tool{.Rect}
	case .Ellipse:
		return g.Set_Tool{.Ellipse}
	case .Line:
		return g.Set_Tool{.Line}
	case .Arrow:
		return g.Set_Tool{.Arrow}
	case .Cyan:
		return g.Set_Color{.Cyan}
	case .Green:
		return g.Set_Color{.Green}
	case .Red:
		return g.Set_Color{.Red}
	case .Width_Minus:
		return g.Toolbar{.Thin}
	case .Width_Plus:
		return g.Toolbar{.Thick}
	case .Zoom_Minus:
		return g.Toolbar{.Zoom_Out}
	case .Zoom_Plus:
		return g.Toolbar{.Zoom_In}
	case .Undo:
		return g.Toolbar{.Undo}
	case .Redo:
		return g.Toolbar{.Redo}
	case .Save:
		return Save_Request{}
	}
	return nil
}

// Whether a control mutates the document or its editing state (blocked in read-only).
ctl_mutating :: proc "contextless" (c: Ctl) -> bool {
	switch c {
	case .Zoom_Minus, .Zoom_Plus:
		return false
	case .Select, .Pen, .Rect, .Ellipse, .Line, .Arrow, .Cyan, .Green, .Red, .Width_Minus, .Width_Plus, .Undo, .Redo, .Save:
		return true
	}
	return true
}

// Facts the toolbar shows. Read from the live document and the host, copied per use.
Facts :: struct {
	tool:        d.Draw_Tool,
	color:       d.Rgba,
	width:       f32,
	zoom:        f32,
	undo_depth:  int,
	redo_depth:  int,
	read_only:   bool,
	demo:        bool,
	dirty:       bool,
	save_ok:     bool, // save authority and not busy
	captured:    bool,
}

Ctl_State :: struct {
	enabled: bool,
	active:  bool,
}

// The controller's swatch colors, computed the same way (run-time f32 division of the byte
// channels) so an active swatch compares bit-exactly with the document's active color.
swatch_rgba :: proc "contextless" (s: g.Swatch) -> d.Rgba {
	ch :: proc "contextless" (v: u8) -> f32 {
		return f32(v) / 255
	}
	switch s {
	case .Cyan:
		return d.Rgba{ch(136), ch(192), ch(208), ch(255)}
	case .Green:
		return d.Rgba{ch(163), ch(190), ch(140), ch(255)}
	case .Red:
		return d.Rgba{ch(191), ch(97), ch(106), ch(255)}
	}
	return {}
}

ctl_swatch :: proc "contextless" (c: Ctl) -> g.Swatch {
	switch c {
	case .Green:
		return .Green
	case .Red:
		return .Red
	case .Select, .Pen, .Rect, .Ellipse, .Line, .Arrow, .Cyan, .Width_Minus, .Width_Plus, .Zoom_Minus, .Zoom_Plus, .Undo, .Redo, .Save:
	}
	return .Cyan
}

swatch_matches :: proc "contextless" (color: d.Rgba, s: g.Swatch) -> bool {
	c := swatch_rgba(s)
	return color[0] == c[0] && color[1] == c[1] && color[2] == c[2]
}

ctl_state :: proc "contextless" (f: Facts, c: Ctl) -> Ctl_State {
	st := Ctl_State {
		enabled = true,
	}
	switch c {
	case .Select:
		st.active = f.tool == .Select
	case .Pen:
		st.active = f.tool == .Pen
	case .Rect:
		st.active = f.tool == .Rect
	case .Ellipse:
		st.active = f.tool == .Ellipse
	case .Line:
		st.active = f.tool == .Line
	case .Arrow:
		st.active = f.tool == .Arrow
	case .Cyan:
		st.active = swatch_matches(f.color, .Cyan)
	case .Green:
		st.active = swatch_matches(f.color, .Green)
	case .Red:
		st.active = swatch_matches(f.color, .Red)
	case .Width_Minus, .Width_Plus, .Zoom_Minus, .Zoom_Plus:
	case .Undo:
		st.enabled = f.undo_depth > 0
	case .Redo:
		st.enabled = f.redo_depth > 0
	case .Save:
		st.enabled = f.save_ok && f.dirty
	}
	if f.read_only && ctl_mutating(c) {
		st.enabled = false
	}
	return st
}
