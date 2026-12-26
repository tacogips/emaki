#+build darwin
#+test
package emaki_diagram_window

// Acceptance and regression tests for the library reload that need events or faults to arrive
// inside the reload guard: startup validation, allocation faults while staging, the overlay
// revision boundary, frame assembly from both presenter slots, queued resize and focus loss
// across host_enter..host_leave, read-only commits in every display state, a stop during a
// reload, the end-to-end save failure title and the smoke protocol helpers. No window, no GPU.

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import watch "../diagram_watch"
import window "../../vendor/gekko/window"

ZERO_METRICS :: window.Metrics {
	width    = 0,
	height   = 0,
	scale    = 1,
	pixel_w  = 0,
	pixel_h  = 0,
	revision = 2,
}

// ---- startup validation with --library -------------------------------------------------------

@(test)
startup_refuses_a_document_the_libraries_cannot_serve :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	f: Lib_Fake
	fake_one(&f, lib_line("custom/rect"))
	h, h_err := host_make(false)
	assert(h_err == nil)
	h.reader = watch_reader(&f)
	h.fake_clock = true
	// The connector names a port the library's shape does not define.
	doc, _ := strings.replace(LIB_DOC, `"port":"e"`, `"port":"zz"`, 1, context.temp_allocator)
	testing.expect(t, !host_open_document(h, doc, "doc.jsonl", f.paths[:f.n]))
	testing.expect(t, strings.contains(diag_text(h), "libraries: missing port"), diag_text(h))
	host_free(h)
	testing.expect_value(t, len(track.allocation_map), 0)

	// A shape the libraries do not define at all.
	h, h_err = host_make(false)
	assert(h_err == nil)
	h.reader = watch_reader(&f)
	h.fake_clock = true
	other, _ := strings.replace(LIB_DOC, `"shape":"custom/rect"`, `"shape":"custom/none"`, 1, context.temp_allocator)
	testing.expect(t, !host_open_document(h, other, "doc.jsonl", f.paths[:f.n]))
	testing.expect(t, strings.contains(diag_text(h), "libraries: missing shape"), diag_text(h))
	host_free(h)
	testing.expect_value(t, len(track.allocation_map), 0)
}

watch_reader :: proc(f: ^Lib_Fake) -> watch.Reader {
	return watch.Reader {
		data = f,
		read = lib_read,
		stat = lib_stat,
	}
}

// ---- allocation faults while staging ------------------------------------------------------------

@(test)
staging_allocation_faults_unwind_and_the_retry_commits :: proc(t: ^testing.T) {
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
	fail := Fail_Nth {
		inner     = context.allocator,
		countdown = -1,
	}
	h.allocator = mem.Allocator {
		procedure = fail_nth_proc,
		data      = &fail,
	}
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"Sweep"`)
	now := INTERVAL
	rejected := 0
	committed := false
	for n in 0 ..< 400 {
		before := state_of(h)
		fail.countdown = n
		out := tick(h, now)
		fail.countdown = -1
		now += INTERVAL
		if out == .Committed {
			committed = true
			break
		}
		testing.expect_value(t, out, Reload_Outcome.Rejected)
		testing.expectf(t, state_equal(before, state_of(h)), "allocation %d failed: nothing may change", n)
		testing.expect(t, host_single_authority(h))
		rejected += 1
	}
	testing.expect(t, committed, "the reload eventually commits once allocation succeeds")
	testing.expect(t, rejected >= 1, "at least one allocation was injected into staging")
	ok_lc, why := lc_invariants(&h.lc)
	testing.expect(t, ok_lc, why)
	host_free(h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// ---- overlay revision boundary ------------------------------------------------------------------

@(test)
overlay_revision_at_max_refuses_even_the_bind_alone :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"M"`)
	before := state_of(h)
	saved := h.ctrl.overlay_rev
	h.ctrl.overlay_rev = max(u64) // the bind bump would wrap
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Rejected)
	testing.expect(t, state_equal(before, state_of(h)))
	h.ctrl.overlay_rev = max(u64) - 1 // exactly one bump left: the bind alone fits
	testing.expect_value(t, tick(h, 2 * INTERVAL), Reload_Outcome.Committed)
	h.ctrl.overlay_rev = saved
}

