#+build darwin
#+test
package emaki_diagram_window

// Library-reload acceptance tests that need the label/adjustment startup matrix, an injected
// final bind failure, a redraw queued inside the reload guard, a GPU completion that predates
// a reload, and the service-timer and close paths of a configured watcher. Headless: scripted
// reader, fake window backend, no GPU, no live GUI.

import "base:intrinsics"
import "core:mem"
import "core:strings"
import "core:testing"
import gm "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"

TEXT_RECT :: `"textRect":{"l":0,"t":0,"r":"w","b":"h"}`
SLOT_TOP :: `{"id":"top","rect":{"l":0,"t":0,"r":"w","b":"h"}}`
SLOT_MAIN :: `{"id":"main","rect":{"l":0,"t":0,"r":"w","b":"h"}}`

// ---- startup validation: label slots and adjustments ---------------------------------------------

labelled_doc :: proc(key: string) -> string {
	with_label, _ := strings.replace(LIB_DOC, `"h":100,"z":"a"`, `"h":100,"z":"a","labels":{"` + "KEY" + `":"hi"}`, 1, context.temp_allocator)
	out, _ := strings.replace(with_label, "KEY", key, 1, context.temp_allocator)
	return out
}

open_with_library :: proc(shape_line, doc: string) -> (opened: bool, text: string) {
	f: Lib_Fake
	fake_one(&f, shape_line)
	h, h_err := host_make(false)
	assert(h_err == nil)
	defer host_free(h)
	h.reader = watch_reader(&f)
	h.fake_clock = true
	opened = host_open_document(h, doc, "doc.jsonl", f.paths[:f.n])
	text, _ = strings.clone(diag_text(h), context.temp_allocator)
	return
}

@(test)
startup_label_slot_matrix_follows_the_catalog_rules :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	base := lib_line("custom/rect")
	slots_top, _ := strings.replace(base, `"textRect":`, `"labelSlots":[` + SLOT_TOP + `],"textRect":`, 1, context.temp_allocator)
	slots_both, _ := strings.replace(base, `"textRect":`, `"labelSlots":[` + SLOT_TOP + `,` + SLOT_MAIN + `],"textRect":`, 1, context.temp_allocator)
	neither, _ := strings.replace(base, TEXT_RECT + ",", "", 1, context.temp_allocator)
	testing.expect(t, neither != base, "the fixture shape has a text rectangle to remove")

	Row :: struct {
		name:   string,
		shape:  string,
		key:    string,
		accept: bool,
	}
	rows := [?]Row {
		{"text_rect alone serves main", base, "main", true},
		{"text_rect alone refuses another key", base, "top", false},
		{"declared slots serve their id", slots_top, "top", true},
		{"declared slots without main refuse main even with a text_rect", slots_top, "main", false},
		{"declared slots with main serve main", slots_both, "main", true},
		{"neither slots nor text_rect refuses main", neither, "main", false},
	}
	for r in rows {
		opened, text := open_with_library(r.shape, labelled_doc(r.key))
		testing.expectf(t, opened == r.accept, "%s: opened=%v diag=%q", r.name, opened, text)
		if !r.accept {
			testing.expectf(t, strings.contains(text, "libraries:"), "%s: %q", r.name, text)
		}
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
startup_refuses_a_stored_adjustment_the_shape_does_not_declare :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	base := lib_line("custom/rect")
	declared, _ := strings.replace(base, `"gdLst":`, `"avLst":[{"name":"gone","val":1}],"gdLst":`, 1, context.temp_allocator)
	testing.expect(t, declared != base)
	doc, _ := strings.replace(LIB_DOC, `"h":100,"z":"a"`, `"h":100,"z":"a","adj":{"gone":5}`, 1, context.temp_allocator)

	opened, text := open_with_library(base, doc)
	testing.expect(t, !opened, text)
	testing.expect(t, strings.contains(text, "libraries:"), text)
	opened, text = open_with_library(declared, doc)
	testing.expect(t, opened, text)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// ---- the final bind failure ------------------------------------------------------------------------

@(test)
a_failing_final_bind_unwinds_everything_and_the_retry_commits :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	drag_box(h, 90, 160)
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"Bind"`)
	before := state_of(h)

	// The controller already holds a newer catalog identity than any fresh one, so every
	// earlier check passes and only controller_bind refuses: the last step before the commit.
	saved := h.ctrl.binding.catalog_epoch
	h.ctrl.binding.catalog_epoch = max(u64) / 2
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Rejected)
	testing.expect(t, state_equal(before, state_of(h)), "a bind failure changes nothing")
	testing.expect(t, host_single_authority(h))
	testing.expect(t, !h.busy)
	testing.expect_value(t, h.reload.commits, 0)
	ok_lc, why := lc_invariants(&h.lc)
	testing.expect(t, ok_lc, why)

	h.ctrl.binding.catalog_epoch = saved
	testing.expect_value(t, tick(h, 2 * INTERVAL), Reload_Outcome.Committed)
	testing.expect(t, document_state_equal(before, state_of(h)))
	host_free(h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// ---- a redraw queued inside the reload guard ----------------------------------------------------------

queue_redraw :: proc(data: rawptr) {
	_ = host_draw(nil, (^Host)(data), window.Frame{})
}

@(test)
a_redraw_queued_in_the_reload_guard_wakes_once_across_leave :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	h.lc.req = false
	h.lc.ack = h.lc.demand
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"Redraw"`)
	f.on_read_at = f.reads + 1
	f.on_read = queue_redraw
	f.on_data = h
	displays := h.display_requests
	dropped := h.nested_dropped
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	f.on_read = nil
	testing.expect(t, h.nested_dropped > dropped, "the draw arrived inside the guard")
	testing.expect(t, !h.redraw_pending, "the unwind consumed the queued redraw")
	testing.expect_value(t, h.display_requests, displays + 1) // exactly one wake, no duplicate
	testing.expect(t, h.lc.req || h.lc.deferred)
	ok_lc, why := lc_invariants(&h.lc)
	testing.expect(t, ok_lc, why)
	testing.expect(t, host_single_authority(h))
	// Idle polling afterwards never wakes again for the same contents.
	testing.expect_value(t, tick(h, 2 * INTERVAL), Reload_Outcome.Unchanged)
	testing.expect_value(t, h.display_requests, displays + 1)
}

