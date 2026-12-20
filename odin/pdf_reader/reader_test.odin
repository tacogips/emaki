#+test
#+build darwin
package pdf_reader

// State and input transitions against the production reader, the real cache (headless) and the
// deterministic fixture source. Slot starts at 100 percent: 0, 816, 1132, 1748, 2564, 3380
// (pages 0..4: 600x800, 800x400, 600x600, no metadata, width 0 with the 800 fallback).

import "core:strings"
import "core:testing"
import page "../page"
import pc "../pdf_cache"

S0 :: f32(0)
S1 :: f32(816)
S2 :: f32(1132)
S3 :: f32(1748)
S4 :: f32(2564)
S5 :: f32(3380)

@(private = "file")
expect_no_event :: proc(t: ^testing.T, res: ^Input_Result, loc := #caller_location) {
	testing.expect_value(t, res.event.kind, Event_Kind.None, loc)
	testing.expect_value(t, res.err, Error.None, loc)
}

@(test)
test_init_defaults_and_release :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if err := reader_init(&r, &e.cache, &e.reg, fixture_source(&e.fx), e.rd_alloc); !testing.expect_value(t, err, Error.None) {
		return
	}
	defer reader_release(&r)
	s := reader_snapshot(&r)
	testing.expect_value(t, s.layout, Layout.Continuous)
	testing.expect_value(t, s.tool, Tool.Browse)
	testing.expect_value(t, s.zoom, u32(100))
	testing.expect_value(t, s.count, u32(5))
	testing.expect_value(t, [3]u32{s.lo, s.hi, s.cur}, [3]u32{0, 5, 0})
	testing.expect_value(t, s.scroll_y, f32(0))
	testing.expect(t, s.visible && s.prefetch && !s.has_bounds && !s.drag_active)
	testing.expect(t, s.subscribed && s.has_consumer && !s.released)
	testing.expect_value(t, s.total_height, S5)
	testing.expect_value(t, pc.consumer_count(pc.cache_core(&e.cache)), 1)
	testing.expect_value(t, len(e.reg.subs), 1)

	testing.expect(t, reader_release(&r))
	testing.expect(t, !reader_release(&r), "release is idempotent")
	testing.expect_value(t, pc.consumer_count(pc.cache_core(&e.cache)), 0)
	testing.expect_value(t, len(e.reg.subs), 0)
	testing.expect_value(t, e.reg.consumer_releases, 1)
	testing.expect_value(t, reader_set_zoom(&r, 200), Error.Released)
	testing.expect_value(t, reader_scroll(&r, -10, .Pixels).err, Error.Released)
	testing.expect(t, !reader_go_to_page(&r, 1))
	// Releasing an inert reader never touches the cache again.
	testing.expect_value(t, e.reg.consumer_releases, 1)
}

@(test)
test_empty_document :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 0)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	defer reader_release(&r)
	s := reader_snapshot(&r)
	testing.expect_value(t, [3]u32{s.lo, s.hi, s.cur}, [3]u32{0, 0, 0})
	testing.expect(t, !reader_go_to_page(&r, 0), "no valid target in an empty document")
	testing.expect_value(t, reader_set_zoom(&r, 200), Error.None)
	testing.expect_value(t, reader_snapshot(&r).scroll_y, f32(0))
	res := reader_scroll(&r, -100, .Pixels)
	testing.expect(t, !res.consumed)
	tk, err := reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ticket_leases(tk), 0)
	testing.expect_value(t, len(reader_snapshot(&r).demand), 0)
	testing.expect(t, ticket_abort(tk))
}

