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
	pinned := Pane{key = 1, live = true, tier = 2, x = 1, issued = 1}
	closed := Pane{key = 1, x = 1, issued = 1}
	freed := Pane{key = 1, issued = 1, retired = 1, freed = true}
	steps := [?]struct {
		input: Input,
		effect: Effects,
		one, two: Pane,
		selected, held: u64,
		active: bool,
	}{
		{{.Tier, 1, 2}, {mount = 1, gain = 1}, mounted1, fresh2, 1, 0, true},
		{{.Tier, 2, 1}, {mount = 2}, mounted1, mounted2, 1, 0, true},
		{{.Down, 2, 0}, {delivered = 2}, mounted1, mounted2, 1, 2, true},
		{{.Select, 2, 0}, {blur = 1, gain = 2}, mounted1, mounted2, 2, 2, true},
		{{.Resize, 0, 0}, {cancel = 2}, mounted1, mounted2, 2, 0, true},
		{{.Move, 2, 0}, {}, mounted1, mounted2, 2, 0, true},
		{{.Draw, 1, 1}, {pin = 1}, pinned, mounted2, 2, 0, true},
		{{.Close, 1, 0}, {unmount = 1}, closed, mounted2, 2, 0, true},
		{{.Finish, 3, 1}, {}, closed, mounted2, 2, 0, true},
		{{.Finish, 1, 1}, {done = 1, release = 1}, freed, mounted2, 2, 0, true},
		{{.Finish, 1, 1}, {}, freed, mounted2, 2, 0, true},
		{{.Window, 0, 0}, {blur = 2}, freed, mounted2, 2, 0, false},
		{{.Key, 2, 0}, {}, freed, mounted2, 2, 0, false},
	}
	for step in steps {
		testing.expect_value(t, apply(&s, step.input), step.effect)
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
	for op in ([?]Op{.Down, .Move, .Up, .Key, .Close, .Finish}) {
		testing.expect_value(t, apply(&s, Input{op = op, id = 0, arg = 1}), QUIET)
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
		{{.Tier, 1, 1}, {mount = 1, gain = 1}, {key = 1, tier = 1, live = true}, 1},
		{{.Draw, 1, 1}, {pin = 1}, {key = 1, tier = 1, live = true, x = 1, issued = 1}, 1},
		{{.Draw, 1, 1}, {pin = 2}, {key = 1, tier = 1, live = true, x = 1, y = 2, issued = 2}, 1},
		{{.Draw, 1, 1}, {}, {key = 1, tier = 1, live = true, x = 1, y = 2, issued = 2}, 1},
		{{.Close, 1, 0}, {unmount = 1, blur = 1}, {key = 1, x = 1, y = 2, issued = 2}, 0},
		{{.Finish, 1, 2}, {done = 1}, {key = 1, x = 1, issued = 2, retired = 1}, 0},
		{{.Finish, 1, 2}, {}, {key = 1, x = 1, issued = 2, retired = 1}, 0},
		{{.Finish, 1, 1}, {done = 1, release = 1}, {key = 1, issued = 2, retired = 2, freed = true}, 0},
	}
	for step in steps {
		testing.expect_value(t, apply(&s, step.input), step.effect)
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
		{{.Down, 1, 0}, {delivered = 1}, 1, 1},
		{{.Select, 2, 0}, {blur = 1, gain = 2}, 2, 1},
		{{.Move, 2, 0}, {}, 2, 1},
		{{.Up, 2, 0}, {}, 2, 1},
		{{.Key, 1, 0}, {}, 2, 1},
		{{.Key, 2, 0}, {delivered = 2}, 2, 1},
		{{.Move, 1, 0}, {delivered = 1}, 2, 1},
		{{.Up, 1, 0}, {delivered = 1}, 2, 0},
		{{.Up, 1, 0}, {}, 2, 0},
	}
	_ = apply(&s, Input{.Tier, 1, 2})
	_ = apply(&s, Input{.Tier, 2, 2})
	for step in steps {
		testing.expect_value(t, apply(&s, step.input), step.effect)
		testing.expect_value(t, panes[0], one)
		testing.expect_value(t, panes[1], two)
		testing.expect_value(t, s.selected, step.selected)
		testing.expect_value(t, s.held, step.held)
		testing.expect(t, s.active)
	}
}
