#+build darwin
package stream_composer

import "base:intrinsics"
import "base:runtime"
import ed "../editor"
import re "../rich_editor"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import ime "../../vendor/gekko/ime"
import win "../../vendor/gekko/window"

@(private)
Native_Input :: struct {
	ctx: runtime.Context,
	c: Composer,
	window: ^win.Window,
	native: win.Native,
	consumed: ^NS.Object,
	err: Error,
	in_key,invalidating: bool,
	serial: u64,
}

@(private)
OWNER_IVAR :: "_emakiComposerOwner"

@(private)
SERIAL_IVAR :: "_emakiComposerSerial"

@(private)
native_slot :: proc "contextless" (view: rawptr) -> ^^Owner {
	return (^^Owner)(ivar_address(view,OWNER_IVAR))
}

@(private)
serial_slot :: proc "contextless" (view: rawptr) -> ^u64 {
	return (^u64)(ivar_address(view,SERIAL_IVAR))
}

@(private)
ivar_address :: proc "contextless" (view: rawptr,name: cstring) -> rawptr {
	if view == nil {return nil}
	cls := ObjC.object_getClass(ObjC.id(view))
	iv := ObjC.class_getInstanceVariable(cls,name)
	if iv == nil {return nil}
	off := ObjC.ivar_getOffset(iv)
	if off < 0 || uint(off)+size_of(rawptr) > uint(ObjC.class_getInstanceSize(cls)) {return nil}
	return rawptr(uintptr(view)+uintptr(off))
}

@(private)
text_session :: proc "contextless" (s: ^Owner,b: ^Bundle) -> ^ime.Session {
	if s.options.mode == .Rich {return &b.input.rich.session}
	return &b.input.text
}

attach_input :: proc(c: ^Composer,w: ^win.Window,n: win.Native) -> Error {
	s,e := access(c,true)
	if e != .None {return e}
	defer s.phase = .Idle
	if w == nil || n.window == nil || n.view == nil || s.surface == nil {return .Invalid}
	if s.host.window != nil {return .Busy}
	slot := native_slot(n.view)
	tag := serial_slot(n.view)
	if slot == nil || slot^ != nil || tag == nil || tag^ != 0 {return .Native}
	serial := u64(reserve_ticket())
	if serial == 0 {return .Overflow}
	if ime.attach(n.view,text_session(s,s.input)) != .None {return .Native}
	s.host = {ctx=context,c=c^,window=w,native=n,serial=serial}
	tag^ = serial
	slot^ = s
	return .None
}

detach_input :: proc(c: ^Composer) -> Error {
	s,e := access(c,true)
	if e != .None {return e}
	defer s.phase = .Idle
	if s.host.window == nil {return .None}
	if s.host.in_key || s.host.invalidating {return .Busy}
	view := s.host.native.view
	slot := native_slot(view)
	tag := serial_slot(view)
	if slot == nil || slot^ != s || tag == nil || tag^ != s.host.serial || ime.bound_session(view) != text_session(s,s.input) {return .Native}
	if err := ime.detach(view); err != .None {return session_error(err)}
	slot^ = nil
	tag^ = 0
	if s.host.consumed != nil {s.host.consumed->release()}
	s.host = {}
	return .None
}

// While the owner is mutating, every selector refuses access. A failed
// transcript commit restores the original session before freeing the draft.
@(private)
rebind :: proc(s: ^Owner,from,to: ^Bundle) -> Error {
	if s.host.window == nil {return .None}
	if s.host.in_key || s.host.invalidating {return .Busy}
	view := s.host.native.view
	before := text_session(s,from)
	if ime.bound_session(view) != before {return .Native}
	if err := ime.detach(view); err != .None {return session_error(err)}
	if ime.attach(view,text_session(s,to)) != .None {
		restored := ime.attach(view,before)
		assert(restored == .None)
		return .Native
	}
	return .None
}

@(private)
responder :: proc "contextless" (view: rawptr,text := true) -> ^Owner {
	slot := native_slot(view)
	tag := serial_slot(view)
	if slot == nil || slot^ == nil || tag == nil || tag^ == 0 {return nil}
	s := slot^
	h := &s.host
	if h.serial != tag^ || s.phase != .Idle || h.native.view != view || (h.err == .Allocation || h.err == .Native) ||
	   ime.bound_session(view) != text_session(s,s.input) {return nil}
	if !s.active || !bool(h.native.window->isKeyWindow()) ||
	   rawptr(h.native.window->firstResponder()) != view {return nil}
	if text && (!s.viewport.focused || s.pane != .Editor) {return nil}
	return s
}

