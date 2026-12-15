package bento_interaction

// Vector icon geometry as plain primitives. The 16 IconKind icons of icon_button.rs and the
// five icons of bento_icons.rs are generated here once, in logical points, from archived
// source vertices. The painter lowers primitives to instanced capsules, discs and arcs; the
// geometry itself has no Metal dependency and is tested headlessly.

import "core:math"
import bg "../../bento_grid"

Rect :: bg.Rect

// Icon names the 16 icon_button.rs kinds, then the five bento_icons.rs vectors.
// Declaration order is part of the public contract (the archived IconKind order).
Icon :: enum u8 {
	None,
	Open_Pdf,
	Open_Images,
	Back,
	Forward,
	Pdf_View,
	Canvas_View,
	Run_Ocr,
	Menu,
	Settings,
	Toc,
	Search,
	Chat,
	History,
	Pin,
	Close,
	Library,
	// bento_icons.rs
	Settings_Gear,
	Close_X,
	Refresh,
	Sliders,
	Warning_Triangle,
}

ICON_KIND_COUNT :: 16
ICON_ALL_COUNT :: 21

// icon_is_valid is false for None and out-of-range values.
icon_is_valid :: proc(i: Icon) -> bool {
	return i >= .Open_Pdf && i <= .Warning_Triangle
}

// icon_default_size is the size the archive renders the icon at when the caller does not
// choose one: 15 for the 28 square icon button, 16 or 15 for the bento_icons.rs vectors.
icon_default_size :: proc(i: Icon) -> f32 {
	#partial switch i {
	case .Settings_Gear, .Refresh:
		return 16
	case .Close_X, .Sliders, .Warning_Triangle:
		return 15
	}
	return 15
}

Prim_Kind :: enum u8 {
	Line, // stroked segment p0..p1 with `width`
	Disc, // filled disc at p0 with radius r
	Arc, // stroked arc of radius r around p0 from `start` sweeping `sweep` radians
}

Prim :: struct {
	kind:        Prim_Kind,
	p0, p1:      [2]f32,
	r:           f32,
	width:       f32,
	start:       f32,
	sweep:       f32,
}

MAX_ICON_PRIMS :: 96

// Prim_Sink is a bounded output. Exceeding the capacity latches `overflow`; callers treat
// an overflowing sink as a failure (nothing is dropped silently).
Prim_Sink :: struct {
	out:      []Prim,
	n:        int,
	overflow: bool,
}

sink_push :: proc(s: ^Prim_Sink, p: Prim) {
	if s.n >= len(s.out) {
		s.overflow = true
		return
	}
	s.out[s.n] = p
	s.n += 1
}

// Pen reproduces CanvasPen of icon_button.rs.
@(private)
Pen :: struct {
	ox, oy, scale: f32,
	sink:          ^Prim_Sink,
}

@(private)
pen_pt :: proc(p: ^Pen, x, y: f32) -> [2]f32 {
	return {p.ox + x * p.scale, p.oy + y * p.scale}
}

@(private)
pen_width :: proc(p: ^Pen, w: f32) -> f32 {
	return max(w * p.scale, 1.0)
}

@(private)
pen_poly :: proc(p: ^Pen, xy: []f32, width: f32, closed: bool) {
	n := len(xy) / 2
	if n < 1 {
		return
	}
	w := pen_width(p, width)
	prev := pen_pt(p, xy[0], xy[1])
	first := prev
	for i in 1 ..< n {
		cur := pen_pt(p, xy[2 * i], xy[2 * i + 1])
		sink_push(p.sink, Prim{kind = .Line, p0 = prev, p1 = cur, width = w})
		prev = cur
	}
	if closed && n >= 1 {
		sink_push(p.sink, Prim{kind = .Line, p0 = prev, p1 = first, width = w})
	}
}

@(private)
pen_line :: proc(p: ^Pen, x1, y1, x2, y2, width: f32) {
	xy := [4]f32{x1, y1, x2, y2}
	pen_poly(p, xy[:], width, false)
}

