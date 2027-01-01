#+build darwin
package document_host_native

// Read-only client of Gekko's text route (ime.install_routed). The session holds
// no document: every query reads the committed Host state and every edit attempt
// is rejected through the Host, so marked text never exists. Main thread only.

import "../../key_rules"
import "base:intrinsics"
import "base:runtime"
import "core:unicode/utf8"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"

import host ".."
import ime "../../../vendor/gekko/ime"
import win "../../../vendor/gekko/window"

Client_Error :: enum u8 {
	None,
	Bad_View,
	Not_Installed,
	Surface_Bound,
	View_Bound,
	Session,
}

// Address-stable from attach until detach completes.
Client :: struct {
	origin: [2]f64,
	gate: Client_Gate,
	session: ime.Session,
	surface: ^Surface, // nil as soon as a detach is requested
	view:    rawptr,
	ctx:     runtime.Context,
	pending: bool, // detach requested inside a callback or query, not finished yet
}

@(private)
route := ime.Route {
	permit     = client_permit,
	deliver    = client_deliver,
	key        = client_key,
	equivalent = client_equivalent,
	action     = client_action,
	snapshot   = client_snapshot,
	settled    = client_settled,
}

// client_installer is a window.Class_Installer: install on the fresh,
// unregistered pair the window allocates, never replacing local methods.
client_installer :: proc(cls: NS.Class) -> bool {
	return ime.install_routed(cls) == .None
}

// client_attach binds one Surface to a view of an installed class. The
// caller keeps the Client, view and Surface alive until client_detach returns true.
client_attach :: proc(c: ^Client, view: rawptr, s: ^Surface, allocator := context.allocator) -> Client_Error {
	if c == nil {
		return .Bad_View
	}
	if c.pending && !client_detach(c) {
		return .View_Bound
	}
	if view == nil || s == nil || !s.ready {
		return .Bad_View
	}
	if c.view != nil {
		return .Surface_Bound if c.view == view && c.surface == s else .View_Bound
	}
	hooks := ime.Hooks{caret = client_caret, hit = client_hit}
	if ime.session_init(&c.session, "", 0, 0, hooks, c, allocator) != .None {
		return .Session
	}
	err := ime.Error.None
	attached := ime.Attach_Error.None
	if err = ime.session_set_route(&c.session, route); err == .None {
		c.surface, c.view, c.ctx = s, view, context
		attached = ime.attach(view, &c.session)
	}
	if err == .None && attached == .None {
		return .None
	}
	ime.session_destroy(&c.session)
	c^ = {}
	#partial switch attached {
	case .Bad_View:
		return .Bad_View
	case .Not_Installed:
		return .Not_Installed
	case .View_Bound:
		return .View_Bound
	}
	return .Session
}

// True when unbound, or never bound. False when Gekko still pins the session or a
// query hook is running: the client stops answering at once and a later message
// (settled) or another call here or to client_attach finishes the detach.
client_detach :: proc(c: ^Client) -> bool {
	if c == nil || c.view == nil {
		return true
	}
	c.surface = nil
	if ime.detach(c.view) != .None {
		c.pending = true
		return false
	}
	ime.session_destroy(&c.session)
	c^ = {}
	return true
}

@(private)
bound_surface :: proc(view: rawptr) -> ^Surface {
	sess := ime.bound_session(view)
	if sess == nil {
		return nil
	}
	c := (^Client)(sess.user)
	if c.surface == nil || !c.surface.ready {
		return nil
	}
	return c.surface
}

// The surface that may act now, or nil.
@(private)
client_surface :: proc(c: ^Client) -> ^Surface {
	if c.pending || c.surface == nil || !c.surface.ready {
		return nil
	}
	return c.surface
}

// ---------------------------------------------------------------------------------
// Key handling shared by performKeyEquivalent: and the keyDown: fallback.

@(private)
// lifetime: the returned text borrows the caller's event for synchronous routing.
event_plain_text :: proc(event: rawptr) -> string {
	ev := (^AK.Event)(event)
	// plain key: the workspace gate and Control chords need the typed layout.
	chars := ev->charactersIgnoringModifiers()
	if chars == nil {return ""}
	cstr := intrinsics.objc_send(cstring, (^NS.Object)(chars), "UTF8String")
	if cstr == nil {return ""}
	return string(cstr)
}

