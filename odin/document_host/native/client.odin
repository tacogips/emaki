#+build darwin
package document_host_native

// Read-only AppKit NSTextInputClient adapter. Mirrors the Gekko IME
// installation pattern (fresh class pair, private pointer ivar, protocol,
// typed proc "c" entries) but binds a Surface instead of an editable
// session: every edit attempt is rejected through the Host, marked text
// never exists, and queries read the committed Host state. Main thread only.

import "base:intrinsics"
import "base:runtime"
import "core:unicode/utf8"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"

import host ".."

CLIENT_IVAR: cstring : "emaki_document_client"
CLIENT_PROTOCOL: cstring : "NSTextInputClient"
CLIENT_NOT_FOUND :: u64(max(i64))

Client_Error :: enum u8 {
	None,
	Bad_View,
	Not_Installed,
	Surface_Bound,
	View_Bound,
}

Client_Install_Error :: enum u8 {
	None,
	Nil_Class,
	No_Protocol,
	Ivar_Failed,
	Protocol_Failed,
	Method_Failed,
}

@(private)
missing_range :: proc "contextless" () -> NS._NSRange {
	return {NS.UInteger(CLIENT_NOT_FOUND), 0}
}

@(private)
to_range16 :: proc "contextless" (r: NS._NSRange) -> host.Range16 {
	return {location = u64(r.location), length = u64(r.length)}
}

@(private)
from_range16 :: proc "contextless" (r: host.Range16) -> NS._NSRange {
	return {NS.UInteger(r.location), NS.UInteger(r.length)}
}

@(private)
client_slot :: proc "contextless" (view: rawptr) -> (^^Surface, bool) {
	if view == nil {
		return nil, false
	}
	cls := ObjC.object_getClass((ObjC.id)(view))
	if cls == nil {
		return nil, false
	}
	iv := ObjC.class_getInstanceVariable(cls, CLIENT_IVAR)
	if iv == nil {
		return nil, false
	}
	off := ObjC.ivar_getOffset(iv)
	if off < 0 || uint(off) + size_of(rawptr) > uint(ObjC.class_getInstanceSize(cls)) {
		return nil, false
	}
	return (^^Surface)(rawptr(uintptr(view) + uintptr(off))), true
}

@(private)
bound_surface :: proc "contextless" (view: rawptr) -> ^Surface {
	slot, ok := client_slot(view)
	if !ok || slot^ == nil || !slot^.ready {
		return nil
	}
	return slot^
}

// client_attach binds one Surface to a view of an installed class. The
// caller keeps both alive until client_detach.
client_attach :: proc(view: rawptr, s: ^Surface) -> Client_Error {
	if view == nil || s == nil || !s.ready {
		return .Bad_View
	}
	slot, ok := client_slot(view)
	if !ok {
		return .Not_Installed
	}
	if slot^ != nil {
		if slot^ == s {
			return .Surface_Bound
		}
		return .View_Bound
	}
	slot^ = s
	return .None
}

client_detach :: proc(view: rawptr) {
	if slot, ok := client_slot(view); ok {
		slot^ = nil
	}
}

// client_installer is a window.Class_Installer: install on the fresh,
// unregistered pair the window allocates, never replacing local methods.
client_installer :: proc(cls: NS.Class) -> bool {
	return client_install(cls) == .None
}

