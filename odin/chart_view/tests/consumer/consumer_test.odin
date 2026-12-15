package chart_view_consumer_test

// External consumer of the public headless API (`../../interaction`). Only exported
// procedures are used. Every expectation is hand computed from the design contract
// (design.md "Acceptance matrix"), never derived through the code under test, except the
// differential tests, which compare against the independent `odin/charts` full layout.
//
// Fixture geometry (logical window points, origin top left):
//   bounds {0,0,348,180}, y axis 48, x axis 22  =>  plot x in [48,348], y in [0,158]
//   min slot width 40, plot width W = 300       =>  N buckets: C = max(300, 40N), M = C-300

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import charts "../../../charts"
import ci "../../interaction"

PLOT_X :: f64(48)
PLOT_Y :: f64(20) // a y that is inside the plot for every fixture here

series3 :: proc() -> [3]ci.Series_In {
	return {
		{label = "alpha-series", color = ci.Hsla{0.05, 0.6, 0.5, 1}},
		{label = "beta-series", color = ci.Hsla{0.35, 0.6, 0.5, 1}},
		{label = "gamma-series", color = ci.Hsla{0.65, 0.6, 0.5, 1}},
	}
}

// val is the deterministic fixture value of bucket b, series s. Bucket 2 holds the peak.
val :: proc(b, s: int) -> f64 {
	if b == 2 {
		return f64(300 + s * 100)
	}
	return f64((b * 7 + s * 3) % 11 + 1) * 10
}

load :: proc(c: ^ci.Chart, n: int, series: []ci.Series_In) -> ci.Status {
	ns := len(series)
	vals := make([]f64, n * ns)
	defer delete(vals)
	buckets := make([]ci.Bucket_In, n)
	defer delete(buckets)
	for b in 0 ..< n {
		for s in 0 ..< ns {
			vals[b * ns + s] = val(b, s)
		}
		buckets[b] = ci.Bucket_In {
			label  = fmt.tprintf("b%d", b),
			values = vals[b * ns:(b + 1) * ns],
		}
	}
	st := ci.chart_set_data(c, series, buckets)
	free_all(context.temp_allocator)
	return st
}

// setup initializes c (min slot 40, bounds 348x180 in an 800x600 window) with n buckets.
setup :: proc(t: ^testing.T, c: ^ci.Chart, n: int, alloc := context.allocator) -> bool {
	if st := ci.chart_init(c, alloc); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		return false
	}
	cfg := ci.default_config()
	cfg.min_slot_width = charts.OptionalF32{value = 40, present = true}
	if st := ci.chart_set_config(c, cfg); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		return false
	}
	if st := ci.chart_set_bounds(c, charts.Rect2{0, 0, 348, 180}, charts.Size2{800, 600}); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		return false
	}
	s := series3()
	if st := load(c, n, s[:]); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		return false
	}
	return true
}

effects_are :: proc(got: []ci.Effect, want: ..ci.Effect) -> bool {
	if len(got) != len(want) {
		return false
	}
	for e, i in got {
		if e != want[i] {
			return false
		}
	}
	return true
}

has_bucket_click :: proc(got: []ci.Effect) -> bool {
	for e in got {
		if _, ok := e.(ci.Bucket_Clicked); ok {
			return true
		}
	}
	return false
}

// ---------------------------------------------------------------------------
// Independent interaction traces (hand authored: 20 slots x 40, W = 300)

@(test)
test_trace_pin_wheel_append_latest_start :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)

	// Initially pinned to M = 20*40 - 300 = 500.
	testing.expect_value(t, ci.chart_max_scroll(&c), f64(500))
	testing.expect_value(t, ci.chart_offset(&c), f64(500))
	testing.expect(t, ci.chart_pinned(&c))

	// Wheel +60 moves the viewport by -60 and unpins.
	r := ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dx = 60})
	testing.expect(t, r.consumed)
	testing.expect(t, r.redraw)
	testing.expect_value(t, ci.chart_offset(&c), f64(440))
	testing.expect(t, !ci.chart_pinned(&c))

	// Append one bucket: M becomes 540 but an unpinned viewport stays at 440.
	testing.expect_value(t, load_n(&c, 21), ci.Status.Ok)
	testing.expect_value(t, ci.chart_max_scroll(&c), f64(540))
	testing.expect_value(t, ci.chart_offset(&c), f64(440))

	r = ci.chart_dispatch(&c, ci.Latest{})
	testing.expect(t, r.consumed)
	testing.expect_value(t, ci.chart_offset(&c), f64(540))
	testing.expect(t, ci.chart_pinned(&c))

	// A pinned viewport follows growth.
	testing.expect_value(t, load_n(&c, 22), ci.Status.Ok)
	testing.expect_value(t, ci.chart_offset(&c), f64(580))

	r = ci.chart_dispatch(&c, ci.Start{})
	testing.expect(t, r.consumed)
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
	testing.expect(t, !ci.chart_pinned(&c))
}

load_n :: proc(c: ^ci.Chart, n: int) -> ci.Status {
	s := series3()
	return load(c, n, s[:])
}

@(test)
test_trace_start_unpins_even_without_travel :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 3) { 	// 3*40 < 300: M = 0
		return
	}
	defer ci.chart_destroy(&c)
	testing.expect_value(t, ci.chart_max_scroll(&c), f64(0))
	testing.expect(t, ci.chart_pinned(&c))
	ci.chart_dispatch(&c, ci.Start{})
	testing.expect(t, !ci.chart_pinned(&c))
	ci.chart_dispatch(&c, ci.Latest{})
	testing.expect(t, ci.chart_pinned(&c))
}

@(test)
test_trace_wheel_noop_is_not_consumed :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 3) {
		return
	}
	defer ci.chart_destroy(&c)
	r := ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dx = 60})
	testing.expect(t, !r.consumed)
	testing.expect(t, !r.redraw)
	testing.expect_value(t, len(r.effects), 0)
}

