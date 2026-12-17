#+test
#+build darwin
package catalog_view

// Regression tests for the Retry 9 and Retry 10 fixes. Same headless cache, real registry and
// real worker as view_test.odin. No GPU evidence is produced here.

import "base:intrinsics"
import "core:testing"
import "core:math"
import grid "../page_catalog"
import page "../page"
import pc "../pdf_cache"
import rd "../pdf_reader"

invalid_dimensions_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	switch pg {
	case 0: return page.Page_Meta{width = 0, height = 800}, true
	case 1: return page.Page_Meta{width = 600, height = 0}, true
	case 2: return page.Page_Meta{width = -1, height = 800}, true
	case 3: return page.Page_Meta{width = 600, height = -1}, true
	}
	return {}, false
}

nonfinite_dimensions_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	switch pg {
	case 0: return page.Page_Meta{width = math.nan_f32(), height = 800}, true
	case 1: return page.Page_Meta{width = 600, height = math.nan_f32()}, true
	case 2: return page.Page_Meta{width = math.inf_f32(1), height = 800}, true
	case 3: return page.Page_Meta{width = 600, height = math.inf_f32(-1)}, true
	}
	return {}, false
}

// Exhaustion must not reuse a geometry frame or partially change its transform.
@(test)
test_layout_frame_exhaustion_is_transactional :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	v := view_of(h)
	v.frame = max(u64) - 1
	v.layout.frame = v.frame
	last_pane := v.pane
	last_pane.x += 1
	testing.expect_value(t, set_viewport(h, last_pane, v.target), Error.None)
	testing.expect_value(t, v.frame, max(u64))
	testing.expect_value(t, v.layout.frame, max(u64))
	testing.expect(t, v.pane == last_pane, "last available frame commits its transform")
	old_pane, old_card, old_layout := v.pane, v.card, v.layout
	testing.expect_value(t, set_card_size(h, old_card + 1), Error.Overflow)
	testing.expect(t, v.card == old_card && v.layout == old_layout, "failed reflow preserves layout")
	pane := old_pane
	pane.x += 1
	testing.expect_value(t, set_viewport(h, pane, v.target), Error.Overflow)
	testing.expect(t, v.pane == old_pane && v.layout == old_layout, "failed origin change preserves transform")
	testing.expect_value(t, set_viewport(h, old_pane, v.target), Error.None)
	testing.expect_value(t, v.frame, max(u64))
}

// Non-finite dimensions must not enter layout arithmetic.
@(test)
test_nonfinite_dimensions_use_fallback_aspect :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 4) {return}
	defer env_destroy(t, &env)
	table := fix_table
	table.page_meta = nonfinite_dimensions_meta
	source := page.Page_Source{state = &env.fx, table = &table}
	o: Owner
	h, err := init(&o, &env.reg, source, DEFAULT_LIMITS, env.alloc)
	if !testing.expect_value(t, err, Error.None) {return}
	defer close(h)
	testing.expect_value(t, set_card_size(h, 120), Error.None)
	testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None)
	s, _ := snapshot(h)
	seen := 0
	for cell in s.cells {
		if cell.page < 4 && cell.ok {
			seen += 1
			testing.expect_value(t, cell.aspect, f64(0.75))
		}
	}
	testing.expect_value(t, seen, 4)
}

// Invalid dimensions are treated like absent metadata, independently per page.
@(test)
test_invalid_dimensions_use_fallback_aspect :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 4) {return}
	defer env_destroy(t, &env)
	table := fix_table
	table.page_meta = invalid_dimensions_meta
	source := page.Page_Source{state = &env.fx, table = &table}
	o: Owner
	h, err := init(&o, &env.reg, source, DEFAULT_LIMITS, env.alloc)
	if !testing.expect_value(t, err, Error.None) {return}
	defer close(h)
	testing.expect_value(t, set_card_size(h, 120), Error.None)
	testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None)
	s, _ := snapshot(h)
	seen := 0
	for cell in s.cells {
		if cell.page < 4 && cell.ok {
			seen += 1
			testing.expect_value(t, cell.aspect, f64(0.75))
		}
	}
	testing.expect_value(t, seen, 4)
}

// Capacity is checked across highlights, and rejection preserves the previous owned data.
@(test)
test_highlight_rectangle_limit_is_transactional :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	limits := DEFAULT_LIMITS
	limits.max_rects = 1
	o: Owner
	h, err := init(&o, &env.reg, env_source(&env), limits, env.alloc)
	if !testing.expect_value(t, err, Error.None) {return}
	defer close(h)
	rects := [1]page.Norm_Rect{}
	hs := [2]page.Page_Highlight{
		{id = 1, rects = rects[:], rgba = {1, 0, 0, 1}},
		{id = 2, rects = rects[:], rgba = {0, 1, 0, 1}},
	}
	testing.expect_value(t, set_highlights(h, hs[:1]), Error.None)
	testing.expect_value(t, set_highlights(h, hs[:]), Error.Capacity)
	v := view_of(h)
	testing.expect_value(t, v.rect_total, 1)
	testing.expect_value(t, len(v.highlights), 1)
	testing.expect_value(t, v.highlights[0].id, u64(1))
}