@(private)
pen_rect :: proc(p: ^Pen, x, y, w, h, width: f32) {
	xy := [8]f32{x, y, x + w, y, x + w, y + h, x, y + h}
	pen_poly(p, xy[:], width, true)
}

// CIRCLE_SEGMENTS is the archived 18-gon.
CIRCLE_SEGMENTS :: 18

@(private)
pen_circle :: proc(p: ^Pen, cx, cy, r, width: f32, filled: bool) {
	if filled {
		sink_push(p.sink, Prim{kind = .Disc, p0 = pen_pt(p, cx, cy), r = r * p.scale})
		return
	}
	xy: [CIRCLE_SEGMENTS * 2]f32
	for i in 0 ..< CIRCLE_SEGMENTS {
		a := (f32(i) / f32(CIRCLE_SEGMENTS)) * math.TAU
		xy[2 * i] = cx + r * math.cos(a)
		xy[2 * i + 1] = cy + r * math.sin(a)
	}
	pen_poly(p, xy[:], width, true)
}

// icon_prims lowers one of the 16 IconKind icons into `bounds`. The shorter side is
// centered in the bounds and every coordinate scales from 16. Stroke widths are clamped to
// at least one logical point. Empty or invalid bounds emit nothing (ok is still true).
// ok is false for an unknown icon, a non-finite rectangle or sink overflow.
icon_prims :: proc(icon: Icon, bounds: Rect, sink: ^Prim_Sink) -> (ok: bool) {
	if !icon_is_valid(icon) || sink == nil {
		return false
	}
	if !finite_f(bounds.x) || !finite_f(bounds.y) || !finite_f(bounds.w) || !finite_f(bounds.h) {
		return false
	}
	w, h := bounds.w, bounds.h
	side := min(w, h)
	if side <= 0 {
		return true
	}
	if icon >= .Settings_Gear {
		return bento_icon_prims(icon, bounds, sink)
	}
	pen := Pen {
		ox    = bounds.x + (w - side) * 0.5,
		oy    = bounds.y + (h - side) * 0.5,
		scale = side / 16.0,
		sink  = sink,
	}
	p := &pen
	s: f32 = 1.45
	#partial switch icon {
	case .Open_Pdf:
		a := [10]f32{3.0, 2.0, 10.0, 2.0, 13.0, 5.0, 13.0, 14.0, 3.0, 14.0}
		pen_poly(p, a[:], s, true)
		b := [6]f32{10.0, 2.0, 10.0, 5.0, 13.0, 5.0}
		pen_poly(p, b[:], 1.2, false)
		pen_line(p, 5.5, 8.5, 10.5, 8.5, 1.2)
		pen_line(p, 5.5, 11.0, 9.0, 11.0, 1.2)
	case .Open_Images:
		pen_rect(p, 2.0, 3.0, 12.0, 10.0, s)
		pen_circle(p, 5.5, 6.2, 1.1, 1.0, true)
		a := [10]f32{2.5, 11.8, 6.0, 8.4, 8.8, 10.6, 11.0, 8.6, 13.5, 11.8}
		pen_poly(p, a[:], 1.25, false)
	case .Back:
		a := [6]f32{10.5, 3.5, 5.5, 8.0, 10.5, 12.5}
		pen_poly(p, a[:], 1.7, false)
	case .Forward:
		a := [6]f32{5.5, 3.5, 10.5, 8.0, 5.5, 12.5}
		pen_poly(p, a[:], 1.7, false)
	case .Pdf_View:
		pen_rect(p, 3.0, 2.2, 10.0, 11.6, s)
		pen_line(p, 5.5, 5.5, 10.5, 5.5, 1.2)
		pen_line(p, 5.5, 8.0, 10.5, 8.0, 1.2)
		pen_line(p, 5.5, 10.5, 8.5, 10.5, 1.2)
	case .Canvas_View:
		pen_circle(p, 3.8, 4.2, 1.6, 1.3, false)
		pen_circle(p, 12.2, 4.2, 1.6, 1.3, false)
		pen_circle(p, 8.0, 12.2, 1.6, 1.3, false)
		pen_line(p, 5.5, 4.2, 10.5, 4.2, 1.25)
		pen_line(p, 4.7, 5.6, 7.1, 10.7, 1.25)
		pen_line(p, 11.3, 5.6, 8.9, 10.7, 1.25)
	case .Run_Ocr:
		a := [6]f32{2.5, 5.5, 2.5, 2.5, 5.5, 2.5}
		pen_poly(p, a[:], s, false)
		b := [6]f32{10.5, 2.5, 13.5, 2.5, 13.5, 5.5}
		pen_poly(p, b[:], s, false)
		c := [6]f32{2.5, 10.5, 2.5, 13.5, 5.5, 13.5}
		pen_poly(p, c[:], s, false)
		d := [6]f32{10.5, 13.5, 13.5, 13.5, 13.5, 10.5}
		pen_poly(p, d[:], s, false)
		pen_line(p, 4.2, 8.0, 11.8, 8.0, 1.35)
	case .Menu:
		pen_line(p, 2.5, 4.0, 13.5, 4.0, 1.6)
		pen_line(p, 2.5, 8.0, 13.5, 8.0, 1.6)
		pen_line(p, 2.5, 12.0, 13.5, 12.0, 1.6)
	case .Settings:
		pen_circle(p, 8.0, 8.0, 2.1, 1.3, false)
		pen_circle(p, 8.0, 8.0, 4.5, 1.4, false)
		for i in 0 ..< 8 {
			a := (f32(i) / 8.0) * math.TAU
			c, sn := math.cos(a), math.sin(a)
			pen_line(p, 8.0 + 4.4 * c, 8.0 + 4.4 * sn, 8.0 + 6.5 * c, 8.0 + 6.5 * sn, 1.5)
		}
	case .Toc:
		pen_circle(p, 3.2, 4.0, 0.95, 1.0, true)
		pen_circle(p, 3.2, 8.0, 0.95, 1.0, true)
		pen_circle(p, 3.2, 12.0, 0.95, 1.0, true)
		pen_line(p, 6.0, 4.0, 13.5, 4.0, 1.4)
		pen_line(p, 6.0, 8.0, 13.5, 8.0, 1.4)
		pen_line(p, 6.0, 12.0, 11.5, 12.0, 1.4)
	case .Search:
		pen_circle(p, 6.8, 6.8, 3.9, s, false)
		pen_line(p, 9.8, 9.8, 13.5, 13.5, 1.7)
	case .Chat:
		b := [14]f32{2.5, 3.0, 13.5, 3.0, 13.5, 10.4, 7.6, 10.4, 4.4, 13.2, 4.8, 10.4, 2.5, 10.4}
		pen_poly(p, b[:], s, true)
		pen_line(p, 5.0, 5.8, 11.0, 5.8, 1.15)
		pen_line(p, 5.0, 8.0, 9.2, 8.0, 1.15)
	case .History:
		pen_circle(p, 8.0, 8.0, 5.4, s, false)
		a := [6]f32{8.0, 4.8, 8.0, 8.0, 10.8, 9.6}
		pen_poly(p, a[:], 1.45, false)
	case .Pin:
		hh := [12]f32{5.5, 2.5, 10.5, 2.5, 9.8, 7.2, 11.8, 9.2, 4.2, 9.2, 6.2, 7.2}
		pen_poly(p, hh[:], 1.35, true)
		pen_line(p, 8.0, 9.2, 8.0, 14.0, 1.5)
	case .Close:
		pen_line(p, 4.0, 4.0, 12.0, 12.0, 1.65)
		pen_line(p, 12.0, 4.0, 4.0, 12.0, 1.65)
	case .Library:
		pen_rect(p, 2.5, 3.0, 3.0, 10.0, 1.25)
		pen_rect(p, 6.5, 3.0, 3.0, 10.0, 1.25)
		pen_rect(p, 10.5, 4.5, 3.0, 8.5, 1.25)
	}
	return !sink.overflow
}

