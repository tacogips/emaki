package main

import w "emaki:widgets"

main :: proc() {
	s: w.State
	assert(w.init(&s, context.allocator) == .None)
	items := [1]w.Item{w.button(7, "go", 9)}
	rows := [1]w.Row{w.toolbar({0,0}, {0,0,64,64}, items[:])}
	metrics := [1]w.Metric{{8,16}}
	assert(w.stage(&s, {64,64}, 1, rows[:], metrics[:]) == .None)
	_, err := w.publish(&s)
	assert(err == .None && w.box_count(&s) == 1)
	_, err = w.event(&s, {.Down,{12,12}})
	assert(err == .None && w.inspect(&s).armed == 7)
	up, code := w.event(&s, {.Up,{12,12}})
	assert(code == .None && up.activated && up.activation == (w.Activation{1,7,9}))
	_, err = w.close(&s)
	assert(err == .None && w.inspect(&s).closed)
}
