#+build darwin
package main

// Hop in the native editor. The approved odin/hop Controller is owned by the Host and
// borrows the engine, the committed metalview and its renderer. Ordering, eligibility and
// the controller transitions live in the importable hop_route package, shared with the
// Quint replay (odin/mac/hop_replay); this file owns only what that package must not know:
// AppKit event reads, the consumed-key repeat guard, window title, damage, the selection
// resynchronization and diagnostics.
//
// Shortcuts: Command-J Word, Command-Shift-J Line, Command-Control-J Char and
// Command-Control-Shift-J Char on the cursor row only. All four are matched before the
// Command mapping of commands.odin (which excludes Control) and consumed even when the
// start is refused.
//
// One owner per delivery. A Hop-owned key never reaches Gekko, Vim or a command; the first
// ordinary key after the session ends belongs to the editor again.

import "../key_rules"
import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import hop "../hop"
import "../editor"
import "../metalview"
import ime "../../vendor/gekko/ime"
import window "../../vendor/gekko/window"
import msync "sync"
import hr "hop_route"

HOP_SEG_MAX :: 64

Hop_Result :: enum u8 {
	Pass, // not Hop's
	Consumed,
	Continue, // the session was cancelled; the ordinary command handling continues
}

Hop_Stats :: struct {
	starts:  int,
	feeds:   int,
	jumps:   int,
	cancels: int,
	errors:  int,
	blocked: int, // unsolicited or reentrant text callbacks refused
	repeats: int, // auto-repeats of a consumed key swallowed
	retire_defers: int, // draws deferred so in-flight frames drain before a cache rebuild
	conv_failures: int, // checked event conversions that failed on a potential shortcut
}

// True when encoding this frame would retire cached label sprites (a scale, font or size
// change since the cache was built, or a full glyph cache) while earlier frames are still in
// flight. Retired sprites are freed only at zero outstanding frames, so the host defers the
// draw instead and lets the frames drain: retirement storage stays bounded to one rebuild.
hop_retirement_blocked :: proc(h: ^Host) -> bool {
	return hop_ready(h) && hr.retirement_blocked(&h.hop, &h.view)
}

hop_ready :: proc(h: ^Host) -> bool {
	return .Hop in h.up && .View in h.up
}

hop_active :: proc(h: ^Host) -> bool {
	return hop_ready(h) && hop.controller_active(&h.hop)
}

hop_init :: proc(h: ^Host) -> bool {
	if err := hop.controller_init(&h.hop, &h.eng, &h.view, hop.DEFAULT_KEYS, {}, h.allocator, .Rust); err != .None {
		fail(h, "hop controller init failed: %v", err)
		return false
	}
	h.up += {.Hop}
	return true
}

// Destroys the controller once (it detaches and drains the renderer queue). Called before
// the view is destroyed. On a GPU drain timeout the host memory is pinned and nothing the
// outstanding work references is released.
hop_destroy :: proc(h: ^Host) {
	if .Hop not_in h.up {
		return
	}
	if !h.leaked {
		hop.controller_destroy(&h.hop)
	}
	h.up -= {.Hop}
}

// ---- presentation ------------------------------------------------------------------------

// Rebuilds the leading title segment and the host view record. Returns whether anything a
// viewer can see changed.
hop_refresh_state :: proc(h: ^Host, force: bool) -> bool {
	changed := force
	v := hr.observe(&h.hop)
	seg := hr.prompt_text(v)
	if seg != string(h.hop_seg[:h.hop_seg_len]) {
		n := min(len(seg), len(h.hop_seg))
		copy(h.hop_seg[:n], seg[:n])
		h.hop_seg_len = n
		update_title(h)
		changed = true
	}
	if v != h.hop_view {
		changed = true
	}
	h.hop_view = v
	if changed {
		h.hop_gen += 1
	}
	return changed
}

// A presentation change outside draw: advance the generation, invalidate the view's
// presentation before requesting damage, and let the existing coalescing absorb movement
// damage. Never called from inside host_draw.
hop_present :: proc(h: ^Host, changed: bool) {
	if !hop_ready(h) {
		return
	}
	if hop_refresh_state(h, changed) {
		metalview.invalidate(&h.view)
		request_damage(h)
	}
}

