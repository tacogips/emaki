#+build darwin
package main

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import win "../../../vendor/gekko/window"
import host "emaki:workspace_host"
import sw "emaki:strip_window"

// Only the smoke driver installs this synchronous main-thread observer.
Space_Probe :: struct {
	hooks: win.Hooks,
	ops: sw.Pane_Ops,
	receipts, forwards, ups: int,
	first_up: [2]f64,
	consumed, deferred: bool,
}
space_probe: ^Space_Probe

count_forward :: proc "c" (_: rawptr, _: NS.SEL, _: rawptr) {
	if space_probe != nil {space_probe.forwards += 1}
}

count_hook :: proc(w: ^win.Window, user: rawptr, key: win.Key) -> bool {
	p := space_probe
	handled := p.hooks.key(w,user,key)
	if key.kind == .Up && key.key_code == 49 {
		p.receipts += 1
		p.consumed = handled
	}
	return handled
}

observe_space_up :: proc(ws: ^host.Workspace, matched: bool) -> bool {
	w := ws.app.win
	view := (^NS.Object)(ws.app.native.view)
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSResponder"),"EmakiWorkspaceSpaceObserver",0)
	if cls == nil {return false}
	defer ObjC.objc_disposeClassPair(cls)
	if !bool(ObjC.class_addMethod(cls,ObjC.sel_registerName("keyUp:"),auto_cast count_forward,"v@:@")) {return false}
	ObjC.objc_registerClassPair(cls)
	raw := intrinsics.objc_send(rawptr,(^NS.Object)(cls),"alloc")
	sink := intrinsics.objc_send(^NS.Object,(^NS.Object)(raw),"init")
	if sink == nil {return false}
	defer sink->release()
	NS.scoped_autoreleasepool()
	old := intrinsics.objc_send(^NS.Object,view,"nextResponder")
	intrinsics.objc_send(nil,view,"setNextResponder:",sink)
	defer intrinsics.objc_send(nil,view,"setNextResponder:",old)
	p := space_probe
	p.hooks = w.hooks
	p.receipts, p.forwards, p.consumed = 0,0,false
	w.hooks.key = count_hook
	defer w.hooks.key = p.hooks.key
	return win.send_synthetic_key(w,.Up,49," ",1<<17) && p.receipts == 1 &&
	       p.consumed == matched && p.forwards == (0 if matched else 1)
}

nested_space_up :: proc(id: sw.Pane_Id, user: rawptr, e: sw.Event) -> sw.Reply {
	p := space_probe
	if ev,ok := e.(sw.Pointer_Event); ok && ev.phase == .Up {
		p.ups += 1
		p.first_up = ev.window
	}
	reply := p.ops.event(id,user,e)
	if ev,ok := e.(sw.Pointer_Event); ok && ev.phase == .Down && reply.capture == .Acquire {
		b := (^host.Pane_Box)(user)
		serial := b.space.serial
		ws,w := b.ws,b.ws.app.win
		counts := b.graph.counts
		p.deferred = counts != nil && counts.disarm == 1 && ws.app.host.busy && serial != 0 && observe_space_up(ws,true) &&
		             b.space.pending == serial && b.graph.ctrl.space_held && counts.disarm == 1 &&
		             ws.st.callback_borrow.kind == 6 && ws.st.callback_borrow.token == ev.token &&
		             win.send_synthetic_mouse(w,.Up,ev.window.x,ev.window.y) &&
		             win.send_synthetic_mouse(w,.Up,ev.window.x+30,ev.window.y+10) &&
		             p.ups == 0 && ws.st.count == 1 && ws.app.host.pend_up == nil &&
		             ws.app.host.child_cap.active && ws.pointer.ups[0].pos == ev.window
	}
	return reply
}

probe_space_release :: proc(ws: ^host.Workspace, b: ^host.Pane_Box, at: [2]f64) -> bool {
	h,w := &ws.app.host,ws.app.win
	i := sw.find_rec(h,b.host_id)
	if i < 0 || space_probe != nil {return false}
	p := Space_Probe{ops=h.recs[i].ops}
	space_probe = &p
	defer space_probe = nil
	counts := b.graph.counts
	if counts == nil || !observe_space_up(ws,true) || b.graph.ctrl.space_held || counts.disarm != 1 ||
	   !observe_space_up(ws,false) || counts.disarm != 1 {return false}
	if !win.send_synthetic_key(w,.Down,49," ") || !b.graph.ctrl.space_held {return false}
	h.recs[i].ops.event = nested_space_up
	defer h.recs[i].ops.event = p.ops.event
	if !win.send_synthetic_mouse(w,.Down,at.x,at.y) || !p.deferred || h.child_cap.active ||
	   b.space.pending != 0 || b.graph.ctrl.space_held || counts.disarm != 2 {return false}
	return p.ups == 1 && p.first_up == at && ws.st.count == 0 && ws.st.held == 0 &&
	       ws.st.authorization.kind == 0 && ws.st.callback_borrow.kind == 0 && b.gesture.token == 0
}
