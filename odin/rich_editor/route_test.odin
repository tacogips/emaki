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
	(^AK.TextInputClient)(fake.view)->insertText(NS.id(win_str("遅")), win_nf())
}

@(private = "file")
imp_invalidate :: proc "c" (_: rawptr, _: NS.SEL) {fake.invalidations += 1}

// Adds the armable inputContext to the rig's view class once.
@(private = "file")
arm_input_context :: proc(view: rawptr) {
	if fake_object == nil {
		real_input_context = rawptr(ObjC.class_getMethodImplementation(intrinsics.objc_find_class("NSView"), ObjC.sel_registerName("inputContext")))
		ObjC.class_addMethod(win_class, ObjC.sel_registerName("inputContext"), auto_cast imp_input_context, "@@:")
		fc := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "RichEditorFakeInputContext", 0)
		ObjC.class_addMethod(fc, ObjC.sel_registerName("discardMarkedText"), auto_cast imp_discard, "v@:")
		ObjC.class_addMethod(fc, ObjC.sel_registerName("invalidateCharacterCoordinates"), auto_cast imp_invalidate, "v@:")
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
	host_focus(nil, r.h, false)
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
	host_focus(nil, r.h, false)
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

@(test)
follow_keeps_timer :: proc(t: ^testing.T) {
	h: Host
	testing.expect(t, !timer_needed(&h))
	h.follow.valid = true
	testing.expect(t, timer_needed(&h))
	h.frames.closing = true
	testing.expect(t, !timer_needed(&h))
}

@(test)
follow_scroll_and_edge :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	value, alloc_err := strings.repeat("first row\n", 40, context.allocator)
	if !testing.expect(t, alloc_err == nil) {return}
	defer delete(value)
	for scale in ([2]f64{1, 2}) {
		r: Win_Rig
		if !win_rig_init(t, &r, value, scale) {return}
		defer win_rig_destroy(t, &r)
		arm_input_context(r.view)
		fake.armed = true
		defer fake.armed = false
		win_select(&r, 10, 10)
		c := (^AK.TextInputClient)(r.view)
		c->setMarkedText(NS.id(win_str("かな")), win_range(2, 0), win_nf())
		host_disposition(r.h, 1, false)
		testing.expect(t, fake.invalidations == 0, "abandoned frame must not invalidate")
		host_disposition(r.h, 1, true)
		testing.expect_value(t, fake.invalidations, 1)
		host_disposition(r.h, 2, true)
		testing.expect_value(t, fake.invalidations, 1)
		loc := c->markedRange().location
		actual := win_nf()
		before := c->firstRectForCharacterRange({loc, 0}, &actual)
		testing.expect_value(t, actual.location, loc)
		host_scroll(nil, r.h, {x = PANEL_X + 20, y = PANEL_Y + 30, dy = -5, precise = true})
		host_disposition(r.h, 3, true)
		after := c->firstRectForCharacterRange({loc, 0}, &actual)
		testing.expectf(t, after.origin.x == before.origin.x && after.origin.y == before.origin.y + 5,
			"scale %v: caret %v -> %v at scroll %v", scale, before, after, r.f.p.scroll_y)
		testing.expect_value(t, fake.invalidations, 2)
		host_scroll(nil, r.h, {x = PANEL_X + 20, y = PANEL_Y + 30, dy = -500, precise = true})
		edge := c->firstRectForCharacterRange({loc, 0}, &actual)
		testing.expect(t, actual.location == loc && edge.size.height == 1 && edge.origin.x == before.origin.x, "hidden mark reports the pane edge")
		host_disposition(r.h, 4, true)
		testing.expect_value(t, fake.invalidations, 3)
		c->unmarkText()
		host_disposition(r.h, 5, true)
		testing.expect(t, fake.invalidations == 3 && !r.h.follow.valid)
	}
}

@(test)
routed_host_ends :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for action in ([?]string{"blur", "key loss", "refused press", "close", "undo", "paste", "click", "input method"}) {
		r: Win_Rig
		if !win_rig_init(t, &r, "abc") {return}
		defer win_rig_destroy(t, &r)
		arm_input_context(r.view)
		fake.armed = true
		defer fake.armed = false
		win_select(&r, 3, 3)
		c := (^AK.TextInputClient)(r.view)
		c->setMarkedText(NS.id(win_str("かな")), win_range(2, 0), win_nf())
		testing.expect(t, bool(c->hasMarkedText()))
		switch action {
		case "blur": host_focus(nil, r.h, false)
		case "key loss":
			w: window.Window
			host_focus(&w, r.h, false)
			testing.expect(t, bool(c->hasMarkedText()) && fake.calls == 0, "key loss keeps the mark")
			window.focus_seed(&w, true, window.focus_state(&w).responder)
			host_focus(&w, r.h, true)
			host_pointer(nil, r.h, {kind=.Down, x=PANEL_X + 30, y=PANEL_Y + 10})
		case "refused press":
			before := state(&r.f.p)
			backing := r.f.p.allocator
			// lifetime: the stack-owned proxy is installed only for this synchronous press.
			refusing := Fail_State{backing=backing, fail_at=1}
			r.f.p.allocator = fail_allocator(&refusing)
			host_pointer(nil, r.h, {kind=.Down, x=PANEL_X + 30, y=PANEL_Y + 10})
			r.f.p.allocator = backing
			testing.expect(t, bool(c->hasMarkedText()) && !r.h.failed && fake.calls == 0, "refused press keeps the mark")
			testing.expect_value(t, state(&r.f.p).content.selection, before.content.selection)
			host_pointer(nil, r.h, {kind=.Down, x=PANEL_X + 30, y=PANEL_Y + 10})
		case "close": host_close(nil, r.h, r.h.native, .Requested)
		case "undo": intrinsics.objc_send(nil, (^NS.Object)(r.view), "undo:", rawptr(nil))
		case "paste":
			r.clip.value, r.clip.present = "X", true
			intrinsics.objc_send(nil, (^NS.Object)(r.view), "paste:", rawptr(nil))
		case "click": host_pointer(nil, r.h, {kind = .Down, x = PANEL_X + 30, y = PANEL_Y + 10})
		case "input method": c->doCommandBySelector(intrinsics.objc_find_selector("cancelOperation:"))
		}
		want := 0 if action == "input method" else 1
		testing.expectf(t, fake.calls == want && !bool(c->hasMarkedText()), "%s: got %d discards, expected %d and an ended mark", action, fake.calls, want)
		expected := "abcかな"
		if action == "undo" || action == "input method" {expected = "abc"}
		if action == "paste" {expected = "abcかなX"}
		testing.expect_value(t, panel_text(&r.f), expected)
	}
}

