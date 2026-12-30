#+build darwin
#+test
package emaki_diagram_window

// Boundary tests: exact limits of the translation predicates, the lifecycle counters and
// indices, the invariant checker itself (mutation checks) and the host's edge handling.

import "core:testing"
import edit "../diagram_edit"
import input "../diagram_input"
import window "../../vendor/gekko/window"

// Runtime values: a constant expression would overflow at compile time.
f_inf :: proc() -> f64 {
	big := max(f64)
	return big * 2
}

f_nan :: proc() -> f64 {
	i := f_inf()
	return i - i
}

// ---- translation limits ----------------------------------------------------------------------

@(test)
scroll_limits_are_exact :: proc(t: ^testing.T) {
	inf, nan := f_inf(), f_nan()
	// Coordinates: inclusive at MAX_COORD, rejected just beyond.
	_, ok := plan_scroll(window.Scroll{x = MAX_COORD, y = -MAX_COORD, dy = 1, precise = true})
	testing.expect(t, ok, "MAX_COORD is inclusive")
	_, ok = plan_scroll(window.Scroll{x = MAX_COORD * 1.000001, dy = 1, precise = true})
	testing.expect(t, !ok)
	_, ok = plan_scroll(window.Scroll{y = -MAX_COORD * 1.000001, dy = 1, precise = true})
	testing.expect(t, !ok)
	// Deltas: 25000 lines * 40 = MAX_SCROLL exactly; one more thousandth is refused.
	w: input.Wheel
	w, ok = plan_scroll(window.Scroll{dy = 25000})
	testing.expect(t, ok)
	testing.expect_value(t, w.delta.y, -1.0e6)
	_, ok = plan_scroll(window.Scroll{dy = 25000.001})
	testing.expect(t, !ok)
	_, ok = plan_scroll(window.Scroll{dx = -25000.001})
	testing.expect(t, !ok)
	// Precise deltas are not multiplied but share the limit.
	w, ok = plan_scroll(window.Scroll{dx = 1.0e6, precise = true})
	testing.expect(t, ok)
	testing.expect_value(t, w.delta.x, -1.0e6)
	_, ok = plan_scroll(window.Scroll{dx = 1.0e6 + 1, precise = true})
	testing.expect(t, !ok)
	// Non-finite values in any of the four fields.
	for bad in ([?]f64{inf, -inf, nan}) {
		_, ok = plan_scroll(window.Scroll{x = bad})
		testing.expect(t, !ok)
		_, ok = plan_scroll(window.Scroll{y = bad})
		testing.expect(t, !ok)
		_, ok = plan_scroll(window.Scroll{dx = bad})
		testing.expect(t, !ok)
		_, ok = plan_scroll(window.Scroll{dy = bad})
		testing.expect(t, !ok)
	}
	// Overflow after scaling: finite input whose product is not finite.
	_, ok = plan_scroll(window.Scroll{dy = max(f64) / 2})
	testing.expect(t, !ok)
}

@(test)
scroll_modifiers_select_zoom :: proc(t: ^testing.T) {
	cases := [?]struct {
		mods: window.Modifiers,
		zoom: bool,
	}{{{}, false}, {{.Shift}, false}, {{.Option}, false}, {{.Command}, true}, {{.Control}, true}, {{.Command, .Control, .Shift}, true}}
	for tc in cases {
		w, ok := plan_scroll(window.Scroll{x = 3, y = 4, dx = 2, dy = -5, precise = true, modifiers = tc.mods})
		testing.expect(t, ok)
		testing.expectf(t, w.zoom == tc.zoom, "%v", tc.mods)
		testing.expect_value(t, w.pos, [2]f64{3, 4}) // the cursor position is passed through unchanged
		testing.expect_value(t, w.delta, [2]f64{-2, 5}) // both axes negated
	}
}

