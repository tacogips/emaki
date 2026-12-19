#+test
package emaki_workspace_decision

import "core:testing"

// Losing window focus cancels capture once. Regaining it restores keyboard
// focus, but must not resurrect the old pointer capture.
@(test)
window_blur_does_not_restore_capture :: proc(t: ^testing.T) {
	panes: [1]Pane
	s := init(panes[:], []u64{9}, 9)
	mounted := Pane{key = 9, tier = 2, live = true}
	steps := [?]struct {input: Input, effect: Effects, held: u64, active: bool}{
		{{.tier, 9, 2}, {mount = 9, gain = 9}, 0, true},
		{{.down, 9, 0}, {delivered = 9}, 9, true},
		{{.window, 0, 0}, {cancel = 9, blur = 9}, 0, false},
		{{.window, 0, 0}, {}, 0, false},
		{{.move, 9, 0}, {}, 0, false},
		{{.window, 0, 1}, {gain = 9}, 0, true},
		{{.up, 9, 0}, {}, 0, true},
		{{.key, 9, 0}, {delivered = 9}, 0, true},
		{{.down, 9, 0}, {delivered = 9}, 9, true},
		{{.up, 9, 0}, {delivered = 9}, 0, true},
	}
	for step in steps {
		testing.expect_value(t, fixture_step(&s, step.input), step.effect)
		testing.expect_value(t, panes[0], mounted)
		testing.expect_value(t, s.selected, u64(9))
		testing.expect_value(t, s.held, step.held)
		testing.expect_value(t, s.active, step.active)
	}
}

// Invalid visibility updates must be no-ops even during a capture.
@(test)
invalid_visibility_preserves_capture :: proc(t: ^testing.T) {
	panes: [1]Pane
	s := init(panes[:], []u64{4}, 4)
	_ = fixture_step(&s, Input{.tier, 4, 1})
	_ = fixture_step(&s, Input{.down, 4, 0})
	for tier in ([?]int{-1, 3}) {
		testing.expect_value(t, fixture_step(&s, Input{.tier, 4, tier}), QUIET)
		testing.expect_value(t, panes[0], Pane{key = 4, tier = 1, live = true})
		testing.expect(t, s.active && s.selected == 4 && s.held == 4)
	}
	testing.expect_value(t, fixture_step(&s, Input{.up, 4, 0}), Effects{delivered = 4})
}

@(test)
zoom_endpoints_and_interior :: proc(t: ^testing.T) {
	for c in ([?]struct{z, lo, hi, want: f64}{
		{0.2, 0.2, 4, 0.2}, {4, 0.2, 4, 4}, {1.5, 0.2, 4, 1.5},
		{0.01, 0.05, 16, 0.05}, {16, 0.05, 16, 16}, {2, 0.05, 16, 2},
	}) {
		got, ok := clamp_zoom(c.z, c.lo, c.hi)
		testing.expect(t, ok)
		testing.expect_value(t, got, c.want)
	}
}
