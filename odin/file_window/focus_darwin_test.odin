#+test
#+build darwin
package file_window

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import fe "../file_editor"

_ :: intrinsics
_ :: fmt
_ :: os
_ :: testing
_ :: NS
_ :: ObjC
_ :: fe

when #config(ODIN_TEST_INLINE, false) {
	// lifetime: the test owns the window through each synchronous choice callback.
	Focus_Question :: struct {
		w: ^File_Window,
		t: ^testing.T,
		path: string,
		pick: bool,
		save: bool,
		discard: fe.Choice,
		asked: int,
	}

	take_focus :: proc(user: rawptr) -> ^Focus_Question {
		q := (^Focus_Question)(user)
		testing.expect(q.t, !window_has_marked(q.w))
		q.asked += 1
		intrinsics.objc_send(bool, Id(q.w.window), "makeFirstResponder:", Id(nil))
		return q
	}

	focus_type :: proc(w: ^File_Window) {
		NS.scoped_autoreleasepool()
		str := ns_string("y")
		if str == nil {return}
		defer release_obj(str)
		event := intrinsics.objc_send(Id, class_id("NSEvent"), "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:",
			NS.UInteger(10), NS.Point{}, NS.UInteger(0), f64(0), intrinsics.objc_send(NS.Integer, Id(w.window), "windowNumber"), Id(nil), str, str, bool(false), u16(16))
		intrinsics.objc_send(nil, Id(w.window), "sendEvent:", event)
	}

	// lifetime: the process owns the window registered in the AppKit delegate.
	question_window: File_Window

	@(test)
	typing_after_question :: proc(t: ^testing.T) {
		root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
		path := fmt.tprintf("%s/focus-existing.txt", root)
		if !testing.expect_value(t, os.write_entire_file(path, string("original")), nil) {return}
		defer os.remove(path)
		for command, i in ([7]Command{.Quit, .Close, .New, .Open, .Save_As, .Save_As, .Save_As}) {
			w := &question_window
			q := Focus_Question{w = w, t = t, path = path, pick = i >= 5, save = i == 6, discard = .Decline}
			if !testing.expect_value(t, window_open(w, {root = root, hidden = true, choices = {
				user = rawptr(&q),
				confirm_discard = proc(user: rawptr) -> fe.Choice {return take_focus(user).discard},
				pick_save = proc(user: rawptr, _: string) -> fe.Pick {
					q := take_focus(user)
					if q.pick {return {q.path, .Picked}}
					return {}
				},
				confirm_save_path = proc(user: rawptr, _: string) -> fe.Choice {
					return .Accept if take_focus(user).save else .Decline
				},
				confirm_overwrite = proc(user: rawptr, _: string) -> fe.Choice {
					_ = take_focus(user)
					return .Decline
				},
			}}), Open_Error.None) {return}
			defer {
				q.discard = .Accept
				_ = window_invoke(w, .Close)
				testing.expect_value(t, window_destroy(w), Destroy_Error.None)
			}
			intrinsics.objc_send(bool, Id(w.window), "makeFirstResponder:", Id(w.view))
			window_mark(w, "かな")
			testing.expect(t, window_has_marked(w))
			testing.expect(t, window_invoke(w, command))
			testing.expect_value(t, q.asked, max(1, i - 3))
			testing.expect_value(t, w.phase, Phase.Live)
			testing.expect_value(t, window_text(w), "かな")
			focus_type(w)
			testing.expect_value(t, window_text(w), "かなy")
			testing.expect_value(t, intrinsics.objc_send(rawptr, Id(w.window), "firstResponder"), w.view)
		}
	}

	// lifetime: these handles are borrowed only while the test subclasses are installed.
	pump_focus: struct {
		active: bool,
		key, window: Id,
		made: int,
		visible_imp, make_key_imp: ObjC.IMP,
	}

	@(test)
	typing_waits_for_activation :: proc(t: ^testing.T) {
		NS.scoped_autoreleasepool()
		root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
		w := &question_window
		q := Focus_Question{w = w, t = t, discard = .Decline}
		if !testing.expect_value(t, window_open(w, {root = root, hidden = true, choices = {
			user = rawptr(&q), confirm_discard = proc(user: rawptr) -> fe.Choice {return take_focus(user).discard},
		}}), Open_Error.None) {return}
		defer {
			q.discard = .Accept
			_ = window_invoke(w, .Close)
			testing.expect_value(t, window_destroy(w), Destroy_Error.None)
		}
		app, win := Id(w.app), Id(w.window)
		active :: proc "c" (_: Id, _: NS.SEL) -> bool {return pump_focus.active}
		key :: proc "c" (_: Id, _: NS.SEL) -> Id {return pump_focus.key}
		visible :: proc "c" (self: Id, sel: NS.SEL) -> bool {
			if self == pump_focus.window {return true}
			Original :: proc "c" (Id, NS.SEL) -> bool
			return Original(rawptr(pump_focus.visible_imp))(self, sel)
		}
		make_key :: proc "c" (self: Id, sel: NS.SEL) {
			if self == pump_focus.window {
				pump_focus.made += 1
				pump_focus.key = self
			} else {
				Original :: proc "c" (Id, NS.SEL)
				Original(rawptr(pump_focus.make_key_imp))(self, sel)
			}
		}
		// Leave AppKit's KVO subclasses in place. Replace the four answers
		// on the main thread and restore them before the fixture closes.
		app_class := ObjC.object_getClass(auto_cast app)
		window_class := ObjC.objc_lookUpClass("NSWindow")
		methods := [?]ObjC.Method{
			ObjC.class_getInstanceMethod(app_class, ObjC.sel_registerName("isActive")),
			ObjC.class_getInstanceMethod(app_class, ObjC.sel_registerName("keyWindow")),
			ObjC.class_getInstanceMethod(window_class, ObjC.sel_registerName("isVisible")),
			ObjC.class_getInstanceMethod(window_class, ObjC.sel_registerName("makeKeyWindow")),
		}
		for method in methods {
			if !testing.expect(t, method != nil) {return}
		}
		pump_focus.window = win
		old_active := ObjC.method_setImplementation(methods[0], auto_cast active)
		old_key := ObjC.method_setImplementation(methods[1], auto_cast key)
		pump_focus.visible_imp = ObjC.method_setImplementation(methods[2], auto_cast visible)
		pump_focus.make_key_imp = ObjC.method_setImplementation(methods[3], auto_cast make_key)
		defer {
			ObjC.method_setImplementation(methods[3], pump_focus.make_key_imp)
			ObjC.method_setImplementation(methods[2], pump_focus.visible_imp)
			ObjC.method_setImplementation(methods[1], old_key)
			ObjC.method_setImplementation(methods[0], old_active)
			pump_focus = {}
		}
		window_mark(w, "かな")
		testing.expect(t, window_invoke(w, .Quit))
		for _ in 0 ..< 2 {
			window_pump(w, false)
			testing.expect_value(t, pump_focus.made, 0)
		}
		pump_focus.active = true
		window_pump(w, false)
		testing.expect_value(t, pump_focus.made, 1)
		testing.expect_value(t, pump_focus.key, win)
		pump_focus.key = nil
		window_pump(w, false)
		testing.expect(t, pump_focus.made == 1, "the pump stopped restoring")
		focus_type(w)
		testing.expect_value(t, window_text(w), "かなy")
	}
}
