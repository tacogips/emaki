#+test
#+build darwin
package main

// The wrapped history of the shipped Stream pane: selection, copy, composition,
// labels and lasso through real strip events on offscreen frames, with a private
// clipboard.

import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import NS "core:sys/darwin/Foundation"
import "emaki:composer"
import cn "emaki:composer/native"
import hp "emaki:hop/session"
import host "emaki:workspace_host"
import sh "emaki:stream_history"
import strip "emaki:strip"
import sw "emaki:strip_window"
import ime "../../../vendor/gekko/ime"

HISTORY_REPLY :: "alpha beta\ngamma delta"
HISTORY_KEY_C :: 8
HISTORY_KEY_J :: 38
HISTORY_KEY_O :: 31
HISTORY_KEY_H :: 4
HISTORY_KEY_ESCAPE :: 53

@(private)
history_reply :: proc(t: ^testing.T, s: ^Stage, index: int, content: string) {
	key := s.ws.dec_keys[index]
	id, err := host.stream_start(&s.ws, key)
	testing.expect_value(t, err, host.Error.None)
	applied, aerr := host.stream_append(&s.ws, key, id, content)
	testing.expect(t, applied && aerr == .None)
	finished, ferr := host.stream_finish(&s.ws, key, id)
	testing.expect(t, finished && ferr == .None)
}

// The window point of a history position, in the middle of its row.
@(private)
history_point :: proc(t: ^testing.T, b: ^host.Pane_Box, pos: sh.Pos, loc := #caller_location) -> [2]f64 {
	caret, ok := cn.history_caret(&b.stream.adapter, pos)
	testing.expect(t, ok, "no history caret", loc = loc)
	return {caret.x + 0.1, caret.y + caret.height / 2}
}

@(private)
history_gesture :: proc(s: ^Stage, from, to: [2]f64, token: u64) {
	lasso_pointer_at(s, .Down, from, token)
	lasso_pointer_at(s, .Move, to, token)
	lasso_pointer_at(s, .Up, to, token)
}

@(private = "file")
history_pane_of :: proc(b: ^host.Pane_Box) -> [4]f64 {
	return {b.body.x, b.body.y, b.body.w, b.body.h / 2}
}

@(private = "file")
history_copy_case :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	p: Stream_Probe
	board: Stream_Board
	defer echo_destroy(&p.echo)
	defer delete(board.value)
	s, ok := stream_stage(t, &p, scale, &board)
	if !ok {return}
	defer stage_close(t, s)
	b := s.ws.boxes[STREAM_PANE]
	history_reply(t, s, STREAM_PANE, HISTORY_REPLY)
	before := stage_frame(t, s)
	defer delete(before)

	history_gesture(s, history_point(t, b, {0, 6}), history_point(t, b, {0, 16}), 1)
	testing.expect(t, !s.app.host.child_cap.active)
	after := stage_frame(t, s)
	defer delete(after)
	if len(before) == 0 || len(after) != len(before) {return}
	pane := history_pane_of(b)
	testing.expect(t, stream_changed(s, before, after, pane[0], pane[1], pane[2], pane[3]) > 0, "no shading")
	testing.expect_value(t, stream_outside_changed(s, before, after, pane), 0)

	stream_press(t, s, HISTORY_KEY_C, "", {.Command})
	testing.expect_value(t, board.value, "beta\ngamma")
	testing.expect_value(t, board.writes, 1)
	testing.expect_value(t, stream_draft(b), "")
}

@(test)
history_select_and_copy_at_1x :: proc(t: ^testing.T) {history_copy_case(t, 1)}

@(test)
history_select_and_copy_at_2x :: proc(t: ^testing.T) {history_copy_case(t, 2)}