@(test)
test_trace_wheel_variants :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	// Ordinary vertical input is ignored and propagates.
	r := ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dy = 30})
	testing.expect(t, !r.consumed)
	testing.expect_value(t, ci.chart_offset(&c), f64(500))
	// Shift falls back to vertical when horizontal is negligible.
	r = ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dy = 30, shift = true})
	testing.expect(t, r.consumed)
	testing.expect_value(t, ci.chart_offset(&c), f64(470))
	// Lines count as 40 points: dx = +1 line -> -40.
	r = ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dx = 1, lines = true})
	testing.expect(t, r.consumed)
	testing.expect_value(t, ci.chart_offset(&c), f64(430))
	// Negative delta moves forward and clamps at M, repinning.
	r = ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dx = -900})
	testing.expect_value(t, ci.chart_offset(&c), f64(500))
	testing.expect(t, ci.chart_pinned(&c))
	// Over-travel to the start clamps at zero.
	ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dx = 9000})
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
	// Nonfinite deltas and positions are ignored.
	zero: f64
	nan := zero / zero
	r = ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dx = nan})
	testing.expect(t, !r.consumed)
	r = ci.chart_dispatch(&c, ci.Wheel{pos = {nan, PLOT_Y}, dx = 5})
	testing.expect(t, !r.consumed)
	// Outside the plot nothing moves.
	r = ci.chart_dispatch(&c, ci.Wheel{pos = {10, PLOT_Y}, dx = -50})
	testing.expect(t, !r.consumed)
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
}

@(test)
test_trace_left_edge_drag_emits_on_second_move :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_dispatch(&c, ci.Start{})
	r := ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
	testing.expect(t, r.consumed)
	testing.expect(t, ci.chart_capturing(&c))
	r = ci.chart_dispatch(&c, ci.Drag{pos = {140, PLOT_Y}})
	testing.expect(t, r.consumed)
	testing.expect_value(t, len(r.effects), 0) // accumulator -40
	r = ci.chart_dispatch(&c, ci.Drag{pos = {180, PLOT_Y}})
	testing.expect(t, effects_are(r.effects, ci.Edge_Pan{direction = -1}))
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
	// The accumulator reset: the next 40 points do not emit again.
	r = ci.chart_dispatch(&c, ci.Drag{pos = {220, PLOT_Y}})
	testing.expect_value(t, len(r.effects), 0)
	r = ci.chart_dispatch(&c, ci.Up{pos = {220, PLOT_Y}})
	testing.expect(t, r.consumed)
	testing.expect(t, !ci.chart_capturing(&c))
	testing.expect(t, !has_bucket_click(r.effects))
}

@(test)
test_trace_right_edge_drag_continues_outside_plot :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	// Pinned at M = 500. Dragging left (x decreasing) pushes outward at the right edge.
	ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
	r := ci.chart_dispatch(&c, ci.Drag{pos = {60, PLOT_Y}})
	testing.expect_value(t, len(r.effects), 0)
	r = ci.chart_dispatch(&c, ci.Drag{pos = {20, PLOT_Y}}) // outside the plot: still captured
	testing.expect(t, effects_are(r.effects, ci.Edge_Pan{direction = 1}))
	testing.expect_value(t, ci.chart_offset(&c), f64(500))
	ci.chart_dispatch(&c, ci.Up{pos = {20, PLOT_Y}})
	testing.expect(t, !ci.chart_capturing(&c))
}

@(test)
test_trace_edge_reversal_and_interior_landing_do_not_count :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_dispatch(&c, ci.Start{})
	ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
	ci.chart_dispatch(&c, ci.Drag{pos = {140, PLOT_Y}}) // acc -40 at the left edge
	// Reversal: moving back toward the interior pans by +20 and clears the accumulator.
	ci.chart_dispatch(&c, ci.Drag{pos = {120, PLOT_Y}})
	testing.expect_value(t, ci.chart_offset(&c), f64(20))
	// Landing on the edge from the interior (prev = 20) contributes nothing, even for -80.
	r := ci.chart_dispatch(&c, ci.Drag{pos = {200, PLOT_Y}})
	testing.expect_value(t, len(r.effects), 0)
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
	// A further outward -70 starts from zero: 70 < threshold 80.
	r = ci.chart_dispatch(&c, ci.Drag{pos = {270, PLOT_Y}})
	testing.expect_value(t, len(r.effects), 0)
	// 10 more crosses the threshold exactly once.
	r = ci.chart_dispatch(&c, ci.Drag{pos = {280, PLOT_Y}})
	testing.expect(t, effects_are(r.effects, ci.Edge_Pan{direction = -1}))
}

@(test)
test_trace_edge_disabled_for_invalid_threshold :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	cfg := ci.chart_config(&c)
	cfg.edge_pan_threshold = 0
	testing.expect_value(t, ci.chart_set_config(&c, cfg), ci.Status.Ok)
	ci.chart_dispatch(&c, ci.Start{})
	ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
	ci.chart_dispatch(&c, ci.Drag{pos = {140, PLOT_Y}})
	r := ci.chart_dispatch(&c, ci.Drag{pos = {400, PLOT_Y}})
	testing.expect_value(t, len(r.effects), 0)
}

