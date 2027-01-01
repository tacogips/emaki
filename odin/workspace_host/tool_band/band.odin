#+build darwin
// The tool band above a canvas pane: fixed-height cells that flow left to right and wrap,
// placed by the wrapping row of Gekko. Pure; the caller measures the labels.
package workspace_tool_band

import controls "../../controls"
import "core:math"
import layout "../../../vendor/gekko/layout"
import dec "../decision"

MAX_TOOLS :: 64
CELL_H :: controls.COMPACT_TOOL_H
GAP :: controls.COMPACT_GAP
CANVAS_MIN_H :: 120.0

@(private = "file")
N_ROOT :: 0
@(private = "file")
N_ROW :: 1
@(private = "file")
N_FIRST_CELL :: 2
@(private = "file")
N_MAX :: N_FIRST_CELL + MAX_TOOLS

// Places one cell per width inside a band of width `w`, in a body of height `h`, and
// returns the band height. Cells are relative to the band. Returns 0, with zero cells,
// when the size is not positive, there are too many cells, or the canvas below would get
// less than CANVAS_MIN_H. A cell that does not fit the band alone is zero.
layout_band :: proc(widths: []f64, w, h: f64, cells: []dec.Rect) -> (height: f64) {
	for &cell in cells {
		cell = {}
	}
	n := len(widths)
	// `!(x > 0)` also refuses NaN.
	if n == 0 || n > MAX_TOOLS || len(cells) < n || !(w > 0) || !(h > 0) || math.is_inf(w) || math.is_inf(h) {
		return 0
	}
	nodes: [N_MAX]layout.Node
	work: [N_MAX]layout.Work
	results: [N_MAX]layout.Result
	count := N_FIRST_CELL + n
	nodes[N_ROOT] = {kind = .Column, parent = -1, align = .Stretch}
	nodes[N_ROW] = {kind = .Row, parent = N_ROOT, insets = {controls.EDGE, GAP, controls.EDGE, GAP}, gap = GAP, wrap = true, align = .Start}
	for width, i in widths {
		nodes[N_FIRST_CELL + i] = {
			kind = .Leaf,
			parent = N_ROW,
			x = {mode = .Explicit, explicit_size = width},
			y = {mode = .Explicit, explicit_size = CELL_H},
		}
	}
	pub := layout.publication_make(results[:count])
	req := layout.Request{nodes = nodes[:count], viewport = {0, 0, max(1.0, math.floor(w)), max(1.0, math.floor(h))}, scale = 1, primary = .X}
	diag := layout.update(req, work[:count], &pub)
	placed := layout.view(pub)
	if diag.code != .None || len(placed) != count {
		return 0
	}
	// Gekko places in exact ticks of 1/256 point.
	tick :: proc "contextless" (t: i64) -> f64 {
		return f64(t) / 256
	}
	row := placed[N_ROW].logical
	height = tick(row.top + row.height)
	if h - height < CANVAS_MIN_H {
		return 0
	}
	for i in 0 ..< n {
		r := placed[N_FIRST_CELL + i].logical
		cell := dec.Rect{tick(r.left), tick(r.top), tick(r.width), tick(r.height)}
		if cell.x + cell.w <= w - controls.EDGE {
			cells[i] = cell
		}
	}
	return height
}