@(private)
finite_f :: proc "contextless" (x: f32) -> bool {
	return x == x && x - x == 0
}

// GEAR_SEGMENTS, REFRESH_SEGMENTS: archived segment counts of bento_icons.rs.
GEAR_SEGMENTS :: 16
REFRESH_SEGMENTS :: 24

@(private)
poly_arc :: proc(s: ^Prim_Sink, cx, cy, r, a0, sweep, width: f32, segs: int) {
	prev: [2]f32
	for i in 0 ..= segs {
		a := a0 + sweep * (f32(i) / f32(segs))
		pt := [2]f32{cx + r * math.cos(a), cy + r * math.sin(a)}
		if i > 0 {
			sink_push(s, Prim{kind = .Line, p0 = prev, p1 = pt, width = width})
		}
		prev = pt
	}
}

// bento_icon_prims generates the five bento_icons.rs vectors. They keep their own strokes
// and absolute point geometry (no scaling from 16), exactly like the archived canvases.
@(private)
bento_icon_prims :: proc(icon: Icon, b: Rect, sink: ^Prim_Sink) -> bool {
	#partial switch icon {
	case .Settings_Gear:
		cx := b.x + b.w * 0.5
		cy := b.y + b.h * 0.5
		inner_r: f32 = 2.4
		outer_r: f32 = 5.0
		tooth_r: f32 = 6.8
		poly_arc(sink, cx, cy, inner_r, 0, math.TAU, 1.5, GEAR_SEGMENTS)
		poly_arc(sink, cx, cy, outer_r, 0, math.TAU, 1.5, GEAR_SEGMENTS)
		for i in 0 ..< 8 {
			a := math.TAU * (f32(i) / 8.0)
			c, sn := math.cos(a), math.sin(a)
			sink_push(sink, Prim{kind = .Line, p0 = {cx + outer_r * c, cy + outer_r * sn}, p1 = {cx + tooth_r * c, cy + tooth_r * sn}, width = 1.8})
		}
	case .Close_X:
		x0 := b.x + 3.5
		y0 := b.y + 3.5
		x1 := b.x + b.w - 3.5
		y1 := b.y + b.h - 3.5
		sink_push(sink, Prim{kind = .Line, p0 = {x0, y0}, p1 = {x1, y1}, width = 1.5})
		sink_push(sink, Prim{kind = .Line, p0 = {x1, y0}, p1 = {x0, y1}, width = 1.5})
	case .Refresh:
		cx := b.x + b.w * 0.5
		cy := b.y + b.h * 0.5
		r := max(min(b.w, b.h) * 0.5 - 2.0, 3.0)
		start: f32 = -math.PI / 4
		sweep: f32 = math.PI * 1.55
		poly_arc(sink, cx, cy, r, start, sweep, 1.6, REFRESH_SEGMENTS)
		tx := cx + r * math.cos(start)
		ty := cy + r * math.sin(start)
		sink_push(sink, Prim{kind = .Line, p0 = {tx - 3.8, ty - 0.6}, p1 = {tx + 0.3, ty + 0.3}, width = 1.6})
		sink_push(sink, Prim{kind = .Line, p0 = {tx + 0.3, ty + 0.3}, p1 = {tx - 0.5, ty - 3.8}, width = 1.6})
	case .Sliders:
		x0 := b.x + 2.0
		x1 := b.x + b.w - 2.0
		y0 := b.y + 3.5
		y1 := b.y + b.h * 0.5
		y2 := b.y + b.h - 3.5
		w := max(x1 - x0, 4.0)
		ys := [3]f32{y0, y1, y2}
		ts := [3]f32{0.30, 0.72, 0.42}
		for k in 0 ..< 3 {
			y := ys[k]
			kx := x0 + w * ts[k]
			sink_push(sink, Prim{kind = .Line, p0 = {x0, y}, p1 = {x1, y}, width = 1.4})
			sink_push(sink, Prim{kind = .Line, p0 = {kx, y - 2.0}, p1 = {kx, y + 2.0}, width = 1.4})
		}
	case .Warning_Triangle:
		x, y, w, h := b.x, b.y, b.w, b.h
		top := [2]f32{x + w * 0.5, y + 1.8}
		br := [2]f32{x + w - 1.5, y + h - 2.0}
		bl := [2]f32{x + 1.5, y + h - 2.0}
		sink_push(sink, Prim{kind = .Line, p0 = top, p1 = br, width = 1.5})
		sink_push(sink, Prim{kind = .Line, p0 = br, p1 = bl, width = 1.5})
		sink_push(sink, Prim{kind = .Line, p0 = bl, p1 = top, width = 1.5})
		sink_push(sink, Prim{kind = .Line, p0 = {x + w * 0.5, y + h * 0.40}, p1 = {x + w * 0.5, y + h * 0.64}, width = 1.5})
		sink_push(sink, Prim{kind = .Line, p0 = {x + w * 0.5, y + h * 0.77}, p1 = {x + w * 0.5, y + h * 0.81}, width = 1.5})
	}
	return !sink.overflow
}

