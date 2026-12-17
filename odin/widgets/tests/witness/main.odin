package main

import "core:fmt"
import "core:os"
import w "emaki:widgets"

require :: proc(value: bool) {
	if !value {os.exit(2)}
}

// Classify only the two exact sensitivity deltas. Every other difference,
// including an unused effect slot, is an execution failure.
observe :: proc(key: string, step: int, s: ^w.State, got: w.Result, want: w.Result, expect: w.Snapshot) {
	actual := w.inspect(s)
	if actual == expect && got == want {
		fmt.println(key, step, "match")
		return
	}
	x, y := expect, want
	if key == "edge" && step == 3 {
		x.hot, x.pointer_intent = 7, true
		y.changed = true
		y.effects.count = 1
		y.effects.items[0] = {.Move, 7, {24,12}, true}
	} else if key == "staleRelease" && step == 4 {
		y.activated, y.activation = true, {1,7,9}
	}
	if x != actual || y != got {
		fmt.println(key, step, "unexpected", actual, got)
		os.exit(3)
	}
	fmt.println(key, step, "mismatch")
}

main :: proc() {
	require(len(os.args) == 2)
	key := os.args[1]
	require(key == "edge" || key == "staleRelease")
	s: w.State
	require(w.init(&s, context.allocator) == .None)
	defer w.close(&s)
	v := w.Snapshot{initialized = true, active = true}
	observe(key, 0, &s, {}, {}, v)
	items := [1]w.Item{w.button(7, "item", 9)}
	rows := [1]w.Row{w.toolbar({0,0}, {0,0,64,64}, items[:])}
	metrics := [1]w.Metric{{8,16}}
	require(w.stage(&s, {64,64}, 1, rows[:], metrics[:]) == .None)
	v.staged = true
	observe(key, 1, &s, {}, {}, v)
	result, err := w.publish(&s)
	require(err == .None)
	v.staged, v.generation = false, 1
	observe(key, 2, &s, result, {generation = 1, changed = true}, v)
	v.has_pointer = true
	if key == "edge" {
		result, err = w.event(&s, {.Move, {24,12}})
		require(err == .None)
		v.pointer = {24,12}
		observe(key, 3, &s, result, {generation = 1}, v)
		return
	}
	result, err = w.event(&s, {.Down, {12,12}})
	require(err == .None)
	v.pointer = {12,12}
	v.focus, v.hot, v.capture, v.armed, v.pressed = 7,7,7,7,7
	v.armed_action, v.pointer_intent = 9, true
	down := w.Result{generation = 1, changed = true}
	down.effects.count = 2
	down.effects.items[0] = {kind = .Focus, id = 7}
	down.effects.items[1] = {.Down, 7, {12,12}, true}
	observe(key, 3, &s, result, down, v)
	result, err = w.event(&s, {.Up, {25,12}})
	require(err == .None)
	v.pointer = {25,12}
	v.hot, v.capture, v.armed, v.pressed = 0,0,0,0
	v.armed_action, v.pointer_intent = 0, false
	up := w.Result{generation = 1, changed = true}
	up.effects.count = 1
	up.effects.items[0] = {.Up, 7, {25,12}, true}
	observe(key, 4, &s, result, up, v)
}
