#+build darwin
package emaki_workspace_host

import "base:intrinsics"
import "base:runtime"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import win "../../vendor/gekko/window"
import sw "../strip_window"
import dec "./decision"

pointer_selector :: proc "c" (self: rawptr, sel: NS.SEL, event: ^AK.Event) {
	context = runtime.default_context()
	if event == nil {return}
	w := client_scope(self)
	if w == nil {return}
	context = w.ctx
	defer win.dispatch_end(w)
	app := (^sw.App)(w.user)
	ws := (^Workspace)(app.cfg.user)
	if ws == nil || ws.app != app || app.win != w || rawptr(app.native.view) != self || ws.closed || ws.failed {return}
	synthetic := win.synthetic_event(w) == rawptr(event)
	if app.cfg.smoke && !synthetic {return}
	NS.scoped_autoreleasepool()
	now := sw.now_ms(app)
	defer {
		drain_pointer(ws,now)
		service_space(ws)
		sw.timer_ensure(app)
	}
	if sel == intrinsics.objc_find_selector("magnifyWithEvent:") {
		if ws.st.stopped || !ws.st.active || dec.blocked(&ws.st) || ws.pointer.driving || ws.pointer.draining || app.host.busy {return}
		mag := intrinsics.objc_send(f64,(^NS.Object)(event),"magnification")
		if finite64(mag) {_ = sw.host_pinch(&app.host,transmute(u64)event->phase() & 1 != 0,mag,now)}
		return
	}
	raw := 0
	phase := sw.Pointer_Phase.Move
	hover := false
	switch sel {
	case intrinsics.objc_find_selector("mouseDown:"): phase = .Down
	case intrinsics.objc_find_selector("mouseDragged:"):
	case intrinsics.objc_find_selector("mouseMoved:"): hover = true
	case intrinsics.objc_find_selector("mouseUp:"): phase = .Up
	case intrinsics.objc_find_selector("rightMouseDown:"): phase,raw = .Down,1
	case intrinsics.objc_find_selector("rightMouseDragged:"): raw = 1
	case intrinsics.objc_find_selector("rightMouseUp:"): phase,raw = .Up,1
	case intrinsics.objc_find_selector("otherMouseDown:"),intrinsics.objc_find_selector("otherMouseDragged:"),intrinsics.objc_find_selector("otherMouseUp:"):
		raw = intrinsics.objc_send(int,(^NS.Object)(event),"buttonNumber")
		if raw < 2 || raw >= 64 {
			// Even an unsupported button can independently report that the
			// primary button was lost while a child owns capture.
			mask := intrinsics.objc_send(u64,(^NS.Object)(intrinsics.objc_find_class("NSEvent")),"pressedMouseButtons")
			if mask & 1 == 0 && app.host.child_cap.active {
				queue_terminal(ws,{},-1,true)
			}
			return
		}
		if sel == intrinsics.objc_find_selector("otherMouseDown:") {phase = .Down}
		if sel == intrinsics.objc_find_selector("otherMouseUp:") {phase = .Up}
	case: return
	}
	mask := intrinsics.objc_send(u64,(^NS.Object)(intrinsics.objc_find_class("NSEvent")),"pressedMouseButtons")
	if synthetic && raw == 0 {mask = 1 if phase != .Up && !hover else 0}
	x,y,ok := win.event_point(app.native.view,event)
	if !ok || !finite64(x) || !finite64(y) {
		queue_terminal(ws,{},-1,true)
		return
	}
	flags := transmute(u64)event->modifierFlags()
	p := sw.Pointer_In{phase=phase,pos={x,y},any_button=mask!=0,mods=sw.mods_of_window(win.modifiers_from_flags(flags))}
	if raw == 1 {p.button = .Right} else if raw == 2 {p.button = .Middle} else if raw > 2 {p.button = .Other}
	if phase != .Move {p.click_count = u32(clamp(int(event->clickCount()),0,int(max(u32))))}
	lost := mask & 1 == 0 && !(phase == .Up && raw == 0)
	if phase == .Up {
		queue_terminal(ws,p,raw,lost)
		return
	}
	if hover && app.host.child_cap.active && !lost {return}
	if phase == .Down {
		if app.host.next_token == 0 || app.host.next_token == max(u64) {fail(ws,.Limit);return}
		p.token = app.host.next_token
		app.host.next_token += 1
	}
	_ = route_pointer(ws,p,now,raw,lost)
}
