package emaki_code_editor

import "core:fmt"
import ci "../code_input"
import ed "../editor"
import "../format"
import vr "../mac/vim_route"

Key_Outcome :: struct {
	owned:              bool, // the editor consumed the delivery
	handled:            bool,
	damage:             bool,
	submitted:          bool,
	changed:            bool, // the document revision moved
	vim_changed:        bool,
	diagnostic_changed: bool,
	err:                ed.Error,
}

// Priority is the live Hop session, the submit and Hop chords, the keymap, the
// composition-first Escape guard, Vim and then the edit command. An ignored
// outcome leaves a printable key to the input method.
dispatch_key :: proc(r: Host_Refs, key: string, mods: ci.Key_Mods, clip: ci.Clipboard) -> Key_Outcome {
	if out := hop_key(r, key, mods); out.owned {return out}
	command, ok := ci.key_down_command(key, mods,
		ed.engine_vim_enabled(r.engine), ed.engine_allows_text_input(r.engine))
	if !ok {return {}}
	_, marked := ed.engine_composition(r.engine)
	// The input method owns every unchorded key while it holds marked text.
	if (marked || r.composing) && !mods.cmd {return {}}
	if command.kind == .Vim_Key {return vim_key(r, command.key, command.ctrl)}
	if command.kind == .Format {return format_document(r)}
	before := ed.engine_revision(r.engine)
	applied, err := ci.apply_command_with_clipboard(r.engine, command, clip, r.allocator)
	changed := ed.engine_revision(r.engine) != before
	return {owned = true, handled = true, damage = applied || changed, changed = changed, err = err}
}

// Committed text goes to a live Hop session, then to modal Vim, then into the
// document.
dispatch_text :: proc(r: Host_Refs, text: string) -> Key_Outcome {
	if len(text) == 0 {return {}}
	if out := hop_text(r, text); out.owned {return out}
	if ed.engine_vim_enabled(r.engine) && !ed.engine_allows_text_input(r.engine) {
		out := vim_key(r, text, false)
		out.damage = true
		return out
	}
	changed, err := ed.engine_insert_text(r.engine, text)
	return {owned = true, handled = true, damage = changed, changed = changed, err = err}
}

// One modal key through the same reviewed read-only policy as the native hosts.
@(private)
vim_key :: proc(r: Host_Refs, key: string, ctrl: bool) -> Key_Outcome {
	before_status, after_status: [vr.MSG_MAX]u8
	revision := ed.engine_revision(r.engine)
	before := status(r.engine, before_status[:])
	d := vr.dispatch_key(r.engine, key, ctrl, allow_format = true)
	out := Key_Outcome{owned = true, handled = true, damage = true, err = d.err}
	if d.err == .None && d.ex == .Format {
		formatted := format_document(r)
		out.err = formatted.err
		out.diagnostic_changed = formatted.diagnostic_changed
	}
	out.changed = ed.engine_revision(r.engine) != revision
	out.vim_changed = status(r.engine, after_status[:]) != before
	return out
}

@(private)
status :: proc(e: ^ed.Engine, buf: []u8) -> string {
	snap, present := ed.engine_vim_snapshot(e)
	return vr.status_text(snap, buf) if present else ""
}

// Formatting observes the whole document. A diagnostic belongs to the input
// revision only. Malformed JSON is never replaced.
format_document :: proc(r: Host_Refs) -> Key_Outcome {
	out := Key_Outcome{owned = true, handled = true}
	if ed.engine_is_read_only(r.engine) {return out}
	was_visible := len(diagnostic_text(r)) > 0
	changed, diag, err := ci.format_engine(r.engine, r.allocator)
	r.format_note_len^ = 0
	if diag.status != format.Status.None {
		note := fmt.bprintf(r.format_note, "Byte %d · %s", diag.offset, diag.message)
		r.format_note_len^ = len(note)
		r.format_rev^ = ed.engine_revision(r.engine)
		out.damage, out.diagnostic_changed = true, true
		return out
	}
	out.changed, out.err = changed, err
	out.damage = changed || (err == .None && was_visible)
	out.diagnostic_changed = was_visible
	return out
}

// Borrows the note until the next format. Empty once the document changes.
diagnostic_text :: proc(r: Host_Refs) -> string {
	if r.format_note_len^ == 0 || r.format_rev^ != ed.engine_revision(r.engine) {return ""}
	return string(r.format_note[:r.format_note_len^])
}
