#+build darwin
package emaki_drawing_window

// Pure translation of native key events into host intents. Nothing here touches AppKit
// state, the document or the controller. Key codes are hardware (ANSI layout) virtual key
// codes, so shortcuts do not depend on the active input source. Key repeats are consumed
// and ignored; unrelated modifiers never trigger a shortcut.

import window "../../vendor/gekko/window"

KC_S :: u16(1)
KC_Z :: u16(6)
KC_Q :: u16(12)
KC_W :: u16(13)
KC_SPACE :: u16(49)
KC_ESCAPE :: u16(53)

Intent :: enum u8 {
	None,
	Save,
	Undo,
	Redo,
	Cancel,
	Space_Down,
	Space_Up,
	Close,
}

Key_Plan :: struct {
	intent:  Intent,
	consume: bool,
}

// The modifiers that decide a shortcut. Caps Lock, the numeric pad flag, Help and Function
// never change the meaning of a key here.
RELEVANT :: window.Modifiers{.Shift, .Control, .Option, .Command}

plan_key :: proc "contextless" (k: window.Key) -> Key_Plan {
	mods := k.modifiers & RELEVANT
	switch k.kind {
	case .Flags_Changed:
		return {}
	case .Up:
		if k.key_code == KC_SPACE {
			return {.Space_Up, true}
		}
		return {}
	case .Down:
		switch k.key_code {
		case KC_SPACE:
			if mods != {} {
				return {}
			}
			if k.is_repeat {
				return {.None, true}
			}
			return {.Space_Down, true}
		case KC_ESCAPE:
			if mods != {} {
				return {}
			}
			if k.is_repeat {
				return {.None, true}
			}
			return {.Cancel, true}
		case KC_S:
			if mods != {.Command} {
				return {}
			}
			if k.is_repeat {
				return {.None, true}
			}
			return {.Save, true}
		case KC_Z:
			if k.is_repeat && (mods == {.Command} || mods == {.Command, .Shift}) {
				return {.None, true}
			}
			if mods == {.Command} {
				return {.Undo, true}
			}
			if mods == {.Command, .Shift} {
				return {.Redo, true}
			}
			return {}
		case KC_W, KC_Q:
			if mods != {.Command} {
				return {}
			}
			if k.is_repeat {
				return {.None, true}
			}
			return {.Close, true}
		}
	}
	return {}
}
