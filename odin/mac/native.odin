#+build darwin
package main

// AppKit text-client glue. The view class is created by Gekko window (Text_Client mode)
// and prepared by `install_class`, which runs on the fresh unregistered pair:
//
//   1. ime.install adds the NSTextInputClient adapter, keyDown:, cancelOperation: and
//      acceptsFirstResponder.
//   2. The IMPs of doCommandBySelector:, cancelOperation:, insertText:replacementRange:,
//      setMarkedText:selectedRange:replacementRange: and unmarkText are replaced by typed
//      wrappers; the originals are saved. Each wrapper opens a sync transaction, calls the
//      saved original, closes the transaction and then runs any queued editor command.
//   3. performKeyEquivalent: (Command shortcuts, falling back to the superclass) and the
//      responder actions copy:, cut:, paste:, selectAll:, undo:, redo: and save: are added.
//
// The saved IMPs are process-wide because the class is created once per process.

import "base:intrinsics"
import ObjC "core:sys/darwin/ObjectiveC"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import "../editor"
import ime "../../vendor/gekko/ime"
import window "../../vendor/gekko/window"
import msync "sync"

Imp_Do_Command :: #type proc "c" (self: rawptr, sel: NS.SEL, command: NS.SEL)
Imp_Cancel :: #type proc "c" (self: rawptr, sel: NS.SEL, sender: rawptr)
Imp_Insert :: #type proc "c" (self: rawptr, sel: NS.SEL, str: rawptr, repl: NS._NSRange)
Imp_Mark :: #type proc "c" (self: rawptr, sel: NS.SEL, str: rawptr, selected: NS._NSRange, repl: NS._NSRange)
Imp_Unmark :: #type proc "c" (self: rawptr, sel: NS.SEL)
Imp_Key_Equiv :: #type proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) -> bool
Imp_Key_Down :: #type proc "c" (self: rawptr, sel: NS.SEL, event: rawptr)

Saved :: struct {
	key_down:   Imp_Key_Down, // Gekko's keyDown:, called at most once per accepted delivery
	do_command: Imp_Do_Command,
	cancel:     Imp_Cancel,
	insert:     Imp_Insert,
	mark:       Imp_Mark,
	unmark:     Imp_Unmark,
	super_cls:  NS.Class,
	ready:      bool,
}
saved: Saved // process lifetime; written only inside install_class

selector_text :: proc(sel: rawptr) -> string {
	if sel == nil {
		return ""
	}
	return string(ObjC.sel_getName(NS.SEL(sel)))
}

// Host behind a view instance, or nil when the view has no text session.
host_of :: proc "contextless" (self: rawptr) -> (h: ^Host, s: ^msync.Sync) {
	sess := ime.bound_session(self)
	if sess == nil || sess.user == nil {
		return nil, nil
	}
	s = (^msync.Sync)(sess.user)
	if s.owner == nil {
		return nil, nil
	}
	return (^Host)(s.owner), s
}

// ---- wrappers ----------------------------------------------------------------------------

// Whether native text may change the document right now. Always true with Vim off. With
// Vim on: the window is active, the scene focus is on the editor, the session is alive and
// the live controller allows text input. Rechecked on every text callback.
text_permitted :: proc(h: ^Host, s: ^msync.Sync) -> bool {
	if !editor.engine_vim_enabled(&h.eng) {
		return true
	}
	return h.active && h.view.adapter.focused && !s.dead && !h.failed && editor.engine_allows_text_input(&h.eng)
}

// keyDown: with the Vim route in front of Gekko. Disabled Vim (or an unbound view) forwards
// to the saved Gekko implementation exactly as before.
wrap_key_down :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) {
	h, s := host_of(self)
	if h == nil {
		if saved.key_down != nil {
			saved.key_down(self, sel, event)
		}
		return
	}
	context = h.ctx
	host_key_down(h, s, self, sel, event)
}