// An empty source must remain inert through layout, input, and frame ownership.
@(test)
test_empty_document_has_no_focus_hits_or_demand :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 0) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, err := init(&o, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
	if !testing.expect_value(t, err, Error.None) {return}
	defer close(h)
	testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None)
	s, _ := snapshot(h)
	testing.expect(t, !s.has_focus && len(s.cells) == 0, "empty document has no focus or cells")
	r := key(h, .Down, true)
	testing.expect(t, !r.consumed && r.event.kind == .None, "navigation bubbles")
	_, hit_ok, hit_err := hit(h, grid.Point{10, 10})
	testing.expect_value(t, hit_err, Error.None)
	testing.expect(t, !hit_ok, "empty document has no hit")
	id, perr := prepare(h, nil)
	testing.expect_value(t, perr, Error.None)
	s, _ = snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
	testing.expect(t, rd.frame_abort(id), "empty frame remains host-owned")
}

// The final row of [7,12) has only one card. Its missing right-hand slot
// must not alias another page; absent metadata for page 8 uses a 3:4 fit.
@(test)
test_partial_final_row_hit_and_metadata_fallback :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	s, _ := snapshot(h)
	found := false
	for cell in s.cells {
		if cell.page == 8 && cell.ok {
			found = true
			testing.expect_value(t, cell.aspect, f64(0.75))
			testing.expect_value(t, cell.rect.right - cell.rect.left, f64(120))
			testing.expect_value(t, cell.rect.bottom - cell.rect.top, f64(160))
		}
	}
	testing.expect(t, found, "absent metadata page is in the visible window")
	key(h, .Down, true)
	key(h, .Down, true)
	s, _ = snapshot(h)
	testing.expect_value(t, s.focus, u32(11))
	found = false
	for cell in s.cells {
		if cell.page != 11 || !cell.ok {continue}
		found = true
		y := (cell.rect.top + cell.rect.bottom) / 2
		x := (cell.rect.left + cell.rect.right) / 2
		got, hit_ok, err := hit(h, grid.Point{x, y})
		testing.expect_value(t, err, Error.None)
		testing.expect(t, hit_ok && got.page == 11, "last card hits its absolute page")
		_, hole, hole_err := hit(h, grid.Point{x + 128, y})
		testing.expect_value(t, hole_err, Error.None)
		testing.expect(t, !hole, "partial final row has no right-hand card")
	}
	testing.expect(t, found, "last page is visible after navigation")
}

@(test)
test_identical_viewport_keeps_hover_and_clean_frame :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	pointer_move(h, Capture_Id{}, grid.Point{10, 10})
	before, _ := snapshot(h)
	testing.expect(t, before.has_hover, "fixture has a hovered page")
	take_dirty(h)
	testing.expect_value(t, set_viewport(h, before.pane, target_params()), Error.None)
	after, _ := snapshot(h)
	dirty, _ := take_dirty(h)
	testing.expect(t, after.has_hover, "unchanged viewport preserves hover")
	testing.expect_value(t, after.frame, before.frame)
	testing.expect(t, !dirty, "unchanged viewport does not request a repaint")
}

@(test)
test_select_enter_is_inert_and_keeps_the_capture :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	down := pointer_down(h, grid.Point{10, 10})
	testing.expect(t, down.capture.serial != 0, "select press captures")
	r := key(h, .Enter, true)
	testing.expect(t, !r.release_capture && !r.consumed && r.event.kind == .None, "Select Enter is inert")
	s, _ := snapshot(h)
	testing.expect_value(t, s.capture.serial, down.capture.serial)
	up := pointer_up(h, down.capture, grid.Point{10, 10})
	testing.expect(t, up.release_capture, "the capture still completes normally")
}

@(test)
test_browse_enter_retires_a_pending_press :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	down := pointer_down(h, grid.Point{10, 10})
	r := key(h, .Enter, true)
	testing.expect_value(t, r.event.kind, Event_Kind.Page_Activated)
	testing.expect(t, r.release_capture, "Browse Enter retires the press and releases the capture")
	up := pointer_up(h, down.capture, grid.Point{10, 10})
	testing.expect_value(t, up.event.kind, Event_Kind.None)
}

@(test)
test_retired_serial_is_inert_for_move_and_up :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	old := pointer_down(h, grid.Point{10, 10})
	cur := pointer_down(h, grid.Point{20, 20}) // retires the first press, same generation
	testing.expect(t, cur.capture.serial != old.capture.serial, "a new serial")
	before, _ := snapshot(h)
	mv := pointer_move(h, old.capture, grid.Point{60, 80})
	testing.expect(t, !mv.invalidate && !mv.release_capture && !mv.consumed, "a retired serial move is inert")
	up := pointer_up(h, old.capture, grid.Point{60, 80})
	testing.expect(t, !up.invalidate && !up.release_capture && up.event.kind == .None, "a retired serial release is inert")
	after, _ := snapshot(h)
	testing.expect_value(t, after.capture.serial, cur.capture.serial)
	testing.expect_value(t, len(after.samples), len(before.samples))
}

