package list_nav

// Keyboard behavior shared by single-line search inputs and result lists.
//
// Gekko only delivers events. A host adapter maps its logical key names
// ("up", "down", "enter", everything else) to Key, ORs the four modifier bits
// into `modified`, reads the IME composition state and calls list_key before
// the editor can consume the event. Hosts keep their own filtering, row
// identity, focus, stale-generation, horizontal arrow, open and error policy.
//
// Everything here is pure: no imports, allocation, context, state or
// callbacks. Strings are borrowed read-only until return. Absence is nil (the
// zero value of Maybe(int)); a present zero is row zero. Every failed row
// result is (0, false); read `index` only on success.
//
// Origin: crates/emaki-gpui/src/kit/list_nav.rs at
// 6937479572a8e8fa83aecd514469fa73a44d409d (list_key, step_index,
// activation_target). Valid-input semantics are unchanged.

Key :: enum u8 {
	Other, // horizontal arrows, characters, editor shortcuts, anything unknown
	Up,
	Down,
	Enter,
}

Command :: enum u8 {
	Pass, // not ours: leave the event to the IME or the editor
	Up,
	Down,
	Activate,
}

// The first matching rule wins:
//   composing (any key, any modifiers)  -> Pass, the IME owns it
//   Enter, any modifiers                -> Activate, never a newline in a
//                                          single-line input
//   Up or Down without modifiers        -> Up or Down
//   otherwise                           -> Pass (modified arrows and editor
//                                          shortcuts stay with the editor)
list_key :: proc "contextless" (key: Key, modified, composing: bool) -> Command {
	if composing {
		return .Pass
	}
	switch key {
	case .Enter:
		return .Activate
	case .Up, .Down:
		if modified {
			return .Pass
		}
		if key == .Up {
			return .Up
		}
		return .Down
	case .Other:
	}
	return .Pass
}

// Moves a selection one row within 0..<n, without wrapping, clamping at both
// ends. No row exists when n <= 0. A missing or negative `current` is
// unselected: forward picks row 0, backward the last row. A stale index at or
// above n lands on the last row in either direction. Every addition and
// subtraction is guarded by a comparison, so no value, including min(int) and
// max(int), can overflow.
//
// Intentional correction to the Rust original, which was only defined for
// valid input: `(i + 1).min(len - 1)` overflows at usize::MAX and
// `i.saturating_sub(1)` leaves a stale high index outside the list (9 up with
// three rows gave 8). Here 9 up with three rows gives 2. Absent and in-range
// inputs behave exactly as before.
step_index :: proc "contextless" (current: Maybe(int), n: int, forward: bool) -> (index: int, ok: bool) {
	if n <= 0 {
		return 0, false
	}
	last := n - 1
	i, present := current.?
	if !present || i < 0 {
		if forward {
			return 0, true
		}
		return last, true
	}
	if i >= n {
		return last, true
	}
	if forward {
		if i == last {
			return last, true
		}
		return i + 1, true
	}
	if i == 0 {
		return 0, true
	}
	return i - 1, true
}

// The row Enter activates from a search input, for callers that decided
// equality and emptiness themselves (for example after normalizing a query).
//   matches   the rows on screen belong to the committed input; the caller
//             includes any freshness or generation gate
//   nonempty  the typed query is nonempty under the caller's equality policy
// 1. No row unless matches and n > 0, whatever the selection.
// 2. A present 0 <= selected < n wins, even for an empty query.
// 3. Otherwise row 0 for a nonempty query. An invalid selection never
//    activates by itself.
// 4. Otherwise no row.
activation_target_flags :: proc "contextless" (matches, nonempty: bool, selected: Maybe(int), n: int) -> (index: int, ok: bool) {
	if !matches || n <= 0 {
		return 0, false
	}
	if i, present := selected.?; present && i >= 0 && i < n {
		return i, true
	}
	if nonempty {
		return 0, true
	}
	return 0, false
}

// activation_target_flags for exact byte equality: the full strings are
// compared, including embedded zero bytes. No trimming, case folding,
// decoding or Unicode normalization (composed and decomposed forms differ).
// The caller must already have passed its own generation check.
activation_target :: proc "contextless" (query, shown_query: string, selected: Maybe(int), n: int) -> (index: int, ok: bool) {
	return activation_target_flags(query == shown_query, len(query) != 0, selected, n)
}
