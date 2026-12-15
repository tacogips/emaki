#+build darwin
#+test
package metalview

// Regression tests for review findings 1-6 (corrective pass). Real engine, scene and
// Metal device; nothing is presented.

import "core:strings"
import "core:testing"
import "../document"
import "../editor"
import text "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"

@(private = "file")
many_lines :: proc(n: int) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	for i in 0 ..< n {
		strings.write_string(&b, "line ")
		strings.write_int(&b, i)
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

// Finding 1: a gutter-only pane (content width 0, height > 0) still prepares with a
// caret, a selection and a non-zero scroll, and keeps the gutter labels.
@(test)
test_gutter_only_pane_prepares_with_caret_selection_scroll :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, many_lines(100)) {return}
	defer harness_destroy(&h)
	v := &h.view
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(v, p), Error.None) // publishes the viewport height
	p.bounds = ui.Rect{0, 0, GUTTER_WIDTH, 100} // content width 0
	v.adapter.focused = true
	v.adapter.caret_visible = true
	editor.engine_scroll_to(&h.eng, 500)
	testing.expect(t, h.eng.scroll_top > 0)
	_, _ = select_all(v)

	testing.expect_value(t, prepare(v, p), Error.None)
	testing.expect_value(t, v.content.width, f32(0))
	testing.expect(t, v.content.height > 0)
	testing.expect(t, window_count(resident_rows(v)) > 0, "candidate rows follow the height only")
	// The resident window may include a trailing row outside the pane.
	visible := 0
	for row, i in v.rows {
		top, height := row_band(&h.eng.hm, v.content.top, h.eng.scroll_top, v.win.first + uint(i))
		if top >= v.gutter.top + v.gutter.height || top + height <= v.gutter.top {continue}
		if visible < len(v.draws) {
			testing.expect(t, v.draws[visible].sprite == &row.label.sprite)
		}
		visible += 1
	}
	testing.expect(t, visible > 0)
	testing.expect_value(t, len(v.draws), visible)
	testing.expect(t, geometry_fresh(v, p))

	// a narrower pane (below the gutter width) is the same case
	p.bounds.width = 25
	testing.expect_value(t, prepare(v, p), Error.None)
	testing.expect_value(t, v.content.width, f32(0))

	// text hits stay suppressed on the zero-width content
	res, err := pointer_down(v, ui.Point{10, 10}, false)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !res.handled)
	testing.expect_value(t, ui.window_capture(&h.scene), ui.NO_ID)

	// zero height: neither a callback nor a scene failure
	p.bounds = ui.Rect{0, 0, 200, 0}
	perr := prepare(v, p)
	testing.expect(t, perr != .Callback && perr != .Scene, "zero content height must not fail the scene build")
}

// Finding 2: every public command and accessor tolerates nil, zero and destroyed views.
@(test)
test_nil_zero_and_destroyed_views_report_not_ready :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, v: ^View) {
		sel := document.Selection{0, 0}
		edit := document.Edit{0, 0, "x"}
		results: [18]Error
		_, results[0] = move_left(v)
		_, results[1] = move_right(v, true)
		_, results[2] = move_up(v)
		_, results[3] = move_down(v)
		_, results[4] = move_line_start(v)
		_, results[5] = move_line_end(v)
		_, results[6] = select_all(v)
		_, results[7] = set_selection(v, sel)
		_, results[8] = insert_text(v, "x")
		_, results[9] = delete_backward(v)
		_, results[10] = delete_forward(v)
		_, results[11] = undo(v)
		_, results[12] = redo(v)
		_, results[13] = load(v, "x")
		_, results[14] = apply_edit(v, edit, sel, .Programmatic, true)
		_, results[15] = pointer_down(v, ui.Point{1, 1}, false)
		_, results[16] = pointer_move(v, ui.Point{1, 1})
		_, results[17] = pointer_up(v, ui.Point{1, 1})
		for r, i in results {
			testing.expectf(t, r == .Not_Ready, "command %d: %v", i, r)
		}
		testing.expect(t, !wheel(v, ui.Point{1, 1}, 1))
		testing.expect_value(t, pointer_cancel(v), Input_Result{})
		testing.expect_value(t, deactivate(v), Input_Result{})
		testing.expect(t, !geometry_fresh(v, {}))
		testing.expect(t, !needs_redraw(v, {}))
		testing.expect_value(t, pending_frames(v), 0)
		testing.expect_value(t, view_font_size(v), 0.0)
		testing.expect_value(t, view_family(v), "")
		testing.expect(t, row_line(v, 0) == nil)
		testing.expect_value(t, resident_rows(v), Window{})
		testing.expect_value(t, committed_content(v), ui.Rect{})
		invalidate(v)
		frame_complete(v, Frame_Token{}, true)
		cancel_capture(v)
	}
	check(t, nil)
	zero: View
	check(t, &zero)

	h: Harness
	if !harness_init(t, &h, "a\nb") {return}
	v := &h.view
	testing.expect_value(t, prepare(v, params_for(100, 60, 1)), Error.None)
	destroy(v)
	check(t, v) // a destroyed view is a zero view
	harness_destroy(&h) // destroy is idempotent on a zero view

	m: Display_Map
	testing.expect_value(t, display_of_source(&m, 5), 0)
	testing.expect_value(t, source_of_display(&m, 5), 0)
	testing.expect_value(t, display_of_source(nil, 5), 0)
	testing.expect_value(t, source_of_display(nil, 5), 0)
}

