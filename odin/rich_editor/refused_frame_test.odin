#+build darwin
#+test
package rich_editor

import "core:testing"
import NS "core:sys/darwin/Foundation"
import gm "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import window "../../vendor/gekko/window"
import rc "../rich_commands"
import rp "../rich_paint"

Refused_Rig :: struct {
	owed: Owed_Rig,
	display: Fake_Display_Ctx,
	backend: window.Backend,
	win: window.Window,
	chrome_ok: bool,
}

@(private)
refusal_viewport :: proc(user: rawptr, metrics: window.Metrics, active: bool) -> Viewport {
	view := test_viewport(metrics.scale, active)
	view.metrics = metrics
	return view
}

@(private)
refused_chrome :: proc(user: rawptr, _: ^gm.Command, _: ^gm.Pass, _: [2]int, _: [2]f64) -> bool {
	return (^Refused_Rig)(user).chrome_ok
}

@(private)
refused_window_up :: proc(t: ^testing.T, r: ^Refused_Rig, allocator := context.allocator) -> bool {
	if !owed_rig_up(t, &r.owed, allocator) {return false}
	h := &r.owed.h
	// lifetime: the enclosing test owns the rig, including the window, timer and backend.
	r.backend = {data = &r.display, display = fake_display, quiesce = fake_quiesce}
	r.win = {b = &r.backend, phase = .Live, callbacks = true}
	h.win, h.active, h.ctx = &r.win, true, context
	h.client.viewport = refusal_viewport
	h.metrics, h.have_metrics = h.panel.vp.metrics, true
	h.renderer = gt.renderer(&r.owed.fx)
	return true
}

@(private)
refused_window_down :: proc(t: ^testing.T, r: ^Refused_Rig) {
	testing.expect_value(t, window.timer_release(&r.owed.h.timer), window.Timer_Error.None)
	owed_rig_down(t, &r.owed)
}

@(private)
refusal_draw :: proc(t: ^testing.T, r: ^Refused_Rig) -> bool {
	h, w, fx := &r.owed.h, &r.win, &r.owed.fx
	pixels := [2]int{h.metrics.pixel_w, h.metrics.pixel_h}
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(fx, &color, pixels, .Private), gt.Status.Ok) {return false}
	defer gt.release_color(&color)
	cmd: gt.Command
	if !testing.expect_value(t, gt.begin(fx, &cmd, &color, pixels), gt.Status.Ok) {return false}
	committed := false
	defer {
		if committed {gt.close(&cmd)} else {gt.discard(&cmd)}
	}
	pass, status := gt.pass(&cmd, .Clear)
	if !testing.expect_value(t, status, gt.Status.Ok) {return false}
	w.dirty, w.deferred_display, w.frame_deferral = false, false, .None
	w.in_draw, w.depth, w.draw_depth = true, 1, 1
	ok := host_draw(w, h, {renderer = h.renderer, metrics = h.metrics, pass = pass, command_buffer = gt.handle(&cmd), sequence = 1})
	w.in_draw, w.depth, w.draw_depth = false, 0, 0
	if !ok {return false}
	if w.frame_deferral == .Requested {
		w.frame_deferral, w.dirty, w.deferred_display = .Waiting, true, false
		return true
	}
	if !testing.expect_value(t, gt.commit(&cmd), gt.Status.Ok) {return false}
	committed = true
	testing.expect_value(t, gt.wait(&cmd), gt.Status.Ok)
	drain_slots(h)
	testing.expect(t, frames_drained(&h.frames))
	return true
}

