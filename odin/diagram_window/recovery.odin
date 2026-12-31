#+build darwin
package emaki_diagram_window

import "base:runtime"

import edit "../diagram_edit"
import codec "../diagram_io"
import "../recovery"
import rh "../recovery_host"
import window "../../vendor/gekko/window"

Diagram_Recovery :: struct {
	guard: rh.Guard,
	id: recovery.Owner_Id,
	key: recovery.Key,
	bytes: codec.Serialize_Result,
	encoded, opened: u64,
	offered: bool,
}

@(private)
diagram_recovery_generation :: proc(user: rawptr) -> u64 {
	return edit.generation(&(^Host)(user).sess)
}

@(private)
diagram_recovery_capture :: proc(user: rawptr, out: ^recovery.Snapshot, allocator: runtime.Allocator) -> recovery.Capture {
	h := (^Host)(user)
	r := &h.recovery
	generation := diagram_recovery_generation(h)
	if !r.bytes.ok || r.encoded != generation do return .Failed
	copied, ok := rh.text_snapshot(r.bytes.text, "", 0, 0, generation, allocator)
	if !ok do return .Failed
	out^ = copied
	return .Ready
}

host_recovery_clean :: proc(h: ^Host) -> bool {
	r := &h.recovery
	if !rh.guard_on(&r.guard) do return canon_equal(h)
	codec.serialize_result_destroy(&r.bytes)
	snap := edit.snapshot(&h.sess)
	codec.serialize_doc_jsonl(snap.doc, &r.bytes, h.allocator)
	r.encoded = snap.generation
	return r.bytes.ok && r.bytes.text == h.canon
}

diagram_recovery_bind :: proc(h: ^Host) {
	r := &h.recovery
	if !rh.guard_on(&r.guard) do return
	key, valid := rh.key_for_path(rh.KIND_DIAGRAM, h.path)
	if !valid {
		r.guard.message = recovery.error_text(.Root)
		return
	}
	r.key = key
	r.opened = diagram_recovery_generation(h)
	stored, ok := rh.text_snapshot(h.canon, "", 0, 0, r.opened, h.allocator)
	if !ok {
		r.guard.message = recovery.error_text(.Memory)
		return
	}
	r.id = recovery.owner_bind(&r.guard.keeper, {h, diagram_recovery_generation, diagram_recovery_capture},
		key, h.disk, stored)
}

diagram_recovery_saved :: proc(h: ^Host) {
	r := &h.recovery
	if r.id == 0 do return
	stored, ok := rh.text_snapshot(h.canon, "", 0, 0, diagram_recovery_generation(h), h.allocator)
	if !ok {
		r.guard.message = recovery.error_text(.Memory)
		return
	}
	recovery.owner_saved(&r.guard.keeper, r.id, r.key, h.disk, stored)
}

diagram_recovery_retry :: proc(h: ^Host) {
	recovery.owner_retry(&h.recovery.guard.keeper, h.recovery.id)
}

diagram_recovery_close :: proc(h: ^Host) -> bool {
	if !rh.guard_close(&h.recovery.guard) do return false
	codec.serialize_result_destroy(&h.recovery.bytes)
	return true
}

diagram_recovery_close_request :: proc(w: ^window.Window, user: rawptr, request: window.Close_Request) -> window.Close_Answer {
	h := (^Host)(user)
	return .Allow if rh.may_close(&h.recovery.guard) else .Refuse
}

@(private)
diagram_restore :: proc(h: ^Host, row: ^recovery.Record) -> bool {
	if row.marked != "" do return false
	parsed: codec.Parse_Result
	defer codec.parse_result_destroy(&parsed)
	codec.parse_doc_jsonl(row.committed, &parsed, h.allocator)
	if !parsed.ok do return false
	snapshot := edit.snapshot(&h.sess)
	report: edit.Compat_Report
	if !edit.catalog_validate_doc(&parsed.doc.doc, snapshot.catalog, h.allocator, &report) do return false
	before := probe_of(h)
	if edit.replace_document(&h.sess, &parsed.doc.doc) != .Ok do return false
	host_after(h, before)
	return true
}

diagram_recovery_tick :: proc(user: rawptr, now_ns: i64) {
	h := (^Host)(user)
	r := &h.recovery
	if h.busy do return
	if r.id != 0 && !r.offered && window.deliverable(h.win) {
		r.offered = true
		row, restore := rh.pick(&r.guard, r.key.kind, r.key.document, h.canon,
			diagram_recovery_generation(h) == r.opened, h.allocator, h.disk)
		if restore {
			defer recovery.record_destroy(&row)
			if diagram_restore(h, &row) {
				recovery.owner_adopt(&r.guard.keeper, r.id, &row)
			} else {
				r.guard.message = rh.RESTORE_FAILED
			}
		}
	}
	recovery.tick(&r.guard.keeper, now_ns)
	message, changed := rh.note(&r.guard)
	if changed do set_status(h, message)
}
