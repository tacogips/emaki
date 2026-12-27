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
		if k.key_code == window.KEY_SPACE && space_held {
			return command_plan(.Space_Up, false)
		}
		return none
	case .Down:
	}
	mods := k.modifiers
	cmdish := .Command in mods || .Control in mods
	if drafting {
		switch k.key_code {
		case window.KEY_RETURN, window.KEY_KEYPAD_ENTER:
			if !cmdish {
				return command_plan(.Enter, true)
			}
		case window.KEY_ESCAPE:
			return command_plan(.Escape, false)
		case window.KEY_DELETE:
			if !cmdish {
				return command_plan(.Backspace, true)
			}
		}
		if !cmdish && .Function not_in mods && text_printable(chars) {
			return Key_Plan{kind = .Text, text = chars, mutating = true, consume = true}
		}
		return Key_Plan{consume = true} // swallowed: no shortcut reaches the document while drafting
	}
	if k.key_code == window.KEY_SPACE {
		if cmdish {
			return none
		}
		if k.is_repeat {
			return Key_Plan{consume = true}
		}
		return command_plan(.Space_Down, false)
	}
	if k.key_code == window.KEY_ESCAPE {
		return command_plan(.Escape, false)
	}
	if cmdish {
		switch k.key_code {
		case window.KEY_A:
			return command_plan(.Select_All, false)
		case window.KEY_Z:
			if .Shift in mods {
				return command_plan(.Redo, true)
			}
			return command_plan(.Undo, true)
		case window.KEY_S:
			if k.is_repeat {
				return Key_Plan{consume = true} // once per press
			}
			return Key_Plan{kind = .Save, consume = true}
		case window.KEY_DELETE, window.KEY_FORWARD_DELETE:
			return command_plan(.Delete, true)
		}
		return none
	}
	if .Option in mods {
		return none
	}
	switch k.key_code {
	case window.KEY_DELETE, window.KEY_FORWARD_DELETE:
		return command_plan(.Delete, true)
	case window.KEY_1:
		return Key_Plan{kind = .Tool, tool = .Select, consume = true}
	case window.KEY_2:
		return Key_Plan{kind = .Tool, tool = .Insert, mutating = true, consume = true}
	case window.KEY_3:
		return Key_Plan{kind = .Tool, tool = .Connect_Straight, mutating = true, consume = true}
	case window.KEY_4:
		return Key_Plan{kind = .Tool, tool = .Connect_Orthogonal, mutating = true, consume = true}
	case window.KEY_LEFT_BRACKET:
		return Key_Plan{kind = .Cycle, delta = -1, mutating = true, consume = true}
	case window.KEY_RIGHT_BRACKET:
		return Key_Plan{kind = .Cycle, delta = 1, mutating = true, consume = true}
	case window.KEY_H:
		return command_plan(.Flip_H, true)
	case window.KEY_V:
		return command_plan(.Flip_V, true)
	case window.KEY_MINUS:
		return command_plan(.Zoom_Out, false)
	case window.KEY_EQUAL:
		return command_plan(.Zoom_In, false)
	case window.KEY_0:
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

// The native magnification is the relative change of one event, so the factor is 1 + m and the
// controller's logarithmic increment is ln(1 + m), as in the Rust canvas. At or below -1 no
// positive factor exists.
plan_pinch :: proc(x, y, magnification: f64) -> (p: input.Pinch, ok: bool) {
	if !point_ok(x, y) || !finite64(magnification) || magnification <= -1 {
		return {}, false
	}
	return input.Pinch{pos = {x, y}, delta = math.log1p(magnification)}, true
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