@(test)
test_trace_click_slop_and_return_after_drag :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_dispatch(&c, ci.Start{})
	// x = 100 -> local 52 -> slot 1.
	ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
	r := ci.chart_dispatch(&c, ci.Up{pos = {100, PLOT_Y}})
	testing.expect(t, effects_are(r.effects, ci.Bucket_Clicked{index = 1}))

	// Jitter below 3 points still clicks and does not pan.
	ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
	ci.chart_dispatch(&c, ci.Drag{pos = {102, PLOT_Y}})
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
	r = ci.chart_dispatch(&c, ci.Up{pos = {102.9, PLOT_Y}})
	testing.expect(t, effects_are(r.effects, ci.Bucket_Clicked{index = 1}))

	// Exactly 3 points latches the pan: no click.
	ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
	r = ci.chart_dispatch(&c, ci.Up{pos = {103, PLOT_Y}})
	testing.expect(t, !has_bucket_click(r.effects))

	// Crossing the dead zone and returning cannot click, and the pan applied the full
	// displacement: down 100 -> 150 (+50 pan target) -> back to 100 -> net 0.
	ci.chart_dispatch(&c, ci.Start{})
	ci.chart_dispatch(&c, ci.Down{pos = {200, PLOT_Y}})
	ci.chart_dispatch(&c, ci.Drag{pos = {150, PLOT_Y}}) // offset +50
	testing.expect_value(t, ci.chart_offset(&c), f64(50))
	ci.chart_dispatch(&c, ci.Drag{pos = {200, PLOT_Y}}) // back to 0
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
	r = ci.chart_dispatch(&c, ci.Up{pos = {200, PLOT_Y}})
	testing.expect(t, !has_bucket_click(r.effects))
}

@(test)
test_trace_release_outside_and_lost_button :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_dispatch(&c, ci.Start{})
	// Release below the plot: capture ends, no click.
	ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
	r := ci.chart_dispatch(&c, ci.Up{pos = {100, 400}})
	testing.expect(t, r.consumed)
	testing.expect(t, !ci.chart_capturing(&c))
	testing.expect(t, !has_bucket_click(r.effects))
	// A Move without the button (lost release) ends the capture; the later Up is ignored.
	ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
	ci.chart_dispatch(&c, ci.Move{pos = {101, PLOT_Y}})
	testing.expect(t, !ci.chart_capturing(&c))
	r = ci.chart_dispatch(&c, ci.Up{pos = {101, PLOT_Y}})
	testing.expect(t, !r.consumed)
	testing.expect(t, !has_bucket_click(r.effects))
	// Cancel (focus loss) ends capture and hover.
	ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
	ci.chart_dispatch(&c, ci.Cancel{})
	testing.expect(t, !ci.chart_capturing(&c))
	// Drag without a capture is not consumed.
	r = ci.chart_dispatch(&c, ci.Drag{pos = {140, PLOT_Y}})
	testing.expect(t, !r.consumed)
}

@(test)
test_hover_dedup_resets_effects_and_cancels_on_leave :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_dispatch(&c, ci.Start{})
	r := ci.chart_dispatch(&c, ci.Move{pos = {68, PLOT_Y}}) // slot 0
	testing.expect(t, effects_are(r.effects, ci.Hover_Changed{has = true, index = 0}))
	idx, has := ci.chart_hover(&c)
	testing.expect(t, has && idx == 0)
	// Same bucket again: no transition, no effect (transient effects reset every step).
	r = ci.chart_dispatch(&c, ci.Move{pos = {69, PLOT_Y}})
	testing.expect_value(t, len(r.effects), 0)
	// Same-frame A -> B on the far side of the plot.
	r = ci.chart_dispatch(&c, ci.Move{pos = {338, PLOT_Y}}) // slot 7
	testing.expect(t, effects_are(r.effects, ci.Hover_Changed{has = true, index = 7}))
	r = ci.chart_dispatch(&c, ci.Leave{})
	testing.expect(t, effects_are(r.effects, ci.Hover_Changed{has = false, index = 0}))
	_, has = ci.chart_hover(&c)
	testing.expect(t, !has)
	// Nonfinite motion is ignored.
	zero: f64
	nan := zero / zero
	r = ci.chart_dispatch(&c, ci.Move{pos = {nan, 5}})
	testing.expect_value(t, len(r.effects), 0)
}

@(test)
test_down_clears_hover_and_suppresses_hover_during_capture :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_dispatch(&c, ci.Start{})
	ci.chart_dispatch(&c, ci.Move{pos = {338, PLOT_Y}})
	r := ci.chart_dispatch(&c, ci.Down{pos = {338, PLOT_Y}})
	testing.expect(t, r.consumed)
	_, has := ci.chart_hover(&c)
	testing.expect(t, !has)
	// Wheel is suppressed while capturing.
	r = ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dx = 60})
	testing.expect(t, !r.consumed)
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
}

@(test)
test_hover_cleared_by_wheel_motion_and_stale_after_resize_and_data :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_dispatch(&c, ci.Start{})
	ci.chart_dispatch(&c, ci.Move{pos = {338, PLOT_Y}})
	_, has := ci.chart_hover(&c)
	testing.expect(t, has)
	ci.chart_dispatch(&c, ci.Wheel{pos = {338, PLOT_Y}, dx = -80})
	_, has = ci.chart_hover(&c)
	testing.expect(t, !has)

	// Resize while hovered: bucket 7 leaves the viewport (plot shrinks to 100).
	ci.chart_dispatch(&c, ci.Start{})
	ci.chart_dispatch(&c, ci.Move{pos = {338, PLOT_Y}})
	idx, h2 := ci.chart_hover(&c)
	testing.expect(t, h2 && idx == 7)
	testing.expect_value(t, ci.chart_set_bounds(&c, charts.Rect2{0, 0, 148, 180}, charts.Size2{800, 600}), ci.Status.Ok)
	_, h2 = ci.chart_hover(&c)
	testing.expect(t, !h2)
	testing.expect(t, effects_are(ci.chart_effects(&c), ci.Hover_Changed{has = false, index = 0}))

	// Data replacement with fewer buckets drops an out-of-range hover.
	testing.expect_value(t, ci.chart_set_bounds(&c, charts.Rect2{0, 0, 348, 180}, charts.Size2{800, 600}), ci.Status.Ok)
	ci.chart_dispatch(&c, ci.Move{pos = {338, PLOT_Y}})
	_, h2 = ci.chart_hover(&c)
	testing.expect(t, h2)
	testing.expect_value(t, load_n(&c, 5), ci.Status.Ok)
	_, h2 = ci.chart_hover(&c)
	testing.expect(t, !h2)
}

