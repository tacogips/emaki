#+test
#+build darwin
package emaki_drawing_window

// Round 2 regressions (review findings 2 to 9): the clean Cmd-S rule, the close and quit
// guard, the work a modal alert queues, the deferred-draw unwind, the draw-layer completion
// protocol (drain, reconcile, bounded close wait, service tick), the file-safety rules and
// the rich-row comparison of the independent verification. Every file lives in a disposable
// sandbox below .raven; nothing outside it is created, read or modified. Each positive case
// has a negative control.

import "base:intrinsics"
import ctypes "core:c"
import "core:strings"
import "core:mem"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import d "../drawing"
import c "../rich_codec"
import rich "../rich"
import gm "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"

foreign import libc_flags "system:System"

@(default_calling_convention = "c")
foreign libc_flags {
	@(link_name = "chflags")
	sys_chflags :: proc(path: cstring, flags: ctypes.uint) -> ctypes.int ---
}

UF_NODUMP :: ctypes.uint(0x1)
AT_FDCWD :: ctypes.int(-2)

SMALL_METRICS :: window.Metrics {
	width    = 700,
	height   = 500,
	scale    = 1,
	pixel_w  = 700,
	pixel_h  = 500,
	revision = 2,
}

// Removes the named files and the directory; true only when nothing else was left behind.
sandbox_clean :: proc(dir: string, names: ..string) -> bool {
	for n in names {
		_ = sys_unlink(cstr(sandbox_path(dir, n)))
	}
	return sys_rmdir(cstr(dir)) == 0
}

// ---- clean Cmd-S -----------------------------------------------------------------------------

@(test)
test_cmd_s_on_a_clean_file_writes_nothing :: proc(t: ^testing.T) {
	dir, path, ok := fixture_sandbox(t)
	if !ok {return}
	defer sandbox_remove(dir, "fixture.json")
	before := fs_ident_of(t, path)
	h, hok := host_make_file(path, false)
	if !hok {
		testing.expect(t, false)
		return
	}
	defer host_free(h)
	testing.expect(t, h.lc.clean)
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	testing.expect_value(t, h.io_calls, 1) // the open only
	testing.expect_value(t, h.lc.baseline, u64(1))
	testing.expect(t, !h.lc.saving && !h.lc.save_off)
	testing.expect_value(t, status_text(h), "nothing to save")
	testing.expect(t, fs_ident_of(t, path) == before, "inode, size and times are untouched")
	got, _ := read_back(path)
	testing.expect_value(t, got, SMOKE_FIXTURE)
	// Negative control: once the document is modified the same shortcut does write.
	draw_one_rect(h)
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	testing.expect_value(t, h.io_calls, 2)
	testing.expect_value(t, h.lc.baseline, u64(2))
	testing.expect(t, fs_ident_of(t, path) != before)
}

// ---- Escape ----------------------------------------------------------------------------------

@(test)
test_escape_clears_space_and_cancels_a_pressed_button :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	_ = key(h, window.KEY_SPACE)
	testing.expect(t, h.space)
	_ = key(h, window.KEY_ESCAPE)
	testing.expect(t, !h.space, "Escape drops the Space pan state")
	x, y := cell_center(h.layout.cells[Ctl.Rect])
	pointer(h, .Down, x, y)
	testing.expect(t, h.route == .Button && h.has_pressed)
	before := h.display_requests
	_ = key(h, window.KEY_ESCAPE)
	testing.expect(t, h.route == .None && !h.has_pressed)
	testing.expect(t, h.display_requests > before, "the cancelled press is redrawn")
	pointer(h, .Up, x, y)
	testing.expect_value(t, host_canvas(h).tool, d.Draw_Tool.Pen)
	// Negative control: the same press without Escape activates the control.
	press_ctl(h, .Rect)
	testing.expect_value(t, host_canvas(h).tool, d.Draw_Tool.Rect)
}

// ---- toolbar labels ------------------------------------------------------------------------------

