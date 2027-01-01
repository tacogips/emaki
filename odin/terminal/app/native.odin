#+build darwin
package main

// The terminal's client of Gekko's text route (ime.install_routed). Only the key
// hook recognizes a physical Return, binds the delivery to the native event and may
// mint a delivery serial. A selector, key equivalent, forwarded event or retry never
// does.

import "../../key_rules"
import hp "../../hop"
import policy "../../vim_policy"
import term ".."
import "base:intrinsics"
import "core:unicode/utf8"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import "../../../vendor/gekko/ime"
import window "../../../vendor/gekko/window"
import tv "../view"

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
	mods := window.modifiers_from_flags(flags)
	// plain key: composition and Control chords retain their established routing.
	chars := ns_to_string(intrinsics.objc_send(^NS.String, ev, "charactersIgnoringModifiers"))
	if .Control in mods {
		chars = ""
		if r, ok := key_rules.command_character(event); ok {
			bytes, width := utf8.encode_rune(r)
			chars = strings.clone(string(bytes[:width]), context.temp_allocator) or_else ""
		}
	}
	return Key_Input {
		identity = event,
		key_code = intrinsics.objc_send(u16, ev, "keyCode"),
		modifiers = mods,
		is_repeat = intrinsics.objc_send(bool, ev, "isARepeat"),
		timestamp = intrinsics.objc_send(f64, ev, "timestamp"),
		chars = chars,
		typed = ns_to_string(intrinsics.objc_send(^NS.String, ev, "characters")),
	}
}

// After an outermost delivery: resynchronize, finish a deferred detach, redraw.
host_unwind :: proc(h: ^Host) {
	if h.closing {
		if h.detach_pending && host_detach_text(h) {
			host_release_view(h) // the deferred half of host_close
		}
		return
	}
	tv.view_proj_flush(&h.view)
	host_after(h)
}