@(test)
point_and_canvas_predicates_at_their_edges :: proc(t: ^testing.T) {
	inf, nan := f_inf(), f_nan()
	testing.expect(t, point_ok(MAX_COORD, -MAX_COORD))
	testing.expect(t, !point_ok(MAX_COORD * 1.000001, 0))
	testing.expect(t, !point_ok(0, -MAX_COORD * 1.000001))
	testing.expect(t, !point_ok(nan, 0) && !point_ok(0, nan) && !point_ok(inf, 0) && !point_ok(0, -inf))
	// The canvas is half open: its origin is inside, its far edge is not.
	testing.expect(t, canvas_contains(0, 0, 400, 300))
	testing.expect(t, canvas_contains(399.999, 299.999, 400, 300))
	testing.expect(t, !canvas_contains(400, 10, 400, 300))
	testing.expect(t, !canvas_contains(10, 300, 400, 300))
	testing.expect(t, !canvas_contains(-0.001, 10, 400, 300))
	testing.expect(t, !canvas_contains(10, -0.001, 400, 300))
	testing.expect(t, !canvas_contains(0, 0, 0, 0), "an empty canvas contains nothing")
	testing.expect(t, !canvas_contains(nan, 0, 400, 300), "NaN is never inside")
}

@(test)
metrics_validity_has_no_gaps :: proc(t: ^testing.T) {
	inf, nan := f_inf(), f_nan()
	good := window.Metrics{width = 400, height = 300, scale = 2, pixel_w = 800, pixel_h = 600}
	testing.expect(t, metrics_ok(good))
	tiny := good
	tiny.width, tiny.height, tiny.scale, tiny.pixel_w, tiny.pixel_h = 1.0e-300, 1.0e-300, 1.0e-300, 1, 1
	testing.expect(t, metrics_ok(tiny), "any positive finite extent with at least one pixel is drawable")
	for value in ([?]f64{0, -1, nan, inf, -inf}) {
		m := good
		m.width = value
		testing.expectf(t, !metrics_ok(m), "width %v", value)
		m = good
		m.height = value
		testing.expectf(t, !metrics_ok(m), "height %v", value)
		m = good
		m.scale = value
		testing.expectf(t, !metrics_ok(m), "scale %v", value)
	}
	for pixels in ([?]int{0, -1, min(int)}) {
		m := good
		m.pixel_w = pixels
		testing.expectf(t, !metrics_ok(m), "pixel_w %v", pixels)
		m = good
		m.pixel_h = pixels
		testing.expectf(t, !metrics_ok(m), "pixel_h %v", pixels)
	}
}

@(test)
printable_text_table :: proc(t: ^testing.T) {
	good := [?][]u8{
		{' '},
		{'~'},
		{'a', 'b'},
		{0xC2, 0xA0}, // U+00A0 just above the C1 block
		{0xEF, 0x9B, 0xBF}, // U+F6FF just below the AppKit private-use range
		{0xEF, 0xA4, 0x80}, // U+F900 just above it
		{0xC3, 0xA9, 0xE6, 0x97, 0xA5}, // é日
		{0xF0, 0x9F, 0x98, 0x80}, // an emoji
		{0xF4, 0x8F, 0xBF, 0xBF}, // U+10FFFF
	}
	for g in good {
		testing.expectf(t, text_printable(string(g)), "%v", g)
	}
	bad := [?][]u8{
		{},
		{0x00},
		{'a', 0x00, 'b'},
		{0x1F},
		{0x7F},
		{'a', 0x07},
		{0xC2, 0x80}, // U+0080
		{0xC2, 0x9F}, // U+009F
		{0xEF, 0x9C, 0x80}, // U+F700 (NSUpArrowFunctionKey)
		{0xEF, 0xA3, 0xBF}, // U+F8FF
		{0xEF, 0xBF, 0xBD}, // U+FFFD
		{0xFF},
		{0xE6, 0x97}, // truncated sequence
		{0xC0, 0x80}, // overlong NUL
		{0xED, 0xA0, 0x80}, // surrogate
		{'o', 'k', 0xFF}, // valid prefix, invalid tail
	}
	for b in bad {
		testing.expectf(t, !text_printable(string(b)), "%v", b)
	}
}