// One delivery in both editor modes. The outer guard covers the Hop route and, with Vim on,
// the Vim route; a recursive keyDown: is inert. Hop decides first, from live facts, so a
// Hop-owned key never reaches Gekko, Vim or a command. With Vim off the ordinary path is the
// saved Gekko keyDown:, exactly as before.
host_key_down :: proc(h: ^Host, s: ^msync.Sync, self: rawptr, sel: NS.SEL, event: rawptr) {
	if h.in_key {
		return // recursive delivery, even when the outer route bypassed Gekko
	}
	h.in_key = true
	if hop_route_event(h, s, event, false) == .Pass {
		if editor.engine_vim_enabled(&h.eng) {
			vim_key_down_inner(h, s, self, sel, event)
		} else if saved.key_down != nil {
			saved.key_down(self, sel, event)
		}
	}
	h.in_key = false
	delivery_unwind(h)
}

after_native :: proc(h: ^Host, s: ^msync.Sync) {
	if !msync.end_native(s) {
		// end_native already repaired or killed the session; a dead session is fatal.
		if s.dead {
			fail(h, "the text client session died")
		}
	}
	flush_pending(h)
}

wrap_do_command :: proc "c" (self: rawptr, sel: NS.SEL, command: NS.SEL) {
	h, s := host_of(self)
	if h == nil {
		if saved.do_command != nil {
			saved.do_command(self, sel, command)
		}
		return
	}
	context = h.ctx
	if !hop_text_gate(h) {
		return // an unsupported selector during Hop cancels it and is consumed
	}
	if msync.begin_native(s, .Command) != .None {
		return
	}
	saved.do_command(self, sel, command)
	after_native(h, s)
}

wrap_cancel :: proc "c" (self: rawptr, sel: NS.SEL, sender: rawptr) {
	h, s := host_of(self)
	if h == nil {
		if saved.cancel != nil {
			saved.cancel(self, sel, sender)
		}
		return
	}
	context = h.ctx
	if !hop_text_gate(h) {
		return // cancelOperation: during Hop is a cancellation of Hop only
	}
	if msync.begin_native(s, .Cancel) != .None {
		return
	}
	saved.cancel(self, sel, sender)
	after_native(h, s)
}

wrap_insert :: proc "c" (self: rawptr, sel: NS.SEL, str: rawptr, repl: NS._NSRange) {
	h, s := host_of(self)
	if h == nil {
		if saved.insert != nil {
			saved.insert(self, sel, str, repl)
		}
		return
	}
	context = h.ctx
	if !hop_text_gate(h) {
		return // unsolicited commit while Hop owns input: no bytes applied, nothing queued
	}
	if !text_permitted(h, s) {
		h.vim_blocked += 1 // stale, late or unsolicited commit while the controller forbids text
		return
	}
	if msync.begin_native(s, .Commit, ime.Range{uint(repl.location), uint(repl.length)}) != .None {
		return
	}
	saved.insert(self, sel, str, repl)
	after_native(h, s)
}

wrap_mark :: proc "c" (self: rawptr, sel: NS.SEL, str: rawptr, selected: NS._NSRange, repl: NS._NSRange) {
	h, s := host_of(self)
	if h == nil {
		if saved.mark != nil {
			saved.mark(self, sel, str, selected, repl)
		}
		return
	}
	context = h.ctx
	if !hop_text_gate(h) {
		return // an unsolicited mark while Hop owns input
	}
	if !text_permitted(h, s) {
		h.vim_blocked += 1 // a mark while the controller forbids text
		return
	}
	if msync.begin_native(s, .Mark, ime.Range{uint(repl.location), uint(repl.length)}) != .None {
		return
	}
	saved.mark(self, sel, str, selected, repl)
	after_native(h, s)
}

wrap_unmark :: proc "c" (self: rawptr, sel: NS.SEL) {
	h, s := host_of(self)
	if h == nil {
		if saved.unmark != nil {
			saved.unmark(self, sel)
		}
		return
	}
	context = h.ctx
	if !hop_text_gate(h) {
		return
	}
	if msync.begin_native(s, .Unmark) != .None {
		return
	}
	saved.unmark(self, sel)
	after_native(h, s)
}

// ---- Command shortcuts and responder actions --------------------------------------------------

