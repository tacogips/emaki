#+build darwin
package main

// Editing commands. Everything funnels through run_command: selectors forwarded by the
// text system (run by the text route outside any native transaction), Command shortcuts
// from performKeyEquivalent:, and the responder actions.
//
// Rules:
//   * Commands settle marked text before acting. Select All and a save that cannot run
//     leave the mark in place.
//   * Engine-side transitions go through metalview, then one resync of the text client
//     (after_restore for undo and redo, which also clears composition metadata).
//   * Smoke mode never touches the disk or the pasteboard.

import "../document"
import "../editor"
import "../metalview"
import msync "sync"
import ime "../../vendor/gekko/ime"

Command :: enum u8 {
	None,
	Move_Left,
	Move_Right,
	Move_Up,
	Move_Down,
	Line_Start,
	Line_End,
	Doc_Start,
	Doc_End,
	Insert_Tab,
	Select_All,
	Delete_Backward,
	Delete_Forward,
	Newline,
	Undo,
	Redo,
	Copy,
	Cut,
	Paste,
	Save,
}

Cmd_Req :: struct {
	cmd:    Command,
	extend: bool,
}

// NSResponder selector names to commands. Gekko owns the name table; the choice of which
// operations this editor runs is here: word movement and deletion, line deletion and
// backtab stay unmapped.
command_of_selector :: proc(name: string) -> (req: Cmd_Req) {
	if name == "save:" || name == "saveDocument:" {
		return {.Save, false}
	}
	command, ok := ime.edit_command(name)
	if !ok {
		return
	}
	cmd := Command.None
	#partial switch command.op {
	case .Left:
		cmd = .Move_Left
	case .Right:
		cmd = .Move_Right
	case .Up:
		cmd = .Move_Up
	case .Down:
		cmd = .Move_Down
	case .Line_Start, .Paragraph_Start:
		cmd = .Line_Start
	case .Line_End, .Paragraph_End:
		cmd = .Line_End
	case .Document_Start:
		cmd = .Doc_Start
	case .Document_End:
		cmd = .Doc_End
	case .Tab:
		cmd = .Insert_Tab
	case .Select_All:
		cmd = .Select_All
	case .Delete_Backward:
		cmd = .Delete_Backward
	case .Delete_Forward:
		cmd = .Delete_Forward
	case .Newline:
		cmd = .Newline
	case .Undo:
		cmd = .Undo
	case .Redo:
		cmd = .Redo
	case .Copy:
		cmd = .Copy
	case .Cut:
		cmd = .Cut
	case .Paste:
		cmd = .Paste
	}
	if cmd != .None {
		req = {cmd, command.extend}
	}
	return
}

// Command-key equivalents for performKeyEquivalent: (character from the event ignoring
// modifiers; `shift` is the Shift modifier, nothing else may be held).
command_of_shortcut :: proc(chars: string, shift: bool) -> (cmd: Command) {
	if (chars == "s" || chars == "S") && !shift {
		return .Save
	}
	command, ok := ime.edit_shortcut(chars, shift, false, false)
	if !ok {
		return .None
	}
	#partial switch command.op {
	case .Copy:
		return .Copy
	case .Cut:
		return .Cut
	case .Paste:
		return .Paste
	case .Select_All:
		return .Select_All
	case .Undo:
		return .Undo
	case .Redo:
		return .Redo
	}
	return .None
}

// Command+arrow equivalents (NSLeftArrowFunctionKey etc.), Shift extends: Left and Right
// go to the line ends, Up and Down to the document ends.
req_of_arrow :: proc(chars: string, shift: bool) -> (req: Cmd_Req) {
	switch chars {
	case "":
		req = {.Line_Start, shift}
	case "":
		req = {.Line_End, shift}
	case "":
		req = {.Doc_Start, shift}
	case "":
		req = {.Doc_End, shift}
	}
	return
}

// Full Command-key mapping: letters first, then arrows.
req_of_shortcut :: proc(chars: string, shift: bool) -> Cmd_Req {
	if c := command_of_shortcut(chars, shift); c != .None {
		return Cmd_Req{c, false}
	}
	return req_of_arrow(chars, shift)
}

// Keeps a mark as typed. Reports whether the session is idle afterwards.
finish_mark :: proc(h: ^Host) -> bool {
	if !msync.composing(&h.sync) {
		return true
	}
	_, ok := msync.native_unmark(&h.sync)
	if !ok || msync.composing(&h.sync) || h.sync.dead {
		if h.sync.dead {fail(h, "could not finish the composition")} else {diag(h, "could not finish the composition")}
		return false
	}
	return true
}

