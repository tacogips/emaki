#+test
#+build darwin
package pdf_reader

// Independent differential, boundary and allocation tests. They avoid the production helpers
// as oracles: visible ranges are checked against linear scans and the membership theorem of
// design.md (S(i) < t and y < S(i+1)), range normalization against its definition, the wheel
// against the scroll limits and the top-slot rule. Everything runs headless (no Metal).

import "core:testing"
import hm "../heightmap"
import page "../page"
import pc "../pdf_cache"
import vp "../pdf_viewport"

@(private = "file")
diff_nan :: proc() -> f32 {
	return transmute(f32)u32(0x7fc00000)
}

@(private = "file")
diff_pt :: proc(nx, ny: f32) -> [2]f32 {
	// Page 0 of the fixture is 600 x 800 centered in a 1000-wide reader.
	return {200 + 600 * nx, 800 * ny}
}

// Largest slot index in [0, n) whose start (i * h) is at or below x; 0 when none.
@(private = "file")
diff_last_le :: proc(n: u32, h, x: f32) -> u32 {
	r := u32(0)
	for i in 0 ..< n {
		if f32(i) * h <= x {
			r = i
		}
	}
	return r
}

@(private = "file")
diff_oracle_visible :: proc(n: u32, h, y, vh: f32) -> (first, end: u32) {
	if n == 0 || vh <= 0 {
		return 0, 0
	}
	yy := max(y, 0)
	total := f32(n) * h
	t := min(yy + vh, total)
	first = diff_last_le(n, h, yy)
	if t >= total {
		end = n
	} else {
		j := diff_last_le(n, h, t)
		end = j if f32(j) * h >= t else j + 1
	}
	end = min(max(end, first), n)
	return
}

@(test)
test_diff_visible_pages_against_linear_scan :: proc(t: ^testing.T) {
	checked := 0
	for n in ([?]u32{0, 1, 2, 5}) {
		for h in ([?]f32{1, 7, 100}) {
			m: hm.Heightmap
			hm.init(&m, h)
			hm.set_line_count(&m, uint(n))
			total := f32(n) * h

			ys := make([dynamic]f32, 0, 64, context.temp_allocator)
			append(&ys, -3, 0, 1, total - 1, total + 1, 5000)
			for i in 0 ..= n {
				s := f32(i) * h
				append(&ys, s - 1, s, s + 1)
			}
			vhs := make([dynamic]f32, 0, 16, context.temp_allocator)
			append(&vhs, 0, -1, 1, h - 1, h, h + 1, 2 * h, 3 * h, total, total + 1)

			for y in ys {
				for vh in vhs {
					f, e := visible_pages(&m, y, vh)
					wf, we := diff_oracle_visible(n, h, y, vh)
					if !testing.expectf(t, [2]u32{f, e} == [2]u32{wf, we}, "n=%d h=%v y=%v vh=%v: got [%d,%d) want [%d,%d)", n, h, y, vh, f, e, wf, we) {
						continue
					}
					checked += 1
					// Bounds: 0 <= first <= end <= N.
					testing.expect(t, f <= e && e <= n)
					// Membership theorem for a positive height and y below the total.
					yy := max(y, 0)
					if vh > 0 && n > 0 && yy < total {
						tt := min(yy + vh, total)
						for i in 0 ..< n {
							member := f32(i) * h < tt && yy < f32(i + 1) * h
							in_window := i >= f && i < e
							if !testing.expectf(t, member == in_window, "n=%d h=%v y=%v vh=%v slot %d: member=%v window=%v", n, h, y, vh, i, member, in_window) {
								break
							}
						}
					}
				}
			}
			hm.destroy(&m)
		}
	}
	testing.expect(t, checked > 500, "the sweep ran")
}

@(test)
test_diff_visible_pages_mixed_heights :: proc(t: ^testing.T) {
	// Slots 10, 1, 25, 3: starts 0, 10, 11, 36, total 39.
	m: hm.Heightmap
	hm.init(&m, 1)
	defer hm.destroy(&m)
	hm.set_line_count(&m, 4)
	hm.set_text_heights(&m, []hm.Text_Update{{line = 0, height = 10}, {line = 2, height = 25}, {line = 3, height = 3}})
	starts := [5]f32{0, 10, 11, 36, 39}
	for i in 0 ..< 5 {
		testing.expect_value(t, hm.line_start(&m, uint(i)), starts[i])
	}
	for y: f32 = 0; y < 39; y += 1 {
		for vh: f32 = 1; vh <= 45; vh += 1 {
			f, e := visible_pages(&m, y, vh)
			tt := min(y + vh, 39)
			for i in 0 ..< 4 {
				member := starts[i] < tt && y < starts[i + 1]
				if !testing.expectf(t, member == (u32(i) >= f && u32(i) < e), "y=%v vh=%v slot %d window [%d,%d)", y, vh, i, f, e) {
					return
				}
			}
		}
	}
}