@(test)
test_toolbar_labels_are_spelled_out :: proc(t: ^testing.T) {
	testing.expect_value(t, ctl_label(.Width_Minus), "Width -")
	testing.expect_value(t, ctl_label(.Width_Plus), "Width +")
	testing.expect_value(t, ctl_label(.Zoom_Minus), "Zoom -")
	testing.expect_value(t, ctl_label(.Zoom_Plus), "Zoom +")
	l := layout_compute(WINDOW_WIDTH, WINDOW_HEIGHT)
	for ctl in Ctl {
		testing.expect(t, l.visible[ctl])
		// Room for roughly seven glyphs of the 13 point face.
		testing.expect(t, l.cells[ctl].w >= 54, "a cell is wide enough for its label")
	}
	testing.expect_value(t, l.rows, 1)
}

@(test)
test_baseline_ceiling_fails_instead_of_saturating :: proc(t: ^testing.T) {
	lc: Lifecycle
	testing.expect(t, lc_open(&lc, 1, true, 2)) // baseline 1 -> 2 fits, 2 -> 3 does not
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Granted)
	lc_save_end(&lc, .Verified, true)
	testing.expect(t, lc.baseline == 2 && !lc.failed)
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Granted)
	lc_save_end(&lc, .Verified, true)
	testing.expect(t, lc.baseline == 2 && lc.failed, "the counter is refused, not saturated")
	ok, why := lc_invariants(&lc)
	testing.expectf(t, ok, "%s", why)
}

// ---- quit and the guard bookkeeping ------------------------------------------------------------

@(test)
test_quit_never_terminates_a_session_directly :: proc(t: ^testing.T) {
	testing.expect_value(t, terminate_reply(nil), NS_TERMINATE_NOW)
	// A live clean session closes through the window.
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	testing.expect_value(t, terminate_reply(h), NS_TERMINATE_CANCEL)
	testing.expect(t, h.close_approved && h.close_requests == 1 && h.lc.phase == .Stopping)
	// A second quit while stopping still cancels and requests the same stop again.
	testing.expect_value(t, terminate_reply(h), NS_TERMINATE_CANCEL)
	testing.expect_value(t, h.close_requests, 2)
	// A failed session unwinds with its failure instead of exiting with status zero.
	hf := demo_host(t, false)
	if hf == nil {return}
	defer host_free(hf)
	fail(hf, "injected failure")
	requests := hf.close_requests
	testing.expect_value(t, terminate_reply(hf), NS_TERMINATE_CANCEL)
	testing.expect(t, hf.failed && hf.close_requests == requests + 1)
	// An unsaved session asks first: nothing is closed, still no direct termination.
	hd := demo_host(t, false)
	if hd == nil {return}
	defer host_free(hd)
	draw_one_rect(hd)
	testing.expect_value(t, terminate_reply(hd), NS_TERMINATE_CANCEL)
	testing.expect(t, hd.lc.phase == .Live && hd.decision_pending && !hd.close_approved)
}

@(test)
test_guard_forgets_the_previous_delegates :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	other := demo_host(t, false)
	if other == nil {return}
	defer host_free(other)
	fake_win := (^NS.Object)(uintptr(0x1000))
	fake_app := (^NS.Object)(uintptr(0x2000))
	testing.expect(t, guard_idle())
	guard_seed(h, fake_win, fake_app)
	testing.expect(t, !guard_idle())
	// Negative control: another host's uninstall never clears this session's bookkeeping.
	guard_uninstall(other)
	testing.expect(t, !guard_idle())
	guard_uninstall(h)
	testing.expect(t, guard_idle(), "no pointer to a released delegate is retained")
	guard_seed(h, fake_win, fake_app)
	guard_release(h)
	testing.expect(t, guard_idle())
}

// ---- the decision alert ------------------------------------------------------------------------

alert_queues_work :: proc(h: ^Host, can_save: bool) -> Close_Choice {
	// What AppKit delivers while the modal alert spins its own event loop.
	host_resize(nil, h, SMALL_METRICS)
	host_focus(nil, h, false)
	_ = key(h, window.KEY_SPACE, {}, .Up)
	_ = key(h, window.KEY_W, {.Command})
	return .Cancel
}

