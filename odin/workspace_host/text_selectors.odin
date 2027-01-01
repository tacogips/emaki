#+build darwin
package emaki_workspace_host

import "../key_rules"
import "base:intrinsics"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import ime "../../vendor/gekko/ime"
import win "../../vendor/gekko/window"
import sw "../strip_window"
import dec "./decision"
import "./code_ime"
import ed "../editor"
import cn "../composer/native"
import re "../rich_editor"

QUERY_FIXTURE :: #config(WORKSPACE_QUERY_FIXTURE, false)

// Only the supervised consumer counts calls, on its AppKit thread.
when QUERY_FIXTURE {
	query_calls: [3]int // admitted queries, to screen, from screen
}

Client_Methods :: struct {
	superclass: NS.Class,
	key: proc "c" (rawptr,NS.SEL,rawptr),
}

@(private = "file")
methods: Client_Methods

install_text_client :: proc(cls: NS.Class) -> bool {
	if !sw.install_extra_input(cls) || ime.install(cls) != .None {return false}
	table := Client_Methods{superclass=ObjC.class_getSuperclass(cls)}
	replace :: proc(cls: NS.Class, name, abi: cstring, impl: rawptr, saved: ^rawptr = nil) -> bool {
		sel := ObjC.sel_registerName(name)
		m := ObjC.class_getInstanceMethod(cls,sel)
		if m == nil || m == ObjC.class_getInstanceMethod(ObjC.class_getSuperclass(cls),sel) {return false}
		encoding := ObjC.method_getTypeEncoding(m)
		if encoding == nil || string(encoding) != string(abi) {return false}
		old := rawptr(ObjC.method_setImplementation(m, auto_cast impl))
		if old == nil || rawptr(ObjC.method_getImplementation(m)) != impl {return false}
		if saved != nil {saved^ = old}
		return true
	}
	for name in ([11]cstring{"mouseDown:","mouseDragged:","mouseUp:","mouseMoved:",
			"rightMouseDown:","rightMouseDragged:","rightMouseUp:",
			"otherMouseDown:","otherMouseDragged:","otherMouseUp:","magnifyWithEvent:"}) {
		if !replace(cls,name,"v@:@",auto_cast pointer_selector) {return false}
	}
	// Text messages stay on Gekko's methods; each pane's route admits them.
	if !replace(cls,"keyDown:","v@:@",auto_cast client_key,auto_cast &table.key) ||
	   !replace(cls,"acceptsFirstResponder","B@:",auto_cast client_accepts) ||
	   !ObjC.class_addMethod(cls,ObjC.sel_registerName("performKeyEquivalent:"),auto_cast client_equivalent,"B@:@") {return false}
	methods = table
	return true
}

// Gekko binds this view's Window before invoking the strip's init hook.
// No session is required for first responder status outside Rich.
client_accepts :: proc "c" (self: rawptr, _: NS.SEL) -> bool {
	w := win.bound_window(self)
	return w != nil && w.user != nil && !w.stopped
}

client_scope :: proc(view: rawptr) -> ^win.Window {
	w := win.bound_window(view)
	if w == nil || w.user == nil {return nil}
	context = w.ctx
	if !win.dispatch_begin(w) {return nil}
	return w
}

client_owner :: proc(w: ^win.Window, view: rawptr) -> ^Pane_Box {
	app := (^sw.App)(w.user)
	ws := (^Workspace)(app.cfg.user)
	if ws == nil || ws.app != app || app.win != w || rawptr(app.native.view) != view ||
	   ws.ime_pending_detach || ws.text_client.servicing || !ws.ime_registered {return nil}
	b := ws.text_client.owner
	if !text_current(ws,b) || !b.session_attached {return nil}
	if b.kind == .Code {
		session := &b.ime.session
		if ime.bound_session(view) != session || session.busy != 0 || !b.ime.attached || b.ime.revoked {return nil}
		// Admission needs the session and committed engine to agree.
		if _,err := code_ime.sync(&b.ime); err != .None {return nil}
		return b
	}
	if b.kind == .Stream {
		session := &b.stream.adapter.session
		if ime.bound_session(view) != session || session.busy != 0 || b.stream.adapter.busy {return nil}
		return b
	}
	if ime.bound_session(view) != &b.bridge.session ||
	   b.bridge.in_delivery || b.panel.busy != 0 || b.bridge.session.busy != 0 {return nil}
	return b
}