@(test)
history_composition_survives :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: Stream_Probe
	board: Stream_Board
	defer echo_destroy(&p.echo)
	defer delete(board.value)
	s, ok := stream_stage(t, &p, 1, &board)
	if !ok {return}
	defer stage_close(t, s)
	b := s.ws.boxes[STREAM_PANE]
	a := &b.stream.adapter
	for _ in 0 ..< 30 {history_reply(t, s, STREAM_PANE, HISTORY_REPLY)}
	stream_type_hi(t, s)
	testing.expect_value(t, cn.embedded_mark(a, "かな", {2, 0}, ime.MISSING), cn.Edit_Outcome.Applied)
	stage_refresh(t, s)
	draft := strings.clone(stream_draft(b))
	defer delete(draft)
	selection := composer.controller_selection(&b.stream.controller)

	pane := history_pane_of(b)
	middle := [2]f64{pane[0] + pane[2] / 2, pane[1] + pane[3] / 2}
	offset := a.history_layout.scroll_y
	s.now += 100
	testing.expect(t, sw.host_wheel(&s.app.host, {pos = middle, dy = 40, precise = true}, s.now))
	stage_refresh(t, s)
	testing.expect(t, a.history_layout.scroll_y < offset, "the history did not scroll")
	testing.expect(t, composer.controller_marked(&b.stream.controller), "a scroll ended the composition")
	testing.expect_value(t, stream_draft(b), draft)
	testing.expect_value(t, composer.controller_selection(&b.stream.controller), selection)
	history_gesture(s, {pane[0] + 7, middle.y}, {pane[0] + pane[2] - 4, middle.y}, 1)
	testing.expect(t, cn.history_can_copy(a))
	stream_press(t, s, HISTORY_KEY_C, "", {.Command})
	testing.expect_value(t, board.writes, 1)
	testing.expect(t, board.value == "alpha beta" || board.value == "gamma delta", "one row is copied")

	testing.expect(t, !composer.controller_marked(&b.stream.controller), "a press in the history commits")
	testing.expect_value(t, stream_draft(b), "hiかな")
	undone, undo_err := composer.controller_undo(&b.stream.controller)
	testing.expect(t, undone && undo_err == .None)
	testing.expect_value(t, stream_draft(b), "hi")
}

@(test)
history_hop_reaches_text :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	board: Stream_Board
	defer delete(board.value)
	base, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	specs := [2]host.Pane_Spec{
		{kind = .Stream, title = "Stream", width = strip.proportion(1, 2)},
		base[DOCUMENT_PANE],
	}
	specs[1].doc_text = DOCUMENT_TEXT
	s, ok := stage_open(t, specs[:], 1, {clipboard = stream_board(&board)})
	if !ok {return}
	defer stage_close(t, s)
	// The other pane moves below Stream, so that an unclaimed Command-J would
	// move the focus down to it.
	_ = stage_focus(t, s, 0)
	s.now += 100
	testing.expect_value(t, sw.host_command(&s.app.host, strip.cmd_consume_right_into_focused(), s.now), sw.Host_Status.Ok)
	b := stage_focus(t, s, 0)
	other := s.ws.boxes[1]
	testing.expect(t, b.focused && other.body.y > b.body.y, "Stream is above the other pane")
	a := &b.stream.adapter
	history_reply(t, s, 0, "alpha beta gamma")
	before := stage_frame(t, s)
	defer delete(before)

	stream_press(t, s, HISTORY_KEY_J, "", {.Command})
	if !testing.expect(t, cn.history_hop_active(a), "no labels") {return}
	testing.expect(t, b.focused && !other.focused, "Stream lost the focus")
	labelled := stage_frame(t, s)
	defer delete(labelled)
	if len(before) == 0 || len(labelled) != len(before) {return}
	pane := history_pane_of(b)
	testing.expect(t, stream_changed(s, before, labelled, pane[0], pane[1], pane[2], pane[3]) > 0, "no label ink")

	// The label of "beta", which starts at byte 6 of the only line.
	session := &a.history_hop.session
	label: [8]rune
	n := 0
	for i in 0 ..< hp.session_count(session) {
		target, found := hp.session_target(session, i)
		if !found || target.byte != 6 {continue}
		for scalar in hp.session_suffix(session, i) {
			label[n] = scalar
			n += 1
		}
	}
	if !testing.expect(t, n > 0, "no label on the second word") {return}
	for scalar in label[:n] {
		bytes, width := utf8.encode_rune(scalar)
		stream_press(t, s, HISTORY_KEY_H, string(bytes[:width]))
	}
	testing.expect(t, !cn.history_hop_active(a))
	testing.expect_value(t, a.history.head, sh.Pos{0, 6})
	for _ in 0 ..< 4 {stream_press(t, s, KEY_ARROW_RIGHT, "", {.Shift})}
	stream_press(t, s, HISTORY_KEY_C, "", {.Command})
	testing.expect_value(t, board.value, "beta")
	testing.expect_value(t, stream_draft(b), "")

	// In the overview the chord is the strip's.
	stream_press(t, s, HISTORY_KEY_O, "", {.Command})
	stream_press(t, s, HISTORY_KEY_J, "", {.Command})
	testing.expect(t, !cn.history_hop_active(a))
}

