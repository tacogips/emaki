#+test
package emaki_workspace_decision

import "core:testing"

// These expected rectangles are calculated in window coordinates, before
// conversion to either pixel scale. Clipping must not move the body origin.
@(test)
clipped_bands_keep_layout_origin :: proc(t: ^testing.T) {
	chrome, status, body := pane_bands(Rect{100, 50, 120, 100}, true)
	clip := Rect{130, 60, 50, 70}
	testing.expect_value(t, chrome, Rect{100, 50, 120, 24})
	testing.expect_value(t, body, Rect{100, 74, 120, 51})
	testing.expect_value(t, status, Rect{100, 125, 120, 25})
	testing.expect_value(t, rect_intersect(chrome, clip), Rect{130, 60, 50, 14})
	testing.expect_value(t, rect_intersect(body, clip), Rect{130, 74, 50, 51})
	testing.expect_value(t, rect_intersect(status, clip), Rect{130, 125, 50, 5})
	// The independent sample at 2x is (260, 148, 100, 102) pixels.
	b := rect_intersect(body, clip)
	testing.expect_value(t, Rect{b.x * 2, b.y * 2, b.w * 2, b.h * 2}, Rect{260, 148, 100, 102})
}

// First live exact match follows display order, not numeric key order.
@(test)
ordered_duplicate_title_counterexample :: proc(t: ^testing.T) {
	rows := [?]Row{{0, "Rich"}, {90, "Rich"}, {2, "Code"}, {7, "Rich"}}
	testing.expect_value(t, lookup("Rich", rows[:]), u64(90))
	testing.expect_value(t, choose("rich", rows[:]), u64(90))
	rows[1], rows[3] = rows[3], rows[1]
	testing.expect_value(t, choose("Rich", rows[:]), u64(7))
	testing.expect_value(t, choose("", rows[:]), u64(7))
	testing.expect_value(t, choose("missing", nil), u64(0))
}

// A snapshot owns a separate pane array: subsequent transitions must not
// mutate the recorded observation. Its allocation is released by the caller.
@(test)
snapshot_does_not_alias_live_state :: proc(t: ^testing.T) {
	storage: [1]Pane
	s := init(storage[:], []u64{42}, 42)
	_ = fixture_step(&s, Input{.tier, 42, 2})
	before := snapshot(&s)
	defer delete(before.panes)
	_ = fixture_step(&s, Input{.close, 42, 0})
	testing.expect_value(t, before.selected, u64(42))
	testing.expect_value(t, before.panes[0], Pane{key = 42, tier = 2, live = true})
	testing.expect(t, !storage[0].live && storage[0].freed)
}

// Hand-authored trace for blur, stale drag and remount. Each effect is
// checked separately from the state it is expected to leave behind.
@(test)
replay_blur_revokes_capture_and_restores_focus :: proc(t: ^testing.T) {
	storage: [1]Pane
	s := init(storage[:], []u64{9}, 9)
	steps := [?]struct {input: Input, effect: Effects, held: u64, active: bool}{
		{{.tier, 9, 1}, {mount = 9, gain = 9}, 0, true},
		{{.down, 9, 0}, {delivered = 9}, 9, true},
		{{.window, 0, 0}, {cancel = 9, blur = 9}, 0, false},
		{{.up, 9, 0}, {}, 0, false},
		{{.key, 9, 0}, {}, 0, false},
		{{.window, 0, 1}, {gain = 9}, 0, true},
		{{.key, 9, 0}, {delivered = 9}, 0, true},
		{{.tier, 9, 0}, {unmount = 9, blur = 9}, 0, true},
		{{.down, 9, 0}, {}, 0, true},
		{{.tier, 9, 2}, {mount = 9, gain = 9}, 0, true},
	}
	for step in steps {
		testing.expect_value(t, fixture_step(&s, step.input), step.effect)
		testing.expect_value(t, s.held, step.held)
		testing.expect_value(t, s.active, step.active)
		testing.expect_value(t, s.selected, u64(9))
	}
}

// At the exact chrome/status boundary no body pixels remain.
@(test)
short_pane_band_boundaries :: proc(t: ^testing.T) {
	chrome, status, body := pane_bands(Rect{10, 20, 80, 49}, true)
	testing.expect_value(t, chrome, Rect{10, 20, 80, 24})
	testing.expect_value(t, status, Rect{10, 44, 80, 25})
	testing.expect_value(t, body, Rect{10, 44, 80, 0})
}