// Keep the marked text and move the caret past the input method's clause selection.
@(private)
finish_mark_at_end :: proc(h: ^Host) -> bool {
	mark, active := editor.engine_composition(&h.eng)
	if !finish_mark(h) {return false}
	if !active {return true}
	editor.engine_set_selection(&h.eng, document.selection_cursor(mark.to))
	return after_engine_change(h, false)
}

// One resync of the text client and the common redraw bookkeeping after an engine-side
// transition. `reveal` scrolls the caret into view first.
after_engine_change :: proc(h: ^Host, reveal: bool) -> bool {
	if !msync.resync(&h.sync) {
		fail(h, "the text client lost synchronization")
		return false
	}
	if reveal {
		reveal_after_edit(h)
	}
	refresh_dirty(h)
	vim_refresh_status(h)
	request_damage(h)
	return true
}

// Result of one engine-side metalview operation.
settle :: proc(h: ^Host, res: metalview.Input_Result, err: metalview.Error, restore := false) -> bool {
	if err != .None {
		diag(h, "editor command rejected: %v %s", err, metalview.view_detail(&h.view))
		// The engine is unchanged or consistently failed; resynchronize and carry on.
		if !msync.resync(&h.sync) {
			fail(h, "the text client lost synchronization")
		}
		return false
	}
	if restore {
		if !msync.after_restore(&h.sync) {
			fail(h, "the text client could not follow undo or redo")
			return false
		}
		reveal_after_edit(h)
		refresh_dirty(h)
		vim_refresh_status(h)
		request_damage(h)
		return true
	}
	return after_engine_change(h, res.selection_changed || res.revision_changed)
}

// Runs one command. Returns true when the command was consumed.
run_command :: proc(h: ^Host, req: Cmd_Req, from_selector := false) -> bool {
	if req.cmd == .None || h.failed || .View not_in h.up {
		return false
	}
	if h.in_command {
		return true // nested requests are dropped, never reordered
	}
	h.in_command = true
	defer h.in_command = false

	hop_cancel(h) // the common command boundary: any command, menu action or Ex save ends Hop first

	if !command_permitted(h, req.cmd, from_selector) {
		return true
	}

	if req.cmd == .Select_All && msync.composing(&h.sync) {return true}
	if req.cmd == .Save {
		return do_save(h)
	}
	if req.cmd == .Undo && msync.composing(&h.sync) {
		mark, _ := editor.engine_composition(&h.eng)
		if _, ok := msync.native_cancel(&h.sync); ok {
			editor.engine_set_selection(&h.eng, document.selection_cursor(mark.from))
			_ = after_engine_change(h, true)
		}
		return true
	}
	if !finish_mark(h) {
		return true
	}
	metalview.cancel_capture(&h.view)
	res: metalview.Input_Result
	err: metalview.Error
	switch req.cmd {
	case .None, .Save:
		return false
	case .Move_Left:
		res, err = metalview.move_left(&h.view, req.extend)
	case .Move_Right:
		res, err = metalview.move_right(&h.view, req.extend)
	case .Move_Up:
		res, err = metalview.move_up(&h.view, req.extend)
	case .Move_Down:
		res, err = metalview.move_down(&h.view, req.extend)
	case .Line_Start:
		res, err = metalview.move_line_start(&h.view, req.extend)
	case .Line_End:
		res, err = metalview.move_line_end(&h.view, req.extend)
	case .Doc_Start:
		sel := editor.engine_selection(&h.eng)
		res, err = metalview.set_selection(&h.view, document.Selection{sel.anchor if req.extend else 0, 0})
	case .Doc_End:
		sel := editor.engine_selection(&h.eng)
		n := uint(len(editor.engine_text(&h.eng)))
		res, err = metalview.set_selection(&h.view, document.Selection{sel.anchor if req.extend else n, n})
	case .Insert_Tab:
		res, err = metalview.insert_text(&h.view, "\t")
	case .Select_All:
		res, err = metalview.select_all(&h.view)
	case .Delete_Backward:
		res, err = metalview.delete_backward(&h.view)
	case .Delete_Forward:
		res, err = metalview.delete_forward(&h.view)
	case .Newline:
		res, err = metalview.insert_text(&h.view, "\n")
	case .Undo:
		res, err = metalview.undo(&h.view)
		settle(h, res, err, true)
		return true
	case .Redo:
		res, err = metalview.redo(&h.view)
		settle(h, res, err, true)
		return true
	case .Copy:
		do_copy(h)
		return true
	case .Cut:
		if do_copy(h) {
			res, err = metalview.delete_backward(&h.view) // deletes a nonempty selection
		} else {
			return true
		}
	case .Paste:
		do_paste(h)
		return true
	}
	settle(h, res, err)
	return true
}