@(test)
test_tooltip_panel_pans_but_never_clicks_through :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_dispatch(&c, ci.Start{})
	ci.chart_dispatch(&c, ci.Move{pos = {68, PLOT_Y}})
	sc, st := ci.chart_scene(&c)
	testing.expect_value(t, st, ci.Status.Ok)
	testing.expect(t, sc.tooltip.active)
	if !sc.tooltip.active {
		return
	}
	b := sc.tooltip.bounds
	testing.expect(t, b.width > 0 && b.height > 0)
	// Tooltip stays inside the window viewport.
	testing.expect(t, b.x >= 0 && b.y >= 0 && b.x + b.width <= 800 && b.y + b.height <= 600)
	mid := [2]f64{f64(b.x + b.width * 0.5), f64(b.y + b.height * 0.5)}
	r := ci.chart_dispatch(&c, ci.Down{pos = mid})
	testing.expect(t, r.consumed)
	testing.expect(t, ci.chart_capturing(&c))
	r = ci.chart_dispatch(&c, ci.Up{pos = mid})
	testing.expect(t, r.consumed)
	testing.expect(t, !has_bucket_click(r.effects))
	// A hidden tooltip leaves no stale bounds.
	ci.chart_dispatch(&c, ci.Leave{})
	sc2, _ := ci.chart_scene(&c)
	testing.expect(t, !sc2.tooltip.active)
}

@(test)
test_tooltip_total_uses_compact_formatter_and_japanese_formatter :: proc(t: ^testing.T) {
	c: ci.Chart
	if st := ci.chart_init(&c, context.allocator); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		return
	}
	defer ci.chart_destroy(&c)
	series := []ci.Series_In{{label = "合計", color = ci.Hsla{0.1, 0.6, 0.5, 1}}}
	rows := [][]f64{{1500}, {100000}}
	buckets := []ci.Bucket_In{{label = "月曜", values = rows[0]}, {label = "火曜", values = rows[1]}}
	testing.expect_value(t, ci.chart_set_data(&c, series, buckets), ci.Status.Ok)
	testing.expect_value(t, ci.chart_set_bounds(&c, charts.Rect2{0, 0, 348, 180}, charts.Size2{800, 600}), ci.Status.Ok)
	testing.expect_value(t, ci.chart_series_label(&c, 0), "合計")
	testing.expect_value(t, ci.chart_bucket_label(&c, 1), "火曜")

	// Default formatter: 1500 -> "1.5K" in the tooltip total.
	ci.chart_dispatch(&c, ci.Move{pos = {PLOT_X + 10, PLOT_Y}})
	sc, st := ci.chart_scene(&c)
	testing.expect_value(t, st, ci.Status.Ok)
	if sc.tooltip.active {
		testing.expect_value(t, ci.chart_text(&c, sc.tooltip.total_text), "1.5K")
	} else {
		testing.expect(t, false, "tooltip inactive on a hovered bucket")
	}

	// A custom formatter with Japanese units applies to ticks, rows and total.
	ci.chart_set_formatter(&c, ci.Formatter{format = man_format})
	sc, st = ci.chart_scene(&c)
	testing.expect_value(t, st, ci.Status.Ok)
	found := false
	for tick in sc.ticks {
		if strings.contains(ci.chart_text(&c, tick.text), "万") {
			found = true
		}
	}
	testing.expect(t, found, "no Japanese unit among the Y ticks")
	if sc.tooltip.active {
		testing.expect_value(t, ci.chart_text(&c, sc.tooltip.total_text), "1500")
	}
	// Restoring the nil formatter returns to compact output.
	ci.chart_set_formatter(&c, ci.Formatter{})
	sc, _ = ci.chart_scene(&c)
	if sc.tooltip.active {
		testing.expect_value(t, ci.chart_text(&c, sc.tooltip.total_text), "1.5K")
	}
}

// man_format prints values >= 10000 as a multiple of 万 and smaller values verbatim. It
// honors the required-length retry protocol.
man_format :: proc(user: rawptr, value: f64, dst: []u8) -> int {
	buf: [64]u8
	n := 0
	v := i64(value)
	unit := ""
	if v >= 10000 {
		v /= 10000
		unit = "万"
	}
	digits: [24]u8
	k := 0
	if v == 0 {
		digits[0] = '0'
		k = 1
	}
	for v > 0 {
		digits[k] = u8('0' + v % 10)
		v /= 10
		k += 1
	}
	for i := k - 1; i >= 0; i -= 1 {
		buf[n] = digits[i]
		n += 1
	}
	for b in transmute([]u8)unit {
		buf[n] = b
		n += 1
	}
	if n <= len(dst) {
		copy(dst, buf[:n])
	}
	return n
}

@(test)
test_legend_toggle_wrapped_rows_and_visibility_rules :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 5) {
		return
	}
	defer ci.chart_destroy(&c)
	// Narrow chart: every long legend entry wraps to its own row.
	testing.expect_value(t, ci.chart_set_bounds(&c, charts.Rect2{0, 0, 100, 180}, charts.Size2{800, 600}), ci.Status.Ok)
	sc, st := ci.chart_scene(&c)
	testing.expect_value(t, st, ci.Status.Ok)
	testing.expect_value(t, len(sc.legend), 3)
	if len(sc.legend) != 3 {
		return
	}
	testing.expect(t, sc.legend[1].rect.y > sc.legend[0].rect.y)
	testing.expect(t, sc.legend[2].rect.y > sc.legend[1].rect.y)
	r2 := sc.legend[2].rect
	pos := [2]f64{f64(r2.x + r2.width * 0.5), f64(r2.y + r2.height * 0.5)}
	r := ci.chart_dispatch(&c, ci.Down{pos = pos})
	testing.expect(t, r.consumed)
	testing.expect_value(t, len(r.effects), 0) // a press alone does not toggle
	r = ci.chart_dispatch(&c, ci.Up{pos = pos})
	testing.expect(t, effects_are(r.effects, ci.Legend_Toggled{index = 2, visible = false}))
	testing.expect(t, !ci.chart_series_visible(&c, 2))
	// Press on one entry and release on another: no toggle.
	sc, _ = ci.chart_scene(&c)
	r0 := sc.legend[0].rect
	p0 := [2]f64{f64(r0.x + r0.width * 0.5), f64(r0.y + r0.height * 0.5)}
	ci.chart_dispatch(&c, ci.Down{pos = p0})
	r = ci.chart_dispatch(&c, ci.Up{pos = pos})
	testing.expect_value(t, len(r.effects), 0)
	testing.expect(t, ci.chart_series_visible(&c, 0))

	// Invalid and unchanged setters are ignored.
	testing.expect(t, !ci.chart_set_series_visible(&c, -1, true))
	testing.expect(t, !ci.chart_set_series_visible(&c, 3, true))
	testing.expect(t, !ci.chart_set_series_visible(&c, 0, true))
	_, ok := ci.chart_toggle_series(&c, 9)
	testing.expect(t, !ok)
}

