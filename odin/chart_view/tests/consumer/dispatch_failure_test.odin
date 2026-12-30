package chart_view_consumer_test

// Dispatch failure semantics, configuration round trips, immediate offset clamping, the
// legend press getter and nonfinite gauge fields. Every expectation is derived from the
// design contract (design.md "Input and tooltip invariants"): a failed preparation is
// reported, never applies a geometry dependent event and never leaves capture or a pending
// press alive.

import draw_color "../../../../vendor/gekko/color"
import "base:runtime"
import "core:testing"
import charts "../../../charts"
import ci "../../interaction"

// ---------------------------------------------------------------------------
// A formatter that can be told to fail: an injectable, allocator independent preparation
// failure (a negative required length is rejected as Bad_Argument).

Gate :: struct {
	fail: bool,
}

gate_format :: proc(user: rawptr, value: f64, dst: []u8) -> int {
	g := (^Gate)(user)
	if g.fail {
		return -1
	}
	text, ok := charts.format_compact_value(value, dst)
	if !ok {
		return ci.FORMAT_STACK
	}
	return len(text)
}

// gated_setup builds a 20 bucket chart with the gate formatter installed (prepared, valid).
gated_setup :: proc(t: ^testing.T, c: ^ci.Chart, g: ^Gate) -> bool {
	if !setup(t, c, 20) {
		return false
	}
	ci.chart_set_formatter(c, ci.Formatter{user = g, format = gate_format})
	if st := ci.chart_prepare(c); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		ci.chart_destroy(c)
		return false
	}
	return true
}

// force_reprepare dirties the chart without any layout change (so a pending click or
// press survives), making the next dispatch prepare again.
force_reprepare :: proc(c: ^ci.Chart) {
	ci.chart_set_theme(c, ci.chart_theme(c))
}

@(test)
test_failed_prepare_reports_status_and_releases_capture :: proc(t: ^testing.T) {
	events := [?]ci.Event{ci.Up{pos = {100, PLOT_Y}}, ci.Move{pos = {101, PLOT_Y}}, ci.Down{pos = {120, PLOT_Y}}}
	for ev, i in events {
		g: Gate
		c: ci.Chart
		if !gated_setup(t, &c, &g) {
			return
		}
		ci.chart_dispatch(&c, ci.Start{})
		r := ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
		testing.expectf(t, r.consumed && ci.chart_capturing(&c), "event %d: capture did not start", i)
		before := ci.chart_offset(&c)

		g.fail = true
		force_reprepare(&c)
		r = ci.chart_dispatch(&c, ev)
		testing.expectf(t, r.status == .Bad_Argument, "event %d: status %v", i, r.status)
		testing.expectf(t, !ci.chart_capturing(&c), "event %d: capture is still active after a failed preparation", i)
		testing.expectf(t, r.consumed, "event %d: the ended capture is reported as consumed", i)
		testing.expectf(t, !has_bucket_click(r.effects), "event %d: a failed release must not click", i)
		testing.expect_value(t, ci.chart_offset(&c), before)
		cur := ci.chart_current_scene(&c)
		testing.expectf(t, !cur.valid, "event %d: a scene was published by a failed preparation", i)

		// The failure is not sticky: the next event prepares and works.
		g.fail = false
		r = ci.chart_dispatch(&c, ci.Move{pos = {101, PLOT_Y}})
		testing.expect_value(t, r.status, ci.Status.Ok)
		sc, st := ci.chart_scene(&c)
		testing.expect_value(t, st, ci.Status.Ok)
		testing.expect(t, sc.valid && len(sc.columns) > 0)
		ci.chart_destroy(&c)
	}
}

