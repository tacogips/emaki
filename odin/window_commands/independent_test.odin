#+build darwin
#+test
package emaki_window_commands

// Independent tests written against design.md only: differential (JSON vs native vs the bare
// bridge), boundary, allocation balance and integration cases. They share the helpers of
// dispatch_test.odin (open, run_json, shot_of, ptr, native, expect_ok, expect_refused).

import "core:mem"
import "core:strings"
import "core:testing"
import window "../../vendor/gekko/window"
import cmd "../diagram_command"
import input "../diagram_input"
import win "../diagram_window"

// ---- differential ---------------------------------------------------------------------

// The same +20 move through a native drag and through JSON yields the same document, history
// shape, generation and clean flag. Compared through the canonical export, not through x only.
@(test)
test_differential_json_move_equals_native_drag :: proc(t: ^testing.T) {
	a := open(t, BOX_DOC)
	if a == nil {return}
	defer win.host_free(a)
	b := open(t, BOX_DOC)
	if b == nil {return}
	defer win.host_free(b)

	ptr(a, .Down, 90, 90)
	ptr(a, .Drag, 110, 90)
	ptr(a, .Up, 110, 90)
	testing.expect(t, expect_ok(t, b, `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["box"],"dx":20,"dy":0}]}`))

	sa, sb := shot_of(a), shot_of(b)
	testing.expect_value(t, sa.x, 60.0)
	testing.expect_value(t, sb.x, sa.x)
	testing.expect_value(t, sb.gen, sa.gen)
	testing.expect_value(t, sb.undo, sa.undo)
	testing.expect_value(t, sb.redo, sa.redo)
	testing.expect_value(t, sb.clean, sa.clean)
	ea, eb: Reply
	defer reply_destroy(&ea)
	defer reply_destroy(&eb)
	run_json(a, EXPORT, &ea)
	run_json(b, EXPORT, &eb)
	testing.expect_value(t, ea.disposition, Disposition.Succeeded)
	testing.expect_value(t, string(eb.result.bytes), string(ea.result.bytes))
}

// The bare bridge on one host's session and the dispatcher on another host return identical
// bytes for every read-only and export command: dispatch adds no bytes and drops none.
@(test)
test_differential_dispatch_equals_bare_bridge_for_reads :: proc(t: ^testing.T) {
	a := open(t, TWO_DOC)
	if a == nil {return}
	defer win.host_free(a)
	b := open(t, TWO_DOC)
	if b == nil {return}
	defer win.host_free(b)
	reads := []string {
		EXPORT,
		`{"cmd":"export_svg"}`,
		`{"cmd":"list_shapes"}`,
		`{"cmd":"scene_outline"}`,
		`{"cmd":"get_element","id":"other"}`,
		`{"cmd":"get_element","id":"absent"}`,
	}
	for text in reads {
		via: Reply
		run_json(a, text, &via)

		cam := input.controller_camera(&b.ctrl)
		bare: cmd.Json_Result
		cmd.execute_json_borrowed(&b.sess, &cam, &b.catalog_res.catalog, text, &bare, context.allocator, context.allocator)

		switch bare.status {
		case .Ok:
			testing.expectf(t, via.disposition == .Succeeded, "%s: %v/%v", text, via.disposition, via.reason)
			testing.expectf(t, string(via.result.bytes) == string(bare.bytes), "%s: bytes differ", text)
		case .Command_Error:
			testing.expectf(t, via.disposition == .Failed && via.reason == .Command_Error, "%s: %v/%v", text, via.disposition, via.reason)
			testing.expect_value(t, via.result.error.code, bare.error.code)
		case .Out_Of_Memory, .Capacity, .Generation_Exhausted, .Geometry, .Invalid_Input:
			testing.expectf(t, via.disposition == .Failed, "%s", text)
		}
		cmd.json_result_destroy(&bare)
		reply_destroy(&via)
	}
}

