#+build darwin
#+test
package emaki_window_commands

// Review round 2: acceptance-matrix cases of design.md that need no production hooks. They
// share the helpers of dispatch_test.odin.

import "core:strings"
import "core:testing"
import input "../diagram_input"
import win "../diagram_window"
import window "../../vendor/gekko/window"

VALID_METRICS :: window.Metrics {
	width    = 800,
	height   = 600,
	scale    = 1,
	pixel_w  = 800,
	pixel_h  = 600,
	revision = 1,
}

// The section is left through host_leave: postponed title, abandoned draw and a coalesced
// resize are applied when dispatch returns, on every outcome that entered the section.
@(test)
test_unwind_flushes_coalesced_host_work :: proc(t: ^testing.T) {
	texts := []string{EXPORT, MOVE_5, `{"cmd":`, `{"cmd":"apply_ops","ops":[{"op":"bogus"}]}`}
	for text in texts {
		h := open(t, BOX_DOC)
		if h == nil {return}
		h.title_dirty = true
		h.redraw_pending = true
		h.pending_resize = VALID_METRICS
		h.has_pending_resize = true
		rep: Reply
		run_json(h, text, &rep)
		testing.expectf(t, rep.disposition != .Rejected, "%s was rejected: %v", text, rep.reason)
		testing.expectf(t, !h.busy, "%s left busy", text)
		testing.expectf(t, !h.title_dirty, "%s stranded the title", text)
		testing.expectf(t, !h.redraw_pending, "%s stranded the redraw", text)
		testing.expectf(t, !h.has_pending_resize && h.have_metrics, "%s stranded the resize", text)
		reply_destroy(&rep)
		win.host_free(h)
	}

	// A busy host refuses before entering: its section, flags and counters stay untouched.
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	h.busy = true
	h.title_dirty = true
	h.has_pending_resize = true
	h.pending_resize = VALID_METRICS
	dropped := h.nested_dropped
	expect_refused(t, h, EXPORT, .Busy)
	testing.expect(t, h.busy && h.title_dirty && h.has_pending_resize)
	testing.expect_value(t, h.nested_dropped, dropped)
	h.busy = false
	h.title_dirty = false
	h.has_pending_resize = false
}

// An exhausted demand serial latches a lifecycle failure after the bridge already published:
// the reply stays a success with valid bytes and the fault is reported separately.
@(test)
test_demand_exhaustion_after_publication :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	h.lc.demand = max(u64)
	rep: Reply
	defer reply_destroy(&rep)
	run_json(h, MOVE_5, &rep)
	testing.expect_value(t, rep.disposition, Disposition.Succeeded)
	testing.expect(t, rep.published)
	testing.expect_value(t, rep.fault, Fault.Lifecycle_Failed)
	testing.expect(t, len(rep.result.bytes) > 0)
	testing.expect(t, h.lc.failed || h.failed)
	testing.expect_value(t, x_of(h), 45)
	expect_refused(t, h, EXPORT, .Host_Failed)
	expect_refused(t, h, UNDO, .Host_Failed)
}

// A label draft survives reads and failed calls; a publication or a camera change cancels it
// without committing text.
@(test)
test_label_draft_is_preserved_then_cancelled :: proc(t: ^testing.T) {
	for cancel in ([]string{MOVE_5, `{"cmd":"set_camera","panX":7,"panY":0,"zoom":1}`}) {
		h := open(t, BOX_DOC)
		if h == nil {return}
		win.host_pointer(nil, h, window.Pointer{kind = .Down, x = 90, y = 90, click_count = 2})
		win.host_pointer(nil, h, window.Pointer{kind = .Up, x = 90, y = 90, click_count = 2})
		if !h.ctrl.draft.active {
			testing.fail_now(t, "the double click did not open a label draft")
		}
		_ = win.dispatch(h, input.Text_Input{text = "hello"})
		testing.expect(t, expect_ok(t, h, EXPORT))
		expect_refused(t, h, `{"cmd":"apply_ops","ops":[{"op":"bogus"}]}`, .Decode_Error)
		testing.expect(t, h.ctrl.draft.active, "reads and failures keep the draft")
		gen := shot_of(h).gen
		testing.expect(t, expect_ok(t, h, cancel))
		testing.expect(t, !h.ctrl.draft.active, "the interrupting command cancels the draft")
		rep: Reply
		run_json(h, EXPORT, &rep)
		testing.expect(t, !strings.contains(string(rep.result.bytes), "hello"), "the draft is never committed")
		reply_destroy(&rep)
		testing.expect(t, shot_of(h).gen >= gen)
		win.host_free(h)
	}
}