@(test)
test_failed_prepare_releases_pending_legend_press_without_toggling :: proc(t: ^testing.T) {
	g: Gate
	c: ci.Chart
	if !gated_setup(t, &c, &g) {
		return
	}
	defer ci.chart_destroy(&c)
	sc, _ := ci.chart_scene(&c)
	if len(sc.legend) == 0 {
		testing.expect(t, false, "no legend entries")
		return
	}
	rect := sc.legend[0].rect
	pos := [2]f64{f64(rect.x + rect.width * 0.5), f64(rect.y + rect.height * 0.5)}
	r := ci.chart_dispatch(&c, ci.Down{pos = pos})
	testing.expect(t, r.consumed)
	idx, has := ci.chart_legend_press(&c)
	testing.expect(t, has && idx == 0)

	g.fail = true
	force_reprepare(&c)
	r = ci.chart_dispatch(&c, ci.Up{pos = pos})
	testing.expect_value(t, r.status, ci.Status.Bad_Argument)
	testing.expect_value(t, len(r.effects), 0)
	testing.expect(t, ci.chart_series_visible(&c, 0), "a failed release must not toggle")
	_, has = ci.chart_legend_press(&c)
	testing.expect(t, !has, "the pending press survived a failed preparation")

	// After recovery a full press and release toggles exactly once.
	g.fail = false
	sc, _ = ci.chart_scene(&c)
	r = ci.chart_dispatch(&c, ci.Down{pos = pos})
	testing.expect_value(t, r.status, ci.Status.Ok)
	r = ci.chart_dispatch(&c, ci.Up{pos = pos})
	testing.expect(t, effects_are(r.effects, ci.Legend_Toggled{index = 0, visible = false}))
}

@(test)
test_failed_prepare_leaves_wheel_and_drag_state_untouched :: proc(t: ^testing.T) {
	g: Gate
	c: ci.Chart
	if !gated_setup(t, &c, &g) {
		return
	}
	defer ci.chart_destroy(&c)
	// Pinned at 500.
	g.fail = true
	force_reprepare(&c)
	rev := ci.chart_revision(&c)
	r := ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dx = 60})
	testing.expect_value(t, r.status, ci.Status.Bad_Argument)
	testing.expect(t, !r.consumed && !r.redraw)
	testing.expect_value(t, ci.chart_revision(&c), rev)
	testing.expect_value(t, ci.chart_offset(&c), f64(500))
	testing.expect(t, ci.chart_pinned(&c))

	// A drag continues no further without geometry; it neither pans nor reports a click.
	g.fail = false
	ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
	testing.expect(t, ci.chart_capturing(&c))
	g.fail = true
	force_reprepare(&c)
	r = ci.chart_dispatch(&c, ci.Drag{pos = {160, PLOT_Y}})
	testing.expect_value(t, r.status, ci.Status.Bad_Argument)
	testing.expect_value(t, ci.chart_offset(&c), f64(500))
	testing.expect_value(t, len(r.effects), 0)
	// The capture is still ended by the release that follows.
	r = ci.chart_dispatch(&c, ci.Up{pos = {160, PLOT_Y}})
	testing.expect_value(t, r.status, ci.Status.Bad_Argument)
	testing.expect(t, !ci.chart_capturing(&c))
}

@(test)
test_commands_that_read_no_scene_succeed_while_preparation_fails :: proc(t: ^testing.T) {
	g: Gate
	c: ci.Chart
	if !gated_setup(t, &c, &g) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_dispatch(&c, ci.Start{})
	ci.chart_dispatch(&c, ci.Move{pos = {68, PLOT_Y}})
	_, hovered := ci.chart_hover(&c)
	testing.expect(t, hovered)

	g.fail = true
	force_reprepare(&c)
	// Leave dismisses the hover.
	r := ci.chart_dispatch(&c, ci.Leave{})
	testing.expect_value(t, r.status, ci.Status.Ok)
	testing.expect(t, effects_are(r.effects, ci.Hover_Changed{has = false, index = 0}))
	// Cancel ends a capture even though no geometry can be computed.
	g.fail = false
	ci.chart_dispatch(&c, ci.Down{pos = {100, PLOT_Y}})
	testing.expect(t, ci.chart_capturing(&c))
	g.fail = true
	force_reprepare(&c)
	r = ci.chart_dispatch(&c, ci.Cancel{})
	testing.expect_value(t, r.status, ci.Status.Ok)
	testing.expect(t, !ci.chart_capturing(&c))
	// Latest and Start are viewport commands.
	r = ci.chart_dispatch(&c, ci.Latest{})
	testing.expect_value(t, r.status, ci.Status.Ok)
	testing.expect(t, r.consumed && ci.chart_pinned(&c))
	testing.expect_value(t, ci.chart_offset(&c), f64(500))
	r = ci.chart_dispatch(&c, ci.Start{})
	testing.expect_value(t, r.status, ci.Status.Ok)
	testing.expect(t, r.consumed && !ci.chart_pinned(&c))
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
}

