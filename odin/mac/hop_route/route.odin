#+build darwin
package hop_route

// Ordered decision and application of Hop start, feed, sync and cancel for the native macOS
// editor. This package is policy over value facts plus calls into the approved odin/hop
// controller; it holds no AppKit, filesystem, pasteboard, window or GPU effect. The host
// (odin/mac/hop_host.odin) and the Quint replay (odin/mac/hop_replay) call exactly these
// procedures. There is no second session reducer, scanner, scene or render loop here.
//
//   classify        exact chord -> Chord (Command-J family only)
//   decode_scalar   one printable Unicode scalar from event characters, never truncating
//   decide          one owner per delivery, a pure ordered function of the facts
//   apply           one controller transition for a decision, observed by value
//   sync            cancel a session whose snapshot no longer matches live host facts
//
// Mirrors odin/mac/proofs/Hop.lean (decide) and odin/mac/hop_route.qnt.

import "core:unicode/utf8"
import "../../hop"
import "../../vim"
import mv "../../metalview"

// ---- keys --------------------------------------------------------------------------------

Chord :: enum u8 {
	None,
	Word, // Command-J
	Line, // Command-Shift-J
	Char, // Command-Control-J
	Char_Row, // Command-Control-Shift-J, cursor row only
}

KEY_ESCAPE :: u16(53)
PRIVATE_FIRST :: rune(0xF700) // NSUpArrowFunctionKey ... function keys
PRIVATE_LAST :: rune(0xF8FF)

PROMPT_CHAR :: "Hop · type a character"
PROMPT_ROW :: "Hop · type a character on this row"

// What the host reads from an NSEvent. `chars` is the Command chord key or the plain character and `typed` is
// characters; both are borrowed for the call. Caps Lock is never recorded: it never changes
// a decision. `extra` is Function or Numeric_Pad.
Key_Event :: struct {
	chars:    string,
	typed:    string,
	key_code: u16,
	command:  bool,
	control:  bool,
	option:   bool,
	shift:    bool,
	extra:    bool,
	repeat:   bool,
}

// Exact chord match on logical ASCII j/J. Option or any extra modifier rejects.
classify :: proc(ev: Key_Event) -> Chord {
	if !ev.command || ev.option || ev.extra || len(ev.chars) != 1 {
		return .None
	}
	if ev.chars[0] != 'j' && ev.chars[0] != 'J' {
		return .None
	}
	switch {
	case !ev.control && !ev.shift:
		return .Word
	case !ev.control && ev.shift:
		return .Line
	case ev.control && !ev.shift:
		return .Char
	}
	return .Char_Row
}

// Escape or Ctrl-[ without Command.
is_escape :: proc(ev: Key_Event) -> bool {
	if ev.command {
		return false
	}
	if ev.key_code == KEY_ESCAPE {
		return true
	}
	if len(ev.chars) == 1 && ev.chars[0] == 0x1b {
		return true
	}
	return ev.control && ev.chars == "["
}

// Exactly one printable scalar from the typed characters (plain or shifted). Control,
// Command, Option, function keys, empty (dead key), malformed and multi-scalar strings do
// not decode. Nothing is truncated.
decode_scalar :: proc(ev: Key_Event) -> (r: rune, ok: bool) {
	if ev.command || ev.control || ev.option || ev.extra {
		return 0, false
	}
	s := ev.typed
	if len(s) == 0 || !utf8.valid_string(s) || utf8.rune_count_in_string(s) != 1 {
		return 0, false
	}
	r, _ = utf8.decode_rune_in_string(s)
	if r < 0x20 || r == 0x7f || (r >= 0x80 && r <= 0x9f) || (r >= PRIVATE_FIRST && r <= PRIVATE_LAST) {
		return 0, false
	}
	return r, hop.valid_scalar(r)
}

kind_of :: proc(c: Chord) -> hop.Kind {
	switch c {
	case .None, .Word:
		return .Word
	case .Line:
		return .Line
	case .Char, .Char_Row:
		return .Char
	}
	return .Word
}

