#+build darwin
#+test
package metalview

// View behavior on a real engine, scene and Metal device (uploads need one), without
// presenting anything. GPU pixel readback lives in gpu_test.odin.
// Run: odin test odin/metalview -out:"$(raven home --create)/metalview-test"

import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import "../document"
import "../editor"
import "../heightmap"
import text "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"

@(private = "file")
prep :: proc(t: ^testing.T, h: ^Harness, lw, lh: f64, scale := 1) -> (Prepare_Params, bool) {
	p := params_for(lw, lh, scale)
	err := prepare(&h.view, p)
	ok := testing.expectf(t, err == .None, "prepare: %v (text %v, scene %v)", err, h.view.last_text, h.view.last_scene)
	return p, ok
}

// Window point of a source offset in a committed row, from the retained line.
@(private = "file")
point_at :: proc(h: ^Harness, row: uint, byte_off: uint) -> ui.Point {
	src := document.document_line_text(editor.engine_doc(&h.eng), row)
	x, _ := shaper_measure(&h.view.ctx, row, src, byte_off)
	top, bh := row_band(&h.eng.hm, h.view.content.top, h.eng.scroll_top, row)
	return ui.Point{h.view.content.left + x, top + bh / 2}
}

@(private = "file")
line_start :: proc(h: ^Harness, row: uint) -> uint {
	return document.document_line_range(editor.engine_doc(&h.eng), row).from
}

@(test)
test_prepare_rows_match_engine :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "alpha\nbeta\n\ngamma\n") {return}
	defer harness_destroy(&h)
	p, ok := prep(t, &h, 240, 100)
	if !ok {return}
	from, to := heightmap.visible_range(&h.eng.hm, h.eng.scroll_top, 100)
	testing.expect_value(t, resident_rows(&h.view), Window{from, to})
	testing.expect_value(t, window_count(resident_rows(&h.view)), uint(5))
	want := [?]string{"alpha", "beta", "", "gamma", ""}
	for w, r in want {
		line := row_line(&h.view, uint(r))
		if !testing.expectf(t, line != nil && line.ready, "row %v resident", r) {continue}
		testing.expect_value(t, line.text, w)
		if len(w) == 0 {
			testing.expect_value(t, line.metrics.advance, 0.0)
			testing.expect_value(t, len(text.line_stops(line)), 1) // a real entry with one zero stop
		}
	}
	testing.expect_value(t, row_line(&h.view, 9), nil)
	testing.expect_value(t, h.view.stats.shaped, 5)
	testing.expect_value(t, h.view.stats.label_shaped, 5)
	testing.expect(t, geometry_fresh(&h.view, p))
	testing.expect(t, needs_redraw(&h.view, p), "a new frame is presentation damage")
	// scroll never exceeds the clamped maximum and the engine height is published
	testing.expect_value(t, h.eng.viewport_height, f32(100))
}

@(test)
test_callbacks_equal_direct_line_queries :: proc(t: ^testing.T) {
	zwj := "\U0001F468‍\U0001F469‍\U0001F467"
	src_doc := strings.concatenate({"Hello  \n猫😀\t犬\tX\né ", zwj, " end\nab\r\n\n\nlast"}, context.temp_allocator)
	h: Harness
	if !harness_init(t, &h, src_doc) {return}
	defer harness_destroy(&h)
	if _, ok := prep(t, &h, 400, 400); !ok {return}
	testing.expect_value(t, window_count(resident_rows(&h.view)), uint(7))
	ctx := &h.view.ctx
	for r in uint(0) ..< 7 {
		e := row_entry(&h.view, r)
		if !testing.expectf(t, e != nil, "row %v", r) {continue}
		src := document.document_line_text(editor.engine_doc(&h.eng), r)
		has_tab := strings.contains(src, "\t")
		for off in 0 ..= len(src) {
			if !is_scalar_boundary(src, off) {
				continue
			}
			x, ok := shaper_measure(ctx, r, src, uint(off))
			c, err := text.caret_at(&e.line, display_of_source(&e.dmap, off))
			testing.expect(t, ok && err == .None)
			testing.expectf(t, x == f32(c.x), "measure row %v off %v: %v vs %v", r, off, x, c.x)
		}
		for s in text.line_stops(&e.line) {
			off, ok := shaper_hit(ctx, r, src, f32(s.primary))
			if !testing.expectf(t, ok && is_scalar_boundary(src, int(off)), "hit row %v x %v", r, s.primary) {continue}
			x, mok := shaper_measure(ctx, r, src, off)
			testing.expect(t, mok)
			if has_tab {
				testing.expect(t, f64(x) <= s.primary + 0.01) // a tab stop floors to the tab start
			} else {
				testing.expectf(t, close_to(f64(x), s.primary, 0.01), "visual equality row %v: %v vs %v", r, x, s.primary)
			}
		}
		// beyond both ends the hit is the visual extreme, never out of range
		far, fok := shaper_hit(ctx, r, src, 1.0e6)
		testing.expect(t, fok && int(far) <= len(src) && is_scalar_boundary(src, int(far)))
		near, nok := shaper_hit(ctx, r, src, -1.0e6)
		testing.expect(t, nok && near == 0)
	}
	testing.expect_value(t, ctx.err, Error.None)

	// CRLF: the end of the visible text is before the omitted CR
	crlf := document.document_line_text(editor.engine_doc(&h.eng), 3)
	testing.expect_value(t, crlf, "ab\r")
	end, _ := shaper_hit(ctx, 3, crlf, 1.0e6)
	testing.expect_value(t, end, uint(2))
	// empty and trailing lines
	z, zok := shaper_hit(ctx, 4, "", 50)
	testing.expect(t, zok && z == 0)
	zx, zmok := shaper_measure(ctx, 4, "", 0)
	testing.expect(t, zmok && zx == 0)
	// the tab row: source byte 8 sits after the first tab (display 9)
	tabs := document.document_line_text(editor.engine_doc(&h.eng), 1)
	te := row_entry(&h.view, 1)
	x8, _ := shaper_measure(ctx, 1, tabs, 8)
	c9, _ := text.caret_at(&te.line, 9)
	testing.expect_value(t, x8, f32(c9.x))

	// A row from another table position or with different bytes is refused and latched.
	_, bad := shaper_measure(ctx, 0, "different", 0)
	testing.expect(t, !bad)
	testing.expect_value(t, ctx.err, Error.Callback)
	ctx.err = .None
	_, bad = shaper_hit(ctx, 99, "", 0)
	testing.expect(t, !bad)
	_, bad = shaper_measure(ctx, 0, "Hello  ", 99) // offset past the row
	testing.expect(t, !bad)
	ctx.err = .None
}