@(private)
event_first_rune :: proc(event: rawptr) -> rune {
	r, _ := utf8_decode_first(event_plain_text(event))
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
		r, ok := key_rules.command_character(event)
		if !ok {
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
	text := event_plain_text(event)
	buf: [4]u8
	if !ctrl && !alt && host.wants_command_text(s.host) {
		text = key_rules.command_text(event, text, &buf)
	}
	r, _ := utf8_decode_first(text)
	if r >= 0x20 && r != 0x7F {
		res := surface_key(s, {rune = r, ctrl = ctrl, alt = alt, shift = shift})
		return res.consumed || res.read_only
	}
	return false
}

// ---------------------------------------------------------------------------------
// Route and query hooks

@(private)
client_permit :: proc(user: rawptr, kind: ime.Message_Kind) -> bool {
	c := (^Client)(user)
	context = c.ctx
	return client_surface(c) != nil
}

@(private)
client_deliver :: proc(user: rawptr, m: ime.Message) -> ime.Delivery {
	c := (^Client)(user)
	context = c.ctx
	s := client_surface(c)
	if s == nil {
		return .Refused
	}
	if c.gate.document != nil && !c.gate.document(c.gate.user) {
		if m.kind == .Command && c.gate.action != nil {
			if command, known := ime.edit_command(ime.selector_name(m.selector)); known {
				c.gate.action(c.gate.user, command.op)
			}
		}
		return .Refused
	}
	switch m.kind {
	case .Insert:
		host.dispatch(s.host, host.Edit_Kind.Insert)
		return .Refused
	case .Mark:
		host.dispatch(s.host, host.Edit_Kind.Mark)
		return .Refused
	case .Cancel:
		surface_key(s, {special = .Escape})
	case .Command:
		client_command(s, ime.selector_name(m.selector))
	case .Unmark, .Query: // read-only: unmarking is inert
	}
	return .Handled
}

// Editing commands onto Host key/edit dispatch. Unknown selectors are inert.
@(private)
client_command :: proc(s: ^Surface, selector: string) {
	command, ok := ime.edit_command(selector)
	if !ok {
		return
	}
	shift := command.extend
	#partial switch command.op {
	case .Left:
		surface_key(s, {special = .Left, shift = shift})
	case .Right:
		surface_key(s, {special = .Right, shift = shift})
	case .Up:
		surface_key(s, {special = .Up, shift = shift})
	case .Down:
		surface_key(s, {special = .Down, shift = shift})
	case .Line_Start:
		surface_key(s, {special = .Home, shift = shift})
	case .Line_End:
		surface_key(s, {special = .End, shift = shift})
	case .Document_Start:
		surface_key(s, {special = .Up, cmd = true, shift = shift})
	case .Document_End:
		surface_key(s, {special = .Down, cmd = true, shift = shift})
	case .Delete_Backward, .Delete_Forward, .Delete_Word_Backward, .Delete_Word_Forward,
	     .Delete_To_Line_Start, .Delete_To_Line_End, .Delete_To_Paragraph_Start, .Delete_To_Paragraph_End:
		host.dispatch(s.host, host.Edit_Kind.Delete)
	case .Cancel:
		surface_key(s, {special = .Escape})
	case .Copy, .Cut, .Paste, .Select_All, .Undo, .Redo:
		client_edit(s, command.op)
	}
}

@(private)
client_edit :: proc(s: ^Surface, op: ime.Edit_Op) {
	#partial switch op {
	case .Copy:
		surface_key(s, {rune = 'c', cmd = true})
	case .Select_All:
		surface_key(s, {rune = 'a', cmd = true})
	case .Cut:
		host.dispatch(s.host, host.Edit_Kind.Cut)
	case .Paste:
		host.dispatch(s.host, host.Edit_Kind.Paste)
	case .Undo:
		host.dispatch(s.host, host.Edit_Kind.Undo)
	case .Redo:
		host.dispatch(s.host, host.Edit_Kind.Redo)
	}
}

@(private)
client_action :: proc(user: rawptr, op: ime.Edit_Op) -> bool {
	c := (^Client)(user)
	context = c.ctx
	if c.gate.action != nil {
		decision := c.gate.action(c.gate.user, op)
		if decision != .Pass {return decision == .Consumed}
	}
	if s := client_surface(c); s != nil {
		client_edit(s, op)
	}
	return true
}