@(test)
test_replace_preserves_the_live_frame_budget :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	ids: [3]rd.Frame_Id
	for i in 0 ..< 3 {
		id, err := prepare(h, nil)
		testing.expect_value(t, err, Error.None)
		ids[i] = id
	}
	nh, rerr := replace(h, env_source(&env))
	testing.expect_value(t, rerr, Error.None)
	s, _ := snapshot(nh)
	testing.expect_value(t, s.live_frames, 3)
	_, perr := prepare(nh, nil)
	testing.expect_value(t, perr, Error.Capacity)
	for id in ids {
		testing.expect(t, rd.frame_abort(id), "host aborts its frame")
	}
	last, perr2 := prepare(nh, nil)
	testing.expect_value(t, perr2, Error.None) // pruned: budget is free again
	testing.expect(t, rd.frame_abort(last), "host aborts the final frame")
	close(nh)
}

@(test)
test_init_rejects_nil_callbacks_and_conflicting_bindings :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	partial := fix_table
	partial.page_meta = nil
	o: Owner
	_, err := init(&o, &env.reg, page.Page_Source{state = &env.fx, table = &partial}, DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, err, Error.Bad_Input)
	partial = fix_table
	partial.text_layer = nil
	_, err = init(&o, &env.reg, page.Page_Source{state = &env.fx, table = &partial}, DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, err, Error.Bad_Input)
	h, herr := init(&o, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, herr, Error.None)
	// The same source id with another state must be rejected, not trap in cache_register.
	other: Fixture
	other.count = 12
	o2: Owner
	_, err = init(&o2, &env.reg, page.Page_Source{state = &other, table = &fix_table}, DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, err, Error.Bad_Input)
	_, rerr := replace(h, page.Page_Source{state = &other, table = &fix_table})
	testing.expect_value(t, rerr, Error.Bad_Input)
	s, serr := snapshot(h)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, s.generation, h.generation) // the old view is untouched
	testing.expect(t, close(h), "close")
}

@(test)
test_extract_rejects_a_foreign_owner_and_a_notified_completion :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o1, o2: Owner
	h1, ok := open_example(t, &env, &o1)
	if !ok {
		return
	}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &o2)
	if !ok2 {
		return
	}
	defer close(h2)
	for h in ([2]Handle{h1, h2}) {
		testing.expect_value(t, set_mode(h, .Select), Error.None)
	}
	down := pointer_down(h1, grid.Point{10, 10})
	pointer_move(h1, down.capture, grid.Point{60, 80})
	up := pointer_up(h1, down.capture, grid.Point{60, 80})
	testing.expect_value(t, up.event.kind, Event_Kind.Lasso_Done)
	_, _, err := extract(h2, up.event, env.alloc)
	testing.expect_value(t, err, Error.Stale) // a different Owner never extracts
	// A registry notification after the event invalidates the borrowed samples.
	rd.registry_deliver(&env.reg, snapshot_token(h1))
	_, _, err = extract(h1, up.event, env.alloc)
	testing.expect_value(t, err, Error.Stale)
	// pointer_leave always expires a pending completion.
	down = pointer_down(h1, grid.Point{10, 10})
	pointer_move(h1, down.capture, grid.Point{60, 80})
	up = pointer_up(h1, down.capture, grid.Point{60, 80})
	testing.expect_value(t, up.event.kind, Event_Kind.Lasso_Done)
	pointer_leave(h1)
	_, _, err = extract(h1, up.event, env.alloc)
	testing.expect_value(t, err, Error.Stale)
}

snapshot_token :: proc(h: Handle) -> rd.Token {
	s, _ := snapshot(h)
	return s.token
}

// A later stroke on the same page can reuse the samples buffer. An old event
// must not consume the later completion, even when page and sample count match.
@(test)
test_old_lasso_cannot_consume_new_same_page_completion :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	first_down := pointer_down(h, grid.Point{10, 10})
	pointer_move(h, first_down.capture, grid.Point{60, 80})
	first := pointer_up(h, first_down.capture, grid.Point{60, 80})
	if !testing.expect_value(t, first.event.kind, Event_Kind.Lasso_Done) {return}
	second_down := pointer_down(h, grid.Point{10, 10})
	pointer_move(h, second_down.capture, grid.Point{60, 80})
	second := pointer_up(h, second_down.capture, grid.Point{60, 80})
	if !testing.expect_value(t, second.event.kind, Event_Kind.Lasso_Done) {return}
	testing.expect_value(t, first.event.page, second.event.page)
	testing.expect_value(t, len(first.event.points), len(second.event.points))
	testing.expect(t, first.event.serial != second.event.serial, "each stroke has a distinct serial")
	_, _, old_err := extract(h, first.event, env.alloc)
	testing.expect_value(t, old_err, Error.Stale)
	sel, found, new_err := extract(h, second.event, env.alloc)
	testing.expect_value(t, new_err, Error.None)
	if found {page.selection_destroy(&sel)}
	_, _, repeat_err := extract(h, second.event, env.alloc)
	testing.expect_value(t, repeat_err, Error.Stale)
}

