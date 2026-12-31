#+build darwin
#+test
package rich_editor

// Windowless AppKit tests for the production adapter in window.odin (review-r4.md R4-2, R4-3.1).
//
// A real, registered NSView subclass receives install_class, so every message below reaches
// Gekko's implementations, which call the editor's route. A real Host is bound to the view with
// host_bind, the same wiring host_init runs; only the screen conversion and the clipboard are
// injected (an offline bridge). The window that makes the view first responder is never
// ordered, and interpretKeyEvents: is overridden on the test class so nothing reaches the
// system input method. The class is registered once per process, so one test procedure runs the
// scenarios sequentially.

import events "../../vendor/gekko/tests/command_keys/events"
import "base:intrinsics"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import AK "vendor:darwin/AppKit"
import ime "../../vendor/gekko/ime"
import window "../../vendor/gekko/window"
import rc "../rich_commands"
import rich "../rich"
import "core:mem"
import "core:thread"
import rp "../rich_paint"
import gm "../../vendor/gekko/gpu"

Reentry :: struct {
	ran:          int,
	dispatch_err: Error,
	destroy_err:  Error,
	run_err:      Error,
	insert_last:  ime.Error,
}

Win_Rig :: struct {
	f:        Fixture,
	sc:       Screen_Test,
	clip:     Memory_Clip,
	h:        ^Host,
	view:     rawptr,
	window:   rawptr,
	scale:    f64,
	focus:    bool,
	notes:    int,
	last:     Result,
	samples:  int,
	re:       Reentry,
}

win_class: NS.Class // registered once, never disposed
win_interprets: int

win_interpret :: proc "c" (self: rawptr, _: NS.SEL, events: rawptr) {
	win_interprets += 1
}

// The view class: install_class first (swaps the Gekko implementations and adds the actions),
// then a harmless interpretKeyEvents:, then registration.
win_view :: proc() -> rawptr {
	if win_class == nil {
		cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"), "RichEditorWindowlessView", 0)
		if cls == nil {
			return nil
		}
		if !install_class(cls) {
			ObjC.objc_disposeClassPair(cls)
			return nil
		}
		if !bool(ObjC.class_addMethod(cls, intrinsics.objc_find_selector("interpretKeyEvents:"), auto_cast win_interpret, "v@:@")) {
			ObjC.objc_disposeClassPair(cls)
			return nil
		}
		ObjC.objc_registerClassPair(cls)
		win_class = cls
	}
	raw := intrinsics.objc_send(^AK.View, (^AK.View)(win_class), "alloc")
	v := intrinsics.objc_send(^AK.View, raw, "initWithFrame:", NS.Rect{{0, 0}, {400, 300}})
	return rawptr(v)
}

win_window :: proc(view: rawptr) -> rawptr {
	raw := intrinsics.objc_send(rawptr, (^NS.Object)(intrinsics.objc_find_class("NSWindow")), "alloc")
	w := intrinsics.objc_send(rawptr, (^NS.Object)(raw), "initWithContentRect:styleMask:backing:defer:", NS.Rect{{0, 0}, {400, 300}}, NS.UInteger(0), NS.UInteger(2), bool(false))
	intrinsics.objc_send(nil, (^NS.Object)(w), "setReleasedWhenClosed:", bool(false))
	content := intrinsics.objc_send(rawptr, (^NS.Object)(w), "contentView")
	intrinsics.objc_send(nil, (^NS.Object)(content), "addSubview:", view)
	return w
}

win_str :: proc(s: string) -> ^NS.String {
	o := NS.String.alloc()->initWithBytes(raw_data(s), NS.UInteger(len(s)), NS.UTF8StringEncoding)
	(^NS.Object)(o)->autorelease()
	return o
}

win_attr :: proc(s: string) -> ^NS.AttributedString {
	a := NS.AttributedString.alloc()->initWithString(win_str(s))
	(^NS.Object)(a)->autorelease()
	return a
}

win_range :: proc(loc, length: uint) -> NS._NSRange {
	return NS._NSRange{NS.UInteger(loc), NS.UInteger(length)}
}

win_nf :: proc() -> NS._NSRange {
	return win_range(ime.NOT_FOUND, 0)
}

win_key_event :: proc(chars: string, flags: u64) -> ^AK.Event {
	cs := win_str(chars)
	code: u16
	switch chars {
	case "w": code = 13
	case "u", "U": code = 32
	case "x", "X": code = 7
	case "s": code = 1
	case "q": code = 12
	case "\r": code = 36
	}
	return AK.Event.keyEventWithType(.KeyDown, NS.Point{0, 0}, transmute(AK.EventModifierFlags)NS.UInteger(flags), 0, 0, nil, cs, cs, false, code)
}

FLAG_CAPS :: u64(1 << 16)
FLAG_SHIFT :: u64(1 << 17)
FLAG_CONTROL :: u64(1 << 18)
FLAG_COMMAND :: u64(1 << 20)

win_viewport :: proc(user: rawptr, metrics: window.Metrics, active: bool) -> Viewport {
	r := (^Win_Rig)(user)
	r.samples += 1
	return test_viewport(r.scale, r.focus)
}

win_notify :: proc(user: rawptr, res: Result) {
	r := (^Win_Rig)(user)
	r.notes += 1
	r.last = res
}

