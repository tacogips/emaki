#+build darwin
#+test
package composer_native

// The composer's route driven by real selectors on a view of an installed class,
// in a window that is never ordered. AppKit windows need the main thread, so these
// run only inline.

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:testing"
import document "../../document"
_ :: document.Selection
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import composer ".."
import ime "../../../vendor/gekko/ime"
import win "../../../vendor/gekko/window"

// Without ODIN_TEST_INLINE nothing below is compiled; -vet still sees the imports used.
_ :: intrinsics.type_is_integer
_ :: runtime.Context
_ :: strings.Builder
_ :: testing.T
_ :: AK.View
_ :: NS.Object
_ :: ObjC.id
_ :: composer.Controller
_ :: ime.Session
_ :: win.Window

when #config(ODIN_TEST_INLINE, false) {

@(private = "file")
fake: struct {
	armed: bool, // inputContext answers with the fake
	view:  rawptr,
	calls, invalidations: int,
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
	send_insert(fake.view, "遅")
}

@(private = "file")
imp_invalidate :: proc "c" (_: rawptr, _: NS.SEL) {fake.invalidations += 1}

@(private = "file")
ns :: proc(s: string) -> ^NS.String {
	o := NS.String.alloc()->initWithBytes(raw_data(s), NS.UInteger(len(s)), NS.UTF8StringEncoding)
	(^NS.Object)(o)->autorelease()
	return o
}

@(private = "file")
send_insert :: proc(view: rawptr, s: string) {
	(^AK.TextInputClient)(view)->insertText(NS.id(ns(s)), {NS.UInteger(ime.NOT_FOUND), 0})
}

@(private = "file")
send_mark :: proc(view: rawptr, s: string) {
	n := u64(0)
	for c in s {
		n += 2 if c >= 0x10000 else 1
	}
	(^AK.TextInputClient)(view)->setMarkedText(NS.id(ns(s)), {NS.UInteger(n), 0}, {NS.UInteger(ime.NOT_FOUND), 0})
}

@(private = "file")
view_class :: proc(t: ^testing.T) -> NS.Class {
	name :: "EmakiComposerRouteTestView"
	if c := ObjC.objc_getClass(name); c != nil {
		return (NS.Class)(c)
	}
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"), name, 0)
	testing.expect(t, install_text_client(cls))
	real_input_context = rawptr(ObjC.class_getMethodImplementation(intrinsics.objc_find_class("NSView"), ObjC.sel_registerName("inputContext")))
	testing.expect(t, bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("inputContext"), auto_cast imp_input_context, "@@:")))
	ObjC.objc_registerClassPair(cls)
	fc := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "EmakiComposerFakeInputContext", 0)
	ObjC.class_addMethod(fc, ObjC.sel_registerName("discardMarkedText"), auto_cast imp_discard, "v@:")
	ObjC.class_addMethod(fc, ObjC.sel_registerName("invalidateCharacterCoordinates"), auto_cast imp_invalidate, "v@:")
	ObjC.objc_registerClassPair(fc)
	fake_object = intrinsics.objc_send(rawptr, (^NS.Object)(intrinsics.objc_send(rawptr, (^NS.Object)(fc), "alloc")), "init")
	return cls
}

@(private = "file")
Fixture :: struct {
	c:         composer.Controller,
	a:         Adapter,
	w:         win.Window,
	view:      rawptr,
	window:    rawptr,
	submitted: int,
	detach:    bool, // on_submitted asks for a detach
	inside:    bool, // and saw it refused while still bound
}

@(private = "file")
on_submitted :: proc(user: rawptr, _: composer.Submitted) {
	f := (^Fixture)(user)
	f.submitted += 1
	if f.detach {
		f.inside = !detach(&f.a) && ime.bound_session(f.view) == &f.a.session && f.a.detach_pending
	}
}