// Start eligibility of the Vim state. Disabled Vim always allows. Visual, Visual_Line,
// Operator_Pending, a prompt or a pending prefix or count refuse.
vim_allows_start :: proc(enabled: bool, mode: vim.Mode, prompt: bool, pending: int) -> bool {
	if !enabled {
		return true
	}
	if prompt || pending > 0 {
		return false
	}
	switch mode {
	case .Normal, .Insert, .Replace:
		return true
	case .Visual, .Visual_Line, .Operator_Pending:
		return false
	}
	return false
}

// ---- decision ----------------------------------------------------------------------------

// All facts are sampled live, before anything executes.
Facts :: struct {
	has_event:    bool, // non-nil NSEvent
	alive:        bool, // host live, attached, session healthy
	nested:       bool, // a key delivery is already running
	busy:         bool, // a native text hook or an editing command is running
	focused:      bool, // window active and scene focus on the editor
	equivalent:   bool, // a performKeyEquivalent: probe rather than a keyDown:
	chord:        Chord,
	command:      bool, // Command held (including the chords)
	escape:       bool,
	scalar:       bool, // typed characters decode to exactly one allowed scalar
	repeat:       bool,
	owned_repeat: bool, // repeat of the physical key whose first press Hop consumed
	active:       bool, // the controller is not Idle
	start_ok:     bool, // permission: no mark, no pending native command, compatible Vim state
}

Decision :: enum u8 {
	Pass, // not Hop's: the ordinary path runs unchanged
	Consume, // swallowed, nothing else runs, no Hop mutation
	Start,
	Feed,
	Cancel, // cancel only the session and consume
	Cancel_Command, // cancel the session, then the ordinary command mapping runs once
}

decide :: proc(f: Facts) -> Decision {
	if !available(f) {
		return .Pass
	}
	if f.owned_repeat {
		return .Consume
	}
	if f.chord != .None {
		if f.repeat {
			return .Consume
		}
		if !f.start_ok {
			return .Cancel if f.active else .Consume
		}
		return .Start
	}
	if f.equivalent && !f.command {
		return .Pass // a non-Command equivalent probe never feeds a key
	}
	if !f.active {
		return .Pass
	}
	if f.command {
		return .Cancel_Command
	}
	if f.escape {
		return .Cancel
	}
	if !f.start_ok {
		return .Cancel // permission (mark, pending native command, Vim state) changed: never feed
	}
	if f.scalar {
		return .Feed
	}
	return .Cancel
}

// Whether the physical key is recorded as consumed (its repeats are suppressed).
owns_key :: proc(d: Decision) -> bool {
	switch d {
	case .Start, .Feed, .Cancel:
		return true
	case .Pass, .Consume, .Cancel_Command:
		return false
	}
	return false
}

// The physical key whose first press Hop consumed. Its auto-repeats are swallowed, also
// after a terminal jump, miss or cancellation, until a fresh (non-repeat) delivery releases
// it. Ordinary typing repeats are never affected.
Own :: struct {
	code:  u16,
	valid: bool,
}

// Read-only: whether this event repeats the consumed physical key. Mutates nothing, so it can
// be sampled into the facts before availability is known.
owned_repeat_of :: proc(o: Own, ev: Key_Event) -> bool {
	return ev.repeat && o.valid && o.code == ev.key_code
}

// Whether any Hop state may change for these facts (the availability gate of `decide`).
// Detached, nil, failed, dead, nested, busy or unfocused deliveries mutate nothing.
available :: proc(f: Facts) -> bool {
	return f.has_event && f.alive && !f.nested && !f.busy && f.focused
}

// Call once per delivery after `decide`, with the same facts. An unavailable delivery and a
// non-Command `performKeyEquivalent:` probe that passes (the same event reaches keyDown: next)
// leave the guard untouched. Any other fresh press releases the consumed key, then a decision
// that consumes a fresh key records it.
own_end :: proc(o: ^Own, f: Facts, d: Decision, ev: Key_Event) {
	if !available(f) || (d == .Pass && f.equivalent) {
		return
	}
	if !ev.repeat {
		o.valid = false
	}
	if owns_key(d) || (d == .Consume && !ev.repeat) {
		o.code = ev.key_code
		o.valid = true
	}
}