@(test)
test_visibility_preserved_only_for_identical_ordered_labels :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 5) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_set_series_visible(&c, 0, false)
	// Same labels, different colors: flags preserved.
	s := series3()
	s[0].color = ci.Hsla{0.9, 0.5, 0.5, 1}
	testing.expect_value(t, load(&c, 5, s[:]), ci.Status.Ok)
	testing.expect(t, !ci.chart_series_visible(&c, 0))
	// Reordered labels: reset to all visible.
	s2 := series3()
	s2[0], s2[1] = s2[1], s2[0]
	ci.chart_set_series_visible(&c, 0, false)
	testing.expect_value(t, load(&c, 5, s2[:]), ci.Status.Ok)
	for v in ci.chart_visible_series(&c) {
		testing.expect(t, v)
	}
	// Changed count: reset.
	ci.chart_set_series_visible(&c, 0, false)
	s3 := series3()
	testing.expect_value(t, load(&c, 5, s3[:2]), ci.Status.Ok)
	for v in ci.chart_visible_series(&c) {
		testing.expect(t, v)
	}
}

// ---------------------------------------------------------------------------
// Import validation and borrowed-input independence

@(test)
test_import_rejects_invalid_and_keeps_state :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 6) {
		return
	}
	defer ci.chart_destroy(&c)
	rev := ci.chart_revision(&c)
	peak := ci.chart_peak(&c)

	bad := []ci.Series_In{{label = "\xff", color = {}}}
	testing.expect_value(t, ci.chart_set_data(&c, bad, nil), ci.Status.Invalid_UTF8)
	row := []f64{1}
	bad_bucket := []ci.Bucket_In{{label = "\xc3\x28", values = row}}
	ok_series := []ci.Series_In{{label = "a", color = {}}}
	testing.expect_value(t, ci.chart_set_data(&c, ok_series, bad_bucket), ci.Status.Invalid_UTF8)
	big := []f64{max(f64), max(f64)}
	inf_bucket := []ci.Bucket_In{{label = "x", values = big}}
	testing.expect_value(t, ci.chart_set_data(&c, ok_series, inf_bucket), ci.Status.Non_Finite)

	testing.expect_value(t, ci.chart_bucket_count(&c), 6)
	testing.expect_value(t, ci.chart_series_count(&c), 3)
	testing.expect_value(t, ci.chart_revision(&c), rev)
	testing.expect_value(t, ci.chart_peak(&c), peak)
	testing.expect_value(t, ci.chart_bucket_label(&c, 5), "b5")
}

@(test)
test_import_is_independent_of_caller_buffers :: proc(t: ^testing.T) {
	c: ci.Chart
	if st := ci.chart_init(&c, context.allocator); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		return
	}
	defer ci.chart_destroy(&c)
	label := make([]u8, 4)
	defer delete(label)
	copy(label, "日")
	name := make([]u8, 3)
	defer delete(name)
	copy(name, "abc")
	row := []f64{5, 6}
	series := []ci.Series_In{{label = string(name), color = {}}}
	buckets := []ci.Bucket_In{{label = string(label[:3]), values = row}}
	testing.expect_value(t, ci.chart_set_data(&c, series, buckets), ci.Status.Ok)
	// Mutate every caller buffer after import.
	for i in 0 ..< len(label) {
		label[i] = 'Z'
	}
	for i in 0 ..< len(name) {
		name[i] = 'Z'
	}
	row[0], row[1] = 99, 99
	testing.expect_value(t, ci.chart_bucket_label(&c, 0), "日")
	testing.expect_value(t, ci.chart_series_label(&c, 0), "abc")
	got := ci.chart_row(&c, 0)
	testing.expect_value(t, len(got), 2)
	testing.expect_value(t, got[0], f64(5))
	testing.expect_value(t, got[1], f64(6))
	// Configuration strings are copied as well.
	cfg := ci.default_config()
	text := make([]u8, len("なし"))
	defer delete(text)
	copy(text, "なし")
	cfg.empty_label = string(text)
	testing.expect_value(t, ci.chart_set_config(&c, cfg), ci.Status.Ok)
	text[0] = 'Z'
	testing.expect_value(t, ci.chart_empty_label(&c), "なし")
}

@(test)
test_two_owners_are_independent :: proc(t: ^testing.T) {
	a, b: ci.Chart
	if !setup(t, &a, 20) || !setup(t, &b, 3) {
		ci.chart_destroy(&a)
		return
	}
	defer ci.chart_destroy(&a)
	defer ci.chart_destroy(&b)
	ci.chart_dispatch(&a, ci.Start{})
	testing.expect_value(t, ci.chart_offset(&a), f64(0))
	testing.expect_value(t, ci.chart_max_scroll(&a), f64(500))
	testing.expect_value(t, ci.chart_max_scroll(&b), f64(0))
	ci.chart_set_series_visible(&a, 1, false)
	testing.expect(t, ci.chart_series_visible(&b, 1))
	// Views from one owner survive mutation of the other.
	sa, _ := ci.chart_scene(&a)
	cols := len(sa.columns)
	ci.chart_dispatch(&b, ci.Wheel{pos = {100, PLOT_Y}, dx = 5})
	testing.expect_value(t, len(sa.columns), cols)
}

