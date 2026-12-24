#+build darwin
package emaki_workspace_host

import "base:intrinsics"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import ime "../../vendor/gekko/ime"
import win "../../vendor/gekko/window"
import sw "../strip_window"
import re "../rich_editor"
import dec "./decision"
import "./code_ime"
import ed "../editor"
import composer "../composer"
import cn "../composer/native"

QUERY_FIXTURE :: #config(WORKSPACE_QUERY_FIXTURE, false)

// Only the supervised consumer counts calls, on its AppKit thread.
when QUERY_FIXTURE {
	query_calls: [8]int // selected, marked, has, substring, rect, index, to/from screen
}

Client_Methods :: struct {
	superclass: NS.Class,
	key: proc "c" (rawptr,NS.SEL,rawptr),
	selected, marked: proc "c" (rawptr,NS.SEL) -> NS._NSRange,
	has_mark: proc "c" (rawptr,NS.SEL) -> bool,
	substring: proc "c" (rawptr,NS.SEL,NS._NSRange,^NS._NSRange) -> rawptr,
	rect: proc "c" (rawptr,NS.SEL,NS._NSRange,^NS._NSRange) -> NS.Rect,
	index: proc "c" (rawptr,NS.SEL,NS.Point) -> NS.UInteger,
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
	if !replace(cls,"keyDown:","v@:@",auto_cast client_key,auto_cast &table.key) ||
	   !replace(cls,"acceptsFirstResponder","B@:",auto_cast client_accepts) ||
	   !replace(cls,"insertText:replacementRange:","v@:@{_NSRange=QQ}",auto_cast client_insert) ||
	   !replace(cls,"setMarkedText:selectedRange:replacementRange:","v@:@{_NSRange=QQ}{_NSRange=QQ}",auto_cast client_mark) ||
	   !replace(cls,"unmarkText","v@:",auto_cast client_unmark) ||
	   !replace(cls,"cancelOperation:","v@:@",auto_cast client_cancel) ||
	   !replace(cls,"doCommandBySelector:","v@::",auto_cast client_command) ||
	   !replace(cls,"selectedRange","{_NSRange=QQ}@:",auto_cast client_selected,auto_cast &table.selected) ||
	   !replace(cls,"markedRange","{_NSRange=QQ}@:",auto_cast client_marked,auto_cast &table.marked) ||
	   !replace(cls,"hasMarkedText","B@:",auto_cast client_has_mark,auto_cast &table.has_mark) ||
	   !replace(cls,"attributedSubstringForProposedRange:actualRange:","@@:{_NSRange=QQ}^{_NSRange=QQ}",auto_cast client_substring,auto_cast &table.substring) ||
	   !replace(cls,"firstRectForCharacterRange:actualRange:","{CGRect={CGPoint=dd}{CGSize=dd}}@:{_NSRange=QQ}^{_NSRange=QQ}",auto_cast client_rect,auto_cast &table.rect) ||
	   !replace(cls,"characterIndexForPoint:","Q@:{CGPoint=dd}",auto_cast client_index,auto_cast &table.index) ||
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

Text_Edit :: enum {Mark, Insert, Unmark, Cancel, Command}

client_edit :: proc(self: rawptr, sel: NS.SEL, payload: rawptr, op: Text_Edit, rel, repl: ime.Range) {
	w := client_scope(self)
	if w == nil {return}
	context = w.ctx
	defer client_exit(w)
	app := (^sw.App)(w.user)
	if !client_authorized(app,self,sel,payload) {return}
	b := client_owner(w,self)
	if b == nil || app.host.busy || dec.blocked(&b.ws.st) {return}
	key := b.ws.dec_keys[b.spec_index]
	outer := !b.ws.st.panes[b.spec_index].ime_pinned
	if outer {_ = dec.apply(&b.ws.st,.imeBegin,key,1,0,0)}
	if !b.ws.st.panes[b.spec_index].ime_pinned {return}
	defer if outer {record_release(b, dec.apply(&b.ws.st,.imeEnd,key,0,0,0))}
	if b.kind == .Code {
		code_client_edit(b,self,sel,payload,op,rel,repl)
		return
	}
	if b.kind == .Stream {
		stream_client_edit(b,self,sel,payload,op,rel,repl)
		return
	}
	br := &b.bridge
	err: ime.Error
	result: re.Result
	switch op {
	case .Mark, .Insert:
		// Conversion calls into the payload and can reenter.
		br.session.busy += 1
		bytes, e := ime.ns_to_utf8(payload,b.allocator)
		br.session.busy -= 1
		if e != .None {
			br.session.last = e
			if e == .Allocation || e == .Native {fail(b.ws,.Component)}
			return
		}
		defer delete(bytes,b.allocator)
		// Never deliver to a registration that lost the view during conversion.
		if b.ws.text_client.owner != b || b.ws.ime_pending_detach || !text_current(b.ws,b) ||
		   ime.bound_session(self) != &br.session {return}
		if op == .Mark {err,result = re.bridge_mark(br,string(bytes),rel,repl)} else {err,result = re.bridge_insert(br,string(bytes),repl)}
	case .Unmark: err,result = re.bridge_unmark(br)
	case .Cancel: err,result = re.bridge_cancel(br)
	case .Command:
		cancel := payload == rawptr(intrinsics.objc_find_selector("cancelOperation:"))
		handled: bool
		handled,result = re.bridge_do_command(br,payload,cancel)
		err = br.session.last
		if !handled && err == .None {
			next := intrinsics.objc_send(^NS.Object,(^NS.Object)(self),"nextResponder")
			if next != nil {intrinsics.objc_send(nil,next,"doCommandBySelector:",NS.SEL(payload))}
		}
	}
	br.session.last = err
	if err == .Allocation || err == .Native || result.err == .Allocation || result.err == .Native || result.err == .Overflow {
		fail(b.ws,.Component)
		return
	}
	lasso_yield(b)
	if result.redraw || result.changed || result.selection_changed {sw.host_damage(&app.host)}
	if result.input_changed || result.changed || result.selection_changed {text_invalidate(self)}
}

ime_range :: proc "contextless" (r: NS._NSRange) -> ime.Range {return {uint(r.location),uint(r.length)}}
ns_range :: proc "contextless" (r: ime.Range) -> NS._NSRange {return {NS.UInteger(r.location),NS.UInteger(r.length)}}

client_mark :: proc "c" (self: rawptr, sel: NS.SEL, obj: rawptr, rel,repl: NS._NSRange) {
	context = runtime.default_context()
	client_edit(self,sel,obj,.Mark,ime_range(rel),ime_range(repl))
}

client_insert :: proc "c" (self: rawptr, sel: NS.SEL, obj: rawptr, repl: NS._NSRange) {
	context = runtime.default_context()
	client_edit(self,sel,obj,.Insert,ime.MISSING,ime_range(repl))
}

client_unmark :: proc "c" (self: rawptr, sel: NS.SEL) {
	context = runtime.default_context()
	client_edit(self,sel,nil,.Unmark,ime.MISSING,ime.MISSING)
}

client_cancel :: proc "c" (self: rawptr, sel: NS.SEL, sender: rawptr) {
	context = runtime.default_context()
	client_edit(self,sel,sender,.Cancel,ime.MISSING,ime.MISSING)
}

client_command :: proc "c" (self: rawptr, sel,command: NS.SEL) {
	context = runtime.default_context()
	client_edit(self,sel,rawptr(command),.Command,ime.MISSING,ime.MISSING)
}

missing_range :: proc "contextless" () -> NS._NSRange {return {NS.UInteger(ime.NOT_FOUND),0}}

client_selected :: proc "c" (self: rawptr, sel: NS.SEL) -> NS._NSRange {
	context = runtime.default_context()
	w := client_scope(self)
	if w == nil {return missing_range()}
	context = w.ctx
	defer win.dispatch_end(w)
	b := client_owner(w,self)
	if b == nil {return missing_range()}
	when QUERY_FIXTURE {query_calls[0] += 1}
	if b.kind == .Stream {return ns_range(cn.embedded_selected(&b.stream.adapter))}
	return methods.selected(self,sel)
}

client_marked :: proc "c" (self: rawptr, sel: NS.SEL) -> NS._NSRange {
	context = runtime.default_context()
	w := client_scope(self)
	if w == nil {return missing_range()}
	context = w.ctx
	defer win.dispatch_end(w)
	b := client_owner(w,self)
	if b == nil {return missing_range()}
	when QUERY_FIXTURE {query_calls[1] += 1}
	if b.kind == .Stream {return ns_range(cn.embedded_marked(&b.stream.adapter))}
	return methods.marked(self,sel)
}

client_has_mark :: proc "c" (self: rawptr, sel: NS.SEL) -> bool {
	context = runtime.default_context()
	w := client_scope(self)
	if w == nil {return false}
	context = w.ctx
	defer win.dispatch_end(w)
	b := client_owner(w,self)
	if b == nil {return false}
	when QUERY_FIXTURE {query_calls[2] += 1}
	if b.kind == .Stream {return composer.controller_marked(&b.stream.controller)}
	return methods.has_mark(self,sel)
}

client_substring :: proc "c" (self: rawptr, sel: NS.SEL, r: NS._NSRange, actual: ^NS._NSRange) -> rawptr {
	context = runtime.default_context()
	if actual != nil {actual^ = missing_range()}
	w := client_scope(self)
	if w == nil {return nil}
	context = w.ctx
	defer win.dispatch_end(w)
	b := client_owner(w,self)
	if b == nil {return nil}
	when QUERY_FIXTURE {query_calls[3] += 1}
	if b.kind == .Stream {
		value, ok := cn.embedded_substring(&b.stream.adapter,ime_range(r))
		if !ok {return nil}
		result := stream_attributed(value)
		if result != nil && actual != nil {actual^ = r}
		return result
	}
	return methods.substring(self,sel,r,actual)
}

client_rect :: proc "c" (self: rawptr, sel: NS.SEL, r: NS._NSRange, actual: ^NS._NSRange) -> NS.Rect {
	context = runtime.default_context()
	if actual != nil {actual^ = missing_range()}
	w := client_scope(self)
	if w == nil {return {}}
	context = w.ctx
	defer win.dispatch_end(w)
	b := client_owner(w,self)
	if b == nil {return {}}
	when QUERY_FIXTURE {query_calls[4] += 1}
	if b.kind == .Stream {
		screen, at := stream_first_rect(b,ime_range(r))
		if actual != nil {actual^ = ns_range(at)}
		return {{NS.Float(screen.x),NS.Float(screen.y)},{NS.Float(screen.w),NS.Float(screen.h)}}
	}
	return methods.rect(self,sel,r,actual)
}

client_index :: proc "c" (self: rawptr, sel: NS.SEL, p: NS.Point) -> NS.UInteger {
	context = runtime.default_context()
	w := client_scope(self)
	if w == nil {return NS.UInteger(ime.NOT_FOUND)}
	context = w.ctx
	defer win.dispatch_end(w)
	b := client_owner(w,self)
	if b == nil {return NS.UInteger(ime.NOT_FOUND)}
	when QUERY_FIXTURE {query_calls[5] += 1}
	if b.kind == .Stream {
		at, ok := stream_character_index(b,{f64(p.x),f64(p.y)})
		return NS.UInteger(at if ok else ime.NOT_FOUND)
	}
	return methods.index(self,sel,p)
}

client_shortcut :: proc(app: ^sw.App, obj: ^NS.Object) -> bool {
	ws := (^Workspace)(app.cfg.user)
	if composing(ws) || ws.closed || ws.failed || app.host.busy {return false}
	key := win.Key{kind=.Down,key_code=intrinsics.objc_send(u16,obj,"keyCode"),
	               modifiers=win.modifiers_from_flags(intrinsics.objc_send(u64,obj,"modifierFlags")),
	               is_repeat=intrinsics.objc_send(bool,obj,"isARepeat")}
	if .Command not_in key.modifiers {return false}
	now := sw.now_ms(app)
	if focus_digit(key) > 0 {return focus_command(ws,key,now)}
	letter := sw.layout_shortcut(intrinsics.objc_send(^NS.String,obj,"charactersIgnoringModifiers"))
	return sw.host_key(&app.host,{code=key.key_code,mods=sw.mods_of_window(key.modifiers),
	                              is_repeat=key.is_repeat,shortcut=letter},now)
}

client_equivalent :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) -> bool {
	context = runtime.default_context()
	w := client_scope(self)
	if w == nil {return false}
	context = w.ctx
	defer client_exit(w)
	app := (^sw.App)(w.user)
	if event == nil || !client_authorized(app,self,sel,event) {return false}
	if client_shortcut(app,(^NS.Object)(event)) {return true}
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
	defer client_exit(w)
	app := (^sw.App)(w.user)
	if event == nil || !client_authorized(app,self,sel,event) || app.host.busy {return}
	obj := (^NS.Object)(event)
	mods := win.modifiers_from_flags(intrinsics.objc_send(u64,obj,"modifierFlags"))
	b := client_owner(w,self)
	// Losing permission rolls a Code composition back before ordinary routing.
	if b != nil && b.kind == .Code && code_composing(b) && !ed.engine_allows_text_input(&b.eng) {
		if !code_rollback(b) {return}
	}
	if b != nil && composing(b.ws) {
		interpret_key(b,self,sel,event)
		return
	}
	if .Command not_in mods {
		k := sw.Key_In{code=intrinsics.objc_send(u16,obj,"keyCode"),mods=sw.mods_of_window(mods),
		               is_repeat=intrinsics.objc_send(bool,obj,"isARepeat")}
		if .Control in k.mods {
			k.shortcut = sw.layout_shortcut(intrinsics.objc_send(^NS.String,obj,"charactersIgnoringModifiers"),true)
		}
		chars := false
		if b == nil {
			ws := (^Workspace)(app.cfg.user)
			focused := box_of_key(ws,dec.focus(&ws.st))
			// A stale native binding never falls back to direct typing.
			if focused != nil && (focused.kind == .Rich || (focused.kind == .Code || focused.kind == .Stream) && focused.session_attached) {return}
			chars = true
		} else if b.kind == .Code {
			chars = code_wants_chars(b)
		}
		if chars {k.text = sw.event_chars(auto_cast event)}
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
