#+test
package emaki_workspace_decision

import "core:testing"

@(test)
choose_first_match_and_fallback :: proc(t: ^testing.T) {
	rows := []Row{{1, "Code"}, {2, "Code"}, {3, "Draw"}}
	testing.expect_value(t, choose("Code", rows), u64(1))
	testing.expect_value(t, choose("Draw", rows), u64(3))
	testing.expect_value(t, choose("Missing", rows), u64(1))
	testing.expect_value(t, choose("", rows), u64(1))
	testing.expect_value(t, choose("Code", nil), u64(0))
	testing.expect_value(t, lookup("", rows), u64(0))
}

@(test)
zero_key_never_delivered :: proc(t: ^testing.T) {
	storage: [2]Pane
	st := init(storage[:], []u64{1, 2}, 1)
	_ = fixture_step(&st, Input{.tier, 1, 2})
	_ = fixture_step(&st, Input{.tier, 2, 2})
	for inp in ([?]Input{
		{.down, 0, 0}, {.move, 0, 0}, {.up, 0, 0}, {.key, 0, 0}, {.down, 3, 0}, {.key, 3, 0},
	}) {
		fx := fixture_step(&st, inp)
		testing.expect_value(t, fx.delivered, u64(0))
		testing.expect_value(t, st.held, u64(0))
	}
}

@(test)
both_slots_then_close_reverse_finish :: proc(t: ^testing.T) {
	storage: [2]Pane
	st := init(storage[:], []u64{1, 2}, 1)
	_ = fixture_step(&st, Input{.tier, 1, 2})
	f1 := fixture_step(&st, Input{.draw, 1, 1})
	testing.expect_value(t, f1.pin, u64(1))
	f2 := fixture_step(&st, Input{.draw, 1, 1})
	testing.expect_value(t, f2.pin, u64(2))
	f3 := fixture_step(&st, Input{.draw, 1, 1})
	testing.expect_value(t, f3.pin, u64(0)) // full: no progress
	c := fixture_step(&st, Input{.close, 1, 0})
	testing.expect_value(t, c.release, u64(0)) // debt outstanding
	// Reverse-order finishes.
	d1 := fixture_step(&st, Input{.retire, 1, 2})
	testing.expect_value(t, d1.done, 1)
	testing.expect_value(t, d1.release, u64(0))
	d2 := fixture_step(&st, Input{.retire, 1, 1})
	testing.expect_value(t, d2.done, 1)
	testing.expect_value(t, d2.release, u64(1))
	// Duplicate stale serial after reuse is inert.
	d3 := fixture_step(&st, Input{.retire, 1, 1})
	testing.expect_value(t, d3.done, 0)
	testing.expect_value(t, d3.release, u64(0))
}

@(test)
offscreen_capture_and_stale_finish :: proc(t: ^testing.T) {
	storage: [2]Pane
	st := init(storage[:], []u64{1, 2}, 1)
	_ = fixture_step(&st, Input{.tier, 1, 1})
	down := fixture_step(&st, Input{.down, 1, 0})
	testing.expect_value(t, down.delivered, u64(1))
	testing.expect_value(t, st.held, u64(1))
	// Going offscreen unmounts and cancels the capture exactly once.
	off := fixture_step(&st, Input{.tier, 1, 0})
	testing.expect_value(t, off.unmount, u64(1))
	testing.expect_value(t, off.cancel, u64(1))
	testing.expect_value(t, st.held, u64(0))
	mv := fixture_step(&st, Input{.move, 1, 0})
	testing.expect_value(t, mv.delivered, u64(0))
	// Stale serial (nothing issued) and zero serial change nothing.
	for s in ([?]int{0, 7}) {
		fx := fixture_step(&st, Input{.retire, 1, s})
		testing.expect_value(t, fx.done, 0)
	}
}

@(test)
keyboard_ownership :: proc(t: ^testing.T) {
	storage: [2]Pane
	st := init(storage[:], []u64{1, 2}, 1)
	_ = fixture_step(&st, Input{.tier, 1, 2})
	_ = fixture_step(&st, Input{.tier, 2, 2})
	k1 := fixture_step(&st, Input{.key, 1, 0})
	testing.expect_value(t, k1.delivered, u64(1))
	k2 := fixture_step(&st, Input{.key, 2, 0})
	testing.expect_value(t, k2.delivered, u64(0))
	// Window blur revokes effective focus but keeps logical selection.
	b := fixture_step(&st, Input{.window, 0, 0})
	testing.expect_value(t, b.blur, u64(1))
	testing.expect_value(t, st.selected, u64(1))
	k3 := fixture_step(&st, Input{.key, 1, 0})
	testing.expect_value(t, k3.delivered, u64(0))
	g := fixture_step(&st, Input{.window, 0, 1})
	testing.expect_value(t, g.gain, u64(1))
}

@(test)
pane_bands_geometry :: proc(t: ^testing.T) {
	chrome, status, body := pane_bands(Rect{10, 20, 300, 400}, true)
	testing.expect_value(t, chrome, Rect{10, 20, 300, 24})
	testing.expect_value(t, status, Rect{10, 395, 300, 25})
	testing.expect_value(t, body, Rect{10, 44, 300, 351})
	// Short pane: chrome consumes all, body/status empty.
	c2, s2, b2 := pane_bands(Rect{0, 0, 100, 20}, true)
	testing.expect_value(t, c2.h, 20.0)
	testing.expect(t, rect_empty(s2) && rect_empty(b2))
	// No Vim: no status band.
	_, s3, b3 := pane_bands(Rect{0, 0, 100, 100}, false)
	testing.expect(t, rect_empty(s3))
	testing.expect_value(t, b3.h, 76.0)
	// Below 49pt with Vim.
	_, s4, b4 := pane_bands(Rect{0, 0, 100, 40}, true)
	testing.expect_value(t, s4.h, 16.0)
	testing.expect_value(t, b4.h, 0.0)
}

@(test)
metrics_bounds :: proc(t: ^testing.T) {
	testing.expect(t, metrics_bounds_ok(1200, 760, 2, 2400, 1520, {2, 2}))
	testing.expect(t, !metrics_bounds_ok(1200, 760, 2, 20000, 1520, {2, 2}))
	testing.expect(t, !metrics_bounds_ok(0.5, 760, 2, 2400, 1520, {2, 2}))
	testing.expect(t, !metrics_bounds_ok(1200, 760, 16, 2400, 1520, {2, 2}))
	testing.expect(t, !metrics_bounds_ok(1200, 760, 1, 0, 0, {1, 1})) // suspension is handled before drawable validation
}
