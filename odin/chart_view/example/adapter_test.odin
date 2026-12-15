#+build darwin
package main

// Windowless adapter tests. Same hits at 1x and 2x, wheel and pan vectors (20 slots of 40
// points, append, Latest, Start), Shift line wheel, the 3 point latch, edge pans, outside
// release, lost button, focus and suspension cancel, panel drag without click, legend toggle
// once per click and non-finite metrics. Numeric vectors are relative to the measured
// max_scroll, so they do not depend on the y-axis gutter.

import "core:math"
import "core:testing"
import charts "../../charts"
import ci "../interaction"
import window "../../../vendor/gekko/window"

@(private = "file")
fixture :: proc(a: ^Adapter, c: ^ci.Chart, d: ^Dataset, scale: f64) -> bool {
	if ci.chart_init(c, context.allocator) != .Ok {
		return false
	}
	cfg := ci.default_config()
	cfg.height = CHART_HEIGHT
	cfg.min_slot_width = {value = 40, present = true}
	if ci.chart_set_config(c, cfg) != .Ok {
		return false
	}
	dataset_fill(d, 20, 1)
	sb: [SERIES_COUNT]ci.Series_In
	bb: [MAX_BUCKETS]ci.Bucket_In
	if ci.chart_set_data(c, dataset_series(true, sb[:]), dataset_buckets(d, bb[:])) != .Ok {
		return false
	}
	adapter_init(a, c)
	m := window.Metrics{width = 300 + 2 * f64(MARGIN), height = 560, scale = scale, pixel_w = int((300 + 2 * f64(MARGIN)) * scale), pixel_h = int(560 * scale), revision = 1}
	_ = adapter_resize(a, m)
	return true
}

@(private = "file")
set_buckets :: proc(c: ^ci.Chart, d: ^Dataset, n: int) -> bool {
	dataset_fill(d, n, 1)
	sb: [SERIES_COUNT]ci.Series_In
	bb: [MAX_BUCKETS]ci.Bucket_In
	return ci.chart_set_data(c, dataset_series(true, sb[:]), dataset_buckets(d, bb[:])) == .Ok
}

// A point inside the plot at fractions of its size (the scene is prepared first).
@(private = "file")
plot_at :: proc(c: ^ci.Chart, fx, fy: f64) -> (x, y: f64) {
	sc, _ := ci.chart_scene(c)
	return f64(sc.plot.x) + f64(sc.plot.width) * fx, f64(sc.plot.y) + f64(sc.plot.height) * fy
}

@(private = "file")
ptr :: proc(a: ^Adapter, kind: window.Pointer_Kind, x, y: f64) -> Outcome {
	return adapter_pointer(a, window.Pointer{kind = kind, x = x, y = y, click_count = 1})
}

@(private = "file")
click_control :: proc(a: ^Adapter, c: Control) {
	r := a.controls[int(c) - 1]
	x, y := f64(r.x + r.width / 2), f64(r.y + r.height / 2)
	_ = ptr(a, .Move, x, y)
	_ = ptr(a, .Down, x, y)
	_ = ptr(a, .Up, x, y)
}

@(private = "file")
test_near :: proc(x, y: f64) -> bool {
	return abs(x - y) < 1e-6
}

@(test)
test_control_press_release :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	r := a.controls[int(Control.Append) - 1]
	x, y := f64(r.x + r.width / 2), f64(r.y + r.height / 2)
	_ = adapter_pointer(&a, window.Pointer{kind = .Move, x = x, y = y})
	_ = adapter_pointer(&a, window.Pointer{kind = .Down, x = x, y = y, click_count = 1})
	testing.expect_value(t, a.n_cmd, 0) // not before release
	_ = adapter_pointer(&a, window.Pointer{kind = .Up, x = x, y = y, click_count = 1})
	cmds: [CMD_CAP]Control
	n := adapter_take_commands(&a, cmds[:])
	testing.expect_value(t, n, 1)
	testing.expect_value(t, cmds[0], Control.Append)
	testing.expect_value(t, a.n_cmd, 0)
}