@(test)
key_plans_at_their_boundaries :: proc(t: ^testing.T) {
	k :: proc(code: u16, mods: window.Modifiers = {}, kind := window.Key_Kind.Down, rep := false) -> window.Key {
		return window.Key{kind = kind, key_code = code, modifiers = mods, is_repeat = rep}
	}
	// Flag changes and orphan releases are never consumed.
	testing.expect_value(t, plan_key(k(0, kind = .Flags_Changed), "", false, false), Key_Plan{})
	testing.expect_value(t, plan_key(k(window.KEY_SPACE, kind = .Up), "", false, false), Key_Plan{})
	testing.expect_value(t, plan_key(k(window.KEY_A, kind = .Up), "", false, true), Key_Plan{})
	up := plan_key(k(window.KEY_SPACE, kind = .Up), "", false, true)
	testing.expect(t, up.kind == .Command && up.cmd == .Space_Up && up.consume)
	// Space: Shift keeps it a pan key, Command or Control do not, a repeat is swallowed.
	testing.expect_value(t, plan_key(k(window.KEY_SPACE, {.Shift}), " ", false, false).cmd, input.Command.Space_Down)
	testing.expect_value(t, plan_key(k(window.KEY_SPACE, {.Command}), " ", false, false), Key_Plan{})
	testing.expect_value(t, plan_key(k(window.KEY_SPACE, {.Control}), " ", false, false), Key_Plan{})
	rep := plan_key(k(window.KEY_SPACE, rep = true), " ", false, true)
	testing.expect(t, rep.kind == .None && rep.consume)
	// Save once per press.
	testing.expect_value(t, plan_key(k(window.KEY_S, {.Command}), "s", false, false).kind, Plan_Kind.Save)
	testing.expect_value(t, plan_key(k(window.KEY_S, {.Control}), "s", false, false).kind, Plan_Kind.Save)
	srep := plan_key(k(window.KEY_S, {.Command}, rep = true), "s", false, false)
	testing.expect(t, srep.kind == .None && srep.consume)
	// Plain S is nothing: characters are never typed into the document outside a draft.
	testing.expect_value(t, plan_key(k(window.KEY_S), "s", false, false), Key_Plan{})
	testing.expect_value(t, plan_key(k(window.KEY_A), "a", false, false), Key_Plan{})
	// Command shortcuts do not leak the unmodified tool keys.
	testing.expect_value(t, plan_key(k(window.KEY_H, {.Command}), "h", false, false), Key_Plan{})
	testing.expect_value(t, plan_key(k(window.KEY_1, {.Command}), "1", false, false), Key_Plan{})
	// Option disables the bare tool keys but not the editing shortcuts.
	testing.expect_value(t, plan_key(k(window.KEY_1, {.Option}), "¡", false, false), Key_Plan{})
	testing.expect_value(t, plan_key(k(window.KEY_Z, {.Command, .Option}), "", false, false).cmd, input.Command.Undo)
	// Undo and redo differ only by Shift; Control behaves like Command.
	testing.expect_value(t, plan_key(k(window.KEY_Z, {.Control}), "", false, false).cmd, input.Command.Undo)
	testing.expect_value(t, plan_key(k(window.KEY_Z, {.Control, .Shift}), "", false, false).cmd, input.Command.Redo)
	testing.expect_value(t, plan_key(k(window.KEY_Z, {.Shift}), "Z", false, false), Key_Plan{}) // Shift alone is not an undo
	// Every mutating plan says so (read-only blocks exactly these).
	for code in ([?]u16{window.KEY_2, window.KEY_3, window.KEY_4, window.KEY_LEFT_BRACKET, window.KEY_RIGHT_BRACKET, window.KEY_H, window.KEY_V, window.KEY_DELETE, window.KEY_FORWARD_DELETE}) {
		testing.expectf(t, plan_key(k(code), "", false, false).mutating, "key %d", code)
	}
	for code in ([?]u16{window.KEY_1, window.KEY_0, window.KEY_MINUS, window.KEY_EQUAL, window.KEY_ESCAPE, window.KEY_SPACE}) {
		p := plan_key(k(code), "", false, false)
		testing.expectf(t, p.consume && !p.mutating, "key %d", code)
	}
	// Unknown keys are not consumed.
	testing.expect_value(t, plan_key(k(200), "", false, false), Key_Plan{})
}