// ---- an older GPU completion across a reload -----------------------------------------------------------

@(test)
an_older_gpu_completion_acknowledges_only_its_own_serial_after_a_reload :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	idx := fake_encode(t, h, 1, true) // submitted, completion outstanding
	testing.expect(t, idx >= 0)
	if idx < 0 {return}
	old_serial := h.lc.slots[idx].serial
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"Old"`)
	reads := f.reads
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	testing.expect(t, f.reads > reads)
	testing.expect(t, h.lc.demand > old_serial, "the reload raised the demand above the old frame")
	testing.expect(t, h.lc.slots[idx].state != .Free, "the old frame is still outstanding")

	reads = f.reads
	intrinsics.atomic_store_explicit(&h.slots[idx].latch.state, u32(gm.Latch_State.Completed), .Release)
	drain_slots(h)
	testing.expect_value(t, f.reads, reads) // completion handling never polls
	testing.expect_value(t, h.lc.ack, old_serial)
	testing.expect(t, h.lc.ack < h.lc.demand, "the new catalog still needs a frame")
	testing.expect_value(t, lc_occupied(&h.lc), 0)
	testing.expect_value(t, h.lc.created, h.lc.released)
	ok_lc, why := lc_invariants(&h.lc)
	testing.expect(t, ok_lc, why)
}

// ---- timer start failure, close while pending, drain timeout --------------------------------------------

@(test)
timer_start_failure_fails_startup_and_unwinds_leak_free :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	f: Lib_Fake
	fake_one(&f, lib_line("custom/rect"))
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	h.timer_fault = true
	testing.expect(t, !host_init(nil, h, window.Native{}, nil), "no watcher timer means no startup")
	testing.expect(t, h.failed)
	reads := f.reads
	testing.expect_value(t, tick(h, 10 * INTERVAL), Reload_Outcome.Skipped) // a failed host never polls
	testing.expect_value(t, f.reads, reads)
	host_free(h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

rig_up_lib :: proc(t: ^testing.T, rig: ^Session_Rig, f: ^Lib_Fake) -> bool {
	window.fake_init(&rig.fake)
	h, ok := lib_host(f, LIB_DOC)
	if !testing.expect(t, ok, "open") {
		window.fake_destroy(&rig.fake)
		return false
	}
	rig.host = h
	h.close_wait_ns = 20_000_000
	cfg := window.Config {
		title   = "test",
		width   = 800,
		height  = 600,
		backend = &rig.fake.b,
	}
	if !testing.expect(t, window.window_begin(&rig.win, cfg, production_hooks(), h, &rig.fake.b)) {
		return false
	}
	for rig.win.acquired != window.SLOTS_ALL && window.window_acquire_next(&rig.win) {}
	return testing.expect(t, window.window_enter_init(&rig.win), "init hook accepted")
}

request_close_inside_guard :: proc(data: rawptr) {
	host_request_close((^Host)(data))
}

@(test)
a_close_requested_inside_a_reload_waits_for_the_unwind :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	rig: Session_Rig
	if !rig_up_lib(t, &rig, &f) {return}
	h := rig.host
	testing.expect(t, h.libs != nil && host_watch_live(h))
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"Close"`)
	f.on_read_at = f.reads + 1
	f.on_read = request_close_inside_guard
	f.on_data = h
	testing.expect(t, rig.win.phase == .Live)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	f.on_read = nil
	testing.expect_value(t, h.close_requests, 1)
	testing.expect(t, !h.close_pending, "the close was issued by the unwind, not inside the guard")
	testing.expect(t, rig_down(&rig))
	testing.expect(t, h.libs.stopped, "closing stopped the watcher before the owners went")
	rig_free(&rig)
}

@(test)
close_with_a_pending_frame_pins_storage_and_never_polls_again :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	rig: Session_Rig
	if !rig_up_lib(t, &rig, &f) {return}
	h := rig.host
	idx := fake_encode(t, h, 1, true)
	testing.expect(t, idx >= 0)
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"Pin"`)
	window.window_request_close(&rig.win)
	window.window_unwind_begin(&rig.win)
	_ = window.window_cleanup(&rig.win)
	testing.expect(t, h.leaked && h.failed && h.lc.pinned, "the bounded wait expired and pinned the storage")
	testing.expect(t, h.libs.stopped && !host_watch_live(h))
	testing.expect(t, !timer_needed(h))
	reads := f.reads
	testing.expect_value(t, tick(h, 100 * INTERVAL), Reload_Outcome.Skipped)
	testing.expect_value(t, f.reads, reads)
	testing.expect_value(t, h.reload.commits, 0)
	intrinsics.atomic_store_explicit(&h.slots[idx].latch.state, u32(gm.Latch_State.Completed), .Release)
	drain_slots(h)
	testing.expect_value(t, lc_occupied(&h.lc), 0)
	testing.expect_value(t, f.reads, reads)
	h.leaked = false
	rig_free(&rig)
}