@(private)
settle_native :: proc(s: ^Owner,r: Result) {
	// Allocation and native faults stop further selector delivery until the
	// host detaches. Recoverable errors describe only the latest operation.
	if s.host.err != .Allocation && s.host.err != .Native {s.host.err = r.err}
	if r.redraw || r.changed {
		win.request_display(s.host.window)
	}
}

input_error :: proc(c: ^Composer) -> Error {
	s,e := access(c)
	if e != .None {return e}
	return s.host.err
}

@(private)
native_delivery :: proc "contextless" (view: rawptr,op: Delivery,obj: rawptr,sel,repl: NS._NSRange) {
	s := responder(view)
	if s == nil {return}
	context = s.host.ctx
	payload: []u8
	if op == .Mark || op == .Insert {
		err: ime.Error
		payload,err = ime.ns_to_utf8(obj,s.a)
		if err != .None {
			text_session(s,s.input).last = err
			settle_native(s,{handled=true,err=session_error(err)})
			return
		}
	}
	defer delete(payload,s.a)
	r := deliver(&s.host.c,op,string(payload),{uint(sel.location),uint(sel.length)},{uint(repl.location),uint(repl.length)})
	settle_native(s,r)
}

@(private)
native_insert :: proc "c" (v: rawptr,_: NS.SEL,obj: rawptr,repl: NS._NSRange) {
	native_delivery(v,.Insert,obj,{},repl)
}

@(private)
native_mark :: proc "c" (v: rawptr,_: NS.SEL,obj: rawptr,sel,repl: NS._NSRange) {
	native_delivery(v,.Mark,obj,sel,repl)
}

@(private)
native_unmark :: proc "c" (v: rawptr,_: NS.SEL) {native_delivery(v,.Unmark,nil,{},{})}

@(private)
native_cancel :: proc "c" (v: rawptr,_: NS.SEL,_: rawptr) {native_delivery(v,.Cancel,nil,{},{})}

@(private)
native_shortcut :: proc(s: ^Owner,ev: ^NS.Object) -> bool {
	h := &s.host
	if ev == h.consumed {return true}
	mods := win.modifiers_from_flags(intrinsics.objc_send(u64,ev,"modifierFlags"))
	if .Command not_in mods {return false}
	chars := intrinsics.objc_send(^NS.String,ev,"charactersIgnoringModifiers")
	if chars == nil {return false}
	name := chars->odinString()
	mods -= {.Caps_Lock,.Numeric_Pad}
	switch name {
	case "\r","\x03": name = "enter"
	case "z","Z": if mods != {.Command} && mods != {.Command,.Shift} {return false}
	case "c","C","x","X","v","V","a","A": if mods != {.Command} {return false}
	case: return false
	}
	ev->retain()
	if h.consumed != nil {h.consumed->release()}
	h.consumed = ev
	if name == "enter" && intrinsics.objc_send(bool,ev,"isARepeat") {return true}
	settle_native(s,key(&h.c,name,mods))
	return true
}

@(private)
native_equivalent :: proc "c" (v: rawptr,sel: NS.SEL,ev: ^NS.Object) -> bool {
	if s := responder(v,false); s != nil && ev != nil {
		context = s.host.ctx
		if native_shortcut(s,ev) {return true}
	}
	return intrinsics.objc_send(bool,(^NS.Object)(v),"emakiKeyEquivalent:",ev)
}

@(private)
install_equivalent :: proc(cls: NS.Class) -> bool {
	m := ObjC.class_getInstanceMethod(cls,ObjC.sel_registerName("performKeyEquivalent:"))
	if m == nil {return false}
	if !ObjC.class_addMethod(cls,ObjC.sel_registerName("emakiKeyEquivalent:"),ObjC.method_getImplementation(m),ObjC.method_getTypeEncoding(m)) {return false}
	return bool(ObjC.class_addMethod(cls,ObjC.sel_registerName("performKeyEquivalent:"),auto_cast native_equivalent,ObjC.method_getTypeEncoding(m)))
}

