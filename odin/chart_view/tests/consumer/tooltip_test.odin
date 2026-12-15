package chart_view_consumer_test

// Tooltip overflow scrolling in both modes, the bridge corridor, formatter output beyond
// the 320 byte stack buffer (including allocation failure inside its retry) and rejected
// extents. Tooltip heights are computed by hand from the design constants: padding 8,
// line height 16, row gap 4, divider 1, margin 8.
//
// Bucket 0 of the fixture has three positive rows (10, 40, 70), so with one line each:
//   header block   1 * 16 + 4              = 20
//   rows block     3 * 16 + 2 * 4          = 56
//   footer block   1 + 1 * 16              = 17
//   measured       2 * 8 + 20 + 56 + 17    = 109

import "base:runtime"
import "core:testing"
import charts "../../../charts"
import ci "../../interaction"

// overflow_setup builds a chart whose plot is 58 high (height 80, axis 22) so the tooltip
// can never fit the plot, in a window of the given height, hovering bucket 0.
overflow_setup :: proc(t: ^testing.T, c: ^ci.Chart, window_h: f32) -> (sc: ^ci.Scene, ok: bool) {
	if !setup(t, c, 20) {
		return nil, false
	}
	cfg := ci.chart_config(c)
	cfg.height = 80
	if st := ci.chart_set_config(c, cfg); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		ci.chart_destroy(c)
		return nil, false
	}
	if st := ci.chart_set_bounds(c, charts.Rect2{0, 0, 348, 80}, charts.Size2{800, window_h}); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		ci.chart_destroy(c)
		return nil, false
	}
	ci.chart_dispatch(c, ci.Start{})
	r := ci.chart_dispatch(c, ci.Move{pos = {68, PLOT_Y}})
	testing.expect_value(t, r.status, ci.Status.Ok)
	scene, st := ci.chart_scene(c)
	testing.expect_value(t, st, ci.Status.Ok)
	if !scene.tooltip.active {
		testing.expect(t, false, "the hovered bucket shows no tooltip")
		ci.chart_destroy(c)
		return nil, false
	}
	return scene, true
}

panel_center :: proc(sc: ^ci.Scene) -> [2]f64 {
	b := sc.tooltip.bounds
	return {f64(b.x + b.width * 0.5), f64(b.y + b.height * 0.5)}
}

// scroll_checks drives wheel input over an overflowing panel and checks clamping, that the
// plot never moves and that a bucket transition or Leave resets the travel.
scroll_checks :: proc(t: ^testing.T, c: ^ci.Chart, max_travel: f32) {
	sc, _ := ci.chart_scene(c)
	mid := panel_center(sc)
	offset := ci.chart_offset(c)
	testing.expect_value(t, sc.tooltip.max_travel, max_travel)
	testing.expect_value(t, ci.chart_tooltip_travel(c), f32(0))

	// A vertical wheel inside the panel scrolls it, is consumed and never moves the plot.
	r := ci.chart_dispatch(c, ci.Wheel{pos = mid, dy = -10})
	testing.expect(t, r.consumed && r.redraw)
	testing.expect_value(t, ci.chart_tooltip_travel(c), f32(10))
	testing.expect_value(t, ci.chart_offset(c), offset)
	_, hovered := ci.chart_hover(c)
	testing.expect(t, hovered, "wheel over the panel must keep the hover")
	sc, _ = ci.chart_scene(c)
	testing.expect_value(t, sc.tooltip.travel, f32(10))

	// A large delta clamps at the maximum travel.
	r = ci.chart_dispatch(c, ci.Wheel{pos = mid, dy = -100})
	testing.expect(t, r.consumed)
	testing.expect_value(t, ci.chart_tooltip_travel(c), max_travel)
	// At the limit the event is still consumed (the panel occludes the plot) but nothing
	// changes.
	r = ci.chart_dispatch(c, ci.Wheel{pos = mid, dy = -5})
	testing.expect(t, r.consumed && !r.redraw)
	testing.expect_value(t, ci.chart_tooltip_travel(c), max_travel)
	r = ci.chart_dispatch(c, ci.Wheel{pos = mid, dy = 1000})
	testing.expect(t, r.consumed)
	testing.expect_value(t, ci.chart_tooltip_travel(c), f32(0))
	r = ci.chart_dispatch(c, ci.Wheel{pos = mid, dy = 1})
	testing.expect(t, r.consumed && !r.redraw)
	// Lines count 40 points each.
	r = ci.chart_dispatch(c, ci.Wheel{pos = mid, dy = -1, lines = true})
	testing.expect(t, r.consumed)
	testing.expect_value(t, ci.chart_tooltip_travel(c), min(f32(40), max_travel))

	// Horizontal or empty deltas are not consumed by the panel and do not scroll the plot.
	ci.chart_dispatch(c, ci.Wheel{pos = mid, dy = 1000})
	r = ci.chart_dispatch(c, ci.Wheel{pos = mid, dx = 30})
	testing.expect(t, !r.consumed)
	r = ci.chart_dispatch(c, ci.Wheel{pos = mid})
	testing.expect(t, !r.consumed)
	testing.expect_value(t, ci.chart_offset(c), offset)

	// A bucket transition resets the travel.
	ci.chart_dispatch(c, ci.Wheel{pos = mid, dy = -10})
	testing.expect_value(t, ci.chart_tooltip_travel(c), f32(10))
	r = ci.chart_dispatch(c, ci.Move{pos = {330, PLOT_Y}})
	idx, has := ci.chart_hover(c)
	testing.expect(t, has && idx == 7)
	testing.expect_value(t, ci.chart_tooltip_travel(c), f32(0))
	// Leave clears the travel as well.
	sc, _ = ci.chart_scene(c)
	if sc.tooltip.active && sc.tooltip.max_travel > 0 {
		ci.chart_dispatch(c, ci.Wheel{pos = panel_center(sc), dy = -10})
		testing.expect(t, ci.chart_tooltip_travel(c) > 0)
	}
	ci.chart_dispatch(c, ci.Leave{})
	testing.expect_value(t, ci.chart_tooltip_travel(c), f32(0))
	_ = r
}