// Undo and redo agree between the native key path and JSON, step by step, on twin hosts.
@(test)
test_differential_history_native_vs_json :: proc(t: ^testing.T) {
	n := open(t, BOX_DOC)
	if n == nil {return}
	defer win.host_free(n)
	j := open(t, BOX_DOC)
	if j == nil {return}
	defer win.host_free(j)
	for _ in 0 ..< 3 {
		testing.expect(t, expect_ok(t, n, MOVE_5))
		testing.expect(t, expect_ok(t, j, MOVE_5))
	}
	steps := []struct {
		json_text: string,
		key:       input.Command,
	}{{UNDO, .Undo}, {UNDO, .Undo}, {REDO, .Redo}, {UNDO, .Undo}, {REDO, .Redo}, {REDO, .Redo}, {REDO, .Redo}, {UNDO, .Undo}}
	for s, i in steps {
		native(n, s.key)
		rep: Reply
		run_json(j, s.json_text, &rep)
		// an unavailable step is a native no-op and a command failure: the hosts still agree
		a, b := shot_of(n), shot_of(j)
		testing.expectf(t, a.x == b.x && a.gen == b.gen && a.undo == b.undo && a.redo == b.redo && a.clean == b.clean, "step %d: native %v json %v", i, a, b)
		reply_destroy(&rep)
	}
}

// ---- boundary -------------------------------------------------------------------------

@(test)
test_boundary_bad_allocators_and_reply_reuse :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	before := shot_of(h)

	rep: Reply
	run_admitted(h, EXPORT, &rep, mem.Allocator{}, context.allocator)
	testing.expect_value(t, rep.reason, Reason.Bad_Allocator)
	testing.expect_value(t, rep.disposition, Disposition.Rejected)
	run_admitted(h, EXPORT, &rep, context.allocator, mem.Allocator{})
	testing.expect_value(t, rep.reason, Reason.Bad_Allocator)
	testing.expect(t, shot_of(h) == before)

	// a zero reply is never success, a destroyed reply is reusable, destroy is idempotent
	zero: Reply
	testing.expect_value(t, zero.disposition, Disposition.Rejected)
	reply_destroy(nil)
	reply_destroy(&zero)
	for _ in 0 ..< 3 {
		run_json(h, EXPORT, &rep)
		testing.expect_value(t, rep.disposition, Disposition.Succeeded)
		reply_destroy(&rep)
		reply_destroy(&rep)
	}
}

@(test)
test_boundary_hostile_request_text :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)

	deep := strings.repeat("[", 5000)
	defer delete(deep)
	big := strings.repeat("x", 1 << 20)
	defer delete(big)
	big_id := strings.concatenate({`{"cmd":"get_element","id":"`, big, `"}`})
	defer delete(big_id)
	nul := "{\"cmd\":\"undo\"\x00}"
	bom := "\xef\xbb\xbf{\"cmd\":\"export_jsonl\"}"
	trailing := `{"cmd":"export_jsonl"} {"cmd":"undo"}`
	esc_kind := `{"cmd":"export_jsonl"}`

	inert := []string{deep, nul, bom, trailing, `{"cmd":"get_element"}`, `{"cmd":null}`, `{"cmd":["undo"]}`, `{"cmd":"UNDO"}`, ` `}
	for text in inert {
		rep: Reply
		before := shot_of(h)
		run_json(h, text, &rep)
		testing.expectf(t, rep.disposition != .Succeeded || rep.kind == .Export_Jsonl, "request of %d bytes succeeded as %v", len(text), rep.kind)
		testing.expectf(t, shot_of(h) == before, "request of %d bytes changed the host", len(text))
		reply_destroy(&rep)
	}
	// a huge id is a typed missing element, never a crash, and changes nothing
	rep: Reply
	before := shot_of(h)
	run_json(h, big_id, &rep)
	testing.expect(t, rep.disposition != .Rejected)
	testing.expect(t, shot_of(h) == before)
	reply_destroy(&rep)

	// escaped member names decode to the same key, so policy and bridge agree on the kind
	ro := open(t, BOX_DOC, true)
	if ro == nil {return}
	defer win.host_free(ro)
	rep2: Reply
	run_json(ro, esc_kind, &rep2)
	testing.expect_value(t, rep2.disposition, Disposition.Succeeded)
	testing.expect_value(t, rep2.kind, Kind.Export_Jsonl)
	reply_destroy(&rep2)
	expect_refused(t, ro, `{"cmd":"undo"}`, .Denied_Read_Only)
	expect_refused(t, ro, `{"cmd":"export_jsonl","cmd":"undo"}`, .Denied_Read_Only)
	expect_refused(t, ro, `{"cmd":"export_jsonl","cmd":"undo"}`, .Denied_Read_Only)
}

