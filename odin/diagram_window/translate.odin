#+build darwin
package emaki_diagram_window

// Pure translation of native window events into semantic diagram_input events and host
// commands. Nothing here touches AppKit state, the session or the controller: the host
// supplies the facts (draft active, Space held, committed characters) and receives a plan.
//
// Key codes are hardware (ANSI layout) virtual key codes, so shortcuts do not depend on the
// active input source. Characters come only from the event the host copies for the call.

import "core:math"
import "core:unicode/utf8"
import input "../diagram_input"
import window "../../vendor/gekko/window"

KC_A :: u16(0)
KC_S :: u16(1)
KC_H :: u16(4)
KC_Z :: u16(6)
KC_V :: u16(9)
KC_1 :: u16(18)
KC_2 :: u16(19)
KC_3 :: u16(20)
KC_4 :: u16(21)
KC_EQUAL :: u16(24)
KC_MINUS :: u16(27)
KC_0 :: u16(29)
KC_RBRACKET :: u16(30)
KC_LBRACKET :: u16(33)
KC_RETURN :: u16(36)
KC_KEYPAD_ENTER :: u16(76)
KC_SPACE :: u16(49)
KC_BACKSPACE :: u16(51)
KC_ESCAPE :: u16(53)
KC_FORWARD_DELETE :: u16(117)

LINE_SCROLL_POINTS :: 40.0
MAX_COORD :: 1.0e7
MAX_SCROLL :: 1.0e6

Plan_Kind :: enum u8 {
	None,
	Command, // a semantic Key_Event
	Text, // committed label characters
	Save,
	Tool,
	Cycle, // next or previous catalog shape
}

Key_Plan :: struct {
	kind:     Plan_Kind,
	cmd:      input.Command,
	tool:     input.Tool_Kind,
	delta:    int,
	text:     string, // borrowed from the caller's characters
	mutating: bool, // blocked in read-only mode
	consume:  bool, // the host reports the key as handled
}

// Printable committed text: valid UTF-8, no controls, no AppKit function-key private use
// characters, no replacement characters.
text_printable :: proc(s: string) -> bool {
	if len(s) == 0 || !utf8.valid_string(s) {
		return false
	}
	for r in s {
		if r < 0x20 || r == 0x7f || (r >= 0x80 && r <= 0x9f) || (r >= 0xF700 && r <= 0xF8FF) || r == 0xFFFD {
			return false
		}
	}
	return true
}

command_plan :: proc(cmd: input.Command, mutating: bool) -> Key_Plan {
	return Key_Plan{kind = .Command, cmd = cmd, mutating = mutating, consume = true}
}

// Plans one key event. `drafting` gives the draft first refusal and suppresses document and
// tool shortcuts. A nil event (empty `chars`), function keys and modified shortcuts never
// become label text.
plan_key :: proc(k: window.Key, chars: string, drafting: bool, space_held: bool) -> Key_Plan {
	none := Key_Plan{}
	switch k.kind {
	case .Flags_Changed:
		return none
	case .Up:
		if k.key_code == KC_SPACE && space_held {
			return command_plan(.Space_Up, false)
		}
		return none
	case .Down:
	}
	mods := k.modifiers
	cmdish := .Command in mods || .Control in mods
	if drafting {
		switch k.key_code {
		case KC_RETURN, KC_KEYPAD_ENTER:
			if !cmdish {
				return command_plan(.Enter, true)
			}
		case KC_ESCAPE:
			return command_plan(.Escape, false)
		case KC_BACKSPACE:
			if !cmdish {
				return command_plan(.Backspace, true)
			}
		}
		if !cmdish && .Function not_in mods && text_printable(chars) {
			return Key_Plan{kind = .Text, text = chars, mutating = true, consume = true}
		}
		return Key_Plan{consume = true} // swallowed: no shortcut reaches the document while drafting
	}
	if k.key_code == KC_SPACE {
		if cmdish {
			return none
		}
		if k.is_repeat {
			return Key_Plan{consume = true}
		}
		return command_plan(.Space_Down, false)
	}
	if k.key_code == KC_ESCAPE {
		return command_plan(.Escape, false)
	}
	if cmdish {
		switch k.key_code {
		case KC_A:
			return command_plan(.Select_All, false)
		case KC_Z:
			if .Shift in mods {
				return command_plan(.Redo, true)
			}
			return command_plan(.Undo, true)
		case KC_S:
			if k.is_repeat {
				return Key_Plan{consume = true} // once per press
			}
			return Key_Plan{kind = .Save, consume = true}
		case KC_BACKSPACE, KC_FORWARD_DELETE:
			return command_plan(.Delete, true)
		}
		return none
	}
	if .Option in mods {
		return none
	}
	switch k.key_code {
	case KC_BACKSPACE, KC_FORWARD_DELETE:
		return command_plan(.Delete, true)
	case KC_1:
		return Key_Plan{kind = .Tool, tool = .Select, consume = true}
	case KC_2:
		return Key_Plan{kind = .Tool, tool = .Insert, mutating = true, consume = true}
	case KC_3:
		return Key_Plan{kind = .Tool, tool = .Connect_Straight, mutating = true, consume = true}
	case KC_4:
		return Key_Plan{kind = .Tool, tool = .Connect_Orthogonal, mutating = true, consume = true}
	case KC_LBRACKET:
		return Key_Plan{kind = .Cycle, delta = -1, mutating = true, consume = true}
	case KC_RBRACKET:
		return Key_Plan{kind = .Cycle, delta = 1, mutating = true, consume = true}
	case KC_H:
		return command_plan(.Flip_H, true)
	case KC_V:
		return command_plan(.Flip_V, true)
	case KC_MINUS:
		return command_plan(.Zoom_Out, false)
	case KC_EQUAL:
		return command_plan(.Zoom_In, false)
	case KC_0:
		return command_plan(.Fit, false)
	}
	return none
}

// Signed, normalized scroll: both native deltas are negated, line units are multiplied by
// 40 points and precise deltas are kept. Command or Control selects wheel zoom at the
// cursor. Nonfinite or absurd samples are rejected.
plan_scroll :: proc(e: window.Scroll) -> (w: input.Wheel, ok: bool) {
	if !finite64(e.x) || !finite64(e.y) || !finite64(e.dx) || !finite64(e.dy) {
		return {}, false
	}
	if abs(e.x) > MAX_COORD || abs(e.y) > MAX_COORD {
		return {}, false
	}
	scale := 1.0 if e.precise else LINE_SCROLL_POINTS
	dx := -e.dx * scale
	dy := -e.dy * scale
	if !finite64(dx) || !finite64(dy) || abs(dx) > MAX_SCROLL || abs(dy) > MAX_SCROLL {
		return {}, false
	}
	return input.Wheel{pos = {e.x, e.y}, delta = {dx, dy}, zoom = .Command in e.modifiers || .Control in e.modifiers}, true
}

finite64 :: proc(v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

// A pointer sample in logical canvas points, or false when it is unusable.
point_ok :: proc(x, y: f64) -> bool {
	return finite64(x) && finite64(y) && abs(x) <= MAX_COORD && abs(y) <= MAX_COORD
}

canvas_contains :: proc(x, y, w, h: f64) -> bool {
	return x >= 0 && x < w && y >= 0 && y < h
}

metrics_ok :: proc(m: window.Metrics) -> bool {
	return finite64(m.width) && finite64(m.height) && finite64(m.scale) && m.width > 0 && m.height > 0 && m.scale > 0 && m.pixel_w >= 1 && m.pixel_h >= 1
}
