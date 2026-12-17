#+build darwin
package main

// The terminal host. One Host owns the core session, the view, the runner and the
// clipboard at stable addresses for the whole blocking `window.run`. Only the main
// thread touches it. Every authority decision in design.md section "One user delivery
// can authorize at most one dispatch" lives in this file as plain procedures over data
// (`Key_Input`, `Command`), so callback tests drive the real decisions with a fake
// runner and a memory clipboard and no window.
//
// Lifetime: initialize in place with host_init, release with host_teardown (after
// window.run returns, or from the window close hook while native objects are valid).
// Repeated teardown and partial initialization follow the same acquisition flags.

import "base:runtime"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import NS "core:sys/darwin/Foundation"
import "../../document"
import gm "../../../vendor/gekko/gpu"
import window "../../../vendor/gekko/window"
import tp "../process"
import tv "../view"
import term ".."

Mode :: enum u8 {
	Interactive,
	Smoke,
}

KEY_RETURN :: u16(36)
KEY_ENTER :: u16(76) // keypad
KEY_ESCAPE :: u16(53)
KEY_UP :: u16(126)
KEY_DOWN :: u16(125)
KEY_LEFT :: u16(123)
KEY_RIGHT :: u16(124)
KEY_BACKSPACE :: u16(51)
KEY_DELETE :: u16(117)
KEY_TAB :: u16(48)

// Key_Input is the data of one physical key-down. Strings are borrowed for the call.
Key_Input :: struct {
	key_code:   u16,
	modifiers:  window.Modifiers,
	is_repeat:  bool,
	chars:      string, // charactersIgnoringModifiers
	typed:      string, // characters (shift applied)
	timestamp:  f64,
	identity:   rawptr, // the native event, for duplicate detection
}

Disposition :: enum u8 {
	Consumed,
	Forward, // the saved text client interprets this event exactly once
	Ignored,
}

Command :: enum u8 {
	Copy,
	Cut,
	Paste,
	Select_All,
}

Own :: enum u8 {
	Session,
	View,
	Adapter,
	Fake,
	Proj,
	Attached,
	Timer,
}

Host_Stats :: struct {
	deliveries:       int, // fresh delivery serials minted
	dispatched:       int,
	rejected_starts:  int,
	applied:          int,
	retired:          int,
	stale:            int,
	retries:          int,
	stops:            int,
	releases:         int,
	hops:             int,
	jumps:            int,
	copies:           int,
	cuts:             int,
	pastes:           int,
	refused_pastes:   int,
	blocked_text:     int,
	callbacks_late:   int,
}

Host :: struct {
	ctx:          runtime.Context,
	allocator:    runtime.Allocator,
	mode:         Mode,
	failed:       bool,
	diag:         [256]u8,
	diag_len:     int,
	up:           bit_set[Own;u8],
	// Owners, initialized in place.
	sess:         term.Session,
	view:         tv.View,
	adapter:      tp.Adapter,
	fake:         tp.Fake_Runner,
	mem:          Mem_Clipboard,
	runner:       tp.Runner,
	clip:         Clipboard,
	// Borrowed from the window session.
	win:          ^window.Window,
	native:       window.Native,
	renderer:     ^gm.Renderer,
	// Delivery provenance.
	delivery:     u64, // host serial, strictly increasing, minted once per eligible delivery
	have_event:   bool,
	last_ts:      f64,
	event_ids:    [32]rawptr,
	event_count:  int,
	in_key:       bool,
	in_native:    int,
	in_command:   bool,
	// Runner state.
	held:         tp.Envelope, // polled, not yet applied (retry keeps it)
	has_held:     bool,
	held_fails:   int,
	rejected:     term.Completion, // a failed start, retried without allocation
	has_rejected: bool,
	// Timer.
	timer:        ^NS.Timer,
	timer_block:  ^NS.Block,
	// Close.
	closing:        bool,
	closed:         bool,
	close_calls:    int,
	detach_pending: bool,
	started:        time.Time,
	last_scroll:    window.Scroll,
	// Frames (smoke observations).
	frames:       int,
	last_seq:     u32,
	resizes:      int,
	last_resize:  window.Metrics,
	scrolls:      int,
	stats:        Host_Stats,
	smoke:        Smoke,
}

MAX_HELD_FAILS :: 64