@(test)
test_range_and_sentinel :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	defer reader_release(&r)
	// A page inside the new range keeps its scroll.
	testing.expect(t, reader_go_to_page(&r, 2))
	testing.expect_value(t, reader_snapshot(&r).scroll_y, S2)
	reader_set_range(&r, 1, 4)
	s := reader_snapshot(&r)
	testing.expect_value(t, [3]u32{s.lo, s.hi, s.cur}, [3]u32{1, 4, 2})
	testing.expect_value(t, s.scroll_y, S2)
	// Moving the range away moves the page to lo and its line start.
	reader_set_range(&r, 3, 100)
	s = reader_snapshot(&r)
	testing.expect_value(t, [3]u32{s.lo, s.hi, s.cur}, [3]u32{3, 5, 3})
	testing.expect_value(t, s.scroll_y, S3)
	// Reversed and last-page ranges leave a sentinel that is never a valid page.
	reader_set_range(&r, 9, 2)
	s = reader_snapshot(&r)
	testing.expect_value(t, [3]u32{s.lo, s.hi, s.cur}, [3]u32{2, 2, 2})
	reader_set_range(&r, 5, 9)
	s = reader_snapshot(&r)
	testing.expect_value(t, [3]u32{s.lo, s.hi, s.cur}, [3]u32{5, 5, 5})
	testing.expect_value(t, s.scroll_y, S5)
	testing.expect(t, !reader_go_to_page(&r, 5))
	testing.expect(t, !reader_go_to_page(&r, 0))
	// No demand, no draw and no scrolling for the sentinel.
	tk, err := reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ticket_leases(tk), 0)
	testing.expect_value(t, len(reader_snapshot(&r).demand), 0)
	ticket_abort(tk)
	reader_set_layout(&r, .Single)
	testing.expect(t, !reader_can_scroll(&r, .Up) && !reader_can_scroll(&r, .Down))
	k := reader_key(&r, "pagedown", true)
	testing.expect(t, k.propagate && !k.navigated)
	// Invalid go-to targets are ignored and silent.
	reader_set_range(&r, 1, 3)
	testing.expect(t, !reader_go_to_page(&r, 4))
	testing.expect(t, reader_go_to_page(&r, 2))
}

@(test)
test_wheel_scroll_and_blocking :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	defer reader_release(&r)
	// At the top: scrolling up is blocked and left to the parent.
	res := reader_scroll(&r, 50, .Pixels)
	testing.expect(t, !res.consumed && !res.invalidate)
	expect_no_event(t, &res)
	// Down by pixels: consumed, no page change.
	res = reader_scroll(&r, -100, .Pixels)
	testing.expect(t, res.consumed && res.invalidate)
	expect_no_event(t, &res)
	testing.expect_value(t, reader_snapshot(&r).scroll_y, f32(100))
	// Lines convert at 40 points per line.
	res = reader_scroll(&r, -2, .Lines)
	testing.expect_value(t, reader_snapshot(&r).scroll_y, f32(180))
	// Crossing a slot boundary emits PageChanged exactly once.
	res = reader_scroll(&r, -700, .Pixels)
	testing.expect_value(t, res.event.kind, Event_Kind.Page_Changed)
	testing.expect_value(t, res.event.pageno, u32(1))
	testing.expect_value(t, reader_snapshot(&r).scroll_y, f32(880))
	res = reader_scroll(&r, -10, .Pixels)
	expect_no_event(t, &res)
	// Positive deltas scroll up and clamp at the range start.
	res = reader_scroll(&r, 5000, .Pixels)
	testing.expect_value(t, res.event.kind, Event_Kind.Page_Changed)
	testing.expect_value(t, res.event.pageno, u32(0))
	testing.expect_value(t, reader_snapshot(&r).scroll_y, S0)
	// Down clamps at S(hi) - h and then blocks.
	res = reader_scroll(&r, -100000, .Pixels)
	testing.expect(t, res.consumed)
	testing.expect_value(t, reader_snapshot(&r).scroll_y, S5 - 500)
	testing.expect_value(t, reader_snapshot(&r).cur, u32(4))
	res = reader_scroll(&r, -10, .Pixels)
	testing.expect(t, !res.consumed)
	// A nonfinite delta is ignored.
	inf := transmute(f32)u32(0x7F800000)
	res = reader_scroll(&r, inf, .Pixels)
	testing.expect(t, !res.consumed)
	// Oversized viewport: both directions blocked.
	reader_go_to_page(&r, 0)
	reader_set_bounds(&r, true, Rect{0, 0, 1000, 100000})
	testing.expect(t, !reader_can_scroll(&r, .Up) && !reader_can_scroll(&r, .Down))
	// Without bounds the viewport height is zero.
	reader_set_bounds(&r, false, {})
	testing.expect(t, reader_can_scroll(&r, .Down))
}

