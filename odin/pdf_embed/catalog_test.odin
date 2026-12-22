#+test
#+build darwin
package pdf_embed

// Integration tests of the catalog_view backend of "pdf-book" slots. They reuse the Env and
// the deterministic page source of embed_test.odin and call the real catalog_view child.

import "core:testing"
import cv "../catalog_view"
import eh "../element_host"
import page "../page"
import pcat "../page_catalog"

// Absolute pages 1..3 of the four page source.
CATALOG_BOOK :: "doc.pdf#pages=2-4&view=catalog"
CATALOG_VIEW :: Rect{0, 0, 300, 200}
CATALOG_FIRST :: u32(1)
CATALOG_LAST :: u32(3)

ready_catalog :: proc(t: ^testing.T, env: ^Env, id: u64, laid_out: bool) -> (h: eh.Host, tok: Token, ok: bool) {
	key := eh.Key{id, "pdf-book", CATALOG_BOOK}
	h = host_with(t, env, 1, []eh.Key{key})
	r: Resolved
	r, ok = resolve_ok(t, env, h, 1, key)
	if !ok {
		return
	}
	tok = r.token
	if laid_out {
		ok = testing.expect_value(t, layout(&env.e, tok, CATALOG_VIEW, CATALOG_VIEW), Error.None)
	}
	return
}

// catalog_cell reads the pane local rectangle of an absolute page from the real child.
catalog_cell :: proc(t: ^testing.T, env: ^Env, tok: Token, abs: u32) -> (r: pcat.Rect, ok: bool) {
	s := slot_of(&env.e, tok)
	if !testing.expect(t, s != nil && s.has_catalog, "catalog child is mounted") {
		return
	}
	st, err := cv.snapshot(s.catalog)
	if !testing.expect_value(t, err, cv.Error.None) {
		return
	}
	for c in st.cells {
		if c.ok && c.page == abs {
			return c.rect, true
		}
	}
	testing.expectf(t, false, "no laid out cell for page %d", abs)
	return
}

@(test)
catalog_book_mounts_the_real_child_with_the_absolute_range :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_catalog(t, &env, 31, true)
	if !ok {
		return
	}
	s := slot_of(&env.e, tok)
	testing.expect(t, s != nil && s.has_catalog && !s.has_reader, "a catalog slot hosts no reader")
	st, err := cv.snapshot(s.catalog)
	testing.expect_value(t, err, cv.Error.None)
	testing.expect_value(t, st.doc.pages, pcat.Page_Range{CATALOG_FIRST, CATALOG_LAST + 1})
	testing.expect_value(t, st.source_id, FX_ID)
	snap, _ := snapshot(&env.e, tok)
	testing.expect_value(t, snap.kind, page.Embed_Kind.Pdf_Book)
	testing.expect_value(t, snap.page, CATALOG_FIRST)
	testing.expect(t, snap.visible && snap.has_layout)
	testing.expect_value(t, release(&env.e, h), Error.None)
	_, serr := snapshot(&env.e, tok)
	testing.expect_value(t, serr, Error.Stale)
}

@(test)
catalog_choose_page_defers_while_hidden_or_unlaid_then_focuses_after_show :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_catalog(t, &env, 32, false)
	if !ok {
		return
	}
	// Not laid out yet.
	c, cerr := choose_page(&env.e, tok, 2)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, c, Choose.Deferred)
	snap, _ := snapshot(&env.e, tok)
	testing.expect_value(t, snap.page, CATALOG_FIRST)
	// Hidden and laid out: the target is kept.
	testing.expect_value(t, set_visible(&env.e, tok, false), Error.None)
	testing.expect_value(t, layout(&env.e, tok, CATALOG_VIEW, CATALOG_VIEW), Error.None)
	snap, _ = snapshot(&env.e, tok)
	testing.expect(t, !snap.visible)
	testing.expect_value(t, snap.page, CATALOG_FIRST)
	c, cerr = choose_page(&env.e, tok, 1)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, c, Choose.Deferred)
	// Out of range choices change nothing.
	_, cerr = choose_page(&env.e, tok, 3)
	testing.expect_value(t, cerr, Error.Out_Of_Range)
	// Showing applies the latest choice.
	testing.expect_value(t, set_visible(&env.e, tok, true), Error.None)
	snap, _ = snapshot(&env.e, tok)
	testing.expect(t, snap.visible)
	testing.expect_value(t, snap.page, u32(2))
	// A visible laid out slot navigates at once, in both directions.
	c, cerr = choose_page(&env.e, tok, 2)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, c, Choose.Done)
	snap, _ = snapshot(&env.e, tok)
	testing.expect_value(t, snap.page, CATALOG_LAST)
	c, cerr = choose_page(&env.e, tok, 0)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, c, Choose.Done)
	snap, _ = snapshot(&env.e, tok)
	testing.expect_value(t, snap.page, CATALOG_FIRST)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