// ---- frames from both presenter slots ------------------------------------------------------------

@(test)
frames_assemble_from_both_presenter_slots_after_reloads :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	seen: [2]bool
	seen[h.active_slot] = true
	last_rev := active_presenter(h).revision
	for i in 1 ..= 3 {
		f.bytes[0] = lib_edit(base, `"name":"Rect"`, fmt.tprintf(`"name":"P%d"`, i))
		testing.expect_value(t, tick(h, u64(i) * INTERVAL), Reload_Outcome.Committed)
		seen[h.active_slot] = true
		rev := active_presenter(h).revision
		testing.expect(t, rev > last_rev, "a strictly newer scene revision after the reload")
		meta: Frame_Meta
		_, err := compose_prepare(h, HEADLESS_METRICS, &meta)
		testing.expect_value(t, err, Compose_Error.None)
		testing.expect_value(t, meta.gen, gen_of(h))
		testing.expect_value(t, meta.catalog_epoch, h.binding.catalog_epoch)
		testing.expect(t, active_presenter(h).revision >= rev)
		last_rev = active_presenter(h).revision
	}
	testing.expect(t, seen[0] && seen[1], "both presenter slots served a frame")
}

// ---- events queued inside the reload guard ---------------------------------------------------------

queue_resize_and_blur :: proc(data: rawptr) {
	h := (^Host)(data)
	host_resize(nil, h, ZERO_METRICS)
	host_focus(nil, h, false)
}

