#+build darwin
#+test
package main

// The terminal's route driven by real selectors on a view of an installed class, in
// a window that is never ordered. AppKit windows need the main thread, so these run
// only inline. No process runs and the clipboard is memory.

import events "../../../vendor/gekko/tests/command_keys/events"
import kana "../../key_rules/test_event"
import hp "../../hop/session"
import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:testing"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "../../../vendor/gekko/ime"
import window "../../../vendor/gekko/window"
import tp "../process"
import gt "../../../vendor/gekko/gputest"
_ :: gt.Fixture
import tv "../view"
import term ".."

// Without ODIN_TEST_INLINE nothing below is compiled; -vet still sees the imports used.
_ :: intrinsics.type_is_integer
_ :: runtime.Context
_ :: strings.Builder
_ :: testing.T
_ :: events.Answers
_ :: kana.Answers
_ :: hp.Session
_ :: AK.View
_ :: NS.Object
_ :: ObjC.id
_ :: ime.Session
_ :: window.Native
_ :: tp.Runner
_ :: tv.View
_ :: term.Session

when #config(ODIN_TEST_INLINE, false) {

@(private = "file")
Fake_Context :: struct {
	armed: bool, // inputContext answers with the fake
	view:  rawptr,
	calls, invalidations: int,
}

@(private = "file")
fake: Fake_Context
@(private = "file")
fake_object: rawptr
@(private = "file")
real_input_context: rawptr
@(private = "file")
undo_calls: int
@(private = "file")
interprets: int
@(private = "file")
observe_interpretation: bool

@(private = "file")
imp_interpret :: proc "c" (self: rawptr, sel: NS.SEL, events: rawptr) {
	interprets += 1
	if observe_interpretation {return}
	next := cast(proc "c" (rawptr, NS.SEL, rawptr))ObjC.class_getMethodImplementation(
		intrinsics.objc_find_class("NSView"), sel)
	next(self, sel, events)
}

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
imp_undo :: proc "c" (_: rawptr, _: NS.SEL, _: rawptr) {
	undo_calls += 1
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
classes :: proc(t: ^testing.T) -> (view_cls: NS.Class) {
	name :: "EmakiTerminalRouteTestView"
	if c := ObjC.objc_getClass(name); c != nil {
		return (NS.Class)(c)
	}
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"), name, 0)
	testing.expect(t, install_class(cls))
	real_input_context = rawptr(ObjC.class_getMethodImplementation(intrinsics.objc_find_class("NSView"), ObjC.sel_registerName("inputContext")))
	testing.expect(t, bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("inputContext"), auto_cast imp_input_context, "@@:")))
	testing.expect(t, bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("interpretKeyEvents:"), auto_cast imp_interpret, "v@:@")))
	ObjC.objc_registerClassPair(cls)

	fc := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "EmakiTerminalFakeInputContext", 0)
	ObjC.class_addMethod(fc, ObjC.sel_registerName("discardMarkedText"), auto_cast imp_discard, "v@:")
	ObjC.class_addMethod(fc, ObjC.sel_registerName("invalidateCharacterCoordinates"), auto_cast imp_invalidate, "v@:")
	ObjC.objc_registerClassPair(fc)
	fake_object = intrinsics.objc_send(rawptr, (^NS.Object)(intrinsics.objc_send(rawptr, (^NS.Object)(fc), "alloc")), "init")

	rc := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSResponder"), "EmakiTerminalUndoResponder", 0)
	ObjC.class_addMethod(rc, ObjC.sel_registerName("undo:"), auto_cast imp_undo, "v@:@")
	ObjC.objc_registerClassPair(rc)
	return cls
}

@(private = "file")
Fixture :: struct {
	h:      Host,
	view:   rawptr,
	window: rawptr,
}

@(private = "file")
hold :: proc(user: rawptr, key: tp.Key, command, cwd, path: string) -> tp.Fake_Response {
	return tp.Fake_Response{hold = true}
}