@(private = "file")
open :: proc(t: ^testing.T, f: ^Fixture, mode := composer.Mode.Code) {
	cls := view_class(t)
	fake = {}
	cfg := composer.config_default()
	cfg.mode = mode
	testing.expect_value(t, composer.controller_init(&f.c, cfg), .None)
	f.view = intrinsics.objc_send(rawptr, (^NS.Object)(intrinsics.objc_send(rawptr, (^NS.Object)(cls), "alloc")), "initWithFrame:", NS.Rect{{0, 0}, {400, 300}})
	raw := intrinsics.objc_send(rawptr, (^NS.Object)(intrinsics.objc_find_class("NSWindow")), "alloc")
	f.window = intrinsics.objc_send(rawptr, (^NS.Object)(raw), "initWithContentRect:styleMask:backing:defer:", NS.Rect{{0, 0}, {400, 300}}, NS.UInteger(0), NS.UInteger(2), bool(false))
	intrinsics.objc_send(nil, (^NS.Object)(f.window), "setReleasedWhenClosed:", bool(false))
	content := intrinsics.objc_send(rawptr, (^NS.Object)(f.window), "contentView")
	intrinsics.objc_send(nil, (^NS.Object)(content), "addSubview:", f.view)
	f.w.metrics, f.w.metrics_valid = {width = 400, height = 300, scale = 1}, true
	native := win.Native{window = (^AK.Window)(f.window), view = auto_cast f.view}
	testing.expect(t, attach(&f.a, &f.c, &f.w, native, on_submitted, f))
	testing.expect(t, set_focus(&f.a, true))
	fake.view = f.view
}

@(private = "file")
close :: proc(t: ^testing.T, f: ^Fixture) {
	fake.armed = false
	if f.a.controller != nil {
		testing.expect(t, detach(&f.a))
	}
	composer.controller_destroy(&f.c)
	intrinsics.objc_send(nil, (^NS.Object)(f.window), "close")
	(^NS.Object)(f.window)->release()
	(^NS.Object)(f.view)->release()
}

@(private = "file")
draft :: proc(f: ^Fixture) -> string {
	return composer.controller_preview(&f.c)
}

@(private = "file")
key_down :: proc(chars: string, code: u16, flags: NS.UInteger, repeat: bool) -> ^AK.Event {
	return AK.Event.keyEventWithType(.KeyDown, {0, 0}, transmute(AK.EventModifierFlags)flags, 0, 0, nil, ns(chars), ns(chars), repeat, code)
}

COMMAND :: NS.UInteger(1 << 20)

@(test)
routed_late_text_after_blur :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	send_insert(f.view, "ab")
	send_mark(f.view, "かな")
	testing.expect(t, composer.controller_marked(&f.c))
	route_focus(&f.w, &f.a, false)
	send_insert(f.view, "遅")
	testing.expect_value(t, draft(&f), "ab")
}

@(test)
routed_discard_reentry :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	send_insert(f.view, "ab")
	send_mark(f.view, "かな")
	fake.armed = true
	route_focus(&f.w, &f.a, false)
	fake.armed = false
	testing.expect(t, fake.calls == 1, "called once")
	testing.expectf(t, draft(&f) == "ab" && !strings.contains(draft(&f), "遅"), "遅 reached the draft: %q", draft(&f))
}

@(test)
routed_composition :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	c := (^AK.TextInputClient)(f.view)
	send_mark(f.view, "´")
	send_insert(f.view, "é")
	testing.expect_value(t, draft(&f), "é")
	send_mark(f.view, "に")
	send_mark(f.view, "日本")
	send_insert(f.view, "日本")
	testing.expect_value(t, draft(&f), "é日本")
	testing.expect(t, !bool(c->hasMarkedText()))
	send_mark(f.view, "ごみ")
	c->doCommandBySelector(intrinsics.objc_find_selector("cancelOperation:"))
	testing.expect_value(t, draft(&f), "é日本")
	testing.expect(t, !bool(c->hasMarkedText()))
}

