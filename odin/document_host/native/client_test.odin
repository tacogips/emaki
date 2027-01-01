#+build darwin
#+test
package document_host_native

// AppKit NSTextInputClient adapter checks through a registered private
// NSView subclass in a window that is never ordered: no application
// activation, no system clipboard. The class is registered once per process.

import events "../../../vendor/gekko/tests/command_keys/events"
import kana "../../key_rules/test_event"
import "base:intrinsics"
import "base:runtime"
import "core:testing"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"

import host ".."
import ime "../../../vendor/gekko/ime"
import field "../../../vendor/gekko/text_field"
_ :: field.Field
import dv "../../document_view"

client_str :: proc(s: string) -> ^NS.String {
	o := NS.String.alloc()->initWithBytes(raw_data(s), NS.UInteger(len(s)), NS.UTF8StringEncoding)
	(^NS.Object)(o)->autorelease()
	return o
}

client_range :: proc(loc, length: u64) -> NS._NSRange {
	return {NS.UInteger(loc), NS.UInteger(length)}
}

// AppKit windows need the main thread, so these run only inline.
// Without ODIN_TEST_INLINE nothing below is compiled; -vet still sees the imports used.
_ :: intrinsics.type_is_integer
_ :: runtime.Context
_ :: testing.T
_ :: events.Answers
_ :: kana.Answers
_ :: AK.View
_ :: NS.Object
_ :: ObjC.id
_ :: host.Host
_ :: ime.Session
_ :: dv.Text_Source

when #config(ODIN_TEST_INLINE, false) {

// Conversion selectors can reenter the adapter. Disarm before detaching so
// additional isFlipped queries in the same conversion remain harmless.
@(private)
reenter_detach: bool
@(private)
reenter_still_bound: bool

@(private)
imp_unflipped_reentry :: proc "c" (self: rawptr, _: NS.SEL) -> bool {
	if reenter_detach {
		reenter_detach = false
		context = runtime.default_context()
		if sess := ime.bound_session(self); sess != nil {
			c := (^Client)(sess.user)
			reenter_still_bound = !client_detach(c) && ime.bound_session(self) == &c.session && c.pending
		}
	}
	return false
}

@(private)
imp_flipped_view :: proc "c" (self: rawptr, _: NS.SEL) -> bool {
	return true
}

@(private)
forwarded_keys: int

@(private)
imp_counting_key_down :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	forwarded_keys += 1
}

@(private)
client_view_class :: proc(t: ^testing.T) -> NS.Class {
	name :: "EmakiDocumentClientTestView"
	if cls := ObjC.objc_getClass(name); cls != nil {
		return (NS.Class)(cls)
	}
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"), name, 0)
	if !testing.expect(t, cls != nil) {
		return nil
	}
	if !testing.expect(t, client_installer(cls)) {
		ObjC.objc_disposeClassPair(cls)
		return nil
	}
	testing.expect(t, bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("isFlipped"), auto_cast imp_unflipped_reentry, "B@:")))
	ObjC.objc_registerClassPair(cls)
	return cls
}

// A never-ordered borderless 100x20 window at the screen origin.
@(private)
client_window :: proc(view: rawptr) -> rawptr {
	// A regular application would make a later unattended test of this process refuse to start.
	app := intrinsics.objc_send(rawptr, (^NS.Object)(intrinsics.objc_find_class("NSApplication")), "sharedApplication")
	intrinsics.objc_send(bool, (^NS.Object)(app), "setActivationPolicy:", NS.Integer(1))
	raw := intrinsics.objc_send(rawptr, (^NS.Object)(intrinsics.objc_find_class("NSWindow")), "alloc")
	win := intrinsics.objc_send(rawptr, (^NS.Object)(raw), "initWithContentRect:styleMask:backing:defer:", NS.Rect{{0, 0}, {100, 20}}, NS.UInteger(0), NS.UInteger(2), bool(false))
	intrinsics.objc_send(nil, (^NS.Object)(win), "setReleasedWhenClosed:", bool(false))
	content := intrinsics.objc_send(rawptr, (^NS.Object)(win), "contentView")
	intrinsics.objc_send(nil, (^NS.Object)(content), "addSubview:", view)
	return win
}