@(private = "file")
open :: proc(t: ^testing.T, f: ^Fixture) {
	cls := classes(t)
	fake = {}
	interprets = 0
	observe_interpretation = false
	if !host_init(&f.h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	if !tv.view_proj_start(&f.h.view) {
		testing.fail_now(t, "projection init failed")
	}
	f.h.up += {.Proj}
	host_use_fake(&f.h, hold)
	host_focus(&f.h, true)
	term.session_insert_text(&f.h.sess, "echo hi")
	host_after(&f.h)

	f.view = intrinsics.objc_send(rawptr, (^NS.Object)(intrinsics.objc_send(rawptr, (^NS.Object)(cls), "alloc")), "initWithFrame:", NS.Rect{{0, 0}, {100, 100}})
	win := intrinsics.objc_send(rawptr, (^NS.Object)(intrinsics.objc_find_class("NSWindow")), "alloc")
	f.window = intrinsics.objc_send(rawptr, (^NS.Object)(win), "initWithContentRect:styleMask:backing:defer:", NS.Rect{{0, 0}, {100, 100}}, NS.UInteger(0), NS.UInteger(2), bool(false))
	intrinsics.objc_send(nil, (^NS.Object)(f.window), "setReleasedWhenClosed:", bool(false))
	content := intrinsics.objc_send(rawptr, (^NS.Object)(f.window), "contentView")
	intrinsics.objc_send(nil, (^NS.Object)(content), "addSubview:", f.view)
	f.h.native = window.Native{window = (^AK.Window)(f.window), view = auto_cast f.view}
	testing.expect(t, host_attach_text(&f.h, f.view))
	f.h.up += {.Attached}
	testing.expect(t, bool(intrinsics.objc_send(bool, (^NS.Object)(f.window), "makeFirstResponder:", f.view)))
	fake.view = f.view
}

@(private = "file")
close :: proc(t: ^testing.T, f: ^Fixture) {
	fake.armed = false
	testing.expect(t, host_teardown(&f.h))
	intrinsics.objc_send(nil, (^NS.Object)(f.window), "close")
	(^NS.Object)(f.window)->release()
	(^NS.Object)(f.view)->release()
}

@(private = "file")
input :: proc(f: ^Fixture) -> string {
	return term.session_input(&f.h.sess)
}

@(private = "file")
key_down :: proc(view: rawptr, chars: string, code: u16, flags: NS.UInteger, repeat: bool, timestamp: f64) -> ^AK.Event {
	return AK.Event.keyEventWithType(.KeyDown, {0, 0}, transmute(AK.EventModifierFlags)flags, NS.TimeInterval(timestamp), 0, nil, ns(chars), ns(chars), repeat, code)
}

@(private = "file")
equivalent :: proc(view: rawptr, event: ^AK.Event) -> bool {
	return bool(intrinsics.objc_send(bool, (^NS.Object)(view), "performKeyEquivalent:", event))
}

COMMAND :: NS.UInteger(1 << 20)

@(test)
routed_late_text_after_blur :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	send_mark(f.view, "かな")
	testing.expect(t, f.h.view.proj.composing)
	host_focus(&f.h, false)
	send_insert(f.view, "遅")
	testing.expect_value(t, input(&f), "echo hi")
	testing.expect(t, !strings.contains(term.session_text(&f.h.sess), "遅"), "遅 reached the document")
}

@(test)
routed_discard_reentry :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	send_mark(f.view, "かな")
	fake.armed = true
	w: window.Window
	f.h.smoke.focus_from_window = true
	h_focus(&w, &f.h, false)
	testing.expect(t, fake.calls == 0 && f.h.view.proj.composing, "key loss keeps the prompt mark")
	window.focus_seed(&w, true, window.focus_state(&w).responder)
	h_focus(&w, &f.h, false)
	fake.armed = false
	testing.expect(t, fake.calls == 1, "called once")
	testing.expect_value(t, input(&f), "echo hi")
	testing.expect(t, !strings.contains(term.session_text(&f.h.sess), "遅"), "遅 reached the document")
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
	testing.expect_value(t, input(&f), "echo hié")
	send_mark(f.view, "に")
	send_mark(f.view, "日本")
	send_insert(f.view, "日本")
	testing.expect_value(t, input(&f), "echo hié日本")
	testing.expect(t, !bool(c->hasMarkedText()))
	send_mark(f.view, "ごみ")
	c->doCommandBySelector(intrinsics.objc_find_selector("cancelOperation:"))
	testing.expect_value(t, input(&f), "echo hié日本")
	testing.expect(t, !bool(c->hasMarkedText()))
}