client_install :: proc(cls: NS.Class) -> Client_Install_Error {
	if cls == nil {
		return .Nil_Class
	}
	proto := ObjC.objc_getProtocol(CLIENT_PROTOCOL)
	if proto == nil {
		return .No_Protocol
	}
	if !ObjC.class_addIvar(cls, CLIENT_IVAR, size_of(rawptr), 3, "^v") {
		return .Ivar_Failed
	}
	if !ObjC.class_conformsToProtocol(cls, proto) && !ObjC.class_addProtocol(cls, proto) {
		return .Protocol_Failed
	}
	ok := true
	add :: proc(target: NS.Class, sel: cstring, imp: rawptr, types: cstring) -> bool {
		return bool(ObjC.class_addMethod(target, ObjC.sel_registerName(sel), auto_cast imp, types))
	}
	ok = add(cls, "insertText:replacementRange:", auto_cast imp_client_insert_text, "v@:@{_NSRange=QQ}") && ok
	ok = add(cls, "doCommandBySelector:", auto_cast imp_client_do_command, "v@::") && ok
	ok = add(cls, "setMarkedText:selectedRange:replacementRange:", auto_cast imp_client_set_marked_text, "v@:@{_NSRange=QQ}{_NSRange=QQ}") && ok
	ok = add(cls, "unmarkText", auto_cast imp_client_unmark_text, "v@:") && ok
	ok = add(cls, "selectedRange", auto_cast imp_client_selected_range, "{_NSRange=QQ}@:") && ok
	ok = add(cls, "markedRange", auto_cast imp_client_marked_range, "{_NSRange=QQ}@:") && ok
	ok = add(cls, "hasMarkedText", auto_cast imp_client_has_marked_text, "B@:") && ok
	ok = add(cls, "attributedSubstringForProposedRange:actualRange:", auto_cast imp_client_attributed_substring, "@@:{_NSRange=QQ}^{_NSRange=QQ}") && ok
	ok = add(cls, "validAttributesForMarkedText", auto_cast imp_client_valid_attributes, "@@:") && ok
	ok = add(cls, "firstRectForCharacterRange:actualRange:", auto_cast imp_client_first_rect, "{CGRect={CGPoint=dd}{CGSize=dd}}@:{_NSRange=QQ}^{_NSRange=QQ}") && ok
	ok = add(cls, "characterIndexForPoint:", auto_cast imp_client_character_index, "Q@:{CGPoint=dd}") && ok
	ok = add(cls, "acceptsFirstResponder", auto_cast imp_client_accepts_first_responder, "B@:") && ok
	ok = add(cls, "keyDown:", auto_cast imp_client_key_down, "v@:@") && ok
	ok = add(cls, "performKeyEquivalent:", auto_cast imp_client_perform_key_equivalent, "B@:@") && ok
	ok = add(cls, "cancelOperation:", auto_cast imp_client_action, "v@:@") && ok
	ok = add(cls, "copy:", auto_cast imp_client_action, "v@:@") && ok
	ok = add(cls, "cut:", auto_cast imp_client_action, "v@:@") && ok
	ok = add(cls, "paste:", auto_cast imp_client_action, "v@:@") && ok
	ok = add(cls, "selectAll:", auto_cast imp_client_action, "v@:@") && ok
	ok = add(cls, "undo:", auto_cast imp_client_action, "v@:@") && ok
	ok = add(cls, "redo:", auto_cast imp_client_action, "v@:@") && ok
	if !ok {
		return .Method_Failed
	}
	return .None
}

// ---------------------------------------------------------------------------------
// Key handling shared by performKeyEquivalent: and the keyDown: fallback.

@(private)
event_first_rune :: proc(event: rawptr) -> rune {
	ev := (^AK.Event)(event)
	chars := ev->charactersIgnoringModifiers()
	if chars == nil {
		return 0
	}
	cstr := intrinsics.objc_send(cstring, (^NS.Object)(chars), "UTF8String")
	if cstr == nil {
		return 0
	}
	s := string(cstr)
	if len(s) == 0 {
		return 0
	}
	r, _ := utf8_decode_first(s)
	return r
}

@(private)
utf8_decode_first :: proc(s: string) -> (rune, int) {
	if len(s) == 0 {
		return 0, 0
	}
	return utf8.decode_rune_in_string(s)
}

