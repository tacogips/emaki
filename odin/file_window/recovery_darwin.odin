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
import rh "../recovery_host"

File_Recovery :: struct {
	guard: rh.Guard,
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
	snapshot, ok := rh.text_snapshot(body, marked, from, to, file_recovery_generation(w), allocator)
	if !ok do return .Failed
	out^ = snapshot
	return .Ready
}

@(private)
file_recovery_key :: proc(w: ^File_Window) -> (recovery.Key, bool) {
	path, bound := fe.session_path(&w.session)
	if !bound do return rh.key_for_path(rh.KIND_TEXT, "")
	full := fmt.tprintf("%s/%s", string(w.root_buf[:w.root_len]), path)
	return rh.key_for_path(rh.KIND_TEXT, full)
}

file_recovery_bind :: proc(w: ^File_Window) {
	r := &w.recovery
	if !rh.guard_on(&r.guard) do return
	key, valid := file_recovery_key(w)
	if !valid {
		r.guard.message = recovery.error_text(.Root)
		return
	}
	r.key = key
	r.opened = file_recovery_generation(w)
	r.offered = false
	baseline := ed.engine_clean_baseline(fe.session_engine(&w.session))
	stored, ok := rh.text_snapshot(baseline, "", 0, 0, r.opened, w.allocator)
	if !ok {
		r.guard.message = recovery.error_text(.Memory)
		return
	}
	file := baseline if !key.untitled else ""
	r.id = recovery.owner_bind(&r.guard.keeper, {w, file_recovery_generation, file_recovery_capture}, key, file, stored)
}

@(private)
file_recovery_discard :: proc(w: ^File_Window) {
	recovery.owner_discard(&w.recovery.guard.keeper, w.recovery.id)
}

@(private)
file_recovery_command :: proc(w: ^File_Window, cmd: fe.Command, out: fe.Outcome, replaced: bool) {
	r := &w.recovery
	if !rh.guard_on(&r.guard) do return
	if replaced {
		if w.answer == .Accept do file_recovery_discard(w)
		recovery.owner_unbind(&r.guard.keeper, r.id)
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
		recovery.owner_retry(&r.guard.keeper, r.id)
		return
	}
	key, valid := file_recovery_key(w)
	if !valid do return
	r.key = key
	baseline := ed.engine_clean_baseline(fe.session_engine(&w.session))
	stored, ok := rh.text_snapshot(baseline, "", 0, 0, file_recovery_generation(w), w.allocator)
	if !ok {
		r.guard.message = recovery.error_text(.Memory)
		return
	}
	recovery.owner_saved(&r.guard.keeper, r.id, key, baseline, stored)
}

@(private)
file_recovery_offer :: proc(w: ^File_Window) {
	r := &w.recovery
	r.offered = true
	key: Maybe(recovery.Digest)
	if !r.key.untitled {
		key = r.key.document
	} else {
		if r.untitled_offered do return
		r.untitled_offered = true
	}
	e := fe.session_engine(&w.session)
	baseline := ed.engine_clean_baseline(e)
	row, restore := rh.pick(&r.guard, r.key.kind, key, baseline, r.opened == file_recovery_generation(w), w.allocator)
	if !restore do return
	defer recovery.record_destroy(&row)
	body, err := recovery.effective_text(&row, w.allocator)
	if err != .None {
		r.guard.message = rh.RESTORE_FAILED
		return
	}
	defer delete(body, w.allocator)
	_, edit_err := ed.engine_apply_edit(e, document.Edit{0, uint(len(ed.engine_text(e))), body},
		document.selection_cursor(uint(len(body))), .Programmatic, true)
	if edit_err != .None {
		r.guard.message = rh.RESTORE_FAILED
		return
	}
	fe.session_sync(&w.session)
	project(w, true)
	recovery.owner_adopt(&r.guard.keeper, r.id, &row)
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
	recovery.tick(&r.guard.keeper, now_ns)
	message, changed := rh.note(&r.guard)
	if changed do set_status(w, message)
}
