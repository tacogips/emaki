#+build darwin
#+test
package hop

// Round-2 Metal and controller tests (real offscreen GPU readback):
//   * viewport / logical-size / clip invalidation across metalview.prepare
//   * heightmap block gaps (rows below a gap, unchanged gap pixels)
//   * overlapping badges: the nearest label wins across batch flushes
//   * a badge-only control (invisible ink) against the inked frame, with a custom
//     style and multibyte label keys
//   * allocation failures swept through every overlay allocation
// Missing Metal is an unverified check, not a pass.

import "core:math"
import "core:mem"
import "core:testing"
import "../editor"
import mv "../metalview"
import ui "../../vendor/gekko/ui"
import "../heightmap"

// ---- staleness across prepare ---------------------------------------------------------

// metalview.geometry_fresh compares the whole parameter set, so after the host calls
// prepare with narrowed / shifted / shrunk parameters the view itself is fresh. The labels
// were placed against the old clip: the controller must still treat them as stale.
@(test)
test_viewport_logical_and_clip_changes_across_prepare_invalidate :: proc(t: ^testing.T) {
	Case :: enum {
		Narrow_Viewport,
		Shift_Viewport,
		Shrink_Logical,
	}
	for c in Case {
		h: Harness
		src := "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda\nmu nu xi omicron pi rho sigma tau upsilon phi chi psi omega"
		if !harness_init(t, &h, src, "abc") {return}
		defer harness_destroy(&h)
		p := params_for(400, 100, 1)
		if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {return}
		_, err := controller_start(&h.ctl, .Word, p)
		testing.expect_value(t, err, Error.None)
		if !testing.expect_value(t, controller_phase(&h.ctl), Phase.Choosing) {return}
		testing.expect(t, !controller_stale(&h.ctl, p), "fresh before any change")

		pp := p
		switch c {
		case .Narrow_Viewport:
			pp.viewport = ui.Rect{0, 0, 120, 100}
		case .Shift_Viewport:
			pp.viewport = ui.Rect{0, 20, 400, 80}
		case .Shrink_Logical:
			pp.logical = {250, 100}
			pp.pixels = {250, 100}
		}
		bounds_before := p.bounds
		testing.expect_value(t, pp.bounds, bounds_before) // the placement bounds are unchanged
		if !testing.expect_value(t, mv.prepare(&h.view, pp), mv.Error.None) {return}
		testing.expect(t, mv.geometry_fresh(&h.view, pp), "the view itself is fresh for the new parameters")
		testing.expect(t, controller_stale(&h.ctl, pp), "labels placed against another clip are stale")

		sel := editor.engine_selection(&h.eng)
		out, ferr := controller_feed(&h.ctl, 'a', pp)
		testing.expect_value(t, ferr, Error.None)
		testing.expect(t, out.handled && out.redraw, "the key is consumed and the labels are removed")
		testing.expect_value(t, out.result.kind, Result_Kind.Cancel)
		testing.expect_value(t, out.result.reason, Cancel_Reason.Stale)
		testing.expect_value(t, controller_phase(&h.ctl), Phase.Idle)
		testing.expect_value(t, editor.engine_selection(&h.eng), sel)
	}
	// controller_sync and controller_encode drop it as well
	h: Harness
	if !harness_init(t, &h, "a b c d e f g h", "abc") {return}
	defer harness_destroy(&h)
	p := params_for(200, 60, 1)
	if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {return}
	_, err := controller_start(&h.ctl, .Word, p)
	testing.expect_value(t, err, Error.None)
	pp := p
	pp.viewport = ui.Rect{0, 0, 40, 60}
	if !testing.expect_value(t, mv.prepare(&h.view, pp), mv.Error.None) {return}
	testing.expect(t, controller_sync(&h.ctl, pp), "sync reports that labels were removed")
	testing.expect_value(t, controller_phase(&h.ctl), Phase.Idle)
	// a pending Char query is dropped by encode when its placement changed
	_, err = controller_start(&h.ctl, .Char, pp)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, controller_phase(&h.ctl), Phase.Await_Query)
	p3 := pp
	p3.viewport = ui.Rect{0, 0, 80, 60}
	if !testing.expect_value(t, mv.prepare(&h.view, p3), mv.Error.None) {return}
	img, ok := render(t, &h, p3)
	if !ok {return}
	defer image_destroy(&img)
	testing.expect_value(t, controller_phase(&h.ctl), Phase.Idle)
}

// ---- heightmap block gaps ----------------------------------------------------------------

