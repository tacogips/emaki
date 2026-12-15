#+build darwin
#+test
package metalview

// Round 3: underline/strike resolution by actual interval endpoints, explicit zero thickness,
// clipping to the row band, and the committed-plus-staged marker label budget
// (style_docs/design.md invariants 4.2, 4.4 and 5). Geometry only: pixel readback of these
// strips is verified by the coordinator in overlay_pixels_test.odin.

import "core:testing"
import "../decor"
import "../editor"
import text "../../vendor/gekko/text"

@(private = "file")
st_x :: proc(t: ^testing.T, h: ^Harness, row: uint, off: int) -> f64 {
	line := row_line(&h.view, row)
	if !testing.expect(t, line != nil, "row resident") {
		return 0
	}
	c, err := text.caret_at(line, off, .Primary)
	testing.expect_value(t, err, text.Error.None)
	return c.x
}

@(private = "file")
st_ul :: proc(from, to: uint, c: [4]f32, th: u8) -> decor.Mark {
	return decor.Mark{from = from, to = to, style = decor.Mark_Style{underline = decor.Underline{color = c, thickness = th}}}
}

@(test)
test_strips_overlap_resolves_last_present_per_interval :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "hello world abc\n") {return}
	defer harness_destroy(&h)
	red := [4]f32{1, 0, 0, 1}
	blue := [4]f32{0, 0, 1, 1}
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "a", []decor.Mark{st_ul(0, 10, red, 3)}), editor.Error.None)
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "b", []decor.Mark{st_ul(2, 8, blue, 1)}), editor.Error.None)
	p := params_for(240, 100, 1)
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	_, _, _, fg := overlay_quads(&h.view)
	x0, x2, x8, x10 := st_x(t, &h, 0, 0), st_x(t, &h, 0, 2), st_x(t, &h, 0, 8), st_x(t, &h, 0, 10)
	// partitioned at 2 and 8: the later owner replaces the earlier one only inside [2, 8)
	if testing.expect_value(t, len(fg), 3) {
		testing.expect_value(t, fg[0].rgba, red)
		testing.expect_value(t, fg[1].rgba, blue)
		testing.expect_value(t, fg[2].rgba, red)
		testing.expect(t, close_to(fg[0].bounds.x, 40 + x0, 1e-3) && close_to(fg[0].bounds.width, x2 - x0, 1e-3))
		testing.expect(t, close_to(fg[1].bounds.x, 40 + x2, 1e-3) && close_to(fg[1].bounds.width, x8 - x2, 1e-3))
		testing.expect(t, close_to(fg[2].bounds.x, 40 + x8, 1e-3) && close_to(fg[2].bounds.width, x10 - x8, 1e-3))
		testing.expect(t, close_to(fg[0].bounds.height, 3, 1e-4) && close_to(fg[1].bounds.height, 1, 1e-4))
	}

	// an explicit transparent underline wins and paints nothing inside [2, 8)
	clear_ul := st_ul(2, 8, {0, 0, 0, 0}, 1)
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "b", []decor.Mark{clear_ul}), editor.Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	_, _, _, fg = overlay_quads(&h.view)
	if testing.expect_value(t, len(fg), 2) {
		testing.expect(t, close_to(fg[0].bounds.x, 40 + x0, 1e-3) && close_to(fg[0].bounds.width, x2 - x0, 1e-3))
		testing.expect(t, close_to(fg[1].bounds.x, 40 + x8, 1e-3))
	}

	// explicit zero thickness also wins and is not coerced to one point
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "b", []decor.Mark{st_ul(2, 8, blue, 0)}), editor.Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	_, _, _, fg = overlay_quads(&h.view)
	testing.expect_value(t, len(fg), 2)
	for q in fg {
		testing.expect_value(t, q.rgba, red)
	}

	// alone, a zero thickness underline draws nothing
	testing.expect_value(t, editor.engine_clear_marks(&h.eng, "a"), editor.Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	_, _, _, fg = overlay_quads(&h.view)
	testing.expect_value(t, len(fg), 0)
}

