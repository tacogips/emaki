#+test
#+build darwin
package emaki_drawing_window

// Pure logic tests: checked arithmetic (vectors shared with Window.lean), layout and hit
// testing, key planning, the frozen command line and the lifecycle state machine with fake
// completions. No window, no Metal.

import "core:testing"
import window "../../vendor/gekko/window"

// ---- checked arithmetic ------------------------------------------------------------------

@(test)
test_checked_succ :: proc(t: ^testing.T) {
	v, ok := succ_u64(0, max(u64))
	testing.expect(t, ok && v == 1)
	_, ok = succ_u64(max(u64), max(u64))
	testing.expect(t, !ok, "successor of the maximum overflows")
	v, ok = succ_u64(max(u64) - 1, max(u64))
	testing.expect(t, ok && v == max(u64))
	_, ok = succ_u64(5, 5)
	testing.expect(t, !ok, "successor beyond a lowered limit")
	s, sok := succ_u32(max(u32) - 1)
	testing.expect(t, sok && s == max(u32))
	_, sok = succ_u32(max(u32))
	testing.expect(t, !sok)
}

@(test)
test_checked_add_mul :: proc(t: ^testing.T) {
	_, ok := add_within(max(u64), 1, max(u64))
	testing.expect(t, !ok)
	v, ok2 := add_within(max(u64) - 1, 1, max(u64))
	testing.expect(t, ok2 && v == max(u64))
	_, ok = add_within(7, 0, 6)
	testing.expect(t, !ok, "an operand above the limit fails")
	m, mok := mul_within(0, max(u64), 10)
	testing.expect(t, mok && m == 0, "zero times anything")
	_, mok = mul_within(3, 4, 11)
	testing.expect(t, !mok)
	m, mok = mul_within(3, 4, 12)
	testing.expect(t, mok && m == 12)
	_, mok = mul_within(1 << 33, 1 << 33, max(u64))
	testing.expect(t, !mok, "2^66 does not fit and must not wrap")
	_, bok := bgra_bytes(16384, 16384, u64(1) << 30)
	testing.expect(t, bok)
	_, bok = bgra_bytes(16384, 16385, u64(1) << 30)
	testing.expect(t, !bok)
	_, bok = bgra_bytes(-1, 4, max(u64))
	testing.expect(t, !bok)
}

// ---- layout ------------------------------------------------------------------------------

@(test)
test_layout_default_single_row :: proc(t: ^testing.T) {
	l := layout_compute(WINDOW_WIDTH, WINDOW_HEIGHT)
	testing.expect(t, l.valid && l.canvas_valid)
	testing.expect_value(t, l.rows, 1)
	testing.expect_value(t, l.toolbar_h, 76.0)
	testing.expect_value(t, l.canvas.y, 76.0)
	testing.expect_value(t, l.canvas.h, WINDOW_HEIGHT - 76.0)
	for ctl in Ctl {
		testing.expect(t, l.visible[ctl], "every control is visible at the default size")
	}
}

@(test)
test_layout_every_cell_center_hits_itself :: proc(t: ^testing.T) {
	sizes := [?][2]f64{{1100, 720}, {1040, 680}, {600, 400}, {360, 240}}
	for sz in sizes {
		l := layout_compute(sz.x, sz.y)
		for ctl in Ctl {
			if !l.visible[ctl] {
				continue
			}
			x, y := cell_center(l.cells[ctl])
			hit, ok := layout_hit(&l, x, y)
			testing.expect(t, ok && hit == ctl, "the center of a cell hits that cell")
		}
	}
}