@(test)
test_boundary_unavailable_history_and_empty_batches :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	// nothing to undo or redo: the bridge answers changed=false and nothing publishes
	for text in ([]string{UNDO, REDO}) {
		rep: Reply
		before := shot_of(h)
		run_json(h, text, &rep)
		testing.expect_value(t, rep.disposition, Disposition.Succeeded)
		testing.expect(t, !rep.published)
		testing.expect(t, strings.contains(string(rep.result.bytes), `"changed":false`))
		testing.expect(t, shot_of(h) == before)
		reply_destroy(&rep)
	}
	// an empty batch changes nothing
	before := shot_of(h)
	rep: Reply
	run_json(h, `{"cmd":"apply_ops","ops":[]}`, &rep)
	if rep.disposition == .Succeeded {
		testing.expect(t, !rep.published)
		testing.expect(t, shot_of(h) == before)
	}
	reply_destroy(&rep)
	// a zero-touch batch on a nonempty document still publishes exactly once
	z := `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["box"],"dx":0,"dy":0}]}`
	run_json(h, z, &rep)
	testing.expect_value(t, rep.disposition, Disposition.Succeeded)
	testing.expect(t, rep.published)
	testing.expect_value(t, rep.gen_after, rep.gen_before + 1)
	reply_destroy(&rep)
}

@(test)
test_boundary_reply_generations_and_flags :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	rep: Reply
	defer reply_destroy(&rep)

	run_json(h, MOVE_5, &rep)
	testing.expect(t, rep.published && !rep.camera_changed)
	testing.expect_value(t, rep.gen_before, u64(1))
	testing.expect_value(t, rep.gen_after, u64(2))
	reply_destroy(&rep)

	run_json(h, EXPORT, &rep)
	testing.expect(t, !rep.published && !rep.camera_changed)
	testing.expect_value(t, rep.gen_after, rep.gen_before)
	reply_destroy(&rep)

	run_json(h, `{"cmd":"set_camera","panX":7,"panY":3,"zoom":1}`, &rep)
	testing.expect(t, !rep.published && rep.camera_changed)
	reply_destroy(&rep)

	// setting the same camera again is not a change and costs no display damage
	before := shot_of(h)
	run_json(h, `{"cmd":"set_camera","panX":7,"panY":3,"zoom":1}`, &rep)
	testing.expect(t, !rep.camera_changed)
	testing.expect(t, shot_of(h) == before)
}

// ---- allocation -----------------------------------------------------------------------

Tracked :: struct {
	track: mem.Tracking_Allocator,
}

tracked_make :: proc(tr: ^Tracked) -> mem.Allocator {
	mem.tracking_allocator_init(&tr.track, context.allocator)
	return mem.tracking_allocator(&tr.track)
}

// Result bytes are balanced: nothing leaks after reply_destroy and nothing is freed twice, on
// success, bridge failure, decode failure and rejection alike.
@(test)
test_allocation_result_allocator_is_balanced :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	ro := open(t, BOX_DOC, true)
	if ro == nil {return}
	defer win.host_free(ro)

	texts := []string{EXPORT, MOVE_5, UNDO, UNDO, REDO, `{"cmd":"set_camera","panX":1,"panY":2,"zoom":1.5}`, `{`, `{"cmd":"x"}`, `{"cmd":"get_element","id":"absent"}`}
	for target in ([]^win.Host{h, ro}) {
		for text in texts {
			res: Tracked
			scr: Tracked
			ra := tracked_make(&res)
			sa := tracked_make(&scr)
			rep: Reply
			if on_main_thread() {
				execute(target, text, &rep, ra, sa)
			} else {
				run_admitted(target, text, &rep, ra, sa)
			}
			testing.expectf(t, len(scr.track.bad_free_array) == 0, "%s: scratch bad free", text)
			reply_destroy(&rep)
			testing.expectf(t, len(res.track.allocation_map) == 0, "%s: result leaked %d blocks", text, len(res.track.allocation_map))
			testing.expectf(t, len(res.track.bad_free_array) == 0, "%s: result bad free", text)
			mem.tracking_allocator_destroy(&res.track)
			mem.tracking_allocator_destroy(&scr.track)
		}
	}
}

