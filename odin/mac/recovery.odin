#+build darwin
package main

import "base:runtime"
import "core:strings"

import "../document"
import "../editor"
import "../recovery"
import rh "../recovery_host"
import window "../../vendor/gekko/window"
import msync "sync"

Code_Recovery :: struct {
	guard: rh.Guard,
	id: recovery.Owner_Id,
	key: recovery.Key,
	generation, revision: u64,
	pending: recovery.Record, // lifetime: owned by the host until applied or closed
	composing, offered: bool,
	from, to: int,
}

code_recovery_revision :: proc(user: rawptr) -> u64 {
	h := (^Host)(user)
	r := &h.recovery
	revision := editor.engine_revision(&h.eng)
	composing := msync.composing(&h.sync)
	rb := &h.sync.rb
	if revision != r.revision || composing != r.composing || rb.base != r.from || rb.end != r.to {
		r.revision, r.composing, r.from, r.to = revision, composing, rb.base, rb.end
		r.generation += 1
	}
	return r.generation
}

code_recovery_capture :: proc(user: rawptr, out: ^recovery.Snapshot, allocator: runtime.Allocator) -> recovery.Capture {
	h := (^Host)(user)
	if h.sync.in_native || h.sync.in_hook do return .Later
	gen := code_recovery_revision(h)
	text := editor.engine_text(&h.eng)
	rb := &h.sync.rb
	if !rb.active {
		snapshot, ok := rh.text_snapshot(text, "", 0, 0, gen, allocator)
		if !ok do return .Failed
		out^ = snapshot
		return .Ready
	}
	if rb.base < 0 || rb.end < rb.base || rb.end > len(text) do return .Later
	original := string(rb.orig)
	visible := text[rb.base:rb.end]
	// Rollback covers the whole projected span. Use the actual engine mark when
	// the text around it still matches the original projection.
	mark_from, mark_to := rb.base, rb.base + len(original)
	mark_start, mark_end := 0, len(visible)
	span, active := editor.engine_composition(&h.eng)
	if active && span.from >= uint(rb.base) && span.to >= span.from && span.to <= uint(rb.end) {
		lo, hi := int(span.from) - rb.base, int(span.to) - rb.base
		original_to := len(original) - (len(visible) - hi)
		if lo <= original_to && original[:lo] == visible[:lo] && original[original_to:] == visible[hi:] {
			mark_from, mark_to = rb.base + lo, rb.base + original_to
			mark_start, mark_end = lo, hi
		}
	}
	committed, err := strings.concatenate({text[:rb.base], original, text[rb.end:]}, allocator)
	if err != nil do return .Failed
	marked, mark_err := strings.clone(visible[mark_start:mark_end], allocator)
	if mark_err != nil {
		delete(committed, allocator)
		return .Failed
	}
	out^ = {generation = gen, committed = committed, marked = marked,
		mark_from = mark_from, mark_to = mark_to}
	return .Ready
}

code_recovery_bind :: proc(h: ^Host, file: string) {
	r := &h.recovery
	if !rh.guard_on(&r.guard) do return
	key, ok := rh.key_for_path(rh.KIND_TEXT, h.path)
	if !ok {
		r.guard.message = rh.RESTORE_FAILED
		return
	}
	r.key = key
	opened := code_recovery_revision(h)
	stored, copied := rh.text_snapshot(editor.engine_clean_baseline(&h.eng), "", 0, 0, opened, h.allocator)
	if !copied {
		r.guard.message = recovery.error_text(.Memory)
		return
	}
	r.id = recovery.owner_bind(&r.guard.keeper, {h, code_recovery_revision, code_recovery_capture}, key, file, stored)
}

code_recovery_saved :: proc(h: ^Host, file: string) {
	r := &h.recovery
	if r.id == 0 do return
	stored, ok := rh.text_snapshot(editor.engine_clean_baseline(&h.eng), "", 0, 0, code_recovery_revision(h), h.allocator)
	if !ok {
		r.guard.message = recovery.error_text(.Memory)
		return
	}
	recovery.owner_saved(&r.guard.keeper, r.id, r.key, file, stored)
}

code_recovery_retry :: proc(h: ^Host) {
	recovery.owner_retry(&h.recovery.guard.keeper, h.recovery.id)
}

code_recovery_close_request :: proc(w: ^window.Window, user: rawptr, request: window.Close_Request) -> window.Close_Answer {
	h := (^Host)(user)
	return .Allow if rh.may_close(&h.recovery.guard) else .Refuse
}

code_recovery_offer :: proc(h: ^Host) {
	r := &h.recovery
	if r.id == 0 || r.offered || r.guard.ended do return
	r.offered = true
	key: Maybe(recovery.Digest)
	if !r.key.untitled do key = r.key.document
	row, restore := rh.pick(&r.guard, r.key.kind, key, editor.engine_clean_baseline(&h.eng), true, h.allocator)
	if restore {
		if r.guard.ended {recovery.record_destroy(&row)} else {r.pending = row}
	}
}

code_recovery_ready :: proc(h: ^Host) -> bool {
	r := &h.recovery
	return recovery.owner_settled(&r.guard.keeper, r.id) && !msync.composing(&h.sync) &&
	       !h.sync.in_native && !h.sync.in_hook && !h.in_key && !h.in_command
}

code_recovery_apply :: proc(h: ^Host) {
	r := &h.recovery
	if r.guard.ended || r.pending.ref.len == 0 do return
	if !code_recovery_ready(h) {
		if r.guard.message != rh.RESTORE_FAILED do r.guard.message = rh.WAITING
		return
	}
	if r.guard.message == rh.WAITING do r.guard.message = ""
	defer recovery.record_destroy(&r.pending)
	body, err := recovery.effective_text(&r.pending, h.allocator)
	if err != .None {
		r.guard.message = rh.RESTORE_FAILED
		return
	}
	defer delete(body, h.allocator)
	current := editor.engine_text(&h.eng)
	_, edit_err := editor.engine_apply_edit(&h.eng, document.Edit{0, uint(len(current)), body},
		document.selection_cursor(uint(len(body))), .Programmatic, true)
	if edit_err != .None {
		r.guard.message = rh.RESTORE_FAILED
		return
	}
	recovery.owner_adopt(&r.guard.keeper, r.id, &r.pending)
	_ = after_engine_change(h, true)
}

code_recovery_tick :: proc(user: rawptr, now_ns: i64) {
	h := (^Host)(user)
	r := &h.recovery
	if h.win != nil && window.deliverable(h.win) do code_recovery_offer(h)
	recovery.tick(&r.guard.keeper, now_ns)
	code_recovery_apply(h)
	message, changed := rh.note(&r.guard)
	if changed do set_status(h, message)
}