@(test)
test_single_layout_scroll_and_keys :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	defer reader_release(&r)
	reader_set_layout(&r, .Single)
	reader_go_to_page(&r, 2)
	testing.expect_value(t, reader_snapshot(&r).scroll_y, S2)
	testing.expect(t, !reader_can_scroll(&r, .Up))
	testing.expect(t, reader_can_scroll(&r, .Down))
	res := reader_scroll(&r, -10000, .Pixels)
	testing.expect(t, res.consumed)
	// Limit is S(3) - h inside the single page; no PageChanged because the page is the same.
	testing.expect_value(t, reader_snapshot(&r).scroll_y, S3 - 500)
	expect_no_event(t, &res)
	testing.expect(t, !reader_scroll(&r, -10, .Pixels).consumed)

	// Keys: only focused Single, lowercase pageup/pagedown, bounded by [lo, hi); the key
	// always propagates.
	k := reader_key(&r, "pagedown", false)
	testing.expect(t, k.propagate && !k.navigated)
	k = reader_key(&r, "PageDown", true)
	testing.expect(t, k.propagate && !k.navigated)
	k = reader_key(&r, "pagedown", true)
	testing.expect(t, k.propagate && k.navigated)
	testing.expect_value(t, k.event.kind, Event_Kind.Page_Changed)
	testing.expect_value(t, k.event.pageno, u32(3))
	testing.expect_value(t, reader_snapshot(&r).scroll_y, S3)
	reader_set_range(&r, 3, 4)
	testing.expect(t, !reader_key(&r, "pagedown", true).navigated)
	testing.expect(t, !reader_key(&r, "pageup", true).navigated)
	reader_set_range(&r, 0, 5)
	k = reader_key(&r, "pageup", true)
	testing.expect_value(t, k.event.pageno, u32(2))
	// Continuous never jumps.
	reader_set_layout(&r, .Continuous)
	k = reader_key(&r, "pageup", true)
	testing.expect(t, k.propagate && !k.navigated)
	testing.expect_value(t, reader_snapshot(&r).cur, u32(2))
}

@(test)
test_zoom_anchor :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	defer reader_release(&r)
	// Top slot 1 with offset 84 at 100 percent; at 200 percent the first slot is 1616 high
	// and the offset doubles. Zoom emits no PageChanged and forces no clamp.
	reader_scroll(&r, -900, .Pixels)
	testing.expect_value(t, reader_snapshot(&r).scroll_y, f32(900))
	testing.expect_value(t, reader_set_zoom(&r, 200), Error.None)
	s := reader_snapshot(&r)
	testing.expect_value(t, s.zoom, u32(200))
	testing.expect_value(t, s.scroll_y, f32(1616 + 168))
	testing.expect_value(t, s.cur, u32(1))
	// Clamping.
	reader_set_zoom(&r, 10)
	testing.expect_value(t, reader_snapshot(&r).zoom, u32(25))
	reader_set_zoom(&r, 999)
	testing.expect_value(t, reader_snapshot(&r).zoom, u32(400))
	// The page rectangle uses 600 * zoom / 100 and the slot minus its gap.
	r0 := page_rect(&r.hmap, 400, 0, 0, Rect{0, 0, 1000, 500})
	testing.expect_value(t, r0.width, f32(2400))
	testing.expect_value(t, r0.height, f32(3200))
	// Round trip keeps a slot-aligned position exact.
	reader_go_to_page(&r, 2)
	reader_set_zoom(&r, 100)
	testing.expect_value(t, reader_snapshot(&r).scroll_y, S2)
}