@(test)
test_dispatch_on_an_uninitialized_chart_reports_bad_argument :: proc(t: ^testing.T) {
	c: ci.Chart
	r := ci.chart_dispatch(&c, ci.Start{})
	testing.expect_value(t, r.status, ci.Status.Bad_Argument)
	testing.expect(t, !r.consumed && !r.redraw)
	r = ci.chart_dispatch(nil, ci.Leave{})
	testing.expect_value(t, r.status, ci.Status.Bad_Argument)
	// Mutators on an uninitialized chart are inert instead of dereferencing zero storage.
	ci.chart_set_theme(&c, ci.theme_light())
	ci.chart_set_formatter(&c, ci.Formatter{})
	ci.chart_set_measurer(&c, ci.Measurer{})
	ci.chart_scroll_to_latest(&c)
	ci.chart_scroll_to_start(&c)
	ci.chart_set_fixture(&c, ci.Fixture{})
	testing.expect(t, !ci.chart_set_series_visible(&c, 0, false))
	_, ok := ci.chart_toggle_series(&c, 0)
	testing.expect(t, !ok)
	testing.expect_value(t, ci.chart_set_bounds(&c, charts.Rect2{0, 0, 10, 10}, charts.Size2{10, 10}), ci.Status.Bad_Argument)
	cfg := ci.chart_config(&c)
	testing.expect_value(t, cfg.height, f32(0))
}

// ---------------------------------------------------------------------------
// Real, single allocation failures inside dispatch. Each iteration fails exactly one
// request of the preparation that a dispatch triggers (every other request succeeds), so
// recovery is observed on the very next event, and the committed state is checked.

Sweep_Kind :: enum {
	Up,
	Move,
	Down,
	Wheel,
}

sweep_event :: proc(k: Sweep_Kind) -> ci.Event {
	switch k {
	case .Up:
		return ci.Up{pos = {100, PLOT_Y}}
	case .Move:
		return ci.Move{pos = {101, PLOT_Y}}
	case .Down:
		return ci.Down{pos = {120, PLOT_Y}}
	case .Wheel:
		return ci.Wheel{pos = {100, PLOT_Y}, dx = 60}
	}
	return ci.Leave{}
}

// sweep_build leaves a prepared single bucket chart (not capturing for Wheel, capturing
// for the others) and then replaces the data with 20 buckets, so the next preparation has
// to grow scratch storage. Staging allocations happen here, before the failure is armed.
sweep_build :: proc(t: ^testing.T, c: ^ci.Chart, alloc: runtime.Allocator, k: Sweep_Kind) -> bool {
	if st := ci.chart_init(c, alloc); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		return false
	}
	cfg := ci.chart_config(c)
	cfg.min_slot_width = charts.OptionalF32{value = 40, present = true}
	if st := ci.chart_set_config(c, cfg); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		return false
	}
	if st := ci.chart_set_bounds(c, charts.Rect2{0, 0, 348, 180}, charts.Size2{800, 600}); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		return false
	}
	if st := load_n(c, 1); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		return false
	}
	if st := ci.chart_prepare(c); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		return false
	}
	if k != .Wheel {
		r := ci.chart_dispatch(c, ci.Down{pos = {100, PLOT_Y}})
		if !r.consumed || !ci.chart_capturing(c) {
			testing.expect(t, false, "capture did not start")
			return false
		}
	}
	if st := load_n(c, 20); st != .Ok {
		testing.expect_value(t, st, ci.Status.Ok)
		return false
	}
	return true
}

