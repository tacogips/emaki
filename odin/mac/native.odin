#+build darwin
package main

// Host side of Gekko's routed text client. The view class is created by Gekko window
// (Text_Client mode) and prepared by `install_class`: Gekko installs NSTextInputClient,
// the keyboard methods, performKeyEquivalent: and the responder actions, and `save:` is
// added here. The route below decides what each message may do; the editing engine, Vim,
// Hop and the command rules stay in this package.
//
// Every text message goes through one synchronizer transaction. A command selector is
// run directly, outside any transaction.

import "../key_rules"
import "base:intrinsics"
import ObjC "core:sys/darwin/ObjectiveC"
import pb "../../vendor/gekko/pasteboard"
import NS "core:sys/darwin/Foundation"
import "../editor"
import "../document"
import "core:unicode/utf8"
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

// Routes the text session and starts it. The caller binds it to the view with ime.attach.
host_start_text :: proc(h: ^Host) -> ime.Error {
	hooks := ime.Hooks {
		caret = host_caret_hook,
		hit   = host_hit_hook,
	}
	if err := msync.start(&h.sync, hooks); err != .None {
		return err
	}
	return ime.session_set_route(&h.sess, text_route)
}

// ---- route -------------------------------------------------------------------------------

// Input belongs to the active editor or to the marked document held through key loss.
// Vim also requires the live controller to permit text input.
text_permitted :: proc(h: ^Host, s: ^msync.Sync) -> bool {
	held := h.mark_held && msync.composing(s)
	if !editor.engine_vim_enabled(&h.eng) {return h.active || held}
	return (held || h.active && h.view.adapter.focused) && !s.dead && !h.failed && editor.engine_allows_text_input(&h.eng)
}

@(private = "file")
text_route := ime.Route {
	permit     = route_permit,
	deliver    = route_deliver,
	key        = route_key,
	equivalent = route_equivalent,
	action     = route_action,
	settled    = route_settled,
}

// The session's user is the synchronizer.
@(private = "file")
route_host :: proc "contextless" (user: rawptr) -> (^Host, ^msync.Sync) {
	s := (^msync.Sync)(user)
	return (^Host)(s.owner), s
}

@(private = "file")
route_permit :: proc(user: rawptr, kind: ime.Message_Kind) -> bool {
	h, s := route_host(user)
	if h == nil {
		return false
	}
	context = h.ctx
	switch kind {
	case .Query, .Command:
		return true // `deliver` and run_command gate commands
	case .Insert, .Mark, .Unmark, .Cancel:
	}
	if !hop_text_gate(h) {
		return false // an unsolicited callback while Hop owns input: no bytes applied
	}
	if kind == .Insert || kind == .Mark {
		if text_permitted(h, s) {return true}
		h.vim_blocked += 1 // stale, late or unsolicited text while the controller forbids it
		return false
	}
	return h.active || h.mark_held && msync.composing(s)
}

@(private = "file")
route_deliver :: proc(user: rawptr, m: ime.Message) -> ime.Delivery {
	h, s := route_host(user)
	context = h.ctx
	switch m.kind {
	case .Insert:
		if c := key_rules.control_text(m.text); c != .Text && msync.composing(s) {
			control_over_mark(h, c)
			return .Handled
		}
		err, ok := msync.native_insert(s, m.text, m.replacement)
		note_refusal(h, err, ok)
	case .Mark:
		err, ok := msync.native_mark(s, m.text, m.selected, m.replacement)
		note_refusal(h, err, ok)
	case .Unmark:
		marked := msync.composing(s)
		err, ok := msync.native_unmark(s)
		if marked {note_refusal(h, err, ok)}
	case .Cancel:
		msync.native_command(s, m.selector, true)
	case .Command:
		// An unsupported selector during Hop cancels it and is consumed.
		if !hop_text_gate(h) || s.in_native || s.in_hook || s.dead {
			return .Refused
		}
		name := ime.selector_name(m.selector)
		req := command_of_selector(name)
		if msync.composing(s) {
			switch name {
			case "noop:": return .Handled
			}
			#partial switch req.cmd {
			case .Newline: control_over_mark(h, .Newline); return .Handled
			case .Insert_Tab: control_over_mark(h, .Tab); return .Handled
			case: if !commit_control_mark(h) {return .Handled}
			}
		}
		h.sess.last = .None if run_command(h, req, true) else .Rejected
		return .Handled
	case .Query:
	}
	if s.dead && !h.failed {
		fail(h, "the text client session died")
	}
	return .Handled
}

@(private = "file")
commit_control_mark :: proc(h: ^Host) -> bool {
	mark, active := editor.engine_composition(&h.eng)
	if !finish_mark(h) {
		note_refusal(h, h.sess.last, false)
		return false
	}
	if active {
		editor.engine_set_selection(&h.eng, document.selection_cursor(mark.to))
		return after_engine_change(h, false)
	}
	return true
}

