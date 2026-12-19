#+build darwin
package emaki_workspace_host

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