@(test)
test_transient_allocation_failure_in_dispatch_every_point :: proc(t: ^testing.T) {
	for kind in Sweep_Kind {
		// Count the allocations of the preparation inside the dispatch (clean run).
		count := 0
		{
			h: Harness
			a := harness_begin(&h)
			c: ci.Chart
			if sweep_build(t, &c, a, kind) {
				h.fail.count = 0
				r := ci.chart_dispatch(&c, sweep_event(kind))
				testing.expect_value(t, r.status, ci.Status.Ok)
				count = h.fail.count
			}
			ci.chart_destroy(&c)
			harness_end(t, &h)
		}
		testing.expectf(t, count > 0, "%v: the dispatch preparation must allocate (grow scratch)", kind)

		for n in 1 ..= count {
			h: Harness
			a := harness_begin(&h)
			c: ci.Chart
			if !sweep_build(t, &c, a, kind) {
				ci.chart_destroy(&c)
				harness_end(t, &h)
				continue
			}
			off := ci.chart_offset(&c)
			pinned := ci.chart_pinned(&c)
			h.fail.count, h.fail.fail_at, h.fail.failed, h.fail.transient = 0, n, false, true
			r := ci.chart_dispatch(&c, sweep_event(kind))
			testing.expectf(t, h.fail.failed, "%v: failure %d of %d was never reached", kind, n, count)
			testing.expectf(t, r.status == .Allocation_Failed, "%v: failure %d: status %v", kind, n, r.status)
			testing.expectf(t, !has_bucket_click(r.effects), "%v: failure %d: a click was reported", kind, n)
			testing.expectf(t, !ci.chart_current_scene(&c).valid, "%v: failure %d: a scene was published", kind, n)
			if kind == .Wheel {
				testing.expectf(t, !r.consumed && !r.redraw, "%v: failure %d: the wheel was applied", kind, n)
				testing.expect_value(t, ci.chart_offset(&c), off)
				testing.expect_value(t, ci.chart_pinned(&c), pinned)
			} else {
				testing.expectf(t, !ci.chart_capturing(&c), "%v: failure %d: capture is stuck", kind, n)
				testing.expectf(t, r.consumed, "%v: failure %d: the ended capture is not reported", kind, n)
				testing.expect_value(t, ci.chart_offset(&c), off)
			}

			// Transient: the very next event succeeds from the unchanged committed state.
			r = ci.chart_dispatch(&c, ci.Move{pos = {101, PLOT_Y}})
			testing.expectf(t, r.status == .Ok, "%v: failure %d: recovery status %v", kind, n, r.status)
			sc, st := ci.chart_scene(&c)
			testing.expect_value(t, st, ci.Status.Ok)
			testing.expect(t, sc.valid && len(sc.columns) > 0)
			testing.expect_value(t, ci.chart_bucket_count(&c), 20)
			ci.chart_destroy(&c)
			harness_end(t, &h)
		}
	}
}

@(test)
test_non_scene_commands_never_allocate_so_cannot_fail :: proc(t: ^testing.T) {
	h: Harness
	a := harness_begin(&h)
	c: ci.Chart
	if !sweep_build(t, &c, a, .Up) {
		ci.chart_destroy(&c)
		harness_end(t, &h)
		return
	}
	// Persistent exhaustion from now on: viewport commands and cancellation still work.
	h.fail.count, h.fail.fail_at, h.fail.failed, h.fail.transient = 0, 1, false, false
	for ev in ([]ci.Event{ci.Cancel{}, ci.Leave{}, ci.Start{}, ci.Latest{}}) {
		r := ci.chart_dispatch(&c, ev)
		testing.expect_value(t, r.status, ci.Status.Ok)
	}
	testing.expect(t, !ci.chart_capturing(&c))
	testing.expect_value(t, h.fail.failed, false)
	h.fail.fail_at = 0
	ci.chart_destroy(&c)
	harness_end(t, &h)
}

