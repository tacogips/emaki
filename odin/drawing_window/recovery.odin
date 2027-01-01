#+build darwin
package emaki_drawing_window

import "base:runtime"

import "../recovery"
import rh "../recovery_host"
import c "../rich_codec"
import window "../../vendor/gekko/window"

Drawing_Recovery :: struct {
	guard: rh.Guard,
	id: recovery.Owner_Id,
	key: recovery.Key,
	bytes: c.Encoded,
	generation, opened: u64,
	valid, offered: bool,
}

host_dirty :: proc(h: ^Host) -> bool {
	r := &h.recovery
	if !rh.guard_on(&r.guard) do return doc_dirty(&h.doc)
	r.generation += 1
	r.valid = doc_encode_current(&h.doc, &r.bytes)
	return !r.valid || c.json(&r.bytes) != c.json(&h.doc.canon)
}

@(private)
drawing_recovery_generation :: proc(user: rawptr) -> u64 {
	return (^Host)(user).recovery.generation
}

@(private)
drawing_recovery_capture :: proc(user: rawptr, out: ^recovery.Snapshot, allocator: runtime.Allocator) -> recovery.Capture {
	h := (^Host)(user)
	r := &h.recovery
	if !r.valid do return .Failed
	copied, ok := rh.text_snapshot(c.json(&r.bytes), "", 0, 0, r.generation, allocator)
	if !ok do return .Failed
	out^ = copied
	return .Ready
}

drawing_recovery_bind :: proc(h: ^Host) {
	r := &h.recovery
	if !rh.guard_on(&r.guard) do return
	key, valid := rh.key_for_path(rh.KIND_DRAWING, h.path)
	if !valid {
		r.guard.message = recovery.error_text(.Root)
		return
	}
	r.key = key
	_ = host_dirty(h)
	r.opened = r.generation
	baseline, ok := rh.text_snapshot(c.json(&h.doc.canon), "", 0, 0, r.generation, h.allocator)
	if !ok {
		r.guard.message = recovery.error_text(.Memory)
		return
	}
	r.id = recovery.owner_bind(&r.guard.keeper, {h, drawing_recovery_generation, drawing_recovery_capture},
		key, string(h.doc.raw), baseline)
}

drawing_recovery_saved :: proc(h: ^Host) {
	r := &h.recovery
	if r.id == 0 do return
	baseline, ok := rh.text_snapshot(c.json(&h.doc.canon), "", 0, 0, r.generation, h.allocator)
	if !ok {
		r.guard.message = recovery.error_text(.Memory)
		return
	}
	recovery.owner_saved(&r.guard.keeper, r.id, r.key, string(h.doc.raw), baseline)
}

drawing_recovery_retry :: proc(h: ^Host) {
	recovery.owner_retry(&h.recovery.guard.keeper, h.recovery.id)
}

drawing_recovery_discard :: proc(h: ^Host) {
	recovery.owner_discard(&h.recovery.guard.keeper, h.recovery.id)
}

drawing_recovery_close :: proc(h: ^Host) -> bool {
	if !rh.guard_close(&h.recovery.guard) do return false
	c.encoded_destroy(&h.recovery.bytes)
	return true
}

drawing_recovery_tick :: proc(user: rawptr, now_ns: i64) {
	h := (^Host)(user)
	r := &h.recovery
	if h.busy || h.in_decision do return
	if r.id != 0 && !r.offered && window.deliverable(h.win) {
		r.offered = true
		digest: Maybe(recovery.Digest)
		if !r.key.untitled do digest = r.key.document
		row, restore := rh.pick(&r.guard, r.key.kind, digest, c.json(&h.doc.canon),
			r.generation == r.opened, h.allocator, string(h.doc.raw))
		if restore {
			defer recovery.record_destroy(&row)
			before := probe_of(h)
			if row.marked != "" || doc_adopt(&h.doc, row.committed) != .None {
				r.guard.message = rh.RESTORE_FAILED
			} else {
				host_after(h, before, {events = {.Changed, .Redraw}})
				recovery.owner_adopt(&r.guard.keeper, r.id, &row)
			}
		}
	}
	recovery.tick(&r.guard.keeper, now_ns)
	message, changed := rh.note(&r.guard)
	if changed do set_status(h, message)
}
