#+test
#+build darwin
package main

// The Lasso button of the read-only Document pane, driven through the workspace
// pointer and key routes on offscreen frames. document_host owns the stroke.

import "core:math"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import doc_host "emaki:document_host"
import native_doc "emaki:document_host/native"
import hl "emaki:highlight"
import "emaki:lasso"
import host "emaki:workspace_host"
import sw "emaki:strip_window"
import window "../../../vendor/gekko/window"

DOCUMENT_PANE :: 1
DOCUMENT_TEXT :: "Alpha beta.\n\nSecond paragraph."
DOCUMENT_RELOADED :: "Alpha beta.\n\nSecond revision."
KEY_C :: 8

document_stage :: proc(t: ^testing.T, scale: int, cfg: host.Config = {}) -> (s: ^Stage, b: ^host.Pane_Box, ok: bool) {
	specs, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	specs[DOCUMENT_PANE].doc_text = DOCUMENT_TEXT
	s, ok = stage_open(t, specs[:], scale, cfg)
	if !ok {return}
	b = stage_focus(t, s, DOCUMENT_PANE)
	return
}

// The corners, in window points, of a stroke inside the published boxes of the
// block holding `word`.
document_corners :: proc(t: ^testing.T, b: ^host.Pane_Box, word: string) -> (c: [4][2]f64, ok: bool) {
	f, live := doc_host.frame(&b.doc_host, b.doc_surface.stamp)
	if !testing.expect(t, live, "no published document frame") {return}
	lo, hi := [2]i32{max(i32), max(i32)}, [2]i32{min(i32), min(i32)}
	for target in f.targets {
		if target.kind != .Text {continue}
		text, found := doc_host.block_text(&b.doc_host, b.doc_surface.stamp, target.id)
		if !found || !strings.contains(text, word) {continue}
		lo = {min(lo.x, target.box.x0), min(lo.y, target.box.y0)}
		hi = {max(hi.x, target.box.x1), max(hi.y, target.box.y1)}
	}
	if !testing.expect(t, lo.x < hi.x && lo.y < hi.y, "the wanted block has no targets") {return}
	x0, x1 := b.body.x + 10 + f64(lo.x) + 2, b.body.x + 10 + f64(hi.x) - 2
	y0, y1 := b.body.y + f64(lo.y) + f64(hi.y - lo.y) * 0.3, b.body.y + f64(lo.y) + f64(hi.y - lo.y) * 0.7
	return {{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}}, true
}

document_phase :: proc(b: ^host.Pane_Box) -> lasso.Phase {
	snap, ok := doc_host.snapshot(&b.doc_host)
	return snap.stroke.phase if ok else .Idle
}

document_picked :: proc(b: ^host.Pane_Box) -> string {
	return b.doc_surface.picked.text
}

document_feedback :: proc(t: ^testing.T, b: ^host.Pane_Box, want: string, loc := #caller_location) {
	buffer: [host.LASSO_FEEDBACK_BYTES]u8
	testing.expect_value(t, host.lasso_feedback(b, buffer[:]), want, loc = loc)
}

// Press and move, leaving the stroke open.
document_open_stroke :: proc(s: ^Stage, c: [4][2]f64, token: u64) {
	lasso_pointer_at(s, .Down, c[0], token)
	for i in 1 ..< len(c) {lasso_pointer_at(s, .Move, c[i], token)}
}

document_pixel :: proc(s: ^Stage, px: []u8, at: [2]f64) -> string {
	x, y := int(at.x * s.m.scale), int(at.y * s.m.scale)
	i := (y * s.m.pixel_w + x) * 4
	return string(px[i:i + 4])
}

// The right part of the hit box, clear of the glyph of the first letter and of
// the stroke: any pixel of the shaded row differs from idle.
document_row_changed :: proc(s: ^Stage, a, z: []u8, c: [4][2]f64) -> bool {
	middle := (c[0].y + c[3].y) / 2
	for x := c[0].x + 4; x < c[1].x - 4; x += 1 {
		at := [2]f64{x, middle}
		if document_pixel(s, a, at) != document_pixel(s, z, at) {return true}
	}
	return false
}