@(test)
test_same_hits_at_1x_and_2x :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		a: Adapter
		c: ci.Chart
		d: Dataset
		testing.expect(t, fixture(&a, &c, &d, scale))
		b := ci.chart_bounds(&c)
		px, py := f64(b.x + b.width * 0.5), f64(b.y + b.height * 0.5)
		_ = adapter_pointer(&a, window.Pointer{kind = .Move, x = px, y = py})
		testing.expect(t, a.hover_events >= 1, "hover is in logical points at any scale")
		// The same logical point resolves to the same bucket at both scales.
		idx, hit := ci.chart_hit_test(&c, {px, py})
		testing.expect(t, hit)
		hv, has := ci.chart_hover(&c)
		testing.expect(t, has && hv == idx, "hover bucket equals the hit test")
		testing.expect_value(t, a.errors, 0)
		ci.chart_destroy(&c)
	}
}

@(test)
test_focus_loss_cancels_press :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	r := a.controls[0]
	x, y := f64(r.x + r.width / 2), f64(r.y + r.height / 2)
	_ = adapter_pointer(&a, window.Pointer{kind = .Down, x = x, y = y, click_count = 1})
	_ = adapter_focus(&a, false)
	testing.expect_value(t, a.press, Control.None)
	_ = adapter_pointer(&a, window.Pointer{kind = .Up, x = x, y = y, click_count = 1})
	testing.expect_value(t, a.n_cmd, 0)
}

@(test)
test_vertical_wheel_propagates :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	b := ci.chart_bounds(&c)
	out := adapter_scroll(&a, window.Scroll{x = f64(b.x + 10), y = f64(b.y + 10), dx = 0, dy = 5, precise = true})
	testing.expect(t, !out.consumed, "an ordinary vertical wheel is left to the host")
}

// 20 slots of 40 points: pinned at max, a +60 precise wheel moves to max - 60, appending one
// bucket keeps the offset, Latest pins the new end (max + 40) and Start goes to zero.
@(test)
test_wheel_append_latest_start_vectors :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	wx, wy := plot_at(&c, 0.5, 0.5)
	m0 := ci.chart_max_scroll(&c)
	testing.expect(t, m0 > 60, "the 20 slot chart scrolls")
	testing.expect(t, ci.chart_pinned(&c) && test_near(ci.chart_offset(&c), m0), "starts pinned at the end")

	out := adapter_scroll(&a, window.Scroll{x = wx, y = wy, dx = 60, precise = true})
	testing.expect(t, out.consumed && out.redraw)
	testing.expect_value(t, ci.chart_offset(&c), m0 - 60)
	testing.expect(t, !ci.chart_pinned(&c))

	testing.expect(t, set_buckets(&c, &d, 21))
	_, _ = ci.chart_scene(&c)
	testing.expect_value(t, ci.chart_offset(&c), m0 - 60) // appending keeps an unpinned offset
	testing.expect(t, !ci.chart_pinned(&c))
	testing.expect(t, test_near(ci.chart_max_scroll(&c), m0 + 40), "one more 40 point slot")

	click_control(&a, .Latest)
	testing.expect(t, ci.chart_pinned(&c) && test_near(ci.chart_offset(&c), m0 + 40), "Latest pins the new end")
	click_control(&a, .Start)
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
	testing.expect(t, !ci.chart_pinned(&c))
	testing.expect_value(t, a.errors, 0)
}

@(test)
test_shift_wheel_lines_scale_by_40 :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	wx, wy := plot_at(&c, 0.5, 0.5)
	_ = adapter_scroll(&a, window.Scroll{x = wx, y = wy, dx = 60, precise = true})
	mid := ci.chart_offset(&c)
	// A vertical line wheel with Shift is a horizontal pan of 40 points per line.
	out := adapter_scroll(&a, window.Scroll{x = wx, y = wy, dy = 1, precise = false, modifiers = {.Shift}})
	testing.expect(t, out.consumed)
	testing.expect(t, test_near(abs(ci.chart_offset(&c) - mid), 40), "one Shift line moves 40 points")
}

@(test)
test_drag_latches_at_3_points :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	x, y := plot_at(&c, 0.5, 0.5)
	start := ci.chart_offset(&c)
	_ = ptr(&a, .Down, x, y)
	_ = ptr(&a, .Drag, x + 2, y)
	testing.expect_value(t, ci.chart_offset(&c), start) // below the latch: still a click candidate
	_ = ptr(&a, .Drag, x + 3, y)
	testing.expect(t, test_near(abs(ci.chart_offset(&c) - start), 3), "the full 3 point displacement applies at the latch")
	_ = ptr(&a, .Up, x + 3, y)
	testing.expect_value(t, a.clicks, 0) // a pan is never a click
	testing.expect(t, !ci.chart_capturing(&c))
}