win_rig_init :: proc(tt: ^testing.T, r: ^Win_Rig, text: string, scale := 1.0) -> bool {
	if !testing.expect(tt, bool(NS.Thread.isMainThreadStatic()), "AppKit requires -define:ODIN_TEST_INLINE=true") {return false}
	r.scale = scale
	r.focus = true
	r.sc = Screen_Test{ox = 7, oy = 11, h = 300}
	r.clip = Memory_Clip{read_ok = true, write_ok = true}
	if !fixture_init(tt, &r.f, text, scale) {
		return false
	}
	r.view = win_view()
	if !testing.expect(tt, r.view != nil, "the windowless view class") {
		fixture_destroy(tt, &r.f)
		return false
	}
	r.h = new(Host)
	h := r.h
	h.ctx = context
	h.allocator = context.allocator
	h.panel = &r.f.p
	h.client = Client{user = r, viewport = win_viewport, notify = win_notify}
	h.metrics = test_metrics(scale, 400, 300)
	h.have_metrics = true
	h.active = true
	h.native.view = auto_cast r.view
	screen := Screen{user = &r.sc, to_screen = to_screen_test, from_screen = from_screen_test}
	if !testing.expect(tt, host_bind(h, screen, mem_clipboard(&r.clip), r.view), "host_bind") {
		win_rig_destroy(tt, r)
		return false
	}
	// Key equivalents need a first responder: a borderless window that is never ordered.
	r.window = win_window(r.view)
	return testing.expect(tt, bool(intrinsics.objc_send(bool, (^NS.Object)(r.window), "makeFirstResponder:", (^NS.Object)(r.view))))
}

win_rig_destroy :: proc(tt: ^testing.T, r: ^Win_Rig) {
	if r.h != nil {
		host_close(nil, r.h, r.h.native, .Requested)
		testing.expect(tt, r.h.up == {}, "host_close undoes everything bound")
		free(r.h)
		r.h = nil
	}
	if r.window != nil {
		intrinsics.objc_send(nil, (^NS.Object)(r.window), "close")
		(^NS.Object)(r.window)->release()
		r.window = nil
	}
	if r.view != nil {
		(^NS.Object)(r.view)->release()
		r.view = nil
	}
	delete(r.clip.written)
	fixture_destroy(tt, &r.f)
}

win_select :: proc(r: ^Win_Rig, anchor, head: uint) {
	set_sel(&r.f, anchor, head)
	_ = bridge_sync(&r.h.bridge)
}

win_agree :: proc(tt: ^testing.T, r: ^Win_Rig, what: string) {
	testing.expectf(tt, consistent(&r.h.bridge), "%s: session and panel disagree", what)
	testing.expectf(tt, r.h.bridge.repairs == 0, "%s: unexpected repair", what)
	testing.expectf(tt, !r.h.bridge.dead && !r.h.failed, "%s: bridge or host failed", what)
	testing.expectf(tt, !r.h.bridge.in_delivery, "%s: a delivery stayed open", what)
}

win_set_focus :: proc(r: ^Win_Rig, focus: bool) {
	r.focus = focus
	resample(r.h)
}

near :: proc(a, b: f64) -> bool {
	return abs(a - b) < 1e-6
}

// ---------------------------------------------------------------------------
// Japanese IME through the real selectors