document_lasso_case :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	s, b, ok := document_stage(t, scale)
	if !ok {return}
	defer stage_close(t, s)
	testing.expect(t, host.lasso_button(b).w > 0)
	_, refused := host.attach_lasso(&s.ws, s.ws.dec_keys[DOCUMENT_PANE], {})
	testing.expect_value(t, refused, host.Error.Invalid)
	click_button(t, s, b, 1)
	testing.expect(t, b.lasso.on && !b.lasso.up)
	idle := stage_frame(t, s)
	defer delete(idle)
	c, found := document_corners(t, b, "Second")
	if !found {return}

	document_open_stroke(s, c, 2)
	testing.expect_value(t, document_phase(b), lasso.Phase.Drawing)
	first, _, have := doc_host.overlay_segment(&b.doc_host, 0)
	want := lasso.Point{i32(math.round(c[0].x - b.body.x - 10)), i32(math.round(c[0].y - b.body.y))}
	testing.expect(t, have)
	testing.expect_value(t, first, want)
	open := stage_frame(t, s)
	defer delete(open)
	if len(idle) == 0 || len(open) != len(idle) {return}
	upper := (c[0] + c[1]) / 2
	testing.expect(t, document_pixel(s, idle, upper) != document_pixel(s, open, upper), "no stroke ink")
	testing.expect(t, document_row_changed(s, idle, open, c), "no hit ink")

	lasso_pointer_at(s, .Up, c[3], 2)
	released := stage_frame(t, s)
	defer delete(released)
	testing.expect_value(t, document_phase(b), lasso.Phase.Idle)
	testing.expect_value(t, document_picked(b), "Second paragraph.")
	document_feedback(t, b, "Lasso: Second paragraph.")
	if len(released) != len(idle) {return}
	testing.expect(t, document_row_changed(s, idle, released, c), "hit ink is gone after release")
	testing.expect(t, b.doc_drag == false && !s.app.host.child_cap.active)
}

@(test)
document_lasso_at_1x :: proc(t: ^testing.T) {document_lasso_case(t, 1)}

@(test)
document_lasso_at_2x :: proc(t: ^testing.T) {document_lasso_case(t, 2)}

@(test)
document_lasso_cancels :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	s, b, ok := document_stage(t, 1)
	if !ok {return}
	defer stage_close(t, s)

	// A release outside the button toggles nothing.
	at := button_center(t, b)
	lasso_pointer_at(s, .Down, at, 1)
	lasso_pointer_at(s, .Up, {b.body.x + b.body.w / 2, b.body.y + b.body.h / 2}, 1)
	testing.expect(t, !b.lasso.on && !b.lasso.pressed)
	click_button(t, s, b, 2)
	testing.expect(t, b.lasso.on)
	c, found := document_corners(t, b, "Second")
	if !found {return}

	ended :: proc(t: ^testing.T, b: ^host.Pane_Box, loc := #caller_location) {
		testing.expect_value(t, document_phase(b), lasso.Phase.Idle, loc = loc)
		testing.expect_value(t, document_picked(b), "", loc = loc)
		document_feedback(t, b, "", loc = loc)
		testing.expect(t, !b.doc_drag, loc = loc)
	}

	// Escape
	document_open_stroke(s, c, 3)
	testing.expect_value(t, document_phase(b), lasso.Phase.Drawing)
	s.now += 100
	testing.expect(t, sw.host_key(&s.app.host, {code = window.KEY_ESCAPE}, s.now))
	testing.expect_value(t, document_phase(b), lasso.Phase.Idle)
	lasso_pointer_at(s, .Up, c[3], 3)
	stage_refresh(t, s)
	ended(t, b)

	// Blur to a neighbour, then travel far enough to leave the screen.
	for other, i in ([2]int{2, 4}) {
		token := u64(4 + i)
		c, found = document_corners(t, b, "Second")
		if !found {return}
		document_open_stroke(s, c, token)
		testing.expect_value(t, document_phase(b), lasso.Phase.Drawing)
		_ = stage_focus(t, s, other)
		if other == 4 {testing.expect_value(t, b.tier, sw.Tier.Offscreen)}
		lasso_pointer_at(s, .Up, c[3], token)
		_ = stage_focus(t, s, DOCUMENT_PANE)
		ended(t, b)
		testing.expect(t, b.lasso.on)
	}

	// Toggle off while a stroke is open.
	c, found = document_corners(t, b, "Second")
	if !found {return}
	document_open_stroke(s, c, 6)
	host.lasso_toggle(b)
	testing.expect(t, !b.lasso.on)
	testing.expect_value(t, document_phase(b), lasso.Phase.Idle)
	lasso_pointer_at(s, .Up, c[3], 6)
	stage_refresh(t, s)
	ended(t, b)
	click_button(t, s, b, 7)

	// Capture loss: a move arrives with no button held and no release.
	c, found = document_corners(t, b, "Second")
	if !found {return}
	document_open_stroke(s, c, 8)
	testing.expect_value(t, document_phase(b), lasso.Phase.Drawing)
	s.now += 100
	_ = host.route_pointer(&s.ws, {phase = .Move, pos = c[2]}, s.now)
	testing.expect(t, !s.app.host.child_cap.active)
	stage_refresh(t, s)
	ended(t, b)

	// Release outside the window.
	document_open_stroke(s, c, 9)
	lasso_pointer_at(s, .Up, {-500, -500}, 9)
	stage_refresh(t, s)
	ended(t, b)

	// A release straight after the press leaves a settled or pending stroke, and
	// one prepared frame ends it.
	lasso_pointer_at(s, .Down, c[0], 10)
	lasso_pointer_at(s, .Up, c[0], 10)
	phase := document_phase(b)
	testing.expectf(t, phase == .Idle || phase == .Pending, "phase %v", phase)
	stage_refresh(t, s)
	snap, live := doc_host.snapshot(&b.doc_host)
	testing.expect(t, live)
	testing.expect_value(t, snap.stroke.phase, lasso.Phase.Idle)
	testing.expect(t, snap.stroke.ticks <= 2)
}

