#+build darwin
package main

// AppKit text-client glue, following odin/mac/native.odin. The Gekko view class is
// created in Text_Client mode and prepared by `install_class` on the fresh unregistered
// pair:
//
//   1. ime.install adds the NSTextInputClient adapter, keyDown:, cancelOperation: and
//      acceptsFirstResponder.
//   2. The IMPs of keyDown:, doCommandBySelector:, cancelOperation:,
//      insertText:replacementRange:, setMarkedText:selectedRange:replacementRange: and
//      unmarkText are replaced by typed wrappers; the originals are saved.
//   3. performKeyEquivalent: (Command C/X/V/A) and the responder actions copy:, cut:,
//      paste: and selectAll: are added.
//
// Only the outer keyDown: wrapper recognizes a physical Return, binds the delivery to
// the native event and may mint a delivery serial. A selector, key equivalent,
// forwarded event or retry never does. The saved IMPs are process-wide because the
// class is created once per process.

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import ObjC "core:sys/darwin/ObjectiveC"
import NS "core:sys/darwin/Foundation"
import "../../../vendor/gekko/ime"
import window "../../../vendor/gekko/window"
import tv "../view"

Imp_Do_Command :: #type proc "c" (self: rawptr, sel: NS.SEL, command: NS.SEL)
Imp_Cancel :: #type proc "c" (self: rawptr, sel: NS.SEL, sender: rawptr)
Imp_Insert :: #type proc "c" (self: rawptr, sel: NS.SEL, str: rawptr, repl: NS._NSRange)
Imp_Mark :: #type proc "c" (self: rawptr, sel: NS.SEL, str: rawptr, selected: NS._NSRange, repl: NS._NSRange)
Imp_Unmark :: #type proc "c" (self: rawptr, sel: NS.SEL)
Imp_Key_Equiv :: #type proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) -> bool
Imp_Key_Down :: #type proc "c" (self: rawptr, sel: NS.SEL, event: rawptr)

Saved :: struct {
	key_down:   Imp_Key_Down,
	do_command: Imp_Do_Command,
	cancel:     Imp_Cancel,
	insert:     Imp_Insert,
	mark:       Imp_Mark,
	unmark:     Imp_Unmark,
	super_cls:  NS.Class,
	ready:      bool,
}
saved: Saved // process lifetime; written only inside install_class

// The host behind a view instance, or nil when the view has no text session.
host_of :: proc "contextless" (self: rawptr) -> ^Host {
	sess := ime.bound_session(self)
	if sess == nil || sess.user == nil {
		return nil
	}
	v := (^tv.View)(sess.user)
	if v.owner == nil {
		return nil
	}
	return (^Host)(v.owner)
}

ns_to_string :: proc(s: ^NS.String) -> string {
	if s == nil {
		return ""
	}
	b, err := ime.ns_to_utf8(rawptr(s), context.temp_allocator)
	if err != .None {
		return ""
	}
	return string(b)
}

read_key :: proc(event: rawptr) -> Key_Input {
	ev := (^NS.Object)(event)
	flags := intrinsics.objc_send(u64, ev, "modifierFlags")
	return Key_Input {
		identity = event,
		key_code = intrinsics.objc_send(u16, ev, "keyCode"),
		modifiers = window.modifiers_from_flags(flags),
		is_repeat = intrinsics.objc_send(bool, ev, "isARepeat"),
		timestamp = intrinsics.objc_send(f64, ev, "timestamp"),
		chars = ns_to_string(intrinsics.objc_send(^NS.String, ev, "charactersIgnoringModifiers")),
		typed = ns_to_string(intrinsics.objc_send(^NS.String, ev, "characters")),
	}
}

// After an outermost delivery: resynchronize, finish a deferred detach, redraw.
host_unwind :: proc(h: ^Host) {
	if h.in_key || h.in_command || h.in_native > 0 || h.view.proj.in_hook > 0 {
		return
	}
	if h.closing {
		if .Proj in h.up {
			tv.view_proj_cancel(&h.view)
		}
		if h.detach_pending && host_detach_text(h) {
			host_release_view(h) // the deferred half of host_close
		}
		return
	}
	if h.failed {
		return
	}
	tv.view_proj_flush(&h.view)
	host_after(h)
}

native_responder :: proc(h: ^Host) -> bool {
	if h.mode == .Smoke {return true}
	win := (^NS.Object)(h.native.window)
	return win != nil && h.native.view != nil && .Attached in h.up &&
	       intrinsics.objc_send(bool, win, "isKeyWindow") &&
	       intrinsics.objc_send(rawptr, win, "firstResponder") == rawptr(h.native.view)
}

// ---- wrappers -------------------------------------------------------------------------

wrap_key_down :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) {
	h := host_of(self)
	if h == nil {
		if saved.key_down != nil {
			saved.key_down(self, sel, event)
		}
		return
	}
	context = h.ctx
	if event == nil || h.in_key || h.in_command || h.in_native > 0 || h.closing || h.failed {
		return // a recursive delivery is inert
	}
	h.in_key = true
	defer {
		h.in_key = false
		host_unwind(h)
	}
	free_all(context.temp_allocator)
	disp := host_key_input(h, read_key(event))
	if disp == .Forward && saved.key_down != nil {
		saved.key_down(self, sel, event) // the text client interprets this event once
	}
}