@(test)
test_layout_half_open_edges :: proc(t: ^testing.T) {
	l := layout_compute(1100, 720)
	b := l.cells[Ctl.Rect]
	hit, ok := layout_hit(&l, b.x, b.y)
	testing.expect(t, ok && hit == .Rect, "the top-left edge belongs to the cell")
	_, ok = layout_hit(&l, b.x + b.w, b.y)
	if ok {
		h2, _ := layout_hit(&l, b.x + b.w, b.y)
		testing.expect(t, h2 != .Rect, "the right edge belongs to the next cell or none")
	}
	_, ok = layout_hit(&l, b.x, b.y + b.h)
	testing.expect(t, !ok, "the bottom edge is outside")
	testing.expect(t, layout_in_canvas(&l, 0, l.canvas.y))
	testing.expect(t, !layout_in_canvas(&l, 0, l.canvas.y - 0.001))
	testing.expect(t, !layout_in_canvas(&l, l.size.x, l.canvas.y), "the right edge is outside")
	testing.expect(t, !layout_in_canvas(&l, 0, l.size.y), "the bottom edge is outside")
}

@(test)
test_layout_wraps_and_stays_ordered :: proc(t: ^testing.T) {
	wide := layout_compute(1100, 720)
	narrow := layout_compute(600, 400)
	testing.expect(t, narrow.rows > wide.rows, "narrow windows wrap")
	prev_y, prev_x := -1.0, -1.0
	for ctl in Ctl {
		c := narrow.cells[ctl]
		testing.expect(t, c.y > prev_y || (c.y == prev_y && c.x > prev_x), "controls keep their order")
		prev_y, prev_x = c.y, c.x
	}
	testing.expect_value(t, narrow.canvas.y, narrow.toolbar_h)
}

@(test)
test_layout_zero_canvas_and_invalid :: proc(t: ^testing.T) {
	tiny := layout_compute(360, 100)
	testing.expect(t, tiny.valid)
	testing.expect(t, !tiny.canvas_valid, "no positive canvas rectangle remains")
	testing.expect(t, !canvas_bounds(&tiny).present, "a zero canvas clears the controller bounds")
	bad := layout_compute(0, 100)
	testing.expect(t, !bad.valid && !bad.canvas_valid)
	neg := layout_compute(100, -1)
	testing.expect(t, !neg.valid)
	ok := layout_compute(1100, 720)
	testing.expect(t, canvas_bounds(&ok).present)
}

// ---- key plan ----------------------------------------------------------------------------

@(test)
test_plan_shortcuts :: proc(t: ^testing.T) {
	k := window.Key{kind = .Down, key_code = window.KEY_S, modifiers = {.Command}}
	testing.expect_value(t, plan_key(k).intent, Intent.Save)
	k.modifiers = {.Command, .Shift}
	testing.expect_value(t, plan_key(k).intent, Intent.None)
	testing.expect(t, !plan_key(k).consume, "Cmd-Shift-S is not ours")
	z := window.Key{kind = .Down, key_code = window.KEY_Z, modifiers = {.Command}}
	testing.expect_value(t, plan_key(z).intent, Intent.Undo)
	z.modifiers = {.Command, .Shift}
	testing.expect_value(t, plan_key(z).intent, Intent.Redo)
	z.modifiers = {.Command, .Option}
	testing.expect_value(t, plan_key(z).intent, Intent.None)
	z.modifiers = {.Command, .Caps_Lock}
	testing.expect_value(t, plan_key(z).intent, Intent.Undo)
	sp := window.Key{kind = .Down, key_code = window.KEY_SPACE}
	testing.expect_value(t, plan_key(sp).intent, Intent.Space_Down)
	sp.is_repeat = true
	p := plan_key(sp)
	testing.expect(t, p.intent == .None && p.consume, "repeats are consumed and ignored")
	sp.kind = .Up
	sp.is_repeat = false
	testing.expect_value(t, plan_key(sp).intent, Intent.Space_Up)
	esc := window.Key{kind = .Down, key_code = window.KEY_ESCAPE}
	testing.expect_value(t, plan_key(esc).intent, Intent.Cancel)
	w := window.Key{kind = .Down, key_code = window.KEY_W, modifiers = {.Command}}
	testing.expect_value(t, plan_key(w).intent, Intent.Close)
	q := window.Key{kind = .Down, key_code = window.KEY_Q, modifiers = {.Command}}
	testing.expect_value(t, plan_key(q).intent, Intent.Close)
	w.modifiers = {}
	testing.expect_value(t, plan_key(w).intent, Intent.None)
}

