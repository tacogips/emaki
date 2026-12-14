#+build darwin
package emaki_diagram_view

import "core:math"
import dg "../diagram"
import paths "../../vendor/gekko/paths"

// World to logical target projection. The camera scale is applied here exactly once; world
// widths, dashes, phases and font sizes are multiplied by `zoom` exactly once by callers.
Projection :: struct {
	origin: [2]f64,
	camera: dg.Diagram_Camera,
	zoom:   f64,
}

project :: proc(pj: ^Projection, wx, wy: f64) -> paths.Point {
	sx, sy := dg.camera_world_to_screen_f64(pj.camera, wx, wy)
	return paths.Point{pj.origin.x + sx, pj.origin.y + sy}
}

// Command conversion state. `cmds` is reused between paths. Every command is counted
// against `limit` before it is appended.
Conv :: struct {
	cmds:      [dynamic]paths.Command,
	have_move: bool,
	segments:  int, // drawing commands since reset
	expanded:  int, // all commands of this preparation
	limit:     int,
	arc_limit: int,
	max_scale: f64, // device pixels per logical point, larger axis
	err:       Error,
}

conv_reset :: proc(c: ^Conv) {
	clear(&c.cmds)
	c.have_move = false
	c.segments = 0
}

@(private)
pt_finite :: proc(x, y: f64) -> bool {
	return dg.is_finite(x) && dg.is_finite(y)
}

@(private)
conv_push :: proc(c: ^Conv, cmd: paths.Command) {
	if c.err != .None {return}
	if c.expanded >= c.limit {
		c.err = .Limit
		return
	}
	if _, aerr := append(&c.cmds, cmd); aerr != nil {
		c.err = .Allocation
		return
	}
	c.expanded += 1
}

conv_move :: proc(c: ^Conv, p: paths.Point) {
	if !pt_finite(p.x, p.y) {
		c.err = .Bad_Input
		return
	}
	c.have_move = true
	cmd: paths.Command
	cmd.verb = .Move
	cmd.p[0] = p
	conv_push(c, cmd)
}

conv_line :: proc(c: ^Conv, p: paths.Point) {
	if !pt_finite(p.x, p.y) {
		c.err = .Bad_Input
		return
	}
	if !c.have_move {return}
	cmd: paths.Command
	cmd.verb = .Line
	cmd.p[0] = p
	conv_push(c, cmd)
	c.segments += 1
}

conv_quad :: proc(c: ^Conv, ctrl, p: paths.Point) {
	if !pt_finite(ctrl.x, ctrl.y) || !pt_finite(p.x, p.y) {
		c.err = .Bad_Input
		return
	}
	if !c.have_move {return}
	cmd: paths.Command
	cmd.verb = .Quadratic
	cmd.p[0] = ctrl
	cmd.p[1] = p
	conv_push(c, cmd)
	c.segments += 1
}

conv_cubic :: proc(c: ^Conv, c1, c2, p: paths.Point) {
	if !pt_finite(c1.x, c1.y) || !pt_finite(c2.x, c2.y) || !pt_finite(p.x, p.y) {
		c.err = .Bad_Input
		return
	}
	if !c.have_move {return}
	cmd: paths.Command
	cmd.verb = .Cubic
	cmd.p[0] = c1
	cmd.p[1] = c2
	cmd.p[2] = p
	conv_push(c, cmd)
	c.segments += 1
}

conv_close :: proc(c: ^Conv) {
	if !c.have_move {return}
	cmd: paths.Command
	cmd.verb = .Close
	conv_push(c, cmd)
}

// Number of chords of an arc: step d <= pi/2 and R d^2 / 8 <= 1/16 physical pixel (the
// interpolation error bound of a chord), covering the whole sweep. Returns false when the
// count exceeds `limit` or an input is not usable.
arc_chord_count :: proc(radii: [2]f64, sweep, zoom, max_scale: f64, limit: int) -> (n: int, ok: bool) {
	r := max(radii.x, radii.y) * zoom * max_scale
	if !dg.is_finite(r) || !dg.is_finite(sweep) {return 0, false}
	step := math.PI / 2.0
	if r > 0 {step = min(step, math.sqrt(0.5 / r))}
	nf := math.ceil(abs(sweep) / step)
	if !(nf >= 1) {nf = 1}
	if nf > f64(limit) {return 0, false}
	return int(nf), true
}