@(test)
test_click_jitter_is_a_click :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	// The hover tooltip must not sit under the pointer: a press on the panel belongs to the
	// panel and is never a plot click. Pick the first candidate the panel leaves free.
	x, y: f64
	free := false
	for fx in ([3]f64{0.15, 0.5, 0.85}) {
		for fy in ([3]f64{0.9, 0.1, 0.5}) {
			cx, cy := plot_at(&c, fx, fy)
			_ = ptr(&a, .Move, cx, cy)
			sc, _ := ci.chart_scene(&c)
			if !charts.contains(sc.tooltip.bounds, {f32(cx), f32(cy)}) {
				x, y, free = cx, cy, true
			}
			if free {
				break
			}
		}
		if free {
			break
		}
	}
	testing.expect(t, free, "a plot point outside the tooltip panel")
	_ = ptr(&a, .Move, x, y)
	_ = ptr(&a, .Down, x, y)
	_ = ptr(&a, .Drag, x + 1, y)
	_ = ptr(&a, .Up, x + 1, y)
	testing.expect_value(t, a.clicks, 1)
	testing.expect(t, a.flash > 0, "visible click feedback")
}

// From offset zero an outward drag of 40 points then 40 more emits the left edge pan only on
// the second move (the default threshold is 80).
@(test)
test_edge_pan_on_second_outward_move :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	click_control(&a, .Start)
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
	x, y := plot_at(&c, 0.2, 0.9)
	_ = ptr(&a, .Down, x, y)
	_ = ptr(&a, .Drag, x + 40, y)
	testing.expect_value(t, a.edge_pans, 0)
	_ = ptr(&a, .Drag, x + 80, y)
	testing.expect_value(t, a.edge_pans, 1)
	last := a.log[a.n_log - 1]
	pan, is_pan := last.(ci.Edge_Pan)
	testing.expect(t, is_pan && pan.direction == -1, "the left edge pan")
	_ = ptr(&a, .Up, x + 80, y)
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
}

@(test)
test_outside_release_ends_capture :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	x, y := plot_at(&c, 0.5, 0.9)
	_ = ptr(&a, .Down, x, y)
	testing.expect(t, ci.chart_capturing(&c))
	_ = ptr(&a, .Drag, x, y + 400) // far outside the chart
	testing.expect(t, ci.chart_capturing(&c), "the chart keeps the press outside its bounds")
	_ = ptr(&a, .Up, x, y + 400)
	testing.expect(t, !ci.chart_capturing(&c), "an outside release ends the capture")
	testing.expect_value(t, a.clicks, 0)
}

// A control press whose release never arrives (a lost button) must not fire later.
@(test)
test_lost_button_cancels_control_press :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	r := a.controls[int(Control.Append) - 1]
	cx, cy := f64(r.x + r.width / 2), f64(r.y + r.height / 2)
	_ = ptr(&a, .Move, cx, cy)
	_ = ptr(&a, .Down, cx, cy)
	testing.expect_value(t, a.press, Control.Append)
	px, py := plot_at(&c, 0.5, 0.5)
	_ = ptr(&a, .Move, px, py) // the button is no longer down
	testing.expect_value(t, a.press, Control.None)
	_ = ptr(&a, .Up, cx, cy)
	testing.expect_value(t, a.n_cmd, 0)

	// A press elsewhere replaces a stale control press as well.
	_ = ptr(&a, .Down, cx, cy)
	_ = ptr(&a, .Down, px, py)
	testing.expect_value(t, a.press, Control.None)
	_ = ptr(&a, .Up, px, py)
	_ = ptr(&a, .Up, cx, cy)
	testing.expect_value(t, a.n_cmd, 0)
}

@(test)
test_blur_cancels_capture :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	x, y := plot_at(&c, 0.5, 0.9)
	_ = ptr(&a, .Down, x, y)
	testing.expect(t, ci.chart_capturing(&c))
	_ = adapter_focus(&a, false)
	testing.expect(t, !ci.chart_capturing(&c))
	testing.expect_value(t, a.clicks, 0)
}