// Read-only with both history stacks populated, REDO, an empty batch, navigation and a nested
// decoy that merely contains the text of a write command.
@(test)
test_read_only_with_populated_history_and_decoys :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	testing.expect(t, expect_ok(t, h, MOVE_5))
	testing.expect(t, expect_ok(t, h, MOVE_5))
	testing.expect(t, expect_ok(t, h, UNDO))
	s := shot_of(h)
	testing.expect(t, s.undo == 1 && s.redo == 1)
	h.read_only = true
	expect_refused(t, h, UNDO, .Denied_Read_Only)
	expect_refused(t, h, REDO, .Denied_Read_Only)
	expect_refused(t, h, `{"cmd":"apply_ops","ops":[]}`, .Denied_Read_Only)
	expect_refused(t, h, MOVE_5, .Denied_Read_Only)
	testing.expect(t, expect_ok(t, h, `{"cmd":"zoom_at","screenX":0,"screenY":0,"zoom":2}`))
	testing.expect(t, expect_ok(t, h, `{"cmd":"fit_to_content","viewportW":400,"viewportH":300}`))
	rep: Reply
	defer reply_destroy(&rep)
	before := shot_of(h)
	run_json(h, `{"id":"{\"cmd\":\"undo\"}","cmd":"get_element"}`, &rep)
	testing.expect_value(t, rep.kind, Kind.Get_Element)
	testing.expect(t, rep.reason != .Denied_Read_Only)
	testing.expect(t, shot_of(h).gen == before.gen && shot_of(h).undo == before.undo)
}

// Exports describe the committed revision, not the drag preview.
@(test)
test_export_during_preview_is_committed_only :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	jl0, svg0: Reply
	defer reply_destroy(&jl0)
	defer reply_destroy(&svg0)
	run_json(h, EXPORT, &jl0)
	run_json(h, `{"cmd":"export_svg"}`, &svg0)
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 110, 90)
	testing.expect(t, h.ctrl.drag.kind == .Move)
	jl1, svg1: Reply
	defer reply_destroy(&jl1)
	defer reply_destroy(&svg1)
	run_json(h, EXPORT, &jl1)
	run_json(h, `{"cmd":"export_svg"}`, &svg1)
	testing.expect_value(t, string(jl1.result.bytes), string(jl0.result.bytes))
	testing.expect_value(t, string(svg1.result.bytes), string(svg0.result.bytes))
	testing.expect(t, strings.contains(string(jl1.result.bytes), "40"))
	testing.expect(t, h.ctrl.drag.kind == .Move && h.capture)
}

// A release carrying the token of an interrupted gesture is stale and cannot finish a newer one.
@(test)
test_stale_token_cannot_finish_a_fresh_gesture :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 110, 90)
	old := h.token
	testing.expect(t, old != 0)
	testing.expect(t, expect_ok(t, h, MOVE_5))
	ptr(h, .Down, 95, 90)
	testing.expect(t, h.ctrl.drag.kind != .None)
	gen := shot_of(h).gen
	st := win.dispatch(h, input.Pointer_Up{button = .Left, pos = [2]f64{200, 90}, token = old})
	testing.expect_value(t, st, input.Status.Stale)
	testing.expect(t, h.ctrl.drag.kind != .None, "the fresh gesture survives")
	testing.expect_value(t, shot_of(h).gen, gen)
	ptr(h, .Up, 115, 90)
	testing.expect_value(t, x_of(h), 65)
}

// Suspended drawing and deferred damage keep the damage serial advancing and request no wake.
@(test)
test_suspended_and_deferred_damage_is_retained :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	win.host_resize(nil, h, window.Metrics{})
	testing.expect(t, h.lc.susp)
	s := shot_of(h)
	testing.expect(t, expect_ok(t, h, MOVE_5))
	testing.expect(t, expect_ok(t, h, `{"cmd":"set_camera","panX":3,"panY":0,"zoom":1}`))
	testing.expect(t, h.lc.demand > s.demand, "demand advances while suspended")
	testing.expect_value(t, h.display_requests, s.display)
	lc_ok(t, h, "suspended")

	g := open(t, BOX_DOC)
	if g == nil {return}
	defer win.host_free(g)
	g.lc.deferred = true
	s2 := shot_of(g)
	testing.expect(t, expect_ok(t, g, MOVE_5))
	testing.expect(t, g.lc.demand > s2.demand)
	testing.expect_value(t, g.display_requests, s2.display)
	lc_ok(t, g, "deferred")
}

// A nil reply never reaches reply_line's result slot.
@(test)
test_reply_line_tolerates_nil :: proc(t: ^testing.T) {
	line, owned := reply_line(nil, context.allocator)
	testing.expect(t, len(line) > 0)
	if owned {delete(line)}
}