@(test)
routed_hidden_clip :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Win_Rig
	if !win_rig_init(t, &r, "abc") {return}
	defer win_rig_destroy(t, &r)
	arm_input_context(r.view)
	fake.armed = true
	defer fake.armed = false
	win_select(&r, 3, 3)
	c := (^AK.TextInputClient)(r.view)
	c->setMarkedText(NS.id(win_str("かな")), win_range(2, 0), win_nf())
	r.h.client.viewport = proc(user: rawptr, m: window.Metrics, active: bool) -> Viewport {
		vp := win_viewport(user, m, active)
		vp.clip.width = 0
		return vp
	}
	win_set_focus(&r, true)
	testing.expect(t, fake.calls == 0 && r.f.p.focused && !r.f.p.vp_valid, "empty clip keeps focus and sends no discard")
	testing.expect_value(t, c->markedRange(), win_range(3, 2))
	_, err := prepare_locked(&r.f.p, nil, {}, {})
	testing.expect_value(t, err, Error.Invalid) // no panel or caret can be prepared
	host_focus(nil, r.h, false)
	testing.expect(t, fake.calls == 1 && !bool(c->hasMarkedText()), "blur while hidden ends the mark once")
}

@(test)
routed_cross_line :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Win_Rig
	if !win_rig_init(t, &r, "ab\ncd") {return}
	defer win_rig_destroy(t, &r)
	win_select(&r, 1, 4)
	c := (^AK.TextInputClient)(r.view)
	selected := c->selectedRange()
	testing.expect(t, selected == win_range(1, 3), "cross-line selected range")
	actual := win_nf()
	part := c->attributedSubstringForProposedRange(selected, &actual)
	testing.expect(t, part != nil && actual == win_range(1, 3), "cross-line substring range")
	if part != nil {
		value := intrinsics.objc_send(^NS.String, (^NS.Object)(part), "string")
		testing.expect(t, intrinsics.objc_send(bool, (^NS.Object)(value), "isEqualToString:", win_str("b\nc")))
	}
	c->insertText(NS.id(win_str("X")), selected)
	testing.expect_value(t, panel_text(&r.f), "aXd")
	intrinsics.objc_send(nil, (^NS.Object)(r.view), "undo:", rawptr(nil))
	testing.expect_value(t, panel_text(&r.f), "ab\ncd")
	win_select(&r, 1, 4)
	c->setMarkedText(NS.id(win_str("か")), win_range(1, 0), c->selectedRange())
	testing.expect_value(t, panel_text(&r.f), "aかd")
	testing.expect_value(t, c->markedRange(), win_range(1, 1))
	c->doCommandBySelector(intrinsics.objc_find_selector("cancelOperation:"))
	testing.expect_value(t, panel_text(&r.f), "ab\ncd")
}

@(test)
routed_equal_reconversion :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for action in ([?]string{"insert", "unmark", "transfer", "paste"}) {
		r: Win_Rig
		if !win_rig_init(t, &r, "a日本b") {return}
		defer win_rig_destroy(t, &r)
		arm_input_context(r.view)
		fake.armed = true
		defer fake.armed = false
		win_select(&r, 1, 7)
		history := state(&r.f.p).history
		c := (^AK.TextInputClient)(r.view)
		c->setMarkedText(NS.id(win_str("日本")), win_range(0, 2), win_nf())
		testing.expect(t, bool(c->hasMarkedText()))
		switch action {
		case "insert": c->insertText(NS.id(win_str("日本")), win_nf())
		case "unmark": c->unmarkText()
		case "transfer": host_focus(nil, r.h, false)
		case "paste":
			r.clip.value, r.clip.present = "X", true
			intrinsics.objc_send(nil, (^NS.Object)(r.view), "paste:", rawptr(nil))
		}
		end := uint(8) if action == "paste" else 7
		anchor, head := endpoints(&r.f)
		testing.expectf(t, anchor == end && head == end, "%s: caret at %d, got %d..%d", action, end, anchor, head)
		testing.expect_value(t, panel_text(&r.f), "a日本Xb" if action == "paste" else "a日本b")
		testing.expect_value(t, state(&r.f.p).history.undo, history.undo + (1 if action == "paste" else 0))
		testing.expect_value(t, state(&r.f.p).history.redo, history.redo)
		testing.expect(t, !bool(c->hasMarkedText()))
		testing.expect_value(t, fake.calls, 1 if action == "transfer" || action == "paste" else 0)
		testing.expect_value(t, r.h.bridge.repairs, 0)
		if action != "transfer" {
			testing.expect_value(t, c->selectedRange(), win_range(4 if action == "paste" else 3, 0))
		}
	}
}