// Central authority check, before any clipboard, disk or document effect.
//   * A read-only document refuses every editing command, history restore and save.
//   * With Vim enabled, text selectors (newline, tab, deletion) forwarded by the text
//     system are refused whenever the controller does not currently allow text input.
//     Explicit Command shortcuts and menu actions keep their writable semantics.
command_permitted :: proc(h: ^Host, cmd: Command, from_selector: bool) -> bool {
	text_edit := false
	switch cmd {
	case .Insert_Tab, .Delete_Backward, .Delete_Forward, .Newline:
		text_edit = true
	case .Cut, .Paste, .Undo, .Redo, .Save:
		if editor.engine_is_read_only(&h.eng) {
			set_status(h, "read-only")
			return false
		}
	case .None, .Move_Left, .Move_Right, .Move_Up, .Move_Down, .Line_Start, .Line_End, .Doc_Start, .Doc_End, .Select_All, .Copy:
	}
	if text_edit {
		if editor.engine_is_read_only(&h.eng) {
			set_status(h, "read-only")
			return false
		}
		if from_selector && editor.engine_vim_enabled(&h.eng) && !editor.engine_allows_text_input(&h.eng) {
			h.vim_blocked += 1
			return false
		}
	}
	return true
}

// ---- clipboard and file commands -------------------------------------------------------

do_copy :: proc(h: ^Host) -> bool {
	if h.mode == .Smoke {
		set_status(h, "clipboard disabled in smoke")
		return false
	}
	sel := editor.engine_selection(&h.eng)
	if document.selection_is_empty(sel) {
		return false
	}
	txt := editor.engine_selected_text(&h.eng) // borrowed from the document
	if !pasteboard_write(h, txt) {
		set_status(h, "copy failed")
		return false
	}
	h.io_calls += 1
	return true
}

do_paste :: proc(h: ^Host) {
	read := pasteboard_read
	when ODIN_TEST {
		if h.test_paste != nil {
			read = proc(h: ^Host) -> ([]u8, bool) {return h.test_paste(h.allocator)}
		}
	}
	if h.mode == .Smoke && read == pasteboard_read {
		set_status(h, "clipboard disabled in smoke")
		return
	}
	data, ok := read(h)
	if !ok {
		set_status(h, "nothing to paste")
		return
	}
	defer delete(data, h.allocator)
	if read == pasteboard_read {h.io_calls += 1}
	// Preserve clipboard bytes, including CRLF. The pasteboard buffer is
	// the only owner and replace_selection borrows it for this call.
	if len(data) == 0 {
		set_status(h, "nothing to paste")
		return
	}
	metalview.cancel_capture(&h.view)
	if perr := msync.replace_selection(&h.sync, string(data), .Input_Paste); perr != .None {
		if perr == .Rejected || perr == .Engine {
			set_status(h, "paste refused")
			return
		}
		fail(h, "paste failed: %v", perr)
		return
	}
	reveal_after_edit(h)
	refresh_dirty(h)
	vim_refresh_status(h)
	request_damage(h)
}

do_save :: proc(h: ^Host) -> bool {
	code_recovery_retry(h)
	if h.mode == .Smoke {
		set_status(h, "save disabled in smoke")
		return true
	}
	if h.path == "" {
		set_status(h, "scratch buffer: pass a file to save")
		return true
	}
	if !finish_mark_at_end(h) {return true}
	refresh_dirty(h)
	if !h.dirty {
		set_status(h, "no changes")
		return true
	}
	cur := editor.engine_text(&h.eng)
	base := editor.engine_clean_baseline(&h.eng)
	out := file_save(&h.fs, cur, base)
	h.io_calls += 1
	if out.err != .None {
		set_status(h, out.detail if out.residue else file_error_text(out.err))
		return true
	}
	if merr := editor.engine_mark_clean(&h.eng); merr != .None {
		// The disk holds the saved bytes; the baseline could not be refreshed. Refuse
		// further saves rather than guard against the wrong bytes.
		h.fs.save_disabled = true
		set_status(h, "saved, but the baseline could not be updated; reopen the file")
		return true
	}
	code_recovery_saved(h, cur)
	h.dirty_valid = false
	refresh_dirty(h)
	set_status(h, "saved")
	return true
}