// A text callback reaches the text client only when focused, Ready, Insert, not under
// Hop and synchronized (or composing), and never while another callback is running.
text_gate :: proc(h: ^Host) -> bool {
	if h.closing || h.failed || h.in_command || h.in_native > 0 {
		return false
	}
	if native_responder(h) && tv.view_text_permitted(&h.view) {
		return true
	}
	h.stats.blocked_text += 1
	return false
}

text_done :: proc(h: ^Host) {
	h.in_native -= 1
	if h.in_native > 0 {
		return
	}
	if !h.in_key && !h.in_command {
		host_unwind(h)
	}
}

wrap_do_command :: proc "c" (self: rawptr, sel: NS.SEL, command: NS.SEL) {
	h := host_of(self)
	if h == nil {
		if saved.do_command != nil {
			saved.do_command(self, sel, command)
		}
		return
	}
	context = h.ctx
	if !text_gate(h) {
		return
	}
	h.in_native += 1
	saved.do_command(self, sel, command)
	text_done(h)
}

wrap_cancel :: proc "c" (self: rawptr, sel: NS.SEL, sender: rawptr) {
	h := host_of(self)
	if h == nil {
		if saved.cancel != nil {
			saved.cancel(self, sel, sender)
		}
		return
	}
	context = h.ctx
	if h.closing || h.failed || h.in_command || h.in_native > 0 || !h.view.proj.composing {
		return // Escape is a core key; only a live composition consumes cancelOperation:
	}
	h.in_native += 1
	saved.cancel(self, sel, sender)
	text_done(h)
}

wrap_insert :: proc "c" (self: rawptr, sel: NS.SEL, str: rawptr, repl: NS._NSRange) {
	h := host_of(self)
	if h == nil {
		if saved.insert != nil {
			saved.insert(self, sel, str, repl)
		}
		return
	}
	context = h.ctx
	if !text_gate(h) {
		return
	}
	h.in_native += 1
	saved.insert(self, sel, str, repl)
	text_done(h)
}

wrap_mark :: proc "c" (self: rawptr, sel: NS.SEL, str: rawptr, selected: NS._NSRange, repl: NS._NSRange) {
	h := host_of(self)
	if h == nil {
		if saved.mark != nil {
			saved.mark(self, sel, str, selected, repl)
		}
		return
	}
	context = h.ctx
	if !text_gate(h) {
		return
	}
	h.in_native += 1
	saved.mark(self, sel, str, selected, repl)
	text_done(h)
}

wrap_unmark :: proc "c" (self: rawptr, sel: NS.SEL) {
	h := host_of(self)
	if h == nil {
		if saved.unmark != nil {
			saved.unmark(self, sel)
		}
		return
	}
	context = h.ctx
	if !text_gate(h) {
		return
	}
	h.in_native += 1
	saved.unmark(self, sel)
	text_done(h)
}

// ---- Command shortcuts and responder actions ------------------------------------------

command_of_event :: proc(event: rawptr) -> (cmd: Command, ok: bool, repeat: bool) {
	if event == nil {
		return
	}
	ev := (^NS.Object)(event)
	flags := intrinsics.objc_send(u64, ev, "modifierFlags")
	mods := window.modifiers_from_flags(flags)
	if .Command not_in mods || mods - {.Command, .Caps_Lock, .Function, .Numeric_Pad} != {} {
		return
	}
	chars := ns_to_string(intrinsics.objc_send(^NS.String, ev, "charactersIgnoringModifiers"))
	switch strings.to_lower(chars, context.temp_allocator) {
	case "c":
		cmd = .Copy
	case "x":
		cmd = .Cut
	case "v":
		cmd = .Paste
	case "a":
		cmd = .Select_All
	case:
		return
	}
	return cmd, true, intrinsics.objc_send(bool, ev, "isARepeat")
}

key_equivalent :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) -> bool {
	h := host_of(self)
	if h != nil && event != nil {
		context = h.ctx
		if !h.closing && !h.failed && !h.in_key && h.in_native == 0 && !h.in_command && native_responder(h) {
			if cmd, ok, repeat := command_of_event(event); ok {
				if !repeat {
					host_command(h, cmd)
				}
				return true // ours, consumed even when the command was refused
			}
		}
	}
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
	if h := host_of(self); h != nil {
		context = h.ctx
		if !h.closing && !h.failed && native_responder(h) {host_command(h, cmd)}
	}
}

act_copy :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	context = runtime.default_context()
	action(self, .Copy)
}
act_cut :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	context = runtime.default_context()
	action(self, .Cut)
}
act_paste :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	context = runtime.default_context()
	action(self, .Paste)
}
act_select_all :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	context = runtime.default_context()
	action(self, .Select_All)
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
	saved = loc
	add :: proc(cls: NS.Class, name: cstring, imp: rawptr, types: cstring) -> bool {
		return bool(ObjC.class_addMethod(cls, ObjC.sel_registerName(name), auto_cast imp, types))
	}
	ok = add(cls, "performKeyEquivalent:", auto_cast key_equivalent, "B@:@")
	ok = add(cls, "copy:", auto_cast act_copy, "v@:@") && ok
	ok = add(cls, "cut:", auto_cast act_cut, "v@:@") && ok
	ok = add(cls, "paste:", auto_cast act_paste, "v@:@") && ok
	ok = add(cls, "selectAll:", auto_cast act_select_all, "v@:@") && ok
	if !ok {
		saved = {} // a failed pair is discarded by the caller; publish nothing
		return false
	}
	saved.ready = true
	return true
}