@(private)
client_new_view :: proc(cls: NS.Class) -> rawptr {
	raw := intrinsics.objc_send(rawptr, (^NS.Object)(cls), "alloc")
	return intrinsics.objc_send(rawptr, (^NS.Object)(raw), "initWithFrame:", NS.Rect{{0, 0}, {100, 20}})
}

// One bound, focused host over BODY with a recording sink in a hidden window.
Client_Fixture :: struct {
	h:      host.Host,
	s:      Surface,
	c:      Client,
	view:   rawptr,
	window: rawptr,
	copies: int,
	close:  bool, // the sink asks for a detach
	inside: bool, // and saw it refused while still bound
}

@(private)
fixture_copy :: proc(user: rawptr, _: string) -> bool {
	f := (^Client_Fixture)(user)
	f.copies += 1
	if f.close {
		f.inside = !client_detach(&f.c) && ime.bound_session(f.view) == &f.c.session
	}
	return true
}

@(private)
client_fixture_open :: proc(t: ^testing.T, f: ^Client_Fixture, body: string) -> bool {
	cls := client_view_class(t)
	if cls == nil {
		return false
	}
	f.view = client_new_view(cls)
	f.window = client_window(f.view)
	testing.expect_value(t, host.host_init(&f.h, host.Config{sink = {f, fixture_copy}}), host.Error.None)
	testing.expect_value(t, host.bind(&f.h, dv.Text_Source{text = body}).err, host.Error.None)
	testing.expect_value(t, host.dispatch(&f.h, host.Focus(true)).err, host.Error.None)
	testing.expect_value(t, host.set_selection16(&f.h, {location = 0, length = 2}, false).err, host.Error.None)
	testing.expect_value(t, surface_init(&f.s, &f.h), Error.None)
	return testing.expect_value(t, client_attach(&f.c, f.view, &f.s), Client_Error.None)
}

@(private)
client_fixture_close :: proc(t: ^testing.T, f: ^Client_Fixture) {
	testing.expect(t, client_detach(&f.c))
	surface_destroy(&f.s)
	host.host_destroy(&f.h)
	intrinsics.objc_send(nil, (^NS.Object)(f.window), "close")
	(^NS.Object)(f.window)->release()
	(^NS.Object)(f.view)->release()
}

@(private)
substring_of :: proc(view: rawptr, r: NS._NSRange) -> (string, NS._NSRange) {
	actual := NS._NSRange{}
	sub := (^AK.TextInputClient)(view)->attributedSubstringForProposedRange(r, &actual)
	if sub == nil {
		return "", actual
	}
	str := intrinsics.objc_send(^NS.String, (^NS.Object)(sub), "string")
	return string(intrinsics.objc_send(cstring, (^NS.Object)(str), "UTF8String")), actual
}