alert_queues_work_then_discards :: proc(h: ^Host, can_save: bool) -> Close_Choice {
	_ = alert_queues_work(h, can_save)
	return .Discard
}

expect_nothing_queued :: proc(t: ^testing.T, h: ^Host) {
	testing.expect(t, !h.in_decision && !h.has_pending_resize && !h.focus_pending && !h.space_up_pending && !h.close_intent)
	testing.expect(t, !h.redraw_pending && !h.title_dirty)
}

@(test)
test_close_decision_applies_work_queued_during_the_alert :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	draw_one_rect(h)
	_ = key(h, window.KEY_SPACE)
	testing.expect(t, h.space)
	h.ask = alert_queues_work
	testing.expect(t, !host_close_intent(h))
	testing.expect(t, h.decision_pending)
	host_run_decision(h)
	expect_nothing_queued(t, h)
	testing.expect_value(t, h.metrics.width, 700.0)
	testing.expect(t, h.layout.size == [2]f64{700, 500}, "the queued resize reached the layout")
	testing.expect(t, !h.space, "the queued blur and Space release were applied")
	testing.expect(t, h.lc.phase == .Live && !h.lc.clean && !h.decision_pending, "Cancel keeps the window and its edits")
	// Discard applies the same queued work and still closes.
	h2 := demo_host(t, false)
	if h2 == nil {return}
	defer host_free(h2)
	draw_one_rect(h2)
	h2.ask = alert_queues_work_then_discards
	testing.expect(t, !host_close_intent(h2))
	host_run_decision(h2)
	expect_nothing_queued(t, h2)
	testing.expect(t, h2.layout.size == [2]f64{700, 500})
	testing.expect(t, h2.lc.phase == .Stopping && h2.close_approved)
	// Negative control: without the queued work nothing changes the viewport.
	h3 := demo_host(t, false)
	if h3 == nil {return}
	defer host_free(h3)
	draw_one_rect(h3)
	h3.ask = proc(h: ^Host, can_save: bool) -> Close_Choice {return .Cancel}
	testing.expect(t, !host_close_intent(h3))
	host_run_decision(h3)
	testing.expect(t, h3.layout.size == [2]f64{1100, 720})
}

// ---- the deferred-draw unwind ------------------------------------------------------------------

@(test)
test_deferred_draw_unwind_keeps_its_wake_for_the_timer :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	// A draw deferred its frame and is still on Gekko's stack while work queued up.
	h.busy = true
	h.draw_deferred = true
	h.lc.req = false
	h.lc.deferred = true
	wakes := h.lc.wakes
	h.pending_resize = SMALL_METRICS
	h.has_pending_resize = true
	h.focus_pending = true
	h.redraw_pending = true
	host_leave(h)
	testing.expect(t, !h.busy && !h.draw_deferred && !h.unwinding, "every flag is cleared by the outermost leave")
	testing.expect_value(t, h.lc.wakes, wakes)
	testing.expect(t, h.lc.deferred && !h.lc.req, "the damage stays retained for the timer")
	testing.expect(t, h.redraw_pending, "the owed redraw waits for the service tick")
	testing.expect(t, h.layout.size == [2]f64{700, 500} && !h.has_pending_resize && !h.focus_pending)
	ok, why := lc_invariants(&h.lc)
	testing.expectf(t, ok, "%s", why)
	// Negative control: the same unwind of an ordinary section does consume the wake.
	h2 := demo_host(t, false)
	if h2 == nil {return}
	defer host_free(h2)
	h2.busy = true
	h2.lc.req = false
	h2.lc.deferred = true
	h2.redraw_pending = true
	host_leave(h2)
	testing.expect_value(t, h2.lc.wakes, u64(1))
	testing.expect(t, !h2.lc.deferred && h2.lc.req && !h2.redraw_pending)
}