@(private = "file")
Closer :: struct {
	f:      ^Fixture,
	bound:  bool,
}

@(private = "file")
close_on_write :: proc(user: rawptr) {
	c := (^Closer)(user)
	host_close(&c.f.h)
	c.bound = ime.bound_session(c.f.view) != nil && c.f.h.detach_pending
}

@(test)
routed_detach_in_callback :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	host_command(&f.h, .Select_All)
	closer := Closer{f = &f}
	f.h.mem.on_op, f.h.mem.on_op_user = close_on_write, &closer
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "copy:", rawptr(nil))
	testing.expect(t, closer.bound, "still bound inside the callback")
	testing.expect_value(t, f.h.mem.writes, 1)
	testing.expect(t, ime.bound_session(f.view) == nil, "still bound after the message")
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "copy:", rawptr(nil))
	testing.expect_value(t, f.h.mem.writes, 1)
}

@(test)
routed_command_closes :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	host_command(&f.h, .Select_All)
	closer := Closer{f = &f}
	f.h.mem.on_op, f.h.mem.on_op_user = close_on_write, &closer
	testing.expect(t, equivalent(f.view, key_down(f.view, "c", 8, COMMAND, false, 1)))
	testing.expect(t, closer.bound, "still bound inside the callback")
	testing.expect_value(t, f.h.mem.writes, 1)
	testing.expect(t, ime.bound_session(f.view) == nil && f.h.view.proj.up == false)
	testing.expect(t, !equivalent(f.view, key_down(f.view, "c", 8, COMMAND, false, 2)))
	testing.expect_value(t, f.h.mem.writes, 1)
}

@(test)
routed_discard_on_close :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for deferred in ([?]bool{false, true}) {
		f: Fixture
		open(t, &f)
		send_mark(f.view, "かな")
		fake.armed = true
		if deferred {
			f.h.in_native = 1
			f.h.view.proj.in_hook = 1
		}
		host_close(&f.h)
		if deferred {
			testing.expect_value(t, fake.calls, 0)
			f.h.view.proj.in_hook = 0
			text_done(&f.h)
		}
		testing.expect(t, fake.calls == 1, "called once")
		testing.expect(t, ime.bound_session(f.view) == nil, "the view was still bound after close")
		testing.expect(t, !strings.contains(term.session_text(&f.h.sess), "遅"), "遅 reached the document")
		close(t, &f)
	}
}

@(test)
routed_equivalents :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	host_command(&f.h, .Select_All)
	testing.expect(t, equivalent(f.view, key_down(f.view, "c", 8, COMMAND, false, 1)))
	testing.expect_value(t, f.h.mem.writes, 1)
	testing.expect(t, equivalent(f.view, key_down(f.view, "c", 8, COMMAND, true, 2)), "a repeat is consumed")
	testing.expect_value(t, f.h.mem.writes, 1)
	testing.expect(t, !equivalent(f.view, key_down(f.view, "q", 12, COMMAND, false, 3)))
}

@(test)
routed_key_repeat :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	for i in 0 ..< 3 {
		intrinsics.objc_send(nil, (^NS.Object)(f.view), "keyDown:", key_down(f.view, "x", 7, 0, i > 0, f64(i + 1)))
	}
	testing.expectf(t, input(&f) == "echo hixxx", "xxx: got %q", input(&f))
}