@(test)
document_client_adapter_rejects_edits_and_reads_host_state :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := client_view_class(t)
	if cls == nil {
		return
	}
	vptr := client_new_view(cls)
	if !testing.expect(t, vptr != nil) {
		return
	}
	defer (^NS.Object)(vptr)->release()
	window := client_window(vptr)
	defer {
		intrinsics.objc_send(nil, (^NS.Object)(window), "close")
		(^NS.Object)(window)->release()
	}
	c := (^AK.TextInputClient)(vptr)
	client: Client
	missing := u64(ime.NOT_FOUND)

	proto := ObjC.objc_getProtocol("NSTextInputClient")
	testing.expect(t, proto != nil && ObjC.class_conformsToProtocol(cls, proto))
	names := [?]cstring {
		"insertText:replacementRange:", "doCommandBySelector:",
		"setMarkedText:selectedRange:replacementRange:", "unmarkText",
		"selectedRange", "markedRange", "hasMarkedText",
		"attributedSubstringForProposedRange:actualRange:",
		"validAttributesForMarkedText", "firstRectForCharacterRange:actualRange:",
		"characterIndexForPoint:", "keyDown:", "performKeyEquivalent:",
		"cancelOperation:", "acceptsFirstResponder", "copy:", "cut:",
		"paste:", "selectAll:", "undo:", "redo:",
	}
	for n in names {
		ok := intrinsics.objc_send(bool, (^NS.Object)(vptr), "respondsToSelector:", ObjC.sel_registerName(n))
		testing.expectf(t, ok, "view does not respond to %s", n)
	}

	// Unbound views are inert and report missing ranges.
	testing.expect(t, u64(c->selectedRange().location) == missing)
	c->insertText(NS.id(client_str("x")), client_range(missing, 0))
	testing.expect(t, !bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "acceptsFirstResponder")))

	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	body := "a￼b￼c"
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = body}).err, host.Error.None)
	testing.expect_value(t, host.set_selection16(&h, {location = 0, length = 2}, false).err, host.Error.None)
	s: Surface
	testing.expect_value(t, surface_init(&s, &h), Error.None)
	defer surface_destroy(&s)
	testing.expect_value(t, client_attach(&client, vptr, &s), Client_Error.None)
	testing.expect_value(t, client_attach(&client, vptr, &s), Client_Error.Surface_Bound)
	defer client_detach(&client)
	testing.expect(t, bool(intrinsics.objc_send(bool, (^NS.Object)(window), "makeFirstResponder:", vptr)))

	testing.expect(t, bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "acceptsFirstResponder")))
	sel := c->selectedRange()
	testing.expect(t, u64(sel.location) == 0 && u64(sel.length) == 2)
	testing.expect(t, u64(c->markedRange().location) == missing)
	testing.expect(t, !bool(c->hasMarkedText()))
	attrs := intrinsics.objc_send(ObjC.id, (^NS.Object)(vptr), "validAttributesForMarkedText")
	testing.expect(t, attrs != nil && int(intrinsics.objc_send(NS.UInteger, (^NS.Object)(attrs), "count")) == 0)

	// Substring reads go through the Host and report the actual range.
	actual := client_range(missing, 0)
	sub := c->attributedSubstringForProposedRange(client_range(0, 2), &actual)
	testing.expect(t, sub != nil && u64(actual.location) == 0 && u64(actual.length) == 2)
	if sub != nil {
		text_obj := intrinsics.objc_send(^NS.String, (^NS.Object)(sub), "string")
		cstr := intrinsics.objc_send(cstring, (^NS.Object)(text_obj), "UTF8String")
		testing.expect(t, cstr != nil && string(cstr) == "a￼")
	}

	// Every edit path is rejected without touching text or selection.
	before, _ := host.text(&h)
	c->insertText(NS.id(client_str("x")), client_range(0, 2))
	c->setMarkedText(NS.id(client_str("x")), client_range(0, 0), client_range(0, 2))
	c->unmarkText()
	intrinsics.objc_send(nil, (^NS.Object)(vptr), "cut:", rawptr(nil))
	intrinsics.objc_send(nil, (^NS.Object)(vptr), "paste:", rawptr(nil))
	intrinsics.objc_send(nil, (^NS.Object)(vptr), "undo:", rawptr(nil))
	intrinsics.objc_send(nil, (^NS.Object)(vptr), "redo:", rawptr(nil))
	c->doCommandBySelector(intrinsics.objc_find_selector("deleteBackward:"))
	after, _ := host.text(&h)
	testing.expect(t, after == before && after == body)
	sel = c->selectedRange()
	testing.expect(t, u64(sel.location) == 0 && u64(sel.length) == 2)

	// Binding a view alone must not give it keyboard focus.
	c->doCommandBySelector(intrinsics.objc_find_selector("moveRight:"))
	sel = c->selectedRange()
	testing.expect(t, u64(sel.location) == 0 && u64(sel.length) == 2)
	testing.expect_value(t, host.dispatch(&h, host.Focus(true)).err, host.Error.None)
	// The focused Host now receives movement commands.
	c->doCommandBySelector(intrinsics.objc_find_selector("moveRight:"))
	sel = c->selectedRange()
	testing.expect(t, u64(sel.length) == 0)
	c->doCommandBySelector(intrinsics.objc_find_selector("selectAll:"))
	c->doCommandBySelector(intrinsics.objc_find_selector("copy:"))
	c->doCommandBySelector(intrinsics.objc_find_selector("cancelOperation:"))
	after, _ = host.text(&h)
	testing.expect_value(t, after, body)

	// keyDown: fallback interprets once and lands in the rejecting insert.
	ev := AK.Event.keyEventWithType(.KeyDown, {0, 0}, {}, 0, 0, nil, NS.AT("x"), NS.AT("x"), false, 7)
	intrinsics.objc_send(nil, (^NS.Object)(vptr), "keyDown:", ev)
	after, _ = host.text(&h)
	testing.expect_value(t, after, body)

	// Without a published stamp there is no bounds rect, only missing actual.
	probe := client_range(9, 9)
	rect := c->firstRectForCharacterRange(client_range(0, 1), &probe)
	testing.expect(t, rect.size.width == 0 && rect.size.height == 0 && u64(probe.location) == missing)

	// Character index without a stamp is the missing sentinel, never a guess.
	idx := c->characterIndexForPoint({5, 5})
	testing.expect_value(t, u64(idx), missing)

	// performKeyEquivalent: consumes focused Cmd+C once (recording sink is
	// nil here, copy still reports consumed without touching a pasteboard)
	// and refuses plain keys and unfocused Escape.
	cmd_c := AK.Event.keyEventWithType(.KeyDown, {0, 0}, transmute(AK.EventModifierFlags)NS.UInteger(1 << 20), 0, 0, nil, NS.AT("c"), NS.AT("c"), false, 8)
	testing.expect(t, bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "performKeyEquivalent:", cmd_c)))
	plain_x := AK.Event.keyEventWithType(.KeyDown, {0, 0}, {}, 0, 0, nil, NS.AT("x"), NS.AT("x"), false, 7)
	testing.expect(t, !bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "performKeyEquivalent:", plain_x)))
	before_focus, _ := host.text(&h)
	// Cmd+Left maps to a logical-line special through the shortcut path.
	cmd_left := AK.Event.keyEventWithType(.KeyDown, {0, 0}, transmute(AK.EventModifierFlags)NS.UInteger(1 << 20), 0, 0, nil, client_str("\uf702"), client_str("\uf702"), false, 123)
	testing.expect(t, bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "performKeyEquivalent:", cmd_left)))
	after_cmd, _ := host.text(&h)
	testing.expect_value(t, after_cmd, before_focus)

	// Coordinate conversion on the unflipped test view (bounds 100x20, window
	// at the screen origin): panel rect (0,2,10,6) must invert to y =
	// 20-2-6 = 12, and the inverse point conversion must round-trip its center.
	conv, cok := ime.view_to_screen(vptr, {0, 2, 10, 6})
	testing.expectf(t, cok && conv.y == 12 && conv.h == 6, "unflipped rect conversion y=%v", conv.y)
	local, lok := ime.screen_to_view(vptr, {conv.x + 5, conv.y + 3})
	testing.expect(t, lok && local.x == 5 && local.y == 5, "unflipped point conversion round trip")

	// Live published geometry: firstRect and characterIndex agree with the
	// published stamp through the same conversion helpers.
	testing.expect_value(t, surface_resize(&s, 100, 20, 1), Error.None)
	_, perr := surface_prepare_published(&s)
	testing.expect_value(t, perr, Error.None)
	probe = client_range(9, 9)
	live_rect := c->firstRectForCharacterRange(client_range(0, 1), &probe)
	testing.expect(t, live_rect.size.height > 0 && u64(probe.location) == 0 && u64(probe.length) == 1)
	center := NS.Point{live_rect.origin.x + live_rect.size.width / 2, live_rect.origin.y + live_rect.size.height / 2}
	live_idx := c->characterIndexForPoint(center)
	// The screen point must invert to exactly the panel point whose
	// published hit is the expected index (no tautological range check).
	bx0, by0, bx1, by1, _, bok := surface_bounds16(&s, {location = 0, length = 1})
	testing.expect(t, bok)
	expected_idx, eok := surface_character_index16(&s, (bx0 + bx1) / 2, (by0 + by1) / 2)
	testing.expectf(t, eok && u64(live_idx) == expected_idx, "live character index %v != panel hit %v", u64(live_idx), expected_idx)
	// The detached client must not return coordinates or text from the former binding.
	reenter_detach = true
	lost_idx := c->characterIndexForPoint(center)
	testing.expect(t, !reenter_detach && bound_surface(vptr) == nil)
	testing.expect(t, u64(lost_idx) == missing, "detached point conversion returned an index")
	testing.expect(t, reenter_still_bound && ime.bound_session(vptr) == &client.session && client.pending, "a detach inside a query waits")
	testing.expect_value(t, client_attach(&client, vptr, &s), Client_Error.None)
	reenter_detach = true
	probe = client_range(9, 9)
	lost_rect := c->firstRectForCharacterRange(client_range(0, 1), &probe)
	testing.expect(t, !reenter_detach && bound_surface(vptr) == nil)
	testing.expect(t, lost_rect == NS.Rect{} && u64(probe.location) == missing, "detached rectangle conversion returned geometry")
	testing.expect(t, reenter_still_bound && ime.bound_session(vptr) == &client.session && client.pending, "a detach inside a query waits")
	testing.expect_value(t, client_attach(&client, vptr, &s), Client_Error.None)

	// A reentrant resize can also publish new geometry on the same binding.
	before_resize := s.stamp
	testing.expect(t, client_geometry_current(&client, &s, before_resize))
	testing.expect_value(t, surface_resize(&s, 99, 20, 1), Error.None)
	after_resize, resize_err := surface_prepare_published(&s)
	testing.expect_value(t, resize_err, Error.None)
	testing.expect(t, before_resize != after_resize)
	testing.expect(t, !client_geometry_current(&client, &s, before_resize))
	testing.expect(t, client_geometry_current(&client, &s, after_resize))

	// Unfocused Escape is not consumed by the shortcut path.
	testing.expect_value(t, host.dispatch(&h, host.Focus(false)).err, host.Error.None)
	esc := AK.Event.keyEventWithType(.KeyDown, {0, 0}, {}, 0, 0, nil, NS.AT("\u001b"), NS.AT("\u001b"), false, 53)
	testing.expect(t, !bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "performKeyEquivalent:", esc)))

	// Modifier routing: Shift+Cmd+Left extends to the line start, Ctrl+R
	// is a consumed read-only redo denial, and text is unchanged by both.
	testing.expect_value(t, host.dispatch(&h, host.Focus(true)).err, host.Error.None)
	testing.expect_value(t, host.set_selection16(&h, {location = 4, length = 0}, false).err, host.Error.None)
	before_mod, _ := host.text(&h)
	shift_cmd := transmute(AK.EventModifierFlags)NS.UInteger((1 << 20) | (1 << 17))
	shift_cmd_left := AK.Event.keyEventWithType(.KeyDown, {0, 0}, shift_cmd, 0, 0, nil, client_str("\uf702"), client_str("\uf702"), false, 123)
	testing.expect(t, bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "performKeyEquivalent:", shift_cmd_left)))
	sel = c->selectedRange()
	testing.expectf(t, u64(sel.location) == 0 && u64(sel.length) == 4, "Shift+Cmd+Left selection %v+%v", u64(sel.location), u64(sel.length))
	ctrl_flags := transmute(AK.EventModifierFlags)NS.UInteger(1 << 18)
	ctrl_r := AK.Event.keyEventWithType(.KeyDown, {0, 0}, ctrl_flags, 0, 0, nil, NS.AT("r"), NS.AT("r"), false, 15)
	testing.expect(t, bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "performKeyEquivalent:", ctrl_r)), "Ctrl+R redo denied but consumed")
	after_mod, _ := host.text(&h)
	testing.expect_value(t, after_mod, before_mod)

	// Unknown modified shortcuts are forwarded to the next responder
	// exactly once by keyDown:, never to interpretKeyEvents:.
	{
		forwarded_keys = 0
		rcls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSResponder"), "EmakiDocumentClientNextResponder", 0)
		testing.expect(t, rcls != nil)
		if rcls != nil {
			testing.expect(t, bool(ObjC.class_addMethod(rcls, ObjC.sel_registerName("keyDown:"), auto_cast imp_counting_key_down, "v@:@")))
			ObjC.objc_registerClassPair(rcls)
			rraw := intrinsics.objc_send(rawptr, (^NS.Object)(rcls), "alloc")
			rview := intrinsics.objc_send(rawptr, (^NS.Object)(rraw), "init")
			testing.expect(t, rview != nil)
			if rview != nil {
				defer (^NS.Object)(rview)->release()
				NS.scoped_autoreleasepool()
				previous := intrinsics.objc_send(rawptr, (^NS.Object)(vptr), "nextResponder")
				intrinsics.objc_send(nil, (^NS.Object)(vptr), "setNextResponder:", rview)
				cmd_q := AK.Event.keyEventWithType(.KeyDown, {0, 0}, transmute(AK.EventModifierFlags)NS.UInteger(1 << 20), 0, 0, nil, NS.AT("q"), NS.AT("q"), false, 12)
				testing.expect(t, !bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "performKeyEquivalent:", cmd_q)), "unknown Cmd+Q not consumed by shortcut path")
				intrinsics.objc_send(nil, (^NS.Object)(vptr), "keyDown:", cmd_q)
				testing.expect_value(t, forwarded_keys, 1)
				intrinsics.objc_send(nil, (^NS.Object)(vptr), "setNextResponder:", previous)
			}
			ObjC.objc_disposeClassPair(rcls)
		}
	}

	// The flipped view takes top-left coordinates directly. AppKit converts
	// them to bottom-left window coordinates exactly once, including height.
	{
		fcls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"), "EmakiDocumentClientFlippedView", 0)
		testing.expect(t, fcls != nil)
		if fcls != nil {
			testing.expect(t, bool(ObjC.class_addMethod(fcls, ObjC.sel_registerName("isFlipped"), auto_cast imp_flipped_view, "B@:")))
			ObjC.objc_registerClassPair(fcls)
			fview := client_new_view(fcls)
			testing.expect(t, fview != nil)
			if fview != nil {
				fwindow := client_window(fview)
				frect, fok := ime.view_to_screen(fview, {0, 2, 10, 6})
				testing.expectf(t, fok && frect.y == 20 - 2 - 6 && frect.h == 6, "flipped rect conversion y=%v", frect.y)
				flocal, flok := ime.screen_to_view(fview, {frect.x + 5, frect.y + 3})
				testing.expect(t, flok && flocal.x == 5 && flocal.y == 5, "flipped point conversion round trip")
				intrinsics.objc_send(nil, (^NS.Object)(fwindow), "close")
				(^NS.Object)(fwindow)->release()
				(^NS.Object)(fview)->release()
			}
			// The class stays registered: its window can still hold autoreleased views.
		}
	}

	// Upstream reproduction (documented in implementation.md): the Gekko
	// IME session mutates its document inside insert_text before any host
	// notification can veto it. "ab" with selection 0, insert "x" -> "xab".
	{
		sess: ime.Session
		testing.expect_value(t, ime.session_init(&sess, "ab", 0, 0, ime.Hooks{}, nil), ime.Error.None)
		defer ime.session_destroy(&sess)
		testing.expect_value(t, ime.insert_text(&sess, "x", ime.Range{0, 0}), ime.Error.None)
		got := ime.session_read(&sess)
		testing.expect_value(t, got.text, "xab")
	}

	testing.expect(t, client_detach(&client))
	testing.expect(t, u64(c->selectedRange().location) == missing)
	testing.expect(t, !bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "acceptsFirstResponder")))
}

