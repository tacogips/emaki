// Package emaki_code_input is the portable keymap and edit command layer of the
// historical kit/input.rs at commit 6937479. It has no native or Gekko imports.
// proofs/Keymap.lean models the routing decisions proved here.
package emaki_code_input

import "core:unicode/utf8"
import "../readline"

Keymap_Profile :: enum u8 {
	Readline,
	Basic,
}

Key_Mods :: struct {
	cmd, ctrl, alt, shift: bool,
}

Edit_Command_Kind :: enum u8 {
	Insert,
	Backspace,
	Delete,
	Kill_To_Line_End,
	Kill_To_Line_Start,
	Delete_Word_Backward,
	Left,
	Right,
	Up,
	Down,
	Home,
	End,
	Select_All,
	Undo,
	Redo,
	Copy,
	Cut,
	Paste,
	Format,
	Escape,
	Vim_Key,
}

// `text` and `key` borrow the caller's key string or a static literal.
Edit_Command :: struct {
	kind:   Edit_Command_Kind,
	text:   string, // Insert
	extend: bool, // movements
	key:    string, // Vim_Key
	ctrl:   bool, // Vim_Key
}

NEWLINE :: "\n"
TAB :: "\t"
KEY_ESCAPE_NAME :: "escape"
KEY_ENTER_NAME :: "enter"
KEY_TAB_NAME :: "tab"
KEY_CTRL_ESCAPE_NAME :: "["

map_keystroke :: proc(key: string, mods: Key_Mods, vim_enabled, allows_text_input: bool) -> (Edit_Command, bool) {
	return map_keystroke_with_profile(key, mods, vim_enabled, allows_text_input, .Readline)
}

map_keystroke_with_profile :: proc(
	key: string,
	mods: Key_Mods,
	vim_enabled, allows_text_input: bool,
	profile: Keymap_Profile,
) -> (Edit_Command, bool) {
	letter, is_letter := ascii_lower(key)
	if mods.cmd {
		if !is_letter {return {}, false}
		switch letter {
		case 'f':
			if mods.shift {return {kind = .Format}, true}
		case 'a': return {kind = .Select_All}, true
		case 'z': return {kind = .Redo if mods.shift else .Undo}, true
		case 'c': return {kind = .Copy}, true
		case 'x': return {kind = .Cut}, true
		case 'v': return {kind = .Paste}, true
		}
		return {}, false
	}
	if vim_enabled && !allows_text_input {
		return {kind = .Vim_Key, key = key, ctrl = mods.ctrl}, true
	}
	if profile == .Readline && allows_text_input && mods.ctrl && !mods.alt && is_letter {
		if command, ok := readline_command(readline.command(rune(letter)), mods.shift); ok {
			return command, true
		}
	}
	switch key {
	case "backspace": return {kind = .Backspace}, true
	case "delete": return {kind = .Delete}, true
	case "left": return {kind = .Left, extend = mods.shift}, true
	case "right": return {kind = .Right, extend = mods.shift}, true
	case "up": return {kind = .Up, extend = mods.shift}, true
	case "down": return {kind = .Down, extend = mods.shift}, true
	case "home": return {kind = .Home, extend = mods.shift}, true
	case "end": return {kind = .End, extend = mods.shift}, true
	case KEY_ESCAPE_NAME: return {kind = .Escape}, true
	case KEY_ENTER_NAME:
		if allows_text_input {return {kind = .Insert, text = NEWLINE}, true}
	case KEY_TAB_NAME:
		if allows_text_input {return {kind = .Insert, text = TAB}, true}
	}
	if allows_text_input && !mods.ctrl && !mods.alt && printable_scalar(key) {
		return {kind = .Insert, text = key}, true
	}
	return {}, false
}

// The key-down policy of code_editor::key_down_command. Printable keys are left
// to the input method, so committed text is never inserted twice.
key_down_command :: proc(key: string, mods: Key_Mods, vim_enabled, allows_text_input: bool) -> (Edit_Command, bool) {
	if vim_enabled && !mods.cmd && (key == KEY_ESCAPE_NAME || (mods.ctrl && key == KEY_CTRL_ESCAPE_NAME)) {
		return {kind = .Vim_Key, key = KEY_ESCAPE_NAME}, true
	}
	command, ok := map_keystroke(key, mods, vim_enabled, allows_text_input)
	if !ok {return {}, false}
	if command.kind == .Insert && allows_text_input && !mods.cmd && !mods.ctrl && !mods.alt &&
	   command.text != NEWLINE && command.text != TAB {
		return {}, false
	}
	if command.kind == .Escape {return {}, false}
	return command, true
}

@(private)
readline_command :: proc(name: string, extend: bool) -> (Edit_Command, bool) {
	switch name {
	case "home": return {kind = .Home, extend = extend}, true
	case "end": return {kind = .End, extend = extend}, true
	case "right": return {kind = .Right, extend = extend}, true
	case "left": return {kind = .Left, extend = extend}, true
	case "up": return {kind = .Up, extend = extend}, true
	case "down": return {kind = .Down, extend = extend}, true
	case "backspace": return {kind = .Backspace}, true
	case "delete": return {kind = .Delete}, true
	case "kill-end": return {kind = .Kill_To_Line_End}, true
	case "kill-start": return {kind = .Kill_To_Line_Start}, true
	case "delete-word": return {kind = .Delete_Word_Backward}, true
	}
	return {}, false
}

// A single ASCII letter, lowercased.
@(private)
ascii_lower :: proc(key: string) -> (u8, bool) {
	if len(key) != 1 {return 0, false}
	c := key[0]
	if c >= 'A' && c <= 'Z' {c += 'a' - 'A'}
	return c, c >= 'a' && c <= 'z'
}

@(private)
printable_scalar :: proc(key: string) -> bool {
	r, width := utf8.decode_rune_in_string(key)
	if width == 0 || width != len(key) || (r == utf8.RUNE_ERROR && width == 1) {return false}
	return r >= 0x20 && r != 0x7f
}