@(test)
test_cache_reuse_scroll_scale_style_selection :: proc(t: ^testing.T) {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 200 {
		strings.write_string(&sb, "line ")
		strings.write_int(&sb, i)
		strings.write_byte(&sb, '\n')
	}
	h: Harness
	if !harness_init(t, &h, strings.to_string(sb)) {return}
	defer harness_destroy(&h)
	p, ok := prep(t, &h, 240, 100)
	if !ok {return}
	old := resident_rows(&h.view)
	n0 := int(window_count(old))
	testing.expect_value(t, h.view.stats.shaped, n0)

	// pure scroll by two rows: the intersection is reused, only entering rows are shaped
	editor.engine_scroll_to(&h.eng, 40)
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	next := resident_rows(&h.view)
	overlap := 0
	for r in next.first ..< next.to {
		if _, in_old := window_lookup(old, r); in_old {
			overlap += 1
		}
	}
	testing.expect(t, overlap > 0 && overlap < n0)
	testing.expect_value(t, h.view.stats.reused, overlap)
	testing.expect_value(t, h.view.stats.shaped, n0 + (int(window_count(next)) - overlap))
	testing.expect_value(t, h.view.stats.evicted, n0 - overlap)
	for r in next.first ..< next.to {
		e := row_entry(&h.view, r)
		testing.expect(t, e != nil && e.row == r)
	}

	// jump to a disjoint window: nothing is reused
	before := h.view.stats
	editor.engine_scroll_to(&h.eng, 2000)
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	testing.expect_value(t, h.view.stats.reused, before.reused)

	// selection moves reshape nothing and upload nothing
	before = h.view.stats
	_, _ = set_selection(&h.view, document.Selection{0, 4})
	editor.engine_scroll_to(&h.eng, h.eng.scroll_top)
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	testing.expect_value(t, h.view.stats.shaped, before.shaped)
	testing.expect_value(t, h.view.stats.uploaded, before.uploaded)

	// a scale change at identical logical size re-rasterizes but reshapes nothing
	before = h.view.stats
	p2 := params_for(240, 100, 2)
	testing.expect(t, !geometry_fresh(&h.view, p2))
	testing.expect(t, needs_redraw(&h.view, p2))
	if !testing.expect_value(t, prepare(&h.view, p2), Error.None) {return}
	cnt := int(window_count(resident_rows(&h.view)))
	testing.expect_value(t, h.view.stats.shaped, before.shaped)
	testing.expect_value(t, h.view.stats.uploaded, before.uploaded + cnt)
	testing.expect_value(t, h.view.stats.reused, before.reused + cnt)
	for r in resident_rows(&h.view).first ..< resident_rows(&h.view).to {
		e := row_entry(&h.view, r)
		testing.expect_value(t, e.raster.scale, [2]f64{2, 2})
	}

	// a color change replaces only sprites
	before = h.view.stats
	st := style_default()
	st.text = {0.8, 0, 0, 1}
	testing.expect_value(t, set_style(&h.view, st), Error.None)
	if !testing.expect_value(t, prepare(&h.view, p2), Error.None) {return}
	testing.expect_value(t, h.view.stats.shaped, before.shaped)
	testing.expect_value(t, h.view.stats.uploaded, before.uploaded + cnt)

	// an edit changes the revision: the whole window is rebuilt
	before = h.view.stats
	_, ierr := insert_text(&h.view, "Q")
	testing.expect_value(t, ierr, Error.None)
	if !testing.expect_value(t, prepare(&h.view, p2), Error.None) {return}
	testing.expect_value(t, h.view.stats.shaped, before.shaped + int(window_count(resident_rows(&h.view))))
	testing.expect_value(t, h.view.stats.reused, before.reused)
}