@(test)
test_take_dirty_expires_lasso_completion :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	// Establish that this fixture can extract an identical completed stroke.
	control_down := pointer_down(h, grid.Point{10, 10})
	pointer_move(h, control_down.capture, grid.Point{60, 80})
	control := pointer_up(h, control_down.capture, grid.Point{60, 80})
	if !testing.expect_value(t, control.event.kind, Event_Kind.Lasso_Done) {return}
	sel, found, control_err := extract(h, control.event, env.alloc)
	if found {page.selection_destroy(&sel)}
	if !testing.expect_value(t, control_err, Error.None) {return}
	down := pointer_down(h, grid.Point{10, 10})
	pointer_move(h, down.capture, grid.Point{60, 80})
	up := pointer_up(h, down.capture, grid.Point{60, 80})
	if !testing.expect_value(t, up.event.kind, Event_Kind.Lasso_Done) {return}
	_, dirty_err := take_dirty(h)
	testing.expect_value(t, dirty_err, Error.None)
	_, _, err := extract(h, up.event, env.alloc)
	testing.expect_value(t, err, Error.Stale)
	// Expiring one completion must not prevent a later one from being used.
	recovery_down := pointer_down(h, grid.Point{10, 10})
	pointer_move(h, recovery_down.capture, grid.Point{60, 80})
	recovery := pointer_up(h, recovery_down.capture, grid.Point{60, 80})
	if !testing.expect_value(t, recovery.event.kind, Event_Kind.Lasso_Done) {return}
	sel, found, err = extract(h, recovery.event, env.alloc)
	if found {page.selection_destroy(&sel)}
	testing.expect_value(t, err, Error.None)
}

@(test)
test_press_origin_survives_a_pane_move_and_clip_changes_retire_browse :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	before, _ := snapshot(h)
	// Moving only the origin keeps the layout but must advance the frame (Stale_Frame for presses).
	tp := target_params()
	tp.logical = {400, 400}
	tp.pixels = {400, 400}
	tp.clip = {0, 0, 400, 400}
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 248, 200}, tp), Error.None)
	after, _ := snapshot(h)
	testing.expect(t, after.frame > before.frame, "an origin change advances the frame")
	testing.expect_value(t, after.effective_clip.x, 10)
	// A press survives nothing: it was armed on the previous frame in a separate check.
	down := pointer_down(h, grid.Point{20, 30})
	testing.expect(t, down.capture.serial != 0, "press at the moved origin")
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 248, 200}, tp), Error.None)
	up := pointer_up(h, down.capture, grid.Point{20, 30})
	testing.expect_value(t, up.event.kind, Event_Kind.Page_Activated) // an equal viewport keeps the press
	// Changing only the inherited clip invalidates a Browse press even when the
	// release remains inside both clips. The release must still refresh hover.
	down = pointer_down(h, grid.Point{20, 30})
	testing.expect(t, down.capture.serial != 0, "press before clip change")
	before, _ = snapshot(h)
	tp.clip = {15, 25, 380, 370}
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 248, 200}, tp), Error.None)
	after, _ = snapshot(h)
	testing.expect(t, after.frame > before.frame, "clip change advances the frame")
	up = pointer_up(h, down.capture, grid.Point{20, 30})
	testing.expect(t, up.release_capture, "stale press releases capture")
	testing.expect(t, up.event.kind != Event_Kind.Page_Activated, "stale press cannot activate")
	after, _ = snapshot(h)
	testing.expect(t, after.has_hover, "release refreshes hover after cancellation")
	// A target scale outside f32 range is rejected before any demand is published.
	bad := tp
	bad.logical = {1e-300, 1e-300} // scale 4e302 overflows f32
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 248, 200}, bad), Error.Bad_Input)
}

@(test)
test_zero_width_pane_keeps_arrows_working :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	testing.expect_value(t, set_viewport(h, Bounds{0, 0, 0, 200}, target_params()), Error.None)
	r := key(h, .Right, true)
	testing.expect_value(t, r.err, Error.None)
	s, _ := snapshot(h)
	testing.expect(t, !s.has_layout, "no layout in a zero width pane")
}

@(test)
test_pointer_hover_follows_cancelled_release_and_clip_miss :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	pointer_move(h, Capture_Id{}, grid.Point{10, 10})
	s, _ := snapshot(h)
	testing.expect(t, s.has_hover, "hover set")
	r := pointer_down(h, grid.Point{900, 900}) // clip miss
	testing.expect(t, r.capture.serial == 0, "no capture on a miss")
	s, _ = snapshot(h)
	testing.expect(t, !s.has_hover, "a press that misses the clip clears hover")
}

