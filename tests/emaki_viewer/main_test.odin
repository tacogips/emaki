#+build darwin
#+test
package emaki_viewer_test

import "base:intrinsics"
import "core:math"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import "../../odin/document"
import native "../../odin/document_host/native"
import field "../../vendor/gekko/text_field"
import ime "../../vendor/gekko/ime"
import win "../../vendor/gekko/window"

WINDOW :: win.Config{title = "Emaki viewer controls", width = 640, height = 420, unattended = true}

Probe :: struct {
	t: ^testing.T, // lifetime: owns assertions through the synchronous test
	ctl: native.Viewer_Source,
	mark: u32,
	turns, phase, actions, keys, shortcuts, pane_draws, releases, resizes, enters, leaves: int,
	seen_ink: bool,
	place: native.Place,
	width: f64,
	slot: field.Slot,
	editor: field.Field,
	replacement: native.Replace_Outcome,
}

probe_strip :: proc(user: rawptr, f: ^native.Area_Frame) -> bool {
	p := (^Probe)(user)
	p.seen_ink ||= f.ink.background == {0, 0, 0, 1}
	return true
}

probe_pane :: proc(user: rawptr, f: ^native.Area_Frame) -> bool {
	p := (^Probe)(user)
	p.pane_draws += 1
	testing.expect(p.t, f.rect.x > 0 && f.rect.width > 0)
	return true
}

probe_release :: proc(user: rawptr) {
	(^Probe)(user).releases += 1
}

probe_resize :: proc(user: rawptr, width: f64) {
	p := (^Probe)(user)
	p.resizes += 1
	p.width = width
}

probe_action :: proc(user: rawptr, s: native.Selected) {
	p := (^Probe)(user)
	p.actions += 1
	testing.expect(p.t, s.in_source && !s.picked)
	testing.expect(p.t, s.text == "MMMM", "strip-offset selection")
	if testing.expect_value(p.t, len(s.ranges), 1) {
		testing.expect(p.t, s.ranges[0] == document.Range{5, 9}, "strip-offset selection range")
	}
	refused, _ := native.replace_source(&p.ctl, {version = 2, source = {text = "replacement inside callback"}})
	testing.expect_value(p.t, refused, native.Replace_Outcome.Blocked)
}

probe_key :: proc(user: rawptr, key: native.Area_Key) -> bool {
	p := (^Probe)(user)
	p.keys += 1
	return key.code != 53
}

probe_shortcut :: proc(user: rawptr, key: native.Area_Key) -> bool {
	if key.rune != 's' {return false}
	(^Probe)(user).shortcuts += 1
	return true
}

probe_focus :: proc(user: rawptr, gained: bool, view: rawptr) -> bool {
	p := (^Probe)(user)
	if gained {
		p.enters += 1
		if field.slot_init(&p.slot, view) != .None {return false}
		done, err := field.slot_show(&p.slot, &p.editor)
		return done && err == .None
	}
	p.leaves += 1
	done, err := field.slot_show(&p.slot, nil, .Commit)
	return done && err == .None && field.slot_destroy(&p.slot) == .None
}

mouse :: proc(view: ^NS.Object, num: NS.Integer, kind: AK.EventType, x, y: f64, clicks: NS.Integer = 1) {
	event := AK.Event.mouseEventWithType(kind, {x, 420 - y}, {}, 0, num, nil, 1, clicks, 1)
	#partial switch kind {
	case .LeftMouseDown: intrinsics.objc_send(nil, view, "mouseDown:", event)
	case .LeftMouseUp: intrinsics.objc_send(nil, view, "mouseUp:", event)
	case .LeftMouseDragged: intrinsics.objc_send(nil, view, "mouseDragged:", event)
	}
}

key :: proc(view: ^NS.Object, num: NS.Integer, code: u16, chars: ^NS.String) {
	event := AK.Event.keyEventWithType(.KeyDown, {0, 0}, {}, 0, num, nil, chars, chars, false, code)
	intrinsics.objc_send(nil, view, "keyDown:", event)
}

ready_turn :: proc(p: ^Probe, w: ^win.Window) -> bool {
	p.turns += 1
	if p.turns > 4000 {
		testing.expect(p.t, false, "unattended viewer did not reach its final turn")
		win.request_close(w)
		return false
	}
	snap := win.gpu_snapshot(w)
	if snap.finished <= p.mark {return false}
	p.mark = snap.finished
	return true
}