@(test)
test_residency_is_bounded_over_large_document :: proc(t: ^testing.T) {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 5000 {
		strings.write_string(&sb, "row ")
		strings.write_int(&sb, i)
		strings.write_byte(&sb, '\n')
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	h: Harness
	if !harness_init(t, &h, strings.to_string(sb), {}, mem.tracking_allocator(&track)) {return}
	p, ok := prep(t, &h, 240, 100)
	if !ok {
		harness_destroy(&h)
		return
	}
	peak := 0
	for step in 0 ..< 80 {
		editor.engine_scroll_to(&h.eng, f32(step * 131 % 99000))
		if prepare(&h.view, p) != .None {
			break
		}
		peak = max(peak, len(h.view.rows))
		testing.expect(t, len(h.view.rows) == int(window_count(resident_rows(&h.view))))
		testing.expect(t, usage_fits(h.view.usage, h.view.limits))
	}
	testing.expect(t, peak <= 6 && peak > 0, "residency stays at the visible window")
	// every shaped row is either resident or was evicted
	testing.expect_value(t, h.view.stats.shaped, h.view.stats.evicted + len(h.view.rows))
	live := len(track.allocation_map)
	testing.expect(t, live < 600, "allocation count is independent of document length")
	harness_destroy(&h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_budgets_reject_before_work :: proc(t: ^testing.T) {
	lim := limits_default()
	lim.max_rows = 3
	h: Harness
	if !harness_init(t, &h, "a\nb\nc\nd\ne\nf\ng\n", lim) {return}
	testing.expect_value(t, prepare(&h.view, params_for(240, 100, 1)), Error.Over_Budget)
	testing.expect_value(t, h.view.stats.shaped, 0) // refused before iterating the range
	testing.expect(t, !h.view.committed)
	harness_destroy(&h)

	// a tiny sprite budget: the oversized bitmap is released and reported precisely
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	lim = limits_default()
	lim.max_sprite_bytes = 16
	if !harness_init(t, &h, "wide line of text\nsecond", lim, mem.tracking_allocator(&track)) {return}
	testing.expect_value(t, prepare(&h.view, params_for(240, 100, 1)), Error.Line_Too_Large)
	testing.expect(t, !h.view.committed)
	testing.expect_value(t, len(h.view.fresh), 0)
	testing.expect_value(t, len(h.view.rows), 0)
	harness_destroy(&h)
	testing.expect_value(t, len(track.allocation_map), 0)

	// a tiny source/display budget fails on the preflight, before shaping
	lim = limits_default()
	lim.max_display_bytes = 8
	if !harness_init(t, &h, "a line longer than eight bytes", lim) {return}
	testing.expect_value(t, prepare(&h.view, params_for(240, 100, 1)), Error.Over_Budget)
	testing.expect_value(t, h.view.stats.shaped, 0)
	harness_destroy(&h)
}

@(test)
test_failed_prepare_keeps_committed_frame_and_rejects_stale_hits :: proc(t: ^testing.T) {
	lim := limits_default()
	lim.max_rows = 8
	sb := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< 30 {
		strings.write_string(&sb, "text\n")
	}
	h: Harness
	if !harness_init(t, &h, strings.to_string(sb), lim) {return}
	defer harness_destroy(&h)
	p, ok := prep(t, &h, 240, 100)
	if !ok {return}
	win := resident_rows(&h.view)
	first := row_entry(&h.view, 0)
	cmds := len(ui.window_commands(&h.scene))

	big := params_for(240, 400, 1) // 20 candidate rows: over the budget
	testing.expect_value(t, prepare(&h.view, big), Error.Over_Budget)
	testing.expect_value(t, resident_rows(&h.view), win)
	testing.expect(t, row_entry(&h.view, 0) == first, "prior rows survive")
	testing.expect_value(t, len(ui.window_commands(&h.scene)), cmds)
	testing.expect(t, !h.scene.building, "no builder left open")
	testing.expect(t, !geometry_fresh(&h.view, big), "the old frame no longer matches the requested geometry")
	testing.expect(t, needs_redraw(&h.view, big))

	// input is refused rather than hit-tested against the stale table
	sel := h.eng.selection
	_, derr := pointer_down(&h.view, ui.Point{60, 10}, false)
	testing.expect_value(t, derr, Error.Over_Budget)
	testing.expect_value(t, h.eng.selection, sel)
	testing.expect(t, !h.view.adapter.dragging)

	// and recovers on the next good prepare
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, geometry_fresh(&h.view, p))
}

@(test)
test_invalid_and_suspended_targets :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "hello\nworld") {return}
	defer harness_destroy(&h)
	nan := math.nan_f64()
	bad := params_for(240, 100, 1)
	bad.logical.x = nan
	testing.expect_value(t, prepare(&h.view, bad), Error.Bad_Input)
	bad = params_for(240, 100, 1)
	bad.logical.y = -1
	testing.expect_value(t, prepare(&h.view, bad), Error.Bad_Input)
	bad = params_for(10, 10, 1)
	bad.pixels = {1000, 1000} // scale 100 > 64
	testing.expect_value(t, prepare(&h.view, bad), Error.Bad_Input)
	bad = params_for(240, 100, 1)
	bad.viewport.width = f32(nan)
	testing.expect_value(t, prepare(&h.view, bad), Error.Bad_Input)
	bad = params_for(240, 100, 1)
	bad.bounds.left = math.inf_f32(1)
	testing.expect_value(t, prepare(&h.view, bad), Error.Bad_Input)
	testing.expect(t, !h.view.committed)

	// press, then a zero-size target: capture is cancelled and the view suspends
	p := params_for(240, 100, 1)
	if prepare(&h.view, p) != .None {return}
	_, derr := pointer_down(&h.view, ui.Point{60, 10}, false)
	testing.expect_value(t, derr, Error.None)
	testing.expect(t, h.view.adapter.dragging)
	zero := params_for(240, 100, 1)
	zero.pixels = {0, 0}
	testing.expect_value(t, prepare(&h.view, zero), Error.Suspended)
	testing.expect(t, h.view.suspended && !h.view.adapter.dragging)
	testing.expect_value(t, ui.window_capture(&h.scene), ui.NO_ID)
	testing.expect(t, needs_redraw(&h.view, p))
	_, derr = pointer_down(&h.view, ui.Point{60, 10}, false)
	testing.expect_value(t, derr, Error.Suspended) // input is rejected while suspended
	testing.expect(t, !h.view.adapter.dragging)
	// a viewport that misses the target entirely suspends too
	away := params_for(240, 100, 1)
	away.viewport = ui.Rect{1000, 1000, 10, 10}
	testing.expect_value(t, prepare(&h.view, away), Error.Suspended)
	// retry on resize
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, !h.view.suspended)
}