@(test)
test_strips_equal_neighbours_merge_and_strikes_resolve_independently :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "hello world abc\n") {return}
	defer harness_destroy(&h)
	red := [4]f32{1, 0, 0, 1}
	green := [4]f32{0, 1, 0, 1}
	// adjacent marks with an identical resolved underline become one strip
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "a", []decor.Mark{st_ul(0, 5, red, 2), st_ul(5, 10, red, 2)}), editor.Error.None)
	p := params_for(240, 100, 1)
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	_, _, _, fg := overlay_quads(&h.view)
	x0, x10 := st_x(t, &h, 0, 0), st_x(t, &h, 0, 10)
	if testing.expect_value(t, len(fg), 1) {
		testing.expect(t, close_to(fg[0].bounds.x, 40 + x0, 1e-3) && close_to(fg[0].bounds.width, x10 - x0, 1e-3))
	}

	// a strike on a later owner leaves the underline of the earlier owner in place
	strike := decor.Mark{from = 3, to = 7, style = decor.Mark_Style{strike = green}}
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "b", []decor.Mark{strike}), editor.Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	_, _, _, fg = overlay_quads(&h.view)
	reds, greens := 0, 0
	for q in fg {
		if q.rgba == red {
			reds += 1
		}
		if q.rgba == green {
			greens += 1
		}
	}
	testing.expect_value(t, greens, 1)
	testing.expect(t, reds >= 1, "the underline survives the strike's endpoints")
	x3, x7 := st_x(t, &h, 0, 3), st_x(t, &h, 0, 7)
	for q in fg {
		if q.rgba == green {
			testing.expect(t, close_to(q.bounds.x, 40 + x3, 1e-3) && close_to(q.bounds.width, x7 - x3, 1e-3))
		}
	}
}

@(test)
test_strips_never_leave_their_row_band :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "hello world\nsecond line\nthird\n") {return}
	defer harness_destroy(&h)
	red := [4]f32{1, 0, 0, 1}
	// row 1 spans y in [20, 40); a 255 point underline must not climb into row 0 or fall into row 2
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "a", []decor.Mark{st_ul(12, 23, red, 255)}), editor.Error.None)
	strike := decor.Mark{from = 12, to = 23, style = decor.Mark_Style{strike = {0, 1, 0, 1}}}
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "b", []decor.Mark{strike}), editor.Error.None)
	editor.engine_set_composition(&h.eng, {from = 12, to = 18}, true)
	p := params_for(240, 100, 1)
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	_, _, _, fg := overlay_quads(&h.view)
	testing.expect(t, len(fg) >= 3, "underline, strike and composition are present")
	for q in fg {
		testing.expect(t, q.bounds.y >= 20 - 1e-4 && q.bounds.y + q.bounds.height <= 40 + 1e-4, "inside the row band")
		testing.expect_value(t, q.clip, q.bounds)
	}
}

@(test)
test_marker_budget_counts_committed_labels_until_publish :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "one\ntwo\nthree\n") {return}
	defer harness_destroy(&h)
	red := [4]f32{1, 0, 0, 1}
	fmt := proc(s: string, c: [4]f32) -> []decor.Line_Format {
		@(static) buf: [1]decor.Line_Format
		buf[0] = decor.Line_Format{pos = 4, style = decor.Line_Format_Style{gutter_marker = decor.Gutter_Marker{text = s, color = c}}}
		return buf[:]
	}
	testing.expect_value(t, editor.engine_set_line_formats(&h.eng, "f", fmt("!", red)), editor.Error.None)
	p := params_for(240, 100, 1)
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	v := &h.view
	if !testing.expect_value(t, marker_count(v), 1) {return}
	testing.expect(t, v.marker_bytes > 0, "the committed marker bytes are tracked")

	// room for the committed label only: a different label would need a second one live at once
	v.limits.max_label_bytes = v.usage.label + v.marker_bytes + 1
	testing.expect_value(t, editor.engine_set_line_formats(&h.eng, "f", fmt("?", red)), editor.Error.None)
	testing.expect_value(t, prepare(v, p), Error.Over_Budget)
	if testing.expect_value(t, marker_count(v), 1) {
		testing.expect_value(t, v.markers[0].str, "!")
	}
	testing.expect_value(t, len(v.fresh_markers), 0)
	testing.expect_value(t, v.stage_marker_bytes, 0)
	testing.expect_value(t, v.stage_extra, Usage{})

	// with room for both, the frame commits and the old label is released
	v.limits.max_label_bytes = 8 << 20
	testing.expect_value(t, prepare(v, p), Error.None)
	if testing.expect_value(t, marker_count(v), 1) {
		testing.expect_value(t, v.markers[0].str, "?")
	}
}

@(test)
test_label_counters_saturate :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "a\nb\n") {return}
	defer harness_destroy(&h)
	testing.expect_value(t, sat_add(max(int), 5), max(int))
	testing.expect_value(t, sat_add(-3, 4), 4)
	v := &h.view
	v.marker_bytes = max(int)
	testing.expect_value(t, label_budget(v), 0)
	testing.expect_value(t, usage_live(v, Usage{label = 7}).label, max(int))
	v.marker_bytes = 0
}
