#+build darwin
package main

// Deterministic finite --smoke script. Each step is injected from the service timer through
// the same adapter entry points native events use, then waits for one newly encoded frame
// before the next step. Interaction state changes synchronously, so every step asserts its
// own observable effect right after the injection (a step whose effect is missing fails the
// run with a named diagnostic). The run ends only after the resized frame has completed and
// the window reports a settled GPU state; the verdict is computed in main from the window
// result and the script state.

import cv ".."
import ci "../interaction"
import window "../../../vendor/gekko/window"

// One check per scripted interaction: hover, toggle, click, wheel, drag, start, latest,
// append, replace, theme.
SMOKE_CHECKS :: 10

Smoke_Step :: enum u8 {
	Boot,
	Hover,
	Toggle,
	Click,
	Wheel,
	Drag,
	Start,
	Latest,
	Append,
	Replace,
	Theme,
	Resize,
	Finish,
	Done,
}

Smoke :: struct {
	step:              Smoke_Step,
	started_ns:        i64,
	frames_seen:       u64, // a.encoded when the step was issued
	revision:          u64, // window metrics revision before Resize
	size_before:       [2]f64,
	resized:           bool,
	resize_seq:        u32,
	resize_done:       bool,
	retry_ns:          i64,
	complete:          bool, // the script reached Done by itself
	timed_out:         bool,
	checks:            int, // interaction effects verified (SMOKE_CHECKS when complete)
	settled_at_finish: bool, // the window's gpu_snapshot was settled at the resized revision
	toggles_seen:      int,
	clicks_seen:       int,
}

smoke_begin :: proc(a: ^App) {
	a.smoke_state = Smoke{step = .Boot, started_ns = now_ns()}
}

@(private = "file")
press :: proc(a: ^App, kind: window.Pointer_Kind, x, y: f64, clicks: int = 0) {
	a.busy = true
	out := adapter_pointer(&a.ad, window.Pointer{kind = kind, x = x, y = y, click_count = clicks})
	a.busy = false
	app_after(a, out)
}

@(private = "file")
scroll :: proc(a: ^App, x, y, dx, dy: f64) {
	a.busy = true
	out := adapter_scroll(&a.ad, window.Scroll{x = x, y = y, dx = dx, dy = dy, precise = false})
	a.busy = false
	app_after(a, out)
}

@(private = "file")
press_control :: proc(a: ^App, c: Control) {
	r := a.ad.controls[int(c) - 1]
	x, y := f64(r.x + r.width / 2), f64(r.y + r.height / 2)
	press(a, .Move, x, y)
	press(a, .Down, x, y, 1)
	press(a, .Up, x, y, 1)
}

// require fails the run with the step and the observation unless ok. Setup assertions use
// it; they do not count as interaction effects.
@(private = "file")
require :: proc(a: ^App, ok: bool, what: string, args: ..any) -> bool {
	if !ok {
		fail(a, "smoke %v: %s %v", a.smoke_state.step, what, args)
	}
	return ok
}

// expect is require that also counts one verified interaction effect.
@(private = "file")
expect :: proc(a: ^App, ok: bool, what: string, args: ..any) -> bool {
	if !require(a, ok, what, ..args) {
		return false
	}
	a.smoke_state.checks += 1
	return true
}

@(private = "file")
smoke_near :: proc(x, y: f64) -> bool {
	return abs(x - y) < 1e-6
}

// free_point finds a point in the plot that the tooltip panel does not cover once the
// pointer is there: a press or wheel on the panel belongs to the panel, not to the pan.
@(private = "file")
free_point :: proc(a: ^App) -> (x, y: f64, ok: bool) {
	for fy in ([3]f64{0.5, 0.92, 0.08}) {
		sc, st := ci.chart_scene(&a.chart)
		if st != .Ok {
			return 0, 0, false
		}
		x = f64(sc.plot.x + sc.plot.width * 0.5)
		y = f64(sc.plot.y) + f64(sc.plot.height) * fy
		press(a, .Move, x, y)
		after, st2 := ci.chart_scene(&a.chart)
		if st2 != .Ok {
			return 0, 0, false
		}
		t := after.tooltip
		covered := t.active && x >= f64(t.bounds.x) && x <= f64(t.bounds.x + t.bounds.width) && y >= f64(t.bounds.y) && y <= f64(t.bounds.y + t.bounds.height)
		if !covered {
			return x, y, true
		}
	}
	return 0, 0, false
}

