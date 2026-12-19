#+build darwin
package main

// Opt-in Vim for the native editor (`emaki --vim`). The wrapper installed over Gekko's
// keyDown: (native.odin) calls vim_key_down for every key of a Vim-enabled editor. Routing
// and engine dispatch live in the importable vim_route package, shared with the Quint
// replay; this file owns only the effects the routing must not know about: AppKit event
// reads, the saved Gekko IMP, save, status, damage and blur.
//
// One owner per delivery: the route is chosen from live facts before anything runs and at
// most one of {host shortcut, Gekko keyDown:, engine key} executes. A returned Ex command is
// a continuation of the engine call, never a second route. A delivery already in progress
// (`in_key`) makes every nested keyDown: inert.

import "base:intrinsics"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import "../editor"
import "../metalview"
import ime "../../vendor/gekko/ime"
import window "../../vendor/gekko/window"
import msync "sync"
import vr "vim_route"

VIM_SEG_MAX :: 128

Key_Ctx :: struct {
	h:     ^Host,
	self:  rawptr,
	sel:   NS.SEL,
	event: rawptr,
}

// Reads the facts the router needs from an NSEvent. `ev.chars` borrows `owned`, an explicit
// length strict UTF-8 copy (never the NUL-terminated UTF8String); the caller deletes `owned`
// after the delivery. A string that fails conversion leaves `chars` empty (unmapped).
vim_read_event :: proc(event: rawptr) -> (ev: vr.Key_Event, owned: []u8) {
	if event == nil {
		return
	}
	obj := (^NS.Object)(event)
	flags := intrinsics.objc_send(u64, obj, "modifierFlags")
	mods := window.modifiers_from_flags(flags)
	ev.command = .Command in mods
	ev.control = .Control in mods
	ev.option = .Option in mods
	ev.shift = .Shift in mods
	ev.key_code = intrinsics.objc_send(u16, obj, "keyCode")
	chars := intrinsics.objc_send(^NS.String, obj, "charactersIgnoringModifiers")
	if chars != nil {
		bytes, err := ime.ns_to_utf8(chars, context.allocator)
		if err == .None {
			owned = bytes
			ev.chars = string(bytes)
		}
	}
	return
}

vim_shortcut :: proc(user: rawptr, _: vr.Key_Event) {
	c := (^Key_Ctx)(user)
	req, repeat := shortcut_request(c.event)
	if req.cmd == .None {
		return // unknown combinations stay with AppKit: never Vim, never synthesized text
	}
	if repeat && req.cmd == .Save {
		return // a held S never saves twice
	}
	run_command(c.h, req)
}

vim_gekko :: proc(user: rawptr, _: vr.Key_Event) {
	c := (^Key_Ctx)(user)
	// Exactly one interpretation by Gekko. The text callbacks it triggers are gated again
	// by text_permitted and by the busy flags of the synchronizer.
	if saved.key_down != nil {
		saved.key_down(c.self, c.sel, c.event)
	}
}

vim_finish_mark :: proc(user: rawptr) -> bool {
	c := (^Key_Ctx)(user)
	return finish_mark(c.h)
}

// Entry for every key of a Vim-enabled editor. Never reentrant.
vim_key_down :: proc(h: ^Host, s: ^msync.Sync, self: rawptr, sel: NS.SEL, event: rawptr) {
	host_key_down(h, s, self, sel, event)
}

// Runs the cleanup that a synchronous deactivation requested inside a delivery, after the
// delivery guard has been released (also on every early return).
delivery_unwind :: proc(h: ^Host) {
	if h.blur_deferred {
		h.blur_deferred = false
		if h.focus_deferred {
			h.focus_deferred = false
			focus_lost(h) // window deactivation reported synchronously inside the delivery
		} else {
			vim_blur(h) // focus loss reported synchronously inside the delivery
		}
	}
}

// Host-forced end of a live composition (blur, press): finishes it once through the
// synchronizer and, for a Vim host outside smoke, discards the input method's own marked text.
// The discard runs with the synchronizer marked busy so no callback re-enters the idle session.
vim_end_mark :: proc(h: ^Host) -> bool {
	if !msync.composing(&h.sync) {
		return true
	}
	if !finish_mark(h) {
		return false
	}
	if editor.engine_vim_enabled(&h.eng) && h.mode != .Smoke {
		ictx := AK.TextInputContext.currentInputContext()
		if ictx != nil && !h.sync.in_native && !h.sync.in_hook {
			h.sync.in_native = true
			defer h.sync.in_native = false
			intrinsics.objc_send(nil, (^NS.Object)(ictx), "discardMarkedText")
		}
	}
	return true
}

