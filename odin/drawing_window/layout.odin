#+build darwin
package emaki_drawing_window

// One layout for paint, hit testing, controller bounds and the smoke driver. Pure: the
// layout is a function of the logical content size only. Cells and the canvas use
// half-open intervals [x, x + w) x [y, y + h). Controls flow left to right in a fixed
// order and wrap onto further rows on narrow windows; the remaining positive rectangle
// below the toolbar and status line is the canvas.

import controls "../controls"
import "core:math"
import d "../drawing"
import g "../drawing_input"
import tools "../drawing_tools"
import layout "../../vendor/gekko/layout"

WINDOW_WIDTH :: 1100.0
WINDOW_HEIGHT :: 720.0
MIN_CONTENT_W :: 360.0
MIN_CONTENT_H :: 240.0

MARGIN :: controls.EDGE
GAP :: controls.STANDARD_GAP
CELL_H :: controls.DRAWING_TOOL_H
STATUS_H :: controls.COMPACT_ROW_H
TEXT_PT :: 13.0
MAX_COORD :: 1.0e7

// The controls, their actions and states are shared with the workspace Draw pane.
Ctl :: tools.Ctl
CTL_COUNT :: tools.CTL_COUNT
ctl_label :: tools.ctl_label
ctl_cell_width :: tools.ctl_cell_width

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

ctl_min_widths :: proc() -> (widths: [CTL_COUNT]f64) {
	for c in Ctl do widths[int(c)] = ctl_cell_width(c)
	return
}

layout_compute :: proc(w, h: f64) -> Layout {
	return layout_compute_widths(w, h, ctl_min_widths())
}

layout_compute_widths :: proc(w, h: f64, widths: [CTL_COUNT]f64) -> (l: Layout) {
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
			x      = {mode = .Explicit, explicit_size = widths[int(c)]},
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

Ctl_Action :: tools.Ctl_Action
Save_Request :: tools.Save_Request
ctl_action :: tools.ctl_action
ctl_mutating :: tools.ctl_mutating
Facts :: tools.Facts
Ctl_State :: tools.Ctl_State
swatch_rgba :: tools.swatch_rgba
ctl_swatch :: tools.ctl_swatch
swatch_matches :: tools.swatch_matches
ctl_state :: tools.ctl_state