@(test)
test_prepare_rejects_unbound_keys_and_caps_registry_frames :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	// A key whose source id is not live in the cache is rejected before any lease is taken.
	d := rd.Page_Desc {
		page    = 0,
		bounds  = {0, 0, 10, 10},
		clip    = {0, 0, 10, 10},
		has_key = true,
	}
	d.key.source_id = 0xBAD
	d.key.page = 0
	d.key.lod = .Thumbnail
	d.key.width_px = 10
	_, err := rd.prepare_pages(&env.reg, nil, target_params(), []rd.Page_Desc{d}, env.alloc)
	testing.expect_value(t, err, rd.Error.Bad_Input)
	// The per-registry frame table is capped.
	ids := make([dynamic]rd.Frame_Id, 0, rd.MAX_REGISTRY_FRAMES, env.alloc)
	defer delete(ids)
	for _ in 0 ..< rd.MAX_REGISTRY_FRAMES {
		id, perr := rd.prepare_pages(&env.reg, nil, target_params(), nil, env.alloc)
		testing.expect_value(t, perr, rd.Error.None)
		append(&ids, id)
	}
	_, err = rd.prepare_pages(&env.reg, nil, target_params(), nil, env.alloc)
	testing.expect_value(t, err, rd.Error.Overflow)
	for id in ids {
		rd.frame_abort(id)
	}
}

// Retry 11 regressions.

@(test)
test_rejected_prepare_keeps_a_pending_completion :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	down := pointer_down(h, grid.Point{10, 10})
	pointer_move(h, down.capture, grid.Point{60, 80})
	up := pointer_up(h, down.capture, grid.Point{60, 80})
	testing.expect_value(t, up.event.kind, Event_Kind.Lasso_Done)
	// An unready Gpu is rejected before any state changes.
	bad: rd.Gpu
	_, perr := prepare(h, &bad)
	testing.expect(t, perr != .None, "an unready gpu is rejected")
	sel, found, err := extract(h, up.event, env.alloc)
	testing.expect_value(t, err, Error.None)
	if found {
		page.selection_destroy(&sel)
	}
}

@(test)
test_escape_retiring_a_lasso_marks_the_view_dirty :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	down := pointer_down(h, grid.Point{10, 10})
	testing.expect(t, down.capture.serial != 0, "select press captures")
	take_dirty(h)
	r := key(h, .Escape, true)
	testing.expect(t, r.release_capture, "Escape releases the capture")
	dirty, _ := take_dirty(h)
	testing.expect(t, dirty, "the cleared stroke must be repainted")
	// A miss press retires a stroke too.
	down = pointer_down(h, grid.Point{10, 10})
	take_dirty(h)
	r = pointer_down(h, grid.Point{-500, -500})
	testing.expect(t, r.release_capture, "a miss press releases the old capture")
	dirty, _ = take_dirty(h)
	testing.expect(t, dirty, "a miss press that retires a stroke repaints")
}

@(test)
test_hidden_view_reads_no_metadata_until_shown :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	testing.expect_value(t, set_visible(h, false), Error.None)
	before := intrinsics.atomic_load(&env.fx.metas)
	testing.expect_value(t, set_card_size(h, 200), Error.None)
	testing.expect_value(t, set_range(h, grid.Page_Range{0, 12}), Error.None)
	testing.expect_value(t, intrinsics.atomic_load(&env.fx.metas), before)
	testing.expect_value(t, set_visible(h, true), Error.None)
	testing.expect(t, intrinsics.atomic_load(&env.fx.metas) > before, "metadata is read once shown")
}

@(test)
test_registry_tracks_bindings_through_public_api_only :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	src := env_source(&env)
	testing.expect(t, !rd.registry_source_live(&env.reg, 1), "nothing is bound yet")
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	sid := page.page_source_id(src)
	testing.expect(t, rd.registry_source_live(&env.reg, sid), "the catalog binds its source")
	other := src
	other.state = rawptr(uintptr(&env.fx) + 8)
	testing.expect(t, !rd.registry_source_compatible(&env.reg, other), "a conflicting state is refused")
	o2: Owner
	_, err := init(&o2, &env.reg, other, DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, err, Error.Bad_Input)
	testing.expect(t, !rd.registry_source_compatible(nil, src), "a nil registry fails closed")
	close(h)
	testing.expect(t, !rd.registry_source_live(&env.reg, sid), "the last consumer unbinds the source")
}

// Retry 15 regressions.

@(test)
test_rejected_prepare_publishes_no_demand :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	ids := make([dynamic]rd.Frame_Id, 0, rd.MAX_REGISTRY_FRAMES, env.alloc)
	defer delete(ids)
	for _ in 0 ..< rd.MAX_REGISTRY_FRAMES {
		id, perr := rd.prepare_pages(&env.reg, nil, target_params(), nil, env.alloc)
		testing.expect_value(t, perr, rd.Error.None)
		append(&ids, id)
	}
	_, err := prepare(h, nil)
	testing.expect_value(t, err, Error.Capacity)
	s, _ := snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
	for id in ids {
		rd.frame_abort(id)
	}
	// Frame ids exhausted: the Overflow category is preserved, still without demand.
	saved := env.reg.next_frame
	env.reg.next_frame = max(u64)
	_, err = prepare(h, nil)
	testing.expect_value(t, err, Error.Overflow)
	s, _ = snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
	env.reg.next_frame = saved
	id, err2 := prepare(h, nil)
	testing.expect_value(t, err2, Error.None)
	s, _ = snapshot(h)
	testing.expect(t, len(s.wanted) > 0, "a successful prepare publishes the window")
	rd.frame_abort(id)
}

