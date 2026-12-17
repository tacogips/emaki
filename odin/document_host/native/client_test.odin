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

	// Character index without media or a stamp falls back to text give-up.
	idx := c->characterIndexForPoint({5, 5})
	testing.expect(t, u64(idx) == missing || u64(idx) <= 5)

	client_detach(vptr)
	testing.expect(t, u64(c->selectedRange().location) == missing)
	testing.expect(t, !bool(intrinsics.objc_send(bool, (^NS.Object)(vptr), "acceptsFirstResponder")))
}