@(test)
routed_detach_in_callback :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Client_Fixture
	if !client_fixture_open(t, &f, "abcdef") {
		return
	}
	defer client_fixture_close(t, &f)
	f.close = true
	c := (^AK.TextInputClient)(f.view)
	c->doCommandBySelector(intrinsics.objc_find_selector("copy:"))
	testing.expect(t, f.inside, "still bound inside the callback")
	testing.expect_value(t, f.copies, 1)
	testing.expect(t, ime.bound_session(f.view) == nil, "still bound after the message")
	testing.expect(t, f.c.view == nil && !f.c.pending)
	c->doCommandBySelector(intrinsics.objc_find_selector("copy:"))
	testing.expect_value(t, f.copies, 1)
}

@(test)
client_detach_after_query :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Client_Fixture
	if !client_fixture_open(t, &f, "abcdef") {
		return
	}
	defer client_fixture_close(t, &f)
	testing.expect_value(t, surface_resize(&f.s, 100, 20, 1), Error.None)
	_, perr := surface_prepare_published(&f.s)
	testing.expect_value(t, perr, Error.None)
	reenter_detach = true
	(^AK.TextInputClient)(f.view)->characterIndexForPoint({5, 5})
	testing.expect(t, !reenter_detach && reenter_still_bound, "the query asked for a detach")
	testing.expect(t, ime.bound_session(f.view) == &f.c.session && f.c.pending)
	testing.expect(t, client_detach(&f.c))
	testing.expect(t, ime.bound_session(f.view) == nil)
	testing.expect(t, f.c.view == nil && f.c.surface == nil && !f.c.pending && !f.c.session.inited)
	testing.expect(t, client_detach(&f.c))
}