@(test)
test_hide_show_prepare_withdraws_then_republishes_wanted :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	id, err := prepare(h, nil)
	testing.expect_value(t, err, Error.None)
	s, _ := snapshot(h)
	testing.expect(t, len(s.wanted) > 0, "a visible prepare publishes the window")
	rd.frame_abort(id)
	// Hiding withdraws by disabling the consumer: wanted is empty at once, no cache_request(nil).
	testing.expect_value(t, set_visible(h, false), Error.None)
	s, _ = snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
	// Showing alone publishes nothing; the next prepare re-enables the consumer and publishes.
	testing.expect_value(t, set_visible(h, true), Error.None)
	s, _ = snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
	id, err = prepare(h, nil)
	testing.expect_value(t, err, Error.None)
	s, _ = snapshot(h)
	testing.expect(t, len(s.wanted) > 0, "prepare after show republishes the window")
	rd.frame_abort(id)
}

// Empty geometry withdraws the old demand before another frame is prepared.
@(test)
test_empty_geometry_withdraws_wanted_immediately :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	id, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	s, _ := snapshot(h)
	testing.expect(t, len(s.wanted) > 0, "initial demand")
	tp := target_params()
	tp.clip.width = 0
	testing.expect_value(t, set_viewport(h, PANE, tp), Error.None)
	s, _ = snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
	testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None)
	id, err = prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	s, _ = snapshot(h)
	testing.expect(t, len(s.wanted) > 0, "demand restored")
	testing.expect_value(t, set_range(h, grid.Page_Range{0, 0}), Error.None)
	s, _ = snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
}

// A hidden catalog must remove its pending job, and showing it must start fresh work.
@(test)
test_hide_show_reissues_cancelled_thumbnail :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	intrinsics.atomic_store(&env.fx.gate, true)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		intrinsics.atomic_store(&env.fx.gate, false)
		return
	}
	defer close(h)
	// Defers are LIFO: release the worker before close and cache shutdown wait.
	defer intrinsics.atomic_store(&env.fx.gate, false)
	id, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	s, _ := snapshot(h)
	if !testing.expect(t, len(s.wanted) > 0, "initial demand") {return}
	k := s.wanted[0]
	core := pc.cache_core(&env.cache)
	old := pc.inspect(core, k)
	if !testing.expect_value(t, old.lookup, pc.Lookup.Pending) {return}
	testing.expect_value(t, set_visible(h, false), Error.None)
	testing.expect(t, pc.inspect(core, k).lookup != .Pending, "hide removes the pending job")
	testing.expect_value(t, set_visible(h, true), Error.None)
	id, err = prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	fresh := pc.inspect(core, k)
	testing.expect_value(t, fresh.lookup, pc.Lookup.Pending)
	testing.expect(t, fresh.generation != old.generation, "show starts a new generation")
	intrinsics.atomic_store(&env.fx.gate, false)
	if settle(t, &env) {
		testing.expect_value(t, pc.inspect(core, k).lookup, pc.Lookup.Ready)
	}
}

@(test)
test_browse_press_is_retired_by_an_origin_move :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	down := pointer_down(h, grid.Point{20, 30})
	testing.expect(t, down.capture.serial != 0, "press armed")
	tp := target_params()
	tp.logical = {400, 400}
	tp.pixels = {400, 400}
	tp.clip = {0, 0, 400, 400}
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 248, 200}, tp), Error.None)
	up := pointer_up(h, down.capture, grid.Point{20, 30})
	testing.expect(t, up.event.kind != .Page_Activated, "a press on a replaced frame does not activate")
	testing.expect_value(t, up.reason, grid.Reason.Stale_Frame)
	testing.expect(t, up.release_capture, "the stale release still frees the host capture")
	s, _ := snapshot(h)
	testing.expect_value(t, s.capture.serial, u64(0))
}

@(test)
test_browse_press_is_retired_by_a_clip_change :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	down := pointer_down(h, grid.Point{20, 30})
	testing.expect(t, down.capture.serial != 0, "press armed")
	before, _ := snapshot(h)
	testing.expect(t, before.has_hover, "press establishes hover")
	tp := target_params()
	tp.clip = {0, 0, 100, 100}
	testing.expect_value(t, set_viewport(h, Bounds{0, 0, 248, 200}, tp), Error.None)
	up := pointer_up(h, down.capture, grid.Point{150, 30})
	testing.expect_value(t, up.reason, grid.Reason.Stale_Frame)
	testing.expect(t, up.release_capture, "clip change retires the capture")
	testing.expect(t, up.event.kind != .Page_Activated, "stale press does not activate")
	after, _ := snapshot(h)
	testing.expect(t, !after.has_hover, "stale release outside the clip clears hover")
}