drive_chrome :: proc(user: rawptr, w: ^win.Window) {
	p := (^Probe)(user)
	NS.scoped_autoreleasepool()
	if !ready_turn(p, w) {return}
	view := (^NS.Object)(win.native_view(w))
	n, _ := win.native_window_number(w)
	num := NS.Integer(n)
	switch p.phase {
	case 0:
		testing.expect(p.t, native.viewer_window(&p.ctl) == w)
		mouse(view, num, .LeftMouseDown, 1, 70)
		mouse(view, num, .LeftMouseDragged, 200, 70)
		mouse(view, num, .LeftMouseUp, 200, 70)
		testing.expect(p.t, native.viewer_act(&p.ctl), "strip-offset selection invokes action")
		dark := native.DEFAULT_INK
		dark.background, dark.text = {0, 0, 0, 1}, {1, 1, 1, 1}
		testing.expect(p.t, native.viewer_set_ink(&p.ctl, dark))
	case 1:
		testing.expect(p.t, p.seen_ink)
		// The second text row ends above y=84, where its action button starts.
		mouse(view, num, .LeftMouseDown, 82, 94)
		mouse(view, num, .LeftMouseUp, 82, 94)
		testing.expect_value(p.t, p.actions, 2)
		// Read within a long wrapped paragraph, away from the document end.
		testing.expect(p.t, native.viewer_go(&p.ctl, {1200, 7}))
	case 2:
		place, ok := native.viewer_place(&p.ctl)
		testing.expect(p.t, ok)
		p.place = place
		testing.expect(p.t, native.viewer_set_pane(&p.ctl, true))
	case 3:
		shown, drawer, width, ok := native.viewer_pane(&p.ctl)
		testing.expect(p.t, ok && shown && !drawer && width == 300)
		mouse(view, num, .LeftMouseDown, 337, 100)
		mouse(view, num, .LeftMouseDragged, 280, 100)
		mouse(view, num, .LeftMouseUp, 280, 100)
		testing.expect_value(p.t, p.resizes, 1)
		testing.expect_value(p.t, p.width, 357.0)
	case 4:
		_, _, width, _ := native.viewer_pane(&p.ctl)
		testing.expect_value(p.t, width, 357.0)
		mouse(view, num, .LeftMouseDown, 280, 100, 2)
		mouse(view, num, .LeftMouseUp, 280, 100, 2)
		testing.expect_value(p.t, p.resizes, 2)
		testing.expect_value(p.t, p.width, 300.0)
	case 5:
		mouse(view, num, .LeftMouseDown, 500, 100)
		mouse(view, num, .LeftMouseUp, 500, 100)
		at, ok := native.viewer_focused(&p.ctl)
		testing.expect(p.t, ok && at == .Pane)
		key(view, num, 1, NS.AT("s"))
		key(view, num, 0, NS.AT("a"))
		key(view, num, 53, NS.AT("\u001b"))
		testing.expect_value(p.t, p.keys, 2)
	case 6:
		at, ok := native.viewer_focused(&p.ctl)
		testing.expect(p.t, ok && at == .Document)
		testing.expect(p.t, native.viewer_set_pane(&p.ctl, false))
	case 7:
		place, ok := native.viewer_place(&p.ctl)
		testing.expect(p.t, ok)
		testing.expect(p.t, place == p.place, "the document place survives the pane round trip")
		win.request_close(w)
	}
	p.phase += 1
	if p.phase < 8 {native.viewer_redraw(&p.ctl)}
}

@(test)
viewer_strip_selection_and_pane :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	body: [6000]u8
	for &b in body {b = 'a'}
	copy(body[:], "MMMM\nMMMM\n")
	p := Probe{t = t}
	result := native.run_viewer_with(&p.ctl, {version = 1, source = {text = string(body[:])}}, WINDOW, {
		driver = {&p, drive_chrome},
		strip = {area = {user = &p, draw = probe_strip}, height = 40},
		pane = {area = {user = &p, draw = probe_pane, key = probe_key, released = probe_release}, resized = probe_resize},
		action = {"Share", &p, probe_action},
		shortcut = {&p, probe_shortcut},
	})
	testing.expect(t, result.ok && result.safe)
	testing.expect_value(t, p.phase, 8)
	testing.expect_value(t, p.actions, 2)
	testing.expect_value(t, p.shortcuts, 1)
	testing.expect_value(t, p.releases, 1)
	testing.expect(t, p.pane_draws >= 3)
	saved, have := result.place.?
	testing.expect(t, have && saved == p.place)
	testing.expect(t, !native.viewer_redraw(&p.ctl))
}