@(test)
test_diff_normalize_range_exhaustive :: proc(t: ^testing.T) {
	for count in 0 ..= u32(4) {
		for start in 0 ..= u32(6) {
			for end in 0 ..= u32(6) {
				lo, hi := normalize_range(start, end, count)
				ok := lo <= hi && hi <= count && hi == min(end, count) && lo == min(start, hi)
				if !testing.expectf(t, ok, "count=%d [%d,%d) -> [%d,%d)", count, start, end, lo, hi) {
					return
				}
				// A proper request inside the document is preserved exactly.
				if start < end && end <= count {
					testing.expect_value(t, [2]u32{lo, hi}, [2]u32{start, end})
				}
				// The sentinel is never a member of its own range.
				if lo == hi {
					testing.expect(t, !in_range(lo, lo, hi))
				}
			}
		}
	}
	// u32 extremes never wrap.
	lo, hi := normalize_range(max(u32), max(u32), 3)
	testing.expect_value(t, [2]u32{lo, hi}, [2]u32{3, 3})
	lo, hi = normalize_range(0, max(u32), 3)
	testing.expect_value(t, [2]u32{lo, hi}, [2]u32{0, 3})
	testing.expect(t, !in_range(max(u32), 0, max(u32)))
}

@(test)
test_diff_lod_pixels_properties :: proc(t: ^testing.T) {
	for w in ([?]f32{0.5, 1, 99, 600, 3000, 6000}) {
		for h in ([?]f32{1, 100, 800, 6000, 1e6}) {
			for scale in ([?]f32{1, 1.5, 2, 3}) {
				px := lod_pixels(w, h, scale)
				ideal := vp.page_lod_width(w, scale)
				cap_px := f32(4096)
				if h > w {
					cap_px = 4096 * w / h
				}
				ceil_cap := max(u32(cap_px), 1)
				if !testing.expectf(t, px >= 1 && px <= ideal && px <= ceil_cap && px <= 4096, "w=%v h=%v s=%v: px=%d ideal=%d cap=%d", w, h, scale, px, ideal, ceil_cap) {
					return
				}
				// The result is exactly the smaller of the two limits.
				testing.expect_value(t, px, min(ideal, ceil_cap))
			}
		}
	}
}

@(test)
test_diff_set_bounds_validation :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 3)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 400) {
		return
	}
	defer reader_release(&r)
	good := reader_snapshot(&r).bounds
	inf := max(f32) * 2
	bad := [?]Rect {
		{diff_nan(), 0, 10, 10},
		{0, diff_nan(), 10, 10},
		{0, 0, diff_nan(), 10},
		{0, 0, 10, diff_nan()},
		{0, 0, -1, 10},
		{0, 0, 10, -1},
		{0, 0, inf, 10},
		{max(f32), 0, max(f32), 10}, // the sum overflows
		{0, max(f32), 10, max(f32)},
	}
	for b, i in bad {
		testing.expect_value(t, reader_set_bounds(&r, true, b), Error.Bad_Input)
		s := reader_snapshot(&r)
		if !testing.expectf(t, s.has_bounds && s.bounds == good, "case %d changed the bounds", i) {
			return
		}
	}
	// Zero area is accepted but draws and demands nothing.
	testing.expect_value(t, reader_set_bounds(&r, true, Rect{0, 0, 0, 0}), Error.None)
	tk, err := reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ticket_leases(tk), 0)
	testing.expect_value(t, len(reader_snapshot(&r).demand), 0)
	testing.expect(t, ticket_abort(tk))
	// Removing the bounds is valid and stays silent.
	testing.expect_value(t, reader_set_bounds(&r, false, Rect{1, 2, 3, 4}), Error.None)
	s := reader_snapshot(&r)
	testing.expect(t, !s.has_bounds)
	testing.expect_value(t, s.bounds, Rect{})
}