@(test)
test_viewport_geometry_and_origin_advance_one_frame :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	before, _ := snapshot(h)
	tp := target_params()
	tp.logical = {400, 400}
	tp.pixels = {400, 400}
	tp.clip = {0, 0, 400, 400}
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 120, 200}, tp), Error.None)
	after, _ := snapshot(h)
	testing.expect_value(t, after.frame, before.frame + 1)
}

@(test)
test_registry_extensions_reject_invalid_owner :: proc(t: ^testing.T) {
	mailbox: rd.Mailbox
	_, err := rd.registry_subscribe_mailbox(nil, &mailbox)
	testing.expect_value(t, err, rd.Error.Bad_Input)
	reg: rd.Registry
	_, err = rd.registry_subscribe_mailbox(&reg, &mailbox)
	testing.expect_value(t, err, rd.Error.Bad_Input)
	testing.expect_value(t, rd.registry_frames(nil), 0)
	testing.expect_value(t, rd.registry_frames(&reg), 0)
	rd.registry_release_consumer(nil, pc.Consumer_Id(0))
	rd.registry_release_consumer(&reg, pc.Consumer_Id(0))
}

@(test)
test_select_press_survives_a_pane_origin_move :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	// Capture a control stroke before moving the pane. Its points are borrowed,
	// so copy them before starting the next gesture.
	control_down := pointer_down(h, grid.Point{20, 30})
	testing.expect(t, control_down.capture.serial != 0, "control press armed")
	pointer_move(h, control_down.capture, grid.Point{30, 40})
	control := pointer_up(h, control_down.capture, grid.Point{30, 40})
	testing.expect_value(t, control.event.kind, Event_Kind.Lasso_Done)
	if len(control.event.points) != 3 {
		testing.expect_value(t, len(control.event.points), 3)
		return
	}
	expected := [3]page.Norm_Pt{control.event.points[0], control.event.points[1], control.event.points[2]}
	down := pointer_down(h, grid.Point{20, 30})
	testing.expect(t, down.capture.serial != 0, "select press armed")
	tp := target_params()
	tp.logical = {400, 400}
	tp.pixels = {400, 400}
	tp.clip = {0, 0, 400, 400}
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 248, 200}, tp), Error.None)
	s, _ := snapshot(h)
	testing.expect_value(t, s.capture.serial, down.capture.serial)
	mv := pointer_move(h, down.capture, grid.Point{30, 40})
	testing.expect_value(t, mv.err, Error.None)
	testing.expect(t, !mv.release_capture, "a Select drag continues across an origin move")
	up := pointer_up(h, down.capture, grid.Point{30, 40})
	testing.expect(t, up.release_capture, "release completes the capture")
	testing.expect_value(t, up.event.kind, Event_Kind.Lasso_Done)
	if testing.expect_value(t, len(up.event.points), len(expected)) {
		for point, i in up.event.points {
			testing.expect_value(t, point, expected[i])
		}
	}
}

@(test)
test_cancelled_press_never_activates_on_release :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	down := pointer_down(h, grid.Point{10, 10})
	testing.expect(t, down.capture.serial != 0, "press armed")
	cr := cancel(h)
	testing.expect_value(t, cr.err, Error.None)
	up := pointer_up(h, down.capture, grid.Point{10, 10})
	testing.expect_value(t, up.event.kind, Event_Kind.None)
	s, _ := snapshot(h)
	testing.expect_value(t, s.capture.serial, u64(0))
}

@(test)
test_card_size_clamps_instead_of_rejecting_finite_values :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 20) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	// Compare the complete first-cell geometry and scroll limit with the explicit
	// endpoint, not just the number of cells. Snapshot slices are borrowed.
	testing.expect_value(t, set_card_size(h, grid.MIN_CARD), Error.None)
	s, _ := snapshot(h)
	if !testing.expect(t, len(s.cells) > 0 && s.cells[0].ok, "minimum card has a cell") {return}
	min_rect, min_scroll := s.cells[0].rect, s.max_scroll
	for value in ([]f64{-50, 0}) {
		testing.expect_value(t, set_card_size(h, value), Error.None)
		s, _ = snapshot(h)
		if testing.expect(t, len(s.cells) > 0 && s.cells[0].ok, "clamped minimum has a cell") {
			testing.expect_value(t, s.cells[0].rect, min_rect)
			testing.expect_value(t, s.max_scroll, min_scroll)
		}
	}
	testing.expect_value(t, set_card_size(h, grid.MAX_CARD), Error.None)
	s, _ = snapshot(h)
	if !testing.expect(t, len(s.cells) > 0 && s.cells[0].ok, "maximum card has a cell") {return}
	max_rect, max_scroll := s.cells[0].rect, s.max_scroll
	testing.expect_value(t, set_card_size(h, 1e9), Error.None)
	s, _ = snapshot(h)
	if testing.expect(t, len(s.cells) > 0 && s.cells[0].ok, "clamped maximum has a cell") {
		testing.expect_value(t, s.cells[0].rect, max_rect)
		testing.expect_value(t, s.max_scroll, max_scroll)
	}
}

