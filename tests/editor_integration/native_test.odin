#+build darwin
package editor_integration

import "core:testing"
import "core:math"
import ed "../../odin/editor"
import es "../../odin/editor_scene"
import ui "../../vendor/gekko/ui"
import br "../../vendor/gekko/bridge"
import metal "../../vendor/gekko/metal"
import ct "../../vendor/gekko/text"

native_hit :: proc(data: rawptr, row: uint, text: string, x: f32) -> (uint, bool) {
	line := (^ct.Line)(data)
	if row != 1 || text != line.text {return 0, false}
	caret, err := ct.hit_test(line, f64(x))
	return uint(caret.byte_offset), err == .None
}

native_measure :: proc(data: rawptr, row: uint, text: string, off: uint) -> (f32, bool) {
	line := (^ct.Line)(data)
	if row != 1 || text != line.text {return 0, false}
	caret, err := ct.caret_at(line, int(off))
	return f32(caret.x), err == .None && caret.byte_offset == int(off)
}

@(test)
shaped_drag_second_line :: proc(t: ^testing.T) {
	for sample in ([]string{"x\nAあB", "x\nA😀B", "x\nAe\u0301B", "x\nA👩‍💻B", "x\nA日本語B"}) {
		e: ed.Engine
		fragment := sample[3:len(sample)-1]
		if !testing.expect(t, ed.engine_init(&e, sample, ed.config_default()) == .None) {return}
		defer ed.engine_destroy(&e)
		line: ct.Line
		if !testing.expect(t, ct.line_init(&line, sample[2:], "", 15) == .None) {return}
		defer ct.line_destroy(&line)
		start, aerr := ct.caret_at(&line, 1)
		stop, berr := ct.caret_at(&line, 1+len(fragment))
		if !testing.expect(t, aerr == .None && berr == .None && stop.x > start.x) {return}
		w: ui.Window
		ui.window_init(&w)
		defer ui.window_close(&w)
		id, ok := ui.window_allocate_id(&w)
		if !testing.expect(t, ok) {return}
		a: es.Adapter
		es.adapter_init(&a, id, es.style_default())
		s := es.Shaper{user = &line, hit = native_hit, measure = native_measure}
		box := ui.Rect{17, 25, 230, 65}
		for pass in 0 ..< 2 {
			if !testing.expect(t, es.adapter_build(&a, &e, &w, box, box, s) == .None) {return}
			if !testing.expect(t, es.adapter_commit(&a, &e, s, &w) == .None) {return}
			if pass == 0 {
				es.adapter_pointer_down(&a, &e, s, &w, {17+f32(start.x), 54})
				es.adapter_pointer_up(&a, &e, s, &w, {17+f32(stop.x), 54})
				testing.expect_value(t, ed.engine_selected_text(&e), fragment)
			}
		}
		quads: [8]metal.Quad
		count, err := br.project(&w, quads[:])
		if !testing.expect(t, err == .None && count == 1) {return}
		testing.expect(t, math.abs(quads[0].bounds.x - (17 + start.x)) < 0.001)
		testing.expect_value(t, quads[0].bounds.y, f64(45))
		testing.expect(t, math.abs(quads[0].bounds.width - (stop.x-start.x)) < 0.001)
	}
}