run_win_ime :: proc(tt: ^testing.T, scale: f64) {
	NS.scoped_autoreleasepool()
	r: Win_Rig
	if !win_rig_init(tt, &r, "abc", scale) {return}
	defer win_rig_destroy(tt, &r)
	c := (^AK.TextInputClient)(r.view)
	nf := win_nf()
	win_select(&r, 3, 3)

	n0 := r.notes
	c->setMarkedText(NS.id(win_str("に")), win_range(1, 0), nf)
	testing.expect_value(tt, panel_text(&r.f), "abcに")
	testing.expect(tt, marked_range(&r.f.p).present, "composing")
	testing.expect_value(tt, r.notes, n0 + 1) // one notification per native delivery
	win_agree(tt, &r, "mark")

	c->setMarkedText(NS.id(win_attr("にほん")), win_range(2, 0), nf)
	testing.expect_value(tt, panel_text(&r.f), "abcにほん")
	testing.expect_value(tt, selected_range(&r.f.p), rc.UTF16_Range{5, 5})
	win_agree(tt, &r, "second mark")

	// Caret bounds through firstRectForCharacterRange: panel offset, flipped y and the injected
	// screen origin, at this scale.
	m := marked_range(&r.f.p)
	// The native selector refreshes the layout invalidated by setMarkedText.
	actual := win_range(99, 99)
	rect := c->firstRectForCharacterRange(c->markedRange(), &actual)
	want, wok := bounds_for_range(&r.f.p, m.value)
	testing.expect(tt, wok, "panel bounds of the marked text")
	testing.expect(tt, near(f64(rect.origin.x), f64(want.x) + r.sc.ox), "caret x includes panel offset and screen origin")
	testing.expect(tt, near(f64(rect.origin.y), r.sc.h - f64(want.y + want.h) + r.sc.oy), "caret y is flipped")
	testing.expect(tt, near(f64(rect.size.width), f64(want.w)) && near(f64(rect.size.height), f64(want.h)), "caret size")
	testing.expect(tt, f64(rect.origin.x) >= PANEL_X + r.sc.ox, "inside the panel offset")
	// The inverse hit maps the middle of the marked text back into the marked units.
	mid := NS.Point{NS.Float(f64(want.x + want.w / 2) + r.sc.ox), NS.Float(r.sc.h - f64(want.y + want.h / 2) + r.sc.oy)}
	idx := uint(c->characterIndexForPoint(mid))
	testing.expectf(tt, idx >= 3 && idx <= 6, "hit index %d lies in the marked units", idx)

	// Commit replaces the mark.
	n0 = r.notes
	c->insertText(NS.id(win_str("日本")), nf)
	testing.expect_value(tt, panel_text(&r.f), "abc日本")
	testing.expect(tt, !marked_range(&r.f.p).present, "commit ends the composition")
	testing.expect_value(tt, r.notes, n0 + 1)
	win_agree(tt, &r, "commit")

	// unmarkText keeps the marked text.
	c->setMarkedText(NS.id(win_str("か")), win_range(1, 0), nf)
	c->unmarkText()
	testing.expect_value(tt, panel_text(&r.f), "abc日本か")
	testing.expect(tt, !marked_range(&r.f.p).present, "unmark ends the composition")
	win_agree(tt, &r, "unmark")

	// cancelOperation: (Escape as a responder action) drops the preview.
	c->setMarkedText(NS.id(win_str("x")), win_range(1, 0), nf)
	testing.expect(tt, marked_range(&r.f.p).present, "composing again")
	intrinsics.objc_send(nil, (^NS.Object)(r.view), "cancelOperation:", rawptr(nil))
	testing.expect_value(tt, panel_text(&r.f), "abc日本か")
	testing.expect(tt, !marked_range(&r.f.p).present, "cancel ends the composition")
	win_agree(tt, &r, "cancelOperation:")

	// Escape as doCommandBySelector: is the same cancel; a movement selector is queued and applied.
	c->setMarkedText(NS.id(win_str("y")), win_range(1, 0), nf)
	c->doCommandBySelector(intrinsics.objc_find_selector("cancelOperation:"))
	testing.expect_value(tt, panel_text(&r.f), "abc日本か")
	testing.expect(tt, !marked_range(&r.f.p).present, "doCommandBySelector: cancel")
	_, head0 := endpoints(&r.f)
	n0 = r.notes
	c->doCommandBySelector(intrinsics.objc_find_selector("moveLeft:"))
	_, head1 := endpoints(&r.f)
	testing.expectf(tt, head1 < head0, "moveLeft: moved the caret (%d -> %d)", head0, head1)
	testing.expect_value(tt, r.notes, n0 + 1)
	win_agree(tt, &r, "movement selector")

	// Blur ends nothing silently: the late delivery is refused before conversion (nil payload).
	win_set_focus(&r, false)
	testing.expect(tt, !r.f.p.focused, "blurred")
	n0 = r.notes
	r.h.bridge.session.last = .None
	c->setMarkedText(nil, nf, nf)
	testing.expect_value(tt, r.h.bridge.session.last, ime.Error.Not_Ready)
	r.h.bridge.session.last = .None
	c->insertText(nil, nf)
	testing.expect_value(tt, r.h.bridge.session.last, ime.Error.Not_Ready)
	testing.expect_value(tt, r.notes, n0) // a refused delivery notifies nobody
	testing.expect_value(tt, panel_text(&r.f), "abc日本か")
	win_set_focus(&r, true)
}

// The single entry point for every scenario that touches the registered view class: the class,
// and the interpretKeyEvents: counter are process-wide, and the
// test runner would otherwise run them on parallel threads.
@(test)
windowless_adapter_scenarios :: proc(tt: ^testing.T) {
	run_win_ime(tt, 1)
	run_win_ime(tt, 2)
	run_win_insert_paths(tt)
	run_win_native_begin_allocation_failure(tt)
	run_win_keys_and_actions(tt)
	run_win_install_and_close(tt)
	run_win_clipboard_reentrancy(tt)
}

// ---------------------------------------------------------------------------
// R4-2: multiline insert, conversion failure, allocation failure in the payload copy

run_win_insert_paths :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Win_Rig
	if !win_rig_init(tt, &r, "ab") {return}
	defer win_rig_destroy(tt, &r)
	c := (^AK.TextInputClient)(r.view)
	nf := win_nf()
	win_select(&r, 2, 2)

	// Single line.
	n0 := r.notes
	c->insertText(NS.id(win_str("X")), nf)
	testing.expect_value(tt, panel_text(&r.f), "abX")
	testing.expect_value(tt, r.notes, n0 + 1)
	win_agree(tt, &r, "single line")

	// Multiline: the delivery itself must clear the stale session error (no manual assignment).
	r.h.bridge.session.last = .Invalid_Range
	n0 = r.notes
	c->insertText(NS.id(win_str("p\nq")), nf)
	testing.expect_value(tt, r.h.bridge.session.last, ime.Error.None)
	testing.expect_value(tt, panel_text(&r.f), "abXp\nq")
	testing.expect_value(tt, session_text(&r.h.bridge), "q") // reprojected around the new head
	testing.expect_value(tt, r.notes, n0 + 1)
	win_agree(tt, &r, "multiline")

	// A refused multiline insert records its cause (explicit range outside the line).
	n0 = r.notes
	c->insertText(NS.id(win_str("m\nn")), win_range(50, 0))
	testing.expect_value(tt, r.h.bridge.session.last, ime.Error.Invalid_Range)
	testing.expect_value(tt, panel_text(&r.f), "abXp\nq")

	// Conversion failure (lone surrogate): recorded, reported once as Invalid, host stays alive.
	lone := [1]u16{0xD800}
	bad := NS.String.alloc()->initWithCharacters(&lone[0], 1)
	(^NS.Object)(bad)->autorelease()
	n0 = r.notes
	c->insertText(NS.id(bad), nf)
	testing.expect_value(tt, r.h.bridge.session.last, ime.Error.Invalid_UTF8)
	testing.expect_value(tt, r.notes, n0 + 1)
	testing.expect_value(tt, r.last.err, Error.Invalid)
	testing.expect(tt, !r.h.failed, "a bad string does not fail the host")
	testing.expect_value(tt, panel_text(&r.f), "abXp\nq")
}