@(test)
test_drag_select_shift_cancel_blur :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "alpha\nbeta\ngamma\n") {return}
	defer harness_destroy(&h)
	if _, ok := prep(t, &h, 240, 100); !ok {return}
	v := &h.view
	eng := &h.eng

	// press at a measured x in offset content (content starts after the 40pt gutter)
	testing.expect_value(t, v.content.left, f32(40))
	res, err := pointer_down(v, point_at(&h, 1, 2), false)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, res.handled && res.selection_changed && !res.revision_changed)
	testing.expect(t, v.adapter.focused && v.adapter.dragging)
	testing.expect_value(t, eng.selection, document.Selection{line_start(&h, 1) + 2, line_start(&h, 1) + 2})
	anchor := line_start(&h, 1) + 2

	// drag backward across a row, then far outside both corners
	_, err = pointer_move(v, ui.Point{41, 10})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, eng.selection, document.Selection{anchor, 0}) // directed: head before anchor
	_, _ = pointer_move(v, ui.Point{-500, -500})
	testing.expect_value(t, eng.selection, document.Selection{anchor, 0})
	_, _ = pointer_move(v, ui.Point{5000, 5000})
	testing.expect_value(t, eng.selection.anchor, anchor)
	testing.expect_value(t, eng.selection.head, document.document_len(editor.engine_doc(eng)))
	res, _ = pointer_up(v, point_at(&h, 2, 1))
	testing.expect_value(t, eng.selection, document.Selection{anchor, line_start(&h, 2) + 1})
	testing.expect(t, res.handled && !v.adapter.dragging)
	testing.expect_value(t, ui.window_capture(&h.scene), ui.NO_ID)

	// Shift keeps the directed anchor and replaces only the head
	_, err = pointer_down(v, point_at(&h, 0, 3), true)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, eng.selection, document.Selection{anchor, 3})
	testing.expect_value(t, v.adapter.anchor, anchor)
	testing.expect(t, v.adapter.dragging)
	// a duplicate press while captured is ignored and cannot overwrite the anchor
	_, _ = pointer_down(v, point_at(&h, 2, 1), true)
	testing.expect_value(t, eng.selection, document.Selection{anchor, 3})
	testing.expect_value(t, v.adapter.anchor, anchor)
	_, _ = pointer_move(v, point_at(&h, 2, 4))
	testing.expect_value(t, eng.selection, document.Selection{anchor, line_start(&h, 2) + 4})
	_, _ = pointer_up(v, point_at(&h, 2, 4))

	// cancel ends capture without blurring; later moves change nothing
	_, _ = pointer_down(v, point_at(&h, 0, 1), false)
	testing.expect(t, v.adapter.dragging)
	pc := pointer_cancel(v)
	testing.expect(t, pc.handled && !v.adapter.dragging && v.adapter.focused)
	sel := eng.selection
	_, _ = pointer_move(v, point_at(&h, 2, 2))
	testing.expect_value(t, eng.selection, sel)

	// a press in the gutter misses the editor and blurs it (documented contract)
	res, _ = pointer_down(v, ui.Point{10, 30}, false)
	testing.expect(t, !res.handled)
	testing.expect(t, !v.adapter.focused && ui.window_focus(&h.scene) == ui.NO_ID)

	// refocus, then deactivation cancels capture and blurs
	_, _ = pointer_down(v, point_at(&h, 1, 1), false)
	testing.expect(t, v.adapter.focused && v.adapter.dragging)
	d := deactivate(v)
	testing.expect(t, d.handled && !v.adapter.focused && !v.adapter.dragging)
	testing.expect_value(t, ui.window_capture(&h.scene), ui.NO_ID)
	_, _ = pointer_down(v, point_at(&h, 1, 1), false)
	testing.expect(t, !v.adapter.dragging, "input is suppressed until activate")
	activate(v)

	// a revision change cancels capture before further drag delivery
	_, _ = pointer_down(v, point_at(&h, 1, 1), false)
	testing.expect(t, v.adapter.dragging)
	_, ierr := insert_text(v, "Q")
	testing.expect_value(t, ierr, Error.None)
	testing.expect(t, !v.adapter.dragging)
	sel = eng.selection
	_, _ = pointer_move(v, ui.Point{50, 50})
	testing.expect_value(t, eng.selection, sel)

	// read-only engines still select
	editor.engine_set_read_only(eng, true)
	_, perr := prep(t, &h, 240, 100)
	_ = perr
	_, err = pointer_down(v, point_at(&h, 0, 2), false)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, eng.selection.head, uint(2))
	_, _ = pointer_up(v, point_at(&h, 0, 2))
}

