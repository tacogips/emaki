#+build darwin
package emaki_diagram_view

import "core:math"
import gpu "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"

@(private)
line_in_box :: proc "contextless" (a, b: [2]f64, box: gpu.Rect) -> (lo, hi: f64, ok: bool) {
	if !(box.width > 0 && box.height > 0) {return}
	d := b - a
	lower, upper := [2]f64{box.x, box.y}, [2]f64{box.x + box.width, box.y + box.height}
	lo, hi = 0, 1
	for axis in 0 ..< 2 {
		if d[axis] == 0 {
			if a[axis] <= lower[axis] || a[axis] >= upper[axis] {return 0, 0, false}
			continue
		}
		first, last := (lower[axis] - a[axis]) / d[axis], (upper[axis] - a[axis]) / d[axis]
		lo, hi = max(lo, min(first, last)), min(hi, max(first, last))
		if hi <= lo {return 0, 0, false}
	}
	return lo, hi, true
}

line_outside_box :: proc "contextless" (a, b: [2]f64, box: gpu.Rect) -> (parts: [2][2][2]f64, count: int) {
	lo, hi, inside := line_in_box(a, b, box)
	if !inside {return {{a, b}, {}}, 1}
	if lo > 0 {
		parts[count] = {a, a + (b - a) * lo}
		count += 1
	}
	if hi < 1 {
		parts[count] = {a + (b - a) * hi, b}
		count += 1
	}
	return
}

@(private)
route_distance :: proc(a, c: [2]f64) -> f64 {
	delta := c - a
	return math.hypot(delta.x, delta.y)
}

@(private)
label_gap_fits :: proc(b: ^Builder, pts: [][2]f64, gap: gpu.Rect) -> (bool, [2]f64) {
	length, first, last := 0.0, -1.0, 0.0
	direction := [2]f64{1, 0}
	for i in 1 ..< len(pts) {
		a := project(&b.pj, pts[i - 1].x, pts[i - 1].y)
		c := project(&b.pj, pts[i].x, pts[i].y)
		distance := route_distance(a, c)
		lo, hi, inside := line_in_box(a, c, gap)
		if inside && distance > 0 {
			if first < 0 {
				first = length + distance * lo
				direction = c - a
			}
			last = length + distance * hi
		}
		length += distance
	}
	return first >= 6 && length - last >= 6, direction
}

@(private)
stroke_connector :: proc(b: ^Builder, pts: [][2]f64, gap: gpu.Rect, style: paths.Stroke_Style, color: Rgba) -> Error {
	conv_reset(&b.conv)
	distance, start := 0.0, 0.0
	last: [2]f64
	for i in 1 ..< len(pts) {
		a := project(&b.pj, pts[i - 1].x, pts[i - 1].y)
		c := project(&b.pj, pts[i].x, pts[i].y)
		parts, count := line_outside_box(a, c, gap)
		for part in parts[:count] {
			if !b.conv.have_move || part[0] != last {
				if b.conv.have_move {
					stroke := style
					stroke.phase += start
					if e := stroke_path(b, stroke, color, b.eff); e != .None {return e}
					conv_reset(&b.conv)
				}
				start = distance + route_distance(a, part[0])
				conv_move(&b.conv, part[0])
			}
			conv_line(&b.conv, part[1])
			last = part[1]
		}
		distance += route_distance(a, c)
	}
	if b.conv.have_move {
		stroke := style
		stroke.phase += start
		return stroke_path(b, stroke, color, b.eff)
	}
	return .None
}