@(test)
draft_keys_at_their_boundaries :: proc(t: ^testing.T) {
	k :: proc(code: u16, mods: window.Modifiers = {}) -> window.Key {
		return window.Key{kind = .Down, key_code = code, modifiers = mods}
	}
	enter := plan_key(k(window.KEY_RETURN), "\r", true, false)
	testing.expect(t, enter.kind == .Command && enter.cmd == .Enter && enter.mutating)
	pad := plan_key(k(window.KEY_KEYPAD_ENTER), "\r", true, false)
	testing.expect(t, pad.cmd == .Enter)
	// Command+Return is not a commit and not text: swallowed.
	cr := plan_key(k(window.KEY_RETURN, {.Command}), "\r", true, false)
	testing.expect(t, cr.kind == .None && cr.consume)
	bs := plan_key(k(window.KEY_DELETE), "\x7f", true, false)
	testing.expect(t, bs.cmd == .Backspace && bs.mutating)
	cbs := plan_key(k(window.KEY_DELETE, {.Command}), "\x7f", true, false)
	testing.expect(t, cbs.kind == .None && cbs.consume, "Command+Backspace is swallowed, not a delete of the element")
	esc := plan_key(k(window.KEY_ESCAPE), "\x1b", true, false)
	testing.expect(t, esc.cmd == .Escape && !esc.mutating)
	// Printable text is committed text, including spaces and multibyte scalars.
	for s in ([]string{"a", " ", "é", "日本", "😀"}) {
		p := plan_key(k(0), s, true, false)
		testing.expectf(t, p.kind == .Text && p.text == s && p.mutating && p.consume, "%q", s)
	}
	// Anything that is not text is swallowed without reaching the document.
	for s in ([]string{"", "\x01", "\x7f", ""}) {
		p := plan_key(k(0), s, true, false)
		testing.expectf(t, p.kind == .None && p.consume, "%q", s)
	}
	fn := plan_key(k(0, {.Function}), "a", true, false)
	testing.expect(t, fn.kind == .None && fn.consume, "function-modified keys are not text")
	cmdtext := plan_key(k(0, {.Command}), "a", true, false)
	testing.expect(t, cmdtext.kind == .None && cmdtext.consume)
	// While drafting, shortcuts that would edit the document are text or nothing.
	h := plan_key(k(window.KEY_H), "h", true, false)
	testing.expect(t, h.kind == .Text && h.text == "h")
	z := plan_key(k(window.KEY_Z, {.Command}), "z", true, false)
	testing.expect(t, z.kind == .None && z.consume)
	// A Space release still reaches the pan state while drafting.
	up := plan_key(window.Key{kind = .Up, key_code = window.KEY_SPACE}, "", true, true)
	testing.expect(t, up.cmd == .Space_Up)
}

// ---- lifecycle counters and indices -----------------------------------------------------------

@(test)
lifecycle_indices_outside_the_slot_table_change_nothing :: proc(t: ^testing.T) {
	lc := fresh(t)
	i := draw_frame(t, &lc, 1)
	snapshot := lc
	for idx in ([?]int{-1, SLOT_COUNT, SLOT_COUNT + 5, min(int), max(int)}) {
		lc_cancel_draw(&lc, idx, true)
		testing.expect(t, !lc_encoded(&lc, idx, true))
		testing.expect_value(t, lc_complete(&lc, idx, lc.slots[i].inc, true), Complete_Result.Ignored)
	}
	testing.expect(t, lc == snapshot, "out-of-range indices leave the whole state untouched")
	// A Reserved slot cannot complete and an Encoded slot cannot be encoded twice or cancelled.
	other := 1 - i
	d, j := lc_begin_draw(&lc, 2, true)
	testing.expect_value(t, d, Draw_Decision.Go)
	testing.expect_value(t, j, other)
	before := lc
	testing.expect_value(t, lc_complete(&lc, j, lc.slots[j].inc, true), Complete_Result.Ignored)
	testing.expect(t, !lc_encoded(&lc, i, true), "already encoded")
	lc_cancel_draw(&lc, i, true)
	testing.expect(t, lc == before)
	lc_ok(t, &lc, "indices")
}