@(test)
test_mutations_history_and_scroll_shrink :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "one\ntwo\nthree\nfour\n") {return}
	defer harness_destroy(&h)
	p, ok := prep(t, &h, 240, 100)
	if !ok {return}
	v := &h.view
	eng := &h.eng
	check_rows :: proc(t: ^testing.T, h: ^Harness, p: Prepare_Params) {
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
		doc := editor.engine_doc(&h.eng)
		lines := document.document_line_count(doc)
		win := resident_rows(&h.view)
		from, to := heightmap.visible_range(&h.eng.hm, h.eng.scroll_top, 100)
		testing.expect_value(t, win, Window{from, to})
		testing.expect(t, win.to <= lines)
		for r in win.first ..< win.to {
			line := row_line(&h.view, r)
			if testing.expectf(t, line != nil, "row %v", r) {
				// display text differs only for tabs and breaks; these fixtures have none
				testing.expect_value(t, line.text, document.document_line_text(doc, r))
			}
		}
	}

	// multiline insert over a selection
	_, _ = set_selection(v, document.Selection{2, 9})
	res, err := insert_text(v, "X\nY\nZ")
	testing.expect_value(t, err, Error.None)
	testing.expect(t, res.handled && res.revision_changed && res.selection_changed)
	testing.expect(t, !geometry_fresh(v, p), "an edit makes committed geometry stale")
	testing.expect(t, needs_redraw(v, p))
	rev := eng.revision
	// the callbacks refuse a row whose bytes the engine has changed
	live_src := document.document_line_text(editor.engine_doc(eng), 0)
	testing.expect_value(t, live_src, "onX")
	_, stale := shaper_measure(&v.ctx, 0, live_src, 0)
	testing.expect(t, !stale)
	v.ctx.err = .None
	check_rows(t, &h, p)
	text_after := strings.clone(document.document_text(editor.engine_doc(eng)), context.temp_allocator)
	testing.expect_value(t, text_after, "onX\nY\nZhree\nfour\n")
	testing.expect_value(t, document.document_line_count(editor.engine_doc(eng)), uint(5))

	// delete backward through a newline
	_, _ = set_selection(v, document.Selection{line_start(&h, 1), line_start(&h, 1)})
	res, err = delete_backward(v)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, res.handled && res.revision_changed)
	check_rows(t, &h, p)
	after_delete := strings.clone(document.document_text(editor.engine_doc(eng)), context.temp_allocator)

	// undo restores text and the selection endpoints from the live engine
	res, err = undo(v)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, res.handled && res.revision_changed)
	check_rows(t, &h, p)
	testing.expect(t, document.document_text(editor.engine_doc(eng)) != after_delete)
	res, err = redo(v)
	testing.expect(t, res.handled && res.revision_changed)
	check_rows(t, &h, p)
	testing.expect_value(t, strings.clone(document.document_text(editor.engine_doc(eng)), context.temp_allocator), after_delete)
	_ = rev

	// load: a row whose bytes changed misses the cache, an identical row is reused
	before := v.stats
	same_len := strings.clone(document.document_text(editor.engine_doc(eng)), context.temp_allocator)
	swapped := make([]byte, len(same_len), context.temp_allocator)
	for i in 0 ..< len(same_len) {
		c := same_len[i]
		swapped[i] = c + 1 if c >= 'a' && c < 'z' else c
	}
	r0 := eng.revision
	res, err = load(v, string(swapped))
	testing.expect_value(t, err, Error.None)
	testing.expect(t, res.revision_changed && eng.revision != r0)
	check_rows(t, &h, p)
	old_lines := strings.split(same_len, "\n", context.temp_allocator)
	new_lines := strings.split(string(swapped), "\n", context.temp_allocator)
	same_rows, changed_rows := 0, 0
	for r in resident_rows(v).first ..< resident_rows(v).to {
		if old_lines[r] == new_lines[r] {
			same_rows += 1
		} else {
			changed_rows += 1
		}
	}
	testing.expect(t, changed_rows > 0 && same_rows > 0, "the load changes some rows and keeps others")
	testing.expect_value(t, v.stats.shaped - before.shaped, changed_rows)
	testing.expect_value(t, v.stats.reused - before.reused, same_rows)

	// a read-only edit is rejected: no revision change, nothing handled
	editor.engine_set_read_only(eng, true)
	r1 := eng.revision
	res, err = insert_text(v, "nope")
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !res.handled && !res.revision_changed)
	testing.expect_value(t, eng.revision, r1)
	editor.engine_set_read_only(eng, false)
}