@(test)
routed_actions :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	host_command(&f.h, .Select_All)
	escape := 0
	host_key_input(&f.h, Key_Input{key_code = window.KEY_ESCAPE, typed = "\x1b", chars = "\x1b", timestamp = 1, identity = &escape})
	testing.expect(t, !tv.view_text_permitted(&f.h.view), "text input is refused in Normal mode")
	term.session_select(&f.h.sess, term.session_prompt_start(&f.h.sess), term.session_len(&f.h.sess))
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "copy:", rawptr(nil))
	testing.expectf(t, f.h.mem.writes == 1, "copy ran %d times", f.h.mem.writes)

	rc := (^NS.Object)(ObjC.objc_getClass("EmakiTerminalUndoResponder"))
	responder := intrinsics.objc_send(rawptr, (^NS.Object)(intrinsics.objc_send(rawptr, rc, "alloc")), "init")
	defer (^NS.Object)(responder)->release()
	previous := intrinsics.objc_send(rawptr, (^NS.Object)(f.view), "nextResponder")
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "setNextResponder:", responder)
	undo_calls = 0
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "undo:", rawptr(nil))
	testing.expect_value(t, undo_calls, 1)
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "setNextResponder:", previous)
}

@(test)
routed_conversion_failure :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	lone := [1]u16{0xD800}
	bad := intrinsics.objc_send(^NS.String, (^NS.Object)(intrinsics.objc_send(rawptr, (^NS.Object)(intrinsics.objc_find_class("NSString")), "alloc")), "initWithCharacters:length:", raw_data(lone[:]), NS.UInteger(1))
	defer (^NS.Object)(bad)->release()
	(^AK.TextInputClient)(f.view)->insertText(NS.id(bad), {NS.UInteger(ime.NOT_FOUND), 0})
	testing.expect_value(t, input(&f), "echo hi")
	send_insert(f.view, "a")
	testing.expect_value(t, input(&f), "echo hia")
}

@(test)
follow_scroll_and_edge :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for scale in ([2]f64{1, 2}) {
		gpu: gt.Fixture
		if !testing.expect_value(t, gt.init(&gpu), gt.Status.Ok) {return}
		defer testing.expect_value(t, gt.destroy(&gpu), gt.Status.Ok)
		f: Fixture
		open(t, &f)
		defer close(t, &f)
		h := &f.h
		if !testing.expect(t, tv.view_attach_renderer(&h.view, gt.renderer(&gpu))) {return}
		testing.expect(t, tv.view_resize(&h.view, {width=100, height=100, scale=scale, pixel_w=int(100*scale), pixel_h=int(100*scale), revision=1}))
		h.view.to_screen, h.view.from_screen, h.view.screen_user = screen_to, screen_from, h
		req, submitted, _ := term.session_submit(&h.sess, 1)
		defer term.request_destroy(&req)
		if !testing.expect_value(t, submitted, term.Submit_Status.Dispatched) {return}
		output, alloc_err := strings.repeat("output\n", 40, context.temp_allocator)
		if !testing.expect(t, alloc_err == nil) {return}
		done, _ := term.session_complete(&h.sess, {generation=req.generation, serial=req.serial, kind=req.kind, stdout=output})
		testing.expect_value(t, done, term.Complete_Status.Applied)
		host_after(h)
		h.mode = .Interactive
		h_scroll(nil, h, {x=20, y=20, dy=-5000, precise=true})
		send_mark(f.view, "かな")
		fake.armed = true
		defer fake.armed = false
		host_disposition(h, 1, false)
		testing.expect_value(t, fake.invalidations, 0)
		host_disposition(h, 1, true)
		testing.expect(t, fake.invalidations == 1, "terminal disposition invalidates the marked caret")
		before := h.follow.seen[0]
		host_disposition(h, 2, true)
		testing.expect_value(t, fake.invalidations, 1)
		h_scroll(nil, h, {x=20, y=20, dy=5, precise=true})
		host_disposition(h, 3, true)
		after := h.follow.seen[0]
		testing.expectf(t, after.x == before.x && abs(after.y + after.h - (before.y + before.h - 5)) < 0.001,
			"scroll moved the top of the caret by five points: %v -> %v, scroll %v", before, after, h.view.scroll_y)
		testing.expect_value(t, fake.invalidations, 2)
		h_scroll(nil, h, {x=20, y=20, dy=500, precise=true})
		host_disposition(h, 4, true)
		c := (^AK.TextInputClient)(f.view)
		loc := c->markedRange().location
		actual: NS._NSRange
		edge := c->firstRectForCharacterRange({loc, 0}, &actual)
		testing.expect(t, uint(loc) != ime.NOT_FOUND && actual.location == loc && edge.size.height == 1 && f64(edge.origin.x) == before.x)
		testing.expect_value(t, fake.invalidations, 3)
		c->unmarkText()
		host_disposition(h, 5, true)
		testing.expect(t, !h.follow.valid && fake.invalidations == 3)
	}
}

