#+build darwin
package main

import "core:fmt"
import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import win "../../../vendor/gekko/window"
import host "emaki:workspace_host"
import sw "emaki:strip_window"
import ctl "emaki:strip_controller"
import graph "emaki:workspace_host/diagram_pane"

Hook_Counts :: struct {pointer, key, scroll: int}
Navigation_Probe :: struct {
	hooks: win.Hooks,
	hits: Hook_Counts,
	events: graph.Input_Counts,
	camera: u64,
	samples: int,
	bad, active: bool,
}

// Sample both sides of each installed selector, including nested mouse
// releases, before another event can restore a transient strip change.
navigation_sample :: proc(user: rawptr) -> ^Navigation_Probe {
	app := (^sw.App)(user)
	ws := (^host.Workspace)(app.cfg.user)
	p := &(^Smoke)(ws.cfg.user).navigation
	snap,ok := ctl.snapshot(&app.host.ctl)
	if !ok || snap.mode.kind != .Normal || snap.camera_x != p.camera ||
	   ctl.pan_phase(&app.host.ctl) != .Idle {p.bad = true}
	p.samples += 1
	return p
}

navigation_begin :: proc(ws: ^host.Workspace, s: ^Smoke) -> bool {
	w,h := ws.app.win,&ws.app.host
	snap,ok := ctl.snapshot(&h.ctl)
	if !ok || !h.hits_ok || ws.boxes[4].graph.counts != nil {return false}
	p := &s.navigation
	p^ = {hooks=w.hooks,camera=snap.camera_x}
	if navigation_sample(ws.app).bad {return false}
	p.active = true
	ws.boxes[4].graph.counts = &p.events
	w.hooks.key = observe_navigation_key
	w.hooks.scroll = observe_navigation_scroll
	return true
}

navigation_end :: proc(ws: ^host.Workspace, s: ^Smoke) {
	s.navigation.active = false
	ws.app.win.hooks.key = s.navigation.hooks.key
	ws.app.win.hooks.scroll = s.navigation.hooks.scroll
	ws.boxes[4].graph.counts = nil
}

navigation_check :: proc(ws: ^host.Workspace, s: ^Smoke, label: string, hits: Hook_Counts, events: graph.Input_Counts) -> bool {
	p := navigation_sample(ws.app)
	h,e := p.hits,p.events
	fmt.eprintfln("NAV %s frame=%d camera=%d normal_idle=%v samples=%d hooks=%d,%d,%d events=%d,%d,%d,%d,%d,%d,%d",
	              label,ws.app.host.cnt.completions,p.camera,!p.bad,p.samples,h.pointer,h.key,h.scroll,
	              e.down,e.move,e.up,e.zoom,e.fit,e.arm,e.disarm)
	return p == &s.navigation && !p.bad && h == hits && e == events &&
	       p.samples == 2*(1+h.pointer+h.key+h.scroll)
}

// The Text_Client view handles primary mouse input and keyDown: itself.
// Observe the actual installed implementation only on the smoke class.
Native_Input :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr)
original_pointer, original_key: Native_Input

install_navigation_probe :: proc(cls: NS.Class) -> bool {
	for name in ([4]cstring{"mouseDown:","mouseDragged:","mouseUp:","keyDown:"}) {
		sel := ObjC.sel_registerName(name)
		m := ObjC.class_getInstanceMethod(cls,sel)
		if m == nil || m == ObjC.class_getInstanceMethod(ObjC.class_getSuperclass(cls),sel) {return false}
		original := Native_Input(rawptr(ObjC.method_setImplementation(m,auto_cast observe_native_input)))
		if original == nil {return false}
		if sel == intrinsics.objc_find_selector("keyDown:") {
			original_key = original
		} else {
			if original_pointer != nil && original_pointer != original {return false}
			original_pointer = original
		}
	}
	return true
}

observe_native_input :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) {
	key := sel == intrinsics.objc_find_selector("keyDown:")
	original := original_key if key else original_pointer
	w := win.bound_window(self)
	if w == nil || event == nil {original(self,sel,event);return}
	context = w.ctx
	app := (^sw.App)(w.user)
	ws := (^host.Workspace)(app.cfg.user)
	if !(^Smoke)(ws.cfg.user).navigation.active || win.synthetic_event(w) != event {
		original(self,sel,event)
		return
	}
	p := navigation_sample(app)
	if key {p.hits.key += 1} else {p.hits.pointer += 1}
	original(self,sel,event)
	_ = navigation_sample(app)
}

observe_navigation_key :: proc(w: ^win.Window, user: rawptr, e: win.Key) -> bool {
	p := navigation_sample(user)
	p.hits.key += 1
	handled := p.hooks.key(w,user,e)
	_ = navigation_sample(user)
	return handled
}

observe_navigation_scroll :: proc(w: ^win.Window, user: rawptr, e: win.Scroll) {
	p := navigation_sample(user)
	p.hits.scroll += 1
	p.hooks.scroll(w,user,e)
	_ = navigation_sample(user)
}
