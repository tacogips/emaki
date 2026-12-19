#+build darwin
package vim_route

// Routing and engine dispatch for the opt-in Vim binding of the native macOS editor.
//
// This package is pure policy over value inputs plus one engine call; it contains no AppKit,
// filesystem, pasteboard or GPU effect. The application (odin/mac/vim_native.odin) and the
// Quint replay (odin/mac/vim_replay) both call exactly these procedures.
//
//   decide          one owner per key delivery (ignore, host shortcut, Gekko keyDown, engine)
//   decode_modal    NSEvent facts -> the controller's key vocabulary (never truncates)
//   read_only_allows conservative allowlist of reviewed non-editing modal keys
//   dispatch_key    one engine_handle_vim_key call, observed by value, Ex classified at once
//   settle          one text-client resynchronization after a committed engine change
//   status_text     visible status segment built from a fresh snapshot
//
// Mirrors odin/mac/proofs/VimRoute.lean (decide) and odin/mac/vim_route.qnt.

import "core:unicode/utf8"
import "../../document"
import "../../editor"
import "../../vim"
import msync "../sync"

// ---- routing -----------------------------------------------------------------------------

Route :: enum u8 {
	Ignore, // nothing executes
	Shortcut, // host Command mapping
	Gekko, // the saved Gekko keyDown: (one text-system interpretation)
	Engine, // one engine_handle_vim_key call
}

// Pre-event facts. All are sampled live, before anything executes.
Facts :: struct {
	has_event:   bool, // non-nil NSEvent
	alive:       bool, // host not failed or detached, session healthy
	nested:      bool, // a key delivery is already running on this host
	busy:        bool, // a native text hook or an editing command is running
	vim:         bool, // the controller is live
	focused:     bool, // window active and the scene focus is on the editor
	command:     bool, // Command modifier is held
	escape:      bool, // Escape or Ctrl-[
	marked:      bool, // live composition mark
	allows_text: bool, // engine_allows_text_input (writable, Insert/Replace, no prompt)
}

// The decision is a pure ordered function of the facts. Disabled Vim always goes to the
// saved Gekko keyDown: (the pre-existing behavior) so ordinary input is unchanged.
decide :: proc(f: Facts) -> Route {
	if !f.has_event {
		return .Ignore
	}
	if !f.vim {
		return .Gekko
	}
	if !f.alive || f.nested || f.busy || !f.focused {
		return .Ignore
	}
	if f.command {
		return .Shortcut
	}
	if f.marked && f.allows_text {
		return .Gekko // the input method owns cancellation or commit, even for Escape
	}
	if f.escape {
		return .Engine
	}
	if f.allows_text {
		return .Gekko
	}
	return .Engine
}

// ---- key decoding ------------------------------------------------------------------------

KEY_RETURN :: u16(36)
KEY_TAB :: u16(48)
KEY_BACKSPACE :: u16(51)
KEY_ESCAPE :: u16(53)
KEY_KEYPAD_ENTER :: u16(76)

// What the host reads from an NSEvent. `chars` is charactersIgnoringModifiers, borrowed.
Key_Event :: struct {
	chars:    string,
	key_code: u16,
	command:  bool,
	control:  bool,
	option:   bool,
	shift:    bool,
}

Key_Kind :: enum u8 {
	Unmapped, // forward delete, arrows, function keys, tab, empty, ambiguous, Option
	Escape,
	Key,
}

PRIVATE_FIRST :: rune(0xF700) // NSUpArrowFunctionKey ... function keys
PRIVATE_LAST :: rune(0xF8FF)

