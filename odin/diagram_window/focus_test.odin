#+test
#+build darwin
package emaki_diagram_window

import "base:intrinsics"
import "core:mem"
import "core:testing"
import NS "core:sys/darwin/Foundation"

_ :: intrinsics
_ :: mem
_ :: testing
_ :: NS

when #config(ODIN_TEST_INLINE, false) {
	@(test)
	typing_after_json_question :: proc(t: ^testing.T) {
		NS.scoped_autoreleasepool()
		f: Lib_Fake
		fake_one(&f, lib_line("custom/rect"))
		h := installed_lib_host(t, &f, LIB_DOC)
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
		// lifetime: this test owns the borrowed native handles through both questions.
		h.native = {auto_cast w, auto_cast v}
		defer h.native = {}
		Script :: struct {window: Id, accept: bool}
		s := Script{window = w}
		// lifetime: the synchronous consumer calls finish while the test owns s.
		h.consumer.ask_data = &s
		defer h.consumer.ask_data = nil
		h.consumer.ask = proc(user: rawptr, _: mem.Allocator) -> (string, bool) {
			s := (^Script)(user)
			intrinsics.objc_send(bool, s.window, "makeFirstResponder:", Id(nil))
			return `{"cmd":"apply_ops","ops":[{"op":"add_element","id":"focused","shape":"custom/rect","x":500,"y":40}]}`, s.accept
		}
		for accept in ([2]bool{false, true}) {
			s.accept = accept
			testing.expect(t, intrinsics.objc_send(bool, w, "makeFirstResponder:", v))
			testing.expect_value(t, consumer_receive(h.consumer, native_item(h, ACTION_RUN_JSON)), Action_Result.Done)
			testing.expect_value(t, intrinsics.objc_send(Id, w, "firstResponder"), v)
		}
	}
}