@(test)
routed_command_closes :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Client_Fixture
	if !client_fixture_open(t, &f, "abcdef") {
		return
	}
	defer client_fixture_close(t, &f)
	f.close = true
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "copy:", rawptr(nil))
	testing.expect_value(t, f.copies, 1)
	testing.expect(t, f.inside && ime.bound_session(f.view) == nil)
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "copy:", rawptr(nil))
	testing.expect_value(t, f.copies, 1)
}

@(test)
routed_actions :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Client_Fixture
	if !client_fixture_open(t, &f, "abcdef") {
		return
	}
	defer client_fixture_close(t, &f)
	before, _ := host.text(&f.h)
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "copy:", rawptr(nil))
	testing.expect_value(t, f.copies, 1)
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "cut:", rawptr(nil))
	after, _ := host.text(&f.h)
	testing.expect_value(t, after, before)
}

@(test)
client_source_switch :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Client_Fixture
	if !client_fixture_open(t, &f, "ab") {
		return
	}
	defer client_fixture_close(t, &f)
	h2: host.Host
	s2: Surface
	testing.expect_value(t, host.host_init(&h2), host.Error.None)
	defer host.host_destroy(&h2)
	testing.expect_value(t, host.bind(&h2, dv.Text_Source{text = "xyz"}).err, host.Error.None)
	testing.expect_value(t, host.set_selection16(&h2, {location = 1, length = 2}, false).err, host.Error.None)
	testing.expect_value(t, surface_init(&s2, &h2), Error.None)
	defer surface_destroy(&s2)
	f.c.surface = &s2
	sel := (^AK.TextInputClient)(f.view)->selectedRange()
	testing.expect(t, u64(sel.location) == 1 && u64(sel.length) == 2)
	got, actual := substring_of(f.view, client_range(0, 3))
	testing.expect_value(t, got, "xyz")
	testing.expect(t, u64(actual.location) == 0 && u64(actual.length) == 3)
	f.c.surface = &f.s
}