@(private)
client_key :: proc(user: rawptr, event: rawptr, k: ime.Key_State) -> ime.Key_Route {
	c := (^Client)(user)
	context = c.ctx
	if c.gate.key != nil {
		switch c.gate.key(c.gate.user, client_area_key(event, k)) {
		case .Consumed: return .Consumed
		case .Blocked: return .Next_Responder
		case .Pass:
		}
	}
	s := client_surface(c)
	if s == nil || adapter_handle_key(s, event, false) {
		return .Consumed
	}
	flags := transmute(u64)(^AK.Event)(event)->modifierFlags()
	// Unknown modified app shortcuts go to the next responder once, never
	// interpretKeyEvents:. Everything else is interpreted and rejected.
	return .Next_Responder if flags & ((1 << 20) | (1 << 18) | (1 << 19)) != 0 else .Interpret
}

@(private)
client_equivalent :: proc(user: rawptr, event: rawptr, k: ime.Key_State) -> bool {
	c := (^Client)(user)
	context = c.ctx
	if c.gate.key != nil {
		decision := c.gate.key(c.gate.user, client_area_key(event, k))
		if decision != .Pass {return decision == .Consumed}
	}
	s := client_surface(c)
	return s != nil && adapter_handle_key(s, event, true)
}

@(private)
client_snapshot :: proc(user: rawptr) -> (ime.View, bool) {
	c := (^Client)(user)
	context = c.ctx
	s := client_surface(c)
	if s == nil {
		return {}, false
	}
	if c.gate.document != nil && !c.gate.document(c.gate.user) {return {}, false}
	body, tok := host.text(s.host)
	snap, sok := host.snapshot(s.host)
	if !tok || !sok {
		return {}, false
	}
	a, b := int(snap.selection.anchor), int(snap.selection.head)
	return ime.View{text = body, sel_lo = min(a, b), sel_hi = max(a, b)}, true
}

// AppKit conversion can detach the view or replace its published layout.
// Check the binding before dereferencing the previous Surface again.
@(private)
client_geometry_current :: proc(c: ^Client, s: ^Surface, stamp: host.Stamp) -> bool {
	if client_surface(c) != s || !s.has_stamp || s.stamp != stamp {
		return false
	}
	_, current := host.frame(s.host, stamp)
	return current
}

@(private)
client_caret :: proc(user: rawptr, v: ime.View, lo, hi: int) -> (rect: ime.Rect, actual_hi: int, ok: bool) {
	c := (^Client)(user)
	context = c.ctx
	s := client_surface(c)
	want, wok := ime.bytes_to_range(v.text, lo, hi)
	if s == nil || !wok {
		return {}, 0, false
	}
	stamp := s.stamp
	x0, y0, x1, y1, actual, bok := surface_bounds16(s, {location = u64(want.location), length = u64(want.length)})
	if !bok {
		return {}, 0, false
	}
	_, end, eok := ime.range_to_bytes(v.text, {uint(actual.location), uint(actual.length)})
	screen, sok := ime.view_to_screen(c.view, {x0 + c.origin.x, y0 + c.origin.y, x1 - x0, y1 - y0})
	if !eok || !sok || !client_geometry_current(c, s, stamp) {
		return {}, 0, false
	}
	return screen, min(end, hi), true
}

@(private)
client_hit :: proc(user: rawptr, v: ime.View, p: ime.Point) -> (offset: int, ok: bool) {
	c := (^Client)(user)
	context = c.ctx
	s := client_surface(c)
	if s == nil {
		return 0, false
	}
	stamp := s.stamp
	local, lok := ime.screen_to_view(c.view, p)
	if !lok || !client_geometry_current(c, s, stamp) {
		return 0, false
	}
	idx, iok := surface_character_index16(s, local.x - c.origin.x, local.y - c.origin.y)
	if !iok {
		return 0, false
	}
	lo, _, rok := ime.range_to_bytes(v.text, {uint(idx), 0})
	return lo, rok
}

// The last use of the client in a callback.
@(private)
client_settled :: proc(user: rawptr) {
	c := (^Client)(user)
	context = c.ctx
	if c.pending {
		client_detach(c)
	}
}

@(private)
Client_Decision :: enum u8 {Pass, Consumed, Blocked}

@(private)
Client_Gate :: struct {
	user: rawptr, // lifetime: the Viewer owns this callback context until detach
	key: proc(user: rawptr, key: Area_Key) -> Client_Decision,
	action: proc(user: rawptr, op: ime.Edit_Op) -> Client_Decision,
	document: proc(user: rawptr) -> bool,
}

@(private)
client_area_key :: proc(event: rawptr, k: ime.Key_State) -> Area_Key {
	return {k.key_code, event_first_rune(event) if event != nil else 0,
	        win.modifiers_from_flags(k.flags), k.is_repeat}
}