@(test)
test_diff_wheel_sequence_model :: proc(t: ^testing.T) {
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
	seed := u32(12345)
	changes := 0
	for step in 0 ..< 400 {
		seed = seed * 1664525 + 1013904223
		raw := f32(int((seed >> 8) % 3001) - 1500) // [-1500, 1500]
		unit := Scroll_Unit.Pixels
		if (seed >> 4) & 3 == 0 {
			unit = .Lines
			raw = f32(int((seed >> 8) % 41) - 20)
		}
		before := reader_snapshot(&r)
		delta := raw * PIXELS_PER_LINE if unit == .Lines else raw
		// Oracle: may scroll up when above the first slot, down when the window end is above
		// the last slot end; blocked input is neither consumed nor applied.
		h := before.bounds.height
		total := before.total_height
		can := before.scroll_y > 0 if delta > 0 else before.scroll_y + h < total
		res := reader_scroll(&r, raw, unit)
		after := reader_snapshot(&r)
		if !testing.expectf(t, res.err == .None && res.consumed == can, "step %d delta=%v: consumed=%v can=%v", step, delta, res.consumed, can) {
			return
		}
		if !can {
			testing.expect_value(t, after.scroll_y, before.scroll_y)
			testing.expect_value(t, res.event.kind, Event_Kind.None)
			continue
		}
		low: f32 = 0
		high := max(total - h, low)
		want := min(max(before.scroll_y - delta, low), high)
		testing.expectf(t, after.scroll_y == want, "step %d: scroll %v want %v", step, after.scroll_y, want)
		// The current page is the top slot, found by a scan over the exact starts.
		top := u32(0)
		for i in 0 ..< u32(5) {
			if hm.line_start(&r.hmap, uint(i)) <= after.scroll_y {
				top = i
			}
		}
		testing.expect_value(t, after.cur, top)
		if top != before.cur {
			changes += 1
			testing.expect_value(t, res.event.kind, Event_Kind.Page_Changed)
			testing.expect_value(t, res.event.pageno, top)
		} else {
			testing.expect_value(t, res.event.kind, Event_Kind.None)
		}
		testing.expect(t, res.invalidate)
	}
	testing.expect(t, changes > 4, "the sequence crossed page boundaries")
}

@(test)
test_diff_single_keys_exhaustive_ranges :: proc(t: ^testing.T) {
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
	for lo in 0 ..= u32(5) {
		for hi in 0 ..= u32(6) {
			reader_set_range(&r, lo, hi)
			nlo, nhi := normalize_range(lo, hi, 5)
			for p in nlo ..< nhi {
				for key in ([?]string{"pageup", "pagedown", "PageUp", "Down", ""}) {
					reader_go_to_page(&r, p)
					res := reader_key(&r, key, true)
					want_nav := (key == "pagedown" && p + 1 < nhi) || (key == "pageup" && p > nlo)
					if !testing.expectf(t, res.propagate && res.navigated == want_nav, "range [%d,%d) page %d key %q: navigated=%v want %v", nlo, nhi, p, key, res.navigated, want_nav) {
						return
					}
					cur := reader_snapshot(&r).cur
					if want_nav {
						want := p + 1 if key == "pagedown" else p - 1
						testing.expect_value(t, cur, want)
						testing.expect_value(t, res.event.pageno, want)
						testing.expect_value(t, res.event.kind, Event_Kind.Page_Changed)
					} else {
						testing.expect_value(t, cur, p)
						testing.expect_value(t, res.event.kind, Event_Kind.None)
					}
					testing.expect(t, in_range(cur, nlo, nhi), "navigation never leaves the range")
				}
			}
		}
	}
}