@(test)
reconcile_boundary_is_inclusive :: proc(t: ^testing.T) {
	for submitted in ([?]u32{0, 4, 5, 6, max(u32)}) {
		lc := fresh(t)
		d, idx := lc_begin_draw(&lc, 5, true)
		testing.expect_value(t, d, Draw_Decision.Go)
		lc_prepared(&lc, true)
		testing.expect(t, lc_encoded(&lc, idx, true))
		n := lc_reconcile(&lc, submitted)
		if submitted >= 5 {
			testing.expectf(t, n == 0 && lc.slots[idx].state == .Submitted, "submitted=%d", submitted)
			testing.expect_value(t, lc.released, u64(0))
		} else {
			testing.expectf(t, n == 1 && lc.slots[idx].state == .Free, "submitted=%d", submitted)
			testing.expect_value(t, lc.released, u64(1))
			testing.expect(t, lc.deferred, "the damage is retained")
		}
		lc_ok(t, &lc, "reconcile")
	}
	// Outside Live the abandonment retires the obligation but requests nothing.
	stopped := fresh(t)
	stopped_idx := draw_frame(t, &stopped, 3)
	lc_close(&stopped)
	testing.expect_value(t, lc_reconcile(&stopped, 0), 1)
	testing.expect_value(t, stopped.released, u64(1))
	testing.expect(t, !stopped.deferred && !stopped.req)
	testing.expect_value(t, stopped.slots[stopped_idx].state, Slot_State.Free)
	testing.expect(t, lc_drain(&stopped) && lc_teardown(&stopped))
}

@(test)
lifecycle_counters_fail_instead_of_wrapping :: proc(t: ^testing.T) {
	{ // the incarnation counter
		lc := fresh(t)
		lc.next_inc = max(u64)
		d, _ := lc_begin_draw(&lc, 1, true)
		testing.expect_value(t, d, Draw_Decision.Fail)
		testing.expect(t, lc.failed && lc.phase == .Stopping)
		testing.expect_value(t, lc.next_inc, max(u64))
	}
	{ // the descriptor revision, on both entry points
		lc := fresh(t)
		lc.dsc = max(u64)
		testing.expect(t, !lc_resize(&lc, true))
		testing.expect(t, lc.failed)
		lc2 := fresh(t)
		lc2.dsc = max(u64)
		testing.expect(t, !lc_changed(&lc2, lc2.gen, true, true))
		testing.expect(t, lc2.failed && lc2.dsc == max(u64))
	}
	{ // the damage serial on resize
		lc := fresh(t)
		lc.demand, lc.ack = max(u64), max(u64)
		testing.expect(t, !lc_resize(&lc, true))
		testing.expect(t, lc.failed && lc.demand == max(u64))
	}
	{ // the baseline counter saturates, it neither wraps nor fails
		lc := fresh(t)
		lc.baseline = max(u64)
		testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Granted)
		lc_save_end(&lc, .Verified, true)
		testing.expect_value(t, lc.baseline, max(u64))
		testing.expect(t, lc.clean && !lc.failed)
	}
	{ // an epoch of u64 max is a valid fresh identity, zero is not
		lc: Lifecycle
		testing.expect(t, lc_open(&lc, max(u64), true))
		testing.expect(t, !lc_open(&lc, 0, true))
		testing.expectf(t, lc.epoch == max(u64), "a refused open does not disturb the previous state")
	}
}

@(test)
sequence_values_at_their_limits :: proc(t: ^testing.T) {
	lc := fresh(t)
	d, idx := lc_begin_draw(&lc, max(u32), true)
	testing.expect_value(t, d, Draw_Decision.Go)
	lc_prepared(&lc, true)
	testing.expect(t, lc_encoded(&lc, idx, true))
	testing.expect_value(t, lc_reconcile(&lc, max(u32) - 1), 1)
	d, idx = lc_begin_draw(&lc, 0, true)
	testing.expect_value(t, d, Draw_Decision.Go)
	lc_prepared(&lc, true)
	testing.expect(t, lc_encoded(&lc, idx, false))
	testing.expect_value(t, lc_reconcile(&lc, 0), 0) // sequence zero counts as committed at zero
	testing.expect_value(t, lc.slots[idx].state, Slot_State.Submitted)
	testing.expectf(t, lc.created == 1, "an empty frame creates no obligation, created=%d", lc.created)
	lc_ok(t, &lc, "limits")
}