@(test)
test_overlay_aligns_below_heightmap_block_gaps :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		if !harness_init(t, &h, "alpha beta gamma\ndelta epsilon zeta\neta theta iota", "abc") {return}
		defer harness_destroy(&h)
		GAP :: f32(20)
		heightmap.set_blocks(editor.engine_heightmap_mut(&h.eng), []heightmap.Block_Entry{{line = 1, above = GAP, below = 0}})
		p := params_for(220, 140, scale)
		if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {return}
		base, ok := render(t, &h, p)
		if !ok {return}
		defer image_destroy(&base)
		_, err := controller_start(&h.ctl, .Word, p)
		testing.expect_value(t, err, Error.None)
		if !testing.expect_value(t, controller_phase(&h.ctl), Phase.Choosing) {return}
		full, ok2 := render(t, &h, p)
		if !ok2 {return}
		defer image_destroy(&full)

		content := mv.committed_content(&h.view)
		hpx := editor.engine_heightmap_mut(&h.eng).height_px
		scroll := editor.engine_scroll_top(&h.eng)
		below := 0
		for i in 0 ..< session_count(&h.ctl.s) {
			tg, _ := session_target(&h.ctl.s, i)
			top, hgt := mv.row_band(editor.engine_heightmap_mut(&h.eng), content.top, scroll, tg.row)
			want := content.top + f32(tg.row) * hpx
			if tg.row >= 1 {
				want += GAP
				below += 1
			}
			testing.expectf(t, abs(top - want) < 0.01, "row %d band top %v want %v", tg.row, top, want)
			testing.expectf(t, abs(hgt - hpx) < 0.01, "row %d text height %v want %v", tg.row, hgt, hpx)
		}
		testing.expect(t, below > 0, "targets sit below the gap")

		// the gap rows (between row 0 and row 1 text) are untouched
		s := f64(scale)
		gy0 := int(math.ceil(f64(content.top + hpx) * s))
		gy1 := int(math.floor(f64(content.top + hpx + GAP) * s))
		testing.expect(t, gy1 > gy0, "the gap spans pixel rows")
		changed := 0
		for y in gy0 ..< gy1 {
			for x in 0 ..< full.w {
				if px(base, x, y) != px(full, x, y) {
					changed += 1
				}
			}
		}
		testing.expect_value(t, changed, 0)
		verified := check_overlay(t, &h, p, base, full, scale)
		testing.expectf(t, verified >= 2, "badges verified around the gap at %dx, got %d", scale, verified)
		controller_cancel(&h.ctl)
	}
}

// ---- overlapping badges: nearest wins, across batch flushes ----------------------------------

// Harness A has eight targets, B is the same text truncated so that five targets remain
// at the same depth. Ranks 0..4 therefore have identical codes and positions in both. A
// draws its three farthest badges first, then the five nearest on top, so inside the
// (interior of the) nearest badges A and B must be pixel-identical although the far
// badges overlap them, which requires the overlap flush in overlay_emit to keep order.
@(test)
test_overlapping_badges_nearest_wins_across_flushes :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		a, b: Harness
		if !harness_init(t, &a, "a b c d e f g h i", "ab") {return}
		defer harness_destroy(&a)
		if !harness_init(t, &b, "a b c d e f", "ab") {return}
		defer harness_destroy(&b)
		p := params_for(220, 40, scale)
		if !testing.expect_value(t, mv.prepare(&a.view, p), mv.Error.None) {return}
		if !testing.expect_value(t, mv.prepare(&b.view, p), mv.Error.None) {return}
		base_a, ok := render(t, &a, p)
		if !ok {return}
		defer image_destroy(&base_a)
		_, ea := controller_start(&a.ctl, .Word, p)
		_, eb := controller_start(&b.ctl, .Word, p)
		testing.expect_value(t, ea, Error.None)
		testing.expect_value(t, eb, Error.None)
		testing.expect_value(t, session_count(&a.ctl.s), uint(8))
		testing.expect_value(t, session_count(&b.ctl.s), uint(5))
		da, _ := session_depth(&a.ctl.s)
		db, _ := session_depth(&b.ctl.s)
		testing.expect_value(t, da, uint(3))
		testing.expect_value(t, db, uint(3))

		boxes_a, oka := predict_boxes(t, &a)
		defer delete(boxes_a)
		boxes_b, okb := predict_boxes(t, &b)
		defer delete(boxes_b)
		if !oka || !okb || !testing.expect(t, len(boxes_a) == 8 && len(boxes_b) == 5, "box counts") {return}
		nearest := len(boxes_b)
		crossing := false
		for i in 0 ..< nearest {
			for j in nearest ..< len(boxes_a) {
				if boxes_overlap(boxes_a[i], boxes_a[j]) {
					crossing = true
				}
			}
			testing.expectf(
				t,
				abs(boxes_a[i].x - boxes_b[i].x) < 0.01 && abs(boxes_a[i].w - boxes_b[i].w) < 0.01,
				"badge %d has the same placement in both frames",
				i,
			)
		}
		testing.expect(t, crossing, "a far badge overlaps a nearer one, so the overlap flush is exercised")

		img_a, ok1 := render(t, &a, p)
		if !ok1 {return}
		defer image_destroy(&img_a)
		img_b, ok2 := render(t, &b, p)
		if !ok2 {return}
		defer image_destroy(&img_b)
		testing.expect(t, !images_equal(img_a, img_b), "far badges are visible where they are not covered")
		check_overlay(t, &a, p, base_a, img_a, scale) // nothing changes outside the badges
		for i in 0 ..< nearest {
			x0, y0, x1, y1 := box_pixels(boxes_a[i], scale, -1)
			testing.expect(t, x1 > x0 && y1 > y0, "interior is not empty")
			mismatched := 0
			for y in y0 ..< y1 {
				for x in x0 ..< x1 {
					if px(img_a, x, y) != px(img_b, x, y) {
						mismatched += 1
					}
				}
			}
			testing.expectf(t, mismatched == 0, "nearest badge %d interior differs in %d pixels at %dx", i, mismatched, scale)
		}
	}
}