catalog_keys_bubble_unless_focused_and_report_the_new_page :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_catalog(t, &env, 33, true)
	if !ok {
		return
	}
	testing.expect(t, !key(&env.e, tok, .Right, false).consumed, "unfocused keys bubble")
	testing.expect(t, !key(&env.e, tok, .Other, true).consumed, "unmapped keys bubble")
	k := key(&env.e, tok, .Right, true)
	testing.expect(t, k.consumed && k.dirty)
	moved, has := k.page_changed.?
	testing.expect(t, has && moved == CATALOG_FIRST + 1, "the key reports the absolute page")
	snap, _ := snapshot(&env.e, tok)
	testing.expect_value(t, snap.page, CATALOG_FIRST + 1)
	// A hidden slot takes no key.
	testing.expect_value(t, set_visible(&env.e, tok, false), Error.None)
	testing.expect(t, !key(&env.e, tok, .Right, true).consumed)
	testing.expect_value(t, set_visible(&env.e, tok, true), Error.None)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
catalog_browse_click_forwards_the_activated_absolute_page :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_catalog(t, &env, 34, true)
	if !ok {
		return
	}
	cell, found := catalog_cell(t, &env, tok, CATALOG_FIRST)
	if !found {
		return
	}
	x := f32((cell.left + cell.right) / 2)
	y := f32((cell.top + cell.bottom) / 2)
	d := down(&env.e, tok, x, y)
	testing.expect(t, d.consumed && d.capture.serial != 0, "a Browse press is captured")
	snap, _ := snapshot(&env.e, tok)
	testing.expect(t, snap.capture_active)
	u := up(&env.e, tok, d.capture, x, y)
	activated, has := u.activated.?
	testing.expect(t, has && activated == CATALOG_FIRST, "activation is the absolute page")
	testing.expect(t, u.selection == nil)
	snap, _ = snapshot(&env.e, tok)
	testing.expect(t, !snap.capture_active)
	// A second release of the old capture is inert.
	again := up(&env.e, tok, d.capture, x, y)
	testing.expect(t, !again.consumed && again.activated == nil)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
catalog_lasso_selection_carries_slot_identity_and_original_source :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_catalog(t, &env, 35, true)
	if !ok {
		return
	}
	testing.expect_value(t, set_tool(&env.e, tok, .Lasso), Error.None)
	cell, found := catalog_cell(t, &env, tok, CATALOG_FIRST)
	if !found {
		return
	}
	w, ht := cell.right - cell.left, cell.bottom - cell.top
	x0, x1 := f32(cell.left + w / 10), f32(cell.right - w / 10)
	y0, y1 := f32(cell.top + ht / 10), f32(cell.bottom - ht / 10)
	d := down(&env.e, tok, x0, y0)
	testing.expect(t, d.consumed && d.capture.serial != 0, "a Select press starts a lasso")
	// The catalog child asks for a repaint on each sample instead of consuming it.
	testing.expect(t, move(&env.e, tok, d.capture, x1, y0).dirty)
	testing.expect(t, move(&env.e, tok, d.capture, x1, y1).dirty)
	snap, _ := snapshot(&env.e, tok)
	testing.expect(t, snap.points >= 2, "lasso samples are visible in the snapshot")
	// A stale capture cannot finish the gesture.
	stale := Capture{d.capture.uid, d.capture.serial + 1}
	testing.expect(t, up(&env.e, tok, stale, x0, y1).selection == nil)
	u := up(&env.e, tok, d.capture, x0, y1)
	testing.expect_value(t, u.err, Error.None)
	sel, has := u.selection.?
	testing.expect(t, has, "one selection per capture")
	if has {
		id, hid := sel.embed_id.?
		testing.expect(t, hid && id == 35, "the child's nil embed id is replaced by the slot id")
		testing.expect_value(t, sel.source_rev, FX_ID)
		testing.expect_value(t, sel.abs_page, CATALOG_FIRST)
		page.selection_destroy(&sel)
	}
	// A duplicate release emits nothing.
	testing.expect(t, up(&env.e, tok, d.capture, x0, y1).selection == nil)
	snap, _ = snapshot(&env.e, tok)
	testing.expect(t, !snap.capture_active)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