host_fail :: proc(h: ^Host, msg: string) {
	if !h.failed {
		n := min(len(msg), len(h.diag))
		copy(h.diag[:n], msg[:n])
		h.diag_len = n
	}
	h.failed = true
	h.has_rejected = false
	if h.win != nil {
		window.request_close(h.win)
	}
}

// host_init builds the session and the view in place. The runner and clipboard are
// installed separately so tests can inject doubles. `cwd` must be absolute.
host_init :: proc(h: ^Host, mode: Mode, cwd, home: string, generation: u64, allocator := context.allocator) -> bool {
	ensure(.Session not_in h.up, "host already initialized")
	h^ = {}
	h.ctx = context
	h.allocator = allocator
	h.mode = mode
	cfg := term.Config{cwd = cwd, home = home, generation = generation, accept_row = tv.accept_row}
	if term.session_init(&h.sess, cfg, allocator) != .None {
		return false
	}
	h.up += {.Session}
	if !tv.view_init(&h.view, &h.sess, allocator) {
		host_teardown(h)
		return false
	}
	h.up += {.View}
	h.view.owner = h
	return true
}

// host_use_fake installs the deterministic runner and a memory clipboard. Smoke and
// callback tests use only this; there is no fallback to a live capability.
host_use_fake :: proc(h: ^Host, respond: tp.Fake_Respond, user: rawptr = nil) {
	tp.fake_init(&h.fake, respond, user, h.allocator)
	h.up += {.Fake}
	h.runner = tp.fake_runner(&h.fake)
	h.mem.allocator = h.allocator
	h.clip = mem_clipboard(&h.mem)
}

// host_use_real installs the production adapter and the system pasteboard. Only the
// interactive application calls this. A command still runs only through an explicit
// fresh submit.
host_use_real :: proc(h: ^Host) -> bool {
	if !tp.adapter_init(&h.adapter, tp.Adapter_Config{env = .Inherit, shutdown_deadline = 35 * time.Second}) {
		return false
	}
	h.up += {.Adapter}
	h.runner = tp.adapter_runner(&h.adapter)
	h.clip = system_clipboard()
	return true
}

// host_teardown releases in reverse acquisition order. Idempotent.
host_teardown :: proc(h: ^Host) -> bool {
	if h.in_command || h.in_key || h.in_native > 0 || h.view.proj.in_hook > 0 {
		return false
	}
	clean := true
	host_stop_timer(h)
	if (.Attached in h.up || .Proj in h.up) && !host_detach_text(h) {
		// A bound view can still reach the session through its callbacks.
		return false
	}
	if tp.runner_valid(h.runner) {
		if !h.runner.shutdown(h.runner.ctx) {
			host_fail(h, "terminal runner shutdown failed")
			return false
		}
		if h.has_held {
			h.runner.release(h.runner.ctx, &h.held)
			h.has_held = false
		}
	}
	if !host_release_view(h) {
		return false // retain the session until the view has actually detached
	}
	if .Adapter in h.up {
		clean = tp.adapter_destroy(&h.adapter) && clean
		h.up -= {.Adapter}
	}
	if .Fake in h.up {
		tp.fake_destroy(&h.fake)
		mem_clipboard_destroy(&h.mem)
		h.up -= {.Fake}
	}
	h.runner, h.clip = {}, {}
	if .Session in h.up {
		term.session_destroy(&h.sess)
		h.up -= {.Session}
	}
	return clean
}

// ---------------------------------------------------------------------------
// Damage

host_damage :: proc(h: ^Host) {
	if h.win != nil && !h.closing && !h.failed {
		window.request_display(h.win)
	}
}

// Everything after a state change: follow rules, projection and a redraw.
host_after :: proc(h: ^Host) {
	if h.closing || h.failed {
		return
	}
	tv.view_sync(&h.view)
	tv.view_proj_ensure(&h.view)
	host_damage(h)
}

// ---------------------------------------------------------------------------
// Submission and the runner

// Record every identity in the current timestamp bucket, including ineligible events.
host_fresh_event :: proc(h: ^Host, ev: Key_Input) -> bool {
	if !tv.finite(ev.timestamp) || ev.identity == nil {
		return false
	}
	if h.have_event && ev.timestamp < h.last_ts {
		return false
	}
	if !h.have_event || ev.timestamp > h.last_ts {
		h.have_event = true
		h.last_ts = ev.timestamp
		h.event_count = 0
	}
	for i in 0..<h.event_count {
		if h.event_ids[i] == ev.identity {
			return false
		}
	}
	if h.event_count == len(h.event_ids) {
		return false
	}
	h.event_ids[h.event_count] = ev.identity
	h.event_count += 1
	return true
}