// ---------------------------------------------------------------------------
// chart_config read-modify-write keeps the strings.

@(test)
test_config_round_trip_keeps_labels :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 5) {
		return
	}
	defer ci.chart_destroy(&c)
	cfg := ci.chart_config(&c)
	testing.expect_value(t, cfg.empty_label, "No data")
	testing.expect_value(t, cfg.total_label, "Total")

	cfg.empty_label = "データなし"
	cfg.total_label = "合計"
	testing.expect_value(t, ci.chart_set_config(&c, cfg), ci.Status.Ok)
	testing.expect_value(t, ci.chart_empty_label(&c), "データなし")
	testing.expect_value(t, ci.chart_total_label(&c), "合計")

	// The standard read-modify-write pattern must not erase the strings (the returned
	// strings alias the chart text that chart_set_config replaces).
	cfg = ci.chart_config(&c)
	cfg.edge_pan_threshold = 0
	testing.expect_value(t, ci.chart_set_config(&c, cfg), ci.Status.Ok)
	testing.expect_value(t, ci.chart_empty_label(&c), "データなし")
	testing.expect_value(t, ci.chart_total_label(&c), "合計")
	again := ci.chart_config(&c)
	testing.expect_value(t, again.empty_label, "データなし")
	testing.expect_value(t, again.edge_pan_threshold, f32(0))

	// Passing the read result straight back (a self aliasing call) is safe as well.
	testing.expect_value(t, ci.chart_set_config(&c, ci.chart_config(&c)), ci.Status.Ok)
	testing.expect_value(t, ci.chart_total_label(&c), "合計")
}

@(test)
test_config_rejects_invalid_utf8_and_keeps_previous :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 3) {
		return
	}
	defer ci.chart_destroy(&c)
	cfg := ci.chart_config(&c)
	cfg.empty_label = "\xff\xfe"
	testing.expect_value(t, ci.chart_set_config(&c, cfg), ci.Status.Invalid_UTF8)
	testing.expect_value(t, ci.chart_empty_label(&c), "No data")
	testing.expect_value(t, ci.chart_total_label(&c), "Total")
}

// ---------------------------------------------------------------------------
// The stored offset follows shrink and growth immediately.

@(test)
test_shrink_then_grow_without_prepare_keeps_the_clamped_offset :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dx = 60}) // 500 -> 440, unpinned
	testing.expect_value(t, ci.chart_offset(&c), f64(440))
	testing.expect(t, !ci.chart_pinned(&c))

	// Data: 12 buckets give C = 480, M = 180. Growing back must not resurrect 440.
	testing.expect_value(t, load_n(&c, 12), ci.Status.Ok)
	testing.expect_value(t, ci.chart_offset(&c), f64(180))
	testing.expect_value(t, load_n(&c, 20), ci.Status.Ok)
	testing.expect_value(t, ci.chart_max_scroll(&c), f64(500))
	testing.expect_value(t, ci.chart_offset(&c), f64(180))
	testing.expect(t, !ci.chart_pinned(&c))

	// Bounds: a 900 wide plot fits all 20 slots (C = 900, M = 0), so the offset clamps to
	// zero at once and stays zero when the plot narrows again.
	testing.expect_value(t, ci.chart_set_bounds(&c, charts.Rect2{0, 0, 948, 180}, charts.Size2{1200, 600}), ci.Status.Ok)
	testing.expect_value(t, ci.chart_max_scroll(&c), f64(0))
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
	testing.expect_value(t, ci.chart_set_bounds(&c, charts.Rect2{0, 0, 348, 180}, charts.Size2{800, 600}), ci.Status.Ok)
	testing.expect_value(t, ci.chart_max_scroll(&c), f64(500))
	testing.expect_value(t, ci.chart_offset(&c), f64(0))
	testing.expect(t, !ci.chart_pinned(&c))

	// Configuration: a 20 point minimum slot gives C = 400, M = 100.
	ci.chart_dispatch(&c, ci.Start{})
	ci.chart_dispatch(&c, ci.Wheel{pos = {100, PLOT_Y}, dx = -300})
	testing.expect_value(t, ci.chart_offset(&c), f64(300))
	cfg := ci.chart_config(&c)
	cfg.min_slot_width = charts.OptionalF32{value = 20, present = true}
	testing.expect_value(t, ci.chart_set_config(&c, cfg), ci.Status.Ok)
	testing.expect_value(t, ci.chart_offset(&c), f64(100))
	cfg = ci.chart_config(&c) // the strings of the earlier read expired with the replacement
	cfg.min_slot_width = charts.OptionalF32{value = 40, present = true}
	testing.expect_value(t, ci.chart_set_config(&c, cfg), ci.Status.Ok)
	testing.expect_value(t, ci.chart_offset(&c), f64(100))
}