// ---- badge-only control --------------------------------------------------------------------

// The control frame draws exactly the same badges with ink the colour of the fill, so it
// is the badge-only frame. The inked frame may differ from it only by darker ink pixels
// inside predicted badges, every unobstructed badge must show ink, and the control's
// unobstructed badge interior must be pure fill. Custom style and multibyte keys.
@(test)
test_badge_only_control_isolates_glyph_ink_with_custom_style_and_multibyte_keys :: proc(t: ^testing.T) {
	src := "alpha beta gamma\ndelta epsilon zeta\neta theta iota"
	fill := [4]f32{0.2, 0.8, 0.3, 1}
	inked := Style {
		fill  = fill,
		text  = {0, 0, 0, 1},
		pad_x = 2,
		pad_y = 1,
	}
	control := Style {
		fill  = fill,
		text  = fill,
		pad_x = 2,
		pad_y = 1,
	}
	want := [4]int{c8(fill[0]), c8(fill[1]), c8(fill[2]), 255}
	for keys in ([]string{"abc", "éñü"}) {
		for scale in 1 ..= 2 {
			n, c: Harness
			if !harness_init(t, &n, src, keys, {}, inked) {return}
			defer harness_destroy(&n)
			if !harness_init(t, &c, src, keys, {}, control) {return}
			defer harness_destroy(&c)
			p := params_for(220, 100, scale)
			if !testing.expect_value(t, mv.prepare(&n.view, p), mv.Error.None) {return}
			if !testing.expect_value(t, mv.prepare(&c.view, p), mv.Error.None) {return}
			base, ok := render(t, &n, p)
			if !ok {return}
			defer image_destroy(&base)
			_, en := controller_start(&n.ctl, .Word, p)
			_, ec := controller_start(&c.ctl, .Word, p)
			testing.expect_value(t, en, Error.None)
			testing.expect_value(t, ec, Error.None)
			if !testing.expect_value(t, controller_phase(&n.ctl), Phase.Choosing) {return}
			testing.expect_value(t, session_count(&n.ctl.s), session_count(&c.ctl.s))
			img_n, ok1 := render(t, &n, p)
			if !ok1 {return}
			defer image_destroy(&img_n)
			img_c, ok2 := render(t, &c, p)
			if !ok2 {return}
			defer image_destroy(&img_c)
			boxes, okb := predict_boxes(t, &n)
			defer delete(boxes)
			if !okb || !testing.expect(t, len(boxes) > 0, "labels") {return}
			testing.expect(t, !images_equal(base, img_c), "the control still draws its badges")
			testing.expect(t, !images_equal(img_c, img_n), "ink is drawn on top of the badges")
			clip, clip_ok := visible_clip(&n.view, p)
			testing.expect(t, clip_ok)

			// 1. outside every badge all three frames agree
			stray := 0
			for y in 0 ..< base.h {
				for x in 0 ..< base.w {
					in_box := false
					for bx in boxes {
						x0, y0, x1, y1 := box_pixels(bx, scale, 2)
						if x >= x0 && x < x1 && y >= y0 && y < y1 {
							in_box = true
							break
						}
					}
					if !in_box && (px(img_n, x, y) != px(img_c, x, y) || px(img_c, x, y) != px(base, x, y)) {
						stray += 1
					}
				}
			}
			testing.expect_value(t, stray, 0)

			// 2. the inked frame differs from the control only by darker ink
			not_darker := 0
			for y in 0 ..< base.h {
				for x in 0 ..< base.w {
					a, d := px(img_n, x, y), px(img_c, x, y)
					if a == d {
						continue
					}
					for ch in 0 ..< 3 {
						if a[ch] > d[ch] + 2 {
							not_darker += 1
						}
					}
				}
			}
			testing.expect_value(t, not_darker, 0)

			// 3. each unobstructed badge: pure fill in the control, ink in the inked frame
			verified := 0
			for bx, i in boxes {
				inside := bx.x >= f64(clip.left) && bx.y >= f64(clip.top) &&
					bx.x + bx.w <= f64(clip.left + clip.width) && bx.y + bx.h <= f64(clip.top + clip.height)
				unobstructed := true
				for o, j in boxes {
					if i != j && boxes_overlap(bx, o) {
						unobstructed = false
					}
				}
				if !inside || !unobstructed {
					continue
				}
				x0, y0, x1, y1 := box_pixels(bx, scale, -1)
				ink := 0
				impure := 0
				for y in y0 ..< y1 {
					for x in x0 ..< x1 {
						if !near(px(img_c, x, y), want, 3) {
							impure += 1
						}
						if px(img_n, x, y) != px(img_c, x, y) {
							ink += 1
						}
					}
				}
				testing.expectf(t, impure == 0, "keys %q badge %d: control interior is not pure fill (%d)", keys, i, impure)
				testing.expectf(t, ink > 0, "keys %q badge %d: no glyph ink over the control", keys, i)
				verified += 1
			}
			testing.expectf(t, verified >= 3, "keys %q at %dx: %d badges verified", keys, scale, verified)
		}
	}
}