@(private)
native_down :: proc "c" (v: rawptr,_: NS.SEL,ev: ^NS.Object) {
	s := responder(v,false)
	if s == nil || ev == nil || s.host.in_key {return}
	context = s.host.ctx
	if native_shortcut(s,ev) || !s.viewport.focused {return}
	// AppKit supplies no selector for the rich editor's Readline bindings.
	// Leave marked text with the input method and interpret unhandled keys as usual.
	if s.options.mode == .Rich && s.pane == .Editor && !input_blocked(s) && !read_draft(s).marked {
		mods := win.modifiers_from_flags(intrinsics.objc_send(u64,ev,"modifierFlags"))
		if .Control in mods && .Command not_in mods && .Option not_in mods {
			chars := intrinsics.objc_send(^NS.String,ev,"charactersIgnoringModifiers")
			if chars != nil {
				name := chars->odinString()
				if name == "w" || name == "W" || name == "u" || name == "U" {
					if name == "W" {name = "w"}
					if name == "U" {name = "u"}
					r := key(&s.host.c,name,mods)
					if r.handled || r.err != .None {settle_native(s,r);return}
				}
			}
		}
	}
	s.host.in_key = true
	defer s.host.in_key = false
	if s.options.mode == .Code && ed.engine_vim_enabled(&s.input.code) {
		modal_down(s,ev)
		return
	}
	intrinsics.objc_send(nil,(^NS.Object)(v),"emakiInterpret:",ev)
}

@(private)
native_action :: proc "c" (v: rawptr,sel: NS.SEL,_: rawptr) {
	s := responder(v,false)
	if s == nil {return}
	context = s.host.ctx
	mods := win.Modifiers{.Command}
	name: string
	switch sel {
	case ObjC.sel_registerName("copy:"): name = "c"
	case ObjC.sel_registerName("cut:"): name = "x"
	case ObjC.sel_registerName("paste:"): name = "v"
	case ObjC.sel_registerName("selectAll:"): name = "a"
	case ObjC.sel_registerName("undo:"): name = "z"
	case ObjC.sel_registerName("redo:"): name = "z";mods += {.Shift}
	case: return
	}
	settle_native(s,key(&s.host.c,name,mods))
}

@(private)
native_command :: proc "c" (v: rawptr,_: NS.SEL,cmd: NS.SEL) {
	s := responder(v)
	if s == nil || cmd == nil {return}
	context = s.host.ctx
	switch cmd {
	case ObjC.sel_registerName("insertNewline:"),ObjC.sel_registerName("insertLineBreak:"):
		settle_native(s,key(&s.host.c,"enter",{}))
	case ObjC.sel_registerName("cancelOperation:"):
		native_cancel(v,cmd,nil)
	case ObjC.sel_registerName("copy:"),ObjC.sel_registerName("cut:"),ObjC.sel_registerName("paste:"),ObjC.sel_registerName("selectAll:"),ObjC.sel_registerName("undo:"),ObjC.sel_registerName("redo:"):
		native_action(v,cmd,nil)
	case:
		s.phase = .Mutating
		r := edit_command(s,cmd)
		finish_input(s,r)
		settle_native(s,r)
	}
}

@(private)
edit_command :: proc(s: ^Owner,cmd: NS.SEL) -> Result {
	if s.options.mode == .Rich {
		handled,r := re.bridge_do_command(&s.input.input.rich,rawptr(cmd),false)
		return {handled=handled,changed=r.changed || r.selection_changed || r.input_changed,redraw=r.redraw,err=panel_error(r.err)}
	}
	if input_blocked(s) {return {handled=true}}
	engine := &s.input.code
	before := ed.engine_selection(engine)
	name := ime.selector_name(rawptr(cmd))
	switch name {
	case "moveLeft:","moveBackward:","moveLeftAndModifySelection:","moveBackwardAndModifySelection:":
		ed.engine_move_left(engine,name == "moveLeftAndModifySelection:" || name == "moveBackwardAndModifySelection:")
	case "moveRight:","moveForward:","moveRightAndModifySelection:","moveForwardAndModifySelection:":
		ed.engine_move_right(engine,name == "moveRightAndModifySelection:" || name == "moveForwardAndModifySelection:")
	case "moveUp:","moveUpAndModifySelection:": ed.engine_move_up(engine,name != "moveUp:")
	case "moveDown:","moveDownAndModifySelection:": ed.engine_move_down(engine,name != "moveDown:")
	case "moveToBeginningOfLine:","moveToLeftEndOfLine:": ed.engine_move_line_start(engine,false)
	case "moveToEndOfLine:","moveToRightEndOfLine:": ed.engine_move_line_end(engine,false)
	case "moveToBeginningOfLineAndModifySelection:","moveToLeftEndOfLineAndModifySelection:": ed.engine_move_line_start(engine,true)
	case "moveToEndOfLineAndModifySelection:","moveToRightEndOfLineAndModifySelection:": ed.engine_move_line_end(engine,true)
	case "deleteBackward:","deleteForward:":
		if !ed.engine_allows_text_input(engine) {return {handled=true}}
		ok: bool
		err: ed.Error
		if name == "deleteBackward:" {ok,err = ed.engine_delete_backward(engine)}
		else {ok,err = ed.engine_delete_forward(engine)}
		return resync_after(s,{handled=true,changed=ok,redraw=ok,err=code_error(err)})
	case: return {}
	}
	changed := before != ed.engine_selection(engine)
	return resync_after(s,{handled=true,changed=changed,redraw=changed})
}

