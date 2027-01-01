#+build darwin
package emaki_diagram_window

import "base:runtime"

import dr "../diagram_recovery"
import "../recovery"
import rh "../recovery_host"
import window "../../vendor/gekko/window"

Diagram_Recovery :: struct {
	guard: rh.Guard,
	id: recovery.Owner_Id,
	key: recovery.Key,
	stamp: dr.Stamp,
	generation, opened: u64,
	offered: bool,
}

@(private)
diagram_recovery_generation :: proc(user: rawptr) -> u64 {
	h := (^Host)(user)
	r := &h.recovery
	stamp := dr.stamp(&h.ctrl, &h.sess)
	if stamp != r.stamp {
		r.generation += 1
		r.stamp = stamp
	}
	return r.generation
}

@(private)
diagram_recovery_capture :: proc(user: rawptr, out: ^recovery.Snapshot, allocator: runtime.Allocator) -> recovery.Capture {
	h := (^Host)(user)
	return dr.snapshot(&h.ctrl, &h.sess, diagram_recovery_generation(h), out, allocator)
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
	if h.ctrl.draft.active do r.stamp = {}
}

diagram_recovery_retry :: proc(h: ^Host) {
	recovery.owner_retry(&h.recovery.guard.keeper, h.recovery.id)
}

diagram_recovery_close :: proc(h: ^Host) -> bool {
	return rh.guard_close(&h.recovery.guard)
}

diagram_recovery_close_request :: proc(w: ^window.Window, user: rawptr, request: window.Close_Request) -> window.Close_Answer {
	h := (^Host)(user)
	return .Allow if rh.may_close(&h.recovery.guard) else .Refuse
}

@(private)
diagram_restore :: proc(h: ^Host, row: ^recovery.Record) -> bool {
	if row.marked != "" do return false
	before := probe_of(h)
	if !dr.restore(&h.sess, row.committed, h.allocator) do return false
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