is_plain_return :: proc(ev: Key_Input) -> bool {
	if ev.key_code != KEY_RETURN && ev.key_code != KEY_ENTER {
		return false
	}
	return !ev.is_repeat && ev.modifiers - {.Caps_Lock, .Numeric_Pad, .Function} == {}
}

// host_return decides whether this Return delivery may submit and, only then, mints
// exactly one host serial and calls session_submit once. It never runs for a selector,
// a key equivalent, forwarded text or a retry: only the outer native key delivery calls
// it. minted reports whether a serial was consumed.
host_return :: proc(h: ^Host, ev: Key_Input) -> (status: term.Submit_Status, minted: bool) {
	if h.closing || h.failed || term.session_phase(&h.sess) == .Closed || (ev.key_code != KEY_RETURN && ev.key_code != KEY_ENTER) {
		return .Rejected_Delivery, false
	}
	direct_fresh := host_fresh_event(h, ev)
	return host_return_checked(h, ev, direct_fresh)
}

host_return_checked :: proc(h: ^Host, ev: Key_Input, fresh: bool) -> (status: term.Submit_Status, minted: bool) {
	s := &h.sess
	if !fresh || !is_plain_return(ev) {
		return .Rejected_Delivery, false
	}
	if term.session_phase(s) != .Ready {
		return .Rejected_Phase, false
	}
	if !term.session_focused(s) {
		return .Rejected_Focus, false
	}
	if term.session_owner(s) != .Ordinary || h.view.proj.composing {
		return .Rejected_Owner, false
	}
	snap := term.session_vim_snapshot(s)
	if snap.has_prompt {
		return .Rejected_Prompt, false
	}
	if snap.mode != .Insert {
		return .Rejected_Mode, false
	}
	if !tv.view_proj_valid(&h.view) {
		return .Rejected_Delivery, false // the projection is not synchronized
	}
	if h.delivery == max(u64) {
		return .Rejected_Delivery, false
	}
	h.delivery += 1
	h.stats.deliveries += 1
	req, st, err := term.session_submit(s, h.delivery)
	_ = err
	if st == .Dispatched {
		host_dispatch(h, &req)
	}
	term.request_destroy(&req)
	host_after(h)
	return st, true
}

// host_dispatch hands the owned Request to the runner. The caller destroys the
// original. A refused start becomes a matching diagnostic completion held in reserved
// host storage, so a refusal can never strand the session in Running.
host_dispatch :: proc(h: ^Host, req: ^term.Request) {
	h.stats.dispatched += 1
	st := h.runner.start(h.runner.ctx, req) if tp.runner_valid(h.runner) else tp.Start_Status.Unavailable
	if st == .Accepted {
		return
	}
	h.stats.rejected_starts += 1
	diag := tp.DIAG_WORKER
	switch st {
	case .Out_Of_Memory:
		diag = tp.DIAG_OOM
	case .Busy, .Shutdown, .Invalid, .Unavailable, .Accepted:
		diag = tp.DIAG_WORKER
	}
	h.rejected = term.Completion {
		generation = req.generation,
		serial     = req.serial,
		kind       = req.kind,
		diagnostic = diag,
	}
	h.has_rejected = true
	h.held_fails = 0
	host_service(h)
}