// ---- command line ------------------------------------------------------------------------

@(test)
test_cli_accepts :: proc(t: ^testing.T) {
	c := parse_cli({"p"})
	testing.expect(t, c.ok && !c.smoke && !c.has_file && !c.read_only)
	testing.expect_value(t, kind_of(c), Kind.Demo)
	c = parse_cli({"p", "--read-only", "--file", "a.json"})
	testing.expect(t, c.ok && c.read_only && c.has_file && c.path == "a.json")
	c = parse_cli({"p", "--file", "a.json", "--read-only"})
	testing.expect(t, c.ok && c.read_only && c.path == "a.json", "either order")
	testing.expect_value(t, kind_of(c), Kind.File)
	c = parse_cli({"p", "--smoke"})
	testing.expect(t, c.ok && c.smoke)
	testing.expect_value(t, kind_of(c), Kind.Smoke_Demo)
	c = parse_cli({"p", "--smoke", "--file", SMOKE_FIXTURE_PATH})
	testing.expect(t, c.ok)
	testing.expect_value(t, kind_of(c), Kind.Smoke_Fixture)
	c = parse_cli({"p", "--file", "./-odd"})
	testing.expect(t, c.ok && c.path == "./-odd", "./ protects a leading dash")
}

@(test)
test_cli_rejects :: proc(t: ^testing.T) {
	bad := [?][]string {
		{"p", "--read-only", "--read-only"},
		{"p", "--file", "a", "--file", "b"},
		{"p", "--file"},
		{"p", "--file", ""},
		{"p", "--file", "-x"},
		{"p", "--file", "--read-only"},
		{"p", "positional"},
		{"p", "--unknown"},
		{"p", "-r"},
		{"p", "--smoke", "--smoke"},
		{"p", "--smoke", "--read-only"},
		{"p", "--smoke", "--file", "other.json"},
		{"p", "--smoke", "--file", ".raven/drawing-window-smoke/fixture.json"},
		{"p", "--file", SMOKE_FIXTURE_PATH, "--smoke"},
		{"p", "--smoke", "extra"},
		{"p", "--"},
		{"p", ""},
	}
	for args in bad {
		c := parse_cli(args)
		testing.expectf(t, !c.ok && c.msg != "", "must reject %v", args)
	}
}

// ---- lifecycle with fake completions -------------------------------------------------------

open_lc :: proc(editable: bool, limit: u64 = 0) -> Lifecycle {
	lc: Lifecycle
	ok := lc_open(&lc, 1, editable, limit)
	assert(ok)
	return lc
}

// begin + prepare + encode + reconcile for one frame; returns the slot index.
publish :: proc(lc: ^Lifecycle, seq: u32) -> int {
	d, idx := lc_begin_draw(lc, seq, true)
	assert(d == .Go)
	lc_prepared(lc, true)
	assert(lc_encoded(lc, idx, true))
	_ = lc_reconcile(lc, seq)
	return idx
}

check_invariants :: proc(t: ^testing.T, lc: ^Lifecycle) {
	ok, why := lc_invariants(lc)
	testing.expectf(t, ok, "invariant violated: %s", why)
}

