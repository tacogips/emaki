#+build darwin
#+test
package viewer_test

// Hidden read-only viewer check. The run is unattended: the window is created but never
// ordered, shown, made key or activated. Events are sent synchronously to the exact
// native view of the owned window from Gekko's unattended service (one phase per
// service turn, each gated on an observed completed frame). No timer, no window
// enumeration, no posted event and no system clipboard (a local sink only).

import "base:intrinsics"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import "../../odin/lasso"
import native "../../odin/document_host/native"
import win "../../vendor/gekko/window"

TITLE :: "Emaki read-only viewer check"
BODY :: "# 東京😀\nexcluded\nSecond line of text"
TURN_BUDGET :: 4000
// Deliberately conflicting activation flag, used only by rejection controls that are
// refused before any native setup.
CONFLICT :: true

Probe :: struct {
	turns, phase, copies: int,
	mark: u32, // finished frames when the last phase acted
	exact, passive, cleared, copied_pick, picked: bool,
	results, cancelled, after_escape, after_blur: int,
	blur_transition: bool, // the delegate notification produced a real cancellation
	exhausted, not_inert: bool,
	forbidden0: u32,
	calls_after_stop: int,
	stopped: bool,
}

capture :: proc(user: rawptr, text: string) -> bool {
	p := (^Probe)(user)
	p.copies += 1
	switch p.copies {
	case 1: p.exact = text == BODY
	case 2: p.copied_pick = text == "# 東京😀\nSecond line of text"
	}
	return true
}

capture_stroke :: proc(user: rawptr, e: lasso.Event) {
	p := (^Probe)(user)
	if e.kind == .Emitted {
		p.results += 1
		p.picked = len(e.selection.text) > 0 && e.token != 0
	}
	if e.kind == .Cancelled {p.cancelled += 1}
}

mouse :: proc(v: ^NS.Object, num: NS.Integer, kind: AK.EventType, x, y: f64, flags: AK.EventModifierFlags, n: NS.Integer) {
	ev := AK.Event.mouseEventWithType(kind, {x, y}, flags, 0, num, nil, n, 1, 1)
	#partial switch kind {
	case .LeftMouseDown: intrinsics.objc_send(nil, v, "mouseDown:", ev)
	case .LeftMouseUp: intrinsics.objc_send(nil, v, "mouseUp:", ev)
	case: intrinsics.objc_send(nil, v, "mouseDragged:", ev)
	}
}

OPTION :: transmute(AK.EventModifierFlags)u64(1 << 19)

// Only the first point of an Option stroke: the capture stays unfinished.
begin_stroke :: proc(v: ^NS.Object, num: NS.Integer) {
	mouse(v, num, .LeftMouseDown, 1, 419, OPTION, 10)
}

full_stroke :: proc(v: ^NS.Object, num: NS.Integer) {
	points := [8][2]f64{{1, 419}, {600, 419}, {600, 404}, {-10, 404}, {-10, 376}, {600, 376}, {600, 362}, {-10, 362}}
	for xy, j in points {
		kind := AK.EventType.LeftMouseDragged
		flags: AK.EventModifierFlags
		if j == 0 {kind, flags = .LeftMouseDown, OPTION}
		if j == len(points) - 1 {kind = .LeftMouseUp}
		mouse(v, num, kind, xy.x, xy.y, flags, NS.Integer(j + 10))
	}
}

escape :: proc(v: ^NS.Object, num: NS.Integer) {
	esc := AK.Event.keyEventWithType(.KeyDown, {0, 0}, {}, 0, num, nil, NS.AT("\u001b"), NS.AT("\u001b"), false, 53)
	intrinsics.objc_send(nil, v, "keyDown:", esc)
}