// Command-key mapping of one event: the request (cmd .None when the combination is not
// ours) and whether it is an auto-repeat. Shared by performKeyEquivalent: and by the
// Shortcut route of keyDown:, so both use one mapping.
shortcut_request :: proc(event: rawptr) -> (req: Cmd_Req, repeat: bool) {
	if event == nil {
		return
	}
	flags := intrinsics.objc_send(u64, (^NS.Object)(event), "modifierFlags")
	mods := window.modifiers_from_flags(flags)
	if .Command in mods && mods - {.Command, .Shift, .Caps_Lock, .Function, .Numeric_Pad} == {} {
		chars := intrinsics.objc_send(^NS.String, (^NS.Object)(event), "charactersIgnoringModifiers")
		if chars != nil {
			// Checked, explicit-length conversion; a failure is not a shortcut (the Hop route
			// has already consumed such a Command event before this mapping runs).
			if b, err := ime.ns_to_utf8(chars, context.allocator); err == .None {
				defer delete(b, context.allocator)
				req = req_of_shortcut(string(b), .Shift in mods)
				if req.cmd != .None {
					repeat = intrinsics.objc_send(bool, (^NS.Object)(event), "isARepeat")
				}
			}
		}
	}
	return
}

// A command equivalent runs only for a live host that is not inside another delivery. With Vim
// on it also needs window activity and editor focus (an unfocused editor, e.g. after a gutter
// click, hands the equivalent back to the superclass). Otherwise it falls through to super.
key_equivalent_allowed :: proc(h: ^Host, s: ^msync.Sync) -> bool {
	if h.failed || s.dead || h.in_key || h.in_command || s.in_native || s.in_hook {
		return false
	}
	if editor.engine_vim_enabled(&h.eng) {
		return h.active && h.view.adapter.focused
	}
	return true
}

key_equivalent :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) -> bool {
	h, s := host_of(self)
	if h != nil && event != nil {
		context = h.ctx
		// Hop chords are matched first (the Command mapping excludes Control) and consumed
		// even when the start is refused. Another Command key cancels an active session and
		// then takes the ordinary path below once.
		if hop_route_event(h, s, event, true) == .Consumed {
			return true
		}
		req, repeat := shortcut_request(event)
		if req.cmd != .None && key_equivalent_allowed(h, s) {
			if !(repeat && req.cmd == .Save) { // a held S never saves twice
				run_command(h, req)
			}
			return true
		}
	}
	// Anything else belongs to the superclass (menus, system shortcuts).
	if saved.super_cls != nil {
		m := ObjC.class_getInstanceMethod(saved.super_cls, sel)
		if m != nil {
			imp := Imp_Key_Equiv(ObjC.method_getImplementation(m))
			return imp(self, sel, event)
		}
	}
	return false
}

action :: proc(self: rawptr, cmd: Command) {
	h, _ := host_of(self)
	if h == nil {
		return
	}
	run_command(h, Cmd_Req{cmd, false})
}

act_copy :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if h, _ := host_of(self); h != nil {
		context = h.ctx
		action(self, .Copy)
	}
}
act_cut :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if h, _ := host_of(self); h != nil {
		context = h.ctx
		action(self, .Cut)
	}
}
act_paste :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if h, _ := host_of(self); h != nil {
		context = h.ctx
		action(self, .Paste)
	}
}
act_select_all :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if h, _ := host_of(self); h != nil {
		context = h.ctx
		action(self, .Select_All)
	}
}
act_undo :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if h, _ := host_of(self); h != nil {
		context = h.ctx
		action(self, .Undo)
	}
}
act_redo :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if h, _ := host_of(self); h != nil {
		context = h.ctx
		action(self, .Redo)
	}
}
act_save :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if h, _ := host_of(self); h != nil {
		context = h.ctx
		action(self, .Save)
	}
}

// Replaces the installed implementation of `name` and returns the original.
swap_imp :: proc(cls: NS.Class, name: cstring, imp: rawptr) -> (orig: rawptr, ok: bool) {
	m := ObjC.class_getInstanceMethod(cls, ObjC.sel_registerName(name))
	if m == nil {
		return nil, false
	}
	orig = rawptr(ObjC.method_setImplementation(m, auto_cast imp))
	return orig, orig != nil
}