@(test)
test_pinned_chart_follows_every_layout_change :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 20) {
		return
	}
	defer ci.chart_destroy(&c)
	testing.expect(t, ci.chart_pinned(&c))
	testing.expect_value(t, load_n(&c, 12), ci.Status.Ok)
	testing.expect_value(t, ci.chart_offset(&c), f64(180))
	testing.expect_value(t, load_n(&c, 30), ci.Status.Ok)
	testing.expect_value(t, ci.chart_offset(&c), f64(900))
	testing.expect(t, ci.chart_pinned(&c))
}

@(test)
test_bounds_validation_rejects_negative_and_nonfinite :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 5) {
		return
	}
	defer ci.chart_destroy(&c)
	zero: f32
	nan := zero / zero
	vp := charts.Size2{800, 600}
	testing.expect_value(t, ci.chart_set_bounds(&c, charts.Rect2{0, 0, 348, -1}, vp), ci.Status.Bad_Argument)
	testing.expect_value(t, ci.chart_set_bounds(&c, charts.Rect2{0, 0, -1, 180}, vp), ci.Status.Bad_Argument)
	testing.expect_value(t, ci.chart_set_bounds(&c, charts.Rect2{nan, 0, 348, 180}, vp), ci.Status.Bad_Argument)
	testing.expect_value(t, ci.chart_set_bounds(&c, charts.Rect2{0, 0, 348, 180}, charts.Size2{-1, 600}), ci.Status.Bad_Argument)
	testing.expect_value(t, ci.chart_bounds(&c), charts.Rect2{0, 0, 348, 180})
}

// ---------------------------------------------------------------------------
// Legend press getter

@(test)
test_legend_press_is_visible_and_cleared_by_every_cancellation :: proc(t: ^testing.T) {
	c: ci.Chart
	if !setup(t, &c, 5) {
		return
	}
	defer ci.chart_destroy(&c)
	sc, _ := ci.chart_scene(&c)
	rect := sc.legend[1].rect
	pos := [2]f64{f64(rect.x + rect.width * 0.5), f64(rect.y + rect.height * 0.5)}
	_, has := ci.chart_legend_press(&c)
	testing.expect(t, !has)

	ci.chart_dispatch(&c, ci.Down{pos = pos})
	idx, has2 := ci.chart_legend_press(&c)
	testing.expect(t, has2 && idx == 1)
	ci.chart_dispatch(&c, ci.Cancel{})
	_, has = ci.chart_legend_press(&c)
	testing.expect(t, !has, "Cancel")

	ci.chart_dispatch(&c, ci.Down{pos = pos})
	ci.chart_dispatch(&c, ci.Move{pos = {pos.x, pos.y}})
	_, has = ci.chart_legend_press(&c)
	testing.expect(t, !has, "Move without the button")

	ci.chart_dispatch(&c, ci.Down{pos = pos})
	ci.chart_set_series_visible(&c, 0, false) // any layout change drops the stale press
	_, has = ci.chart_legend_press(&c)
	testing.expect(t, !has, "layout change")

	ci.chart_dispatch(&c, ci.Down{pos = pos})
	r := ci.chart_dispatch(&c, ci.Up{pos = pos})
	testing.expect(t, effects_are(r.effects, ci.Legend_Toggled{index = 1, visible = false}))
	_, has = ci.chart_legend_press(&c)
	testing.expect(t, !has, "release")
}