@(test)
test_shrink_near_max_scroll_refreshes_before_hit :: proc(t: ^testing.T) {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 60 {
		strings.write_string(&sb, "line ")
		strings.write_int(&sb, i)
		strings.write_byte(&sb, '\n')
	}
	h: Harness
	if !harness_init(t, &h, strings.to_string(sb)) {return}
	defer harness_destroy(&h)
	p, ok := prep(t, &h, 240, 100)
	if !ok {return}
	editor.engine_scroll_to(&h.eng, 1.0e9) // clamps to the maximum
	testing.expect(t, h.eng.scroll_top > 1000)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	// shrink the document to three lines while the scroll is near the maximum
	_, _ = select_all(&h.view)
	_, err := insert_text(&h.view, "a\nb\nc")
	testing.expect_value(t, err, Error.None)
	// a press refreshes geometry first, then hits live rows
	_, perr := pointer_down(&h.view, ui.Point{h.view.content.left + 0.25, 10}, false)
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, h.eng.scroll_top, f32(0))
	testing.expect_value(t, resident_rows(&h.view), Window{0, 3})
	testing.expect_value(t, h.eng.selection.head, uint(0))
	_, _ = pointer_up(&h.view, ui.Point{h.view.content.left + 0.25, 10})
}

@(test)
test_font_change_without_edit :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "alpha\nbeta\ngamma") {return}
	defer harness_destroy(&h)
	p, ok := prep(t, &h, 300, 200)
	if !ok {return}
	v := &h.view
	h13 := row_line(v, 0).metrics.height
	rev := h.eng.revision
	shaped := v.stats.shaped
	testing.expect_value(t, view_font_size(v), 13.5)
	hm_rev := heightmap.revision(&h.eng.hm)

	// invalid fonts change nothing
	big_family := strings.repeat("x", text.MAX_FAMILY_BYTES + 1, context.temp_allocator)
	testing.expect_value(t, set_font(v, "", 0), Error.Bad_Input)
	testing.expect_value(t, set_font(v, "", math.nan_f64()), Error.Bad_Input)
	testing.expect_value(t, set_font(v, "", text.MAX_FONT_SIZE + 1), Error.Bad_Input)
	testing.expect_value(t, set_font(v, "\xff", 12), Error.Bad_Input)
	testing.expect_value(t, set_font(v, big_family, 12), Error.Bad_Input)
	testing.expect_value(t, set_font(v, "", 12, -3), Error.Bad_Input)
	testing.expect_value(t, view_font_size(v), 13.5)
	testing.expect(t, geometry_fresh(v, p) && v.font_gen == 0)

	// same values are a no-op
	testing.expect_value(t, set_font(v, "", 13.5), Error.None)
	testing.expect_value(t, v.font_gen, u64(0))

	testing.expect_value(t, set_font(v, "", 26, 40), Error.None)
	testing.expect_value(t, h.eng.revision, rev) // no edit
	testing.expect_value(t, heightmap.line_height(&h.eng.hm), f32(40))
	testing.expect(t, heightmap.revision(&h.eng.hm) != hm_rev)
	testing.expect(t, !geometry_fresh(v, p) && needs_redraw(v, p))
	if !testing.expect_value(t, prepare(v, p), Error.None) {return}
	testing.expect_value(t, v.stats.shaped, shaped + 3) // new key: every row misses
	testing.expect(t, row_line(v, 0).metrics.height > h13)
	testing.expect_value(t, row_line(v, 0).size, 26.0)
	// bands follow the new line height
	top1, bh := row_band(&h.eng.hm, v.content.top, h.eng.scroll_top, 1)
	testing.expect_value(t, top1, f32(40))
	testing.expect_value(t, bh, f32(40))
}