@(private = "file")
dataset_sum :: proc(d: ^Dataset) -> f64 {
	s: f64
	for i in 0 ..< d.n {
		for k in 0 ..< SERIES_COUNT {
			s += d.values[i][k] * f64(i + 1) * f64(k + 1)
		}
	}
	return s
}

// Advances at most one step per tick, and only after a frame rendered since the last one.
smoke_tick :: proc(a: ^App) {
	s := &a.smoke_state
	if s.step == .Done {
		return
	}
	if now_ns() - s.started_ns > SMOKE_DEADLINE_NS {
		fail(a, "smoke: deadline at %v, frame %d, metrics %d", s.step, a.encoded, a.metrics.revision)
		s.timed_out = true
		s.step = .Done
		app_stop(a)
		return
	}
	if !a.have_metrics || !metrics_ok(a.metrics) {
		return
	}
	// The script starts only after the window really committed a first command buffer: the
	// encode counter moves before Gekko commits, the snapshot does not.
	if window.gpu_snapshot(a.win).submitted == 0 {
		if a.encoded == 0 {
			app_request_display(a)
		}
		return
	}
	if s.step != .Boot && s.step != .Finish && !(s.step == .Resize && s.resized) && a.encoded <= s.frames_seen {
		return
	}
	s.frames_seen = a.encoded

	sc, st := ci.chart_scene(&a.chart)
	if st != .Ok {
		fail(a, "smoke: chart_scene %v", st)
		return
	}
	b := ci.chart_bounds(&a.chart)
	px, py := f64(b.x + b.width * 0.5), f64(b.y + b.height * 0.5)
	c := &a.chart

	switch s.step {
	case .Boot:
		if !require(a, ci.chart_bucket_count(c) == a.data.n && a.data.n > 0, "dataset not loaded, buckets", ci.chart_bucket_count(c)) {
			return
		}
		if !require(a, ci.chart_max_scroll(c) > 0, "the demo data must scroll, max_scroll", ci.chart_max_scroll(c)) {
			return
		}
		s.step = .Hover
	case .Hover:
		before := a.ad.hover_events
		press(a, .Move, px, py)
		_, has := ci.chart_hover(c)
		if !expect(a, has && a.ad.hover_events > before, "pointer in the plot must hover a bucket, events", a.ad.hover_events - before) {
			return
		}
		s.step = .Toggle
	case .Toggle:
		if !require(a, len(sc.legend) > 0, "no legend items") {
			return
		}
		was := ci.chart_series_visible(c, 0)
		toggles := a.ad.toggles
		r := sc.legend[0].rect
		x, y := f64(r.x + r.width / 2), f64(r.y + r.height / 2)
		press(a, .Move, x, y)
		press(a, .Down, x, y, 1)
		press(a, .Up, x, y, 1)
		if !expect(a, a.ad.toggles == toggles + 1 && ci.chart_series_visible(c, 0) != was, "legend click must toggle series 0, toggles", a.ad.toggles - toggles) {
			return
		}
		s.step = .Click
	case .Click:
		// Click a visible slot inside the plot, away from the tooltip panel.
		x := f64(sc.plot.x + sc.plot.width * 0.15)
		y := f64(sc.plot.y + sc.plot.height * 0.90)
		idx, hit := ci.chart_hit_test(c, {x, y})
		if !hit {
			fail(a, "smoke: missing plot hit at %v %v", x, y)
			return
		}
		before := a.ad.clicks
		press(a, .Move, x, y)
		press(a, .Down, x, y, 1)
		press(a, .Up, x, y, 1)
		if !expect(a, a.ad.clicks == before + 1 && a.ad.last_click == idx, "click must report the hit bucket, expected/got", idx, a.ad.last_click) {
			return
		}
		s.step = .Wheel
	case .Wheel:
		// Whichever horizontal direction the pan convention maps to, one of the two must
		// move a scrollable chart: at an end only the other direction can.
		wx, wy, have := free_point(a)
		if !require(a, have, "no plot point outside the tooltip panel") {
			return
		}
		before := ci.chart_offset(c)
		scroll(a, wx, wy, 3, 0)
		moved := !smoke_near(ci.chart_offset(c), before)
		if !moved {
			scroll(a, wx, wy, -3, 0)
			moved = !smoke_near(ci.chart_offset(c), before)
		}
		if !expect(a, moved, "a horizontal wheel must change the offset, offset", before) {
			return
		}
		s.step = .Drag
	case .Drag:
		dx0, dy0, have := free_point(a)
		if !require(a, have, "no plot point outside the tooltip panel") {
			return
		}
		before := ci.chart_offset(c)
		clicks := a.ad.clicks
		for dx in ([2]f64{-60, 60}) {
			press(a, .Down, dx0, dy0, 1)
			press(a, .Drag, dx0 + dx, dy0)
			press(a, .Up, dx0 + dx, dy0, 1)
			if !smoke_near(ci.chart_offset(c), before) {
				break
			}
		}
		if !expect(a, !smoke_near(ci.chart_offset(c), before) && a.ad.clicks == clicks, "a drag must pan without clicking, offset/clicks", ci.chart_offset(c), a.ad.clicks - clicks) {
			return
		}
		s.step = .Start
	case .Start:
		press_control(a, .Start)
		if !expect(a, smoke_near(ci.chart_offset(c), 0) && !ci.chart_pinned(c), "Start must scroll to the first bucket unpinned, offset", ci.chart_offset(c)) {
			return
		}
		s.step = .Latest
	case .Latest:
		press_control(a, .Latest)
		if !expect(a, ci.chart_pinned(c) && smoke_near(ci.chart_offset(c), ci.chart_max_scroll(c)), "Latest must pin the end, offset", ci.chart_offset(c)) {
			return
		}
		s.step = .Append
	case .Append:
		n, sum := a.data.n, dataset_sum(&a.data)
		press_control(a, .Append)
		if !expect(a, a.data.n == n + 1 && ci.chart_bucket_count(c) == n + 1 && !smoke_near(dataset_sum(&a.data), sum), "Append must add one bucket, count", ci.chart_bucket_count(c)) {
			return
		}
		s.step = .Replace
	case .Replace:
		n, sum, rev := a.data.n, dataset_sum(&a.data), a.content_rev
		press_control(a, .Replace)
		if !expect(a, a.data.n == n && ci.chart_bucket_count(c) == n && !smoke_near(dataset_sum(&a.data), sum) && a.content_rev != rev, "Replace must change the values, buckets", ci.chart_bucket_count(c)) {
			return
		}
		s.step = .Theme
	case .Theme:
		dark := a.dark
		press_control(a, .Theme)
		th, want := ci.chart_theme(c), app_theme(a)
		if !expect(a, a.dark != dark && th.axis_text == want.axis_text && th.tooltip_bg == want.tooltip_bg, "Theme must toggle dark/light in the chart too, dark", a.dark) {
			return
		}
		s.step = .Resize
	case .Resize:
		// A tiling manager can restore the starting size before this timer
		// observes the changed bounds. Only a completed GPU frame counts.
		if s.resize_done {
			s.step = .Finish
		} else if !s.resized || (now_ns() >= s.retry_ns && s.resize_seq == 0) {
			s.revision = a.metrics.revision
			s.size_before = {a.metrics.width, a.metrics.height}
			s.resized = true
			s.retry_ns = now_ns() + 250_000_000
			if !window.resize_content_by(a.win, -40, -30) {
				fail(a, "smoke: resize refused")
				return
			}
			a.need_display = true
		}
		return
	case .Finish:
		// The resized frame completed (resize_done); close only once the window reports
		// the GPU settled at the latest metrics revision and the painter is idle again.
		snap := window.gpu_snapshot(a.win)
		if !(snap.settled && a.rendered_rev == a.metrics.revision && cv.painter_idle(&a.painter) && !a.need_display) {
			if a.rendered_rev != a.metrics.revision {
				a.need_display = true
			}
			return
		}
		s.settled_at_finish = true
		s.toggles_seen = a.ad.toggles
		s.clicks_seen = a.ad.clicks
		if !require(a, s.toggles_seen >= 1 && s.clicks_seen >= 1 && a.ad.hover_events >= 1, "interactions not observed") {
			return
		}
		if s.checks != SMOKE_CHECKS {
			fail(a, "smoke: %d of %d interaction effects verified", s.checks, SMOKE_CHECKS)
			return
		}
		s.complete = true
		s.step = .Done
		app_stop(a)
	case .Done:
	}
	// Some events only update interaction state. Explicitly request their
	// checkpoint frame instead of relying on an unrelated OS redraw.
	if s.step != .Done && s.step != .Finish {
		a.need_display = true
	}
}