@(test)
test_lc_two_slots_conserve_and_ack_monotone :: proc(t: ^testing.T) {
	lc := open_lc(true)
	a := publish(&lc, 1)
	_ = lc_changed(&lc, 2, true, false)
	testing.expect_value(t, lc.demand, u64(2))
	b := publish(&lc, 2)
	check_invariants(t, &lc)
	testing.expect_value(t, lc_outstanding(&lc), 2)
	_ = lc_changed(&lc, 3, true, false)
	d3, _ := lc_begin_draw(&lc, 3, true)
	testing.expect_value(t, d3, Draw_Decision.Defer)
	testing.expect(t, lc.deferred, "saturation retains the damage")
	// Reverse completion: the newer frame first, then the older one must not regress ack.
	inc_a, inc_b := lc.slots[a].inc, lc.slots[b].inc
	testing.expect_value(t, lc_complete(&lc, b, inc_b, true), Complete_Result.Done)
	testing.expect_value(t, lc.ack, u64(2))
	testing.expect_value(t, lc_complete(&lc, a, inc_a, true), Complete_Result.Done)
	testing.expect_value(t, lc.ack, u64(2))
	testing.expect_value(t, lc_complete(&lc, a, inc_a, true), Complete_Result.Ignored)
	testing.expect_value(t, lc.created, lc.released)
	testing.expect(t, lc_tick(&lc), "capacity returned: one wake")
	check_invariants(t, &lc)
}

@(test)
test_lc_stale_completion_never_clears_newer_damage :: proc(t: ^testing.T) {
	lc := open_lc(true)
	a := publish(&lc, 1)
	inc := lc.slots[a].inc
	_ = lc_changed(&lc, 2, true, false)
	testing.expect_value(t, lc_complete(&lc, a, inc + 7, true), Complete_Result.Ignored)
	testing.expect_value(t, lc_complete(&lc, a, inc, true), Complete_Result.Done)
	testing.expect_value(t, lc.ack, u64(1))
	testing.expect(t, lc.ack < lc.demand)
	check_invariants(t, &lc)
}

@(test)
test_lc_encode_requires_exact_stamp :: proc(t: ^testing.T) {
	lc := open_lc(true)
	_, idx := lc_begin_draw(&lc, 1, true)
	lc_prepared(&lc, true)
	_ = lc_changed(&lc, 2, true, false) // the world moved after the prepare
	testing.expect(t, !lc_encoded(&lc, idx, true), "a stale descriptor must not be encoded")
	lc_cancel_draw(&lc, idx, true)
	testing.expect_value(t, lc.created, u64(0))
	check_invariants(t, &lc)
}

@(test)
test_lc_abandoned_attempt_releases_without_ack :: proc(t: ^testing.T) {
	lc := open_lc(true)
	_, idx := lc_begin_draw(&lc, 5, true)
	lc_prepared(&lc, true)
	testing.expect(t, lc_encoded(&lc, idx, true))
	testing.expect_value(t, lc_reconcile(&lc, 4), 1)
	testing.expect_value(t, lc.released, u64(1))
	testing.expect_value(t, lc.ack, u64(0))
	testing.expect(t, lc.deferred)
	check_invariants(t, &lc)
}

@(test)
test_lc_error_completion_is_sticky :: proc(t: ^testing.T) {
	lc := open_lc(true)
	a := publish(&lc, 1)
	testing.expect_value(t, lc_complete(&lc, a, lc.slots[a].inc, false), Complete_Result.Done)
	testing.expect(t, lc.failed && lc.phase == .Stopping)
	testing.expect_value(t, lc.ack, u64(0))
	testing.expect(t, lc_drain(&lc) && lc_teardown(&lc))
	check_invariants(t, &lc)
}

@(test)
test_lc_close_waits_for_completions_and_timeout_pins :: proc(t: ^testing.T) {
	lc := open_lc(true)
	a := publish(&lc, 1)
	lc_close(&lc)
	testing.expect(t, !lc_drain(&lc), "no drain with an occupied slot")
	lc_timeout(&lc)
	testing.expect(t, lc.pinned && lc.failed)
	testing.expect_value(t, lc_complete(&lc, a, lc.slots[a].inc, true), Complete_Result.Done)
	testing.expect(t, !lc_drain(&lc), "a pinned window never drains")
	testing.expect(t, !lc_teardown(&lc))
}