@(test)
test_highlights_deep_copy :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	defer reader_release(&r)
	rects := [2]page.Norm_Rect{{100, 100, 200, 200}, {300, 300, 400, 400}}
	hs := [1]page.Page_Highlight{{id = 1, page = 0, rects = rects[:], rgba = {1, 0.5, 0, 0.4}}}
	testing.expect_value(t, reader_set_highlights(&r, hs[:]), Error.None)
	rects[0] = page.Norm_Rect{9, 9, 9, 9}
	testing.expect_value(t, r.highlights[0].rects[0], page.Norm_Rect{100, 100, 200, 200})
	testing.expect_value(t, r.highlights[0].rects[1], page.Norm_Rect{300, 300, 400, 400})
	// An invalid replacement is rejected atomically.
	bad := [1]page.Page_Highlight{{id = 2, rects = rects[:], rgba = {1, 2, 0, 1}}}
	testing.expect_value(t, reader_set_highlights(&r, bad[:]), Error.Bad_Input)
	testing.expect_value(t, len(r.highlights), 1)
	testing.expect_value(t, r.highlights[0].id, u64(1))
	testing.expect_value(t, reader_set_highlights(&r, nil), Error.None)
	testing.expect_value(t, len(r.highlights), 0)
}

// ---------------------------------------------------------------------------
// Pointer input and selection

// Page 0 at scroll zero in the std layout occupies x 200..800 and y 0..800.
@(private = "file")
at :: proc(nx, ny: f32) -> [2]f32 {
	return {200 + 600 * nx, 800 * ny}
}

@(test)
test_browse_focus_and_gap :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 1000) {
		return
	}
	defer reader_release(&r)
	// Browse requests focus but starts nothing.
	res := reader_mouse_down(&r, at(0.5, 0.25))
	testing.expect(t, res.focus && !res.consumed)
	testing.expect(t, !reader_snapshot(&r).drag_active)
	reader_set_tool(&r, .Lasso)
	// A point in the 16-point gap between slots hits no page.
	res = reader_mouse_down(&r, {500, 808})
	testing.expect(t, res.focus && !res.consumed)
	testing.expect(t, !reader_snapshot(&r).drag_active)
	// Outside the reader rectangle.
	res = reader_mouse_down(&r, {500, 1500})
	testing.expect(t, !res.consumed)
	// Hidden readers never start input.
	reader_set_visible(&r, false)
	res = reader_mouse_down(&r, at(0.5, 0.25))
	testing.expect(t, !res.consumed)
	reader_set_visible(&r, true)
	res = reader_mouse_down(&r, at(0.5, 0.25))
	testing.expect(t, res.consumed && res.invalidate && res.focus)
	snap := reader_snapshot(&r)
	testing.expect(t, snap.drag_active)
	testing.expect_value(t, snap.drag_points[0], page.Norm_Pt{5000, 2500})
	testing.expect_value(t, len(snap.drag_points), 2)
}