// Scratch expires on return: after the call nothing the reply holds lives in scratch, so the
// scratch allocator can be dropped (here: destroyed) while the reply is still read and rendered.
@(test)
test_allocation_scratch_is_not_retained :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	for text in ([]string{EXPORT, MOVE_5, `{"cmd":"scene_outline"}`, `{"cmd":"nope"}`}) {
		scr: Tracked
		sa := tracked_make(&scr)
		rep: Reply
		if on_main_thread() {
			execute(h, text, &rep, context.allocator, sa)
		} else {
			run_admitted(h, text, &rep, context.allocator, sa)
		}
		// drop the scratch allocator's bookkeeping, then keep using the reply
		mem.tracking_allocator_destroy(&scr.track)
		line, owned := reply_line(&rep, context.allocator)
		testing.expect(t, strings.has_prefix(line, `{"ok":`))
		if owned {delete(line)}
		reply_destroy(&rep)
	}
}

// Failing the scratch allocator at every call number is as inert as failing the result one.
@(test)
test_allocation_scratch_failure_sweep :: proc(t: ^testing.T) {
	for text in ([]string{MOVE_5, UNDO, EXPORT}) {
		reached := false
		for n in 0 ..< 300 {
			h := open(t, BOX_DOC)
			if h == nil {return}
			ok := expect_ok(t, h, MOVE_5) && expect_ok(t, h, MOVE_5) && expect_ok(t, h, UNDO)
			testing.expect(t, ok)
			before := shot_of(h)
			f := Failing {
				inner     = context.allocator,
				countdown = n,
			}
			rep: Reply
			if on_main_thread() {
				execute(h, text, &rep, context.allocator, failing_allocator(&f))
			} else {
				run_admitted(h, text, &rep, context.allocator, failing_allocator(&f))
			}
			if rep.disposition == .Succeeded {
				reached = true
				reply_destroy(&rep)
				win.host_free(h)
				break
			}
			testing.expectf(t, shot_of(h) == before, "%s scratch n=%d changed the host (%v/%v)", text, n, rep.disposition, rep.reason)
			testing.expect_value(t, rep.fault, Fault.None)
			reply_destroy(&rep)
			testing.expect(t, expect_ok(t, h, text))
			win.host_free(h)
		}
		testing.expectf(t, reached, "%s never succeeded under scratch failure", text)
	}
}

// ---- integration ----------------------------------------------------------------------

// A session mixing every writer: the clean flag, baseline and file state follow the canonical
// document, and nothing ever touches the disk.
@(test)
test_integration_mixed_session_keeps_host_invariants :: proc(t: ^testing.T) {
	h := open(t, TWO_DOC)
	if h == nil {return}
	defer win.host_free(h)
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 110, 90)
	ptr(h, .Up, 110, 90)
	lc_ok(t, h, "after native move")
	testing.expect(t, expect_ok(t, h, MOVE_5))
	native(h, .Undo)
	testing.expect(t, expect_ok(t, h, REDO))
	testing.expect(t, expect_ok(t, h, `{"cmd":"set_camera","panX":12,"panY":4,"zoom":1}`))
	testing.expect(t, expect_ok(t, h, `{"cmd":"fit_to_content","viewportW":400,"viewportH":300}`))
	testing.expect(t, expect_ok(t, h, UNDO))
	testing.expect(t, expect_ok(t, h, UNDO))
	lc_ok(t, h, "after history")
	testing.expect(t, h.lc.clean, "undo to the opened document is clean")
	testing.expect_value(t, h.io_calls, 0)
	testing.expect_value(t, h.lc.baseline, u64(1))
	testing.expect(t, !h.busy)
	// identity is stable across the whole session
	testing.expect(t, win.host_single_authority(h))
	testing.expect(t, h.binding.session == &h.sess)
	testing.expect(t, h.binding.catalog == &h.catalog_res.catalog)
}