@(test)
test_lc_overflow_fails_without_publishing :: proc(t: ^testing.T) {
	lc := open_lc(true, 3)
	testing.expect_value(t, lc.limit, u64(3))
	_ = lc_changed(&lc, 2, true, false)
	_ = lc_changed(&lc, 3, true, false)
	testing.expect_value(t, lc.demand, u64(3))
	dsc, gen := lc.dsc, lc.gen
	_ = lc_changed(&lc, 4, true, false)
	testing.expect(t, lc.failed, "the next demand step overflows the limit")
	testing.expect_value(t, lc.demand, u64(3))
	testing.expect_value(t, lc.dsc, dsc)
	testing.expect_value(t, lc.gen, gen)
	check_invariants(t, &lc)
}

@(test)
test_lc_incarnation_overflow :: proc(t: ^testing.T) {
	lc := open_lc(true, 3)
	d1, i1 := lc_begin_draw(&lc, 1, true)
	testing.expect_value(t, d1, Draw_Decision.Go)
	lc_cancel_draw(&lc, i1, true)
	d2, _ := lc_begin_draw(&lc, 2, true)
	testing.expect_value(t, d2, Draw_Decision.Go)
	d3, _ := lc_begin_draw(&lc, 3, true)
	testing.expect_value(t, d3, Draw_Decision.Fail)
	testing.expect(t, lc.failed)
}

@(test)
test_lc_read_only_never_mutates :: proc(t: ^testing.T) {
	lc := open_lc(false)
	testing.expect(t, !lc_may_edit(&lc))
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Read_Only)
	// A camera change in a read-only session redraws but never touches cleanliness.
	_ = lc_changed(&lc, 1, true, false, true)
	testing.expect(t, lc.clean && lc.dsc == 2 && lc.baseline == 1)
	testing.expect_value(t, lc_request_close(&lc, false), Close_Verdict.Closed)
}

@(test)
test_lc_dirty_close_is_vetoed_until_discard :: proc(t: ^testing.T) {
	lc := open_lc(true)
	_ = lc_changed(&lc, 2, true, false) // an edit: dirty
	testing.expect(t, !lc.clean)
	testing.expect_value(t, lc_request_close(&lc, false), Close_Verdict.Vetoed)
	testing.expect(t, lc.phase == .Live && lc.vetoes == 1)
	_ = lc_changed(&lc, 3, true, true) // undo back to the saved content
	testing.expect(t, lc.clean)
	// Camera-only dirt (recomputed): dirty again, then clean.
	_ = lc_changed(&lc, 3, true, false, true)
	testing.expect(t, !lc.clean)
	testing.expect_value(t, lc_request_close(&lc, false), Close_Verdict.Vetoed)
	testing.expect_value(t, lc_request_close(&lc, true), Close_Verdict.Closed)
	testing.expect(t, lc.discard && lc.phase == .Stopping)
	check_invariants(t, &lc)
}

@(test)
test_lc_save_baseline_only_when_verified :: proc(t: ^testing.T) {
	lc := open_lc(true)
	_ = lc_changed(&lc, 2, true, false)
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Granted)
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Busy)
	lc_save_end(&lc, .Conflict, false)
	testing.expect(t, lc.baseline == 1 && !lc.clean)
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Granted)
	lc_save_end(&lc, .Pre_Rename, false)
	testing.expect_value(t, lc.baseline, u64(1))
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Granted)
	lc_save_end(&lc, .Verified, true)
	testing.expect(t, lc.baseline == 2 && lc.clean)
	_ = lc_changed(&lc, 3, true, false)
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Granted)
	lc_save_end(&lc, .Uncertain, false)
	testing.expect(t, lc.save_off && !lc.clean && lc.baseline == 2)
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Disabled)
}

@(test)
test_lc_zero_extent_suspends_and_resumes :: proc(t: ^testing.T) {
	lc := open_lc(true)
	testing.expect(t, !lc_resize(&lc, false))
	testing.expect(t, lc.susp && !lc.req)
	d, _ := lc_begin_draw(&lc, 1, false)
	testing.expect_value(t, d, Draw_Decision.Suspend)
	testing.expect(t, lc_resize(&lc, true), "the next valid sample resumes")
	testing.expect(t, !lc.susp && lc.req)
	check_invariants(t, &lc)
}