@(private)
lent_input: ^NS.Object
@(private)
lent_invalidations: int

@(private)
lent_context :: proc "c" (_: rawptr, _: NS.SEL) -> ^NS.Object {return lent_input}

@(private)
lent_invalidate :: proc "c" (_: rawptr, _: NS.SEL) {lent_invalidations += 1}

@(private)
lent_discard :: proc "c" (_: rawptr, _: NS.SEL) {}

@(test)
follow_lent_field :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"), "EmakiLentFieldFollowView", 0)
	cc := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "EmakiLentFieldFollowContext", 0)
	if !testing.expect(t, cls != nil && cc != nil) {return}
	if !testing.expect(t, client_installer(cls) &&
		bool(ObjC.class_addMethod(cls, intrinsics.objc_find_selector("inputContext"), auto_cast lent_context, "@@:")) &&
		bool(ObjC.class_addMethod(cc, intrinsics.objc_find_selector("invalidateCharacterCoordinates"), auto_cast lent_invalidate, "v@:")) &&
		bool(ObjC.class_addMethod(cc, intrinsics.objc_find_selector("discardMarkedText"), auto_cast lent_discard, "v@:"))) {return}
	ObjC.objc_registerClassPair(cls)
	ObjC.objc_registerClassPair(cc)
	lent_input = intrinsics.objc_send(^NS.Object, intrinsics.objc_send(^NS.Object, (^NS.Object)(cc), "alloc"), "init")
	if !testing.expect(t, lent_input != nil) {return}
	defer {lent_input->release(); lent_input = nil}
	view := client_new_view(cls)
	if !testing.expect(t, view != nil) {return}
	defer (^NS.Object)(view)->release()
	win := client_window(view)
	if !testing.expect(t, win != nil) {return}
	defer {
		intrinsics.objc_send(nil, (^NS.Object)(win), "close")
		(^NS.Object)(win)->release()
	}
	f: field.Field
	config := field.Config{limit = 4096, resolve = .Commit}
	value := "0123456789" + "0123456789" + "0123456789" + "0123456789"
	if !testing.expect_value(t, field.init(&f, config, {}, value), field.Error.None) {return}
	defer testing.expect_value(t, field.destroy(&f), field.Error.None)
	s: field.Slot
	if !testing.expect_value(t, field.slot_init(&s, view), field.Error.None) {return}
	defer testing.expect_value(t, field.slot_destroy(&s), field.Error.None)
	bound, err := field.slot_show(&s, &f)
	if !testing.expect(t, bound && err == .None) {return}
	defer {
		unbound, detach_err := field.slot_show(&s, nil)
		testing.expect(t, unbound && detach_err == .None)
	}
	testing.expect_value(t, field.select(&f, 5, 5), field.Error.None)
	testing.expect_value(t, field.layout(&f, {box={5, 2, 80, 16}, size=14, line_height=16}), field.Error.None)
	c := (^AK.TextInputClient)(view)
	c->setMarkedText(NS.id(client_str("かな")), {2, 0}, client_range(u64(ime.NOT_FOUND), 0))
	a := Viewer{view = view, lent = true}
	prior := lent_invalidations
	viewer_disposition(&a, 1, false)
	testing.expect_value(t, lent_invalidations, prior)
	viewer_disposition(&a, 1, true)
	testing.expect_value(t, lent_invalidations, prior + 1)
	viewer_disposition(&a, 2, true)
	testing.expect_value(t, lent_invalidations, prior + 1)
	before := a.follow.seen[0]
	testing.expect(t, field.scroll(&f, 5, 0))
	prior = lent_invalidations // Gekko's field also invalidates on its own layout and scroll.
	viewer_disposition(&a, 3, true)
	testing.expect_value(t, lent_invalidations, prior + 1)
	testing.expect_value(t, a.follow.seen[0], ime.Rect{before.x - 5, before.y, before.w, before.h})
	testing.expect(t, field.scroll(&f, 1000, 0))
	prior = lent_invalidations
	viewer_disposition(&a, 4, true)
	testing.expect_value(t, lent_invalidations, prior + 1)
	left, ok := ime.view_to_screen(view, {5, 2, 1, 16})
	testing.expect(t, ok && a.follow.seen[0] == left, "the hidden mark reports the field edge")
	c->unmarkText()
	prior = lent_invalidations
	viewer_disposition(&a, 5, true)
	testing.expect(t, !a.follow.valid && lent_invalidations == prior)
}