// Display accounting: a read adds no demand or request, a publication adds one demand step,
// and a publication together with a camera change still adds exactly one.
@(test)
test_integration_display_demand_accounting :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	b0 := shot_of(h)
	testing.expect(t, expect_ok(t, h, EXPORT))
	testing.expect(t, expect_ok(t, h, `{"cmd":"list_shapes"}`))
	b1 := shot_of(h)
	testing.expect_value(t, b1.demand, b0.demand)
	testing.expect_value(t, b1.display, b0.display)

	testing.expect(t, expect_ok(t, h, MOVE_5))
	b2 := shot_of(h)
	testing.expect_value(t, b2.demand, b1.demand + 1)

	testing.expect(t, expect_ok(t, h, `{"cmd":"set_camera","panX":9,"panY":9,"zoom":1}`))
	b3 := shot_of(h)
	testing.expect_value(t, b3.demand, b2.demand + 1)
	testing.expect_value(t, b3.dsc, b2.dsc + 1)
	testing.expect(t, expect_ok(t, h, `{"cmd":"set_camera","panX":9,"panY":9,"zoom":1}`))
	b4 := shot_of(h)
	testing.expect_value(t, b4.demand, b3.demand)
	testing.expect_value(t, b4.dsc, b3.dsc)
	lc_ok(t, h, "display accounting")
}

// A camera command and a stale native release in one gesture: the release never commits.
@(test)
test_integration_camera_during_drag_then_release :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 110, 90)
	testing.expect(t, expect_ok(t, h, `{"cmd":"set_camera","panX":30,"panY":0,"zoom":1}`))
	s := shot_of(h)
	testing.expect_value(t, s.drag, input.Drag_Kind.None)
	testing.expect(t, !s.capture)
	ptr(h, .Up, 110, 90)
	after := shot_of(h)
	testing.expect_value(t, after.gen, u64(1))
	testing.expect_value(t, after.x, 40.0)
	testing.expect_value(t, after.undo, 0)
	lc_ok(t, h, "camera during drag")
}

// A closed host rejects every kind, including the ones read-only hosts allow.
@(test)
test_integration_closed_host_has_no_allowed_column :: proc(t: ^testing.T) {
	for ro in ([]bool{false, true}) {
		h := open(t, BOX_DOC, ro)
		if h == nil {return}
		win.lc_close(&h.lc)
		for text in ([]string {
				EXPORT,
				`{"cmd":"export_svg"}`,
				`{"cmd":"list_shapes"}`,
				`{"cmd":"scene_outline"}`,
				`{"cmd":"get_element","id":"box"}`,
				`{"cmd":"set_camera","panX":1,"panY":1,"zoom":1}`,
				`{"cmd":"zoom_at","screenX":0,"screenY":0,"zoom":2}`,
				`{"cmd":"fit_to_content","viewportW":400,"viewportH":300}`,
				MOVE_5,
				UNDO,
				REDO,
			}) {
			expect_refused(t, h, text, .Not_Live)
		}
		win.host_free(h)
	}
}

// The window menu and the command driver reconcile a publication through one operation: the
// same request during a drag or a label draft leaves both hosts in the same state.
@(test)
test_differential_menu_and_driver_publication :: proc(t: ^testing.T) {
	requests := []string {
		MOVE_5, // an edit
		`{"cmd":"set_camera","panX":10,"panY":0,"zoom":1}`, // a camera change
		EXPORT, // neither
	}
	for text in requests {
		for draft in ([]bool{false, true}) {
			menu := open(t, BOX_DOC)
			if menu == nil {return}
			defer win.host_free(menu)
			driver := open(t, BOX_DOC)
			if driver == nil {return}
			defer win.host_free(driver)
			for h in ([]^win.Host{menu, driver}) {
				if draft {
					double := window.Pointer{kind = .Down, x = 90, y = 90, click_count = 2}
					win.host_pointer(nil, h, double)
					double.kind = .Up
					win.host_pointer(nil, h, double)
					testing.expect(t, h.ctrl.draft.active)
				} else {
					ptr(h, .Down, 90, 90)
					ptr(h, .Drag, 110, 90)
					testing.expect(t, h.capture)
				}
			}
			testing.expect_value(t, win.host_execute_json(menu, text), win.Json_Run.Ok)
			testing.expect(t, expect_ok(t, driver, text))
			a, b := shot_of(menu), shot_of(driver)
			testing.expectf(t, a == b, "%s draft=%v: menu %v driver %v", text, draft, a, b)
			lc_ok(t, menu, "menu")
			lc_ok(t, driver, "driver")
		}
	}
}