@(test)
test_diff_released_reader_is_inert :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 3)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	reader_set_tool(&r, .Lasso)
	testing.expect(t, reader_mouse_down(&r, diff_pt(0.25, 0.25)).consumed)
	testing.expect(t, reader_release(&r))
	s := reader_snapshot(&r)
	testing.expect(t, s.released && !s.subscribed && !s.has_consumer && !s.drag_active)
	testing.expect_value(t, reader_set_layout(&r, .Single), Error.Released)
	testing.expect_value(t, reader_set_tool(&r, .Browse), Error.Released)
	testing.expect_value(t, reader_set_prefetch(&r, false), Error.Released)
	testing.expect_value(t, reader_set_bounds(&r, true, Rect{0, 0, 1, 1}), Error.Released)
	testing.expect_value(t, reader_set_range(&r, 0, 1), Error.Released)
	testing.expect_value(t, reader_set_zoom(&r, 50), Error.Released)
	testing.expect_value(t, reader_set_highlights(&r, nil), Error.Released)
	testing.expect_value(t, reader_set_visible(&r, false), Error.Released)
	testing.expect_value(t, reader_mouse_down(&r, diff_pt(0.5, 0.5)).err, Error.Released)
	testing.expect_value(t, reader_mouse_move(&r, diff_pt(0.5, 0.5)).err, Error.Released)
	testing.expect_value(t, reader_mouse_up(&r).err, Error.Released)
	testing.expect_value(t, reader_scroll(&r, 5, .Pixels).err, Error.Released)
	testing.expect_value(t, reader_key(&r, "pagedown", true).err, Error.Released)
	testing.expect(t, !reader_go_to_page(&r, 1))
	testing.expect(t, !reader_can_scroll(&r, .Down))
	testing.expect(t, !reader_unsubscribe(&r))
	// A late registry notification and a second release change nothing.
	reader_notify(&r)
	testing.expect_value(t, reader_snapshot(&r).notifications, 0)
	testing.expect(t, !reader_release(&r))
	testing.expect_value(t, e.reg.consumer_releases, 1)
	testing.expect_value(t, pc.consumer_count(pc.cache_core(&e.cache)), 0)
}

@(test)
test_diff_hide_cancels_drag_and_blocks_input :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 3)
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
	testing.expect(t, reader_mouse_down(&r, diff_pt(0.25, 0.25)).consumed)
	testing.expect(t, reader_snapshot(&r).drag_active)
	testing.expect_value(t, reader_set_visible(&r, false), Error.None)
	s := reader_snapshot(&r)
	testing.expect(t, !s.visible && !s.drag_active && s.subscribed, "hiding cancels the drag and keeps the subscription")
	testing.expect_value(t, len(s.demand), 0)
	// While hidden a press still asks for focus but never starts a drag.
	res := reader_mouse_down(&r, diff_pt(0.25, 0.25))
	testing.expect(t, res.focus && !res.consumed && !res.invalidate)
	testing.expect(t, !reader_snapshot(&r).drag_active)
	// Moves and ups without a drag are ignored and emit nothing.
	testing.expect(t, !reader_mouse_move(&r, diff_pt(0.5, 0.5)).consumed)
	up := reader_mouse_up(&r)
	testing.expect(t, !up.consumed && up.event.kind == .None)
	// Showing restores visibility but publishes no demand by itself.
	testing.expect_value(t, reader_set_visible(&r, true), Error.None)
	testing.expect_value(t, len(reader_snapshot(&r).demand), 0)
	testing.expect(t, reader_mouse_down(&r, diff_pt(0.25, 0.25)).consumed)
	testing.expect(t, reader_mouse_up(&r).consumed)
}

@(test)
test_diff_range_change_cancels_excluded_drag :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 4)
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
	testing.expect(t, reader_mouse_down(&r, diff_pt(0.25, 0.25)).consumed)
	// The anchor page 0 stays in range: the drag survives.
	reader_set_range(&r, 0, 2)
	testing.expect(t, reader_snapshot(&r).drag_active)
	// The anchor leaves the range: the drag is cancelled and the up does nothing.
	reader_set_range(&r, 1, 4)
	s := reader_snapshot(&r)
	testing.expect(t, !s.drag_active)
	testing.expect_value(t, s.cur, u32(1))
	testing.expect_value(t, s.scroll_y, S1)
	up := reader_mouse_up(&r)
	testing.expect(t, !up.consumed && up.event.kind == .None)
}

@(test)
test_diff_highlight_replacement_is_atomic :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 3)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	defer reader_release(&r)
	rects := [1]page.Norm_Rect{{10, 20, 30, 40}}
	good := [1]page.Page_Highlight{{id = 1, page = 0, rects = rects[:], rgba = {1, 0, 0, 0.5}}}
	testing.expect_value(t, reader_set_highlights(&r, good[:]), Error.None)
	// The copy is deep: mutating the caller's rectangles does not reach the reader.
	rects[0] = page.Norm_Rect{9000, 9000, 9500, 9500}
	testing.expect_value(t, r.highlights[0].rects[0], page.Norm_Rect{10, 20, 30, 40})
	// A replacement with one bad color (out of range or NaN) changes nothing.
	for bad_alpha in ([?]f32{1.5, -0.1, diff_nan()}) {
		mixed := [2]page.Page_Highlight {
			{id = 2, page = 1, rects = rects[:], rgba = {0, 1, 0, 1}},
			{id = 3, page = 2, rects = rects[:], rgba = {0, 0, 1, bad_alpha}},
		}
		testing.expect_value(t, reader_set_highlights(&r, mixed[:]), Error.Bad_Input)
		testing.expect_value(t, len(r.highlights), 1)
		testing.expect_value(t, r.highlights[0].id, good[0].id)
		testing.expect_value(t, r.highlights[0].rects[0], page.Norm_Rect{10, 20, 30, 40})
	}
	// Clearing is valid; the tracking allocator reports leaks at teardown.
	testing.expect_value(t, reader_set_highlights(&r, nil), Error.None)
	testing.expect_value(t, len(r.highlights), 0)
}