@(test)
kana_shortcuts :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Client_Fixture
	if !client_fixture_open(t, &f, "abcdef") {return}
	defer client_fixture_close(t, &f)
	testing.expect(t, intrinsics.objc_send(bool, (^NS.Object)(f.window), "makeFirstResponder:", f.view))
	ev := events.Answers{type = events.DOWN, flags = events.COMMAND, code = 8, plain = client_str("そ"), command = NS.AT("c")}
	event := events.event(&ev)
	defer events.dispose(event)
	testing.expect(t, intrinsics.objc_send(bool, (^NS.Object)(f.view), "performKeyEquivalent:", event))
	testing.expect_value(t, f.copies, 1)
}

@(test)
kana_vim_commands :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Client_Fixture
	if !client_fixture_open(t, &f, "ab cd ef") {return}
	defer client_fixture_close(t, &f)
	_ = host.set_selection16(&f.h, {0, 0}, false)
	answers: kana.Answers
	event := kana.event(&answers, 13, client_str("て"))
	defer kana.dispose(event)
	testing.expect(t, adapter_handle_key(&f.s, event, false))
	snap, _ := host.snapshot(&f.h)
	testing.expect_value(t, snap.selection.head, uint(3))

	_ = host.set_selection16(&f.h, {0, 0}, false)
	testing.expect_value(t, surface_resize(&f.s, 300, 100, 1), Error.None)
	_, err := surface_prepare_published(&f.s)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, surface_key(&f.s, {rune = 'j', cmd = true}).consumed)
	targets, _ := host.hop_targets(&f.h)
	testing.expect(t, len(targets) > 0)
	label: kana.Answers
	label_event := kana.event(&label, 0, client_str("ち"))
	defer kana.dispose(label_event)
	testing.expect(t, adapter_handle_key(&f.s, label_event, false))
	snap, _ = host.snapshot(&f.h)
	testing.expect_value(t, snap.selection.head, uint(3))
}

}