// A catalog launch refreshes the recency of a live reader's Ready demand, so every job the
// catalog just started is older than every resident reader page: pick_victim(before=job
// generation) can no longer choose them (design.md, protecting residents, step 3).
@(test)
test_catalog_launch_protects_live_reader_residents :: proc(t: ^testing.T) {
	check_residents(t, false)
}

@(test)
test_catalog_protects_unsubscribed_reader :: proc(t: ^testing.T) {
	check_residents(t, true)
}

check_residents :: proc(t: ^testing.T, unsubscribe: bool) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	reader: rd.Reader
	if err := rd.reader_init(&reader, &env.cache, &env.reg, env_source(&env), env.alloc); !testing.expectf(t, err == .None, "reader_init %v", err) {
		return
	}
	defer rd.reader_release(&reader)
	testing.expect_value(t, rd.reader_set_bounds(&reader, true, rd.Rect{0, 0, 248, 200}), rd.Error.None)
	tk, perr := rd.reader_prepare(&reader, nil, target_params(), env.alloc)
	if !testing.expect_value(t, perr, rd.Error.None) {
		return
	}
	testing.expect(t, rd.ticket_abort(tk), "abort the reader ticket")
	testing.expect(t, settle(t, &env), "reader jobs settle")
	if unsubscribe {
		testing.expect(t, rd.reader_unsubscribe(&reader))
		testing.expect(t, !rd.reader_snapshot(&reader).subscribed)
	}
	rdemand := rd.reader_snapshot(&reader).demand
	core := pc.cache_core(&env.cache)
	ready := 0
	for k in rdemand {
		if pc.inspect(core, k).lookup == .Ready {
			ready += 1
		}
	}
	if !testing.expect(t, ready > 0, "the reader has resident pages before the catalog launches") {
		return
	}
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	intrinsics.atomic_store(&env.fx.gate, true) // keep the catalog jobs in flight
	id, err := prepare(h, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, rd.frame_abort(id), "abort")
	st, _ := snapshot(h)
	max_job: u64
	jobs := 0
	for k in st.wanted {
		if ob := pc.inspect(core, k); ob.lookup == .Pending {
			jobs += 1
			max_job = max(max_job, ob.generation)
		}
	}
	testing.expect(t, jobs > 0, "the catalog started jobs")
	for k in rdemand {
		if ob := pc.inspect(core, k); ob.lookup == .Ready {
			testing.expectf(t, ob.age > max_job, "reader page age %d must exceed catalog job generation %d", ob.age, max_job)
		}
	}
	intrinsics.atomic_store(&env.fx.gate, false)
	settle(t, &env)
}

@(test)
test_foreign_consumer_blocks_catalog :: proc(t: ^testing.T) {
	e: Env
	if !env_init(t, &e, 12) { return }
	defer env_destroy(t, &e)
	o: Owner
	h, ok := open_example(t, &e, &o)
	if !ok { return }
	defer close(h)
	{
		id, res := pc.cache_register(&e.cache, env_source(&e))
		if !testing.expect_value(t, res, page.Resource_Error.None) { return }
		defer pc.cache_release_consumer(&e.cache, id)
		other: Owner
		h2, err := init(&other, &e.reg, env_source(&e), DEFAULT_LIMITS, e.alloc)
		if err == .None { close(h2) }
		testing.expect_value(t, err, Error.Bad_Input)
		frame, perr := prepare(h, nil)
		if perr == .None { rd.frame_abort(frame) }
		testing.expect_value(t, perr, Error.Cache)
		testing.expect_value(t, rd.registry_frames(&e.reg), 0)
		testing.expect_value(t, pc.job_count(pc.cache_core(&e.cache)), 0)
	}
	frame, err := prepare(h, nil)
	if testing.expect_value(t, err, Error.None) {
		testing.expect(t, rd.frame_abort(frame))
	}
}

@(test)
test_live_reader_chain_survives_out_of_order_release :: proc(t: ^testing.T) {
	e: Env
	if !env_init(t, &e, 12) { return }
	defer env_destroy(t, &e)
	readers: [3]rd.Reader
	for &r in readers {
		if !testing.expect_value(t, rd.reader_init(&r, &e.cache, &e.reg, env_source(&e), e.alloc), rd.Error.None) {
			for &other in readers {
				if other.self != nil { rd.reader_release(&other) }
			}
			return
		}
	}
	testing.expect(t, rd.reader_unsubscribe(&readers[0]))
	for i in ([?]int{1, 2, 0}) {
		testing.expect(t, rd.reader_release(&readers[i]))
		testing.expect(t, !rd.reader_release(&readers[i]))
		testing.expect(t, rd.registry_owns_consumers(&e.reg))
		_, res := rd.registry_protect_readers(&e.reg)
		testing.expect_value(t, res, page.Resource_Error.None)
	}
	testing.expect(t, e.reg.readers == nil)
}
