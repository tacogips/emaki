package list_nav_consumer

// An external host of emaki:list_nav, written the way the Bukko search panel
// and library will use it: the host adapter maps its logical key names and
// modifier bits, supplies a snapshot of composition and visible rows, and
// keeps its own policy (focus, horizontal arrows, stale generations, search,
// open, errors). The package only interprets keys and picks a candidate row.

import nav "emaki:list_nav"

Key_Event :: struct {
	name:                           string, // logical key name from the platform layer
	shift, control, alt, platform:  bool,
}

Host :: struct {
	query:     string, // committed input text
	shown:     string, // text the visible rows were searched for
	fresh:     bool, // host generation check: rows are the latest publication
	visible:   int, // rows on screen, not the total behind a reveal limit
	selected:  int, // host sentinel: negative means none
	composing: bool, // IME composition in progress
}

Decision_Kind :: enum u8 {
	Pass, // not claimed: the IME or the editor handles the event
	No_Target, // claimed, but no row: the host searches, reports stale or ignores
	Target, // claimed with a row the host may select or open
}

Decision :: struct {
	kind: Decision_Kind,
	row:  int,
	cmd:  nav.Command,
}

key_from_name :: proc "contextless" (name: string) -> nav.Key {
	switch name {
	case "up":
		return .Up
	case "down":
		return .Down
	case "enter":
		return .Enter
	}
	return .Other
}

// The panel's negative sentinel is absence for the package.
selection_of :: proc "contextless" (sentinel: int) -> Maybe(int) {
	if sentinel < 0 {
		return nil
	}
	return sentinel
}

decide :: proc "contextless" (h: ^Host, ev: Key_Event) -> Decision {
	modified := ev.shift || ev.control || ev.alt || ev.platform
	cmd := nav.list_key(key_from_name(ev.name), modified, h.composing)
	switch cmd {
	case .Pass:
		return {.Pass, 0, cmd}
	case .Up, .Down:
		row, ok := nav.step_index(selection_of(h.selected), h.visible, cmd == .Down)
		if !ok {
			return {.No_Target, 0, cmd}
		}
		return {.Target, row, cmd}
	case .Activate:
		row, ok := nav.activation_target_flags(h.fresh && h.query == h.shown, len(h.query) != 0, selection_of(h.selected), h.visible)
		if !ok {
			return {.No_Target, 0, cmd}
		}
		return {.Target, row, cmd}
	}
	return {.Pass, 0, cmd}
}

// The same activation for a host that compares normalized queries itself
// (Bukko filters on a normalized form). The package never normalizes.
activate_normalized :: proc "contextless" (equal_normalized, nonempty_normalized: bool, selected: Maybe(int), visible: int) -> Decision {
	row, ok := nav.activation_target_flags(equal_normalized, nonempty_normalized, selected, visible)
	if !ok {
		return {.No_Target, 0, .Activate}
	}
	return {.Target, row, .Activate}
}