@(test)
test_suspension_cancels_capture_and_presses :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	x, y := plot_at(&c, 0.5, 0.9)
	_ = ptr(&a, .Down, x, y)
	r := a.controls[0]
	a.press = .Start
	a.hot = .Start
	_ = adapter_resize(&a, window.Metrics{width = 0, height = 0, scale = 1, revision = 2})
	testing.expect(t, a.suspended)
	testing.expect(t, !ci.chart_capturing(&c), "suspension cancels the chart capture")
	testing.expect_value(t, a.press, Control.None)
	testing.expect_value(t, a.hot, Control.None)
	// No input while suspended.
	out := ptr(&a, .Down, f64(r.x + 1), f64(r.y + 1))
	testing.expect(t, !out.consumed)
}

@(test)
test_nonfinite_metrics_suspend :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	inf := math.inf_f64(1)
	_ = adapter_resize(&a, window.Metrics{width = inf, height = 560, scale = 1, pixel_w = 100, pixel_h = 100, revision = 2})
	testing.expect(t, a.suspended, "an infinite width is not a valid size")
	_ = adapter_resize(&a, window.Metrics{width = 332, height = inf, scale = 1, pixel_w = 100, pixel_h = 100, revision = 3})
	testing.expect(t, a.suspended, "an infinite height is not a valid size")
	_ = adapter_resize(&a, window.Metrics{width = 332, height = 560, scale = 1, pixel_w = 332, pixel_h = 560, revision = 4})
	testing.expect(t, !a.suspended, "valid metrics resume input")
}

// A drag that starts on the tooltip panel belongs to the panel: it never becomes a bucket
// click.
@(test)
test_panel_drag_without_click :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	x, y := plot_at(&c, 0.5, 0.9)
	_ = ptr(&a, .Move, x, y)
	sc, st := ci.chart_scene(&c)
	testing.expect_value(t, st, ci.Status.Ok)
	if !testing.expect(t, sc.tooltip.active, "hover opens the tooltip") {
		return
	}
	px := f64(sc.tooltip.bounds.x + sc.tooltip.bounds.width / 2)
	py := f64(sc.tooltip.bounds.y + sc.tooltip.bounds.height / 2)
	_ = ptr(&a, .Move, px, py) // onto the panel
	clicks, toggles := a.clicks, a.toggles
	_ = ptr(&a, .Down, px, py)
	_ = ptr(&a, .Drag, px + 1, py + 1)
	_ = ptr(&a, .Up, px + 1, py + 1)
	testing.expect_value(t, a.clicks, clicks)
	testing.expect_value(t, a.toggles, toggles)
	testing.expect(t, !ci.chart_capturing(&c))
}

// The legend toggles exactly once per press and release, on the item that was pressed.
@(test)
test_legend_toggles_once_per_click :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	sc, st := ci.chart_scene(&c)
	testing.expect_value(t, st, ci.Status.Ok)
	if !testing.expect(t, len(sc.legend) == SERIES_COUNT) {
		return
	}
	last := sc.legend[len(sc.legend) - 1]
	x, y := f64(last.rect.x + last.rect.width / 2), f64(last.rect.y + last.rect.height / 2)
	series := last.series
	was := ci.chart_series_visible(&c, series)
	_ = ptr(&a, .Move, x, y)
	_ = ptr(&a, .Down, x, y)
	testing.expect_value(t, a.toggles, 0) // not before release
	_ = ptr(&a, .Up, x, y)
	testing.expect_value(t, a.toggles, 1)
	testing.expect_value(t, a.last_toggle, series)
	testing.expect_value(t, ci.chart_series_visible(&c, series), !was)
	// A second press and release toggles it back, again exactly once.
	sc2, _ := ci.chart_scene(&c)
	item := sc2.legend[len(sc2.legend) - 1]
	x2, y2 := f64(item.rect.x + item.rect.width / 2), f64(item.rect.y + item.rect.height / 2)
	_ = ptr(&a, .Down, x2, y2)
	_ = ptr(&a, .Up, x2, y2)
	testing.expect_value(t, a.toggles, 2)
	testing.expect_value(t, ci.chart_series_visible(&c, series), was)
}

@(test)
test_format_value_follows_retry_contract :: proc(t: ^testing.T) {
	small: [2]u8
	big: [64]u8
	n := format_value(nil, 12345, small[:])
	testing.expect_value(t, n, len("1.2万")) // the required length, not the truncated one
	n2 := format_value(nil, 12345, big[:])
	testing.expect_value(t, n2, n)
	testing.expect_value(t, string(big[:n2]), "1.2万")
	testing.expect_value(t, format_value(nil, 1500, big[:]), 4)
	testing.expect_value(t, string(big[:4]), "1500")
}
