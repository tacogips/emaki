package emaki_code_input

import "../document"
import ed "../editor"
import "../format"
import "../readline"

Clipboard :: struct {
	user:  rawptr,
	read:  proc(user: rawptr) -> (text: string, present: bool, ok: bool),
	write: proc(user: rawptr, value: string) -> bool,
}

// Commands that a read-only document refuses. proofs/Keymap.lean proves the gate.
is_mutating :: proc "contextless" (kind: Edit_Command_Kind) -> bool {
	switch kind {
	case .Insert, .Backspace, .Delete, .Kill_To_Line_End, .Kill_To_Line_Start,
	     .Delete_Word_Backward, .Undo, .Redo, .Cut, .Paste, .Format:
		return true
	case .Left, .Right, .Up, .Down, .Home, .End, .Select_All, .Copy, .Escape, .Vim_Key:
		return false
	}
	return false
}

// Checked whole-document formatting as one undoable edit. A diagnostic or an
// already formatted document changes neither text nor history. The diagnostic
// message is static.
format_engine :: proc(e: ^ed.Engine, allocator := context.allocator) -> (changed: bool, diag: format.Diagnostic, err: ed.Error) {
	if ed.engine_is_read_only(e) {return}
	source := ed.engine_text(e)
	out: format.Output
	out, diag = format.format_document_checked(ed.engine_language(e), source, allocator)
	defer format.output_destroy(&out)
	if diag.status != .None {return}
	text := format.output_string(&out)
	if text == source {return}
	changed, err = ed.engine_apply_edit(e, {0, uint(len(source)), text},
		document.selection_cursor(uint(len(text))), .Input_Type, true)
	if changed {ed.engine_scroll_to_caret(e)}
	return
}

// Runs a command without a clipboard. Copy, Cut, Paste and Escape do nothing
// here. A read-only document refuses Vim keys too, because Vim undo would edit
// it. Read-only Vim navigation belongs to the reviewed modal allowlist.
apply_command :: proc(e: ^ed.Engine, command: Edit_Command, allocator := context.allocator) -> (changed: bool, err: ed.Error) {
	if ed.engine_is_read_only(e) && (is_mutating(command.kind) || command.kind == .Vim_Key) {return}
	switch command.kind {
	case .Insert: return ed.engine_insert_text(e, command.text)
	case .Backspace: return ed.engine_delete_backward(e)
	case .Delete: return ed.engine_delete_forward(e)
	case .Kill_To_Line_End: return delete_range(e, "kill-end")
	case .Kill_To_Line_Start: return delete_range(e, "kill-start")
	case .Delete_Word_Backward: return delete_range(e, "delete-word")
	case .Left: ed.engine_move_left(e, command.extend)
	case .Right: ed.engine_move_right(e, command.extend)
	case .Up: ed.engine_move_up(e, command.extend)
	case .Down: ed.engine_move_down(e, command.extend)
	case .Home: ed.engine_move_line_start(e, command.extend)
	case .End: ed.engine_move_line_end(e, command.extend)
	case .Select_All: ed.engine_select_all(e)
	case .Undo: return ed.engine_undo(e)
	case .Redo: return ed.engine_redo(e)
	case .Format:
		changed, _, err = format_engine(e, allocator)
		return
	case .Vim_Key:
		consumed, _, _, verr := ed.engine_handle_vim_key(e, command.key, command.ctrl)
		return consumed, verr
	case .Copy, .Cut, .Paste, .Escape:
		return
	}
	ed.engine_scroll_to_caret(e)
	return true, .None
}

apply_command_with_clipboard :: proc(
	e: ^ed.Engine,
	command: Edit_Command,
	clip: Clipboard,
	allocator := context.allocator,
) -> (changed: bool, err: ed.Error) {
	if ed.engine_is_read_only(e) && is_mutating(command.kind) {return}
	#partial switch command.kind {
	case .Copy, .Cut:
		value := ed.engine_selected_text(e)
		if len(value) == 0 || clip.write == nil || !clip.write(clip.user, value) {return}
		if command.kind == .Copy {return}
		return ed.engine_delete_backward(e)
	case .Paste:
		if clip.read == nil {return}
		value, present, ok := clip.read(clip.user)
		if !ok || !present || len(value) == 0 {return}
		return ed.engine_paste_text(e, value)
	}
	return apply_command(e, command, allocator)
}

// One atomic readline kill. An empty range leaves selection and history alone.
@(private)
delete_range :: proc(e: ^ed.Engine, name: string) -> (changed: bool, err: ed.Error) {
	from, to, event := readline.deletion(ed.engine_doc(e), ed.engine_selection(e), name)
	if from == to {return}
	changed, err = ed.engine_apply_edit(e, {from, to, ""}, document.selection_cursor(from), event, true)
	if changed {ed.engine_scroll_to_caret(e)}
	return
}