@(test)
refused_frame_keeps_the_window :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for single in ([2]bool{true, false}) {
		r: Refused_Rig
		if !refused_window_up(t, &r) {return}
		defer refused_window_down(t, &r)
		h := &r.owed.h
		h.frames.single = single
		h.chrome.user, h.chrome.encode = &r, refused_chrome
		if !testing.expect(t, refusal_draw(t, &r), "chrome refusal ended the window") {return}
		testing.expect(t, !h.failed && !r.win.stopped && h.gate.refused && !h.frames.failed)
		testing.expect(t, frames_drained(&h.frames) && rp.ledger_idle(&h.painter.ledger))
		testing.expect_value(t, r.win.frame_deferral, window.Frame_Deferral.Waiting)
		h.gate.at = max(u64)
		service_body(h)
		settle(h, {redraw = true})
		testing.expect_value(t, r.display.displays, 0)
		h.gate.at = 0
		service_body(h)
		testing.expect_value(t, r.display.displays, 1)
		service_body(h)
		testing.expect(t, r.display.displays == 1, "retry repeated before its requested draw")
		for &slot in h.frames.slots {slot.state = .Reserved}
		if !testing.expect(t, refusal_draw(t, &r), "capacity deferral ended the window") {return}
		testing.expect(t, !h.failed && !h.frames.failed && !h.gate.asked && h.gate.strikes == 1, "capacity deferral lost the retry")
		testing.expect(t, h.gate.at > 0 && r.win.frame_deferral == .Waiting)
		h.gate.at = max(u64)
		service_body(h)
		testing.expect_value(t, r.display.displays, 1)
		h.frames.slots = {}
		service_body(h)
		testing.expect_value(t, r.display.displays, 1)
		h.gate.at = 0
		service_body(h)
		testing.expect_value(t, r.display.displays, 2)
		r.chrome_ok = true
		testing.expect(t, refusal_draw(t, &r))
		testing.expect(t, !h.gate.refused && !h.failed && !r.win.stopped)
	}
	for mode in 0..<3 {
		r: Refused_Rig
		session: Reading_Session
		if !refused_window_up(t, &r) {return}
		defer refused_window_down(t, &r)
		h := &r.owed.h
		h.frames.single = true
		h.chrome.user, h.chrome.encode = &r, refused_chrome
		switch mode {
		case 0: h.unattended = true
		case 1: h.layer.open = proc(rawptr, ^Panel, ^gm.Renderer) -> Error {return .None}
		case 2: h.session = &session
		}
		testing.expect(t, !refusal_draw(t, &r) && h.failed && r.win.stopped && !h.gate.refused)
	}
}

@(test)
viewport_error_outside_draw_keeps_the_window :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	fault := Fail_State{backing = context.allocator}
	r: Refused_Rig
	if !refused_window_up(t, &r, fail_allocator(&fault)) {return}
	defer refused_window_down(t, &r)
	h := &r.owed.h
	host_focus(&r.win, h, true)
	set_sel(&r.owed.doc, 0, 0)
	initial := panel_text(&r.owed.doc)
	if !testing.expect_value(t, dispatch(h.panel, {kind = .Mark, text = "に"}).err, Error.None) {return}
	if !testing.expect(t, marked_range(h.panel).present) {return}
	fault.fail_at = fault.count + 1
	window.focus_seed(&r.win, true, window.focus_state(&r.win).responder)
	host_focus(&r.win, h, false)
	testing.expect_value(t, h.configure_err, Error.Allocation)
	testing.expect(t, !h.failed && !r.win.stopped && h.gate.refused && r.win.frame_deferral == .None)
	testing.expect(t, marked_range(h.panel).present && h.panel.focused)
	testing.expect_value(t, rc.text(&h.panel.cmds), initial)
	testing.expect(t, refusal_draw(t, &r) && !h.gate.refused)
	testing.expect(t, !marked_range(h.panel).present && !h.panel.focused)
	testing.expect_value(t, rc.text(&h.panel.cmds), "に第一章")
}

@(test)
marked_host_only_defers_allocation_error :: proc(t: ^testing.T) {
	for use_native in ([2]bool{false, true}) {
		panel: Panel
		panel.comp.active = true
		// lifetime: the enclosing test owns panel through both result calls.
		h := Host{panel = &panel, unattended = true}
		apply := proc(h: ^Host, r: Result, use_native: bool) {
			if use_native {after_native(h, r)} else {settle(h, r)}
		}
		apply(&h, {err = .Allocation}, use_native)
		testing.expect(t, !h.failed && panel.comp.active, "allocation refusal keeps the mark")
		apply(&h, {err = .Native}, use_native)
		testing.expect(t, h.failed && h.err == .Native, "a live mark must not hide a native error")
	}
}