run_win_native_begin_allocation_failure :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	for op in 0 ..< 2 {
		r: Win_Rig
		if !win_rig_init(tt, &r, "abc") {return}
		c := (^AK.TextInputClient)(r.view)
		win_select(&r, 3, 3)
		fs := Fail_State{backing = context.allocator}
		// Only the payload copy of begin_native uses the bridge allocator; the NSString
		// conversion uses the host allocator, so the first counted allocation is the copy.
		r.h.bridge.allocator = fail_allocator(&fs)
		fs.fail_at = fs.count + 1
		n0 := r.notes
		if op == 0 {
			c->insertText(NS.id(win_str("X")), win_nf())
		} else {
			c->setMarkedText(NS.id(win_str("に")), win_range(1, 0), win_nf())
		}
		fs.fail_at = 0
		r.h.bridge.allocator = r.h.allocator
		testing.expect_value(tt, r.h.bridge.session.last, ime.Error.Allocation)
		testing.expect(tt, r.h.failed, "the host fails")
		testing.expect_value(tt, r.h.err, Error.Allocation)
		testing.expect_value(tt, r.notes, n0 + 1) // reported exactly once
		testing.expect_value(tt, r.last.err, Error.Allocation)
		testing.expect(tt, !r.h.bridge.in_delivery, "no delivery stays open")
		testing.expect_value(tt, panel_text(&r.f), "abc") // never an empty replacement
		win_rig_destroy(tt, &r)
	}
}

// ---------------------------------------------------------------------------
// Keys, key equivalents and Edit menu actions

run_win_keys_and_actions :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Win_Rig
	if !win_rig_init(tt, &r, "foo bar_baz, qux\nnext") {return}
	defer win_rig_destroy(tt, &r)
	c := (^AK.TextInputClient)(r.view)
	nf := win_nf()
	view := (^NS.Object)(r.view)

	// Control-W / Control-U are intercepted before interpretKeyEvents:, upper or lower case.
	win_select(&r, 16, 16)
	i0, n0 := win_interprets, r.notes
	intrinsics.objc_send(nil, view, "keyDown:", win_key_event("w", FLAG_CONTROL))
	testing.expect_value(tt, panel_text(&r.f), "foo bar_baz, \nnext")
	testing.expect_value(tt, win_interprets, i0)
	testing.expect_value(tt, r.notes, n0 + 1)
	intrinsics.objc_send(nil, view, "keyDown:", win_key_event("U", FLAG_CONTROL | FLAG_CAPS))
	testing.expect_value(tt, panel_text(&r.f), "\nnext")
	testing.expect_value(tt, win_interprets, i0)
	win_agree(tt, &r, "readline")

	// An ordinary key goes through Gekko's keyDown: and interpretKeyEvents:.
	intrinsics.objc_send(nil, view, "keyDown:", win_key_event("x", 0))
	testing.expect_value(tt, win_interprets, i0 + 1)
	testing.expect_value(tt, panel_text(&r.f), "\nnext")

	// Suppressed while composing: Control-W reaches the input method, not the panel.
	win_select(&r, 0, 0)
	c->setMarkedText(NS.id(win_str("に")), win_range(1, 0), nf)
	i1 := win_interprets
	intrinsics.objc_send(nil, view, "keyDown:", win_key_event("w", FLAG_CONTROL))
	testing.expect_value(tt, win_interprets, i1 + 1)
	testing.expect_value(tt, panel_text(&r.f), "に\nnext")
	intrinsics.objc_send(nil, view, "cancelOperation:", rawptr(nil))
	testing.expect_value(tt, panel_text(&r.f), "\nnext")

	// Key equivalents: a handled Command shortcut is consumed, an unhandled one passes through
	// silently (the unchanged viewport resample does not notify).
	n0 = r.notes
	handled := intrinsics.objc_send(bool, view, "performKeyEquivalent:", win_key_event("a", FLAG_COMMAND))
	testing.expect(tt, handled, "Command-A is handled")
	a, hd := endpoints(&r.f)
	testing.expect(tt, a == 0 && hd == uint(len("\nnext")), "everything is selected")
	testing.expect_value(tt, r.notes, n0 + 1)
	n0 = r.notes
	handled = intrinsics.objc_send(bool, view, "performKeyEquivalent:", win_key_event("q", FLAG_COMMAND))
	testing.expect(tt, !handled, "Command-Q is not handled")
	testing.expect_value(tt, r.notes, n0)
	handled = intrinsics.objc_send(bool, view, "performKeyEquivalent:", win_key_event("\r", FLAG_COMMAND))
	testing.expect(tt, handled && r.last.submitted, "Command-Return submits")

	// Rich panels must opt in to Command-S. The native notification
	// must reach the application exactly once without mutating the selection.
	n0 = r.notes
	handled = intrinsics.objc_send(bool,view,"performKeyEquivalent:",win_key_event("s",FLAG_COMMAND))
	testing.expect(tt,!handled && r.notes == n0)
	r.f.p.source_mode = true
	handled = intrinsics.objc_send(bool,view,"performKeyEquivalent:",win_key_event("s",FLAG_COMMAND))
	testing.expect(tt,handled && r.notes == n0+1 && r.last.submitted && !r.last.changed)
	r.f.p.source_mode = false
	r.f.p.save_shortcut = true
	handled = intrinsics.objc_send(bool,view,"performKeyEquivalent:",win_key_event("s",FLAG_COMMAND))
	testing.expect(tt,handled && r.notes == n0+2 && r.last.submitted && !r.last.changed)
	r.f.p.save_shortcut = false

	// Shift-Command-X is a format command. It must never fall through to Cut.
	handled = intrinsics.objc_send(bool, view, "performKeyEquivalent:", win_key_event("X", FLAG_COMMAND | FLAG_SHIFT))
	testing.expect(tt, handled && r.last.changed && r.clip.writes == 0)
	testing.expect_value(tt, panel_text(&r.f), "\nnext")
	spans := rc.spans(&r.f.p.cmds)
	testing.expect(tt, len(spans) == 1 && spans[0].strike.present && spans[0].strike.value)
	win_agree(tt, &r, "strike")

	// Edit menu actions share the dispatch path.
	win_select(&r, 0, 0)
	_ = dispatch(&r.f.p, Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{0, 5}}})
	_ = bridge_sync(&r.h.bridge)
	nsel := rc.UTF16_Range{0, 5}
	testing.expect_value(tt, selected_range(&r.f.p), nsel)
	intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
	testing.expect_value(tt, r.clip.written, "\nnext")
	testing.expect_value(tt, r.clip.writes, 1)
	testing.expect_value(tt, panel_text(&r.f), "\nnext")
	r.clip.write_ok = false
	intrinsics.objc_send(nil, view, "cut:", rawptr(nil))
	testing.expect_value(tt, r.last.err, Error.Clipboard) // a failed write never deletes
	testing.expect_value(tt, panel_text(&r.f), "\nnext")
	r.clip.write_ok = true
	intrinsics.objc_send(nil, view, "cut:", rawptr(nil))
	testing.expect_value(tt, panel_text(&r.f), "")
	win_agree(tt, &r, "cut")
	r.clip.value, r.clip.present = "XY", true
	intrinsics.objc_send(nil, view, "paste:", rawptr(nil))
	testing.expect_value(tt, panel_text(&r.f), "XY")
	win_agree(tt, &r, "paste")
	intrinsics.objc_send(nil, view, "undo:", rawptr(nil))
	testing.expect_value(tt, panel_text(&r.f), "")
	intrinsics.objc_send(nil, view, "redo:", rawptr(nil))
	testing.expect_value(tt, panel_text(&r.f), "XY")
	intrinsics.objc_send(nil, view, "selectAll:", rawptr(nil))
	a, hd = endpoints(&r.f)
	testing.expect(tt, a == 0 && hd == 2, "selectAll:")
	win_agree(tt, &r, "actions")
}