@(test)
test_destroy_is_idempotent_and_zeroes_owner :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	mem.tracking_allocator_init(&g, context.allocator)
	defer mem.tracking_allocator_destroy(&g)
	c: ci.Chart
	testing.expect(t, setup(t, &c, 8, mem.tracking_allocator(&g)))
	ci.chart_dispatch(&c, ci.Move{pos = {68, PLOT_Y}})
	ci.chart_destroy(&c)
	ci.chart_destroy(&c)
	testing.expect_value(t, len(g.allocation_map), 0)
	testing.expect_value(t, len(g.bad_free_array), 0)
	// A zero owner cannot be used: init is required again.
	testing.expect_value(t, ci.chart_set_data(&c, nil, nil), ci.Status.Bad_Argument)
}

// ---------------------------------------------------------------------------
// Differential: windowed scene vs the full odin/charts layout

compare_with_full :: proc(t: ^testing.T, c: ^ci.Chart, n: int, loc := #caller_location) {
	sc, st := ci.chart_scene(c)
	testing.expect_value(t, st, ci.Status.Ok, loc = loc)
	if st != .Ok {
		return
	}
	rows := make([][]f64, n)
	defer delete(rows)
	for i in 0 ..< n {
		rows[i] = ci.chart_row(c, i)
	}
	storage: charts.Storage
	charts.init_storage(&storage, context.allocator)
	defer charts.destroy_storage(&storage)
	slot := sc.slot_width
	plot_h := sc.plot.height
	full, fst := charts.compute_stacked_bar_layout(
		rows,
		ci.chart_visible_series(c),
		charts.Rect2{0, 0, f32(f64(n) * slot), plot_h},
		charts.StackedBarLayoutParams {
			target_y_ticks = 4,
			bar_gap_ratio = 0.28,
			max_bar_width = charts.OptionalF32{value = 44, present = true},
			min_bar_width = 2,
		},
		&storage,
	)
	testing.expect_value(t, fst, charts.Status.Ok, loc = loc)
	testing.expect_value(t, sc.scale_max, full.scale.max, loc = loc)
	testing.expect_value(t, len(sc.gridlines), len(full.gridlines), loc = loc)
	if len(sc.gridlines) == len(full.gridlines) {
		for g, i in sc.gridlines {
			testing.expect_value(t, g.value, full.gridlines[i].value, loc = loc)
			testing.expect(t, abs(g.y - full.gridlines[i].y) < 1e-3, "gridline y differs", loc = loc)
		}
	}
	testing.expect_value(t, len(sc.columns), sc.last_bucket - sc.first_bucket, loc = loc)
	for col, k in sc.columns {
		testing.expect_value(t, col.bucket_index, sc.first_bucket + k, loc = loc)
		ref := full.columns[col.bucket_index]
		testing.expect_value(t, col.total, ref.total, loc = loc)
		testing.expect(t, abs(col.slot_x - (ref.slot_x - f32(sc.offset))) < 1e-2, "slot_x differs", loc = loc)
		testing.expect(t, abs(col.bar_width - ref.bar_width) < 1e-3, "bar width differs", loc = loc)
		testing.expect(t, abs(col.bar_x - (ref.bar_x - f32(sc.offset))) < 1e-2, "bar_x differs", loc = loc)
		testing.expect(t, abs(col.stack_top_y - ref.stack_top_y) < 1e-3, "stack top differs", loc = loc)
		testing.expect_value(t, len(col.segments), len(ref.segments), loc = loc)
		if len(col.segments) == len(ref.segments) {
			for seg, j in col.segments {
				rs := ref.segments[j]
				testing.expect_value(t, seg.series_index, rs.series_index, loc = loc)
				testing.expect(t, abs(seg.rect.y - rs.rect.y) < 1e-3, "segment y differs", loc = loc)
				testing.expect(t, abs(seg.rect.height - rs.rect.height) < 1e-3, "segment height differs", loc = loc)
				testing.expect_value(t, seg.is_topmost, rs.is_topmost, loc = loc)
			}
		}
	}
}

@(test)
test_windowed_layout_matches_full_layout_with_offscreen_peak :: proc(t: ^testing.T) {
	c: ci.Chart
	n := 30
	if !setup(t, &c, n) {
		return
	}
	defer ci.chart_destroy(&c)
	// Pinned at M = 900: slots 22..30 visible, the peak (bucket 2) is far offscreen.
	sc, _ := ci.chart_scene(&c)
	testing.expect_value(t, sc.first_bucket, 22)
	testing.expect_value(t, sc.last_bucket, 30)
	compare_with_full(t, &c, n)

	// Hidden first series: the summary must land in the first enabled series.
	ci.chart_set_series_visible(&c, 0, false)
	compare_with_full(t, &c, n)
	// Toggling the peak series off and on changes the global scale consistently.
	ci.chart_set_series_visible(&c, 2, false)
	compare_with_full(t, &c, n)
	ci.chart_set_series_visible(&c, 2, true)
	ci.chart_set_series_visible(&c, 0, true)

	// Fractional and exact boundary offsets.
	for off in ([]f64{0, 1, 39.5, 40, 40.25, 100, 898.5, 899, 899.5}) {
		ci.chart_dispatch(&c, ci.Start{})
		ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dx = -off}) // offset = off
		// Wheel offsets within one point repin to the latest slot.
		expected := f64(900) if off >= 899 else off
		testing.expect_value(t, ci.chart_offset(&c), expected)
		compare_with_full(t, &c, n)
	}
}