// One service turn. Nothing runs unless a new frame completed since the last phase.
drive :: proc(user: rawptr, w: ^win.Window) {
	p := (^Probe)(user)
	NS.scoped_autoreleasepool()
	if p.stopped {p.calls_after_stop += 1;return}
	p.turns += 1
	if p.turns > TURN_BUDGET {
		p.exhausted, p.stopped = true, true
		win.request_close(w)
		return
	}
	snap := win.gpu_snapshot(w)
	if snap.failed != 0 {p.stopped = true;win.request_close(w);return}
	if snap.finished == 0 || (p.phase > 0 && snap.finished <= p.mark) {return}
	st := win.unattended_window_state(w)
	if st.visible || st.key || st.main || !win.unattended_process_inert() {p.not_inert = true}
	view := (^NS.Object)(win.native_view(w))
	num, _ := win.native_window_number(w)
	n := NS.Integer(num)
	if view == nil {p.stopped = true;win.request_close(w);return}
	p.mark = snap.finished
	switch p.phase {
	case 0: // click: the viewer takes its own host focus, never the native one
		mouse(view, n, .LeftMouseDown, 10, 410, {}, 1)
		mouse(view, n, .LeftMouseUp, 10, 410, {}, 2)
	case 1: // select all, rejected read-only replacement, exact-copy
		intrinsics.objc_send(nil, view, "selectAll:", rawptr(nil))
		intrinsics.objc_send(nil, view, "insertText:replacementRange:", NS.id(NS.AT("X")), NS._NSRange{0, 1})
		intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
	case 2: full_stroke(view, n)
	case 3: // no passive copy; Command-C copies the picked lines; clearing copies nothing
		p.passive = p.copies == 1
		cmd := transmute(AK.EventModifierFlags)NS.UInteger(1 << 20)
		key := AK.Event.keyEventWithType(.KeyDown, {0, 0}, cmd, 0, n, nil, NS.AT("c"), NS.AT("c"), false, 8)
		intrinsics.objc_send(nil, view, "keyDown:", key)
		intrinsics.objc_send(nil, view, "cancelOperation:", rawptr(nil))
		intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
		p.cleared = p.copies == 2
	case 4: // fresh stroke cancelled by a double Escape (one cancellation)
		begin_stroke(view, n)
		escape(view, n)
		escape(view, n) // no duplicate cancellation
	case 5: // blur: no native focus is acquired, so Gekko reports no transition
		p.after_escape = p.cancelled
		begin_stroke(view, n)
		delegate := intrinsics.objc_send(^NS.Object, win.native_window(w), "delegate")
		note := NS.Notification.notificationWithName_object(NS.AT("NSWindowDidResignKeyNotification"), NS.id(win.native_window(w)))
		before := p.cancelled
		if delegate != nil {intrinsics.objc_send(nil, delegate, "windowDidResignKey:", note)}
		p.blur_transition = p.cancelled > before
		if !p.blur_transition { // the same cancel path without a focus transition
			intrinsics.objc_send(nil, view, "cancelOperation:", rawptr(nil))
		}
	case 6: // close with an unfinished capture
		p.after_blur = p.cancelled
		begin_stroke(view, n)
	case 7:
		p.stopped = true
		win.request_close(w)
	}
	p.phase += 1
}

@(test)
open_copy_close :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p := Probe{forbidden0 = win.unattended_forbidden_count()}
	r := native.run_viewer({text = BODY, language = .Markdown}, {title = TITLE, width = 640, height = 420, unattended = true},
		{&p, capture}, {&p, capture_stroke}, retain_lasso = true, driver = {&p, drive})
	testing.expect(t, r.ok && r.safe)
	testing.expect(t, !p.exhausted)
	testing.expect_value(t, p.phase, 8)
	testing.expect(t, !p.not_inert)
	testing.expect_value(t, win.unattended_forbidden_count(), p.forbidden0)
	testing.expect_value(t, p.calls_after_stop, 0)
	testing.expect_value(t, r.window.gpu.failed, u32(0))
	testing.expect(t, r.window.gpu.submitted >= 3 && r.window.gpu.submitted == r.window.gpu.finished)
	testing.expect(t, r.window.gpu.finished == r.window.gpu.completed)
	testing.expect(t, p.copies == 2 && p.exact && p.passive && p.cleared && p.copied_pick)
	testing.expect_value(t, p.results, 1)
	testing.expect_value(t, p.after_escape, 1)
	testing.expect_value(t, p.after_blur, 2)
	testing.expect_value(t, p.cancelled, 3)
	testing.expect(t, p.picked)
}

@(test)
conflicting_flags_rejected_before_appkit :: proc(t: ^testing.T) {
	p := Probe{}
	cases := [3]win.Config {
		{title = TITLE, width = 640, height = 420, unattended = true, activate = CONFLICT},
		{title = TITLE, width = 640, height = 420, activate = CONFLICT}, // a driver needs unattended
		{title = TITLE, width = 640, height = 420}, // visible interactive config with a driver
	}
	for c, i in cases {
		r := native.run_viewer({text = BODY, language = .Markdown}, c, driver = {&p, drive})
		testing.expectf(t, !r.ok && r.safe && r.window.failure == .Bad_Config, "case %d", i)
	}
	// Mixed flags are rejected even without a driver.
	r := native.run_viewer({text = BODY, language = .Markdown}, {title = TITLE, width = 640, height = 420, unattended = true, activate = CONFLICT})
	testing.expect(t, !r.ok && r.safe && r.window.failure == .Bad_Config)
	testing.expect_value(t, p.turns, 0)
	testing.expect_value(t, p.phase, 0)
}
