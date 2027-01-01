#+build darwin
package file_window

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import NS "core:sys/darwin/Foundation"

import "../document"
import ed "../editor"
import fe "../file_editor"
import "../recovery"

// The program owns the keeper and presentation state until window_destroy returns.
Recovery_Hooks :: struct {
	keeper: ^recovery.Keeper, // lifetime: owned by the program through window_destroy
	user: rawptr, // lifetime: owned by the program through window_destroy
	pick: proc(user: rawptr, key: recovery.Key, baseline: string, unchanged: bool,
	           allocator: runtime.Allocator) -> (recovery.Record, bool),
	may_close: proc(user: rawptr) -> bool,
	end: proc(user: rawptr),
	note: proc(user: rawptr) -> (string, bool),
	message: proc(user: rawptr, text: string),
}

File_Recovery :: struct {
	hooks: Recovery_Hooks,
	id: recovery.Owner_Id,
	key: recovery.Key,
	serial, seen_serial, revision, session, generation, opened: u64,
	last_ns: i64,
	marked, offered, untitled_offered, stepped, servicing: bool,
}

@(private)
file_recovery_generation :: proc(user: rawptr) -> u64 {
	w := (^File_Window)(user)
	r := &w.recovery
	e := fe.session_engine(&w.session)
	revision, session := ed.engine_revision(e), fe.session_generation(&w.session)
	marked := has_marked(w)
	if r.revision != revision || r.session != session || r.seen_serial != r.serial || r.marked != marked {
		r.revision, r.session, r.seen_serial, r.marked = revision, session, r.serial, marked
		r.generation += 1
	}
	return r.generation
}

// Reads the pending edit relative to the shown committed text. The engine retains its BOM.
@(private)
file_recovery_mark :: proc(w: ^File_Window, body: string) -> (string, int, int, bool) {
	if !has_marked(w) || w.edit.known && !w.edit.dirty do return "", 0, 0, true
	prefix := 3 if w.bom else 0
	if prefix > len(body) do return "", 0, 0, false
	str := intrinsics.objc_send(Id, Id(w.view), "string")
	if str == nil do return "", 0, 0, false
	units := intrinsics.objc_send(NS.UInteger, str, "length")
	if u64(units) > u64(fe.MAX_FILE_BYTES) do return "", 0, 0, false
	shown := body[prefix:]
	e := fe.session_engine(&w.session)
	if w.edit.known && w.index.valid && w.index.bytes == len(shown) &&
	   w.index_generation == fe.session_generation(&w.session) && w.index_revision == ed.engine_revision(e) {
		span, status := pending_control_span(w, str, int(units), shown)
		if status == .Applied do return span.text, prefix + span.from, prefix + span.to, true
		if status == .Rejected do return "", 0, 0, false
	}
	live, ok := ns_bytes(str)
	w.work.full_syncs += 1
	w.work.converted_bytes += len(live)
	if !ok || len(live) > fe.MAX_FILE_BYTES - prefix do return "", 0, 0, false
	w.work.compared_bytes += len(shown) + len(live)
	from, to, text, changed := change_between(shown, live)
	if !changed do return "", 0, 0, true
	return text, prefix + int(from), prefix + int(to), true
}

@(private)
file_recovery_capture :: proc(user: rawptr, out: ^recovery.Snapshot, allocator: runtime.Allocator) -> recovery.Capture {
	w := (^File_Window)(user)
	if w.projecting || w.busy do return .Later
	body := ed.engine_text(fe.session_engine(&w.session))
	marked, from, to, readable := file_recovery_mark(w, body)
	if !readable do return .Later
	snapshot, ok := recovery.text_snapshot(body, marked, from, to, file_recovery_generation(w), allocator)
	if !ok do return .Failed
	out^ = snapshot
	return .Ready
}

@(private)
file_recovery_key :: proc(w: ^File_Window) -> (recovery.Key, bool) {
	path, bound := fe.session_path(&w.session)
	if !bound do return {"text", recovery.document_random(), true}, true
	full := fmt.tprintf("%s/%s", string(w.root_buf[:w.root_len]), path)
	document_id, ok := recovery.document_of_path(full)
	return {"text", document_id, false}, ok
}