@(test)
suspended_tick_counts_the_wake_but_requests_nothing :: proc(t: ^testing.T) {
	lc := fresh(t)
	i0 := draw_frame(t, &lc, 1)
	_ = lc_reconcile(&lc, 1)
	_ = draw_frame(t, &lc, 2)
	_ = lc_reconcile(&lc, 2)
	d, _ := lc_begin_draw(&lc, 3, true)
	testing.expect_value(t, d, Draw_Decision.Defer)
	testing.expect(t, lc_resize(&lc, false) == false) // zero extent while deferred
	testing.expect(t, lc.susp && !lc.req)
	testing.expect_value(t, lc_complete(&lc, i0, lc.slots[i0].inc, true), Complete_Result.Done)
	testing.expect(t, !lc_tick(&lc), "no display request while suspended")
	testing.expect_value(t, lc.wakes, u64(1))
	testing.expect(t, !lc.deferred && !lc.req)
	testing.expect(t, lc_resize(&lc, true), "valid metrics resume with exactly one request")
	lc_ok(t, &lc, "suspended wake")
}

@(test)
phase_transitions_refuse_out_of_order_calls :: proc(t: ^testing.T) {
	lc := fresh(t)
	testing.expect(t, !lc_drain(&lc), "live cannot drain")
	testing.expect(t, !lc_teardown(&lc), "live cannot be destroyed")
	lc_timeout(&lc)
	testing.expect(t, !lc.pinned && !lc.failed, "a timeout outside Stopping records nothing")
	lc_close(&lc)
	lc_timeout(&lc)
	testing.expect(t, !lc.pinned && !lc.failed, "a timeout with no outstanding slot records nothing")
	testing.expect(t, !lc_teardown(&lc), "stopping cannot be destroyed before draining")
	testing.expect(t, lc_drain(&lc))
	testing.expect(t, lc_drain(&lc), "drain is idempotent")
	testing.expect(t, lc_teardown(&lc))
	testing.expect(t, !lc_teardown(&lc), "teardown happens once")
	testing.expect(t, !lc_drain(&lc), "a destroyed host does not drain again")
	ok, why := lc_invariants(&lc)
	testing.expectf(t, ok, "destroyed state: %s", why)
	lc_close(&lc)
	testing.expect_value(t, lc.phase, Phase.Destroyed)
	dd, _ := lc_begin_draw(&lc, 1, true)
	testing.expect_value(t, dd, Draw_Decision.Skip)
}

// ---- the invariant checker itself ---------------------------------------------------------------

