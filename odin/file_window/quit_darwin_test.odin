#+test
#+build darwin
package file_window

import "base:intrinsics"
import "core:testing"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"

// Used only when the tests run on the main thread.
_ :: AK
_ :: NS
_ :: ObjC
_ :: intrinsics
_ :: testing

when #config(ODIN_TEST_INLINE, false) {
	@(private = "file")
	quit_actions: int

	@(test)
	quit_with_menu :: proc(t: ^testing.T) {
		NS.scoped_autoreleasepool()
		_ = intrinsics.objc_send(Id, class_id("NSApplication"), "sharedApplication")
		name :: "EmakiFileWindowQuitTestTarget"
		cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), name, 0)
		if !testing.expect(t, cls != nil) {return}
		terminate :: proc "c" (_: Id, _: NS.SEL, _: Id) {quit_actions += 1}
		if !testing.expect(t, bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("terminate:"), auto_cast terminate, "v@:@"))) {
			ObjC.objc_disposeClassPair(cls)
			return
		}
		ObjC.objc_registerClassPair(cls)
		target := new_of(name)
		if !testing.expect(t, target != nil) {return}
		defer release_obj(target)
		w := File_Window{app = target}
		if !testing.expect(t, build_menu(&w)) {return}
		defer release_obj(Id(w.menu))
		quit_actions = 0
		flags := AK.EventModifierFlags{.Command}
		event := AK.Event.keyEventWithType(.KeyDown, {}, flags, 0, 0, nil, NS.AT("q"), NS.AT("q"), false, 12)
		if !testing.expect(t, event != nil) {return}
		testing.expect(t, intrinsics.objc_send(bool, Id(w.menu), "performKeyEquivalent:", event))
		testing.expect_value(t, quit_actions, 1)
	}
}