// host_service is the main-loop pass: retry a held refusal or envelope, otherwise poll
// the runner once. It runs from the timer, independent of drawing or focus.
host_service :: proc(h: ^Host) {
	if h.closing || h.failed || !tp.runner_valid(h.runner) {
		return
	}
	s := &h.sess
	if h.has_rejected {
		kind, serial := term.session_live(s)
		phase := term.session_phase(s)
		if (phase != .Running && phase != .Cancelling) || kind == .None || h.rejected.generation != term.session_generation(s) || h.rejected.serial != serial || h.rejected.kind != kind {
			h.stats.stale += 1
			h.has_rejected = false
			h.held_fails = 0
			return
		}
		// A cancelled job whose start was refused has no worker envelope coming: retire
		// it from the rejection itself (the full identity K is the rejected completion's).
		st: term.Complete_Status
		err: term.Error
		if phase == .Cancelling {
			st, err = term.session_retire(s, h.rejected.generation, h.rejected.serial)
		} else {
			st, err = term.session_complete(s, h.rejected)
		}
		if st != .Failed {
			h.has_rejected = false
			h.held_fails = 0
			host_after(h)
		} else if err == .Out_Of_Memory {
			host_note_retry(h)
		} else {
			host_fail(h, "could not apply a command result")
		}
		return
	}
	if !h.has_held {
		env, ok := h.runner.poll(h.runner.ctx)
		if !ok {
			return
		}
		h.held, h.has_held, h.held_fails = env, true, 0
	}
	if host_apply_envelope(h, &h.held) {
		h.runner.release(h.runner.ctx, &h.held)
		h.stats.releases += 1
		h.held, h.has_held, h.held_fails = {}, false, 0
		host_after(h)
	} else if !h.failed {
		host_note_retry(h)
	}
}

@(private = "file")
host_note_retry :: proc(h: ^Host) {
	h.stats.retries += 1
	h.held_fails += 1
	if h.held_fails > MAX_HELD_FAILS {
		host_fail(h, "could not apply a command result") // permanent failure: close safely
	}
}

// host_apply_envelope reports true when the envelope is finished with and must be
// released exactly once. False keeps it for an application-only retry. The full
// identity K is checked before a retirement; a matching terminal envelope certifies
// retirement even if the stop was never observed by the worker.
host_apply_envelope :: proc(h: ^Host, env: ^tp.Envelope) -> bool {
	s := &h.sess
	phase := term.session_phase(s)
	kind, serial := term.session_live(s)
	matches := kind != .None && env.generation == term.session_generation(s) && env.serial == serial && env.kind == kind
	#partial switch phase {
	case .Cancelling:
		if !matches {
			h.stats.stale += 1
			return true
		}
		st, err := term.session_retire(s, env.generation, env.serial)
		if st == .Failed {
			if err != .Out_Of_Memory {
				host_fail(h, "could not apply a command result")
			}
			return false
		}
		h.stats.retired += 1
	case .Running:
		st, err := term.session_complete(s, tp.envelope_completion(env))
		if st == .Failed {
			if err != .Out_Of_Memory {
				host_fail(h, "could not apply a command result")
			}
			return false
		}
		if st == .Applied {
			h.stats.applied += 1
		} else {
			h.stats.stale += 1
		}
	case:
		h.stats.stale += 1 // Ready or Closed: nothing to apply, only release
	}
	return true
}

host_forward_stop :: proc(h: ^Host, stop: term.Stop) {
	if stop.active && tp.runner_valid(h.runner) {
		h.runner.cancel(h.runner.ctx, stop)
		h.stats.stops += 1
	}
}

// ---------------------------------------------------------------------------
// Hop

host_start_hop :: proc(h: ^Host, req: term.Hop_Request) -> tv.Hop_Outcome {
	if h.closing || h.failed {
		return .Refused
	}
	out := tv.view_hop_start(&h.view, req)
	if out == .Started || out == .Jumped {
		h.stats.hops += 1
	}
	if out == .Jumped {
		h.stats.jumps += 1
	}
	host_after(h)
	return out
}

// The "Hop Jump (f)" button: focus, enter Normal, start a Word capture.
host_hop_button :: proc(h: ^Host) -> tv.Hop_Outcome {
	if h.closing || h.failed {
		return .Refused
	}
	s := &h.sess
	host_focus(h, true)
	term.session_enter_normal(s)
	return host_start_hop(h, .Word)
}

// ---------------------------------------------------------------------------
// Focus

host_focus :: proc(h: ^Host, active: bool) {
	if h.closing || h.failed {
		return
	}
	tr := term.session_set_focus(&h.sess, active)
	if tr.owner_cancelled {
		#partial switch tr.lost {
		case .Hop:
			tv.view_hop_cancel(&h.view)
		case .Composing:
			tv.view_proj_cancel(&h.view)
		}
	}
	if !active {
		h.view.drag = false
	}
	host_after(h)
}

// ---------------------------------------------------------------------------
// Keys