@(test)
test_tooltip_rows_only_overflow_scrolls_rows :: proc(t: ^testing.T) {
	c: ci.Chart
	// Window height 100: available height 84, pinned header and footer 37, rows viewport
	// 84 - 16 - 37 = 31 against a 56 high rows block: travel 25.
	sc, ok := overflow_setup(t, &c, 100)
	if !ok {
		return
	}
	defer ci.chart_destroy(&c)
	testing.expect_value(t, sc.tooltip.layout.scroll_mode, charts.TooltipScrollMode.RowsOnly)
	testing.expect_value(t, sc.tooltip.layout.overflow_mode, charts.TooltipOverflowMode.ConstrainedToViewport)
	testing.expect_value(t, sc.tooltip.bounds.height, f32(84))
	testing.expect_value(t, sc.tooltip.scroll_extent, f32(56))
	testing.expect_value(t, sc.tooltip.scroll_avail, f32(31))
	testing.expect(t, sc.tooltip.max_travel > 0)
	// The panel stays inside the window viewport.
	b := sc.tooltip.bounds
	testing.expect(t, b.x >= 0 && b.y >= 0 && b.x + b.width <= 800 && b.y + b.height <= 100)
	scroll_checks(t, &c, 25)
}

@(test)
test_tooltip_whole_panel_overflow_scrolls_everything :: proc(t: ^testing.T) {
	c: ci.Chart
	// Window height 60: available height 44, inner 28 cannot hold the pinned blocks and a
	// row (53), so the whole panel scrolls: extent 93 against 28, travel 65.
	sc, ok := overflow_setup(t, &c, 60)
	if !ok {
		return
	}
	defer ci.chart_destroy(&c)
	testing.expect_value(t, sc.tooltip.layout.scroll_mode, charts.TooltipScrollMode.WholePanel)
	testing.expect_value(t, sc.tooltip.bounds.height, f32(44))
	testing.expect_value(t, sc.tooltip.scroll_extent, f32(93))
	testing.expect_value(t, sc.tooltip.scroll_avail, f32(28))
	testing.expect(t, sc.tooltip.max_travel > 0)
	scroll_checks(t, &c, 65)
}