@(test)
test_empty_trailing_lines_and_eof :: proc(t: ^testing.T) {
	cases := [?]struct {
		src:   string,
		lines: uint,
	}{{"", 1}, {"\n", 2}, {"a\n\nb\n", 4}, {"\n\n", 3}, {"no newline", 1}}
	for c in cases {
		h: Harness
		if !harness_init(t, &h, c.src) {return}
		if _, ok := prep(t, &h, 240, 400); !ok {
			harness_destroy(&h)
			return
		}
		testing.expect_value(t, window_count(resident_rows(&h.view)), c.lines)
		for r in uint(0) ..< c.lines {
			e := row_entry(&h.view, r)
			if !testing.expectf(t, e != nil && e.line.ready, "%q row %v", c.src, r) {continue}
			src := document.document_line_text(editor.engine_doc(&h.eng), r)
			x, ok := shaper_measure(&h.view.ctx, r, src, 0)
			testing.expect(t, ok && x == 0)
			off, hok := shaper_hit(&h.view.ctx, r, src, 0)
			testing.expect(t, hok && off == 0)
			if len(src) == 0 {
				testing.expect_value(t, e.line.metrics.advance, 0.0)
			}
		}
		// the final row can be pressed (EOF)
		last := c.lines - 1
		_, err := pointer_down(&h.view, point_at(&h, last, 0), false)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, h.eng.selection.head, line_start(&h, last))
		_, _ = pointer_up(&h.view, point_at(&h, last, 0))
		harness_destroy(&h)
	}
}

@(test)
test_offset_bounds_clip_baseline_and_wheel :: proc(t: ^testing.T) {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 30 {
		strings.write_string(&sb, "row ")
		strings.write_int(&sb, i)
		strings.write_byte(&sb, '\n')
	}
	h: Harness
	if !harness_init(t, &h, strings.to_string(sb)) {return}
	defer harness_destroy(&h)
	p := Prepare_Params {
		logical  = {260, 200},
		pixels   = {260, 200},
		viewport = ui.Rect{0, 0, 230, 60},
		bounds   = ui.Rect{30, 20, 200, 80},
	}
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	v := &h.view
	testing.expect_value(t, v.content, ui.Rect{70, 20, 160, 80})
	testing.expect_value(t, v.gutter, ui.Rect{30, 20, 40, 80})
	testing.expect_value(t, v.root, ui.Rect{0, 0, 230, 60})
	// rows 0 and 1 intersect the root; row 2 starts at y=60 and is skipped (zero area)
	testing.expect_value(t, len(v.draws), 4)
	for d in v.draws {
		testing.expect(t, d.clip.y >= 20 && d.clip.y + d.clip.height <= 60, "clipped to content and root")
		testing.expect(t, d.clip.x >= 30 && d.clip.x + d.clip.width <= 230)
	}
	testing.expect_value(t, v.draws[0].baseline.x, 70.0) // origin is C.left, never the clip
	e0 := row_entry(v, 0)
	testing.expect_value(t, v.draws[0].baseline.y, text.baseline_y(e0.line.metrics, 20, 20))
	// the label is right aligned with a 5pt inset inside the gutter
	adv := e0.label.line.metrics.advance
	testing.expect_value(t, v.draws[1].baseline.x, max(30.0, 70.0 - 5.0 - adv))

	// press at a measured x: the adapter subtracts C.left exactly once
	res, err := pointer_down(v, point_at(&h, 1, 2), false)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, res.handled)
	testing.expect_value(t, h.eng.selection.head, line_start(&h, 1) + 2)
	_, _ = pointer_up(v, point_at(&h, 1, 2))
	// the gutter is outside the target
	res, _ = pointer_down(v, ui.Point{40, 30}, false)
	testing.expect(t, !res.handled)

	// partial first row at a fractional scroll: band above the content is clipped,
	// the baseline keeps the unclipped position
	editor.engine_scroll_to(&h.eng, 10)
	testing.expect_value(t, prepare(v, p), Error.None)
	testing.expect_value(t, h.eng.scroll_top, f32(10))
	testing.expect_value(t, v.draws[0].baseline.y, text.baseline_y(e0.line.metrics, 10, 20))
	testing.expect_value(t, v.draws[0].clip.y, 20.0)
	testing.expect_value(t, v.draws[0].clip.height, 10.0)

	// wheel: GPUI y is negated exactly once; lines are scaled by the line height once
	before := h.eng.scroll_top
	testing.expect(t, wheel(v, ui.Point{100, 30}, -15))
	testing.expect_value(t, h.eng.scroll_top, before + 15)
	testing.expect(t, wheel(v, ui.Point{100, 30}, -2, .Lines))
	testing.expect_value(t, h.eng.scroll_top, before + 15 + 40)
	testing.expect(t, wheel(v, ui.Point{100, 30}, 1000)) // upward past the top clamps
	testing.expect_value(t, h.eng.scroll_top, f32(0))
	testing.expect(t, !wheel(v, ui.Point{250, 190}, -10), "outside the target")
	testing.expect(t, needs_redraw(v, p), "scrolled geometry is stale")
}