// ---- bounded retirement ------------------------------------------------------------------

// True when encoding the next frame would retire cached label sprites (the raster scale, font
// or size changed since the cache was built, or the glyph cache is full) while earlier frames
// are still in flight. The controller frees retired sprites only at zero outstanding frames, so
// the host must defer such a draw and let the frames drain: retirement storage then stays at
// most one rebuild. Only a Choosing session builds the cache.
retirement_blocked :: proc(c: ^hop.Controller, v: ^mv.View) -> bool {
	if c.outstanding <= 0 || hop.controller_phase(c) != .Choosing || len(c.glyphs) == 0 {
		return false
	}
	if len(c.glyphs) >= hop.MAX_GLYPHS {
		return true
	}
	return c.cache_set && (c.cache_scale != v.scale || c.cache_font != v.font_gen || c.cache_size != mv.view_font_size(v))
}

// ---- observation -------------------------------------------------------------------------

View :: struct {
	phase:    hop.Phase,
	kind:     hop.Kind,
	row_only: bool,
	used:     uint,
	live:     uint, // remaining labels while Choosing
}

observe :: proc(c: ^hop.Controller) -> (v: View) {
	v.phase = hop.controller_phase(c)
	if v.phase == .Idle {
		return
	}
	v.kind = c.s.kind
	switch v.phase {
	case .Idle:
	case .Await_Query:
		v.row_only = c.s.scan.cursor_row_only
	case .Choosing:
		v.used = c.s.used
		if c.s.hi > c.s.lo {
			v.live = c.s.hi - c.s.lo
		}
	}
	return
}

prompt_text :: proc(v: View) -> string {
	if v.phase != .Await_Query {
		return ""
	}
	return PROMPT_ROW if v.row_only else PROMPT_CHAR
}

// ---- application -------------------------------------------------------------------------

Step :: struct {
	decision: Decision,
	consumed: bool, // the delivery belongs to Hop (or was swallowed)
	outcome:  hop.Outcome,
	err:      hop.Error,
	before:   View,
	after:    View,
	changed:  bool, // presentation changed: title, labels, jump or removal
}

// One controller transition for a decision. `r` is the decoded scalar (Feed only). The
// controller must already hold fresh geometry for `params` (the host ensures it).
apply :: proc(c: ^hop.Controller, d: Decision, chord: Chord, r: rune, params: mv.Prepare_Params) -> (s: Step) {
	s.decision = d
	s.before = observe(c)
	switch d {
	case .Pass:
		s.after = s.before
		return
	case .Consume:
		s.consumed = true
	case .Start:
		s.consumed = true
		s.outcome, s.err = hop.controller_start(c, kind_of(chord), params, chord == .Char_Row)
	case .Feed:
		s.consumed = true
		s.outcome, s.err = hop.controller_feed(c, r, params)
	case .Cancel, .Cancel_Command:
		s.consumed = d == .Cancel
		s.outcome = hop.controller_cancel(c)
	}
	s.after = observe(c)
	s.changed = s.before != s.after || s.outcome.redraw || s.outcome.selection_changed
	return
}

// Drops a session whose snapshot no longer matches the live host facts. Returns whether the
// presentation changed. Cancelling an idle controller is harmless.
sync :: proc(c: ^hop.Controller, params: mv.Prepare_Params) -> (s: Step) {
	s.before = observe(c)
	if s.before.phase == .Idle {
		s.after = s.before
		return
	}
	redraw := hop.controller_sync(c, params)
	s.after = observe(c)
	s.outcome.redraw = redraw
	s.changed = s.before != s.after || redraw
	return
}

// Unconditional cancellation (blur, resize, pointer, wheel, command, teardown).
cancel :: proc(c: ^hop.Controller) -> Step {
	return apply(c, .Cancel_Command, .None, 0, {})
}