// A broken state per rule. If lc_invariants stopped checking a rule, its case would pass.
@(test)
invariant_checker_rejects_each_broken_state :: proc(t: ^testing.T) {
	Mutation :: struct {
		name: string,
		why:  string,
		mut:  proc(lc: ^Lifecycle),
	}
	live_with_frame :: proc(lc: ^Lifecycle) {
		_ = lc_open(lc, 9, true)
		lc.slots[0] = Slot{state = .Submitted, inc = 1, seq = 1, serial = 1, has_sub = true}
		lc.next_inc = 2
		lc.created = 1
	}
	muts := [?]Mutation{
		{"zero incarnation counter", "zero next slot incarnation", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.next_inc = 0
			}},
		{"violation flag", "mutation without authority", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.violation = true
			}},
		{"lost obligation", "release obligations not conserved", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.created = 0
			}},
		{"phantom release", "release obligations not conserved", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.released = 1
			}},
		{"ack beyond demand", "acknowledged beyond demand", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.ack = lc.demand + 1
			}},
		{"prepared ahead (generation)", "prepared stamp ahead of the document", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.has_prep, lc.prep_gen, lc.prep_dsc = true, lc.gen + 1, lc.dsc
			}},
		{"prepared ahead (descriptor)", "prepared stamp ahead of the document", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.has_prep, lc.prep_gen, lc.prep_dsc = true, lc.gen, lc.dsc + 1
			}},
		{"zero slot identity", "slot identity out of range", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.slots[0].inc = 0
			}},
		{"slot identity from the future", "slot identity out of range", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.slots[0].inc = lc.next_inc
			}},
		{"serial beyond demand", "slot identity out of range", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.slots[0].serial = lc.demand + 1
			}},
		{"duplicate incarnations", "duplicate slot incarnation", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.slots[1] = lc.slots[0]
				lc.created = 2
			}},
		{"reserved slot with an obligation", "reserved slot holds an obligation", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.slots[0].state = .Reserved
				lc.created = 0
			}},
		{"drained with an occupied slot", "drained with occupied slots", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.phase = .Drained
			}},
		{"drained while pinned", "drained while pinned", proc(lc: ^Lifecycle) {
				_ = lc_open(lc, 9, true)
				lc.phase, lc.pinned = .Drained, true
			}},
		{"destroyed with an occupied slot", "drained with occupied slots", proc(lc: ^Lifecycle) {
				live_with_frame(lc)
				lc.phase = .Destroyed
			}},
		{"destroyed while pinned", "destroyed while pinned", proc(lc: ^Lifecycle) {
				_ = lc_open(lc, 9, true)
				lc.phase, lc.pinned = .Destroyed, true
			}},
		{"failed but live", "failed but still live", proc(lc: ^Lifecycle) {
				_ = lc_open(lc, 9, true)
				lc.failed = true
			}},
		{"uncovered damage", "damage not covered by a request, a retry or a frame", proc(lc: ^Lifecycle) {
				_ = lc_open(lc, 9, true)
				lc.req = false
			}},
	}
	for m in muts {
		lc: Lifecycle
		m.mut(&lc)
		ok, why := lc_invariants(&lc)
		testing.expectf(t, !ok, "%s: accepted", m.name)
		testing.expectf(t, why == m.why, "%s: reported %q, wanted %q", m.name, why, m.why)
	}
	// The unmutated state is accepted, so the rejections above are not vacuous.
	base: Lifecycle
	live_with_frame(&base)
	lc_ok(t, &base, "baseline")
}

// ---- host edges ---------------------------------------------------------------------------------

@(test)
canvas_edge_decides_commit_or_exit :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	w, ht := h.metrics.width, h.metrics.height
	// Release exactly on the far edge is outside: the gesture is cancelled, nothing commits.
	gen0 := gen_of(h)
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 300, 90)
	ptr(h, .Up, w, 90)
	testing.expect_value(t, x_of(h, "box"), 40.0)
	testing.expect_value(t, gen_of(h), gen0)
	testing.expect(t, !h.capture)
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 90, 200)
	ptr(h, .Up, 90, ht)
	testing.expect_value(t, x_of(h, "box"), 40.0)
	testing.expect_value(t, gen_of(h), gen0)
	// A release just inside the canvas commits.
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 399.5, 90)
	ptr(h, .Up, 399.5, 90)
	testing.expect_value(t, x_of(h, "box"), 349.5)
	// Origin pixel is inside.
	testing.expect(t, gen_of(h) > gen0)
	ptr(h, .Down, 0, 0)
	ptr(h, .Up, 0, 0)
	testing.expect(t, !h.capture)
	expect_lc(t, h, "edge")
}

@(test)
coordinate_limits_at_the_pointer_hook :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	gen0 := gen_of(h)
	ptr(h, .Down, MAX_COORD * 1.000001, 0) // beyond the limit: ignored entirely
	testing.expect(t, !h.capture)
	ptr(h, .Down, MAX_COORD, MAX_COORD) // at the limit: accepted as a press far outside any element
	ptr(h, .Up, MAX_COORD, MAX_COORD) // and released outside the canvas
	testing.expect(t, !h.capture)
	testing.expect_value(t, gen_of(h), gen0)
	testing.expect_value(t, x_of(h, "box"), 40.0)
	expect_lc(t, h, "limits")
}