// Draw-time variant: the frame about to be encoded already carries the latest state, so only
// the title and the generation advance. No display request, no invalidation.
hop_present_in_draw :: proc(h: ^Host) {
	if !hop_ready(h) {
		return
	}
	// Permission is rechecked before paint: a mark, a pending native command or a changed Vim
	// state removes the session so this frame never shows labels the input could not use.
	if hop.controller_active(&h.hop) && !hop_start_ok(h, &h.sync) {
		hr.cancel(&h.hop)
		h.hop_stats.cancels += 1
	}
	hop_refresh_state(h, false)
}

// Cancels any session (blur, resize, pointer, wheel, command, edit, composition, teardown).
hop_cancel :: proc(h: ^Host) {
	if !hop_active(h) {
		return
	}
	st := hr.cancel(&h.hop)
	h.hop_stats.cancels += 1
	hop_present(h, st.changed)
}

hop_set_error :: proc(h: ^Host, err: hop.Error) {
	h.hop_stats.errors += 1
	if err == .Allocation {
		set_status(h, "hop: out of memory")
	} else {
		set_status(h, "hop failed")
	}
	diag(h, "hop rejected: %v", err)
}

// Applies one controller step: selection resynchronization (exactly once, fatal on
// failure), error feedback and presentation. Never retries the key.
hop_settle :: proc(h: ^Host, st: hr.Step) {
	if st.err != .None {
		hop_set_error(h, st.err)
	}
	if st.outcome.selection_changed {
		h.hop_stats.jumps += 1
		if !after_engine_change(h, true) {
			return
		}
	}
	hop_present(h, st.changed)
}

hop_start_ok :: proc(h: ^Host, s: ^msync.Sync) -> bool {
	if msync.composing(s) || !h.have_metrics {
		return false
	}
	if !editor.engine_vim_enabled(&h.eng) {
		return true
	}
	snap, present := editor.engine_vim_snapshot(&h.eng)
	if !present {
		return false
	}
	return hr.vim_allows_start(true, snap.mode, snap.has_prompt, len(snap.pending))
}

hop_do_start :: proc(h: ^Host, chord: hr.Chord) {
	metalview.cancel_capture(&h.view) // a stale drag never survives
	if !ensure_ready(h) {
		hop_cancel(h) // a failed restart clears the old session
		hop_set_error(h, .Geometry)
		return
	}
	h.hop_stats.starts += 1
	params, _, perr := host_params(h, h.metrics)
	if perr != .None { hop_cancel(h); return }
	st := hr.apply(&h.hop, .Start, chord, 0, params)
	hop_settle(h, st)
}

hop_do_feed :: proc(h: ^Host, r: rune) {
	if !h.have_metrics {
		hop_cancel(h)
		return
	}
	h.hop_stats.feeds += 1
	params, _, perr := host_params(h, h.metrics)
	if perr != .None { hop_cancel(h); return }
	st := hr.apply(&h.hop, .Feed, .None, r, params)
	hop_settle(h, st)
}

// ---- event routing -----------------------------------------------------------------------

// Reads one NSEvent with checked, explicit-length conversions. `chars_err` reports that
// charactersIgnoringModifiers could not be converted (allocation failure, malformed text); the
// caller must then treat a Command event as a consumed, failed shortcut, never as ordinary text.
hop_read_event :: proc(h: ^Host, event: rawptr) -> (ev: hr.Key_Event, chars_buf, typed_buf: []u8, chars_err: bool) {
	obj := (^NS.Object)(event)
	flags := intrinsics.objc_send(u64, obj, "modifierFlags")
	mods := window.modifiers_from_flags(flags)
	ev.command = .Command in mods
	ev.control = .Control in mods
	ev.option = .Option in mods
	ev.shift = .Shift in mods
	ev.extra = .Function in mods || .Numeric_Pad in mods
	ev.key_code = intrinsics.objc_send(u16, obj, "keyCode")
	ev.repeat = intrinsics.objc_send(bool, obj, "isARepeat")
	if ev.command {
		if key, ok := key_rules.command_character(event); ok && key == 'j' {
			ev.chars = "j"
		}
	}
	if c := intrinsics.objc_send(^NS.String, obj, "charactersIgnoringModifiers"); c != nil { // plain key: preserve the event character for Escape and Control chords.
		if b, err := ime.ns_to_utf8(c, h.allocator); err == .None {
			chars_buf = b
			if !ev.command {ev.chars = string(b)}
		} else {
			chars_err = true
		}
	}
	if t := intrinsics.objc_send(^NS.String, obj, "characters"); t != nil {
		if b, err := ime.ns_to_utf8(t, h.allocator); err == .None {
			typed_buf = b
			ev.typed = string(b)
		}
	}
	return
}