// ---- allocation failures through every overlay allocation ----------------------------------------

@(private = "file")
sweep_once :: proc(t: ^testing.T, countdown: int) -> (failures: int) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	f := Failing {
		inner     = mem.tracking_allocator(&track),
		countdown = -1,
	}
	h: Harness
	if !harness_init(t, &h, "a b c d", "abc", failing_allocator(&f)) {return 0}
	p := params_for(160, 60, 1)
	if mv.prepare(&h.view, p) != .None {
		testing.expect(t, false, "prepare")
		harness_destroy(&h)
		return 0
	}
	_, serr := controller_start(&h.ctl, .Word, p)
	testing.expect_value(t, serr, Error.None)
	f.countdown = countdown
	rerr := try_render(&h, p)
	failures = f.failures
	if failures > 0 {
		testing.expectf(t, rerr == .Allocation, "countdown %d: %v, want Allocation", countdown, rerr)
		testing.expect_value(t, mv.pending_frames(&h.view), 0)
		testing.expect(t, mv.needs_redraw(&h.view, p), "a failed overlay requests a redraw")
	} else {
		testing.expect_value(t, rerr, Error.None)
	}
	f.countdown = -1
	testing.expect_value(t, try_render(&h, p), Error.None) // recovers with no stale state
	harness_destroy(&h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	return failures
}

// Failing the k-th allocation for every k reaches the label sprite allocations (line
// shaping, rasterisation, upload, cache insertion), each reported as Allocation.
@(test)
test_overlay_allocation_failure_sweep_reports_allocation_and_never_leaks :: proc(t: ^testing.T) {
	finished := false
	for n in 0 ..< 300 {
		if sweep_once(t, n) == 0 {
			finished = true
			break
		}
	}
	testing.expect(t, finished, "the sweep reached a countdown at which nothing failed")
}

@(test)
test_controller_init_reports_allocation_distinctly :: proc(t: ^testing.T) {
	// A failing allocator at controller_init surfaces .Allocation (never .Overlay) for
	// every allocation that precedes the painter, and leaves the controller zero.
	for n in 0 ..< 12 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		f := Failing {
			inner     = mem.tracking_allocator(&track),
			countdown = -1,
		}
		h: Harness
		if !harness_init(t, &h, "a b c", "abc") {
			mem.tracking_allocator_destroy(&track)
			return
		}
		var_c: Controller
		f.countdown = n
		err := controller_init(&var_c, &h.eng, &h.view, "abc", {}, failing_allocator(&f))
		if err == .None {
			controller_destroy(&var_c)
		} else {
			testing.expectf(t, err == .Allocation, "countdown %d: %v, want Allocation", n, err)
			testing.expect(t, !var_c.ready, "left zero")
		}
		harness_destroy(&h)
		testing.expect_value(t, len(track.allocation_map), 0)
		mem.tracking_allocator_destroy(&track)
		if err == .None {
			break
		}
	}
}
