#+build darwin
#+test
package composer_native

// The composer's route driven by real selectors on a view of an installed class,
// in a window that is never ordered. AppKit windows need the main thread, so these
// run only inline.

import events "../../../vendor/gekko/tests/command_keys/events"
import kana "../../key_rules/test_event"
import sh "../../stream_history"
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
_ :: events.Answers
_ :: kana.Answers
_ :: sh.Pos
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
	escape_probe, pending_mark: bool,
	escape_interprets, interprets: int,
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
imp_interpret :: proc "c" (self: rawptr, sel: NS.SEL, events: rawptr) {
	context = runtime.default_context()
	fake.interprets += 1
	if fake.escape_probe {
		fake.escape_interprets += 1
		(^AK.TextInputClient)(self)->doCommandBySelector(intrinsics.objc_find_selector("cancelOperation:"))
		return
	}
	// The runtime owns the superclass implementation for the lifetime of the test class.
	next := cast(proc "c" (rawptr, NS.SEL, rawptr))ObjC.class_getMethodImplementation(
		intrinsics.objc_find_class("NSView"), sel)
	next(self, sel, events)
}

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
	testing.expect(t, bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("interpretKeyEvents:"), auto_cast imp_interpret, "v@:@")))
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
open :: proc(t: ^testing.T, f: ^Fixture, mode := composer.Mode.Code, allocator := context.allocator) {
	cls := view_class(t)
	fake = {}
	cfg := composer.config_default()
	cfg.mode = mode
	testing.expect_value(t, composer.controller_init(&f.c, cfg, allocator), .None)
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
	route_focus(nil, &f.a, false)
	send_insert(f.view, "遅")
	testing.expect_value(t, draft(&f), "abかな")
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
	route_focus(nil, &f.a, false)
	fake.armed = false
	testing.expect(t, fake.calls == 1, "called once")
	testing.expectf(t, draft(&f) == "abかな" && !strings.contains(draft(&f), "遅"), "遅 reached the draft: %q", draft(&f))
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

@(test)
routed_host_ends :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for mode in ([?]composer.Mode{.Code, .Rich}) {
		for action in ([?]string{"blur", "key loss", "escape", "close", "undo", "redo", "click", "outside"}) {
			f: Fixture
			open(t, &f, mode)
			defer close(t, &f)
			send_insert(f.view, "ab")
			send_mark(f.view, "かな")
			testing.expect(t, composer.controller_marked(&f.c))
			fake.armed = true
			switch action {
			case "blur":
				win.focus_seed(&f.w, true, win.focus_state(&f.w).responder)
				route_focus(&f.w, &f.a, false)
			case "key loss":
				route_focus(&f.w, &f.a, false)
				testing.expect(t, composer.controller_marked(&f.c) && fake.calls == 0)
				win.focus_seed(&f.w, true, win.focus_state(&f.w).responder)
				route_focus(&f.w, &f.a, true)
				route_pointer(&f.w, &f.a, {kind = .Down, x = 60, y = 200})
			case "outside":
				route_pointer(&f.w, &f.a, {kind = .Down, x = -1, y = -1})
			case "escape":
				fake.escape_probe = true
				intrinsics.objc_send(nil, (^NS.Object)(f.view), "keyDown:", key_down("\x1b", u16(win.KEY_ESCAPE), 0, false))
				testing.expect_value(t, fake.escape_interprets, 0)
			case "close": testing.expect(t, detach(&f.a))
			case "undo", "redo":
				flags := COMMAND
				if action == "redo" {flags |= 1 << 17}
				testing.expect(t, intrinsics.objc_send(bool, (^NS.Object)(f.view), "performKeyEquivalent:", key_down("z", u16(win.KEY_Z), flags, false)))
			case "click":
				testing.expect_value(t, route_pick(&f.a, 60, 200), EQUAL_EDITOR_TARGET)
				route_pointer(&f.w, &f.a, {kind = .Down, x = 60, y = 200})
			}
			testing.expectf(t, fake.calls == 1, "%s: called once, got %d", action, fake.calls)
			committed := action == "blur" || action == "key loss" || action == "close" || action == "click" || action == "outside"
			want := "abかな" if committed else "ab"
			testing.expectf(t, !composer.controller_marked(&f.c) && draft(&f) == want, "%v %s: draft %q", mode, action, draft(&f))
			if committed {
				composer.controller_set_focus(&f.c, true)
				undone, err := composer.controller_undo(&f.c)
				testing.expect(t, undone && err == .None)
				testing.expect_value(t, draft(&f), "ab")
			}
		}
	}
}