// ---------------------------------------------------------------------------
// install_class and host_close

win_no_op :: proc "c" (_: rawptr, _: NS.SEL, _: rawptr) {}

run_win_install_and_close :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Win_Rig
	if !win_rig_init(tt, &r, "abc") {return}
	defer win_rig_destroy(tt, &r)

	testing.expect(tt, !install_class(nil), "a nil class fails")
	testing.expect(tt, !install_class(win_class), "a registered class cannot be installed again")

	// copy: already exists on the disposable class, so the action install reports failure.
	coll := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"), "RichEditorCollidingView", 0)
	if testing.expect(tt, coll != nil, "a disposable class") {
		pre := bool(ObjC.class_addMethod(coll, intrinsics.objc_find_selector("copy:"), auto_cast win_no_op, "v@:@"))
		testing.expect(tt, pre, "copy: pre-added")
		testing.expect(tt, !install_class(coll), "a colliding action method fails the install")
		ObjC.objc_disposeClassPair(coll)
	}

	// host_close after a failed attach: init stopped between bridge_init and attach.
	h2 := new(Host)
	h2.ctx = context
	h2.allocator = context.allocator
	h2.panel = &r.f.p
	h2.native.view = auto_cast r.view
	screen := Screen{user = &r.sc, to_screen = to_screen_test, from_screen = from_screen_test}
	ok := host_bind(h2, screen, mem_clipboard(&r.clip), r.view) // the view is already bound
	testing.expect(tt, !ok, "a second session cannot bind the view")
	testing.expect(tt, h2.up == {.Bridge}, "only the bridge needs cleanup")
	testing.expect(tt, h2.failed && h2.err == .Native, "the failure is recorded")
	host_close(nil, h2, h2.native, .Failure)
	testing.expect(tt, h2.up == {}, "close destroyed the bridge")
	testing.expect(tt, !h2.bridge.inited, "bridge gone")
	testing.expect(tt, ime.bound_session(r.view) == &r.h.bridge.session, "the first session stays bound")
	free(h2)

	// The full close detaches before destroying.
	host_close(nil, r.h, r.h.native, .Requested)
	testing.expect(tt, r.h.up == {}, "everything undone")
	testing.expect(tt, ime.bound_session(r.view) == nil, "view detached")
}

// ---------------------------------------------------------------------------
// Real callback reentrancy: a Clipboard callback that calls back into the panel, the adapter
// and the native view while the panel is inside dispatch.