@(test)
test_service_tick_is_the_only_consumer_of_the_owed_redraw :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	w: window.Window
	h.win = &w
	defer h.win = nil
	h.redraw_pending = true
	h.lc.req = false
	h.lc.deferred = true
	host_tick(h)
	testing.expect(t, !h.redraw_pending, "the tick that issued the wake clears the owed redraw")
	testing.expect_value(t, h.lc.wakes, u64(1))
	testing.expect(t, h.lc.req && !h.lc.deferred)
	// A later ordinary unwind cannot wake a second time.
	h.busy = true
	host_leave(h)
	testing.expect_value(t, h.lc.wakes, u64(1))
}

@(test)
test_deferring_on_a_cleanly_stopped_window_is_not_a_rejection :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	w: window.Window
	w.stopped = true
	h.win = &w
	defer h.win = nil
	// Gekko itself refuses a deferral on a stopped window; that refusal read as the draw hook
	// failing and turned a clean close into Draw_Rejected.
	testing.expect(t, !window.defer_frame(&w))
	testing.expect(t, host_defer_frame(h), "a stopped window abandons the frame by itself")
	testing.expect(t, defer_attempt(h) && !h.failed)
	testing.expect_value(t, h.defers, 2)
}

// ---- completion slots at the draw layer ---------------------------------------------------------

// Stages one encoded attempt exactly as host_draw leaves it: reserved, prepared, encoded and
// marked pending in its host slot. Returns -1 when no slot could be reserved.
stage_slot :: proc(t: ^testing.T, h: ^Host, seq: u32, has_sub: bool) -> int {
	dec, idx := lc_begin_draw(&h.lc, seq, true)
	testing.expect_value(t, dec, Draw_Decision.Go)
	if dec != .Go {
		return -1
	}
	lc_prepared(&h.lc, true)
	testing.expect(t, lc_encoded(&h.lc, idx, has_sub))
	hs := &h.slots[idx]
	hs.inc = h.lc.slots[idx].inc
	hs.meta = Frame_Meta {
		seq = seq,
	}
	hs.used = true // occupied, with a latch still pending
	return idx
}

// What the Metal completion block does as its last access.
complete_slot :: proc(h: ^Host, idx: int, ok: bool) {
	state := gm.Latch_State.Completed if ok else gm.Latch_State.Failed
	intrinsics.atomic_store_explicit(&h.slots[idx].latch.state, u32(state), .Release)
}

@(test)
test_drain_slots_settles_each_completion_once :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	idx := stage_slot(t, h, 1, true)
	if idx < 0 {return}
	// Negative control: nothing finished, nothing is settled.
	drain_slots(h)
	testing.expect(t, lc_occupied(&h.lc) == 1 && host_slot_state(h, idx) == SLOT_PENDING)
	testing.expect_value(t, h.frames_ok, 0)
	serial := h.lc.slots[idx].serial
	complete_slot(h, idx, true)
	drain_slots(h)
	testing.expect_value(t, h.frames_ok, 1)
	testing.expect_value(t, h.lc.ack, serial)
	testing.expect(t, h.lc.created == 1 && h.lc.released == 1)
	testing.expect(t, lc_occupied(&h.lc) == 0 && host_slot_state(h, idx) == SLOT_FREE)
	// A replayed completion for the now free slot changes nothing.
	complete_slot(h, idx, true)
	drain_slots(h)
	testing.expect(t, h.frames_ok == 1 && h.lc.released == 1 && h.lc.ack == serial && !h.failed)
	ok, why := lc_invariants(&h.lc)
	testing.expectf(t, ok, "%s", why)
}

@(test)
test_drain_slots_ignores_a_forged_incarnation :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	idx := stage_slot(t, h, 1, true)
	if idx < 0 {return}
	h.slots[idx].inc += 99 // a completion for another incarnation
	complete_slot(h, idx, true)
	drain_slots(h)
	testing.expect(t, h.frames_ok == 0 && h.lc.ack == 0 && h.lc.released == 0, "the forged report acknowledges nothing")
	testing.expect(t, lc_occupied(&h.lc) == 1, "the real attempt stays outstanding")
}