// A text callback reaches the text client only when focused, Ready, Insert, not under
// Hop and synchronized (or composing), and never while another callback is running.
text_gate :: proc(h: ^Host) -> bool {
	if h.closing || h.in_native > 0 {
		return false
	}
	if tv.view_text_permitted(&h.view) {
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
	if !h.closing && !h.closed {
		tv.view_proj_flush(&h.view) // never reset a projection over a closed session
	}
	if !h.in_key {
		host_unwind(h)
	}
}

// ---- route ----------------------------------------------------------------------------

@(private)
route := ime.Route {
	permit     = route_permit,
	deliver    = route_deliver,
	key        = route_key,
	equivalent = route_equivalent,
	action     = route_action,
	settled    = route_settled,
}

// The session's user is the host's view.
@(private)
route_host :: proc "contextless" (user: rawptr) -> ^Host {
	return (^Host)((^tv.View)(user).owner)
}

// Routes the projection's session and binds it to `view`. The projection must have
// been started.
host_attach_text :: proc(h: ^Host, view: rawptr) -> bool {
	sess := tv.view_ime_session(&h.view)
	return ime.session_set_route(sess, route) == .None && ime.attach(view, sess) == .None
}

@(private)
route_permit :: proc(user: rawptr, kind: ime.Message_Kind) -> bool {
	h := route_host(user)
	context = h.ctx
	if h.detach_pending {
		return false
	}
	switch kind {
	case .Query, .Command:
		return true // copy: and the other actions use Command; `deliver` gates commands
	case .Cancel: // Escape is a core key; only a live composition consumes cancelOperation:
		return !h.closing && h.in_native == 0 && h.view.proj.composing
	case .Insert, .Mark, .Unmark:
	}
	return text_gate(h)
}

@(private)
route_deliver :: proc(user: rawptr, m: ime.Message) -> ime.Delivery {
	h := route_host(user)
	context = h.ctx
	if m.kind == .Command && !text_gate(h) {
		return .Refused
	}
	h.in_native += 1
	sess := tv.view_ime_session(&h.view)
	delivery := ime.Delivery.Handled
	switch m.kind {
	case .Insert:
		if ime.has_marked_text(sess) && key_rules.control_text(m.text) != .Text {
			sess.last = ime.unmark(sess)
		} else {
			ime.insert_text(sess, m.text, m.replacement)
		}
	case .Mark:
		ime.mark_text(sess, m.text, m.selected, m.replacement)
	case .Unmark:
		ime.unmark(sess)
	case .Cancel:
		ime.cancel(sess)
	case .Command:
		delivery = .Session // the projection's command hook consumes newline and tab
		if ime.has_marked_text(sess) {
			name := ime.selector_name(m.selector)
			if name == "noop:" || name == "selectAll:" {
				delivery = .Handled
			} else {
				sess.last = ime.unmark(sess)
				if sess.last != .None {delivery = .Handled}
			}
		}
	case .Query:
	}
	text_done(h)
	return delivery
}

@(private)
route_key :: proc(user: rawptr, event: rawptr, _: ime.Key_State) -> ime.Key_Route {
	h := route_host(user)
	context = h.ctx
	if h.in_key || h.in_native > 0 || h.closing {
		return .Consumed // a recursive delivery is inert
	}
	h.in_key, h.key_open = true, true
	if key_rules.quit_key(event) {
		if h.win != nil {window.perform_close(h.win)}
		return .Consumed
	}
	if cmd, ok, repeat := command_of_event(event); ok {
		if !repeat {host_command(h, cmd)}
		return .Consumed
	}
	free_all(context.temp_allocator)
	key := read_key(event)
	buf: [4]u8
	owner := term.session_owner(&h.sess)
	if owner == .Hop {
		if hp.session_phase(&h.view.hop) == .Choosing {
			key.typed = key_rules.command_text(event, key.typed, &buf)
		}
	} else if owner != .Composing && !h.view.proj.composing {
		snap := term.session_vim_snapshot(&h.sess)
		if (snap.has_prompt || snap.mode != .Insert && snap.mode != .Replace) && !policy.wants_typed_text(snap) {
			key.typed = key_rules.command_text(event, key.typed, &buf)
		}
	}
	return .Interpret if host_key_input(h, key) == .Forward else .Consumed
}

@(private)
route_equivalent :: proc(user: rawptr, event: rawptr, _: ime.Key_State) -> bool {
	h := route_host(user)
	context = h.ctx
	if h.closing || h.in_key || h.in_native > 0 || h.in_command {
		return false
	}
	cmd, ok, repeat := command_of_event(event)
	if ok && !repeat {
		host_command(h, cmd)
	}
	return ok // ours, consumed even when the command was refused
}

@(private)
route_action :: proc(user: rawptr, op: ime.Edit_Op) -> bool {
	h := route_host(user)
	context = h.ctx
	cmd, ok := command_of_op(op)
	if ok {
		host_command(h, cmd)
	}
	return ok
}

// The last use of the host in a callback: it may release the view and session.
@(private)
route_settled :: proc(user: rawptr) {
	h := route_host(user)
	context = h.ctx
	if h.key_open {
		h.key_open, h.in_key = false, false
		host_unwind(h)
	} else if h.detach_pending {
		host_unwind(h)
	}
}

// ---- Command shortcuts ----------------------------------------------------------------

@(private)
command_of_op :: proc(op: ime.Edit_Op) -> (Command, bool) {
	#partial switch op {
	case .Copy:
		return .Copy, true
	case .Cut:
		return .Cut, true
	case .Paste:
		return .Paste, true
	case .Select_All:
		return .Select_All, true
	}
	return {}, false
}

command_of_event :: proc(event: rawptr) -> (cmd: Command, ok: bool, repeat: bool) {
	ev := (^NS.Object)(event)
	mods := window.modifiers_from_flags(intrinsics.objc_send(u64, ev, "modifierFlags"))
	if .Command not_in mods || .Shift in mods {
		return
	}
	r, found := key_rules.command_character(event)
	if !found {return}
	bytes, width := utf8.encode_rune(r)
	shortcut := ime.edit_shortcut(string(bytes[:width]), false, .Option in mods, .Control in mods) or_return
	cmd = command_of_op(shortcut.op) or_return
	return cmd, true, intrinsics.objc_send(bool, ev, "isARepeat")
}

// window.Config.installer for the Text_Client key mode.
install_class :: proc(cls: NS.Class) -> bool {
	return ime.install_routed(cls) == .None
}