// Converts one evaluated local path. Controls and endpoints are mapped by `element_world`
// (reflect around the center, then rotate) before projection, so the curves keep their
// exact degree. Arcs become chords of the LOCAL ellipse, then are transformed; the final
// endpoint of the evaluated command is preserved.
conv_local :: proc(c: ^Conv, pj: ^Projection, el: ^dg.Element, cmds: []dg.Eval_Cmd) {
	tp :: proc(proj: ^Projection, elem: ^dg.Element, q: [2]f64) -> paths.Point {
		wx, wy := dg.element_world(elem, q.x, q.y)
		return project(proj, wx, wy)
	}
	for cmd in cmds {
		if c.err != .None {return}
		switch cmd.kind {
		case .Move_To:
			conv_move(c, tp(pj, el, cmd.p))
		case .Line_To:
			conv_line(c, tp(pj, el, cmd.p))
		case .Quad_To:
			conv_quad(c, tp(pj, el, cmd.c1), tp(pj, el, cmd.p))
		case .Cubic_To:
			conv_cubic(c, tp(pj, el, cmd.c1), tp(pj, el, cmd.c2), tp(pj, el, cmd.p))
		case .Arc_To:
			if !pt_finite(cmd.radii.x, cmd.radii.y) || !pt_finite(cmd.center.x, cmd.center.y) ||
			   !dg.is_finite(cmd.start_rad) || !dg.is_finite(cmd.sweep_rad) || !pt_finite(cmd.p.x, cmd.p.y) {
				c.err = .Bad_Input
				return
			}
			if !(cmd.radii.x > 0) || !(cmd.radii.y > 0) || cmd.sweep_rad == 0 {continue}
			n, ok := arc_chord_count(cmd.radii, cmd.sweep_rad, pj.zoom, c.max_scale, c.arc_limit)
			if !ok {
				c.err = .Limit
				return
			}
			for i in 1 ..= n {
				p: [2]f64
				if i == n {
					p = cmd.p
				} else {
					a := cmd.start_rad + cmd.sweep_rad * f64(i) / f64(n)
					p = {cmd.center.x + cmd.radii.x * math.cos(a), cmd.center.y + cmd.radii.y * math.sin(a)}
				}
				conv_line(c, tp(pj, el, p))
				if c.err != .None {return}
			}
		case .Close:
			conv_close(c)
		}
	}
}

// Already-world commands (arrowheads). Never contains arcs.
conv_world :: proc(c: ^Conv, pj: ^Projection, cmds: []dg.Eval_Cmd) {
	for cmd in cmds {
		if c.err != .None {return}
		switch cmd.kind {
		case .Move_To:
			conv_move(c, project(pj, cmd.p.x, cmd.p.y))
		case .Line_To:
			conv_line(c, project(pj, cmd.p.x, cmd.p.y))
		case .Quad_To:
			conv_quad(c, project(pj, cmd.c1.x, cmd.c1.y), project(pj, cmd.p.x, cmd.p.y))
		case .Cubic_To:
			conv_cubic(c, project(pj, cmd.c1.x, cmd.c1.y), project(pj, cmd.c2.x, cmd.c2.y), project(pj, cmd.p.x, cmd.p.y))
		case .Arc_To:
			c.err = .Bad_Input
			return
		case .Close:
			conv_close(c)
		}
	}
}

// Move to the first point, lines to the others, optionally closed.
conv_polyline :: proc(c: ^Conv, pts: []paths.Point, close: bool) {
	for p, i in pts {
		if c.err != .None {return}
		if i == 0 {
			conv_move(c, p)
		} else {
			conv_line(c, p)
		}
	}
	if close {conv_close(c)}
}