@(test)
routed_detach_in_callback :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	send_insert(f.view, "ab")
	f.detach = true
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "keyDown:", key_down("\r", u16(win.KEY_RETURN), COMMAND, false))
	testing.expect(t, f.inside, "still bound inside the callback")
	testing.expect_value(t, f.submitted, 1)
	testing.expect(t, ime.bound_session(f.view) == nil, "still bound after the message")
	testing.expect(t, f.a.controller == nil)
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "keyDown:", key_down("\r", u16(win.KEY_RETURN), COMMAND, false))
	testing.expect_value(t, f.submitted, 1)
}

@(test)
routed_equivalents :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	send_insert(f.view, "ab")
	undo := key_down("z", u16(win.KEY_Z), COMMAND, false)
	testing.expect(t, bool(intrinsics.objc_send(bool, (^NS.Object)(f.view), "performKeyEquivalent:", undo)))
	testing.expect_value(t, draft(&f), "")
	testing.expect(t, !bool(intrinsics.objc_send(bool, (^NS.Object)(f.view), "performKeyEquivalent:", key_down("q", 12, COMMAND, false))))
}

@(test)
routed_key_repeat :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	for i in 0 ..< 3 {
		intrinsics.objc_send(nil, (^NS.Object)(f.view), "keyDown:", key_down("x", 7, 0, i > 0))
	}
	testing.expectf(t, draft(&f) == "xxx", "xxx: got %q", draft(&f))
}

@(test)
routed_candidate_rect :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	send_mark(f.view, "かな")
	c := (^AK.TextInputClient)(f.view)
	actual := NS._NSRange{9, 9}
	first := c->firstRectForCharacterRange({0, 2}, &actual)
	testing.expectf(t, u64(actual.location) == 0 && u64(actual.length) == 1, "actual range %v %v", actual.location, actual.length)
	testing.expect(t, first.size.width > 0 && first.size.height > 0)
	intrinsics.objc_send(nil, (^NS.Object)(f.window), "setFrameOrigin:", NS.Point{30, 40})
	second := c->firstRectForCharacterRange({0, 2}, &actual)
	testing.expectf(t, second.origin.x - first.origin.x == 30 && second.origin.y - first.origin.y == 40, "moved by %v %v", second.origin.x - first.origin.x, second.origin.y - first.origin.y)
}

@(test)
follow_scroll_and_edge :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	value, alloc_err := strings.repeat("line\n", 40, context.allocator)
	if !testing.expect(t, alloc_err == nil) {return}
	defer delete(value)
	for mode in ([2]composer.Mode{.Code, .Rich}) {
		f: Fixture
		open(t, &f, mode)
		defer close(t, &f)
		send_insert(f.view, value)
		composer.controller_set_selection(&f.c, document.selection_cursor(5))
		send_mark(f.view, "かな")
		fake.armed = true
		defer fake.armed = false
		route_scroll(nil, &f.a, {x = 60, y = 200, dy = 1000, precise = true})
		route_disposition(&f.a, 1, false)
		testing.expect_value(t, fake.invalidations, 0)
		route_disposition(&f.a, 1, true)
		before := f.a.caret_follow.seen[0]
		route_disposition(&f.a, 2, true)
		testing.expect_value(t, fake.invalidations, 1)
		route_scroll(nil, &f.a, {x = 60, y = 200, dy = -5, precise = true})
		route_disposition(&f.a, 3, true)
		testing.expect_value(t, fake.invalidations, 2)
		testing.expect_value(t, f.a.caret_follow.seen[0], ime.Rect{before.x, before.y + 5, before.w, before.h})
		route_scroll(nil, &f.a, {x = 60, y = 200, dy = -500, precise = true})
		route_disposition(&f.a, 4, true)
		c := (^AK.TextInputClient)(f.view)
		loc := c->markedRange().location
		actual: NS._NSRange
		edge := c->firstRectForCharacterRange({loc, 0}, &actual)
		testing.expect(t, uint(loc) != ime.NOT_FOUND && actual.location == loc && edge.size.height == 1 && f64(edge.origin.x) == before.x)
		testing.expect_value(t, fake.invalidations, 3)
		c->unmarkText()
		route_disposition(&f.a, 5, true)
		testing.expect(t, !f.a.caret_follow.valid && fake.invalidations == 3)
	}
}

}