// Finding 3: suppressed and duplicate presses are not handled.
@(test)
test_pointer_down_handled_only_when_the_scene_accepts_it :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "alpha\nbeta\ngamma\n") {return}
	defer harness_destroy(&h)
	v := &h.view
	if !testing.expect_value(t, prepare(v, params_for(240, 100, 1)), Error.None) {return}
	pt := ui.Point{60, 30}

	// deactivated window: input is suppressed
	_ = deactivate(v)
	before := h.eng.selection
	res, err := pointer_down(v, pt, false)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !res.handled, "a suppressed press is not handled")
	testing.expect_value(t, h.eng.selection, before)
	testing.expect_value(t, ui.window_capture(&h.scene), ui.NO_ID)
	testing.expect(t, !v.adapter.dragging)

	// active again: handled, then a duplicate press while captured is ignored
	activate(v)
	res, err = pointer_down(v, pt, false)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, res.handled && v.adapter.dragging)
	sel := h.eng.selection
	dup, derr := pointer_down(v, ui.Point{90, 50}, true)
	testing.expect_value(t, derr, Error.None)
	testing.expect(t, !dup.handled, "a duplicate press is not handled")
	testing.expect_value(t, h.eng.selection, sel)
	_, _ = pointer_up(v, pt)
}

// Finding 3: a failed hit callback surfaces and never leaves the capture wedged.
@(test)
test_failed_hit_releases_capture_and_recovers :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "alpha\nbeta\ngamma\n") {return}
	defer harness_destroy(&h)
	v := &h.view
	if !testing.expect_value(t, prepare(v, params_for(240, 100, 1)), Error.None) {return}
	e := row_entry(v, 0)
	if !testing.expect(t, e != nil) {return}

	e.generation += 1 // the entry no longer matches the engine: the hit callback must refuse
	res, err := pointer_down(v, ui.Point{60, 10}, false)
	testing.expect_value(t, err, Error.Callback)
	testing.expect(t, !res.handled)
	testing.expect_value(t, ui.window_capture(&h.scene), ui.NO_ID)
	testing.expect(t, !v.adapter.dragging)
	testing.expect_value(t, v.ctx.err, Error.None)
	e.generation -= 1

	// the next press works: nothing is stuck
	res, err = pointer_down(v, ui.Point{60, 10}, false)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, res.handled && v.adapter.dragging)

	// a failing move reports the callback and the drag can still end cleanly
	e.generation += 1
	_, err = pointer_move(v, ui.Point{70, 12})
	testing.expect_value(t, err, Error.Callback)
	_, err = pointer_up(v, ui.Point{70, 12})
	testing.expect_value(t, err, Error.Callback)
	testing.expect_value(t, ui.window_capture(&h.scene), ui.NO_ID)
	testing.expect(t, !v.adapter.dragging)
	e.generation -= 1
}