@(test)
test_drain_slots_latches_an_error_completion :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	idx := stage_slot(t, h, 1, true)
	if idx < 0 {return}
	complete_slot(h, idx, false)
	drain_slots(h)
	testing.expect(t, h.failed && h.lc.failed && h.frame_errors == 1 && h.frames_ok == 0)
	testing.expect(t, h.close_requests > 0, "a failed frame asks for an orderly close")
	testing.expect(t, h.lc.ack == 0 && h.lc.released == 1, "no acknowledgement, the obligation is released")
	// host_draw refuses to draw once the failure is latched.
	testing.expect(t, !host_draw(nil, h, window.Frame{}))
}

@(test)
test_reconcile_abandons_only_what_gekko_never_committed :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	a := stage_slot(t, h, 5, true)
	b := stage_slot(t, h, 6, true)
	if a < 0 || b < 0 {return}
	reconcile(h, 5)
	testing.expect_value(t, h.lc.slots[a].state, Slot_State.Submitted)
	testing.expect(t, host_slot_state(h, a) == SLOT_PENDING, "a committed attempt keeps waiting for its completion")
	testing.expect_value(t, h.lc.slots[b].state, Slot_State.Free)
	testing.expect(t, host_slot_state(h, b) == SLOT_FREE, "the uncommitted attempt is retired")
	testing.expect(t, h.lc.deferred, "its damage is retained")
	testing.expect(t, h.lc.created == 2 && h.lc.released == 1)
	complete_slot(h, a, true)
	drain_slots(h)
	testing.expect(t, h.lc.created == 2 && h.lc.released == 2 && lc_occupied(&h.lc) == 0)
	ok, why := lc_invariants(&h.lc)
	testing.expectf(t, ok, "%s", why)
}

@(test)
test_drain_for_close_is_bounded_and_drains_late_completions :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	idx := stage_slot(t, h, 1, true)
	if idx < 0 {return}
	lc_close(&h.lc)
	h.close_wait_ns = 2_000_000
	start := now_ns()
	drain_for_close(h)
	elapsed := now_ns() - start
	testing.expect(t, lc_occupied(&h.lc) == 1 && !lc_drain(&h.lc), "an outstanding completion is never assumed")
	testing.expect(t, elapsed >= 2_000_000 && elapsed < 2_000_000_000, "the wait is bounded")
	complete_slot(h, idx, true)
	drain_for_close(h)
	testing.expect(t, lc_occupied(&h.lc) == 0 && lc_drain(&h.lc))
}

// ---- file safety ------------------------------------------------------------------------------

Swap_Hook :: struct {
	path: string,
	swap: string,
	data: string,
}

// An uncooperative writer replaces the destination by a new inode with identical bytes.
swap_inode_hook :: proc(user: rawptr) {
	s := (^Swap_Hook)(user)
	if write_new(s.swap, s.data) {
		_ = sys_renameat(AT_FDCWD, cstr(s.swap), AT_FDCWD, cstr(s.path))
	}
}

Write_Plan :: struct {
	calls:      int,
	zero_after: int, // zero progress once this many calls were made (0: never)
}

short_write_hook :: proc(user: rawptr, fd: ctypes.int, buf: rawptr, n: int) -> int {
	p := (^Write_Plan)(user)
	p.calls += 1
	if p.zero_after > 0 && p.calls > p.zero_after {
		return 0
	}
	return int(sys_write(fd, buf, ctypes.size_t(min(n, 7))))
}

