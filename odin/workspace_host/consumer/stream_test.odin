#+test
#+build darwin
package main

// The shipped Stream pane and the consumer's reply source, driven through real
// strip keys and pointer events on offscreen frames. Service time is passed to
// stream_service_panes, as the native schedule does.

import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import demo "./demo"
import "emaki:composer"
import cn "emaki:composer/native"
import "emaki:document"
import pdf "emaki:pdf_source"
import re "emaki:rich_editor"
import host "emaki:workspace_host"
import sw "emaki:strip_window"
import "emaki:stream"

STREAM_PANE :: 5
STREAM_T0 :: u64(1_000_000)
KEY_A :: 0
KEY_Z :: 6
KEY_X :: 7
KEY_V :: 9
KEY_ENTER :: 36
KEY_HOME :: 115
KEY_ARROW_RIGHT :: 124

Stream_Probe :: struct {
	echo:    Echo,
	calls:   int,
	submits: int,
}

Stream_Board :: struct {
	value:  string,
	writes: int,
}

stream_probe_submitted :: proc(user: rawptr, index: int, key, id: u64, text: string) {
	p := (^Stream_Probe)(user)
	p.submits += 1
	echo_submitted(&p.echo, index, key, id, text)
}

stream_probe_service :: proc(user: rawptr, key: u64, now: u64) -> bool {
	p := (^Stream_Probe)(user)
	p.calls += 1
	return echo_service(&p.echo, key, now)
}

stream_board :: proc(p: ^Stream_Board) -> re.Clipboard {
	return {
		user = p,
		write = proc(user: rawptr, value: string) -> bool {
			p := (^Stream_Board)(user)
			copied, err := strings.clone(value)
			if err != nil {return false}
			delete(p.value)
			p.value = copied
			p.writes += 1
			return true
		},
		read = proc(user: rawptr) -> (string, bool, bool) {
			p := (^Stream_Board)(user)
			return p.value, len(p.value) > 0, true
		},
	}
}

// The interactive window's base panes with Stream last and focused.
stream_stage :: proc(t: ^testing.T, p: ^Stream_Probe, scale: int, board: ^Stream_Board = nil) -> (s: ^Stage, ok: bool) {
	base, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	storage: [host.MAX_PANES]host.Pane_Spec
	copy(storage[:], base[:])
	specs := interactive_specs(storage[:], len(base))
	echo_init(&p.echo, nil)
	cfg := host.Config{observer = {user = p, stream_submitted = stream_probe_submitted, stream_service = stream_probe_service}}
	if board != nil {cfg.clipboard = stream_board(board)}
	s, ok = stage_open(t, specs, scale, cfg)
	if !ok {return}
	p.echo.ws = &s.ws
	_ = stage_focus(t, s, STREAM_PANE)
	return
}

stream_press :: proc(t: ^testing.T, s: ^Stage, code: u16, text: string = "", mods: sw.Mods = {}) {
	s.now += 100
	testing.expectf(t, sw.host_key(&s.app.host, {code = code, text = text, mods = mods}, s.now), "key %d was not handled", code)
}

// "hi"
stream_type_hi :: proc(t: ^testing.T, s: ^Stage) {
	stream_press(t, s, 4, "h")
	stream_press(t, s, 34, "i")
}

stream_entry :: proc(t: ^testing.T, b: ^host.Pane_Box, index: uint) -> composer.History_Entry {
	e, ok := composer.controller_history_entry_at(&b.stream.controller, index)
	testing.expect(t, ok, "missing history entry")
	return e
}

stream_count :: proc(b: ^host.Pane_Box) -> uint {
	return composer.controller_history_count(&b.stream.controller)
}

stream_draft :: proc(b: ^host.Pane_Box) -> string {
	return composer.controller_draft(&b.stream.controller)
}

// Pixels that differ inside a rectangle in window points, one pixel inward.
stream_changed :: proc(s: ^Stage, a, b: []u8, x, y, w, h: f64) -> (n: int) {
	k := s.m.scale
	for py in int(y * k) + 1 ..< min(int((y + h) * k) - 1, s.m.pixel_h) {
		for px in int(x * k) + 1 ..< min(int((x + w) * k) - 1, s.m.pixel_w) {
			i := (py * s.m.pixel_w + px) * 4
			if string(a[i:i + 4]) != string(b[i:i + 4]) {n += 1}
		}
	}
	return
}

stream_outside_changed :: proc(s: ^Stage, a, b: []u8, body: [4]f64) -> (n: int) {
	k := s.m.scale
	x0, y0 := int(body[0] * k) - 1, int(body[1] * k) - 1
	x1, y1 := int((body[0] + body[2]) * k) + 1, int((body[1] + body[3]) * k) + 1
	for py in 0 ..< s.m.pixel_h {
		for px in 0 ..< s.m.pixel_w {
			if px >= x0 && px < x1 && py >= y0 && py < y1 {continue}
			i := (py * s.m.pixel_w + px) * 4
			if string(a[i:i + 4]) != string(b[i:i + 4]) {n += 1}
		}
	}
	return
}

