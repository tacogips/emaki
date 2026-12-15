#+build darwin
package main

// Deterministic finite --smoke script. Each step is injected from the service timer through
// the same adapter entry points native events use, then waits for one newly encoded frame
// before the next step. The run ends by itself; the verdict is computed in main from the
// window result and the script state.

import ci "../interaction"
import window "../../../vendor/gekko/window"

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
	step:         Smoke_Step,
	started_ns:   i64,
	frames_seen:  u64, // a.encoded when the step was issued
	revision:     u64, // window metrics revision before Resize
	size_before:  [2]f64,
	resized:      bool,
	resize_seq:   u32,
	resize_done:  bool,
	retry_ns:     i64,
	complete:     bool, // the script reached Done by itself
	timed_out:    bool,
	toggles_seen: int,
	clicks_seen:  int,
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
press_control :: proc(a: ^App, c: Control) {
	r := a.ad.controls[int(c) - 1]
	x, y := f64(r.x + r.width / 2), f64(r.y + r.height / 2)
	press(a, .Move, x, y)
	press(a, .Down, x, y, 1)
	press(a, .Up, x, y, 1)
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
	if a.encoded == 0 || (s.step != .Boot && s.step != .Finish && !(s.step == .Resize && s.resized) && a.encoded <= s.frames_seen) {
		if a.encoded == 0 {
			app_request_display(a)
		}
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

	switch s.step {
	case .Boot:
		s.step = .Hover
	case .Hover:
		press(a, .Move, px, py)
		s.step = .Toggle
	case .Toggle:
		if len(sc.legend) > 0 {
			r := sc.legend[0].rect
			x, y := f64(r.x + r.width / 2), f64(r.y + r.height / 2)
			press(a, .Move, x, y)
			press(a, .Down, x, y, 1)
			press(a, .Up, x, y, 1)
		}
		s.step = .Click
	case .Click:
		// Click a visible slot inside the plot, away from the tooltip panel.
		x := f64(sc.plot.x + sc.plot.width * 0.15)
		y := f64(sc.plot.y + sc.plot.height * 0.90)
		idx, hit := ci.chart_hit_test(&a.chart, {x, y})
		if !hit {
			fail(a, "smoke: missing plot hit at %v %v", x, y)
			return
		}
		before := a.ad.clicks
		press(a, .Move, x, y)
		press(a, .Down, x, y, 1)
		press(a, .Up, x, y, 1)
		if a.ad.clicks != before + 1 || a.ad.last_click != idx {
			fail(a, "smoke: expected bucket %d, got %d", idx, a.ad.last_click)
			return
		}
		s.step = .Wheel
	case .Wheel:
		a.busy = true
		out := adapter_scroll(&a.ad, window.Scroll{x = px, y = py, dx = 3, dy = 0, precise = false})
		a.busy = false
		app_after(a, out)
		s.step = .Drag
	case .Drag:
		press(a, .Down, px, py, 1)
		press(a, .Drag, px - 60, py)
		press(a, .Up, px - 60, py, 1)
		s.step = .Start
	case .Start:
		press_control(a, .Start)
		s.step = .Latest
	case .Latest:
		press_control(a, .Latest)
		s.step = .Append
	case .Append:
		press_control(a, .Append)
		s.step = .Replace
	case .Replace:
		press_control(a, .Replace)
		s.step = .Theme
	case .Theme:
		press_control(a, .Theme)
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
		s.toggles_seen = a.ad.toggles
		s.clicks_seen = a.ad.clicks
		if s.toggles_seen < 1 || s.clicks_seen < 1 || a.ad.hover_events < 1 {
			fail(a, "smoke: interactions not observed (hover %d toggle %d click %d)", a.ad.hover_events, s.toggles_seen, s.clicks_seen)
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