@(test)
test_text_drag_selection :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 1000) {
		return
	}
	defer reader_release(&r)
	reader_set_tool(&r, .Text_Drag)
	// (1250, 1250) .. (2500, 2500) covers the word "Alpha" (and so its sentence).
	for reversed in 0 ..< 2 {
		a, b := at(0.125, 0.125), at(0.25, 0.25)
		if reversed == 1 {
			a, b = b, a
		}
		testing.expect(t, reader_mouse_down(&r, a).consumed)
		mv := reader_mouse_move(&r, b)
		testing.expect(t, mv.consumed && mv.invalidate)
		snap := reader_snapshot(&r)
		testing.expect_value(t, len(snap.drag_points), 2)
		up := reader_mouse_up(&r)
		testing.expect(t, up.consumed && up.invalidate)
		testing.expect_value(t, up.event.kind, Event_Kind.Selection_Extracted)
		testing.expect_value(t, up.event.pageno, u32(0))
		sel := &up.event.selection
		testing.expect_value(t, sel.source_rev, FIXTURE_ID)
		testing.expect_value(t, sel.abs_page, u32(0))
		testing.expect(t, sel.embed_id == nil)
		testing.expect(t, strings.contains(sel.text, "Alpha"), sel.text)
		testing.expect(t, len(sel.rects) >= 1)
		testing.expect(t, !reader_snapshot(&r).drag_active, "up ends the capture")
		// The source leases expired, the owned event is still readable.
		testing.expect_value(t, e.fx.text_acq, e.fx.text_rel)
		testing.expect_value(t, e.fx.reg_acq, e.fx.reg_rel)
		event_destroy(&up.event)
	}
	// A second up is not consumed.
	testing.expect(t, !reader_mouse_up(&r).consumed)
	// Outside moves clamp: (1250,1250) -> far outside = (0,0) rectangle overlapping Alpha.
	reader_mouse_down(&r, at(0.125, 0.125))
	reader_mouse_move(&r, {-5000, -5000})
	snap := reader_snapshot(&r)
	testing.expect_value(t, snap.drag_points[1], page.Norm_Pt{0, 0})
	up := reader_mouse_up(&r)
	testing.expect_value(t, up.event.kind, Event_Kind.Selection_Extracted)
	event_destroy(&up.event)
	// A degenerate polygon is consumed and invalidated but emits nothing.
	reader_mouse_down(&r, at(0.5, 0.5))
	up = reader_mouse_up(&r)
	testing.expect(t, up.consumed && up.invalidate)
	expect_no_event(t, &up)
}

@(test)
test_empty_and_image_selection :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 1000) {
		return
	}
	defer reader_release(&r)
	reader_set_tool(&r, .Text_Drag)
	// A valid polygon over blank page area is a hit with an empty selection.
	reader_mouse_down(&r, at(0.625, 0.625))
	reader_mouse_move(&r, at(0.875, 0.875))
	up := reader_mouse_up(&r)
	testing.expect_value(t, up.event.kind, Event_Kind.Selection_Extracted)
	testing.expect_value(t, up.event.selection.text, "")
	testing.expect_value(t, len(up.event.selection.image_regions), 0)
	event_destroy(&up.event)
	// Page 2 has an image region at 6000..9000 and no words there.
	reader_go_to_page(&r, 2)
	p2 := [2]f32{200 + 600 * 0.625, 600 * 0.625}
	p3 := [2]f32{200 + 600 * 0.875, 600 * 0.875}
	testing.expect(t, reader_mouse_down(&r, p2).consumed)
	reader_mouse_move(&r, p3)
	up = reader_mouse_up(&r)
	testing.expect_value(t, up.event.kind, Event_Kind.Selection_Extracted)
	testing.expect_value(t, up.event.pageno, u32(2))
	testing.expect_value(t, up.event.selection.text, "")
	testing.expect_value(t, len(up.event.selection.image_regions), 1)
	testing.expect_value(t,up.event.region,page.Norm_Rect{6250,6250,8750,8750})
	scratch: [1]page.Norm_Rect
	feedback := selection_rects(&up.event,&scratch)
	testing.expect(t,len(feedback) == 1 && feedback[0] == up.event.region)
	testing.expect(t,up.event.selection.crop_rect == nil)
	event_destroy(&up.event)
	// Page 3 has no text layer at all.
	reader_go_to_page(&r, 3)
	testing.expect(t, reader_mouse_down(&r, {500, 100}).consumed)
	reader_mouse_move(&r, {600, 300})
	up = reader_mouse_up(&r)
	testing.expect_value(t, up.event.kind, Event_Kind.Selection_Extracted)
	event_destroy(&up.event)
	testing.expect_value(t, e.fx.text_acq, e.fx.text_rel)
	testing.expect_value(t, e.fx.reg_acq, e.fx.reg_rel)
}