stream_journey :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	p: Stream_Probe
	defer echo_destroy(&p.echo)
	s, ok := stream_stage(t, &p, scale)
	if !ok {return}
	defer stage_close(t, s)
	b := s.ws.boxes[STREAM_PANE]
	body := [4]f64{b.body.x, b.body.y, b.body.w, b.body.h}
	half := b.body.h / 2
	empty := stage_frame(t, s)
	defer delete(empty)

	stream_type_hi(t, s)
	testing.expect_value(t, stream_draft(b), "hi")
	typed := stage_frame(t, s)
	defer delete(typed)
	if len(empty) == 0 || len(typed) != len(empty) {return}
	testing.expect(t, stream_changed(s, empty, typed, body[0], body[1] + half, body[2], half) > 0, "no input ink")
	testing.expect_value(t, stream_changed(s, empty, typed, body[0], body[1], body[2], half), 0)

	stream_press(t, s, KEY_ENTER, "\r", {.Command})
	testing.expect_value(t, p.submits, 1)
	if !testing.expect_value(t, stream_count(b), 2) {return}
	user := stream_entry(t, b, 0)
	testing.expect_value(t, user.id, 0)
	testing.expect_value(t, user.role, stream.Role.User)
	testing.expect_value(t, user.content, "hi")
	testing.expect_value(t, stream_draft(b), "")
	sent := stage_frame(t, s)
	defer delete(sent)
	if len(sent) != len(empty) {return}
	testing.expect_value(t, stream_changed(s, empty, sent, body[0], body[1] + half, body[2], half), 0)
	testing.expect(t, stream_changed(s, empty, sent, body[0], body[1], body[2], 24) > 0, "no history ink")

	host.stream_service_panes(&s.ws, STREAM_T0)
	host.stream_service_panes(&s.ws, STREAM_T0 + 299)
	testing.expect_value(t, stream_entry(t, b, 1).content, "")
	testing.expect(t, stream_entry(t, b, 1).streaming)
	// A draft typed while the reply is pending stays.
	stream_press(t, s, 7, "x")
	host.stream_service_panes(&s.ws, STREAM_T0 + 300)
	testing.expect_value(t, stream_entry(t, b, 1).content, "Echo: ")
	testing.expect(t, stream_entry(t, b, 1).streaming)
	host.stream_service_panes(&s.ws, STREAM_T0 + 300)
	testing.expect_value(t, stream_entry(t, b, 1).content, "Echo: hi")
	testing.expect(t, !stream_entry(t, b, 1).streaming)
	testing.expect_value(t, stream_draft(b), "x")
	calls := p.calls
	testing.expect_value(t, calls, 4)
	host.stream_service_panes(&s.ws, STREAM_T0 + 400)
	testing.expect_value(t, p.calls, calls)
	replied := stage_frame(t, s)
	defer delete(replied)
	if len(replied) != len(empty) {return}
	testing.expect(t, stream_changed(s, sent, replied, body[0], body[1], body[2], half) > 0, "the reply is not painted")
	testing.expect_value(t, stream_outside_changed(s, empty, replied, body), 0)
}

@(test)
stream_journey_at_1x :: proc(t: ^testing.T) {stream_journey(t, 1)}

@(test)
stream_journey_at_2x :: proc(t: ^testing.T) {stream_journey(t, 2)}

@(test)
stream_pane_close_in_flight :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: Stream_Probe
	defer echo_destroy(&p.echo)
	s, ok := stream_stage(t, &p, 1)
	if !ok {return}
	defer stage_close(t, s)
	b := s.ws.boxes[STREAM_PANE]
	key := s.ws.dec_keys[STREAM_PANE]
	stream_type_hi(t, s)
	stream_press(t, s, KEY_ENTER, "\r", {.Command})
	reply := stream_entry(t, b, 1).id
	host.stream_service_panes(&s.ws, STREAM_T0)
	testing.expect_value(t, p.calls, 1)

	s.now += 100
	testing.expect_value(t, sw.host_close_pane(&s.app.host, b.host_id, s.now), sw.Host_Status.Ok)
	stage_refresh(t, s)
	host.stream_service_panes(&s.ws, STREAM_T0 + 1000)
	testing.expect_value(t, p.calls, 1)
	applied, err := host.stream_append(&s.ws, key, reply, "late")
	testing.expect(t, !applied && (err == .No_Pane || err == .Stale))

	other := stage_focus(t, s, 0)
	testing.expect(t, other.placement.visible)
	testing.expect(t, !s.ws.failed)
}