@(test)
test_tooltip_that_fits_does_not_capture_the_wheel :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_dispatch(&c, ci.Start{})
	ci.chart_dispatch(&c, ci.Move{pos = {68, PLOT_Y}})
	sc, _ := ci.chart_scene(&c)
	testing.expect(t, sc.tooltip.active)
	testing.expect_value(t, sc.tooltip.layout.scroll_mode, charts.TooltipScrollMode.None)
	testing.expect_value(t, sc.tooltip.max_travel, f32(0))
	mid := panel_center(sc)
	// With nothing to scroll the wheel over the panel is not consumed.
	r := ci.chart_dispatch(&c, ci.Wheel{pos = mid, dy = -10})
	testing.expect(t, !r.consumed)
	testing.expect_value(t, ci.chart_tooltip_travel(&c), f32(0))
}

@(test)
test_tooltip_bridge_corridor_keeps_hover_without_fixtures :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_dispatch(&c, ci.Start{})
	// Local x 60 is slot 1 (slots are 40 wide from 48).
	r := ci.chart_dispatch(&c, ci.Move{pos = {108, 60}})
	testing.expect(t, effects_are(r.effects, ci.Hover_Changed{has = true, index = 1}))
	sc, _ := ci.chart_scene(&c)
	testing.expect(t, sc.tooltip.active)
	a := sc.tooltip.anchor
	b := sc.tooltip.bounds
	right_a := a.x + a.width
	// The panel sits one anchor gap (8) right of the anchor.
	testing.expect(t, b.x > right_a, "the panel should be placed to the right of the anchor")
	x := f64(right_a) + 7
	y := f64(b.y + b.height * 0.5)
	testing.expect(t, x < f64(b.x), "the probe must lie in the gap")
	// The same point without the bridge would hover slot 2; the corridor keeps bucket 1.
	r = ci.chart_dispatch(&c, ci.Move{pos = {x, y}})
	testing.expect_value(t, len(r.effects), 0)
	idx, has := ci.chart_hover(&c)
	testing.expect(t, has && idx == 1, "the bridge corridor must keep the hover")

	// Just above the corridor (still inside the plot) the plot tracks the new bucket.
	top := f64(min(a.y, b.y))
	testing.expect(t, top >= 5, "fixture assumption: the corridor starts below the plot top")
	r = ci.chart_dispatch(&c, ci.Move{pos = {x, top - 5}})
	testing.expect(t, effects_are(r.effects, ci.Hover_Changed{has = true, index = 2}))

	// Far outside the plot the tooltip dismisses.
	r = ci.chart_dispatch(&c, ci.Move{pos = {x, 500}})
	testing.expect(t, effects_are(r.effects, ci.Hover_Changed{has = false, index = 0}))
}

// ---------------------------------------------------------------------------
// Formatter output longer than the 320 byte stack buffer

LONG_LEN :: 450

long_format :: proc(user: rawptr, value: f64, dst: []u8) -> int {
	if len(dst) >= LONG_LEN {
		for i in 0 ..< LONG_LEN {
			dst[i] = 'x'
		}
	}
	return LONG_LEN
}

huge_format :: proc(user: rawptr, value: f64, dst: []u8) -> int {
	return (1 << 20) + 1
}

@(test)
test_formatter_longer_than_the_stack_buffer_is_retried_on_the_heap :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 5) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_set_formatter(&c, ci.Formatter{format = long_format})
	sc, st := ci.chart_scene(&c)
	testing.expect_value(t, st, ci.Status.Ok)
	testing.expect(t, len(sc.ticks) > 0)
	for tick in sc.ticks {
		text := ci.chart_text(&c, tick.text)
		testing.expect_value(t, len(text), LONG_LEN)
		for i in 0 ..< len(text) {
			if text[i] != 'x' {
				testing.expectf(t, false, "tick text byte %d is %v", i, text[i])
				break
			}
		}
	}
	// A nonsensical required length is rejected instead of allocating it.
	ci.chart_set_formatter(&c, ci.Formatter{format = huge_format})
	testing.expect_value(t, ci.chart_prepare(&c), ci.Status.Bad_Argument)
	testing.expect(t, !ci.chart_current_scene(&c).valid)
	// Restoring the default recovers.
	ci.chart_set_formatter(&c, ci.Formatter{})
	testing.expect_value(t, ci.chart_prepare(&c), ci.Status.Ok)
}

formatter_chart :: proc(t: ^testing.T, c: ^ci.Chart, a: runtime.Allocator) -> bool {
	if !setup(t, c, 5, a) {
		return false
	}
	ci.chart_set_formatter(c, ci.Formatter{format = long_format})
	return true
}