win_clip_write :: proc(user: rawptr, value: string) -> bool {
	r := (^Win_Rig)(user)
	r.re.ran += 1
	r.re.dispatch_err = dispatch(&r.f.p, key("x")).err
	r.re.destroy_err = destroy(&r.f.p)
	_, r.re.run_err = run_window(&r.f.p, window.Config{}, Client{viewport = win_viewport})
	c := (^AK.TextInputClient)(r.view)
	r.h.bridge.session.last = .None
	c->insertText(NS.id(win_str("Z")), win_nf())
	r.re.insert_last = r.h.bridge.session.last
	return true
}

run_win_clipboard_reentrancy :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Win_Rig
	if !win_rig_init(tt, &r, "abc") {return}
	defer win_rig_destroy(tt, &r)
	win_select(&r, 0, 3)
	r.h.bridge.clipboard = Clipboard{user = &r, write = win_clip_write}
	intrinsics.objc_send(nil, (^NS.Object)(r.view), "copy:", rawptr(nil))
	testing.expect_value(tt, r.re.ran, 1)
	testing.expect_value(tt, r.re.dispatch_err, Error.Busy)
	testing.expect_value(tt, r.re.destroy_err, Error.Busy)
	testing.expect_value(tt, r.re.run_err, Error.Busy)
	testing.expect_value(tt, r.re.insert_last, ime.Error.Busy)
	testing.expect_value(tt, panel_text(&r.f), "abc")
	testing.expect_value(tt, r.f.p.busy, 0)
	win_agree(tt, &r, "after the reentrant callback")
}

// Cut: a deletion that fails after the clipboard write succeeded keeps the document.
Cut_Fail :: struct {
	fs:     ^Fail_State,
	k:      int,
	writes: int,
}

cut_fail_write :: proc(user: rawptr, value: string) -> bool {
	s := (^Cut_Fail)(user)
	s.writes += 1
	s.fs.fail_at = s.fs.count + s.k // the next allocations belong to the deletion
	return true
}

@(test)
cut_deletion_failure_after_clipboard_write :: proc(tt: ^testing.T) {
	saw := false
	for k in 1 ..= 8 {
		fs := Fail_State{backing = context.allocator}
		f: Fixture
		if !fixture_init(tt, &f, "abc", allocator = fail_allocator(&fs)) {return}
		set_sel(&f, 0, 3)
		st := Cut_Fail{fs = &fs, k = k}
		res := dispatch(&f.p, key("x", {.Command}), Clipboard{user = &st, write = cut_fail_write})
		fs.fail_at = 0
		text := panel_text(&f)
		testing.expect_value(tt, st.writes, 1)
		testing.expectf(tt, text == "abc" || text == "", "k=%d: cut applied entirely or not at all, got %q", k, text)
		if res.err == .Allocation {
			saw = true
			testing.expectf(tt, text == "abc", "k=%d: a failed deletion changed the document to %q", k, text)
		}
		if res.err == .None {
			testing.expectf(tt, text == "", "k=%d: a successful cut left %q", k, text)
		}
		fixture_destroy(tt, &f)
	}
	testing.expect(tt, saw, "the sweep must reach the deletion")
}

// Session repair failure disables input for good.
@(test)
repair_failure_kills_input :: proc(tt: ^testing.T) {
	saw := false
	for n in 1 ..= 8 {
		fs := Fail_State{backing = context.allocator}
		f: Fixture
		if !fixture_init(tt, &f, "abc", allocator = fail_allocator(&fs)) {return}
		sc := Screen_Test{h = 300}
		b: Bridge
		if !new_bridge(tt, &f, &sc, &b, fail_allocator(&fs)) {
			fixture_destroy(tt, &f)
			return
		}
		set_sel(&f, 3, 3)
		_ = bridge_sync(&b)
		_, _ = bridge_mark(&b, "に", ime.Range{1, 0}, ime.MISSING)
		discard_preview(&f.p) // divergence behind the session's back
		b.quiet = false
		b.acc = {}
		fs.fail_at = fs.count + n
		repair(&b)
		fs.fail_at = 0
		if b.dead {
			saw = true
			testing.expect(tt, f.p.input_dead, "the panel stops accepting input")
			testing.expect_value(tt, b.acc.err, Error.Native)
			testing.expect_value(tt, dispatch(&f.p, key("x")).err, Error.Native)
			testing.expect_value(tt, bridge_sync(&b), Error.Native)
			testing.expect_value(tt, delivery_gate(&b), ime.Error.Not_Ready)
		}
		testing.expect_value(tt, bridge_destroy(&b), Error.None)
		fixture_destroy(tt, &f)
	}
	testing.expect(tt, saw, "the sweep must reach session_reset")
}

// ---------------------------------------------------------------------------
// Remaining acceptance-matrix cases that need no window

@(test)
undo_redo_restore_spans_and_markers :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc def") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 0, 3)
	dispatch(&f.p, Event{kind = .Toggle_Style, style = .Bold})
	spans1 := len(rc.spans(&f.p.cmds))
	testing.expect(tt, spans1 > 0, "bold produced a span")
	dispatch(&f.p, key("end"))
	len0 := len(panel_text(&f))
	res := dispatch(&f.p, Event{kind = .Insert_Element, media = rich.Custom{"k", "p"}})
	testing.expect(tt, res.changed, "marker inserted")
	len1 := len(panel_text(&f))
	testing.expect(tt, len1 > len0, "the marker occupies text")
	dispatch(&f.p, key("z", {.Command}))
	testing.expect_value(tt, len(panel_text(&f)), len0)
	testing.expect_value(tt, len(rc.spans(&f.p.cmds)), spans1)
	dispatch(&f.p, key("z", {.Command}))
	testing.expect_value(tt, len(rc.spans(&f.p.cmds)), 0)
	dispatch(&f.p, key("z", {.Command, .Shift}))
	testing.expect_value(tt, len(rc.spans(&f.p.cmds)), spans1)
	dispatch(&f.p, key("z", {.Command, .Shift}))
	testing.expect_value(tt, len(panel_text(&f)), len1)
	testing.expect_value(tt, len(rc.spans(&f.p.cmds)), spans1)
}

