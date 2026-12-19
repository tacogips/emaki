#+test
package emaki_workspace_decision

import "core:testing"

// Ticket serials are scoped to a pane. A completion for one pane must not
// retire the same serial on another pane, even after both have been closed.
@(test)
replay_equal_serials_are_pane_scoped :: proc(t: ^testing.T) {
	panes: [2]Pane
	s := init(panes[:], []u64{11, 22}, 11)
	steps := [?]struct {
		input: Input,
		effect: Effects,
		one, two: Pane,
		selected: u64,
	}{
		{{.tier, 11, 2}, {mount = 11, gain = 11}, {key = 11, live = true, tier = 2}, {key = 22, live = true}, 11},
		{{.tier, 22, 1}, {mount = 22}, {key = 11, live = true, tier = 2}, {key = 22, live = true, tier = 1}, 11},
		{{.draw, 11, 1}, {pin = 1}, {key = 11, live = true, tier = 2, x = 1, x_inc = 1, issued = 1}, {key = 22, live = true, tier = 1}, 11},
		{{.draw, 22, 1}, {pin = 1}, {key = 11, live = true, tier = 2, x = 1, x_inc = 1, issued = 1}, {key = 22, live = true, tier = 1, x = 1, x_inc = 1, issued = 1}, 11},
		{{.close, 11, 0}, {unmount = 11, blur = 11}, {key = 11, bridge_gone = true, permitted = true, x = 1, x_inc = 1, issued = 1}, {key = 22, live = true, tier = 1, x = 1, x_inc = 1, issued = 1}, 0},
		{{.close, 22, 0}, {unmount = 22}, {key = 11, bridge_gone = true, permitted = true, x = 1, x_inc = 1, issued = 1}, {key = 22, bridge_gone = true, permitted = true, x = 1, x_inc = 1, issued = 1}, 0},
		{{.retire, 22, 1}, {done = 1, release = 22}, {key = 11, bridge_gone = true, permitted = true, x = 1, x_inc = 1, issued = 1}, {key = 22, bridge_gone = true, permitted = true, issued = 1, retired = 1, freed = true}, 0},
		{{.retire, 22, 1}, {}, {key = 11, bridge_gone = true, permitted = true, x = 1, x_inc = 1, issued = 1}, {key = 22, bridge_gone = true, permitted = true, issued = 1, retired = 1, freed = true}, 0},
		{{.retire, 11, 1}, {done = 1, release = 11}, {key = 11, bridge_gone = true, permitted = true, issued = 1, retired = 1, freed = true}, {key = 22, bridge_gone = true, permitted = true, issued = 1, retired = 1, freed = true}, 0},
	}
	for step in steps {
		testing.expect_value(t, fixture_step(&s, step.input), step.effect)
		testing.expect_value(t, panes[0], step.one)
		testing.expect_value(t, panes[1], step.two)
		testing.expect_value(t, s.selected, step.selected)
		testing.expect(t, s.active && s.held == 0)
	}
}