@(test)
invalid_metrics_suspend_input_and_drawing :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	nan := f_nan()
	good := h.metrics
	cases := [?]window.Metrics{
		{width = 0, height = 300, scale = 1, pixel_w = 0, pixel_h = 300},
		{width = 400, height = 0, scale = 1, pixel_w = 400, pixel_h = 0},
		{width = nan, height = 300, scale = 1, pixel_w = 400, pixel_h = 300},
		{width = 400, height = 300, scale = 0, pixel_w = 400, pixel_h = 300},
		{width = 400, height = 300, scale = 1, pixel_w = 0, pixel_h = 300},
	}
	for m, i in cases {
		vp := h.ctrl.viewport
		mm := m
		mm.revision = u64(10 + i)
		host_resize(nil, h, mm)
		testing.expectf(t, h.lc.susp, "case %d suspends", i)
		testing.expectf(t, h.ctrl.viewport == vp, "case %d: an invalid size never reaches the controller", i)
		gen0 := gen_of(h)
		ptr(h, .Down, 90, 90) // pointer input is ignored until valid metrics arrive
		testing.expectf(t, !h.capture, "case %d: no capture", i)
		testing.expect_value(t, gen_of(h), gen0)
		d, _ := lc_begin_draw(&h.lc, u32(i + 1), metrics_ok(mm))
		testing.expect_value(t, d, Draw_Decision.Suspend)
		good.revision = u64(100 + i)
		host_resize(nil, h, good)
		testing.expect(t, !h.lc.susp)
		expect_lc(t, h, "metrics")
	}
}

@(test)
double_click_swallows_exactly_one_press :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	gen0 := gen_of(h)
	// A double click on empty canvas: the rest of that press is ignored.
	ptr(h, .Down, 350, 250, 2)
	testing.expect(t, h.swallow && !h.capture)
	ptr(h, .Drag, 360, 260)
	ptr(h, .Up, 360, 260)
	testing.expect(t, !h.swallow, "the release ends the swallowed press")
	testing.expect_value(t, gen_of(h), gen0)
	// A triple click is still a double click, never a drag.
	ptr(h, .Down, 350, 250, 3)
	testing.expect(t, h.swallow)
	ptr(h, .Up, 350, 250, 3)
	// The next ordinary press works.
	drag_box(h, 90, 210)
	testing.expect_value(t, x_of(h, "box"), 160.0)
	expect_lc(t, h, "double click")
}

@(test)
lost_release_closes_the_old_gesture_before_the_next :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	gen0 := gen_of(h)
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 210, 90)
	ptr(h, .Down, 90, 90) // the release was lost: the first drag is cancelled, not committed
	testing.expect_value(t, x_of(h, "box"), 40.0)
	testing.expect_value(t, gen_of(h), gen0)
	testing.expect(t, h.capture)
	ptr(h, .Drag, 150, 90)
	ptr(h, .Up, 150, 90)
	testing.expect_value(t, x_of(h, "box"), 100.0) // only the second gesture commits
	expect_lc(t, h, "lost release")
}

@(test)
hooks_before_the_first_resize_are_inert :: proc(t: ^testing.T) {
	h, h_err := host_make(false)
	assert(h_err == nil)
	defer host_free(h)
	testing.expect(t, host_open_document(h, SMOKE_FIXTURE, "x"))
	gen0 := gen_of(h)
	ptr(h, .Down, 90, 90)
	testing.expect(t, !h.capture, "no metrics yet: pointer ignored")
	ptr(h, .Up, 90, 90)
	testing.expect_value(t, gen_of(h), gen0)
	// Keyboard commands need no metrics and still work.
	testing.expect(t, press(h, window.KEY_A, {.Command}))
	expect_lc(t, h, "before resize")
}

@(test)
history_info_is_empty_on_open_and_after_exhausting_undo :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	hi := edit.history_info(&h.sess, false)
	testing.expect(t, !hi.can_undo && !hi.can_redo)
	gen0 := gen_of(h)
	testing.expect(t, press(h, window.KEY_Z, {.Command})) // undo with nothing to undo
	testing.expect(t, press(h, window.KEY_Z, {.Command, .Shift}))
	testing.expect_value(t, gen_of(h), gen0)
	testing.expect(t, h.lc.clean)
	drag_box(h, 90, 210)
	for _ in 0 ..< 3 { // extra undos stop at the first state
		testing.expect(t, press(h, window.KEY_Z, {.Command}))
	}
	testing.expect_value(t, x_of(h, "box"), 40.0)
	for _ in 0 ..< 3 {
		testing.expect(t, press(h, window.KEY_Z, {.Command, .Shift}))
	}
	testing.expect_value(t, x_of(h, "box"), 160.0)
	expect_lc(t, h, "history ends")
}