@(test)
history_lasso_copies :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: Stream_Probe
	board: Stream_Board
	defer echo_destroy(&p.echo)
	defer delete(board.value)
	s, ok := stream_stage(t, &p, 1, &board)
	if !ok {return}
	defer stage_close(t, s)
	b := s.ws.boxes[STREAM_PANE]
	a := &b.stream.adapter
	history_reply(t, s, STREAM_PANE, HISTORY_REPLY)
	stage_refresh(t, s)
	click_button(t, s, b, 1)
	testing.expect(t, b.lasso.on && !b.lasso.up)

	// Around the first row only.
	start, end := history_point(t, b, {0, 0}), history_point(t, b, {0, 10})
	half := (history_point(t, b, {0, 11}).y - start.y) * 0.3
	corners := [4][2]f64{{start.x - 2, start.y - half}, {end.x + 3, start.y - half}, {end.x + 3, start.y + half}, {start.x - 2, start.y + half}}
	lasso_pointer_at(s, .Down, corners[0], 2)
	for corner in corners[1:3] {lasso_pointer_at(s, .Move, corner, 2)}
	lasso_pointer_at(s, .Up, corners[3], 2)
	stage_refresh(t, s)
	testing.expect(t, !s.app.host.child_cap.active)
	buffer: [host.LASSO_FEEDBACK_BYTES]u8
	testing.expect_value(t, host.lasso_feedback(b, buffer[:]), "Lasso: alpha beta")
	stream_press(t, s, HISTORY_KEY_C, "", {.Command})
	// The shared lasso rule expands a pick: the first line keeps its break.
	testing.expect_value(t, board.value, "alpha beta\n")
	stream_press(t, s, HISTORY_KEY_ESCAPE)
	testing.expect_value(t, host.lasso_feedback(b, buffer[:]), "")
	testing.expect(t, !cn.history_can_copy(a))
}

@(test)
history_submit_scrolled_up :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: Stream_Probe
	defer echo_destroy(&p.echo)
	s, ok := stream_stage(t, &p, 1)
	if !ok {return}
	defer stage_close(t, s)
	b := s.ws.boxes[STREAM_PANE]
	a := &b.stream.adapter
	for _ in 0 ..< 30 {history_reply(t, s, STREAM_PANE, HISTORY_REPLY)}
	stage_refresh(t, s)
	followed := a.history_layout.scroll_y
	testing.expect(t, followed > 0)
	pane := history_pane_of(b)
	s.now += 100
	testing.expect(t, sw.host_wheel(&s.app.host, {pos = {pane[0] + pane[2] / 2, pane[1] + pane[3] / 2}, dy = 120, precise = true}, s.now))
	stage_refresh(t, s)
	held := a.history_layout.scroll_y
	testing.expect(t, held < followed)

	stream_type_hi(t, s)
	stream_press(t, s, KEY_ENTER, "\r", {.Command})
	testing.expect_value(t, p.submits, 1)
	stage_refresh(t, s)
	testing.expect_value(t, stream_count(b), 32)
	testing.expect_value(t, a.history_layout.scroll_y, held)
}