client_authorized :: proc(app: ^sw.App, self: rawptr, sel: NS.SEL, payload: rawptr) -> bool {
	if !sw.native_unscripted(app) {return true}
	c := &(^Workspace)(app.cfg.user).text_client
	if c.test_view != self || c.test_sel != sel || c.test_payload != payload {return false}
	c.test_sel, c.test_view, c.test_payload = nil,nil,nil
	return true
}

client_exit :: proc(w: ^win.Window) {
	app := (^sw.App)(w.user)
	ws := (^Workspace)(app.cfg.user)
	if ws != nil && ws.app == app {
		service_text_client(ws)
		if !ws.closed && !ws.failed {service_ensure(ws)}
	}
	win.dispatch_end(w)
}

missing_range :: proc "contextless" () -> NS._NSRange {return {NS.UInteger(ime.NOT_FOUND),0}}

client_shortcut :: proc(app: ^sw.App, obj: ^NS.Object) -> bool {
	ws := (^Workspace)(app.cfg.user)
	key := win.Key{kind=.Down,key_code=intrinsics.objc_send(u16,obj,"keyCode"),
	               modifiers=win.modifiers_from_flags(intrinsics.objc_send(u64,obj,"modifierFlags")),
	               is_repeat=intrinsics.objc_send(bool,obj,"isARepeat")}
	if .Command not_in key.modifiers {return false}
	letter := sw.event_shortcut(obj)
	ev := sw.Key_In{code=key.key_code,mods=sw.mods_of_window(key.modifiers),is_repeat=key.is_repeat,shortcut=letter}
	if ws.closed || ws.failed || app.host.busy || dec.blocked(&ws.st) {
		return focus_digit(key) > 0 || marked_chord(ev)
	}
	clear_save_note(ws)
	now := sw.now_ms(app)
	if focus_digit(key) > 0 {
		focus_command(ws,key,now)
		return true
	}
	if composing(ws) {
		if letter == 'z' && ev.mods == {.Command} {
			if b := ws.text_client.owner; b != nil && !text_pinned(b) {
				#partial switch b.kind {
				case .Code:
					before := b.ime.projection
					_ = code_ime.undo_mark(&b.ime)
					if code_projected(b, before) {code_refresh_view(b)}
				case .Rich:
					_ = re.dispatch(&b.panel, {kind=.Key, key="z", mods={.Command}})
					_ = re.bridge_sync(&b.bridge)
					sw.host_damage(&app.host)
				case .Stream:
					cn.embedded_undo_mark(&b.stream.adapter)
					sw.host_damage(&app.host)
				}
			}
			return true
		}
		if letter != 'v' || ev.mods != {.Command} {
			if save_chord(key, ev) {return save_refused(ws)}
			return marked_chord(ev)
		}
		if !settle_mark(ws) {return true}
	}
	handled := sw.host_key(&app.host, ev, now)
	return handled || (save_chord(key, ev) && save_refused(ws))
}

// Known workspace shortcuts are consumed even while an edit cannot run.
marked_chord :: proc(ev: sw.Key_In) -> bool {
	mods := ev.mods
	if mods == {.Command, .Control} || mods == {.Command, .Control, .Shift} {
		return ev.shortcut == 'j'
	}
	if mods != {.Command} && mods != {.Command, .Shift} {return false}
	switch ev.code {
	case 36, 76, 123, 124: return true
	}
	switch ev.shortcut {
	case 'a', 'c', 'x', 'v', 'z', 's', 'h', 'j', 'k', 'l', 'r', 'f', 'o', ',', '.': return true
	}
	return false
}