key_name :: proc(ev: Key_Input) -> string {
	switch ev.key_code {
	case KEY_ESCAPE:
		return "escape"
	case KEY_UP:
		return "up"
	case KEY_DOWN:
		return "down"
	case KEY_LEFT:
		return "left"
	case KEY_RIGHT:
		return "right"
	case KEY_BACKSPACE:
		return "backspace"
	case KEY_DELETE:
		return "delete"
	case KEY_TAB:
		return "tab"
	case KEY_RETURN, KEY_ENTER:
		return "enter"
	}
	return ""
}

// One scalar that is printable text (not a control or an AppKit function-key code).
single_printable :: proc(s: string) -> (value: rune, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	r, w := utf8.decode_rune_in_string(s)
	if w != len(s) || (r == utf8.RUNE_ERROR && w <= 1) {
		return 0, false
	}
	if r < 0x20 || r == 0x7F || (r >= 0xF700 && r <= 0xF8FF) || (r >= 0x80 && r < 0xA0) {
		return 0, false
	}
	return r, true
}

// Native text may contain several scalars, but none may be a control,
// function-key sentinel, or malformed UTF-8.
printable_text :: proc(s: string) -> bool {
	if len(s) == 0 { return false }
	rest := s
	for len(rest) > 0 {
		_, width := utf8.decode_rune_in_string(rest)
		if width <= 0 || width > len(rest) { return false }
		if _, ok := single_printable(rest[:width]); !ok { return false }
		rest = rest[width:]
	}
	return true
}

// host_key_input is the single decision point for one physical key-down. It returns
// what the native wrapper must do: nothing, or forward the event to the saved text
// client exactly once. Ownership is exclusive: Hop and composition first, then
// shortcuts, then Return, then the core's own key routing.
host_key_input :: proc(h: ^Host, ev: Key_Input) -> Disposition {
	s := &h.sess
	if h.closing || h.failed || term.session_phase(s) == .Closed {
		return .Ignored
	}
	is_return := ev.key_code == KEY_RETURN || ev.key_code == KEY_ENTER
	fresh_result := false
	if is_return {
		fresh := host_fresh_event(h, ev)
		fresh_result = fresh
	}
	if !term.session_focused(s) || !native_responder(h) {
		return .Ignored
	}
	if is_return && !fresh_result {
		return .Consumed
	}
	owner := term.session_owner(s)
	name := key_name(ev)
	mods := ev.modifiers

	if owner == .Hop {
		// Active Hop owns every key, including Return. A repeat is swallowed.
		if !ev.is_repeat {
			r, printable := single_printable(ev.typed)
			switch {
			case ev.key_code == KEY_ESCAPE:
				tv.view_hop_cancel(&h.view)
			case ev.key_code == KEY_RETURN || ev.key_code == KEY_ENTER:
				// consumed: Return never submits and never cancels a Hop capture
			case printable && .Command not_in mods && .Control not_in mods:
				if tv.view_hop_feed(&h.view, r) == .Jumped {
					h.stats.jumps += 1
				}
			case:
				tv.view_hop_cancel(&h.view)
			}
		}
		host_after(h)
		return .Consumed
	}
	if owner == .Composing || h.view.proj.composing {
		return .Forward if owner == .Composing && h.view.proj.composing && tv.view_text_permitted(&h.view) else .Consumed
	}
	snap := term.session_vim_snapshot(s)
	if is_return {
		if .Command in mods || .Control in mods {
			return .Consumed
		}
		if snap.mode == .Insert && !snap.has_prompt {
			host_return_checked(h, ev, fresh_result) // the only path that can submit
			return .Consumed
		}
		// A pending Vim prompt (and Normal or Visual mode) owns Return: it executes the
		// search or Ex line. The core refuses "enter" in Insert, so this can never submit.
		if ev.is_repeat {
			return .Consumed
		}
		return host_core_key(h, "enter", false)
	}
	if .Command in mods {
		return .Consumed // Command chords arrive through performKeyEquivalent
	}
	ctrl := .Control in mods
	if snap.mode == .Insert && !snap.has_prompt && !ctrl {
		switch name {
		case "up", "down", "left", "right", "backspace", "escape":
			return host_core_key(h, name, false)
		case "tab", "delete":
			return .Consumed
		}
		if len(ev.typed) == 0 && name == "" {
			if tv.view_text_permitted(&h.view) {
				return .Forward // dead-key initiation belongs to the text client
			}
			h.stats.blocked_text += 1
		} else if len(ev.typed) > 0 {
			if !printable_text(ev.typed) {
				return .Consumed // a control character never reaches the text client
			}
			if tv.view_text_permitted(&h.view) {
				return .Forward
			}
			h.stats.blocked_text += 1
		}
		return .Consumed
	}
	// Normal, Visual, prompts and Ctrl chords: the Vim controller sees a key string.
	key := name
	if key == "" {
		src := ev.chars if ctrl else ev.typed
		if _, ok := single_printable(src); !ok {
			return .Consumed
		}
		key = src
	}
	return host_core_key(h, key, ctrl)
}