// Finding 4: a label budget that fits the digits but not the shaped line is refused
// as Over_Budget, atomically.
@(test)
test_label_budget_counts_the_shaped_line :: proc(t: ^testing.T) {
	lim := limits_default()
	lim.max_label_bytes = 4
	h: Harness
	if !harness_init(t, &h, "a\nb", lim) {return}
	defer harness_destroy(&h)
	v := &h.view
	testing.expect_value(t, prepare(v, params_for(240, 100, 1)), Error.Over_Budget)
	testing.expect(t, !v.committed)
	testing.expect_value(t, len(v.fresh), 0)
	testing.expect_value(t, len(v.rows), 0)
	testing.expect(t, label_budget(v) >= 0, "the label budget never goes negative")
	testing.expect_value(t, v.stage_extra, Usage{})
}

// Finding 5: a zero token never completes presentation; a rolled-back build leaves no
// dangling shaper context.
@(test)
test_zero_token_and_rollback_context :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "alpha\nbeta\ngamma") {return}
	defer harness_destroy(&h)
	v := &h.view
	p := params_for(240, 100, 1)
	_, _ = select_all(v)
	v.hooks.fail_measure_at = 1
	testing.expect_value(t, prepare(v, p), Error.Callback)
	testing.expect(t, !v.build_ctx.active, "rollback clears the build context")
	testing.expect_value(t, len(v.build_ctx.table), 0)
	v.hooks.fail_measure_at = 0

	testing.expect_value(t, prepare(v, p), Error.None)
	testing.expect(t, v.present_dirty)
	testing.expect_value(t, v.frame_serial, u64(0))
	frame_complete(v, Frame_Token{}, true) // nothing was ever encoded
	testing.expect(t, v.present_dirty, "a zero token cannot clean presentation")
}

// Finding 6: apply_edit runs the same post-edit handling as the typed commands, and a
// line-number toggle makes the committed geometry stale.
@(test)
test_apply_edit_cancels_drag_and_line_numbers_stamp :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "alpha\nbeta\ngamma\n") {return}
	defer harness_destroy(&h)
	v := &h.view
	p := params_for(240, 100, 1)
	if !testing.expect_value(t, prepare(v, p), Error.None) {return}

	_, err := pointer_down(v, ui.Point{60, 10}, false)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, v.adapter.dragging)
	rev := h.eng.revision
	res, aerr := apply_edit(v, document.Edit{0, 0, "x"}, document.Selection{1, 1}, .Programmatic, true)
	testing.expect_value(t, aerr, Error.None)
	testing.expect(t, res.handled && res.revision_changed)
	testing.expect(t, h.eng.revision != rev)
	testing.expect(t, !v.adapter.dragging, "a raw edit cancels the drag")
	testing.expect_value(t, ui.window_capture(&h.scene), ui.NO_ID)
	testing.expect_value(t, document.document_line_text(editor.engine_doc(&h.eng), 0), "xalpha")

	// an invalid raw edit surfaces the engine error and changes nothing
	rev = h.eng.revision
	_, aerr = apply_edit(v, document.Edit{0, 0, "\xff"}, document.Selection{0, 0}, .Programmatic, true)
	testing.expect_value(t, aerr, Error.Engine)
	testing.expect_value(t, v.last_engine, editor.Error.Invalid_Utf8)
	testing.expect_value(t, h.eng.revision, rev)
	// an out-of-range edit is a rejection, not a failure
	res, aerr = apply_edit(v, document.Edit{999, 999, "x"}, document.Selection{0, 0}, .Programmatic, true)
	testing.expect_value(t, aerr, Error.None)
	testing.expect(t, !res.handled && !res.revision_changed)

	testing.expect_value(t, prepare(v, p), Error.None)
	testing.expect(t, geometry_fresh(v, p))
	h.eng.line_numbers = !h.eng.line_numbers
	testing.expect(t, !geometry_fresh(v, p), "line_numbers is part of the frame stamp")
	testing.expect(t, needs_redraw(v, p))
	testing.expect_value(t, prepare(v, p), Error.None)
	testing.expect(t, geometry_fresh(v, p))
}

@(test)
test_tab_expansion_respects_stop_budget :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "\t\t") {return}
	defer harness_destroy(&h)
	v := &h.view
	p := params_for(240, 100, 1)
	v.limits.max_stop_bytes = 3 * size_of(text.Stop)
	testing.expect_value(t, prepare(v, p), Error.Over_Budget)
	testing.expect_value(t, v.usage.stops, 0)
	v.limits.max_stop_bytes = 9 * size_of(text.Stop)
	testing.expect_value(t, prepare(v, p), Error.None)
	testing.expect_value(t, v.usage.stops, v.limits.max_stop_bytes)
}