@(test)
shift_click_and_drag_across_wrapped_rows :: proc(tt: ^testing.T) {
	long := strings.repeat("The quick brown fox jumps over the lazy dog. ", 4, context.temp_allocator)
	f: Fixture
	if !fixture_init(tt, &f, long) {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 0, 0)
	testing.expect_value(tt, layout(&f.p), Error.None)
	first, ok1 := point_of_units(&f, 1, 2)
	far, ok2 := point_of_units(&f, 150, 151)
	if !testing.expect(tt, ok1 && ok2, "glyph rectangles") {return}
	testing.expect(tt, far.y > first.y + 5, "the far glyph sits on a later soft-wrapped row")
	res := dispatch(&f.p, Event{kind = .Down, x = f64(far.x), y = f64(far.y), mods = {.Shift}})
	testing.expect_value(tt, res.err, Error.None)
	a, hd := endpoints(&f)
	testing.expect_value(tt, a, 0)
	testing.expectf(tt, hd >= 149 && hd <= 152, "Shift-click extended across rows to %d", hd)
	res = dispatch(&f.p, Event{kind = .Drag, x = f64(first.x), y = f64(first.y)})
	testing.expect_value(tt, res.err, Error.None)
	a, hd = endpoints(&f)
	testing.expect_value(tt, a, 0)
	testing.expectf(tt, hd <= 3, "dragging back to the first row moved the head to %d", hd)
	dispatch(&f.p, Event{kind = .Up})
	testing.expect(tt, !f.p.dragging, "up ends the drag")
}

@(test)
stale_geometry_after_unmark_and_failed_reflow :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "ab") {return}
	dispatch(&f.p, key("end"))
	dispatch(&f.p, Event{kind = .Mark, text = "かな"})
	testing.expect_value(tt, layout(&f.p), Error.None)
	_, ok := bounds_for_range(&f.p, rc.UTF16_Range{0, 1})
	testing.expect(tt, ok, "current layout answers")
	dispatch(&f.p, Event{kind = .Unmark})
	_, bok := bounds_for_range(&f.p, rc.UTF16_Range{0, 1})
	_, vok := view(&f.p)
	testing.expect(tt, !bok && !vok, "unmark invalidates the geometry")
	testing.expect_value(tt, layout(&f.p), Error.None)
	_, ok = bounds_for_range(&f.p, rc.UTF16_Range{0, 1})
	testing.expect(tt, ok, "answers after the rebuild")
	fixture_destroy(tt, &f)

	// A failed reflow keeps every query missing until a rebuild succeeds.
	saw := false
	for n in 1 ..= 12 {
		fs := Fail_State{backing = context.allocator}
		g: Fixture
		if !fixture_init(tt, &g, "hello world", allocator = fail_allocator(&fs)) {return}
		dispatch(&g.p, key("right")) // selection change makes the layout stale
		fs.fail_at = fs.count + n
		err := layout(&g.p)
		fs.fail_at = 0
		if err != .None {
			saw = true
			_, gok := bounds_for_range(&g.p, rc.UTF16_Range{0, 1})
			_, gvok := view(&g.p)
			testing.expectf(tt, !gok && !gvok, "n=%d: a failed reflow must not answer from the old plan", n)
			testing.expect_value(tt, layout(&g.p), Error.None)
			_, gok = bounds_for_range(&g.p, rc.UTF16_Range{0, 1})
			testing.expectf(tt, gok, "n=%d: the retry answers", n)
		}
		fixture_destroy(tt, &g)
	}
	testing.expect(tt, saw, "the sweep must reach the reflow")
}

Refused_Layer :: struct {
	p:           ^Panel,
	track:       ^mem.Tracking_Allocator,
	off:         bool,
	opened:      bool,
	quarantined: bool,
	err:         Error,
	result:      window.Result,
}

// A refused run acquired no timer, so it must not quarantine the Host or pin the panel.
@(test)
layer_run_refused_off_the_main_thread_unpins_the_panel :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	f, f_err := new(Fixture)
	if !testing.expect(t, f_err == nil && f != nil, "setup: fixture allocation") {return}
	defer free(f)
	if !fixture_init(t, f, "x", allocator = mem.tracking_allocator(&track)) {return}
	r := Refused_Layer{p = &f.p, track = &track}
	// lifetime: the worker borrows `r`, the panel and `track` and is joined below.
	worker := thread.create_and_start_with_poly_data(&r, proc(r: ^Refused_Layer) {
		context.allocator = mem.tracking_allocator(r.track)
		r.off = !bool(NS.Thread.isMainThreadStatic())
		if !r.off {return}
		client := Client{viewport = proc(_: rawptr, _: window.Metrics, _: bool) -> Viewport {return {}}}
		layer := Window_Layer{
			user = r,
			open = proc(user: rawptr, _: ^Panel, _: ^gm.Renderer) -> Error {
				(^Refused_Layer)(user).opened = true
				return .None
			},
			encode = proc(_: rawptr, _: ^Panel, _: ^rp.Painter, _: ^gm.Command, _: ^gm.Pass, _: [2]f64, _: rp.Media_Provider) -> Layer_Result {return {}},
			current = proc(_: rawptr, _: ^Panel, _: Layer_Ticket) -> bool {return false},
			freeze = proc(_: rawptr) {},
			close = proc(_: rawptr) -> Error {return .None},
		}
		r.result, r.err, r.quarantined = run_layer_window(r.p, {title = "refused", width = 400, height = 300}, client, layer)
	})
	if !testing.expect(t, worker != nil) {fixture_destroy(t, f);return}
	thread.destroy(worker)
	testing.expect(t, r.off)
	testing.expect_value(t, r.result.failure, window.Failure.Not_Main_Thread)
	testing.expect_value(t, r.err, Error.GPU)
	testing.expect(t, !r.opened && !r.quarantined)
	testing.expect_value(t, f.p.adapters, 0)
	fixture_destroy(t, f)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