@(test)
routed_refused_press :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for mode in ([?]composer.Mode{.Code, .Rich}) {
		// lifetime: the fixture releases its controller before the allocator state goes out of scope.
		refusing := History_Test_Allocator{backing=context.allocator}
		f: Fixture
		open(t, &f, mode, runtime.Allocator{procedure=history_test_allocate, data=&refusing})
		defer close(t, &f)
		send_insert(f.view, "ab")
		send_mark(f.view, "かな")
		fake.armed = true
		before := composer.controller_selection(&f.c)
		refusing.fail = true
		route_pointer(&f.w, &f.a, {kind=.Down, x=60, y=200})
		refusing.fail = false
		testing.expect(t, fake.calls == 0 && composer.controller_marked(&f.c) && draft(&f) == "abかな",
			"refused press keeps the mark")
		testing.expect_value(t, composer.controller_selection(&f.c), before)
		testing.expect_value(t, composer.controller_draft(&f.c), "ab")
		route_pointer(&f.w, &f.a, {kind=.Down, x=60, y=200})
		testing.expect(t, fake.calls == 1 && !composer.controller_marked(&f.c) && draft(&f) == "abかな")
	}
}

@(test)
routed_input_method_ends :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for mode in ([?]composer.Mode{.Code, .Rich}) {
		f: Fixture
		open(t, &f, mode)
		defer close(t, &f)
		fake.armed = true
		c := (^AK.TextInputClient)(f.view)
		for action in ([?]string{"insert", "unmark", "empty", "cancel"}) {
			send_mark(f.view, "かな")
			testing.expect(t, bool(c->hasMarkedText()))
			switch action {
			case "insert": send_insert(f.view, "か")
			case "unmark": c->unmarkText()
			case "empty": send_mark(f.view, "")
			case "cancel": c->doCommandBySelector(intrinsics.objc_find_selector("cancelOperation:"))
			}
			testing.expectf(t, !bool(c->hasMarkedText()) && fake.calls == 0, "%v %s: input method ends without discard", mode, action)
		}
		testing.expect_value(t, draft(&f), "かかな")
	}
}

@(test)
routed_marked_replacement :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for mode in ([?]composer.Mode{.Code, .Rich}) {
		f: Fixture
		open(t, &f, mode)
		defer close(t, &f)
		send_insert(f.view, "abcd")
		composer.controller_set_selection(&f.c, document.selection_cursor(3))
		send_mark(f.view, "xy")
		c := (^AK.TextInputClient)(f.view)
		c->setMarkedText(NS.id(ns("Z")), {1, 0}, {3, 1})
		testing.expectf(t, draft(&f) == "abcZyd", "partial replacement: %q", draft(&f))
		testing.expect_value(t, c->markedRange(), NS._NSRange{3, 1})
		c->insertText(NS.id(ns("Q")), {4, 1})
		testing.expect_value(t, draft(&f), "abcZQd")
		undo := key_down("z", u16(win.KEY_Z), COMMAND, false)
		testing.expect(t, intrinsics.objc_send(bool, (^NS.Object)(f.view), "performKeyEquivalent:", undo))
		testing.expect_value(t, draft(&f), "abcd")
		composer.controller_set_selection(&f.c, document.selection_cursor(3))
		send_mark(f.view, "xy")
		c->setMarkedText(NS.id(ns("W")), {1, 0}, {4, 2})
		testing.expectf(t, draft(&f) == "abcxW", "replacement past the preedit: %q", draft(&f))
	}
}

@(test)
routed_refusal_ends_once :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	send_insert(f.view, "a😀b")
	send_mark(f.view, "xy")
	fake.armed = true
	c := (^AK.TextInputClient)(f.view)
	c->setMarkedText(NS.id(ns("Z")), {1, 0}, {2, 1})
	testing.expect(t, !bool(c->hasMarkedText()) && fake.calls == 1, "refusal ends the mark once")
	testing.expect_value(t, f.a.session.last, ime.Error.Rejected)
	testing.expect_value(t, draft(&f), "a😀bxy")
}

