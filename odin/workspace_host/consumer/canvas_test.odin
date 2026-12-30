#+build darwin
#+test
package main

// Offscreen pixels of the Draw tool band and the Document Hop labels. No window is shown.

import "core:testing"
import NS "core:sys/darwin/Foundation"
import host "emaki:workspace_host"
import sw "emaki:strip_window"

@(private = "file")
DRAW_PANE :: 3

// The pixels of a rectangle in window points that match `color` within `tolerance`.
@(private = "file")
count_color :: proc(s: ^Stage, px: []u8, x, y, w, h: f64, color: [3]int, tolerance: int) -> int {
	scale := int(s.m.scale)
	n := 0
	for j in int(y) * scale ..< int(y + h) * scale {
		for i in int(x) * scale ..< int(x + w) * scale {
			if i < 0 || i >= s.m.pixel_w || j < 0 || j >= s.m.pixel_h {continue}
			at := (j * s.m.pixel_w + i) * 4
			r, g, b := int(px[at + 2]), int(px[at + 1]), int(px[at])
			if abs(r - color.r) <= tolerance && abs(g - color.g) <= tolerance && abs(b - color.b) <= tolerance {n += 1}
		}
	}
	return n
}

@(private = "file")
SELECTED :: [3]int{10, 61, 130}

canvas_tools_pixels :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	specs, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	s, ok := stage_open(t, specs[:], scale)
	if !ok {return}
	defer stage_close(t, s)
	b := stage_focus(t, s, DRAW_PANE)
	ox := b.placement.bounds.x
	sq := scale * scale
	first := stage_frame(t, s)
	defer delete(first)
	if len(first) == 0 {return}
	// The Pen cell, 36 x 20 points, is the selected tool.
	testing.expect(t, count_color(s, first, ox + 58, 52, 36, 20, SELECTED, 4) >= 36 * 20 * sq / 2)
	testing.expect(t, count_color(s, first, ox + 98, 52, 40, 20, SELECTED, 4) == 0)
	h := &s.app.host
	at := [2]f64{ox + 118, 62}
	s.now += 100
	testing.expect(t, host.route_pointer(&s.ws, {phase = .Down, button = .Left, pos = at, token = h.next_token, click_count = 1}, s.now))
	h.next_token += 1
	s.now += 100
	_ = host.route_pointer(&s.ws, {phase = .Up, button = .Left, pos = at}, s.now)
	second := stage_frame(t, s)
	defer delete(second)
	if len(second) == 0 {return}
	testing.expect(t, count_color(s, second, ox + 98, 52, 40, 20, SELECTED, 4) >= 40 * 20 * sq / 2)
	testing.expect(t, count_color(s, second, ox + 58, 52, 36, 20, SELECTED, 4) == 0)
}

@(test)
canvas_tools_pixels_at_1x :: proc(t: ^testing.T) {canvas_tools_pixels(t, 1)}

@(test)
canvas_tools_pixels_at_2x :: proc(t: ^testing.T) {canvas_tools_pixels(t, 2)}

@(private = "file")
BADGE :: [3]int{250, 199, 41}

document_hop_labels :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	s, b, ok := document_stage(t, scale)
	if !ok {return}
	defer stage_close(t, s)
	badges :: proc(s: ^Stage, b: ^host.Pane_Box, px: []u8) -> int {
		return count_color(s, px, b.body.x, b.body.y, b.body.w, b.body.h, BADGE, 6)
	}
	before := stage_frame(t, s)
	defer delete(before)
	if len(before) == 0 {return}
	testing.expect_value(t, badges(s, b, before), 0)
	s.now += 100
	testing.expect(t, sw.host_key(&s.app.host, {code = 38, shortcut = 'j', mods = {.Command}}, s.now))
	shown := stage_frame(t, s)
	defer delete(shown)
	if len(shown) == 0 {return}
	testing.expect(t, badges(s, b, shown) >= 60 * scale * scale)
	s.now += 100
	testing.expect(t, sw.host_key(&s.app.host, {code = 53}, s.now))
	after := stage_frame(t, s)
	defer delete(after)
	if len(after) == 0 {return}
	testing.expect_value(t, badges(s, b, after), 0)
}

@(test)
document_hop_labels_at_1x :: proc(t: ^testing.T) {document_hop_labels(t, 1)}

@(test)
document_hop_labels_at_2x :: proc(t: ^testing.T) {document_hop_labels(t, 2)}