// Decides and applies the Hop owner of one delivery. `nested` is true when another delivery
// is already running (for keyDown: the caller has taken the delivery guard itself, so false).
// For a performKeyEquivalent: probe (`equivalent`) the whole application runs under its own
// delivery guard and a Command key other than a chord returns .Continue after cancellation,
// leaving the existing command mapping to run once.
hop_route_event :: proc(h: ^Host, s: ^msync.Sync, event: rawptr, equivalent: bool) -> Hop_Result {
	if !hop_ready(h) || event == nil {
		return .Pass
	}
	ev, b1, b2, chars_err := hop_read_event(h, event)
	defer delete(b1, h.allocator)
	defer delete(b2, h.allocator)
	chord := hr.classify(ev)
	owned_repeat := hr.owned_repeat_of(h.hop_own, ev) // read-only: nothing mutates before availability
	label_buf: [4]u8
	if !equivalent && hop.controller_phase(&h.hop) == .Choosing {
		ev.typed = key_rules.command_text(event, ev.typed, &label_buf)
	}
	r, scalar := hr.decode_scalar(ev)
	f := hr.Facts {
		has_event    = true,
		alive        = !h.failed && !s.dead && Ups{.Attached, .Session, .View, .Sync, .Hop} <= h.up,
		nested       = equivalent && h.in_key,
		busy         = h.in_command || s.in_native || s.in_hook,
		focused      = h.active && h.view.adapter.focused,
		equivalent   = equivalent,
		chord        = chord,
		command      = ev.command,
		escape       = hr.is_escape(ev),
		scalar       = scalar,
		repeat       = ev.repeat,
		owned_repeat = owned_repeat,
		active       = hop.controller_active(&h.hop),
		start_ok     = hop_start_ok(h, s),
	}
	d := hr.decide(f)
	if chars_err && ev.command && d != .Consume && hr.available(f) {
		// A potential shortcut whose characters could not be converted fails closed: Hop is
		// cancelled and the delivery consumed, so no text and no unknown command can leak.
		d = .Cancel
		h.hop_stats.conv_failures += 1
	}
	switch d {
	case .Pass:
		hr.own_end(&h.hop_own, f, d, ev)
		return .Pass
	case .Consume:
		if owned_repeat {
			h.hop_stats.repeats += 1
		}
	case .Cancel_Command:
	case .Start, .Feed, .Cancel:
	}
	hr.own_end(&h.hop_own, f, d, ev)
	if equivalent {
		h.in_key = true
	}
	h.hop_in = d != .Consume // also across the cancellation of a command: no reentrant text
	switch d {
	case .Pass, .Consume:
	case .Start:
		hop_do_start(h, chord)
	case .Feed:
		hop_do_feed(h, r)
	case .Cancel:
		hop_cancel(h)
	case .Cancel_Command:
		hop_cancel(h)
	}
	h.hop_in = false
	if equivalent {
		h.in_key = false
		delivery_unwind(h)
	}
	if d == .Cancel_Command {
		if equivalent {
			return .Continue
		}
		// Direct keyDown: run the mapped request once, or swallow an unknown combination so
		// it never becomes a label or inserted text.
		req, repeat := shortcut_request(event)
		if req.cmd != .None && !(repeat && req.cmd == .Save) {
			run_command(h, req)
		}
		return .Consumed
	}
	return .Consumed
}

// Text callbacks (insert, mark, unmark, cancel, selectors) while Hop owns the delivery or a
// session is active are unsolicited: cancel and refuse. True means the callback may proceed.
hop_text_gate :: proc(h: ^Host) -> bool {
	if !hop_ready(h) {
		return true
	}
	if h.hop_in || hop.controller_active(&h.hop) {
		h.hop_stats.blocked += 1
		hop_cancel(h)
		return false
	}
	return true
}