@(test)
test_save_refuses_a_replaced_inode_with_identical_bytes :: proc(t: ^testing.T) {
	dir, path, ok := fixture_sandbox(t)
	if !ok {return}
	h, hok := host_make_file(path, false)
	if !hok {
		testing.expect(t, false)
		sandbox_remove(dir, "fixture.json")
		return
	}
	draw_one_rect(h)
	hook := Swap_Hook{path, sandbox_path(dir, "swap.json"), SMOKE_FIXTURE}
	h.fs.hooks.user = &hook
	h.fs.hooks.before_rename = swap_inode_hook
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	testing.expect(t, !h.lc.clean && h.lc.baseline == 1 && !h.lc.save_off && h.lc.phase == .Live)
	testing.expect(t, strings.contains(status_text(h), "changed"), "the replacement is reported as an external change")
	got, _ := read_back(path)
	testing.expect_value(t, got, SMOKE_FIXTURE)
	host_free(h)
	testing.expect(t, sandbox_clean(dir, "fixture.json"), "no temporary or swap file is left behind")
}

@(test)
test_save_survives_short_writes_and_fails_on_zero_progress :: proc(t: ^testing.T) {
	dir, path, ok := fixture_sandbox(t)
	if !ok {return}
	h, hok := host_make_file(path, false)
	if !hok {
		testing.expect(t, false)
		sandbox_remove(dir, "fixture.json")
		return
	}
	draw_one_rect(h)
	// Zero progress after two short writes: the save fails before the rename.
	stall := Write_Plan {
		zero_after = 2,
	}
	h.fs.hooks.user = &stall
	h.fs.hooks.write = short_write_hook
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	testing.expect(t, stall.calls == 3 && !h.lc.clean && h.lc.baseline == 1)
	testing.expect(t, strings.contains(status_text(h), "write failed"))
	got, _ := read_back(path)
	testing.expect_value(t, got, SMOKE_FIXTURE)
	// Short writes that keep making progress complete and verify.
	steady: Write_Plan
	h.fs.hooks.user = &steady
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	testing.expect(t, steady.calls > 3, "the payload needed several short writes")
	testing.expect(t, h.lc.clean && h.lc.baseline == 2)
	got, _ = read_back(path)
	testing.expect(t, strings.has_suffix(got, `"title":"Keep"}]}`) && got != SMOKE_FIXTURE)
	host_free(h)
	testing.expect(t, sandbox_clean(dir, "fixture.json"), "the failed attempt removed its temporary")
}

@(test)
test_save_refuses_a_parent_replaced_by_a_symbolic_link :: proc(t: ^testing.T) {
	dir := sandbox_make()
	testing.expect(t, dir != "")
	if dir == "" {return}
	sub := sandbox_path(dir, "sub")
	sub2 := sandbox_path(dir, "sub2")
	testing.expect_value(t, sys_mkdir(cstr(sub), 0o700), 0)
	file := sandbox_path(sub, "fixture.json")
	testing.expect(t, write_new(file, SMOKE_FIXTURE))
	h, hok := host_make_file(file, false)
	if hok {
		draw_one_rect(h)
		// The directory moves away and a link with the old name points at it: the retained
		// descriptor still names the same directory, the path no longer does.
		testing.expect_value(t, sys_renameat(AT_FDCWD, cstr(sub), AT_FDCWD, cstr(sub2)), 0)
		testing.expect_value(t, sys_symlink(cstr("sub2"), cstr(sub)), 0)
		testing.expect(t, key(h, window.KEY_S, {.Command}))
		got, _ := read_back(sandbox_path(sub2, "fixture.json"))
		testing.expect_value(t, got, SMOKE_FIXTURE)
		testing.expect(t, !h.lc.clean && h.lc.baseline == 1)
		testing.expect(t, strings.contains(status_text(h), "parent"), "the refusal names the parent directory")
		host_free(h)
	} else {
		testing.expect(t, false, "the file opens")
	}
	_ = sys_unlink(cstr(sub))
	_ = sys_unlink(cstr(file))
	_ = sys_unlink(cstr(sandbox_path(sub2, "fixture.json")))
	_ = sys_rmdir(cstr(sub))
	testing.expect_value(t, sys_rmdir(cstr(sub2)), 0)
	testing.expect_value(t, sys_rmdir(cstr(dir)), 0)
}