@(private = "file")
control_over_mark :: proc(h: ^Host, c: key_rules.Control) {
	if !commit_control_mark(h) {return}
	switch c {
	case .Newline: note_refusal(h, .None, run_command(h, {.Newline, false}, true))
	case .Tab: note_refusal(h, .None, run_command(h, {.Insert_Tab, false}, true))
	case .Text, .Other:
	}
}

// Gekko reads session.last after the delivery to learn that the document refused the text.
@(private = "file")
note_refusal :: proc(h: ^Host, err: ime.Error, ok: bool) {
	if h.sess.last != .None {return}
	if err != .None {
		h.sess.last = err
	} else if !ok {
		h.sess.last = .Rejected
	}
}

// One delivery in both editor modes, from here to route_settled. Hop decides first, from
// live facts, so a Hop-owned key never reaches the input method, Vim or a command. With Vim
// on the Vim route then picks the one owner.
@(private = "file")
route_key :: proc(user: rawptr, event: rawptr, _: ime.Key_State) -> ime.Key_Route {
	h, s := route_host(user)
	if h == nil {
		return .Interpret
	}
	context = h.ctx
	if h.in_key {
		return .Consumed // recursive delivery, even when the outer route bypassed the input method
	}
	h.in_key, h.key_open = true, true
	if key_rules.quit_key(event) {
		if h.sync.in_native || h.sync.in_hook || h.sess.busy != 0 {
			h.quit_pending = true
		} else if h.win != nil {
			window.perform_close(h.win)
		}
		return .Consumed
	}
	if hop_route_event(h, s, event, false) != .Pass {
		return .Consumed
	}
	if req, repeat := shortcut_request(event); req.cmd != .None {
		if !h.failed && !s.dead && !(repeat && req.cmd == .Save) {
			run_command(h, req, true)
		}
		return .Consumed
	}
	if editor.engine_vim_enabled(&h.eng) && !vim_key_down_inner(h, s, event) {
		return .Consumed
	}
	return .Interpret
}

// The last step of a delivery: it may run a deferred blur.
@(private = "file")
route_settled :: proc(user: rawptr) {
	h, _ := route_host(user)
	if h == nil || !h.key_open {
		return
	}
	context = h.ctx
	h.key_open, h.in_key = false, false
	if !h.failed && .View in h.up {
		vim_refresh_status(h) // the input method has run since the route was chosen
	}
	delivery_unwind(h)
	if h.quit_pending {
		h.quit_pending = false
		if h.win != nil {window.perform_close(h.win)}
	}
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
		key: rune
		switch intrinsics.objc_send(u16, (^NS.Object)(event), "keyCode") {
		case 123: key = 0xf702
		case 124: key = 0xf703
		case 125: key = 0xf701
		case 126: key = 0xf700
		case:
			key, _ = key_rules.command_character(event)
		}
		bytes, width := utf8.encode_rune(key)
		req = req_of_shortcut(string(bytes[:width]), .Shift in mods)
		if req.cmd != .None {
			repeat = intrinsics.objc_send(bool, (^NS.Object)(event), "isARepeat")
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

@(private = "file")
route_equivalent :: proc(user: rawptr, event: rawptr, _: ime.Key_State) -> bool {
	h, s := route_host(user)
	if h == nil {
		return false
	}
	context = h.ctx
	if key_rules.quit_key(event) {return false}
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
	return false // anything else belongs to the superclass (menus, system shortcuts)
}

@(private = "file")
route_action :: proc(user: rawptr, op: ime.Edit_Op) -> bool {
	h, _ := route_host(user)
	if h == nil {
		return false
	}
	context = h.ctx
	cmd := Command.None
	#partial switch op {
	case .Copy:
		cmd = .Copy
	case .Cut:
		cmd = .Cut
	case .Paste:
		cmd = .Paste
	case .Select_All:
		cmd = .Select_All
	case .Undo:
		cmd = .Undo
	case .Redo:
		cmd = .Redo
	}
	run_command(h, Cmd_Req{cmd, false})
	return true
}

act_save :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr) {
	if h, _ := host_of(self); h != nil {
		context = h.ctx
		run_command(h, Cmd_Req{.Save, false})
	}
}

// window.Config.installer for the Text_Client key mode.
install_class :: proc(cls: NS.Class) -> bool {
	if ime.install_routed(cls) != .None {
		return false
	}
	return bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("save:"), auto_cast act_save, "v@:@"))
}

// ---- pasteboard ----------------------------------------------------------------------------

pasteboard_write :: proc(h: ^Host, s: string) -> bool {
	return pb.write_text(s) == .None
}

pasteboard_read :: proc(h: ^Host) -> (data: []u8, ok: bool) {
	bytes, present, err := pb.read_text(h.allocator)
	return bytes, present && err == .None
}
