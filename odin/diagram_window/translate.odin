#+build darwin
package emaki_diagram_window

// Pure translation of native window events into semantic diagram_input events and host
// commands. Nothing here touches AppKit state, the session or the controller: the host
// supplies the facts (draft active, Space held, committed characters) and receives a plan.
//
// Key codes are hardware (ANSI layout) virtual key codes, so shortcuts do not depend on the
// active input source. Characters come only from the event the host copies for the call.

import "core:math"
import input "../diagram_input"
import tools "../diagram_tools"
import window "../../vendor/gekko/window"

LINE_SCROLL_POINTS :: 40.0
MAX_COORD :: 1.0e7
MAX_SCROLL :: 1.0e6

// Key plans are shared with the workspace Diagram pane.
Plan_Kind :: tools.Plan_Kind
Key_Plan :: tools.Key_Plan
text_printable :: tools.text_printable
command_plan :: tools.command_plan
plan_key :: tools.plan_key

// Signed, normalized scroll: both native deltas are negated, line units are multiplied by
// 40 points and precise deltas are kept. Command or Control selects wheel zoom at the
// cursor. Nonfinite or absurd samples are rejected.
plan_scroll :: proc(e: window.Scroll) -> (w: input.Wheel, ok: bool) {
	if !finite64(e.x) || !finite64(e.y) || !finite64(e.dx) || !finite64(e.dy) {
		return {}, false
	}
	if abs(e.x) > MAX_COORD || abs(e.y) > MAX_COORD {
		return {}, false
	}
	scale := 1.0 if e.precise else LINE_SCROLL_POINTS
	dx := -e.dx * scale
	dy := -e.dy * scale
	if !finite64(dx) || !finite64(dy) || abs(dx) > MAX_SCROLL || abs(dy) > MAX_SCROLL {
		return {}, false
	}
	return input.Wheel{pos = {e.x, e.y}, delta = {dx, dy}, zoom = .Command in e.modifiers || .Control in e.modifiers}, true
}

// The native magnification is the relative change of one event, so the factor is 1 + m and the
// controller's logarithmic increment is ln(1 + m), as in the Rust canvas. At or below -1 no
// positive factor exists.
plan_pinch :: proc(x, y, magnification: f64) -> (p: input.Pinch, ok: bool) {
	if !point_ok(x, y) || !finite64(magnification) || magnification <= -1 {
		return {}, false
	}
	return input.Pinch{pos = {x, y}, delta = math.log1p(magnification)}, true
}

finite64 :: proc(v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

// A pointer sample in logical canvas points, or false when it is unusable.
point_ok :: proc(x, y: f64) -> bool {
	return finite64(x) && finite64(y) && abs(x) <= MAX_COORD && abs(y) <= MAX_COORD
}

canvas_contains :: proc(x, y, w, h: f64) -> bool {
	return x >= 0 && x < w && y >= 0 && y < h
}

metrics_ok :: proc(m: window.Metrics) -> bool {
	return finite64(m.width) && finite64(m.height) && finite64(m.scale) && m.width > 0 && m.height > 0 && m.scale > 0 && m.pixel_w >= 1 && m.pixel_h >= 1
}
