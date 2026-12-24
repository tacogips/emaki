#+build darwin
#+test
package rich_editor

// Blur, discard and deferred detach through the editor's route, on the windowless rig.

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:testing"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import ime "../../vendor/gekko/ime"
import window "../../vendor/gekko/window"

@(private = "file")
fake: struct {
	armed: bool, // inputContext answers with the fake
	view:  rawptr,
	calls: int,
}
@(private = "file")
fake_object: rawptr
@(private = "file")
real_input_context: rawptr

@(private = "file")
imp_input_context :: proc "c" (self: rawptr, sel: NS.SEL) -> rawptr {
	if fake.armed {
		return fake_object
	}
	next := cast(proc "c" (rawptr, NS.SEL) -> rawptr)real_input_context
	return next(self, sel)
}

@(private = "file")
imp_discard :: proc "c" (_: rawptr, _: NS.SEL) {
	context = runtime.default_context()
	fake.calls += 1
	(^AK.TextInputClient)(fake.view)->insertText(NS.id(win_str("遅")), win_nf())
}

@(private = "file")
imp_nothing :: proc "c" (_: rawptr, _: NS.SEL) {}

// Adds the armable inputContext to the rig's view class once.
@(private = "file")
arm_input_context :: proc(view: rawptr) {
	if fake_object == nil {
		real_input_context = rawptr(ObjC.class_getMethodImplementation(intrinsics.objc_find_class("NSView"), ObjC.sel_registerName("inputContext")))
		ObjC.class_addMethod(win_class, ObjC.sel_registerName("inputContext"), auto_cast imp_input_context, "@@:")
		fc := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "RichEditorFakeInputContext", 0)
		ObjC.class_addMethod(fc, ObjC.sel_registerName("discardMarkedText"), auto_cast imp_discard, "v@:")
		ObjC.class_addMethod(fc, ObjC.sel_registerName("invalidateCharacterCoordinates"), auto_cast imp_nothing, "v@:")
		ObjC.objc_registerClassPair(fc)
		fake_object = intrinsics.objc_send(rawptr, (^NS.Object)(intrinsics.objc_send(rawptr, (^NS.Object)(fc), "alloc")), "init")
	}
	fake = {view = view}
}

@(test)
routed_late_text_after_blur :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Win_Rig
	if !win_rig_init(tt, &r, "abc") {return}
	defer win_rig_destroy(tt, &r)
	win_select(&r, 3, 3)
	c := (^AK.TextInputClient)(r.view)
	c->setMarkedText(NS.id(win_str("かな")), win_range(2, 0), win_nf())
	win_set_focus(&r, false)
	c->insertText(NS.id(win_str("遅")), win_nf())
	testing.expect_value(tt, panel_text(&r.f), "abcかな")
}

@(test)
routed_discard_reentry :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Win_Rig
	if !win_rig_init(tt, &r, "abc") {return}
	defer win_rig_destroy(tt, &r)
	arm_input_context(r.view)
	win_select(&r, 3, 3)
	c := (^AK.TextInputClient)(r.view)
	c->setMarkedText(NS.id(win_str("かな")), win_range(2, 0), win_nf())
	fake.armed = true
	win_set_focus(&r, false)
	fake.armed = false
	testing.expect(tt, fake.calls == 1, "called once")
	testing.expect_value(tt, panel_text(&r.f), "abcかな")
	testing.expect(tt, !strings.contains(panel_text(&r.f), "遅"), "遅 reached the document")
}

@(private = "file")
Closer :: struct {
	r:     ^Win_Rig,
	calls: int,
	held:  bool, // still bound inside the notification
}

@(private = "file")
close_on_notify :: proc(user: rawptr, _: Result) {
	c := (^Closer)(user)
	c.calls += 1
	if c.calls == 1 {
		h := c.r.h
		host_close(nil, h, h.native, .Requested)
		c.held = ime.bound_session(c.r.view) == &h.bridge.session && h.detach_pending
	}
}

@(test)
routed_detach_in_callback :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Win_Rig
	if !win_rig_init(tt, &r, "abc") {return}
	defer win_rig_destroy(tt, &r)
	win_select(&r, 3, 3)
	closer := Closer{r = &r}
	r.h.client.user, r.h.client.notify = &closer, close_on_notify
	r.h.client.viewport = proc(user: rawptr, m: window.Metrics, active: bool) -> Viewport {
		return win_viewport((^Closer)(user).r, m, active)
	}
	c := (^AK.TextInputClient)(r.view)
	c->insertText(NS.id(win_str("X")), win_nf())
	testing.expect(tt, closer.held, "still bound inside the callback")
	testing.expect(tt, ime.bound_session(r.view) == nil, "still bound after the message")
	testing.expect(tt, r.h.up == {}, "everything released after the message")
	c->insertText(NS.id(win_str("Y")), win_nf())
	testing.expect_value(tt, panel_text(&r.f), "abcX")
	testing.expect_value(tt, closer.calls, 1)
}