file_recovery_bind :: proc(w: ^File_Window) {
	r := &w.recovery
	if r.hooks.keeper == nil do return
	key, valid := file_recovery_key(w)
	if !valid {
		file_recovery_message(r, recovery.error_text(.Root))
		return
	}
	r.key = key
	r.opened = file_recovery_generation(w)
	r.offered = false
	baseline := ed.engine_clean_baseline(fe.session_engine(&w.session))
	stored, ok := recovery.text_snapshot(baseline, "", 0, 0, r.opened, r.hooks.keeper.allocator)
	if !ok {
		file_recovery_message(r, recovery.error_text(.Memory))
		return
	}
	file := baseline if !key.untitled else ""
	// lifetime: the program keeps w pinned until teardown unbinds this owner.
	r.id = recovery.owner_bind(r.hooks.keeper, {w, file_recovery_generation, file_recovery_capture}, key, file, stored)
}

@(private)
file_recovery_discard :: proc(w: ^File_Window) {
	recovery.owner_discard(w.recovery.hooks.keeper, w.recovery.id)
}

@(private)
file_recovery_command :: proc(w: ^File_Window, cmd: fe.Command, out: fe.Outcome, replaced: bool) {
	r := &w.recovery
	if r.hooks.keeper == nil do return
	if replaced {
		if w.answer == .Accept do file_recovery_discard(w)
		recovery.owner_unbind(r.hooks.keeper, r.id)
		r.id = 0
		file_recovery_bind(w)
		return
	}
	saving := false
	#partial switch value in cmd {
	case fe.Cmd_Save, fe.Cmd_Save_As:
		saving = true
	case fe.Cmd_Shortcut:
		saving = value.key == 's'
	}
	if !saving || r.id == 0 do return
	if out.kind != .Done || out.err != .None {
		recovery.owner_retry(r.hooks.keeper, r.id)
		return
	}
	key, valid := file_recovery_key(w)
	if !valid do return
	r.key = key
	baseline := ed.engine_clean_baseline(fe.session_engine(&w.session))
	stored, ok := recovery.text_snapshot(baseline, "", 0, 0, file_recovery_generation(w), r.hooks.keeper.allocator)
	if !ok {
		file_recovery_message(r, recovery.error_text(.Memory))
		return
	}
	recovery.owner_saved(r.hooks.keeper, r.id, key, baseline, stored)
}

@(private)
file_recovery_offer :: proc(w: ^File_Window) {
	r := &w.recovery
	r.offered = true
	if r.hooks.pick == nil do return
	if r.key.untitled {
		if r.untitled_offered do return
		r.untitled_offered = true
	}
	e := fe.session_engine(&w.session)
	baseline := ed.engine_clean_baseline(e)
	row, restore := r.hooks.pick(r.hooks.user, r.key, baseline, r.opened == file_recovery_generation(w), r.hooks.keeper.allocator)
	restore_typing(w)
	if !restore do return
	defer recovery.record_destroy(&row)
	body, err := recovery.effective_text(&row, w.allocator)
	if err != .None {
		file_recovery_message(r, "The recovery copy could not be restored.")
		return
	}
	defer delete(body, w.allocator)
	_, edit_err := ed.engine_apply_edit(e, document.Edit{0, uint(len(ed.engine_text(e))), body},
		document.selection_cursor(uint(len(body))), .Programmatic, true)
	if edit_err != .None {
		file_recovery_message(r, "The recovery copy could not be restored.")
		return
	}
	fe.session_sync(&w.session)
	project(w, true)
	recovery.owner_adopt(r.hooks.keeper, r.id, &row)
}

file_recovery_step :: proc(w: ^File_Window, now_ns: i64) {
	r := &w.recovery
	if r.servicing || w.busy || w.depth != 0 || w.phase != .Live ||
	   r.stepped && now_ns - r.last_ns < recovery.TICK_NS {
		return
	}
	r.servicing = true
	defer { r.servicing = false }
	r.stepped, r.last_ns = true, now_ns
	if r.id != 0 && !r.offered do file_recovery_offer(w)
	recovery.tick(r.hooks.keeper, now_ns)
	if r.hooks.note != nil {
		message, changed := r.hooks.note(r.hooks.user)
		if changed do set_status(w, message)
	}
}

@(private)
file_recovery_message :: proc(r: ^File_Recovery, text: string) {
	if r.hooks.message != nil do r.hooks.message(r.hooks.user, text)
}

@(private)
file_recovery_end :: proc(w: ^File_Window) {
	hooks := w.recovery.hooks
	if hooks.end != nil do hooks.end(hooks.user)
}