drive_lease :: proc(user: rawptr, w: ^win.Window) {
	p := (^Probe)(user)
	NS.scoped_autoreleasepool()
	if !ready_turn(p, w) {return}
	view := (^NS.Object)(win.native_view(w))
	switch p.phase {
	case 0:
		testing.expect(p.t, native.viewer_focus_to(&p.ctl, .Pane))
	case 1:
		at, ok := native.viewer_focused(&p.ctl)
		testing.expect(p.t, ok && at == .Pane && field.slot_active(&p.slot) == &p.editor)
		body := "日本"
		chars := NS.String.alloc()->initWithBytes(raw_data(body), NS.UInteger(len(body)), NS.UTF8StringEncoding)
		if testing.expect(p.t, chars != nil) {
			intrinsics.objc_send(nil, view, "insertText:replacementRange:", NS.id(chars), NS._NSRange{NS.UInteger(ime.NOT_FOUND), 0})
			chars->release()
		}
		testing.expect_value(p.t, field.text(&p.editor), "日本")
		p.replacement, _ = native.replace_source(&p.ctl, {version = 2, source = {text = "new text"}})
	case 2:
		testing.expect_value(p.t, p.replacement, native.Replace_Outcome.Committed)
		win.request_close(w)
	}
	p.phase += 1
}

@(test)
viewer_lends_and_recovers_text_field :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p := Probe{t = t}
	if !testing.expect_value(t, field.init(&p.editor, {limit = 64, resolve = .Commit}, {}, ""), field.Error.None) {return}
	r := native.run_viewer_with(&p.ctl, {version = 1, source = {text = "previous text"}}, WINDOW, {
		driver = {&p, drive_lease},
		pane = {area = {user = &p, draw = probe_pane, takes_view = true, focus = probe_focus, released = probe_release}, shown = true},
	})
	testing.expect(t, r.ok && r.safe, "lent view is returned at quiesce")
	testing.expect_value(t, p.phase, 3)
	testing.expect_value(t, p.enters, 1)
	testing.expect(t, p.leaves == 1, "lent view is returned at quiesce")
	testing.expect_value(t, p.releases, 1)
	if r.safe {testing.expect_value(t, field.destroy(&p.editor), field.Error.None)}
}

@(test)
viewer_refuses_bad_options :: proc(t: ^testing.T) {
	for o in ([6]native.Viewer_Options{
		{action = {label = "x"}},
		{action = {label = "x\ny", receive = probe_action}},
		{strip = {height = -1}},
		{strip = {height = 2}},
		{pane = {min = 400, max = 300}},
		{pane = {area = {draw = probe_pane, takes_view = true}, shown = true}},
	}) {
		got := native.run_viewer_with(nil, {}, WINDOW, o)
		testing.expect(t, !got.ok && got.safe && got.window.failure == .Bad_Config)
	}
	ink := native.DEFAULT_INK
	ink.text[0] = math.QNAN_F32
	got := native.run_viewer_with(nil, {}, WINDOW, {ink = ink})
	testing.expect(t, !got.ok && got.safe && got.window.failure == .Bad_Config)
}

legacy_copy :: proc(user: rawptr, selected: string) -> bool {
	p := (^Probe)(user)
	p.actions += 1
	testing.expect_value(p.t, selected, "legacy copy")
	return true
}

drive_legacy :: proc(user: rawptr, w: ^win.Window) {
	p := (^Probe)(user)
	if !ready_turn(p, w) {return}
	NS.scoped_autoreleasepool()
	view := (^NS.Object)(win.native_view(w))
	n, _ := win.native_window_number(w)
	mouse(view, NS.Integer(n), .LeftMouseDown, 10, 15)
	mouse(view, NS.Integer(n), .LeftMouseUp, 10, 15)
	intrinsics.objc_send(nil, view, "selectAll:", rawptr(nil))
	intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
	win.request_close(w)
}

@(test)
viewer_legacy_copy :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p := Probe{t = t}
	r := native.run_viewer({text = "legacy copy"}, WINDOW, {&p, legacy_copy}, driver = {&p, drive_legacy})
	testing.expect(t, r.ok && r.safe && r.place == nil && r.pane_width == 0)
	testing.expect_value(t, p.actions, 1)
}