@(test)
routed_deferred_detach :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	send_insert(f.view, "ab")
	send_mark(f.view, "xy")
	fake.armed = true
	f.a.session.route.deliver = proc(user: rawptr, m: ime.Message) -> ime.Delivery {
		a := (^Adapter)(user)
		if m.kind == .Mark && !detach(a) && a.detach_pending {
			view, ok := embedded_snapshot(a)
			fake.pending_mark = ok && view.has_mark
			return .Handled
		}
		return route_deliver(user, m)
	}
	send_mark(f.view, "Z")
	testing.expect(t, ime.bound_session(f.view) == nil, "deferred detach unbinds the view")
	testing.expect(t, fake.pending_mark && fake.calls == 1, "deferred detach reports the mark once")
	testing.expect_value(t, composer.controller_draft(&f.c), "abxy")
}

@(test)
routed_equal_reconversion :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for mode in ([?]composer.Mode{.Code, .Rich}) {
		for action in ([?]string{"insert", "unmark", "transfer"}) {
			f: Fixture
			open(t, &f, mode)
			defer close(t, &f)
			send_insert(f.view, "a日本b")
			composer.controller_set_selection(&f.c, {1, 7})
			c := (^AK.TextInputClient)(f.view)
			fake.armed = true
			defer fake.armed = false
			c->setMarkedText(NS.id(ns("日本")), {0, 2}, {NS.UInteger(ime.NOT_FOUND), 0})
			testing.expect(t, bool(c->hasMarkedText()))
			switch action {
			case "insert": send_insert(f.view, "日本")
			case "unmark": c->unmarkText()
			case "transfer":
				win.focus_seed(&f.w, true, win.focus_state(&f.w).responder)
				route_focus(&f.w, &f.a, false)
			}
			testing.expectf(t, composer.controller_selection(&f.c) == document.selection_cursor(7),
				"%v %s: caret after the accepted text", mode, action)
			testing.expect_value(t, draft(&f), "a日本b")
			testing.expect(t, !bool(c->hasMarkedText()))
			testing.expect_value(t, fake.calls, 1 if action == "transfer" else 0)
			composer.controller_set_focus(&f.c, true)
			undone, err := composer.controller_undo(&f.c)
			testing.expect(t, undone && err == .None && draft(&f) == "")
		}
	}
}


@(test)
kana_shortcuts :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	send_insert(f.view, "ab")
	ev := events.Answers{type = events.DOWN, flags = events.COMMAND, code = 0, plain = ns("ち"), command = NS.AT("z")}
	event := events.event(&ev)
	defer events.dispose(event)
	testing.expect(t, intrinsics.objc_send(bool, (^NS.Object)(f.view), "performKeyEquivalent:", event))
	testing.expect_value(t, draft(&f), "")
}

@(test)
stale_return :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for value in ([5]string{"\r", "\n", "\x03", "", "\x01"}) {
		f: Fixture
		open(t, &f)
		defer close(t, &f)
		c := (^AK.TextInputClient)(f.view)
		c->setMarkedText(NS.id(ns("かな")), {0, 1}, {NS.UInteger(ime.NOT_FOUND), 0})
		if value == "" {
			c->doCommandBySelector(intrinsics.objc_find_selector("insertNewline:"))
		} else {
			send_insert(f.view, value)
		}
		testing.expect(t, !composer.controller_marked(&f.c))
		testing.expect_value(t, draft(&f), "かな" if value == "\x01" else "かな\n")
		if value != "\x01" {
			ok, err := composer.controller_undo(&f.c)
			testing.expect(t, ok && err == .None)
			testing.expect_value(t, draft(&f), "かな")
		}
		ok, err := composer.controller_undo(&f.c)
		testing.expect(t, ok && err == .None)
		testing.expect_value(t, draft(&f), "")
	}
}

