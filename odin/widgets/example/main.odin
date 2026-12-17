package main

import "core:fmt"
import widgets "emaki:widgets"
import text "emaki:gekko/text"

// This device-free consumer measures labels with the same public text API a
// renderer uses. Painting is still pending the widgets paint package.
measure :: proc(rows: []widgets.Row, metrics: []widgets.Metric) {
	i := 0
	for row in rows {
		for item in row.items {
			line: text.Line
			assert(text.line_init(&line, item.label, "", 14) == .None)
			m := text.line_metrics(&line)
			metrics[i] = {m.advance, m.height}
			text.line_destroy(&line)
			i += 1
		}
	}
	assert(i == len(metrics))
}

center :: proc(b: widgets.Box) -> [2]f32 {
	return {(b.bounds.x0+b.bounds.x1)/2, (b.bounds.y0+b.bounds.y1)/2}
}

main :: proc() {
	state: widgets.State
	assert(widgets.init(&state, context.allocator) == .None)
	defer widgets.close(&state)

	drawing := [?]widgets.Item{
		widgets.toggle_button(1, "Select", 101, true),
		widgets.toggle_button(2, "Pen", 102, false),
		widgets.toggle_button(3, "Lasso", 103, false),
	}
	video := [?]widgets.Item{
		widgets.button(4, "Play", 201),
		widgets.button(5, "Select", 202),
	}
	rows := [?]widgets.Row{
		widgets.toolbar({0, 0}, {0, 0, 256, 32}, drawing[:]),
		widgets.toolbar({0, 40}, {0, 40, 256, 72}, video[:]),
	}
	metrics: [5]widgets.Metric
	measure(rows[:], metrics[:])
	assert(widgets.stage(&state, {256, 80}, 1, rows[:], metrics[:]) == .None)
	_, err := widgets.publish(&state)
	assert(err == .None)

	// Duplicate labels belong to distinct IDs and commands.
	first, ok := widgets.box(&state, 0)
	assert(ok)
	second: widgets.Box
	second, ok = widgets.box(&state, 4)
	assert(ok)
	_, err = widgets.event(&state, {.Down, center(first)})
	assert(err == .None)
	r: widgets.Result
	r, err = widgets.event(&state, {.Up, center(first)})
	assert(err == .None && r.activated && r.activation.id == 1 && r.activation.action == 101)
	_, err = widgets.event(&state, {.Down, center(second)})
	assert(err == .None)
	r, err = widgets.event(&state, {.Up, center(second)})
	assert(err == .None && r.activated && r.activation.id == 5 && r.activation.action == 202)

	// Caller-owned state changes independently, preserving Play's identity.
	drawing[0].selected = false
	drawing[1].selected = true
	video[0].label = "Pause"
	measure(rows[:], metrics[:])
	assert(widgets.stage(&state, {256, 80}, 1, rows[:], metrics[:]) == .None)
	_, err = widgets.publish(&state)
	assert(err == .None)
	pen: widgets.Box
	pen, ok = widgets.box(&state, 1)
	assert(ok && pen.id == 2 && pen.selected)
	playback: widgets.Box
	playback, ok = widgets.box(&state, 3)
	assert(ok && playback.id == 4 && playback.action == 201)
	_, err = widgets.event(&state, {.Down, center(playback)})
	assert(err == .None)
	r, err = widgets.event(&state, {.Up, center(playback)})
	assert(err == .None && r.activated && r.activation.id == 4 && r.activation.action == 201)
	fmt.println("external widget interaction example passed")
}
