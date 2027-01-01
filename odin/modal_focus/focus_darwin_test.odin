#+test
#+build darwin
package emaki_modal_focus

import "base:intrinsics"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"

_ :: intrinsics
_ :: NS
_ :: ObjC

@(test)
plan_table :: proc(t: ^testing.T) {
	for bits in 0 ..< 16 {
		for key in Key_Window {
			f := Facts{bits & 1 != 0, bits & 2 != 0, key, bits & 4 != 0, bits & 8 != 0}
			p := plan(f)
			testing.expect(t, f.responder || p.seat, "a lost responder always comes back")
			testing.expect(t, !p.make_key || (f.active && f.visible && f.key == .None), "no keyboard is stolen")
			if f.active && f.visible && f.key != .Other {
				testing.expect(t, p.outcome == .Ready && (f.key == .Ours || p.make_key) && (f.input || p.seat))
			}
			testing.expect_value(t, p.outcome == .Waiting, f.visible && !f.active)
		}
	}
}

when #config(ODIN_TEST_INLINE, false) {
	// The window server never sees these windows: only the answers about them are replaced.
	fake: struct {active: bool, key, shown: rawptr, made: int}

	@(private = "file")
	subclass :: proc(super: cstring, name: cstring, methods: []struct {name: cstring, imp: rawptr, types: cstring}) -> ^intrinsics.objc_class {
		cls := ObjC.objc_allocateClassPair(ObjC.objc_lookUpClass(super), name, 0)
		for m in methods {ObjC.class_addMethod(cls, ObjC.sel_registerName(m.name), auto_cast m.imp, m.types)}
		ObjC.objc_registerClassPair(cls)
		return cls
	}

	@(test)
	restore_through_appkit :: proc(t: ^testing.T) {
		NS.scoped_autoreleasepool()
		app := intrinsics.objc_send(Id, (Id)(intrinsics.objc_find_class("NSApplication")), "sharedApplication")
		intrinsics.objc_send(bool, app, "setActivationPolicy:", NS.Integer(2))
		app_class := subclass("NSApplication", "EmakiFocusTestApp", {
			{"isActive", rawptr(proc "c" (_: Id, _: NS.SEL) -> bool {return fake.active}), "B@:"},
			{"keyWindow", rawptr(proc "c" (_: Id, _: NS.SEL) -> rawptr {return fake.key}), "@@:"},
		})
		window_class := subclass("NSWindow", "EmakiFocusTestWindow", {
			{"isVisible", rawptr(proc "c" (self: Id, _: NS.SEL) -> bool {return rawptr(self) == fake.shown}), "B@:"},
			{"makeKeyWindow", rawptr(proc "c" (self: Id, _: NS.SEL) {fake.made += 1; fake.key = rawptr(self)}), "v@:"},
		})
		was := ObjC.object_setClass(auto_cast app, app_class)
		defer ObjC.object_setClass(auto_cast app, was)
		rect := NS.Rect{{0, 0}, {100, 100}}
		window := intrinsics.objc_send(Id, intrinsics.objc_send(Id, Id(rawptr(window_class)), "alloc"), "initWithContentRect:styleMask:backing:defer:", rect, NS.UInteger(0), NS.UInteger(2), bool(true))
		view := intrinsics.objc_send(Id, intrinsics.objc_send(Id, (Id)(intrinsics.objc_find_class("NSTextView")), "alloc"), "initWithFrame:", rect)
		if !testing.expect(t, window != nil && view != nil) {return}
		intrinsics.objc_send(nil, window, "setReleasedWhenClosed:", bool(false))
		defer window->release()
		defer view->release()
		intrinsics.objc_send(nil, intrinsics.objc_send(Id, window, "contentView"), "addSubview:", view)
		held :: proc(window, view: Id) -> bool {return intrinsics.objc_send(Id, window, "firstResponder") == view}

		testing.expect_value(t, restore(nil, view), Outcome.Failed)
		// Not shown: only the responder returns.
		testing.expect_value(t, restore(window, view), Outcome.Ready)
		testing.expect(t, held(window, view) && fake.made == 0)
		// Inactive: the responder returns, the key window waits.
		fake.shown = window
		intrinsics.objc_send(bool, window, "makeFirstResponder:", Id(nil))
		testing.expect_value(t, restore(window, view), Outcome.Waiting)
		testing.expect(t, held(window, view) && fake.made == 0)
		// Active without a key window: made key once.
		fake.active = true
		testing.expect_value(t, restore(window, view), Outcome.Ready)
		testing.expect(t, held(window, view) && fake.made == 1)
		testing.expect_value(t, restore(window, view), Outcome.Ready)
		testing.expect_value(t, fake.made, 1)
	}
}