// adapter_handle_key dispatches recognized keys once. With shortcuts_only,
// plain keys are left for keyDown:/interpretKeyEvents:.
@(private)
adapter_handle_key :: proc(s: ^Surface, event: rawptr, shortcuts_only: bool) -> bool {
	if s == nil || event == nil {
		return false
	}
	ev := (^AK.Event)(event)
	flags := transmute(u64)ev->modifierFlags()
	keycode := u16(ev->keyCode())
	cmd := flags & (1 << 20) != 0
	ctrl := flags & (1 << 18) != 0
	alt := flags & (1 << 19) != 0
	shift := flags & (1 << 17) != 0
	if keycode == 53 { // Escape: only when focused
		snap, ok := host.snapshot(s.host)
		if !ok || !snap.focused {
			return false
		}
		return surface_key(s, {special = .Escape}).consumed
	}
	if cmd {
		switch keycode {
		case 123:
			return surface_key(s, {special = .Left, cmd = true, shift = shift, ctrl = ctrl, alt = alt}).consumed
		case 124:
			return surface_key(s, {special = .Right, cmd = true, shift = shift, ctrl = ctrl, alt = alt}).consumed
		case 125:
			return surface_key(s, {special = .Down, cmd = true, shift = shift, ctrl = ctrl, alt = alt}).consumed
		case 126:
			return surface_key(s, {special = .Up, cmd = true, shift = shift, ctrl = ctrl, alt = alt}).consumed
		case 115:
			return surface_key(s, {special = .Home, cmd = true, shift = shift, ctrl = ctrl, alt = alt}).consumed
		case 119:
			return surface_key(s, {special = .End, cmd = true, shift = shift, ctrl = ctrl, alt = alt}).consumed
		}
		r := event_first_rune(event)
		if r == 0 {
			return false
		}
		res := surface_key(s, {rune = r, cmd = true, ctrl = ctrl, alt = alt, shift = shift})
		return res.consumed || res.read_only
	}
	// Plain (unmodified or shift-only) keys belong to keyDown:;
	// ctrl/alt-modified keys are recognized shortcuts offered here too.
	if shortcuts_only && !ctrl && !alt {
		return false
	}
	switch keycode {
	case 123:
		return surface_key(s, {special = .Left, shift = shift, ctrl = ctrl, alt = alt}).consumed
	case 124:
		return surface_key(s, {special = .Right, shift = shift, ctrl = ctrl, alt = alt}).consumed
	case 125:
		return surface_key(s, {special = .Down, shift = shift, ctrl = ctrl, alt = alt}).consumed
	case 126:
		return surface_key(s, {special = .Up, shift = shift, ctrl = ctrl, alt = alt}).consumed
	case 115:
		return surface_key(s, {special = .Home, shift = shift, ctrl = ctrl, alt = alt}).consumed
	case 119:
		return surface_key(s, {special = .End, shift = shift, ctrl = ctrl, alt = alt}).consumed
	case 51, 117: // deleteBackward / deleteForward keys
		if ctrl || alt {
			return false
		}
		host.dispatch(s.host, host.Edit_Kind.Delete)
		return true
	}
	r := event_first_rune(event)
	if r >= 0x20 && r != 0x7F {
		res := surface_key(s, {rune = r, ctrl = ctrl, alt = alt, shift = shift})
		return res.consumed || res.read_only
	}
	return false
}

// ---------------------------------------------------------------------------------
// Entry points (typed proc "c", self and SEL first)

@(private)
imp_client_accepts_first_responder :: proc "c" (self: rawptr, _: NS.SEL) -> bool {
	return bound_surface(self) != nil
}

@(private)
imp_client_insert_text :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr, _: NS._NSRange) {
	context = runtime.default_context()
	if s := bound_surface(self); s != nil {
		host.dispatch(s.host, host.Edit_Kind.Insert)
	}
}

@(private)
imp_client_set_marked_text :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr, _: NS._NSRange, _: NS._NSRange) {
	context = runtime.default_context()
	if s := bound_surface(self); s != nil {
		host.dispatch(s.host, host.Edit_Kind.Mark)
	}
}

@(private)
imp_client_unmark_text :: proc "c" (self: rawptr, _: NS.SEL) {
	context = runtime.default_context()
	// Read-only: unmarking is inert and never creates marked state.
}

@(private)
imp_client_selected_range :: proc "c" (self: rawptr, _: NS.SEL) -> NS._NSRange {
	context = runtime.default_context()
	s := bound_surface(self)
	if s == nil {
		return missing_range()
	}
	r, err := host.selection16(s.host)
	if err != .None {
		return missing_range()
	}
	return from_range16(r)
}

@(private)
imp_client_marked_range :: proc "c" (self: rawptr, _: NS.SEL) -> NS._NSRange {
	context = runtime.default_context()
	return missing_range()
}

@(private)
imp_client_has_marked_text :: proc "c" (self: rawptr, _: NS.SEL) -> bool {
	context = runtime.default_context()
	return false
}

@(private)
make_attributed_client :: proc(str: string) -> rawptr {
	nsstr := NS.String.alloc()->initWithBytes(raw_data(str), NS.UInteger(len(str)), NS.UTF8StringEncoding)
	if nsstr == nil {
		return nil
	}
	astr := NS.AttributedString.alloc()->initWithString(nsstr)
	(^NS.Object)(nsstr)->release()
	if astr == nil {
		return nil
	}
	return rawptr((^NS.Object)(astr)->autorelease())
}