@(test)
routed_paste_while_composing :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	f.h.mode = .Interactive
	testing.expect(t, tv.view_resize(&f.h.view, {width = 100, height = 100, scale = 1, pixel_w = 100, pixel_h = 100, revision = 1}))
	send_mark(f.view, "かな")
	fake.armed = true
	c := (^AK.TextInputClient)(f.view)
	for action in ([?]string{"paste", "undo", "click"}) {
		switch action {
		case "paste": testing.expect(t, !host_command(&f.h, .Paste))
		case "undo":
			before := undo_calls
			_ = equivalent(f.view, key_down(f.view, "z", 6, COMMAND, false, 1))
			testing.expect_value(t, undo_calls, before)
		case "click": h_pointer(nil, &f.h, {kind = .Down, x = 10, y = 75})
		}
		testing.expectf(t, fake.calls == 0 && bool(c->hasMarkedText()), "%s leaves the mark alive without discarding", action)
		testing.expect_value(t, input(&f), "echo hi")
	}
	c->doCommandBySelector(intrinsics.objc_find_selector("cancelOperation:"))
	testing.expect(t, !bool(c->hasMarkedText()) && fake.calls == 0, "input method ends without discard")
	testing.expect_value(t, input(&f), "echo hi")
}


@(test)
kana_shortcuts :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	host_command(&f.h, .Select_All)
	ev := events.Answers{type = events.DOWN, flags = events.COMMAND, code = 8, plain = ns("そ"), command = NS.AT("c")}
	event := events.event(&ev)
	defer events.dispose(event)
	testing.expect(t, equivalent(f.view, (^AK.Event)(event)))
	testing.expect_value(t, f.h.mem.writes, 1)
}

@(test)
stale_return_terminal :: proc(t: ^testing.T) {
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
		testing.expect(t, !f.h.view.proj.composing)
		testing.expect_value(t, input(&f), "echo hiかな")
	}
}

@(test)
quit_without_menu :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	observe_interpretation = true
	// lifetime: the fixture host borrows the test window and close counter through Quit.
	closes := 0
	backend := window.Backend{
		data = &closes,
		modal_busy = proc(_: ^window.Backend, _: ^window.Window) -> bool {return false},
		close_now = proc(b: ^window.Backend, _: ^window.Window) {(^int)(b.data)^ += 1},
		display = proc(_: ^window.Backend, _: ^window.Window) {},
	}
	w := window.Window{b = &backend, ctx = context, user = &f.h, phase = .Live, callbacks = true,
		hooks = {close_request = h_close_request}}
	f.h.win = &w
	defer f.h.win = nil
	send_mark(f.view, "かな")
	if !testing.expect(t, f.h.view.proj.composing) {return}
	event := key_down(f.view, "q", 12, COMMAND, false, 1)
	testing.expect(t, !equivalent(f.view, event))
	testing.expect(t, closes == 0 && f.h.view.proj.composing)
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "keyDown:", event)
	testing.expect_value(t, closes, 1)
	testing.expect(t, !f.h.view.proj.composing)
	testing.expect_value(t, input(&f), "echo hiかな")
	testing.expect_value(t, interprets, 0)
}