// Decodes only what the controller understands. The returned key borrows `ev.chars` or is a
// literal. Control letters are recovered from native flags, so a control byte never replaces
// the logical key. Shift case and punctuation are preserved.
decode_modal :: proc(ev: Key_Event) -> (key: string, ctrl: bool, kind: Key_Kind) {
	// A modified Return/Backspace is no plain prompt key: Option, Command and Control never
	// submit a prompt or delete a prompt character.
	plain := !ev.option && !ev.command && !ev.control
	switch ev.key_code {
	case KEY_ESCAPE:
		if ev.command {
			return "", false, .Unmapped
		}
		return "escape", false, .Escape
	case KEY_RETURN, KEY_KEYPAD_ENTER:
		if !plain {
			return "", false, .Unmapped
		}
		return "enter", false, .Key
	case KEY_BACKSPACE:
		if !plain {
			return "", false, .Unmapped
		}
		return "backspace", false, .Key
	}
	if ev.option || ev.command {
		return "", false, .Unmapped
	}
	c := ev.chars
	if len(c) == 0 || !utf8.valid_string(c) || utf8.rune_count_in_string(c) != 1 {
		return "", false, .Unmapped
	}
	r, _ := utf8.decode_rune_in_string(c)
	if r >= PRIVATE_FIRST && r <= PRIVATE_LAST {
		return "", false, .Unmapped
	}
	if r == 0x1b {
		if ev.control {
			return "[", true, .Escape // Ctrl-[
		}
		return "escape", false, .Escape
	}
	// 0x03 is the keypad Enter character only without Control; with Control it is Ctrl-C.
	if r == '\r' || (r == 3 && !ev.control) {
		return "enter", false, .Key
	}
	if r == 0x7f || (r == 8 && !ev.control) {
		return "backspace", false, .Key
	}
	if r < 0x20 {
		if ev.control && r >= 1 && r <= 26 {
			@(static) letters := [26]string{"a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z"}
			return letters[r - 1], true, .Key
		}
		return "", false, .Unmapped
	}
	if ev.control && c == "[" {
		return "[", true, .Escape
	}
	return c, ev.control, .Key
}

// ---- read-only policy --------------------------------------------------------------------

Mode_Facts :: struct {
	mode:         vim.Mode,
	prompt:       bool,
	pending_last: u8, // last byte of the pending prefix, 0 when none
}

// Conservative allowlist for a read-only document. Everything not reviewed here is denied
// before the reducer runs, so denial never applies and undoes anything.
read_only_allows :: proc(m: Mode_Facts, key: string, ctrl: bool) -> bool {
	if key == "escape" || (ctrl && key == "[") {
		return true
	}
	if m.prompt {
		return true // prompt text is not a command; Ex execution is checked by the host
	}
	if ctrl {
		return false // Ctrl-r is redo; every other Ctrl combination is unknown
	}
	switch m.mode {
	case .Insert, .Replace:
		return false
	case .Operator_Pending:
		// Only a yank is known to produce no edit. Unusual pending digits fail closed.
		return m.pending_last == 'y'
	case .Normal, .Visual, .Visual_Line:
		if m.pending_last == 'g' {
			return true // g prefix: gg or a cancel, motions only
		}
		if len(key) == 1 && key[0] >= '0' && key[0] <= '9' {
			return true
		}
		switch key {
		case "h", "j", "k", "l", "^", "$", "w", "b", "e", "G", "g", "y", "v", "V", ":", "/", "?", "n", "N":
			return true
		}
		return false
	}
	return false
}

// ---- Ex classification -------------------------------------------------------------------

Ex_Action :: enum u8 {
	None,
	Save, // argument-free :w / :write on a writable document
	Read_Only, // a write on a read-only document
	Unsupported,
	Format, // only for hosts that provide a formatter
}

MSG_MAX :: 96

trim_ascii :: proc(s: string) -> string {
	a, b := 0, len(s)
	for a < b && (s[a] == ' ' || s[a] == '\t') {
		a += 1
	}
	for b > a && (s[b - 1] == ' ' || s[b - 1] == '\t') {
		b -= 1
	}
	return s[a:b]
}

classify_ex :: proc(name, args: string, read_only: bool, allow_format := false) -> Ex_Action {
	if len(name) == 0 {
		return .None
	}
	if allow_format && name == "format" && len(trim_ascii(args)) == 0 {
		return .Read_Only if read_only else .Format
	}
	if (name == "w" || name == "write") && len(trim_ascii(args)) == 0 {
		return .Read_Only if read_only else .Save
	}
	return .Unsupported
}