@(test)
test_writable_open_refuses_bsd_file_flags :: proc(t: ^testing.T) {
	dir, path, ok := fixture_sandbox(t)
	if !ok {return}
	defer sandbox_remove(dir, "fixture.json")
	testing.expect_value(t, sys_chflags(cstr(path), UF_NODUMP), 0)
	fs: File_State
	data, err := file_open(&fs, path, context.allocator, true)
	testing.expect_value(t, err, File_Error.Unsupported_Metadata)
	testing.expect(t, data == nil)
	file_state_destroy(&fs)
	hw, hw_err := host_make(.File, false)
	assert(hw_err == nil)
	testing.expect(t, !host_open_path(hw, path))
	host_free(hw)
	// Read-only opening is unaffected, and so is a file without flags.
	data, err = file_open(&fs, path, context.allocator, false)
	testing.expect_value(t, err, File_Error.None)
	delete(data)
	file_state_destroy(&fs)
	testing.expect_value(t, sys_chflags(cstr(path), 0), 0)
	data, err = file_open(&fs, path, context.allocator, true)
	testing.expect_value(t, err, File_Error.None)
	delete(data)
	file_state_destroy(&fs)
}

// ---- rich rows in the independent verification -----------------------------------------------

// Source bytes with every non-canvas row type, produced by the codec from the fixture's two
// canvases. `variant` changes exactly one field while keeping every count.
rich_bytes :: proc(env: ^c.Doc_Envelope, variant: int) -> (out: []u8, ok: bool) {
	if c.decode(env, SMOKE_FIXTURE).code != .None {
		return nil, false
	}
	bold, col_r, size, indent := true, f32(0.25), f32(14.5), f32(12)
	heading, eid, alt, ascent, lang := u8(1), u64(7), "alt", f32(8), "en"
	switch variant {
	case 1:
		bold = false
	case 2:
		col_r = 0.26
	case 3:
		size = 14.75
	case 4:
		indent = 12.5
	case 5:
		heading = 2
	case 6:
		eid = 8
	case 7:
		alt = "alt2"
	case 8:
		ascent = 9
	case 9:
		lang = "fr"
	}
	spans := [?]rich.Rich_Span{{from = 0, to = 5, bold = {true, bold}, font_size = {true, size}, color = {true, {col_r, 0.5, 0.75, 1}}}}
	blocks := [?]rich.Block_Entry{{line = 1, layout = {align = .Center, indent = indent, space_before = 2, space_after = 3, heading_level = heading, background = {true, {0.1, 0.2, 0.3, 1}}}}}
	elements := [?]rich.Rich_Element{{id = eid, pos = 2, display = .Inline, media = rich.Image{src = "a.png", alt = alt}, metrics = {10, 12, ascent}}}
	v := c.view(env)
	v.language = {true, lang}
	v.text = "hello\nworld"
	v.spans = spans[:]
	v.blocks = blocks[:]
	v.elements = elements[:]
	enc: c.Encoded
	defer c.encoded_destroy(&enc)
	if c.encode(&enc, v).code != .None {
		return nil, false
	}
	return owned(c.json(&enc)), true
}

@(test)
test_verify_proposed_compares_every_rich_row_field :: proc(t: ^testing.T) {
	env0: c.Doc_Envelope
	defer c.destroy(&env0)
	base, bok := rich_bytes(&env0, 0)
	testing.expect(t, bok, "the rich source encodes")
	if !bok {return}
	defer delete(base)
	doc: Doc
	e := doc_open_bytes(&doc, owned(string(base)), true, context.allocator)
	testing.expect_value(t, e, Load_Error.None)
	if e != .None {return}
	defer doc_destroy(&doc)
	testing.expect(t, verify_proposed(base, doc_view(&doc), context.allocator), "the intended bytes verify")
	// Every variant keeps all counts and decodes and re-encodes stably, so only a
	// field-for-field comparison can refuse it.
	for variant in 1 ..= 9 {
		envv: c.Doc_Envelope
		bytes, vok := rich_bytes(&envv, variant)
		testing.expectf(t, vok, "variant %d encodes", variant)
		if vok {
			testing.expectf(t, !verify_proposed(bytes, doc_view(&doc), context.allocator), "variant %d must not verify", variant)
			delete(bytes)
		}
		c.destroy(&envv)
	}
}