@(test)
test_lasso_cancellation_rules :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 1000) {
		return
	}
	defer reader_release(&r)
	reader_set_tool(&r, .Lasso)
	reader_mouse_down(&r, at(0.1, 0.1))
	reader_mouse_move(&r, at(0.9, 0.1))
	reader_mouse_move(&r, at(0.9, 0.9))
	snap := reader_snapshot(&r)
	testing.expect_value(t, len(snap.drag_points), 4)
	up := reader_mouse_up(&r)
	testing.expect_value(t, up.event.kind, Event_Kind.Selection_Extracted)
	event_destroy(&up.event)

	// Every tool assignment cancels.
	reader_mouse_down(&r, at(0.1, 0.1))
	reader_set_tool(&r, .Lasso)
	testing.expect(t, !reader_snapshot(&r).drag_active)
	testing.expect(t, !reader_mouse_up(&r).consumed)
	// Hiding cancels.
	reader_mouse_down(&r, at(0.1, 0.1))
	reader_set_visible(&r, false)
	testing.expect(t, !reader_snapshot(&r).drag_active)
	reader_set_visible(&r, true)
	// Excluding the anchor from the range cancels.
	reader_mouse_down(&r, at(0.1, 0.1))
	reader_set_range(&r, 1, 5)
	testing.expect(t, !reader_snapshot(&r).drag_active)
	// Release cancels and a released reader starts nothing.
	reader_set_range(&r, 0, 5)
	reader_mouse_down(&r, at(0.1, 0.1))
	testing.expect(t, reader_snapshot(&r).drag_active)
	reader_release(&r)
	testing.expect_value(t, reader_mouse_down(&r, at(0.1, 0.1)).err, Error.Released)
	testing.expect(t, !reader_snapshot(&r).drag_active)
}

@(test)
position_roundtrip :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t,&e,5)
	defer env_destroy(t,&e)
	if !ok {return}
	r: Reader
	if !new_reader(t,&e,&r,500) {return}
	defer reader_release(&r)
	reader_scroll(&r,-900.25,.Pixels)
	pos,valid := reader_position(&r)
	testing.expect(t,valid && pos == Position{1,100,84.25})
	testing.expect(t,reader_go_to_page(&r,0))
	testing.expect_value(t,reader_restore_position(&r,pos),Error.None)
	testing.expect_value(t,reader_snapshot(&r).scroll_y,f32(900.25))
	testing.expect_value(t,reader_set_zoom(&r,200),Error.None)
	testing.expect(t,reader_go_to_page(&r,3))
	testing.expect_value(t,reader_restore_position(&r,pos),Error.None)
	testing.expect_value(t,reader_snapshot(&r).scroll_y,f32(1616+168.5))
	for bad in ([4]Position{{5,100,0},{0,0,0},{1,401,0},{1,100,-1}}) {
		testing.expect_value(t,reader_restore_position(&r,bad),Error.Bad_Input)
		testing.expect_value(t,reader_snapshot(&r).scroll_y,f32(1616+168.5))
	}
	testing.expect_value(t,reader_set_zoom(&r,100),Error.None)
	testing.expect_value(t,reader_restore_position(&r,{1,25,300}),Error.None)
	y := reader_snapshot(&r).scroll_y
	testing.expect(t,y < S2 && y > S2-1)
	testing.expect_value(t,reader_set_layout(&r,.Single),Error.None)
	testing.expect_value(t,reader_restore_position(&r,pos),Error.None)
	testing.expect_value(t,reader_snapshot(&r).scroll_y,S1)
	testing.expect_value(t,reader_set_range(&r,2,5),Error.None)
	testing.expect_value(t,reader_restore_position(&r,pos),Error.Bad_Input)
}