vim_key_down_inner :: proc(h: ^Host, s: ^msync.Sync, self: rawptr, sel: NS.SEL, event: rawptr) {
	ev, owned := vim_read_event(event)
	defer delete(owned)
	f := vr.Facts {
		has_event   = event != nil,
		alive       = !h.failed && !s.dead && Ups{.Attached, .Session, .View, .Sync} <= h.up,
		nested      = false, // in_key was checked by the caller
		busy        = h.in_command || s.in_native || s.in_hook,
		vim         = true,
		focused     = h.active && h.view.adapter.focused,
		command     = ev.command,
		marked      = msync.composing(s),
		allows_text = editor.engine_allows_text_input(&h.eng),
	}
	live := f.has_event && f.alive && f.focused && !f.busy && !f.command
	if live && h.have_metrics {
		err := refresh_geometry(h)
		if err != .None {
			if err != .Suspended { diag(h, "vim geometry refresh failed: %v", err); request_damage(h) }
			return
		}
	}
	if live {
		if h.status_len != 0 {
			set_status(h, "") // new input clears obsolete host feedback and refreshes the title
		}
		metalview.cancel_capture(&h.view) // a stale drag never survives a keyboard action
	}
	ctx := Key_Ctx{h, self, sel, event}
	deps := vr.Deps {
		user        = &ctx,
		shortcut    = vim_shortcut,
		gekko       = vim_gekko,
		finish_mark = vim_finish_mark,
	}
	out := vr.deliver(&h.eng, s, f, ev, deps)
	if out.route != .Engine || out.swallowed {
		if live {
			vim_refresh_status(h)
		}
		return
	}
	d := out.dispatch
	if !out.sync_ok {
		fail(h, "the text client lost synchronization after a Vim key")
		return
	}
	switch {
	case d.denied:
		set_status(h, "read-only")
	case d.err != .None:
		// The engine is unchanged. Explicit diagnostic, no fallback to another owner.
		diag(h, "vim key rejected: %v", d.err)
		set_status(h, "vim key rejected")
	case:
		if d.restored {
			reveal_after_edit(h)
		}
		switch d.ex {
		case .None:
		case .Save:
			run_command(h, Cmd_Req{.Save, false}) // existing save path; its result is feedback
		case .Format:
			set_status(h, "unsupported command: :format")
		case .Read_Only, .Unsupported:
			set_status(h, vr.dispatch_message(&d)) // no IO, no quit
		}
	}
	refresh_dirty(h)
	if d.rev_after != d.rev_before || d.sel_after != d.sel_before {
		invalidate_input_context(h)
	}
	vim_refresh_status(h)
	request_damage(h) // modal presentation (shape, prompt, pending) can change at an equal revision
}

// Rebuilds the visible modal segment from a fresh snapshot. Borrowed strings never outlive
// this call. Updates the title only when the text changed.
vim_refresh_status :: proc(h: ^Host) {
	if !editor.engine_vim_enabled(&h.eng) {
		if h.vim_seg_len != 0 {
			h.vim_seg_len = 0
			update_title(h)
		}
		return
	}
	snap, present := editor.engine_vim_snapshot(&h.eng)
	if !present {
		return
	}
	buf: [VIM_SEG_MAX]u8
	txt := vr.status_text(snap, buf[:])
	if txt == string(h.vim_seg[:h.vim_seg_len]) {
		return
	}
	copy(h.vim_seg[:], txt)
	h.vim_seg_len = len(txt)
	update_title(h)
}

// Window deactivation or scene focus loss: finish a live mark exactly once, clear the
// controller's count, prefix and operator-pending state (the prompt, visual anchor and
// Insert survive), cancel drag capture and redraw.
vim_blur :: proc(h: ^Host) {
	if h.failed || .View not_in h.up || !editor.engine_vim_enabled(&h.eng) {
		return
	}
	if h.in_key {
		h.blur_deferred = true
		return
	}
	vim_end_mark(h) // no-op when the caller already ended the mark
	editor.engine_on_blur(&h.eng)
	metalview.cancel_capture(&h.view)
	vim_refresh_status(h)
	request_damage(h)
}