@(test)
test_two_saves_preserve_every_unrelated_row :: proc(t: ^testing.T) {
	env0: c.Doc_Envelope
	defer c.destroy(&env0)
	base, bok := rich_bytes(&env0, 0)
	testing.expect(t, bok)
	if !bok {return}
	defer delete(base)
	dir := sandbox_make()
	testing.expect(t, dir != "")
	if dir == "" {return}
	path := sandbox_path(dir, "rich.json")
	testing.expect(t, write_new(path, string(base)))
	h, hok := host_make_file(path, false)
	if !hok {
		testing.expect(t, false)
		sandbox_remove(dir, "rich.json")
		return
	}
	press_ctl(h, .Rect)
	drag_rect(h, 40, 48, 160, 112)
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	drag_rect(h, 200, 60, 320, 140)
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	testing.expect_value(t, h.lc.baseline, u64(3))
	host_free(h)
	got, _ := read_back(path)
	want: c.Doc_Envelope
	have: c.Doc_Envelope
	defer c.destroy(&want)
	defer c.destroy(&have)
	testing.expect_value(t, c.decode(&want, string(base)).code, c.Error.None)
	testing.expect_value(t, c.decode(&have, got).code, c.Error.None)
	a, b := c.view(&want), c.view(&have)
	testing.expect(t, a.text == b.text && a.doc_format == b.doc_format)
	testing.expect(t, b.language.present && b.language.value == "en")
	if len(a.spans) == 1 && len(b.spans) == 1 && len(a.blocks) == 1 && len(b.blocks) == 1 && len(a.elements) == 1 && len(b.elements) == 1 {
		testing.expect(t, span_equal(a.spans[0], b.spans[0]), "the span survives both saves")
		testing.expect(t, block_equal(a.blocks[0], b.blocks[0]), "the block survives both saves")
		testing.expect(t, element_equal(a.elements[0], b.elements[0]), "the element and its id survive both saves")
	} else {
		testing.expect(t, false, "span, block and element counts are preserved")
	}
	if len(a.canvases) == 2 && len(b.canvases) == 2 {
		testing.expect(t, canvas_persistent_equal(&a.canvases[1], &b.canvases[1]), "the second canvas is byte for byte the original")
		testing.expect_value(t, len(d.shapes(&b.canvases[0])), 2)
	} else {
		testing.expect(t, false, "both canvases are preserved")
	}
	testing.expect(t, sandbox_clean(dir, "rich.json"), "nothing else was created")
}

// A close that timed out pins the Host: host_free releases nothing until the owner has seen
// every obligation settle, and then releases it exactly once.
@(test)
host_free_keeps_a_pinned_host_until_it_retires :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	// The failing path abandons its allocations to the tracker, which is dropped with it.
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	h := demo_host(t, false)
	if h == nil {return}
	h.close_wait_ns = 2_000_000
	idx := stage_slot(t, h, 1, true)
	if idx < 0 {return}
	host_close(nil, h, {}, {})
	if !testing.expect(t, h.leaked && h.failed && h.lc.pinned, "the close timed out") {return}
	host_free(h)
	if !testing.expect(t, rawptr(h) in track.allocation_map, "a pinned Host is kept") {return}
	complete_slot(h, idx, true)
	drain_slots(h)
	drain_slots(h) // a duplicate report finds a free slot
	testing.expect_value(t, lc_occupied(&h.lc), 0)
	testing.expect_value(t, h.lc.released, u64(1))
	testing.expect(t, rawptr(h) in track.allocation_map)
	h.leaked = false // every obligation settled: the owner releases it
	address := rawptr(h)
	host_free(h)
	testing.expect(t, address not_in track.allocation_map, "released once")
	testing.expect_value(t, len(track.bad_free_array), 0)
}