host_core_key :: proc(h: ^Host, key: string, ctrl: bool) -> Disposition {
	res := term.session_key(&h.sess, key, ctrl)
	if res.stop.active {
		host_forward_stop(h, res.stop)
	}
	if res.err != .None {
		host_fail(h, "key handling failed")
	}
	if res.hop != .None {
		host_start_hop(h, res.hop)
	}
	host_after(h)
	return .Consumed if res.consumed else .Ignored
}

// ---------------------------------------------------------------------------
// Clipboard commands

// host_command runs Copy, Cut, Paste or Select All. Cut writes the clipboard first and
// deletes only a still-identical, wholly editable selection after a successful write.
// Paste rejects a whole multiline or invalid clipboard, then rechecks revision and
// selection after the clipboard callback before one guarded replacement.
host_command :: proc(h: ^Host, c: Command) -> bool {
	s := &h.sess
	if h.closing || h.failed || h.in_command || h.in_key || h.in_native > 0 || h.view.proj.in_hook > 0 || term.session_phase(s) == .Closed || !term.session_focused(s) {
		return false
	}
	if term.session_owner(s) != .Ordinary {
		return false
	}
	h.in_command = true
	defer {
		h.in_command = false
		host_unwind(h)
	}
	changed := false
	switch c {
	case .Select_All:
		tr := term.session_select_all(s)
		changed = tr.changed
	case .Copy:
		owned, err := strings.clone(term.session_selected_text(s), h.allocator)
		if err != nil {
			break
		}
		defer delete(owned, h.allocator)
		if len(owned) > 0 && h.clip.write(h.clip.ctx, owned) {
			h.stats.copies += 1 // copying changes nothing on screen
		}
	case .Cut:
		rev, selection := term.session_revision(s), term.session_selection(s)
		// Validate before the clipboard is touched: a refused cut never overwrites it.
		if term.session_phase(s) != .Ready || document_selection_empty(selection) || document.selection_from(selection) < term.session_prompt_start(s) {
			break
		}
		owned, err := strings.clone(term.session_selected_text(s), h.allocator)
		if err != nil {
			break
		}
		defer delete(owned, h.allocator)
		if !h.clip.write(h.clip.ctx, owned) {
			break // a failed write preserves every byte
		}
		if h.closing || h.failed || term.session_phase(s) != .Ready || !term.session_focused(s) || term.session_owner(s) != .Ordinary || rev != term.session_revision(s) || selection != term.session_selection(s) {
			break // the callback moved the document: the cut is stale
		}
		st, _ := term.session_cut(s)
		if st == .Applied {
			h.stats.cuts += 1
			changed = true
		}
	case .Paste:
		rev, selection := term.session_revision(s), term.session_selection(s)
		data, ok := h.clip.read(h.clip.ctx, h.allocator)
		if !ok {
			break
		}
		defer h.clip.release(h.clip.ctx, data, h.allocator)
		if !paste_valid(data) || h.closing || h.failed || term.session_phase(s) != .Ready || term.session_owner(s) != .Ordinary || rev != term.session_revision(s) || selection != term.session_selection(s) || !term.session_focused(s) {
			h.stats.refused_pastes += 1
			break
		}
		st, _ := term.session_paste(s, data)
		if st == .Applied {
			h.stats.pastes += 1
			changed = true
		} else {
			h.stats.refused_pastes += 1
		}
	}
	host_after(h)
	return changed
}

document_selection_empty :: proc(sel: document.Selection) -> bool {
	return document.selection_is_empty(sel)
}

// Reject the whole clipboard on CR, LF, NUL or invalid UTF-8.
paste_valid :: proc(data: string) -> bool {
	if len(data) == 0 || !utf8.valid_string(data) {
		return false
	}
	for i in 0 ..< len(data) {
		c := data[i]
		if c == 0 || c == '\r' || c == '\n' {
			return false
		}
	}
	return true
}
