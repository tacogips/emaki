#+test
#+build darwin
package emaki_drawing_window

import "base:intrinsics"
import "core:testing"
import NS "core:sys/darwin/Foundation"

_ :: intrinsics
_ :: testing
_ :: NS

when #config(ODIN_TEST_INLINE, false) {
	@(test)
	typing_after_unsaved_question :: proc(t: ^testing.T) {
		NS.scoped_autoreleasepool()
		h := demo_host(t, false)
		if h == nil {return}
		defer host_free(h)
		Id :: ^NS.Object
		app := intrinsics.objc_send(Id, Id(intrinsics.objc_find_class("NSApplication")), "sharedApplication")
		intrinsics.objc_send(bool, app, "setActivationPolicy:", NS.Integer(2))
		rect := NS.Rect{{0, 0}, {100, 100}}
		w := intrinsics.objc_send(Id, intrinsics.objc_send(Id, Id(intrinsics.objc_find_class("NSWindow")), "alloc"), "initWithContentRect:styleMask:backing:defer:",
			rect, NS.UInteger(0), NS.UInteger(2), bool(true))
		if !testing.expect(t, w != nil) {return}
		defer w->release()
		v := intrinsics.objc_send(Id, intrinsics.objc_send(Id, Id(intrinsics.objc_find_class("NSTextView")), "alloc"), "initWithFrame:", rect)
		if !testing.expect(t, v != nil) {return}
		defer v->release()
		intrinsics.objc_send(nil, intrinsics.objc_send(Id, w, "contentView"), "addSubview:", v)
		if !testing.expect(t, intrinsics.objc_send(bool, w, "makeFirstResponder:", v)) {return}
		// lifetime: this test owns the borrowed native handles through the question.
		h.native = {auto_cast w, auto_cast v}
		defer h.native = {}
		h.ask = proc(h: ^Host, _: bool) -> Close_Choice {
			intrinsics.objc_send(bool, Id(h.native.window), "makeFirstResponder:", Id(nil))
			return .Cancel
		}
		press_ctl(h, .Rect)
		drag_rect(h, 40, 48, 160, 112)
		testing.expect(t, !host_close_intent(h) && h.decision_pending)
		host_run_decision(h)
		testing.expect(t, h.lc.phase == .Live)
		testing.expect_value(t, intrinsics.objc_send(Id, w, "firstResponder"), v)
	}
}