// ---------------------------------------------------------------------------
// Nonfinite and out of range public gauge fields and colors never reach an integer
// conversion.

@(test)
test_gauge_text_survives_nonfinite_public_fields :: proc(t: ^testing.T) {
	zero: f32
	nan := zero / zero
	inf := 1 / zero
	buf: [24]u8
	th := ci.theme_dark()

	d := ci.donut_make(0.5, th)
	testing.expect_value(t, ci.donut_text(d, buf[:]), "50%")
	d.fraction = nan
	testing.expect_value(t, ci.donut_text(d, buf[:]), "0%")
	// A nonfinite value is treated as absent (zero), as the archived constructor does.
	d.fraction = inf
	testing.expect_value(t, ci.donut_text(d, buf[:]), "0%")
	d.fraction = -inf
	testing.expect_value(t, ci.donut_text(d, buf[:]), "0%")
	d.fraction = -3
	testing.expect_value(t, ci.donut_text(d, buf[:]), "0%")
	d.fraction = 1.0e30
	testing.expect_value(t, ci.donut_text(d, buf[:]), "100%")
	d.fraction = 7
	testing.expect_value(t, ci.donut_text(d, buf[:]), "100%")

	q := ci.quota_make(50, th)
	testing.expect_value(t, ci.quota_text(q, buf[:]), "50%")
	q.percent = nan
	testing.expect_value(t, ci.quota_text(q, buf[:]), "0%")
	q.percent = inf
	testing.expect_value(t, ci.quota_text(q, buf[:]), "0%")
	q.percent = -5
	testing.expect_value(t, ci.quota_text(q, buf[:]), "0%")
	q.percent = 1.0e30
	testing.expect_value(t, ci.quota_text(q, buf[:]), "100%")
	testing.expect_value(t, ci.quota_fill_fraction(q), f32(1))
	q.percent = nan
	testing.expect_value(t, ci.quota_fill_fraction(q), f32(0))
}

@(test)
test_hsla_to_rgba_survives_nonfinite_components :: proc(t: ^testing.T) {
	zero: f32
	nan := zero / zero
	inf := 1 / zero
	bad := [?]ci.Hsla {
		{inf, 0.5, 0.5, 1},
		{-inf, 0.5, 0.5, 1},
		{nan, 0.5, 0.5, 1},
		{0.5, nan, 0.5, 1},
		{0.5, 0.5, inf, 1},
		{0.5, 0.5, 0.5, nan},
		{1.0e30, 2, -2, 5},
		{-7, 0.5, 0.5, 1},
	}
	for c, i in bad {
		rgba := draw_color.hsla_to_rgba(c)
		for v in rgba {
			testing.expectf(t, v >= 0 && v <= 1, "case %d: component %v outside [0, 1]", i, v)
		}
	}
	// Hue 1.0 and above stays on the wheel; a nonfinite hue is treated as zero.
	testing.expect_value(t, draw_color.hsla_to_rgba(ci.Hsla{1, 1, 0.5, 1}), draw_color.hsla_to_rgba(ci.Hsla{0, 1, 0.5, 1}))
	testing.expect_value(t, draw_color.hsla_to_rgba(ci.Hsla{inf, 1, 0.5, 1}), draw_color.hsla_to_rgba(ci.Hsla{0, 1, 0.5, 1}))
	testing.expect_value(t, draw_color.hsla_to_rgba(ci.Hsla{nan, 1, 0.5, 1}), draw_color.hsla_to_rgba(ci.Hsla{0, 1, 0.5, 1}))
}
