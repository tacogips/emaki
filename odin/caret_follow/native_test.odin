#+test
#+build darwin
package emaki_caret_follow

import "base:intrinsics"
import "base:runtime"
import "core:testing"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import ime "../gekko/ime"

@(private)
Native_Rig :: struct {
	view, window, input: ^NS.Object,
	s: ime.Session,
	follow: Follow,
	move_selection: f64,
	count, discards: int,
	in_deliver, in_invalidation, delivery_told, invalidation_told: bool,
}

// lifetime: the inline tests retain the rig through detach and release of its native objects.
@(private)
rig: ^Native_Rig

@(private)
test_input :: proc "c" (_: rawptr, _: NS.SEL) -> ^NS.Object {return rig.input if rig != nil else nil}

@(private)
test_invalidate :: proc "c" (_: rawptr, _: NS.SEL) {
	context = runtime.default_context()
	if rig == nil {return}
	rig.count += 1
	if rig.in_invalidation {
		rig.in_invalidation = false
		rig.move_selection += 3
		rig.invalidation_told = presented(&rig.follow, rig.view)
	}
}

@(private)
test_discard :: proc "c" (_: rawptr, _: NS.SEL) {
	if rig != nil {rig.discards += 1}
}

@(private)
test_caret :: proc(user: rawptr, v: ime.View, lo, hi: int) -> (ime.Rect, int, bool) {
	r := (^Native_Rig)(user)
	x := f64(lo) + (r.move_selection if lo == v.sel_lo else 0)
	rect, ok := ime.view_to_screen(r.view, {x, 10, 0, 12})
	return rect, hi, ok
}

@(private)
test_deliver :: proc(user: rawptr, m: ime.Message) -> ime.Delivery {
	r := (^Native_Rig)(user)
	if r.in_deliver {
		r.move_selection += 5
		r.delivery_told = presented(&r.follow, r.view)
		return .Handled
	}
	return .Session
}

@(private)
native_open :: proc(t: ^testing.T, r: ^Native_Rig) {
	if !testing.expect(t, bool(NS.Thread.isMainThreadStatic()), "native tests require the inline runner") {
		testing.fail_now(t, "AppKit requires the main thread")
	}
	app := AK.Application.sharedApplication()
	if !testing.expect(t, app != nil) {testing.fail_now(t, "initialize AppKit")}
	vc := (NS.Class)(ObjC.objc_getClass("EmakiFollowTestView"))
	ic := (NS.Class)(ObjC.objc_getClass("EmakiFollowTestContext"))
	if vc == nil {
		vc = ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"), "EmakiFollowTestView", 0)
		ic = ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "EmakiFollowTestContext", 0)
		if !testing.expect(t, vc != nil && ic != nil) {testing.fail_now(t, "allocate test classes")}
		if !testing.expect_value(t, ime.install_routed(vc), ime.Install_Error.None) {testing.fail_now(t, "install routed client")}
		if !testing.expect(t, bool(ObjC.class_addMethod(vc, intrinsics.objc_find_selector("inputContext"), auto_cast test_input, "@@:")) &&
		                      bool(ObjC.class_addMethod(ic, intrinsics.objc_find_selector("invalidateCharacterCoordinates"), auto_cast test_invalidate, "v@:")) &&
		                      bool(ObjC.class_addMethod(ic, intrinsics.objc_find_selector("discardMarkedText"), auto_cast test_discard, "v@:"))) {
			testing.fail_now(t, "install counting context")
		}
		ObjC.objc_registerClassPair(vc)
		ObjC.objc_registerClassPair(ic)
	}
	r.input = intrinsics.objc_send(^NS.Object, intrinsics.objc_send(^NS.Object, (^NS.Object)(ic), "alloc"), "init")
	r.view = intrinsics.objc_send(^NS.Object, intrinsics.objc_send(^NS.Object, (^NS.Object)(vc), "alloc"), "initWithFrame:", NS.Rect{{0, 0}, {100, 80}})
	w := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSWindow")), "alloc")
	r.window = intrinsics.objc_send(^NS.Object, w, "initWithContentRect:styleMask:backing:defer:", NS.Rect{{0, 0}, {100, 80}}, NS.UInteger(0), NS.UInteger(2), bool(false))
	if !testing.expect(t, r.input != nil && r.view != nil && r.window != nil) {testing.fail_now(t, "allocate hidden rig")}
	intrinsics.objc_send(nil, r.window, "setReleasedWhenClosed:", bool(false))
	content := intrinsics.objc_send(^NS.Object, r.window, "contentView")
	intrinsics.objc_send(nil, content, "addSubview:", r.view)
	rig = r
	if !testing.expect_value(t, ime.session_init(&r.s, "", 0, 0, {caret = test_caret}, r), ime.Error.None) ||
	   !testing.expect_value(t, ime.session_set_route(&r.s, {deliver = test_deliver}), ime.Error.None) ||
	   !testing.expect_value(t, ime.attach(r.view, &r.s), ime.Attach_Error.None) {
		testing.fail_now(t, "attach routed test session")
	}
}

