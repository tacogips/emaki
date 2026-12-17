#+build darwin
#+test
package document_host_native

// AppKit NSTextInputClient adapter checks through a registered private
// NSView subclass: no window, no application activation, no system
// clipboard. One test procedure registers the class once per process.

import "base:intrinsics"
import "core:testing"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"

import host ".."
import ime "../../../vendor/gekko/ime"
import dv "../../document_view"

client_str :: proc(s: string) -> ^NS.String {
	o := NS.String.alloc()->initWithBytes(raw_data(s), NS.UInteger(len(s)), NS.UTF8StringEncoding)
	(^NS.Object)(o)->autorelease()
	return o
}

client_range :: proc(loc, length: u64) -> NS._NSRange {
	return {NS.UInteger(loc), NS.UInteger(length)}
}

@(test)
document_client_adapter_rejects_edits_and_reads_host_state :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"), "EmakiDocumentClientTestView", 0)
	if !testing.expect(t, cls != nil) {
		return
	}
	if e := client_install(cls); !testing.expect_value(t, e, Client_Install_Error.None) {
		ObjC.objc_disposeClassPair(cls)
		return
	}
	ObjC.objc_registerClassPair(cls)

	raw := intrinsics.objc_send(^AK.View, (^AK.View)(cls), "alloc")
	view := intrinsics.objc_send(^AK.View, raw, "initWithFrame:", NS.Rect{{0, 0}, {100, 20}})
	if !testing.expect(t, view != nil) {
		return
	}
	defer (^NS.Object)(view)->release()
	vptr := rawptr(view)
	c := (^AK.TextInputClient)(vptr)

	proto := ObjC.objc_getProtocol(CLIENT_PROTOCOL)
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
	missing := u64(CLIENT_NOT_FOUND)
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
	testing.expect_value(t, client_attach(vptr, &s), Client_Error.None)
	testing.expect_value(t, client_attach(vptr, &s), Client_Error.Surface_Bound)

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
	cmd_c := AK.Event.keyEventWithType(.KeyDown, {0, 0}, transmute(AK.EventModifierFlags)NS.UInteger(1 << 20), 0, 0, nil, NS.AT("c"), NS.AT("c"), false, 7)
	testing.expect(t, bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "performKeyEquivalent:", cmd_c)))
	plain_x := AK.Event.keyEventWithType(.KeyDown, {0, 0}, {}, 0, 0, nil, NS.AT("x"), NS.AT("x"), false, 7)
	testing.expect(t, !bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "performKeyEquivalent:", plain_x)))
	before_focus, _ := host.text(&h)
	// Cmd+Left maps to a logical-line special through the shortcut path.
	cmd_left := AK.Event.keyEventWithType(.KeyDown, {0, 0}, transmute(AK.EventModifierFlags)NS.UInteger(1 << 20), 0, 0, nil, NS.AT("\uf702"), NS.AT("\uf702"), false, 123)
	testing.expect(t, bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "performKeyEquivalent:", cmd_left)))
	after_cmd, _ := host.text(&h)
	testing.expect_value(t, after_cmd, before_focus)

	// Coordinate conversion on the unflipped test view (bounds 100x20, no
	// window): panel rect (0,2,10,6) must invert to view y = 20-2-6 = 12,
	// and the inverse point conversion must round-trip its center.
	conv := client_panel_rect_to_screen(vptr, 0, 2, 10, 6)
	testing.expectf(t, f64(conv.origin.y) == 12 && f64(conv.size.height) == 6, "unflipped rect conversion y=%v", f64(conv.origin.y))
	lx, ly, lok := client_screen_point_to_panel(vptr, f64(conv.origin.x) + 5, f64(conv.origin.y) + 3)
	testing.expect(t, lok && lx == 5 && ly == 5, "unflipped point conversion round trip")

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
	testing.expect(t, u64(live_idx) <= 1, "live character index inside first scalar")
	// Unfocused Escape is not consumed by the shortcut path.
	testing.expect_value(t, host.dispatch(&h, host.Focus(false)).err, host.Error.None)
	esc := AK.Event.keyEventWithType(.KeyDown, {0, 0}, {}, 0, 0, nil, NS.AT("\u001b"), NS.AT("\u001b"), false, 53)
	testing.expect(t, !bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "performKeyEquivalent:", esc)))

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

	client_detach(vptr)
	testing.expect(t, u64(c->selectedRange().location) == missing)
	testing.expect(t, !bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "acceptsFirstResponder")))
}