@(private)
native_range :: proc "c" (v: rawptr,sel: NS.SEL) -> NS._NSRange {
	if responder(v) == nil {return {NS.UInteger(ime.NOT_FOUND),0}}
	if sel == ObjC.sel_registerName("markedRange") {
		return intrinsics.objc_send(NS._NSRange,(^NS.Object)(v),"emakiMarked")
	}
	return intrinsics.objc_send(NS._NSRange,(^NS.Object)(v),"emakiSelected")
}

@(private)
native_marked :: proc "c" (v: rawptr,_: NS.SEL) -> bool {
	return responder(v) != nil && intrinsics.objc_send(bool,(^NS.Object)(v),"emakiHasMark")
}

@(private)
native_substring :: proc "c" (v: rawptr,_: NS.SEL,r: NS._NSRange,actual: ^NS._NSRange) -> rawptr {
	if responder(v) == nil {
		if actual != nil {actual^ = {NS.UInteger(ime.NOT_FOUND),0}}
		return nil
	}
	return intrinsics.objc_send(rawptr,(^NS.Object)(v),"emakiSubstring:actual:",r,actual)
}

@(private)
native_rect :: proc "c" (v: rawptr,_: NS.SEL,r: NS._NSRange,actual: ^NS._NSRange) -> NS.Rect {
	if responder(v) == nil {
		if actual != nil {actual^ = {NS.UInteger(ime.NOT_FOUND),0}}
		return {}
	}
	return intrinsics.objc_send(NS.Rect,(^NS.Object)(v),"emakiRect:actual:",r,actual)
}

@(private)
native_index :: proc "c" (v: rawptr,_: NS.SEL,p: NS.Point) -> NS.UInteger {
	if responder(v) == nil {return NS.UInteger(ime.NOT_FOUND)}
	return intrinsics.objc_send(NS.UInteger,(^NS.Object)(v),"emakiIndex:",p)
}

install_input :: proc(cls: NS.Class) -> bool {
	if ime.install(cls) != .None || !ObjC.class_addIvar(cls,OWNER_IVAR,size_of(rawptr),3,"^v") {return false}
	if !ObjC.class_addIvar(cls,SERIAL_IVAR,size_of(u64),3,"Q") {return false}
	swap :: proc(cls: NS.Class,name: cstring,imp: rawptr,alias: cstring = nil) -> bool {
		m := ObjC.class_getInstanceMethod(cls,ObjC.sel_registerName(name))
		if m == nil {return false}
		if alias != nil && !ObjC.class_addMethod(cls,ObjC.sel_registerName(alias),ObjC.method_getImplementation(m),ObjC.method_getTypeEncoding(m)) {return false}
		return ObjC.method_setImplementation(m,auto_cast imp) != nil
	}
	for name in ([6]cstring{"copy:","cut:","paste:","selectAll:","undo:","redo:"}) {
		if !ObjC.class_addMethod(cls,ObjC.sel_registerName(name),auto_cast native_action,"v@:@") {return false}
	}
	return install_equivalent(cls) &&
	       swap(cls,"keyDown:",auto_cast native_down,"emakiInterpret:") &&
	       swap(cls,"doCommandBySelector:",auto_cast native_command) &&
	       swap(cls,"insertText:replacementRange:",auto_cast native_insert) &&
	       swap(cls,"setMarkedText:selectedRange:replacementRange:",auto_cast native_mark) &&
	       swap(cls,"unmarkText",auto_cast native_unmark) &&
	       swap(cls,"cancelOperation:",auto_cast native_cancel) &&
	       swap(cls,"selectedRange",auto_cast native_range,"emakiSelected") &&
	       swap(cls,"markedRange",auto_cast native_range,"emakiMarked") &&
	       swap(cls,"hasMarkedText",auto_cast native_marked,"emakiHasMark") &&
	       swap(cls,"attributedSubstringForProposedRange:actualRange:",auto_cast native_substring,"emakiSubstring:actual:") &&
	       swap(cls,"firstRectForCharacterRange:actualRange:",auto_cast native_rect,"emakiRect:actual:") &&
	       swap(cls,"characterIndexForPoint:",auto_cast native_index,"emakiIndex:")
}
