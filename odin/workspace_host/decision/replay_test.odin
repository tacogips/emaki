#+test
package emaki_workspace_decision

import "core:testing"

// Hand-calculated model transitions; compare all observable state and effects
// after every input, including a stale key and a late completion after close.
@(test)
replay_focus_capture_and_delayed_release :: proc(t: ^testing.T) {
	panes: [2]Pane
	s := init(panes[:], []u64{1, 2}, 1)
	fresh1 := Pane{key = 1, live = true}
	fresh2 := Pane{key = 2, live = true}
	testing.expect_value(t, panes[0], fresh1)
	testing.expect_value(t, panes[1], fresh2)
	testing.expect(t, s.active && s.selected == 1 && s.held == 0)
	mounted1 := Pane{key = 1, live = true, tier = 2}
	mounted2 := Pane{key = 2, live = true, tier = 1}
	pinned := Pane{key = 1, live = true, tier = 2, x = 1, x_inc = 1, issued = 1}
	closed := Pane{key = 1, bridge_gone = true, permitted = true, x = 1, x_inc = 1, issued = 1}
	freed := Pane{key = 1, bridge_gone = true, permitted = true, issued = 1, retired = 1, freed = true}
	steps := [?]struct {
		input: Input,
		effect: Effects,
		one, two: Pane,
		selected, held: u64,
		active: bool,
	}{
		{{.tier, 1, 2}, {mount = 1, gain = 1}, mounted1, fresh2, 1, 0, true},
		{{.tier, 2, 1}, {mount = 2}, mounted1, mounted2, 1, 0, true},
		{{.down, 2, 0}, {delivered = 2}, mounted1, mounted2, 1, 2, true},
		{{.select, 2, 0}, {blur = 1, gain = 2}, mounted1, mounted2, 2, 2, true},
		{{.resize, 0, 0}, {cancel = 2}, mounted1, mounted2, 2, 0, true},
		{{.move, 2, 0}, {}, mounted1, mounted2, 2, 0, true},
		{{.draw, 1, 1}, {pin = 1}, pinned, mounted2, 2, 0, true},
		{{.close, 1, 0}, {unmount = 1}, closed, mounted2, 2, 0, true},
		{{.retire, 3, 1}, {}, closed, mounted2, 2, 0, true},
		{{.retire, 1, 1}, {done = 1, release = 1}, freed, mounted2, 2, 0, true},
		{{.retire, 1, 1}, {}, freed, mounted2, 2, 0, true},
		{{.window, 0, 0}, {blur = 2}, freed, mounted2, 2, 0, false},
		{{.key, 2, 0}, {}, freed, mounted2, 2, 0, false},
	}
	for step in steps {
		testing.expect_value(t, fixture_step(&s, step.input), step.effect)
		testing.expect_value(t, panes[0], step.one)
		testing.expect_value(t, panes[1], step.two)
		testing.expect_value(t, s.selected, step.selected)
		testing.expect_value(t, s.held, step.held)
		testing.expect_value(t, s.active, step.active)
	}
}

// Zero is absence, even when there is no capture owner. A zero-target up or
// move must never be mistaken for delivery to the absent owner.
@(test)
replay_absent_pointer_never_delivers :: proc(t: ^testing.T) {
	panes: [1]Pane
	s := init(panes[:], []u64{7}, 7)
	fresh := Pane{key = 7, live = true}
	for op in ([?]Action{.down, .move, .up, .key, .close, .retire}) {
		testing.expect_value(t, fixture_step(&s, Input{op = op, id = 0, arg = 1}), QUIET)
		testing.expect_value(t, panes[0], fresh)
		testing.expect(t, s.active && s.selected == 7 && s.held == 0)
	}
}

// The last outstanding ticket, not close or the first completion, releases
// a pane. The reverse order also exercises the second logical lease cell.
@(test)
replay_reverse_retirement_after_close :: proc(t: ^testing.T) {
	panes: [1]Pane
	s := init(panes[:], []u64{1}, 1)
	steps := [?]struct { input: Input, effect: Effects, pane: Pane, selected: u64 }{
		{{.tier, 1, 1}, {mount = 1, gain = 1}, {key = 1, tier = 1, live = true}, 1},
		{{.draw, 1, 1}, {pin = 1}, {key = 1, tier = 1, live = true, x = 1, x_inc = 1, issued = 1}, 1},
		{{.draw, 1, 1}, {pin = 2}, {key = 1, tier = 1, live = true, x = 1, x_inc = 1, y = 2, y_inc = 2, issued = 2}, 1},
		{{.draw, 1, 1}, {}, {key = 1, tier = 1, live = true, x = 1, x_inc = 1, y = 2, y_inc = 2, issued = 2}, 1},
		{{.close, 1, 0}, {unmount = 1, blur = 1}, {key = 1, bridge_gone = true, permitted = true, x = 1, x_inc = 1, y = 2, y_inc = 2, issued = 2}, 0},
		{{.retire, 1, 2}, {done = 1}, {key = 1, bridge_gone = true, permitted = true, x = 1, x_inc = 1, issued = 2, retired = 1}, 0},
		{{.retire, 1, 2}, {}, {key = 1, bridge_gone = true, permitted = true, x = 1, x_inc = 1, issued = 2, retired = 1}, 0},
		{{.retire, 1, 1}, {done = 1, release = 1}, {key = 1, bridge_gone = true, permitted = true, issued = 2, retired = 2, freed = true}, 0},
	}
	for step in steps {
		testing.expect_value(t, fixture_step(&s, step.input), step.effect)
		testing.expect_value(t, panes[0], step.pane)
		testing.expect_value(t, s.selected, step.selected)
		testing.expect(t, s.active && s.held == 0)
	}
}

// Crossing another pane does not transfer capture. Only the captured pane's
// up is delivered and ends the gesture; selecting the other pane changes
// keyboard focus without changing the pointer owner.
@(test)
replay_capture_crosses_focused_pane :: proc(t: ^testing.T) {
	panes: [2]Pane
	s := init(panes[:], []u64{1, 2}, 1)
	one := Pane{key = 1, tier = 2, live = true}
	two := Pane{key = 2, tier = 2, live = true}
	steps := [?]struct {input: Input, effect: Effects, selected, held: u64}{
		{{.down, 1, 0}, {delivered = 1}, 1, 1},
		{{.select, 2, 0}, {blur = 1, gain = 2}, 2, 1},
		{{.move, 2, 0}, {}, 2, 1},
		{{.up, 2, 0}, {}, 2, 1},
		{{.key, 1, 0}, {}, 2, 1},
		{{.key, 2, 0}, {delivered = 2}, 2, 1},
		{{.move, 1, 0}, {delivered = 1}, 2, 1},
		{{.up, 1, 0}, {delivered = 1}, 2, 0},
		{{.up, 1, 0}, {}, 2, 0},
	}
	_ = fixture_step(&s, Input{.tier, 1, 2})
	_ = fixture_step(&s, Input{.tier, 2, 2})
	for step in steps {
		testing.expect_value(t, fixture_step(&s, step.input), step.effect)
		testing.expect_value(t, panes[0], one)
		testing.expect_value(t, panes[1], two)
		testing.expect_value(t, s.selected, step.selected)
		testing.expect_value(t, s.held, step.held)
		testing.expect(t, s.active)
	}
}