kana_shortcuts :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Win_Rig
	if !win_rig_init(t, &r, "かな") {return}
	defer win_rig_destroy(t, &r)
	ev := events.Answers{type = events.DOWN, flags = events.COMMAND, code = 0, plain = win_str("ち"), command = NS.AT("a")}
	event := events.event(&ev)
	defer events.dispose(event)
	testing.expect(t, intrinsics.objc_send(bool, (^NS.Object)(r.view), "performKeyEquivalent:", event))
	a, b := endpoints(&r.f)
	testing.expect(t, a == 0 && b == len("かな"))
}

@(test)
stale_return :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for value in ([5]string{"\r", "\n", "\x03", "", "\x01"}) {
		r: Win_Rig
		if !win_rig_init(t, &r, "Z") {return}
		defer win_rig_destroy(t, &r)
		win_select(&r, 0, 0)
		c := (^AK.TextInputClient)(r.view)
		c->setMarkedText(NS.id(win_str("かな")), win_range(0, 1), win_nf())
		if value == "" {
			c->doCommandBySelector(intrinsics.objc_find_selector("insertNewline:"))
		} else {
			c->insertText(NS.id(win_str(value)), win_nf())
		}
		testing.expect(t, !r.f.p.comp.active)
		testing.expect_value(t, panel_text(&r.f), "かなZ" if value == "\x01" else "かな\nZ")
		if value != "\x01" {
			intrinsics.objc_send(nil, (^NS.Object)(r.view), "undo:", rawptr(nil))
			testing.expect_value(t, panel_text(&r.f), "かなZ")
		}
		intrinsics.objc_send(nil, (^NS.Object)(r.view), "undo:", rawptr(nil))
		testing.expect_value(t, panel_text(&r.f), "Z")
	}
}

@(test)
quit_without_menu :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Win_Rig
	if !win_rig_init(t, &r, "Z") {return}
	defer win_rig_destroy(t, &r)
	// lifetime: r borrows the test window and close counter through the key route.
	closes := 0
	backend := window.Backend{
		data = &closes,
		modal_busy = proc(_: ^window.Backend, _: ^window.Window) -> bool {return false},
		close_now = proc(b: ^window.Backend, _: ^window.Window) {(^int)(b.data)^ += 1},
		display = proc(_: ^window.Backend, _: ^window.Window) {},
	}
	w := window.Window{b = &backend, ctx = context, user = r.h, phase = .Live, callbacks = true,
		hooks = {close_request = host_close_request}}
	r.h.win = &w
	defer r.h.win = nil
	win_select(&r, 0, 0)
	(^AK.TextInputClient)(r.view)->setMarkedText(NS.id(win_str("かな")), win_range(0, 1), win_nf())
	if !testing.expect(t, r.f.p.comp.active) {return}
	before := win_interprets
	event := win_key_event("q", FLAG_COMMAND)
	testing.expect(t, !intrinsics.objc_send(bool, (^NS.Object)(r.view), "performKeyEquivalent:", event))
	testing.expect(t, closes == 0 && r.f.p.comp.active)
	intrinsics.objc_send(nil, (^NS.Object)(r.view), "keyDown:", event)
	testing.expect_value(t, closes, 1)
	testing.expect(t, !r.f.p.comp.active)
	testing.expect_value(t, panel_text(&r.f), "かなZ")
	testing.expect_value(t, win_interprets, before)
}

@(test)
marked_known_chords :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for row in ([?]struct {letter: string, code: u16, extra: u64}{
		{"s", 1, 0}, {"b", 11, 0}, {"i", 34, 0}, {"u", 32, 0}, {"a", 0, 0}, {"c", 8, 0},
		{"x", 7, 0}, {"v", 9, 0}, {"z", 6, 0}, {"z", 6, events.SHIFT}, {"\r", 36, 0},
	}) {
		r: Win_Rig
		if !win_rig_init(t, &r, "Z") {return}
		defer win_rig_destroy(t, &r)
		(^AK.TextInputClient)(r.view)->setMarkedText(NS.id(win_str("かな")), win_range(0, 1), win_nf())
		if !testing.expect(t, r.f.p.comp.active) {return}
		ev := events.Answers{type = events.DOWN, flags = events.COMMAND | row.extra,
			code = row.code, plain = win_str("つ"), command = win_str(row.letter)}
		event := events.event(&ev)
		defer events.dispose(event)
		before := win_interprets
		intrinsics.objc_send(nil, (^NS.Object)(r.view), "keyDown:", event)
		testing.expectf(t, win_interprets == before, "Command-%q bypasses interpretation", row.letter)
	}
}
