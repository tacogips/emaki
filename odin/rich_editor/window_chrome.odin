#+build darwin
package rich_editor

// Fixed controls above the panel in the editor window. Main thread only. The chrome draws
// with its own GPU resources into the frame of the panel and may own host state of its own.

import "../key_rules"
import "base:intrinsics"
import "core:strings"
import "core:unicode/utf8"
import NS "core:sys/darwin/Foundation"
import ime "../../vendor/gekko/ime"
import gm "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"

Window_Chrome :: struct {
	user:    rawptr,
	open:    proc(user: rawptr, p: ^Panel, w: ^window.Window, r: ^gm.Renderer) -> bool,
	encode:  proc(user: rawptr, cmd: ^gm.Command, pass: ^gm.Pass, pixels: [2]int, logical: [2]f64) -> bool,
	retired: proc(user: rawptr), // once per successful encode, after completion or abandonment
	pointer: proc(user: rawptr, event: Event) -> (owned: bool, result: Result),
	key:     proc(user: rawptr, key: string, mods: window.Modifiers, repeat: bool) -> (owned: bool, result: Result),
	service: proc(user: rawptr) -> Result,
	pending: proc(user: rawptr) -> bool,
	close:   proc(user: rawptr), // before the renderer and the view go away
	movies:  Window_Movies,
}

// run_chrome_window is run_window with fixed controls. The panel, the chrome user and the
// client contexts must outlive the call.
run_chrome_window :: proc(p: ^Panel, config: window.Config, client: Client, chrome: Window_Chrome) -> (window.Result, Error) {
	if chrome.user == nil || chrome.open == nil || chrome.encode == nil || chrome.retired == nil ||
	   chrome.pointer == nil || chrome.key == nil || chrome.service == nil || chrome.pending == nil ||
	   chrome.close == nil || !movies_valid(chrome.movies) {
		return window.Result{failure = .Bad_Config}, .Invalid
	}
	return run_window_impl(p, config, client, nil, nil, chrome = chrome)
}

// Names a key event for the chrome: the editing keys by code, everything else by the
// character without modifiers.
@(private)
chrome_key_name :: proc(code: u16, chars: string) -> string {
	switch code {
	case 36, 76:
		return "enter"
	case 48:
		return "tab"
	case 49:
		return "space"
	case 53:
		return "escape"
	case 123:
		return "left"
	case 124:
		return "right"
	case 125:
		return "down"
	case 126:
		return "up"
	}
	return strings.to_lower(chars, context.temp_allocator)
}

// Offers one native key to the chrome unless a composition owns the keyboard.
@(private)
chrome_route :: proc(h: ^Host, event: rawptr, state: ime.Key_State) -> (owned: bool) {
	if h.chrome.key == nil || h.failed || h.bridge.in_delivery || h.panel.comp.active ||
	   !h.bridge.inited || ime.has_marked_text(&h.bridge.session) {
		return false
	}
	mods := window.modifiers_from_flags(state.flags)
	chars: string
	bytes: [4]u8
	if .Command in mods || .Control in mods {
		if r, ok := key_rules.command_character(event); ok {
			encoded, width := utf8.encode_rune(r)
			bytes = encoded
			chars = string(bytes[:width])
		}
	} else {
		chars = event_characters(event)
	}
	name := chrome_key_name(state.key_code, chars)
	if name == "" {return false}
	resample(h)
	taken, r := h.chrome.key(h.chrome.user, name, mods, state.is_repeat)
	if !taken {return false}
	settle(h, r)
	return true
}

// The plain key for unmodified chrome input.
@(private)
event_characters :: proc(event: rawptr) -> string {
	if event == nil {return ""}
	// plain key: chrome receives the plain layout without Command or Control.
	chars := intrinsics.objc_send(^NS.String, (^NS.Object)(event), "charactersIgnoringModifiers")
	return chars->odinString() if chars != nil else ""
}

@(private)
window_command_name :: proc(event: rawptr, code: u16) -> string {
	if code == window.KEY_RETURN || code == window.KEY_KEYPAD_ENTER {return "enter"}
	r, ok := key_rules.command_character(event)
	if !ok {return ""}
	switch r {
	case 's': return "s"
	case 'b': return "b"
	case 'i': return "i"
	case 'u': return "u"
	case 'a': return "a"
	case 'c': return "c"
	case 'x': return "x"
	case 'v': return "v"
	case 'z': return "z"
	}
	return ""
}