catalog_hide_and_tool_change_cancel_capture_and_suppress_input :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_catalog(t, &env, 36, true)
	if !ok {
		return
	}
	testing.expect_value(t, set_tool(&env.e, tok, .Lasso), Error.None)
	cell, found := catalog_cell(t, &env, tok, CATALOG_FIRST)
	if !found {
		return
	}
	x, y := f32(cell.left + 20), f32(cell.top + 20)
	d := down(&env.e, tok, x, y)
	testing.expect(t, d.capture.serial != 0)
	testing.expect_value(t, set_visible(&env.e, tok, false), Error.None)
	snap, _ := snapshot(&env.e, tok)
	testing.expect(t, !snap.visible && !snap.capture_active)
	testing.expect(t, !up(&env.e, tok, d.capture, x + 50, y + 50).consumed, "a hidden slot emits nothing")
	testing.expect(t, !down(&env.e, tok, x, y).consumed, "a hidden slot takes no press")
	testing.expect(t, !can_scroll(&env.e, tok, .Down))
	testing.expect_value(t, set_visible(&env.e, tok, true), Error.None)
	// Changing the tool cancels a running gesture.
	d = down(&env.e, tok, x, y)
	testing.expect(t, d.capture.serial != 0)
	testing.expect_value(t, set_tool(&env.e, tok, .Browse), Error.None)
	snap, _ = snapshot(&env.e, tok)
	testing.expect(t, !snap.capture_active)
	testing.expect(t, up(&env.e, tok, d.capture, x, y).activated == nil)
	// An explicit cancel clears the next gesture.
	testing.expect_value(t, set_tool(&env.e, tok, .Lasso), Error.None)
	d = down(&env.e, tok, x, y)
	testing.expect(t, d.capture.serial != 0)
	testing.expect(t, cancel(&env.e, tok).consumed)
	snap, _ = snapshot(&env.e, tok)
	testing.expect(t, !snap.capture_active)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
catalog_wheel_bubbles_at_the_top_and_when_the_content_fits :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_catalog(t, &env, 37, true)
	if !ok {
		return
	}
	testing.expect(t, !can_scroll(&env.e, tok, .Up))
	testing.expect(t, can_scroll(&env.e, tok, .Down))
	testing.expect(t, !scroll(&env.e, tok, 3, .Lines).consumed, "outward wheel bubbles at the top")
	inward := scroll(&env.e, tok, -3, .Lines)
	testing.expect(t, inward.consumed && inward.dirty)
	testing.expect(t, can_scroll(&env.e, tok, .Up))
	snap, _ := snapshot(&env.e, tok)
	testing.expect(t, snap.can_scroll_up)
	// A tall viewport fits every page: both directions bubble.
	tall := Rect{0, 0, 300, 4000}
	testing.expect_value(t, layout(&env.e, tok, tall, tall), Error.None)
	testing.expect(t, !can_scroll(&env.e, tok, .Up) && !can_scroll(&env.e, tok, .Down))
	testing.expect(t, !scroll(&env.e, tok, 3, .Lines).consumed)
	testing.expect(t, !scroll(&env.e, tok, -3, .Lines).consumed)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
catalog_highlights_are_copied_replaced_and_validated :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_catalog(t, &env, 38, true)
	if !ok {
		return
	}
	rects := []page.Norm_Rect{{1000, 1000, 2000, 2000}}
	hs := []page.Page_Highlight{{id = 1, page = 2, rects = rects, rgba = {1, 0, 0, 1}}}
	testing.expect_value(t, set_highlights(&env.e, tok, hs), Error.None)
	rects[0] = {0, 0, 1, 1} // the caller's buffer is not retained
	snap, _ := snapshot(&env.e, tok)
	testing.expect_value(t, snap.highlights, 1)
	s := slot_of(&env.e, tok)
	testing.expect_value(t, s.highlights[0].rects[0], page.Norm_Rect{1000, 1000, 2000, 2000})
	// A refused set keeps the old highlights.
	bad := []page.Page_Highlight{{id = 2, page = 2, rects = rects, rgba = {test_nan(), 0, 0, 1}}}
	testing.expect(t, set_highlights(&env.e, tok, bad) != .None, "an invalid color is rejected")
	snap, _ = snapshot(&env.e, tok)
	testing.expect_value(t, snap.highlights, 1)
	testing.expect_value(t, set_highlights(&env.e, tok, nil), Error.None)
	snap, _ = snapshot(&env.e, tok)
	testing.expect_value(t, snap.highlights, 0)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