@(private)
imp_client_attributed_substring :: proc "c" (self: rawptr, _: NS.SEL, r: NS._NSRange, actual: ^NS._NSRange) -> rawptr {
	context = runtime.default_context()
	if actual != nil {
		actual^ = missing_range()
	}
	s := bound_surface(self)
	if s == nil {
		return nil
	}
	str, act, err := host.substring(s.host, to_range16(r))
	if err != .None {
		return nil
	}
	obj := make_attributed_client(str)
	if obj == nil {
		return nil
	}
	if actual != nil {
		actual^ = from_range16(act)
	}
	return obj
}

@(private)
imp_client_valid_attributes :: proc "c" (self: rawptr, _: NS.SEL) -> rawptr {
	context = runtime.default_context()
	return rawptr(NS.Array.array())
}

// Panel-local top-left rect -> screen rect: bounds origin + isFlipped
// inversion, then convertRect:toView:nil and convertRectToScreen:.
@(private)
client_panel_rect_to_screen :: proc(view: rawptr, x, y, rw, rh: f64) -> NS.Rect {
	v := (^NS.Object)(view)
	b := intrinsics.objc_send(NS.Rect, v, "bounds")
	flipped := intrinsics.objc_send(bool, v, "isFlipped")
	bx, by, bh := f64(b.origin.x), f64(b.origin.y), f64(b.size.height)
	var_y := by + y if flipped else by + bh - y - rh
	local := NS.Rect{{NS.Float(bx + x), NS.Float(var_y)}, {NS.Float(rw), NS.Float(rh)}}
	win_r := intrinsics.objc_send(NS.Rect, v, "convertRect:toView:", local, rawptr(nil))
	win := intrinsics.objc_send(rawptr, v, "window")
	if win == nil {
		return win_r
	}
	return intrinsics.objc_send(NS.Rect, (^NS.Object)(win), "convertRectToScreen:", win_r)
}

// Screen point -> panel-local top-left point (inverse of above).
@(private)
client_screen_point_to_panel :: proc(view: rawptr, sx, sy: f64) -> (x: f64, y: f64, ok: bool) {
	v := (^NS.Object)(view)
	pt := NS.Point{NS.Float(sx), NS.Float(sy)}
	win := intrinsics.objc_send(rawptr, v, "window")
	if win != nil {
		pt = intrinsics.objc_send(NS.Point, (^NS.Object)(win), "convertPointFromScreen:", pt)
	}
	vp := intrinsics.objc_send(NS.Point, v, "convertPoint:fromView:", pt, rawptr(nil))
	b := intrinsics.objc_send(NS.Rect, v, "bounds")
	flipped := intrinsics.objc_send(bool, v, "isFlipped")
	rel_x := f64(vp.x) - f64(b.origin.x)
	rel_y := f64(vp.y) - f64(b.origin.y)
	y = rel_y if flipped else f64(b.size.height) - rel_y
	return rel_x, y, true
}

// AppKit conversion can detach the view or replace its published layout.
// Check the binding before dereferencing the previous Surface again.
@(private)
client_geometry_current :: proc(view: rawptr, s: ^Surface, stamp: host.Stamp) -> bool {
	if bound_surface(view) != s || !s.has_stamp || s.stamp != stamp {
		return false
	}
	_, current := host.frame(s.host, stamp)
	return current
}

@(private)
imp_client_first_rect :: proc "c" (self: rawptr, _: NS.SEL, r: NS._NSRange, actual: ^NS._NSRange) -> NS.Rect {
	context = runtime.default_context()
	if actual != nil {
		actual^ = missing_range()
	}
	s := bound_surface(self)
	if s == nil {
		return {}
	}
	stamp := s.stamp
	want := to_range16(r)
	x0, y0, x1, y1, bounds_actual, ok := surface_bounds16(s, want)
	if !ok {
		return {}
	}
	rect := client_panel_rect_to_screen(self, x0, y0, x1 - x0, y1 - y0)
	if !client_geometry_current(self, s, stamp) {
		return {}
	}
	if actual != nil {
		actual^ = from_range16(bounds_actual)
	}
	return rect
}

@(private)
imp_client_character_index :: proc "c" (self: rawptr, _: NS.SEL, p: NS.Point) -> NS.UInteger {
	context = runtime.default_context()
	s := bound_surface(self)
	if s == nil {
		return NS.UInteger(CLIENT_NOT_FOUND)
	}
	stamp := s.stamp
	lx, ly, cok := client_screen_point_to_panel(self, f64(p.x), f64(p.y))
	if !cok || !client_geometry_current(self, s, stamp) {
		return NS.UInteger(CLIENT_NOT_FOUND)
	}
	idx, ok := surface_character_index16(s, lx, ly)
	if !ok {
		return NS.UInteger(CLIENT_NOT_FOUND)
	}
	return NS.UInteger(idx)
}