client_equivalent :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) -> bool {
	context = runtime.default_context()
	w := client_scope(self)
	if w == nil {return false}
	context = w.ctx
	defer client_exit(w)
	app := (^sw.App)(w.user)
	if event == nil || !client_authorized(app,self,sel,event) {return false}
	if !key_rules.quit_key(event) && client_shortcut(app,(^NS.Object)(event)) {return true}
	m := ObjC.class_getInstanceMethod(methods.superclass,auto_cast sel)
	if m == nil {return false}
	Equivalent :: #type proc "c" (rawptr,NS.SEL,rawptr) -> bool
	return Equivalent(ObjC.method_getImplementation(m))(self,sel,event)
}

client_key :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) {
	context = runtime.default_context()
	w := client_scope(self)
	if w == nil {return}
	context = w.ctx
	closing := false
	defer if closing {win.dispatch_end(w)} else {client_exit(w)}
	app := (^sw.App)(w.user)
	if event == nil || !client_authorized(app,self,sel,event) || app.host.busy {return}
	if key_rules.quit_key(event) {
		closing = true
		win.perform_close(w)
		return
	}
	obj := (^NS.Object)(event)
	ws := (^Workspace)(app.cfg.user)
	clear_save_note(ws)
	mods := win.modifiers_from_flags(intrinsics.objc_send(u64,obj,"modifierFlags"))
	if .Command in mods && client_shortcut(app,obj) {return}
	plain_command := false
	if .Command in mods {
		if r, ok := key_rules.command_character(event); ok {plain_command = key_rules.printable(r)}
	}
	b := client_owner(w,self)
	// Losing permission rolls a Code composition back before ordinary routing.
	if b != nil && b.kind == .Code && code_composing(b) && !ed.engine_allows_text_input(&b.eng) {
		_ = code_rollback(b)
		return // the key belonged to the composition that just ended
	}
	if !plain_command && b != nil && composing(b.ws) {
		interpret_key(b,self,sel,event)
		return
	}
	if .Command not_in mods {
		k := sw.Key_In{code=intrinsics.objc_send(u16,obj,"keyCode"),mods=sw.mods_of_window(mods),
		               is_repeat=intrinsics.objc_send(bool,obj,"isARepeat")}
		if .Control in k.mods {
			k.shortcut = sw.event_shortcut(obj,true)
		}
		chars := false
		if b == nil {
			focused := box_of_key(ws,dec.focus(&ws.st))
			// A stale native binding never falls back to direct typing.
			if focused != nil && (focused.kind == .Rich || (focused.kind == .Code || focused.kind == .Stream) && focused.session_attached) {return}
			chars = true
		} else if b.kind == .Code {
			chars = code_wants_chars(b)
		} else if b.kind == .Stream {
			chars = stream_wants_chars(b)
		}
		if chars {
			k.text = sw.event_chars(auto_cast event)
			k.native_event = event
		}
		if sw.host_key(&app.host,k,sw.now_ms(app)) {return}
		// Characters offered to Hop or a modal command are not interpreted again.
		if b != nil && !chars && b == client_owner(w,self) {
			interpret_key(b,self,sel,event)
			return
		}
	}
	next := intrinsics.objc_send(^NS.Object,(^NS.Object)(self),"nextResponder")
	if next != nil {intrinsics.objc_send(nil,next,"keyDown:",event)}
}

// Keep the registration borrowed for the entire synchronous AppKit call,
// including nested edit callbacks and a possible focus change.
interpret_key :: proc(b: ^Pane_Box, self: rawptr, sel: NS.SEL, event: rawptr) {
	s := &b.ws.st
	key := b.ws.dec_keys[b.spec_index]
	if dec.blocked(s) || text_pinned(b) {return}
	_ = dec.apply(s,.imeBegin,key,1,0,0)
	if !s.panes[b.spec_index].ime_pinned {return}
	defer record_release(b, dec.apply(s,.imeEnd,key,0,0,0))
	methods.key(self,sel,event)
}