@(test)
test_windowed_layout_all_hidden_and_empty :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 10) {
		return
	}
	defer ci.chart_destroy(&c)
	for i in 0 ..< 3 {
		ci.chart_set_series_visible(&c, i, false)
	}
	sc, st := ci.chart_scene(&c)
	testing.expect_value(t, st, ci.Status.Ok)
	testing.expect_value(t, ci.chart_peak(&c), f64(0))
	for col in sc.columns {
		testing.expect_value(t, len(col.segments), 0)
	}
	testing.expect_value(t, load_n(&c, 0), ci.Status.Ok)
	sc, st = ci.chart_scene(&c)
	testing.expect_value(t, st, ci.Status.Ok)
	testing.expect(t, sc.empty)
	testing.expect_value(t, len(sc.columns), 0)
	_, hit := ci.chart_hit_test(&c, {100, PLOT_Y})
	testing.expect(t, !hit)
}

@(test)
test_ragged_rows_missing_values_count_as_zero :: proc(t: ^testing.T) {
	c: ci.Chart
	if st := ci.chart_init(&c, context.allocator); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		return
	}
	defer ci.chart_destroy(&c)
	series := []ci.Series_In{{label = "a", color = {}}, {label = "b", color = {}}}
	r0 := []f64{10}
	r1 := []f64{10, 30, 99} // an extra value beyond the series
	r2 := []f64{}
	buckets := []ci.Bucket_In{{label = "x", values = r0}, {label = "y", values = r1}, {label = "z", values = r2}}
	testing.expect_value(t, ci.chart_set_data(&c, series, buckets), ci.Status.Ok)
	// The extra value belongs to a series that does not exist: it is visible per the charts
	// missing-flag rule and included in the total, so the peak is 10 + 30 + 99.
	testing.expect_value(t, ci.chart_peak(&c), f64(139))
	_, st := ci.chart_scene(&c)
	testing.expect_value(t, st, ci.Status.Ok)
}

// ---------------------------------------------------------------------------
// Work bounds: 1,000 vs 100,000 buckets at a fixed slot and viewport

work_profile :: proc(t: ^testing.T, n: int) -> (rows, measures: u64, columns, growth: u64) {
	c: ci.Chart
	if !setup(t, &c, n) {
		return
	}
	defer ci.chart_destroy(&c)
	// Warm up: several pan steps at the tail.
	for i in 0 ..< 6 {
		ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dx = f64(i + 1) * 13})
	}
	before := ci.chart_stats(&c)
	for i in 0 ..< 10 {
		ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dx = 17 + f64(i)})
	}
	after := ci.chart_stats(&c)
	sc, _ := ci.chart_scene(&c)
	testing.expect(t, sc.last_bucket - sc.first_bucket <= 9, "visible bucket count exceeds the intersecting slots")
	return after.rows_visited - before.rows_visited, after.measurements - before.measurements, after.columns - before.columns, after.growth_events - before.growth_events
}

@(test)
test_work_is_independent_of_history_length :: proc(t: ^testing.T) {
	r1, m1, c1, g1 := work_profile(t, 1000)
	r2, m2, c2, g2 := work_profile(t, 100000)
	testing.expect_value(t, r1, r2)
	testing.expect_value(t, m1, m2)
	testing.expect_value(t, c1, c2)
	testing.expect_value(t, g1, u64(0))
	testing.expect_value(t, g2, u64(0))
	testing.expect(t, r1 > 0 && r1 <= 10 * 9, "rows visited per pan step must be bounded by the viewport")
}

// ---------------------------------------------------------------------------
// Allocation failure: an allocator that really fails the nth growth request

// Fail_Nth fails the growth request number fail_at. By default every later request fails
// too (persistent exhaustion, until fail_at is reset to 0). With transient set only that
// single request fails and every other request succeeds.
Fail_Nth :: struct {
	backing:   runtime.Allocator,
	count:     int, // growth requests seen
	fail_at:   int, // 1-based; 0 never fails
	failed:    bool,
	transient: bool,
}

