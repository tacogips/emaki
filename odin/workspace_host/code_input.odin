#+build darwin
package emaki_workspace_host

import "core:fmt"
import format "../format"
import "../document"
import "../readline"
import ed "../editor"
import re "../rich_editor"
import sw "../strip_window"

// The strip and workspace focus gates run before the command. Keep recognized
// shortcuts consumed even when no edit is possible, so AppKit cannot retry them
// against a different responder.
code_shortcut :: proc(b: ^Pane_Box, ev: sw.Key_Event, clip: re.Clipboard) -> sw.Reply {
	if ev.mods != {.Command} && ev.mods != {.Command,.Shift} {return {}}
	key := ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
	shift := .Shift in ev.mods
	if shift && key == 'f' {return code_format(b)}
	if shift && key != 'z' {return {}}
	e := &b.eng
	read_only := ed.engine_is_read_only(e)
	done := sw.Reply{handled=true}
	changed: bool
	err: ed.Error
	switch key {
	case 'a':
		ed.engine_select_all(e)
		ed.engine_scroll_to_caret(e)
		changed = true
	case 'z':
		if read_only {return done}
		if shift {
			changed,err = ed.engine_redo(e)
		} else {
			changed,err = ed.engine_undo(e)
		}
	case 'c','x':
		if key == 'x' && read_only {return done}
		value := ed.engine_selected_text(e)
		if len(value) == 0 || clip.write == nil || !clip.write(clip.user,value) {return done}
		if key == 'c' {return done}
		changed,err = ed.engine_delete_backward(e)
	case 'v':
		if read_only || clip.read == nil {return done}
		value,present,ok := clip.read(clip.user)
		if !ok || !present || len(value) == 0 {return done}
		changed,err = ed.engine_paste_text(e,value)
	case:
		return {}
	}
	if err != .None {fail(b.ws,.Component)}
	return {handled=true,damage=changed}
}

code_readline :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	key := ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
	name := readline.command(key)
	e := &b.eng
	extend := .Shift in ev.mods
	changed := true
	err: ed.Error
	switch name {
	case "home": ed.engine_move_line_start(e,extend)
	case "end": ed.engine_move_line_end(e,extend)
	case "left": ed.engine_move_left(e,extend)
	case "right": ed.engine_move_right(e,extend)
	case "up": ed.engine_move_up(e,extend)
	case "down": ed.engine_move_down(e,extend)
	case "backspace": changed,err = ed.engine_delete_backward(e)
	case "delete": changed,err = ed.engine_delete_forward(e)
	case "kill-end","kill-start","delete-word":
		from,to,event := readline.deletion(ed.engine_doc(e),ed.engine_selection(e),name)
		if from == to {return {handled=true}}
		changed,err = ed.engine_apply_edit(e,{from,to,""},document.selection_cursor(from),event,true)
	case: return {}
	}
	if err != .None {fail(b.ws,.Component)}
	if changed {ed.engine_scroll_to_caret(e)}
	return {handled=true,damage=changed}
}

// Formatting observes the whole document. A diagnostic belongs to the
// input revision only. Never replace malformed JSON with a partial result.
code_format :: proc(b: ^Pane_Box) -> sw.Reply {
	e := &b.eng
	if ed.engine_is_read_only(e) {return {handled=true}}
	src := ed.engine_text(e)
	out,diag := format.format_document_checked(ed.engine_language(e),src,b.allocator)
	defer format.output_destroy(&out)
	was_visible := len(code_format_note(b)) > 0
	b.format_note_len = 0
	if diag.status != .None {
		note := fmt.bprintf(b.format_note[:],"Byte %d · %s",diag.offset,diag.message)
		b.format_note_len = len(note)
		b.format_rev = ed.engine_revision(e)
		return {handled=true,damage=true}
	}
	text := format.output_string(&out)
	if text == src {return {handled=true,damage=was_visible}}
	changed,err := ed.engine_apply_edit(e,{0,uint(len(src)),text},
		document.selection_cursor(uint(len(text))),.Input_Type,true)
	if err != .None {fail(b.ws,.Component)}
	if changed {ed.engine_scroll_to_caret(e)}
	return {handled=true,damage=changed}
}

code_format_note :: proc(b: ^Pane_Box) -> string {
	if b.format_note_len == 0 || b.format_rev != ed.engine_revision(&b.eng) {return ""}
	return string(b.format_note[:b.format_note_len])
}