@(test)
stream_window_close_in_flight :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: Stream_Probe
	defer echo_destroy(&p.echo)
	s, ok := stream_stage(t, &p, 1)
	if !ok {return}
	stream_type_hi(t, s)
	stream_press(t, s, KEY_ENTER, "\r", {.Command})
	host.stream_service_panes(&s.ws, STREAM_T0)
	testing.expect_value(t, p.calls, 1)
	testing.expect_value(t, len(p.echo.jobs), 1)
	stage_close(t, s)
	testing.expect_value(t, p.calls, 1)
}

@(test)
stream_is_last_and_keeps_the_rest :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	doc, open_err, resource := demo.open()
	if !testing.expect(t, open_err == .None && resource == .None) {return}
	defer pdf.close(&doc)
	base, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	testing.expect_value(t, len(base), 5)
	storage: [host.MAX_PANES]host.Pane_Spec
	copy(storage[:], base[:])
	storage[5] = {kind = .Reader, title = "Reader", width = base[0].width}
	storage[6] = {kind = .Catalog, title = "Catalog", width = base[0].width}
	storage[7] = {kind = .Scans, title = "Scans", width = base[0].width}
	specs := interactive_specs(storage[:], 8)
	if !testing.expect_value(t, len(specs), 9) {return}
	testing.expect_value(t, specs[8].kind, host.Kind.Stream)
	for spec, i in base {testing.expect_value(t, specs[i].kind, spec.kind)}

	s, ok := stage_open(t, specs, 1, consumer_config("", "", &doc, pdf.page_source(doc)))
	if !ok {return}
	defer stage_close(t, s)
	stage_refresh(t, s)
	digits := [9]u16{18, 19, 20, 21, 23, 22, 26, 28, 25}
	for i in ([9]int{7, 8, 0, 1, 2, 3, 4, 5, 6}) {
		s.now += 100
		testing.expect(t, host.focus_command(&s.ws, {kind = .Down, modifiers = {.Command}, key_code = digits[i]}, s.now))
		stage_refresh(t, s)
		testing.expectf(t, s.ws.boxes[i].focused, "digit %d did not focus pane %d", i + 1, i)
	}
}

@(test)
stream_clipboard_and_undo :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: Stream_Probe
	board: Stream_Board
	defer echo_destroy(&p.echo)
	defer delete(board.value)
	s, ok := stream_stage(t, &p, 1, &board)
	if !ok {return}
	defer stage_close(t, s)
	b := s.ws.boxes[STREAM_PANE]
	codes := [5]u16{4, 14, 37, 37, 31}
	for letter, i in ([5]string{"h", "e", "l", "l", "o"}) {
		stream_press(t, s, codes[i], letter)
	}
	testing.expect_value(t, stream_draft(b), "hello")
	stream_press(t, s, KEY_A, "a", {.Command})
	stream_press(t, s, KEY_X, "x", {.Command})
	testing.expect_value(t, board.value, "hello")
	testing.expect_value(t, board.writes, 1)
	testing.expect_value(t, stream_draft(b), "")
	stream_press(t, s, KEY_V, "v", {.Command})
	testing.expect_value(t, stream_draft(b), "hello")
	stream_press(t, s, KEY_Z, "z", {.Command})
	testing.expect_value(t, stream_draft(b), "")
	stream_press(t, s, KEY_Z, "Z", {.Command, .Shift})
	testing.expect_value(t, stream_draft(b), "hello")

	stream_press(t, s, KEY_HOME)
	stream_press(t, s, KEY_ARROW_RIGHT, "", {.Shift})
	stream_press(t, s, KEY_ARROW_RIGHT, "", {.Shift})
	want := document.Selection{0, 2}
	testing.expect_value(t, composer.controller_selection(&b.stream.controller), want)
	stream_press(t, s, KEY_ARROW_RIGHT)
	stage_refresh(t, s)

	from, _, from_ok := cn.draft_caret_rect(&b.stream.adapter, 0)
	to, _, to_ok := cn.draft_caret_rect(&b.stream.adapter, 2)
	if !testing.expect(t, from_ok && to_ok) {return}
	start := [2]f64{from.x, from.y + from.height / 2}
	end := [2]f64{to.x, to.y + to.height / 2}
	lasso_pointer_at(s, .Down, start, 1)
	lasso_pointer_at(s, .Move, end, 1)
	lasso_pointer_at(s, .Up, end, 1)
	testing.expect_value(t, composer.controller_selection(&b.stream.controller), want)

	_ = stage_focus(t, s, 0)
	testing.expect_value(t, b.tier, sw.Tier.Offscreen)
	_ = stage_focus(t, s, STREAM_PANE)
	testing.expect_value(t, stream_draft(b), "hello")
	testing.expect(t, composer.controller_focused(&b.stream.controller))
}