@(test)
marked_known_chords :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	observe_interpretation = true
	send_mark(f.view, "かな")
	if !testing.expect(t, f.h.view.proj.composing) {return}
	for row in ([?]struct {letter: string, code: u16}{{"a", 0}, {"c", 8}, {"x", 7}, {"v", 9}, {"z", 6}}) {
		event := key_down(f.view, row.letter, row.code, COMMAND, false, 1)
		intrinsics.objc_send(nil, (^NS.Object)(f.view), "keyDown:", event)
		testing.expectf(t, interprets == 0, "Command-%q bypasses interpretation", row.letter)
		testing.expect(t, f.h.view.proj.composing)
	}
}

@(test)
kana_vim_commands :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	observe_interpretation = true
	term.session_enter_normal(&f.h.sess)
	term.session_select(&f.h.sess, 0, 0)
	host_after(&f.h)
	for row in ([?]struct {code: u16, typed: string}{{38, "ま"}, {44, "め"}, {38, "ま"}}) {
		answers: kana.Answers
		event := kana.event(&answers, row.code, ns(row.typed))
		defer kana.dispose(event)
		intrinsics.objc_send(nil, (^NS.Object)(f.view), "keyDown:", event)
		testing.expect(t, term.session_selection(&f.h.sess).head > 0)
	}
	testing.expect_value(t, term.session_vim_snapshot(&f.h.sess).prompt_text, "ま")
	term.session_key(&f.h.sess, "escape", false)
	term.session_select(&f.h.sess, 0, 0)
	host_after(&f.h)

	// Stage the same Hop session as the view with an unfiltered row, so the
	// key route can be exercised without a renderer or a shown window.
	v, sess := &f.h.view, &f.h.sess
	if !testing.expect(t, term.session_begin_owner(sess, .Hop)) {return}
	v.hop_rev = term.session_revision(sess)
	v.hop_head = term.session_selection(sess).head
	v.hop_scroll = {v.scroll_x, v.scroll_y}
	v.hop_size = {v.m.width, v.m.height}
	result, err := hp.session_start(&v.hop, term.session_document(sess), .Word, {row_to = 1}, v.hop_rev)
	v.hop_active = result.kind == .Pending && err == .None
	if !testing.expect(t, v.hop_active) {return}
	target, found := hp.session_target(&v.hop, 0)
	if !testing.expect(t, found && len(hp.session_suffix(&v.hop, 0)) == 1 && hp.session_suffix(&v.hop, 0)[0] == 'a') {return}
	label: kana.Answers
	event := kana.event(&label, 0, ns("ち"))
	defer kana.dispose(event)
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "keyDown:", event)
	testing.expect_value(t, term.session_selection(sess).head, target.byte)
	testing.expect_value(t, f.h.stats.jumps, 1)
	testing.expect_value(t, interprets, 0)
}

@(test)
selector_keeps_mark :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	open(t, &f)
	defer close(t, &f)
	c := (^AK.TextInputClient)(f.view)
	c->setMarkedText(NS.id(ns("かな")), {0, 1}, {NS.UInteger(ime.NOT_FOUND), 0})
	if !testing.expect(t, f.h.view.proj.composing) {return}
	before := c->selectedRange()
	selection := term.session_selection(&f.h.sess)
	selector := intrinsics.objc_find_selector("selectAll:")
	c->doCommandBySelector(selector)
	testing.expect(t, f.h.view.proj.composing)
	testing.expect_value(t, input(&f), "echo hi")
	testing.expect_value(t, term.session_selection(&f.h.sess), selection)
	testing.expect_value(t, c->selectedRange(), before)

	c->unmarkText()
	c->doCommandBySelector(selector)
	testing.expect(t, !f.h.view.proj.composing)
	testing.expect_value(t, input(&f), "echo hiかな")
	testing.expect(t, c->selectedRange().length != 0)
}

}