@(test)
document_lasso_copy_and_reload :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	board: Stream_Board
	defer delete(board.value)
	s, b, ok := document_stage(t, 1, {clipboard = stream_board(&board)})
	if !ok {return}
	defer stage_close(t, s)
	copy_chord :: proc(s: ^Stage) {
		s.now += 100
		_ = sw.host_key(&s.app.host, {code = KEY_C, text = "c", mods = {.Command}}, s.now)
	}
	click_button(t, s, b, 1)
	c, found := document_corners(t, b, "Second")
	if !found {return}
	drag(s, c, 2)
	stage_refresh(t, s)
	testing.expect_value(t, document_picked(b), "Second paragraph.")
	testing.expect_value(t, board.writes, 0)
	copy_chord(s)
	testing.expect_value(t, board.writes, 1)
	testing.expect_value(t, board.value, "Second paragraph.")

	// A board that refuses keeps the pick.
	accepting := b.ws.cfg.clipboard
	refusing := stream_board(&board)
	refusing.write = proc(user: rawptr, value: string) -> bool {return false}
	b.ws.cfg.clipboard = refusing
	copy_chord(s)
	testing.expect_value(t, board.writes, 1)
	testing.expect_value(t, document_picked(b), "Second paragraph.")
	b.ws.cfg.clipboard = accepting

	// Escape releases the pick.
	s.now += 100
	testing.expect(t, sw.host_key(&s.app.host, {code = window.KEY_ESCAPE}, s.now))
	testing.expect_value(t, document_picked(b), "")
	document_feedback(t, b, "")

	// An ordinary drag selection copies too.
	click_button(t, s, b, 3)
	testing.expect(t, !b.lasso.on)
	lasso_pointer_at(s, .Down, c[0], 4)
	lasso_pointer_at(s, .Move, c[1], 4)
	lasso_pointer_at(s, .Up, c[1], 4)
	stage_refresh(t, s)
	copy_chord(s)
	testing.expect_value(t, board.writes, 2)
	testing.expectf(t, len(board.value) > 0 && strings.contains("Second paragraph.", board.value), "copied %q", board.value)

	// Reload waits for a stroke to end, then takes the pick with the old text.
	click_button(t, s, b, 5)
	drag(s, c, 6)
	stage_refresh(t, s)
	testing.expect_value(t, document_picked(b), "Second paragraph.")
	update := native_doc.Viewer_Update{version = 1, source = {text = DOCUMENT_RELOADED, language = hl.Language_Id.Markdown}}
	document_open_stroke(s, c, 7)
	outcome, _ := host.reload_document(&s.ws, s.ws.dec_keys[DOCUMENT_PANE], update)
	testing.expect_value(t, outcome, native_doc.Replace_Outcome.Blocked)
	lasso_pointer_at(s, .Up, c[3], 7)
	stage_refresh(t, s)
	outcome, _ = host.reload_document(&s.ws, s.ws.dec_keys[DOCUMENT_PANE], update)
	testing.expect_value(t, outcome, native_doc.Replace_Outcome.Committed)
	stage_refresh(t, s)
	testing.expect_value(t, document_picked(b), "")
	testing.expect(t, b.lasso.on && !b.doc_lasso_done)
	document_feedback(t, b, "")
	next, again := document_corners(t, b, "Second")
	if !again {return}
	drag(s, next, 8)
	stage_refresh(t, s)
	copy_chord(s)
	testing.expect_value(t, board.writes, 3)
	testing.expect_value(t, board.value, "Second revision.")
}