// Appends whole scalars of `s` while they fit. Never splits a scalar.
append_bounded :: proc(buf: []u8, n: ^int, s: string) {
	i := 0
	for i < len(s) {
		_, w := utf8.decode_rune_in_string(s[i:])
		if n^ + w > len(buf) {
			return
		}
		copy(buf[n^:], s[i:i + w])
		n^ += w
		i += w
	}
}

ex_message :: proc(buf: []u8, action: Ex_Action, name, args: string) -> string {
	n := 0
	switch action {
	case .None, .Save, .Format:
		return ""
	case .Read_Only:
		append_bounded(buf, &n, "E45: the document is read-only")
	case .Unsupported:
		append_bounded(buf, &n, "unsupported command: :")
		append_bounded(buf, &n, name)
		if len(trim_ascii(args)) > 0 {
			append_bounded(buf, &n, " ")
			append_bounded(buf, &n, trim_ascii(args))
		}
	}
	return string(buf[:n])
}

// ---- engine dispatch ---------------------------------------------------------------------

Dispatch :: struct {
	ran:          bool, // the engine call happened (false: disabled, denied or invalid)
	denied:       bool, // read-only policy refused the key before the reducer
	err:          editor.Error,
	consumed:     bool,
	rev_before:   u64,
	rev_after:    u64,
	sel_before:   document.Selection,
	sel_after:    document.Selection,
	restored:     bool, // undo or redo committed: the text client must follow with after_restore
	mode_before:  vim.Mode,
	mode_after:   vim.Mode,
	shape_before: vim.Cursor_Shape,
	shape_after:  vim.Cursor_Shape,
	ex:           Ex_Action,
	msg:          [MSG_MAX]u8, // copied: the engine's Ex strings expire on the next mutation
	msg_len:      int,
}

dispatch_message :: proc(d: ^Dispatch) -> string {
	return string(d.msg[:d.msg_len])
}

// One engine call. Never replays: on error the engine is unchanged.
dispatch_key :: proc(eng: ^editor.Engine, key: string, ctrl: bool, allow_format := false) -> (d: Dispatch) {
	snap, present := editor.engine_vim_snapshot(eng)
	if !present {
		return
	}
	ro := editor.engine_is_read_only(eng)
	pl: u8
	if len(snap.pending) > 0 {
		pl = snap.pending[len(snap.pending) - 1]
	}
	d.mode_before = snap.mode
	d.shape_before = snap.cursor_shape
	if ro && !read_only_allows(Mode_Facts{snap.mode, snap.has_prompt, pl}, key, ctrl) {
		d.denied = true
		d.mode_after = snap.mode
		d.shape_after = snap.cursor_shape
		return
	}
	d.rev_before = editor.engine_revision(eng)
	d.sel_before = editor.engine_selection(eng)
	consumed, ex, has_ex, err := editor.engine_handle_vim_key(eng, key, ctrl)
	d.ran = true
	d.err = err
	if err != .None {
		d.rev_after = d.rev_before
		d.sel_after = d.sel_before
		d.mode_after = d.mode_before
		d.shape_after = d.shape_before
		return
	}
	d.consumed = consumed
	d.rev_after = editor.engine_revision(eng)
	d.sel_after = editor.engine_selection(eng)
	tr := editor.engine_transition(eng)
	d.restored =
		d.rev_after != d.rev_before && tr.kind == .Reset && tr.old_revision == d.rev_before && tr.new_revision == d.rev_after
	if has_ex {
		d.ex = classify_ex(ex.name, ex.args, ro, allow_format)
		m := ex_message(d.msg[:], d.ex, ex.name, ex.args)
		d.msg_len = len(m)
	}
	after, _ := editor.engine_vim_snapshot(eng)
	d.mode_after = after.mode
	d.shape_after = after.cursor_shape
	return
}