// Spinner geometry of bento_loading_spinner.
SPINNER_SIZE :: 22.0
SPINNER_RING_SEGMENTS :: 28
SPINNER_ARC_SEGMENTS :: 20
SPINNER_RING_WIDTH :: 2.2
SPINNER_ARC_WIDTH :: 2.4
SPINNER_SWEEP :: math.TAU * 0.66

// spinner_prims emits the track ring (full turn) and the accent arc starting at `angle`.
// Both are Arc primitives so the phase is a transform of one shared description. The
// track is always first.
spinner_prims :: proc(bounds: Rect, angle: f32, sink: ^Prim_Sink) -> bool {
	if sink == nil || !finite_f(angle) || !finite_f(bounds.x) || !finite_f(bounds.y) || !finite_f(bounds.w) || !finite_f(bounds.h) {
		return false
	}
	if min(bounds.w, bounds.h) <= 0 {
		return true
	}
	cx := bounds.x + bounds.w * 0.5
	cy := bounds.y + bounds.h * 0.5
	r := max(min(bounds.w, bounds.h) * 0.5 - 2.0, 4.0)
	sink_push(sink, Prim{kind = .Arc, p0 = {cx, cy}, r = r, width = SPINNER_RING_WIDTH, start = 0, sweep = math.TAU})
	sink_push(sink, Prim{kind = .Arc, p0 = {cx, cy}, r = r, width = SPINNER_ARC_WIDTH, start = angle, sweep = SPINNER_SWEEP})
	return !sink.overflow
}

// GRIP geometry of bento_drag_grip: two columns by three rows of 2.5 dots, gaps 2.5,
// trailing padding 2.
GRIP_DOT :: 2.5
GRIP_GAP :: 2.5
GRIP_PAD_RIGHT :: 2.0
GRIP_COLS :: 2
GRIP_ROWS :: 3
GRIP_W :: GRIP_COLS * GRIP_DOT + (GRIP_COLS - 1) * GRIP_GAP + GRIP_PAD_RIGHT
GRIP_H :: GRIP_ROWS * GRIP_DOT + (GRIP_ROWS - 1) * GRIP_GAP
GRIP_OPACITY :: 0.65

// grip_dot is the rect of dot (col,row) for a grip whose box origin is (x, y).
grip_dot :: proc(x, y: f32, col, row: int) -> Rect {
	return Rect{x + f32(col) * (GRIP_DOT + GRIP_GAP), y + f32(row) * (GRIP_DOT + GRIP_GAP), GRIP_DOT, GRIP_DOT}
}