// window.Config.installer for the Text_Client key mode.
install_class :: proc(cls: NS.Class) -> bool {
	if ime.install(cls) != .None {
		return false
	}
	ok := true
	o: rawptr
	saved = {}
	// The complete set is collected locally and published only after every swap succeeded,
	// so a failed install never leaves a half-populated table behind. The wrappers are
	// installed on the fresh pair only; superclasses are never touched.
	loc: Saved
	loc.super_cls = ObjC.class_getSuperclass(cls)
	if o, ok = swap_imp(cls, "keyDown:", auto_cast wrap_key_down); !ok {return false}
	loc.key_down = Imp_Key_Down(o)
	if o, ok = swap_imp(cls, "doCommandBySelector:", auto_cast wrap_do_command); !ok {return false}
	loc.do_command = Imp_Do_Command(o)
	if o, ok = swap_imp(cls, "cancelOperation:", auto_cast wrap_cancel); !ok {return false}
	loc.cancel = Imp_Cancel(o)
	if o, ok = swap_imp(cls, "insertText:replacementRange:", auto_cast wrap_insert); !ok {return false}
	loc.insert = Imp_Insert(o)
	if o, ok = swap_imp(cls, "setMarkedText:selectedRange:replacementRange:", auto_cast wrap_mark); !ok {return false}
	loc.mark = Imp_Mark(o)
	if o, ok = swap_imp(cls, "unmarkText", auto_cast wrap_unmark); !ok {return false}
	loc.unmark = Imp_Unmark(o)
	// The wrappers are live from the first swap on, so the table must already be visible
	// when a message arrives; nothing can arrive before registration, which happens after
	// this installer returns.
	saved = loc
	add :: proc(cls: NS.Class, name: cstring, imp: rawptr, types: cstring) -> bool {
		return bool(ObjC.class_addMethod(cls, ObjC.sel_registerName(name), auto_cast imp, types))
	}
	ok = add(cls, "performKeyEquivalent:", auto_cast key_equivalent, "B@:@")
	ok = add(cls, "copy:", auto_cast act_copy, "v@:@") && ok
	ok = add(cls, "cut:", auto_cast act_cut, "v@:@") && ok
	ok = add(cls, "paste:", auto_cast act_paste, "v@:@") && ok
	ok = add(cls, "selectAll:", auto_cast act_select_all, "v@:@") && ok
	ok = add(cls, "undo:", auto_cast act_undo, "v@:@") && ok
	ok = add(cls, "redo:", auto_cast act_redo, "v@:@") && ok
	ok = add(cls, "save:", auto_cast act_save, "v@:@") && ok
	if !ok {
		saved = {} // a failed pair is discarded by the caller; publish nothing
		return false
	}
	saved.ready = true
	return true
}

// ---- pasteboard ----------------------------------------------------------------------------

PASTEBOARD_TYPE :: "public.utf8-plain-text"

general_pasteboard :: proc() -> ^NS.Object {
	return (^NS.Object)(AK.Pasteboard.generalPasteboard())
}

pasteboard_write :: proc(h: ^Host, s: string) -> bool {
	NS.scoped_autoreleasepool()
	pb := general_pasteboard()
	if pb == nil {
		return false
	}
	str := ns_string(s)
	typ := ns_string(PASTEBOARD_TYPE)
	defer {
		ns_release(str)
		ns_release(typ)
	}
	if str == nil || typ == nil {
		return false
	}
	intrinsics.objc_send(NS.Integer, pb, "clearContents")
	return intrinsics.objc_send(bool, pb, "setString:forType:", str, typ)
}

pasteboard_read :: proc(h: ^Host) -> (data: []u8, ok: bool) {
	NS.scoped_autoreleasepool()
	pb := general_pasteboard()
	if pb == nil {
		return nil, false
	}
	typ := ns_string(PASTEBOARD_TYPE)
	defer ns_release(typ)
	if typ == nil {
		return nil, false
	}
	obj := intrinsics.objc_send(^NS.Object, pb, "stringForType:", typ)
	if obj == nil {
		return nil, false
	}
	out, err := ime.ns_to_utf8(rawptr(obj), h.allocator)
	if err != .None {
		return nil, false
	}
	return out, true
}