@(test)
test_callback_error_aborts_build_and_closed_scene :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "alpha\nbeta\ngamma") {return}
	defer harness_destroy(&h)
	p := params_for(240, 100, 1)
	_, _ = select_all(&h.view)
	h.view.hooks.fail_measure_at = 1
	testing.expect_value(t, prepare(&h.view, p), Error.Callback)
	testing.expect(t, !h.view.committed)
	testing.expect(t, !h.scene.building, "the started builder was aborted")
	testing.expect(t, !h.view.adapter.staged.valid, "staged adapter data discarded")
	testing.expect_value(t, len(ui.window_commands(&h.scene)), 0)
	testing.expect_value(t, len(h.view.fresh), 0)
	testing.expect(t, h.view.stats.rollbacks >= 1)

	h.view.hooks.fail_measure_at = 0
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	rows := len(h.view.rows)
	first := row_entry(&h.view, 0)
	cmds := len(ui.window_commands(&h.scene))

	// a later failure leaves the committed scene and table intact
	_, _ = set_selection(&h.view, document.Selection{1, 7})
	h.view.hooks.fail_measure_at = 2
	testing.expect_value(t, prepare(&h.view, p), Error.Callback)
	testing.expect(t, row_entry(&h.view, 0) == first && len(h.view.rows) == rows)
	testing.expect_value(t, len(ui.window_commands(&h.scene)), cmds)
	h.view.hooks.fail_measure_at = 0

	// a closed scene is reported and nothing is published
	ui.window_close(&h.scene)
	testing.expect_value(t, prepare(&h.view, p), Error.Scene)
	testing.expect_value(t, h.view.last_scene, ui.Frame_Error.Not_Initialized)
	testing.expect(t, row_entry(&h.view, 0) == first)
}

@(test)
test_allocation_failures_roll_back_cleanly :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	f := Failing {
		inner     = mem.tracking_allocator(&track),
		countdown = -1,
	}
	h: Harness
	if !harness_init(t, &h, "one\ntwo\n\tthree\nfour", {}, failing_allocator(&f)) {return}
	p := params_for(240, 100, 1)
	failed := 0
	for k in 0 ..< 120 {
		f.countdown = k
		pre_committed := h.view.committed
		pre_win := resident_rows(&h.view)
		pre_first := row_entry(&h.view, 0)
		err := prepare(&h.view, p)
		f.countdown = -1
		if err != .None {
			failed += 1
			testing.expectf(t, err == .Allocation || (err == .Text && h.view.last_text == .Allocation), "k=%v: %v", k, err)
			testing.expect_value(t, len(h.view.fresh), 0)
			testing.expect(t, !h.scene.building)
			if pre_committed {
				testing.expect_value(t, resident_rows(&h.view), pre_win)
				testing.expect(t, row_entry(&h.view, 0) == pre_first)
			}
		}
		// a retry always succeeds, and an edit forces the next rebuild from scratch
		testing.expect_value(t, prepare(&h.view, p), Error.None)
		_, _ = insert_text(&h.view, "x")
	}
	testing.expect(t, failed > 5, "the sweep exercised allocation failure paths")
	harness_destroy(&h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