@(test)
zero_resize_and_focus_loss_queued_during_a_reload_apply_at_leave :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	h.lc.req = false
	h.lc.ack = h.lc.demand
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"Q"`)
	f.on_read_at = f.reads + 1 // the first read of the next poll runs inside host_enter..host_leave
	f.on_read = queue_resize_and_blur
	f.on_data = h
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	f.on_read = nil
	testing.expect(t, h.resize_coalesced >= 1 && h.nested_dropped >= 1, "the events arrived inside the guard")
	testing.expect(t, !h.has_pending_resize && !h.focus_pending, "both were applied when the guard left")
	testing.expect(t, h.lc.susp, "the zero extent suspended drawing")
	testing.expect(t, !h.capture && !h.swallow)
	ok_lc, why := lc_invariants(&h.lc)
	testing.expect(t, ok_lc, why)
	testing.expect(t, host_single_authority(h))

	// The retained damage is drawn after the resume, which issues the display request.
	before := h.display_requests
	host_resize(nil, h, HEADLESS_METRICS)
	testing.expect(t, !h.lc.susp)
	testing.expect(t, h.display_requests > before)
	ok_lc, why = lc_invariants(&h.lc)
	testing.expect(t, ok_lc, why)
}

// ---- read-only commits in every display state ----------------------------------------------------

@(test)
read_only_commits_while_suspended_deferred_or_requested :: proc(t: ^testing.T) {
	for state in 0 ..< 3 {
		f: Lib_Fake
		base := lib_line("custom/rect")
		fake_one(&f, base)
		h, ok := lib_host(&f, LIB_DOC, true)
		testing.expect(t, ok)
		if !ok {return}
		h.lc.req = false
		h.lc.ack = h.lc.demand
		switch state {
		case 0:
			h.lc.susp = true
		case 1:
			h.lc.deferred = true
		case 2:
			h.lc.req = true // a request is already outstanding
		}
		before := state_of(h)
		displays := h.display_requests
		f.bytes[0] = lib_edit(base, `"name":"Rect"`, fmt.tprintf(`"name":"RO%d"`, state))
		testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
		testing.expect(t, document_state_equal(before, state_of(h)))
		testing.expect(t, !h.lc.editable && !h.lc.violation)
		testing.expect_value(t, h.display_requests, displays) // never a second wake
		ok_lc, why := lc_invariants(&h.lc)
		testing.expect(t, ok_lc, why)
		host_free(h)
	}
}

// ---- no I/O outside the poll ------------------------------------------------------------------------

@(test)
draw_and_completion_paths_never_read_libraries :: proc(t: ^testing.T) {
	f: Lib_Fake
	fake_one(&f, lib_line("custom/rect"))
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	reads := f.reads
	testing.expect(t, !host_draw(nil, h, window.Frame{}))
	drain_slots(h)
	reconcile_now(h)
	testing.expect_value(t, f.reads, reads)
	testing.expect_value(t, h.reload.ticks, 0)
}

// ---- stop during a reload -------------------------------------------------------------------------------

stop_during_read :: proc(data: rawptr) {
	host_watch_stop((^Host)(data))
}

@(test)
a_stop_inside_the_reload_leaves_a_consistent_host_and_frees_everything :: proc(t: ^testing.T) {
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
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"Stop"`)
	f.on_read_at = f.reads + 1
	f.on_read = stop_during_read
	f.on_data = h
	reads_before := f.reads
	catalog_before := h.active_cat
	out := tick(h, INTERVAL)
	f.on_read = nil
	testing.expect(t, out != .Committed)
	testing.expect_value(t, h.reload.commits, 0)
	testing.expect(t, h.active_cat == catalog_before)
	testing.expect_value(t, f.reads, reads_before + 1) // Pass 1 read only: no Pass 2
	testing.expect(t, !h.busy)
	testing.expect(t, host_single_authority(h))
	reads := f.reads
	testing.expect_value(t, tick(h, 10 * INTERVAL), Reload_Outcome.Skipped) // admission is closed
	testing.expect_value(t, f.reads, reads)
	testing.expect(t, !timer_needed(h))
	host_free(h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// ---- save failure and title across a reload ----------------------------------------------------------

@(test)
a_failed_save_and_the_dirty_title_survive_a_reload :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	drag_box(h, 90, 160)
	testing.expect(t, !h.lc.clean)
	host_save(h) // the document has no file: a real failed save through the production path
	testing.expect_value(t, string(h.save_fail[:h.save_fail_len]), "no file to save")

	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"T"`)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	sb := strings.builder_make(context.temp_allocator)
	build_title(h, &sb)
	title := strings.to_string(sb)
	testing.expect(t, strings.contains(title, "no file to save"), title)
	testing.expect(t, strings.contains(title, "•"), title) // still dirty
	testing.expect(t, strings.contains(title, "libraries reloaded"), title)
	testing.expect(t, !h.lc.clean)
}

// ---- smoke protocol helpers ---------------------------------------------------------------------------

@(test)
smoke_options_accept_either_order_and_json_strings_escape :: proc(t: ^testing.T) {
	a := parse_cli({"dw", "--smoke", "--library", "a.jsonl"})
	testing.expect(t, a.ok, a.msg)
	testing.expect_value(t, a.mode, Mode.Smoke)
	testing.expect_value(t, a.nlibs, 1)
	b := parse_cli({"dw", "--library", "a.jsonl", "--smoke"})
	testing.expect(t, b.ok, b.msg)
	testing.expect_value(t, b.mode, Mode.Smoke)
	testing.expect_value(t, b.nlibs, 1)
	c := parse_cli({"dw", "--library", "a.jsonl", "--library", "b.jsonl", "--smoke"})
	testing.expect(t, c.ok, c.msg)
	testing.expect_value(t, c.nlibs, 2)

	sb := strings.builder_make(context.temp_allocator)
	write_json_string(&sb, "a\"b\\c\n\x01é/x")
	testing.expect_value(t, strings.to_string(sb), `"a\"b\\c\u000a\u0001é/x"`)
	sb2 := strings.builder_make(context.temp_allocator)
	write_json_string(&sb2, "")
	testing.expect_value(t, strings.to_string(sb2), `""`)
}