@(test)
quit_without_menu :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	// lifetime: the fixture window borrows the backend and close counter during the test.
	closes := 0
	backend := win.Backend{
		data = &closes,
		modal_busy = proc(_: ^win.Backend, _: ^win.Window) -> bool {return false},
		close_now = proc(b: ^win.Backend, _: ^win.Window) {(^int)(b.data)^ += 1},
		display = proc(_: ^win.Backend, _: ^win.Window) {},
	}
	f.w.b, f.w.ctx, f.w.user = &backend, context, &f.a
	f.w.phase, f.w.callbacks = .Live, true
	f.w.hooks.close_request = route_close_request
	defer f.w.b = nil
	send_mark(f.view, "かな")
	if !testing.expect(t, composer.controller_marked(&f.c)) {return}
	event := key_down("q", 12, COMMAND, false)
	testing.expect(t, !intrinsics.objc_send(bool, (^NS.Object)(f.view), "performKeyEquivalent:", event))
	testing.expect(t, closes == 0 && composer.controller_marked(&f.c))
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "keyDown:", event)
	testing.expect_value(t, closes, 1)
	testing.expect(t, !composer.controller_marked(&f.c))
	testing.expect_value(t, draft(&f), "かな")
	testing.expect_value(t, fake.interprets, 0)
}

@(test)
marked_known_chords :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	fake.escape_probe = true // An accidental interpretation stays within the fixture.
	c := (^AK.TextInputClient)(f.view)
	for row in ([?]struct {letter: string, code: u16, extra: u64}{
		{"a", 0, 0}, {"c", 8, 0}, {"j", 38, 0}, {"z", 6, 0}, {"z", 6, events.SHIFT}, {"\r", 36, 0},
	}) {
		send_mark(f.view, "かな")
		if !testing.expect(t, composer.controller_marked(&f.c)) {return}
		ev := events.Answers{type = events.DOWN, flags = events.COMMAND | row.extra,
			code = row.code, plain = ns("つ"), command = ns(row.letter)}
		event := events.event(&ev)
		defer events.dispose(event)
		intrinsics.objc_send(nil, (^NS.Object)(f.view), "keyDown:", event)
		testing.expectf(t, fake.interprets == 0, "Command-%q bypasses interpretation", row.letter)
		c->doCommandBySelector(intrinsics.objc_find_selector("cancelOperation:"))
	}
	testing.expect_value(t, f.submitted, 0)
}


@(test)
selector_keeps_mark :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	send_mark(f.view, "かな")
	if !testing.expect(t, composer.controller_marked(&f.c)) {return}
	c := (^AK.TextInputClient)(f.view)
	before := c->selectedRange()
	c->doCommandBySelector(intrinsics.objc_find_selector("selectAll:"))
	testing.expect(t, composer.controller_marked(&f.c))
	testing.expect_value(t, composer.controller_draft(&f.c), "")
	testing.expect_value(t, c->selectedRange(), before)
}

@(test)
kana_vim_commands :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	testing.expect(t, intrinsics.objc_send(bool, (^NS.Object)(f.window), "makeFirstResponder:", f.view))
	add(t, &f.a, "ab cd ま ef")
	if !testing.expect(t, update_layout(&f.a, {width = 400, height = 300, revision = 1}) && history_ready(&f.a)) {return}
	sh.place(&f.a.history, {}, false)
	for row in ([?]struct {code: u16, typed: string}{{13, "て"}, {44, "め"}, {38, "ま"}}) {
		answers: kana.Answers
		event := kana.event(&answers, row.code, ns(row.typed))
		defer kana.dispose(event)
		testing.expect_value(t, route_text_key(&f.a, event, {}), ime.Key_Route.Consumed)
		testing.expect_value(t, f.a.history.head, sh.Pos{0, 3})
	}
	testing.expect_value(t, string(f.a.history_vim.ctl.prompt_buf[:]), "ま")
	vim_enter(t, &f.a)
	sh.place(&f.a.history, {}, false)
	testing.expect(t, history_hop_start(&f.a))
	label: kana.Answers
	event := kana.event(&label, 0, ns("ち"))
	defer kana.dispose(event)
	testing.expect_value(t, route_text_key(&f.a, event, {}), ime.Key_Route.Consumed)
	testing.expect_value(t, f.a.history.head, sh.Pos{0, 3})
}

}