@(test)
test_allocation_failure_inside_the_formatter_retry_every_point :: proc(t: ^testing.T) {
	count := 0
	{
		h: Harness
		a := harness_begin(&h)
		c: ci.Chart
		if formatter_chart(t, &c, a) {
			h.fail.count = 0
			testing.expect_value(t, ci.chart_prepare(&c), ci.Status.Ok)
			count = h.fail.count
		}
		ci.chart_destroy(&c)
		harness_end(t, &h)
	}
	testing.expect(t, count > 0)
	for n in 1 ..= count {
		h: Harness
		a := harness_begin(&h)
		c: ci.Chart
		if !formatter_chart(t, &c, a) {
			ci.chart_destroy(&c)
			harness_end(t, &h)
			continue
		}
		h.fail.count, h.fail.fail_at, h.fail.failed, h.fail.transient = 0, n, false, true
		st := ci.chart_prepare(&c)
		testing.expectf(t, h.fail.failed, "failure %d of %d was never reached", n, count)
		testing.expectf(t, st == .Allocation_Failed, "failure %d: status %v", n, st)
		testing.expect(t, !ci.chart_current_scene(&c).valid)
		// Only that one request failed: the retry succeeds and publishes every tick.
		sc, st2 := ci.chart_scene(&c)
		testing.expectf(t, st2 == .Ok, "failure %d: retry status %v", n, st2)
		testing.expect(t, sc.valid && len(sc.ticks) > 0)
		ci.chart_destroy(&c)
		harness_end(t, &h)
	}
}

// ---------------------------------------------------------------------------
// Extents that cannot be drawn

@(test)
test_too_large_extents_are_rejected_and_recoverable :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 2000) {
		return
	}
	defer ci.chart_destroy(&c)
	cfg := ci.chart_config(&c)
	// 2000 slots of a billion points exceed the 1e12 drawing extent.
	cfg.min_slot_width = charts.OptionalF32{value = 1.0e9, present = true}
	testing.expect_value(t, ci.chart_set_config(&c, cfg), ci.Status.Ok)
	testing.expect_value(t, ci.chart_prepare(&c), ci.Status.Too_Large)
	sc, st := ci.chart_scene(&c)
	testing.expect_value(t, st, ci.Status.Too_Large)
	testing.expect(t, !sc.valid)
	r := ci.chart_dispatch(&c, ci.Move{pos = {100, PLOT_Y}})
	testing.expect_value(t, r.status, ci.Status.Too_Large)
	testing.expect(t, !r.consumed)
	// Viewport commands still work (they read no geometry) and the numbers stay finite.
	r = ci.chart_dispatch(&c, ci.Latest{})
	testing.expect_value(t, r.status, ci.Status.Ok)
	testing.expect(t, ci.chart_offset(&c) > 0)

	// Back to a drawable slot width. The strings of the earlier read expired with the
	// replacement, so read the configuration again.
	cfg = ci.chart_config(&c)
	cfg.min_slot_width = charts.OptionalF32{value = 40, present = true}
	testing.expect_value(t, ci.chart_set_config(&c, cfg), ci.Status.Ok)
	testing.expect_value(t, ci.chart_prepare(&c), ci.Status.Ok)
	sc, st = ci.chart_scene(&c)
	testing.expect(t, sc.valid && len(sc.columns) > 0)
}

@(test)
test_too_large_layout_width_with_a_single_bucket :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 1) {
		return
	}
	defer ci.chart_destroy(&c)
	cfg := ci.chart_config(&c)
	// One slot of 6e11 points is representable, but the layout adds the private summary
	// column and needs 1.2e12.
	cfg.min_slot_width = charts.OptionalF32{value = 6.0e11, present = true}
	testing.expect_value(t, ci.chart_set_config(&c, cfg), ci.Status.Ok)
	testing.expect_value(t, ci.chart_prepare(&c), ci.Status.Too_Large)
	cfg = ci.chart_config(&c)
	cfg.min_slot_width = charts.OptionalF32{value = 40, present = true}
	testing.expect_value(t, ci.chart_set_config(&c, cfg), ci.Status.Ok)
	testing.expect_value(t, ci.chart_prepare(&c), ci.Status.Ok)
}