// do_command_selector maps AppKit editing selectors onto Host key/edit
// dispatch. Unknown selectors are inert and never reinjected.
@(private)
do_command_selector :: proc(s: ^Surface, sel: NS.SEL) {
	if s == nil || sel == nil {
		return
	}
	name := string(ObjC.sel_getName(sel))
	shift := false
	special: host.Special
	switch name {
	case "moveLeft:", "selectLeft:", "moveRight:", "selectRight:", "moveUp:", "selectUp:", "moveDown:", "selectDown:":
		shift = name[0] == 's' // select* variants extend
		switch name {
		case "moveLeft:", "selectLeft:":
			special = .Left
		case "moveRight:", "selectRight:":
			special = .Right
		case "moveUp:", "selectUp:":
			special = .Up
		case "moveDown:", "selectDown:":
			special = .Down
		}
		surface_key(s, {special = special, shift = shift})
		return
	case "moveToBeginningOfLine:", "selectToBeginningOfLine:":
		surface_key(s, {special = .Home, shift = name[0] == 's'})
		return
	case "moveToEndOfLine:", "selectToEndOfLine:":
		surface_key(s, {special = .End, shift = name[0] == 's'})
		return
	case "moveToBeginningOfDocument:", "selectToBeginningOfDocument:":
		surface_key(s, {special = .Up, cmd = true, shift = name[0] == 's'})
		return
	case "moveToEndOfDocument:", "selectToEndOfDocument:":
		surface_key(s, {special = .Down, cmd = true, shift = name[0] == 's'})
		return
	case "cancelOperation:":
		surface_key(s, {special = .Escape})
		return
	case "copy:":
		surface_key(s, {rune = 'c', cmd = true})
		return
	case "selectAll:":
		surface_key(s, {rune = 'a', cmd = true})
		return
	case "cut:":
		host.dispatch(s.host, host.Edit_Kind.Cut)
		return
	case "paste:":
		host.dispatch(s.host, host.Edit_Kind.Paste)
		return
	case "undo:":
		host.dispatch(s.host, host.Edit_Kind.Undo)
		return
	case "redo:":
		host.dispatch(s.host, host.Edit_Kind.Redo)
		return
	case "deleteBackward:", "deleteForward:", "deleteWordBackward:", "deleteWordForward:", "deleteToBeginningOfLine:", "deleteToEndOfLine:":
		host.dispatch(s.host, host.Edit_Kind.Delete)
		return
	case:
		return
	}
}

@(private)
imp_client_do_command :: proc "c" (self: rawptr, _: NS.SEL, sel: NS.SEL) {
	context = runtime.default_context()
	if s := bound_surface(self); s != nil {
		do_command_selector(s, sel)
	}
}

@(private)
imp_client_action :: proc "c" (self: rawptr, cmd: NS.SEL, _: rawptr) {
	context = runtime.default_context()
	if s := bound_surface(self); s != nil {
		do_command_selector(s, cmd)
	}
}

@(private)
imp_client_perform_key_equivalent :: proc "c" (self: rawptr, _: NS.SEL, event: rawptr) -> bool {
	context = runtime.default_context()
	s := bound_surface(self)
	if s == nil {
		return false
	}
	return adapter_handle_key(s, event, true)
}

@(private)
imp_client_key_down :: proc "c" (self: rawptr, _: NS.SEL, event: rawptr) {
	context = runtime.default_context()
	s := bound_surface(self)
	if s == nil || event == nil {
		return
	}
	if adapter_handle_key(s, event, false) {
		return
	}
	ev := (^AK.Event)(event)
	flags := transmute(u64)ev->modifierFlags()
	if flags & ((1 << 20) | (1 << 18) | (1 << 19)) != 0 {
		// Unknown modified app shortcuts go to the next responder once,
		// never interpretKeyEvents:.
		if nxt := intrinsics.objc_send(rawptr, (^NS.Object)(self), "nextResponder"); nxt != nil {
			intrinsics.objc_send(nil, (^NS.Object)(nxt), "keyDown:", event)
		}
		return
	}
	// Remaining text-system events go through interpretKeyEvents: exactly
	// once; insert/mark callbacks back into this client reject edits.
	events := NS.Array.arrayWithObject(NS.id(event))
	if events == nil {
		return
	}
	intrinsics.objc_send(nil, (^NS.Object)(self), "interpretKeyEvents:", events)
}