@(private)
native_close :: proc(t: ^testing.T, r: ^Native_Rig) {
	if r.s.bound {
		want := r.discards + (1 if ime.has_marked_text(&r.s) else 0)
		testing.expect_value(t, ime.detach(r.view), ime.Error.None)
		testing.expect_value(t, r.discards, want)
	}
	if r.s.inited {testing.expect_value(t, ime.session_destroy(&r.s), ime.Error.None)}
	rig = nil
	if r.window != nil {
		intrinsics.objc_send(nil, r.window, "close")
		r.window->release()
	}
	if r.view != nil {r.view->release()}
	if r.input != nil {r.input->release()}
}

@(private)
native_mark :: proc(r: ^Native_Rig) {
	value := "かな"
	str := NS.String.alloc()->initWithBytes(raw_data(value), NS.UInteger(len(value)), NS.UTF8StringEncoding)
	if str == nil {return}
	defer (^NS.Object)(str)->release()
	intrinsics.objc_send(nil, r.view, "setMarkedText:selectedRange:replacementRange:", str,
		NS._NSRange{2, 0}, NS._NSRange{NS.UInteger(ime.NOT_FOUND), 0})
}

@(test)
native_counts :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Native_Rig
	defer native_close(t, &r)
	native_open(t, &r)
	testing.expect(t, !presented(&r.follow, r.view))
	native_mark(&r)
	testing.expect(t, presented(&r.follow, r.view))
	testing.expect_value(t, r.count, 1)
	testing.expect(t, !presented(&r.follow, r.view))
	before := r.follow.seen
	r.move_selection = 12
	testing.expect(t, presented(&r.follow, r.view))
	testing.expect_value(t, r.count, 2)
	testing.expect_value(t, r.follow.seen[0], before[0])
	testing.expect_value(t, r.follow.seen[1].x, before[1].x + 12)
	intrinsics.objc_send(nil, r.view, "unmarkText")
	testing.expect(t, !presented(&r.follow, r.view) && !r.follow.valid)
	testing.expect_value(t, r.count, 2)
	testing.expect_value(t, r.discards, 0)
}

@(test)
native_callback :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Native_Rig
	defer native_close(t, &r)
	native_open(t, &r)
	native_mark(&r)
	r.in_invalidation = true
	testing.expect(t, presented(&r.follow, r.view))
	testing.expect(t, r.count == 1 && !r.invalidation_told, "no notification inside invalidation")
	r.in_deliver = true
	native_mark(&r)
	r.in_deliver = false
	testing.expect(t, r.count == 1 && !r.delivery_told, "no notification inside delivery")
	testing.expect(t, presented(&r.follow, r.view))
	testing.expect_value(t, r.count, 2)
}

@(test)
native_move :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Native_Rig
	defer native_close(t, &r)
	native_open(t, &r)
	native_mark(&r)
	testing.expect(t, presented(&r.follow, r.view))
	before := r.follow.seen[0]
	frame := intrinsics.objc_send(NS.Rect, r.window, "frame")
	intrinsics.objc_send(nil, r.window, "setFrameOrigin:", NS.Point{frame.origin.x + 30, frame.origin.y + 20})
	testing.expect(t, moved(&r.follow, r.view))
	testing.expect(t, !moved(&r.follow, r.view))
	testing.expect_value(t, r.count, 2)
	testing.expect_value(t, r.follow.seen[0], ime.Rect{before.x + 30, before.y + 20, before.w, before.h})
}
