#+build darwin
#+test
package diagram_window_input_test

// The installed selectors on a real, never shown window. The middle button events come from
// CoreGraphics. No public constructor makes a magnify event, so a local NSEvent subclass
// answers the three questions Gekko asks of one.

import "base:intrinsics"
import "core:testing"
import CG "core:sys/darwin/CoreGraphics"
import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import AK "vendor:darwin/AppKit"
import dw "../../odin/diagram_window"
import win "../../vendor/gekko/window"

foreign import cg_lib "system:CoreGraphics.framework"
foreign import objc_lib "system:objc"
@(default_calling_convention = "c")
foreign cg_lib {
	CGEventCreateMouseEvent :: proc(source: rawptr, type: u32, at: NS.Point, button: u32) -> CG.EventRef ---
}
@(default_calling_convention = "c")
foreign objc_lib {
	class_createInstance :: proc(cls: NS.Class, extra: uint) -> ^NS.Object ---
	object_dispose :: proc(o: ^NS.Object) -> ^NS.Object ---
}

g_at: NS.Point
g_mag: f64
fake_location :: proc "c" (_: rawptr, _: NS.SEL) -> NS.Point {return g_at}
fake_phase :: proc "c" (_: rawptr, _: NS.SEL) -> u64 {return 4}
fake_magnification :: proc "c" (_: rawptr, _: NS.SEL) -> f64 {return g_mag}

fake_magnify_class :: proc() -> NS.Class {
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSEvent"), "EmakiMagnifyEvent", 0)
	if cls == nil {return nil}
	ok := bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("locationInWindow"), auto_cast fake_location, "{CGPoint=dd}@:"))
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("phase"), auto_cast fake_phase, "Q@:")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("magnification"), auto_cast fake_magnification, "d@:")) && ok
	ObjC.objc_registerClassPair(cls)
	return cls if ok else nil
}

Probe :: struct {
	host:          ^dw.Host,
	cls:           NS.Class,
	turns:         int,
	done, exhausted, visible, key: bool,
	pan, other:    [2]i64,
	zoom, right:   u32,
}
g: Probe

// kCGEventOtherMouseDown, Up, Dragged = 25, 26, 27.
send :: proc(w: ^win.Window, type: u32, x, y: f64, button: u32) {
	view := (^NS.Object)(win.native_view(w))
	// A windowless event reports screen coordinates: find the offset to the view's top left.
	zero := CGEventCreateMouseEvent(nil, type, {0, 0}, button)
	if zero == nil {return} // the pan assertion then fails
	defer CF.Release(auto_cast zero)
	ox, oy, _ := win.event_point(win.native_view(w), AK.Event.eventWithCGEvent(zero))
	e := CGEventCreateMouseEvent(nil, type, {NS.Float(x - ox), NS.Float(y - oy)}, button)
	if e == nil {return}
	defer CF.Release(auto_cast e)
	ev := AK.Event.eventWithCGEvent(e)
	switch type {
	case 25: intrinsics.objc_send(nil, view, "otherMouseDown:", ev)
	case 26: intrinsics.objc_send(nil, view, "otherMouseUp:", ev)
	case 27: intrinsics.objc_send(nil, view, "otherMouseDragged:", ev)
	}
}

service :: proc(w: ^win.Window, user: rawptr) {
	NS.scoped_autoreleasepool()
	if g.done {return}
	g.turns += 1
	if g.turns > 2000 {
		g.exhausted, g.done = true, true
		win.request_close(w)
		return
	}
	if win.gpu_snapshot(w).finished == 0 {return}
	h := g.host
	c := &h.ctrl.camera
	x0, y0 := c.pan_x, c.pan_y
	send(w, 25, 90, 90, 2)
	send(w, 27, 120, 70, 2)
	send(w, 26, 120, 70, 2)
	g.pan = {c.pan_x - x0, c.pan_y - y0}
	x0, y0 = c.pan_x, c.pan_y
	send(w, 25, 90, 90, 3) // the fourth button does nothing
	send(w, 27, 120, 70, 3)
	send(w, 26, 120, 70, 3)
	g.other = {c.pan_x - x0, c.pan_y - y0}
	view := win.native_view(w)
	g_at, g_mag = view->convertPoint_toView({200, 100}, nil), 0.25
	ev := class_createInstance(g.cls, 0)
	intrinsics.objc_send(nil, (^NS.Object)(view), "magnifyWithEvent:", ev)
	object_dispose(ev)
	g.zoom = c.zoom
	n := (^NS.Object)(win.native_window(w))
	g.visible = intrinsics.objc_send(bool, n, "isVisible")
	g.key = intrinsics.objc_send(bool, n, "isKeyWindow")
	g.done = true
	win.request_close(w)
}

@(test)
native_middle_drag_and_magnify_reach_the_camera :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	h, err := dw.host_make(true)
	if !testing.expect(t, err == nil) {return}
	defer dw.host_free(h)
	h.headless = false
	if !testing.expect(t, dw.host_open_document(h, dw.SMOKE_FIXTURE, "input")) {return}
	g = {host = h, cls = fake_magnify_class()}
	if !testing.expect(t, g.cls != nil) {return}
	cfg := dw.host_window_config(h.mode)
	cfg.activate, cfg.unattended = false, true
	hooks := win.Hooks{init = dw.host_init, resize = dw.host_resize, pointer = dw.host_pointer, scroll = dw.host_scroll,
		key = dw.host_key, focus = dw.host_focus, draw = dw.host_draw, close = dw.host_close, unattended_service = service}
	r := win.run(cfg, hooks, h)
	testing.expectf(t, win.result_ok(r) && !h.failed && !g.exhausted, "run %v %s", r.failure, dw.diag_text(h))
	testing.expect(t, !g.visible && !g.key)
	testing.expect_value(t, g.pan, [2]i64{-3000, 2000})
	testing.expect_value(t, g.other, [2]i64{0, 0})
	testing.expect_value(t, g.zoom, u32(12500))
}