catalog_and_reader_share_a_source_and_retire_independently :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	ckey := eh.Key{41, "pdf-book", CATALOG_BOOK}
	rkey := eh.Key{42, "pdf-book", BOOK}
	h := host_with(t, &env, 1, []eh.Key{ckey, rkey})
	cr, cok := resolve_ok(t, &env, h, 1, ckey)
	rr, rok := resolve_ok(t, &env, h, 1, rkey)
	if !cok || !rok {
		return
	}
	testing.expect_value(t, cr.source_id, rr.source_id)
	testing.expect_value(t, layout(&env.e, cr.token, CATALOG_VIEW, CATALOG_VIEW), Error.None)
	testing.expect_value(t, layout(&env.e, rr.token, CATALOG_VIEW, CATALOG_VIEW), Error.None)
	// Dropping the catalog from the document retires its child only.
	testing.expect_value(t, report(&env.e, h, 2, []eh.Key{rkey}), Error.None)
	_, serr := snapshot(&env.e, cr.token)
	testing.expect_value(t, serr, Error.Stale)
	rr2, ok2 := resolve_ok(t, &env, h, 2, rkey)
	if ok2 {
		testing.expect_value(t, layout(&env.e, rr2.token, CATALOG_VIEW, CATALOG_VIEW), Error.None)
		snap, _ := snapshot(&env.e, rr2.token)
		testing.expect_value(t, snap.page, u32(1))
	}
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
catalog_layout_accepts_the_host_target_frame_for_an_offset_slot :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_catalog(t, &env, 44, false)
	if !ok {
		return
	}
	// A slot away from the target corner, at 1x and 2x of a 320 by 240 point target.
	slot := Rect{40, 30, 200, 120}
	for scale in 1 ..= 2 {
		target := Host_Target {
			logical = {320, 240},
			pixels  = {320 * scale, 240 * scale},
			clip    = Rect{0, 0, 320, 240},
		}
		testing.expect_value(t, layout(&env.e, tok, slot, slot, f64(scale), target), Error.None)
		s := slot_of(&env.e, tok)
		testing.expect(t, s != nil && s.has_layout && s.slot_rect == slot, "the pane stays the slot rectangle")
		testing.expect(t, s != nil && s.host_target == Maybe(Host_Target)(target), "the host target is retained")
		before := s.paint_gen
		testing.expect_value(t, layout(&env.e, tok, slot, slot, f64(scale), target), Error.None)
		testing.expect_value(t, s.paint_gen, before)
	}
	// A different target of the same slot retires prepared frames.
	s := slot_of(&env.e, tok)
	before := s.paint_gen
	other := Host_Target{logical = {320, 240}, pixels = {640, 480}, clip = Rect{0, 0, 160, 240}}
	testing.expect_value(t, layout(&env.e, tok, slot, slot, 2, other), Error.None)
	testing.expect(t, s.paint_gen != before, "a changed host target advances the paint generation")
	// Bad targets are refused and leave no layout.
	bad := other
	bad.pixels = {0, 480}
	testing.expect_value(t, layout(&env.e, tok, slot, slot, 2, bad), Error.Invalid)
	testing.expect(t, s.host_target == Maybe(Host_Target)(other), "a refused host target keeps the previous one")
	bad = other
	bad.logical = {f64(test_nan()), 240}
	testing.expect_value(t, layout(&env.e, tok, slot, slot, 2, bad), Error.Invalid)
	// Without a host target the synthesized behavior is unchanged.
	testing.expect_value(t, layout(&env.e, tok, slot, slot, 2), Error.None)
	s = slot_of(&env.e, tok)
	testing.expect(t, s.host_target == nil, "absent parameters keep the synthesized target")
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
catalog_layout_rejects_bad_geometry_and_keeps_the_slot_usable :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_catalog(t, &env, 43, true)
	if !ok {
		return
	}
	testing.expect_value(t, layout(&env.e, tok, Rect{0, 0, 0, 0}, CATALOG_VIEW), Error.Invalid)
	snap, _ := snapshot(&env.e, tok)
	testing.expect(t, !snap.has_layout)
	testing.expect_value(t, layout(&env.e, tok, CATALOG_VIEW, CATALOG_VIEW, f64(test_nan())), Error.Invalid)
	testing.expect_value(t, layout(&env.e, tok, CATALOG_VIEW, CATALOG_VIEW, 2), Error.None)
	snap, _ = snapshot(&env.e, tok)
	testing.expect(t, snap.has_layout)
	testing.expect_value(t, release(&env.e, h), Error.None)
}