fail_nth_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := (^Fail_Nth)(allocator_data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		// Scene access and hit testing retry allocation: a persistent failure holds until
		// reset, a transient one fails exactly the selected request.
		if f.fail_at > 0 && (f.count == f.fail_at || (f.count > f.fail_at && !f.transient)) {
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

Harness :: struct {
	track: mem.Tracking_Allocator,
	fail:  Fail_Nth,
}

harness_begin :: proc(h: ^Harness) -> runtime.Allocator {
	mem.tracking_allocator_init(&h.track, context.allocator)
	h.fail = Fail_Nth {
		backing = mem.tracking_allocator(&h.track),
	}
	return runtime.Allocator{procedure = fail_nth_proc, data = &h.fail}
}

harness_end :: proc(t: ^testing.T, h: ^Harness, loc := #caller_location) {
	testing.expect_value(t, len(h.track.allocation_map), 0, loc = loc)
	testing.expect_value(t, len(h.track.bad_free_array), 0, loc = loc)
	mem.tracking_allocator_destroy(&h.track)
}

// full_script exercises init, configuration, data replacement, layout growth, hover
// tooltip, formatting and a larger replacement. It stops at the first failing status.
full_script :: proc(c: ^ci.Chart, alloc: runtime.Allocator) -> ci.Status {
	if st := ci.chart_init(c, alloc); st != .Ok {
		return st
	}
	cfg := ci.default_config()
	cfg.min_slot_width = charts.OptionalF32{value = 40, present = true}
	if st := ci.chart_set_config(c, cfg); st != .Ok {
		return st
	}
	if st := ci.chart_set_bounds(c, charts.Rect2{0, 0, 348, 180}, charts.Size2{800, 600}); st != .Ok {
		return st
	}
	if st := load_n(c, 5); st != .Ok {
		return st
	}
	if st := ci.chart_prepare(c); st != .Ok {
		return st
	}
	if r := ci.chart_dispatch(c, ci.Move{pos = {68, PLOT_Y}}); r.status != .Ok {
		return r.status
	}
	if st := ci.chart_prepare(c); st != .Ok {
		return st
	}
	ci.chart_toggle_series(c, 1)
	if st := ci.chart_prepare(c); st != .Ok {
		return st
	}
	if st := load_n(c, 30); st != .Ok {
		return st
	}
	if r := ci.chart_dispatch(c, ci.Latest{}); r.status != .Ok {
		return r.status
	}
	return ci.chart_prepare(c)
}

@(test)
test_allocation_sweep_every_failure_point_rolls_back_without_leaks :: proc(t: ^testing.T) {
	// Count the growth requests of the successful path.
	total := 0
	{
		h: Harness
		a := harness_begin(&h)
		c: ci.Chart
		testing.expect_value(t, full_script(&c, a), ci.Status.Ok)
		total = h.fail.count
		ci.chart_destroy(&c)
		harness_end(t, &h)
	}
	testing.expect(t, total > 10, "the success path must allocate repeatedly")
	for n in 1 ..= total {
		h: Harness
		a := harness_begin(&h)
		h.fail.fail_at = n
		c: ci.Chart
		st := full_script(&c, a)
		testing.expectf(t, h.fail.failed, "failure %d of %d was never reached", n, total)
		testing.expectf(t, st == .Allocation_Failed, "failure %d: status %v", n, st)
		ci.chart_destroy(&c)
		harness_end(t, &h)
	}
}

@(test)
test_allocation_failure_in_set_data_preserves_previous_state_and_retries :: proc(t: ^testing.T) {
	// Count the requests of replacing 5 buckets with 30.
	count := 0
	{
		h: Harness
		a := harness_begin(&h)
		c: ci.Chart
		testing.expect(t, setup(t, &c, 5, a))
		ci.chart_prepare(&c)
		h.fail.count = 0
		testing.expect_value(t, load_n(&c, 30), ci.Status.Ok)
		count = h.fail.count
		ci.chart_destroy(&c)
		harness_end(t, &h)
	}
	testing.expect(t, count > 0)
	for n in 1 ..= count {
		h: Harness
		a := harness_begin(&h)
		c: ci.Chart
		if !setup(t, &c, 5, a) {
			ci.chart_destroy(&c)
			harness_end(t, &h)
			continue
		}
		ci.chart_set_series_visible(&c, 1, false)
		ci.chart_prepare(&c)
		rev, peak, off := ci.chart_revision(&c), ci.chart_peak(&c), ci.chart_offset(&c)

		h.fail.count, h.fail.fail_at, h.fail.failed = 0, n, false
		st := load_n(&c, 30)
		testing.expectf(t, st == .Allocation_Failed, "failure %d: status %v", n, st)
		testing.expect_value(t, ci.chart_bucket_count(&c), 5)
		testing.expect_value(t, ci.chart_revision(&c), rev)
		testing.expect_value(t, ci.chart_peak(&c), peak)
		testing.expect_value(t, ci.chart_offset(&c), off)
		testing.expect(t, !ci.chart_series_visible(&c, 1))
		testing.expect_value(t, ci.chart_bucket_label(&c, 4), "b4")

		// Retry from valid state.
		h.fail.fail_at = 0
		testing.expect_value(t, load_n(&c, 30), ci.Status.Ok)
		testing.expect_value(t, ci.chart_bucket_count(&c), 30)
		ci.chart_destroy(&c)
		harness_end(t, &h)
	}
}

@(test)
test_allocation_failure_in_prepare_publishes_no_scene_and_retries :: proc(t: ^testing.T) {
	count := 0
	{
		h: Harness
		a := harness_begin(&h)
		c: ci.Chart
		testing.expect(t, setup(t, &c, 5, a))
		ci.chart_prepare(&c)
		testing.expect_value(t, load_n(&c, 30), ci.Status.Ok)
		h.fail.count = 0
		testing.expect_value(t, ci.chart_prepare(&c), ci.Status.Ok)
		count = h.fail.count
		ci.chart_destroy(&c)
		harness_end(t, &h)
	}
	testing.expect(t, count > 0)
	for n in 1 ..= count {
		h: Harness
		a := harness_begin(&h)
		c: ci.Chart
		if !setup(t, &c, 5, a) {
			ci.chart_destroy(&c)
			harness_end(t, &h)
			continue
		}
		ci.chart_prepare(&c)
		testing.expect_value(t, load_n(&c, 30), ci.Status.Ok)
		h.fail.count, h.fail.fail_at, h.fail.failed = 0, n, false
		st := ci.chart_prepare(&c)
		testing.expectf(t, st == .Allocation_Failed, "failure %d: status %v", n, st)
		// The non-preparing accessor shows the invalidated scene itself.
		cur := ci.chart_current_scene(&c)
		testing.expect(t, !cur.valid)
		testing.expect_value(t, len(cur.columns), 0)
		sc, retry_status := ci.chart_scene(&c)
		testing.expect_value(t, retry_status, ci.Status.Allocation_Failed)
		testing.expect(t, !sc.valid)
		testing.expect_value(t, len(sc.columns), 0)
		// Hit regions are gone too, and input degrades to reported no-ops instead of using
		// stale geometry while the exhaustion persists.
		_, hit := ci.chart_hit_test(&c, {338, PLOT_Y})
		testing.expect(t, !hit)
		r := ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
		testing.expect(t, !r.consumed)
		testing.expect_value(t, r.status, ci.Status.Allocation_Failed)
		testing.expect(t, !ci.chart_capturing(&c))

		h.fail.fail_at = 0
		sc, st = ci.chart_scene(&c)
		testing.expect_value(t, st, ci.Status.Ok)
		testing.expect(t, sc.valid)
		testing.expect(t, len(sc.columns) > 0)
		ci.chart_destroy(&c)
		harness_end(t, &h)
	}
}