@(test)
test_diff_zoom_clamps_and_keeps_anchor :: proc(t: ^testing.T) {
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
	testing.expect_value(t, reader_set_zoom(&r, 10), Error.None)
	testing.expect_value(t, reader_snapshot(&r).zoom, u32(25))
	testing.expect_value(t, reader_set_zoom(&r, 999), Error.None)
	testing.expect_value(t, reader_snapshot(&r).zoom, u32(400))
	testing.expect_value(t, reader_set_zoom(&r, 100), Error.None)
	// Offset 100 into page 1 doubles with the zoom; the top slot start moves with the layout.
	reader_go_to_page(&r, 1)
	r.scroll_y = S1 + 100
	testing.expect_value(t, reader_set_zoom(&r, 200), Error.None)
	s := reader_snapshot(&r)
	new_s1 := hm.line_start(&r.hmap, 1)
	testing.expect_value(t, new_s1, f32(1616)) // page 0: 800 * 200 / 100 + 16
	testing.expect_value(t, s.scroll_y, new_s1 + 200)
	// A same-percent request re-anchors to the identical position.
	testing.expect_value(t, reader_set_zoom(&r, 200), Error.None)
	testing.expect_value(t, reader_snapshot(&r).scroll_y, new_s1 + 200)
	// Setters stay silent: the current page is untouched by zoom.
	testing.expect_value(t, s.cur, u32(1))
}

@(test)
test_diff_allocation_denied_everywhere :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	// build_map: the staging array is the only injected allocation; failure is reported and
	// nothing is published.
	e.rd_fa.deny = true
	_, merr := build_map(fixture_source(&e.fx), 5, 100, e.rd_alloc)
	testing.expect_value(t, merr, Error.Allocation)
	// reader_init fails cleanly: no consumer, no subscription, no leak.
	r: Reader
	err := reader_init(&r, &e.cache, &e.reg, fixture_source(&e.fx), e.rd_alloc)
	testing.expect_value(t, err, Error.Allocation)
	disarm(&e.rd_fa)
	testing.expect_value(t, pc.consumer_count(pc.cache_core(&e.cache)), 0)
	subs, _, _ := registry_pending(&e.reg)
	testing.expect_value(t, subs, 0)
}

@(test)
test_diff_repeated_lifecycle_has_no_leaks :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	rects := [2]page.Norm_Rect{{100, 100, 200, 200}, {300, 300, 400, 400}}
	hs := [1]page.Page_Highlight{{id = 1, page = 0, rects = rects[:], rgba = {1, 0.5, 0, 0.4}}}
	for i in 0 ..< 12 {
		r: Reader
		if !new_reader(t, &e, &r, 1000) {
			return
		}
		reader_set_zoom(&r, u32(50 + i * 25))
		reader_set_highlights(&r, hs[:])
		reader_set_tool(&r, .Lasso if i % 2 == 0 else .Text_Drag)
		reader_set_layout(&r, .Single if i % 3 == 0 else .Continuous)
		reader_mouse_down(&r, diff_pt(0.2, 0.2))
		reader_mouse_move(&r, diff_pt(0.5, 0.3))
		reader_mouse_move(&r, diff_pt(0.4, 0.6))
		res := reader_mouse_up(&r)
		testing.expect_value(t, res.err, Error.None)
		event_destroy(&res.event)
		tk, err := reader_prepare(&r, nil, std_params(), e.alloc)
		testing.expect_value(t, err, Error.None)
		ticket_abort(tk)
		// Release with an active drag and with demand still published.
		reader_mouse_down(&r, diff_pt(0.2, 0.2))
		testing.expect(t, reader_release(&r))
	}
	settle(t, &e)
	testing.expect_value(t, e.reg.live_tickets, 0)
	testing.expect_value(t, e.reg.live_leases, 0)
	testing.expect_value(t, e.reg.consumer_releases, 12)
	testing.expect_value(t, pc.consumer_count(pc.cache_core(&e.cache)), 0)
}