// Resynchronizes the text client after a committed engine change. Never call with a live
// mark. Returns false when the text client lost synchronization.
settle :: proc(sy: ^msync.Sync, d: Dispatch) -> bool {
	if !d.ran || d.err != .None {
		return true
	}
	if d.restored {
		return msync.after_restore(sy)
	}
	if d.rev_after != d.rev_before || d.sel_after != d.sel_before {
		return msync.resync(sy)
	}
	return true
}

// Damage is needed for any change a viewer can see, including modal presentation at an
// equal revision (mode, shape, prompt, pending, message).
needs_damage :: proc(d: Dispatch, status_changed: bool) -> bool {
	changed := d.rev_after != d.rev_before || d.sel_after != d.sel_before
	changed = changed || d.mode_after != d.mode_before || d.shape_after != d.shape_before
	return changed || status_changed
}

// ---- delivery ----------------------------------------------------------------------------

Deps :: struct {
	user:     rawptr,
	shortcut: proc(user: rawptr, ev: Key_Event), // at most once, only for Route.Shortcut
	gekko:    proc(user: rawptr, ev: Key_Event), // at most once, only for Route.Gekko
	// Called before the engine dispatch when the route is Engine and a mark is live
	// (permission was lost): must finish the mark. Returns false to stop the delivery.
	finish_mark: proc(user: rawptr) -> bool,
}

Delivery :: struct {
	route:    Route,
	kind:     Key_Kind,
	swallowed: bool, // Engine route with an undecodable key: consumed, nothing executed
	dispatch: Dispatch,
	sync_ok:  bool,
}

// Decides and executes exactly one owner for one key event. The caller passes the live
// facts (everything except `escape`, which is derived from the event here).
deliver :: proc(eng: ^editor.Engine, sy: ^msync.Sync, f: Facts, ev: Key_Event, deps: Deps) -> (out: Delivery) {
	f := f
	out.sync_ok = true
	key: string
	ctrl: bool
	if f.vim && f.has_event && !f.command {
		key, ctrl, out.kind = decode_modal(ev)
		f.escape = out.kind == .Escape
	}
	out.route = decide(f)
	switch out.route {
	case .Ignore:
	case .Shortcut:
		if deps.shortcut != nil {
			deps.shortcut(deps.user, ev)
		}
	case .Gekko:
		if deps.gekko != nil {
			deps.gekko(deps.user, ev)
		}
	case .Engine:
		if out.kind == .Unmapped {
			out.swallowed = true
			return
		}
		if f.marked && deps.finish_mark != nil && !deps.finish_mark(deps.user) {
			return
		}
		out.dispatch = dispatch_key(eng, key, ctrl)
		out.sync_ok = settle(sy, out.dispatch)
	}
	return
}

// ---- status ------------------------------------------------------------------------------

// Builds "<prompt>" or "-- LABEL --", then the pending prefix and the message, from a fresh
// snapshot into `buf`. A long prompt keeps its tail visible. Cuts only at scalar boundaries.
status_text :: proc(snap: vim.Snapshot, buf: []u8) -> string {
	n := 0
	if snap.has_prompt {
		prefix := ":"
		switch snap.prompt_kind {
		case .Ex:
		case .Search_Forward:
			prefix = "/"
		case .Search_Backward:
			prefix = "?"
		}
		append_bounded(buf, &n, prefix)
		t := snap.prompt_text
		room := len(buf) - n
		if len(t) > room {
			start := len(t) - room
			for start < len(t) && !utf8.rune_start(t[start]) {
				start += 1
			}
			t = t[start:]
		}
		append_bounded(buf, &n, t)
	} else {
		append_bounded(buf, &n, "-- ")
		append_bounded(buf, &n, snap.label)
		append_bounded(buf, &n, " --")
	}
	if len(snap.pending) > 0 && !snap.has_prompt {
		append_bounded(buf, &n, " ")
		append_bounded(buf, &n, snap.pending)
	}
	if snap.has_message && len(snap.message) > 0 {
		append_bounded(buf, &n, "  ")
		append_bounded(buf, &n, snap.message)
	}
	return string(buf[:n])
}
