#+build darwin
package emaki_workspace_host

import "core:unicode/utf8"
import ci "../code_input"
import ce "../code_editor"
import "../readline"
import ed "../editor"
import re "../rich_editor"
import sw "../strip_window"

// The pane keeps its fields. The shared editor operates on a borrowed view.
code_host_refs :: proc(b: ^Pane_Box) -> ce.Host_Refs {
	return {
		engine = &b.eng,
		hop = &b.hop,
		format_note = b.format_note[:],
		format_note_len = &b.format_note_len,
		format_rev = &b.format_rev,
		composing = code_composing(b),
		allocator = b.allocator,
	}
}

code_key_mods :: proc(mods: sw.Mods) -> ci.Key_Mods {
	return {cmd = .Command in mods, ctrl = .Control in mods, alt = .Option in mods, shift = .Shift in mods}
}

// The strip and workspace focus gates run before the command. Keep recognized
// shortcuts consumed even when no edit is possible, so AppKit cannot retry them
// against a different responder.
code_shortcut :: proc(b: ^Pane_Box, ev: sw.Key_Event, clip: re.Clipboard) -> sw.Reply {
	if ev.mods != {.Command} && ev.mods != {.Command,.Shift} {return {}}
	key := ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
	// Shift belongs only to Format and Redo here.
	if .Shift in ev.mods && key != 'f' && key != 'z' {return {}}
	bytes, width := utf8.encode_rune(key)
	command, ok := ci.map_keystroke(string(bytes[:width]), code_key_mods(ev.mods), false, false)
	if !ok {return {}}
	if command.kind == .Format {return code_format(b)}
	changed, err := ci.apply_command_with_clipboard(&b.eng, command,
		{user = clip.user, read = clip.read, write = clip.write}, b.allocator)
	if err != .None {fail(b.ws,.Component)}
	return {handled=true,damage=changed}
}

code_readline :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	key := ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
	if len(readline.command(key)) == 0 {return {}}
	bytes, width := utf8.encode_rune(key)
	command, ok := ci.map_keystroke(string(bytes[:width]), {ctrl = true, shift = .Shift in ev.mods}, false, true)
	if !ok {return {}}
	changed, err := ci.apply_command(&b.eng, command, b.allocator)
	if err != .None {fail(b.ws,.Component)}
	if changed {ed.engine_scroll_to_caret(&b.eng)}
	return {handled=true,damage=changed}
}

code_format :: proc(b: ^Pane_Box) -> sw.Reply {
	out := ce.format_document(code_host_refs(b))
	if out.err != .None {fail(b.ws,.Component)}
	return {handled=out.handled,damage=out.damage}
}

code_format_note :: proc(b: ^Pane_Box) -> string {
	return ce.diagnostic_text(code_host_refs(b))
}
