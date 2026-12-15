#+build darwin
package main

// The event adapter: the one injectable translation layer between Gekko window events and
// the headless chart. Real window hooks, the windowless tests and the smoke script all call
// the same procedures, so what the tests exercise is what the window runs.
//
// Each native event is translated once. Priority is capture first (the chart owns a press
// until it ends, even outside its bounds), then the tooltip panel (it occludes everything
// under it), then the controls, then the chart's own legend and plot. The ordered chart
// effects of a dispatch are consumed immediately, before the next chart operation, because
// the effect view expires on the next one. Native events are call scoped: nothing of them is
// retained. Blur and close cancel capture, presses and hover.

import charts "../../charts"
import window "../../../vendor/gekko/window"
import cv ".."
import ci "../interaction"

CHART_X :: f32(16)
CHART_Y :: f32(184)
CHART_HEIGHT :: f32(240)
MARGIN :: f32(16)

LOG_CAP :: 64
CMD_CAP :: 16

Control :: enum u8 {
	None,
	Start,
	Latest,
	Append,
	Replace,
	Theme,
}
CONTROL_COUNT :: 5

control_label :: proc(c: Control) -> string {
	switch c {
	case .None:
		return ""
	case .Start:
		return "先頭へ"
	case .Latest:
		return "最新へ"
	case .Append:
		return "追加"
	case .Replace:
		return "置換"
	case .Theme:
		return "テーマ"
	}
	return ""
}

Outcome :: struct {
	consumed: bool, // the event was handled
	redraw:   bool, // visible state changed: request display
	failed:   bool, // the chart reported a non-Ok status (see Adapter.last_status)
}

Adapter :: struct {
	chart:        ^ci.Chart,
	painter:      ^cv.Painter, // optional: observed for native measurement failures
	last_status:  ci.Status, // the last non-Ok chart status
	errors:       int, // chart operations that returned a non-Ok status
	measure_failures: int, // times the painter's measurer latched a failure
	measure_seen: int, // measure_failures already turned into a redraw by the host
	controls:     [CONTROL_COUNT]charts.Rect2,
	press:        Control, // a control press awaiting its release
	hot:          Control, // the control under the pointer (visual feedback)
	suspended:    bool, // zero or invalid metrics: no geometry-dependent input
	metrics_rev:  u64,
	// Ordered effect log (a ring that stops at LOG_CAP) and counters.
	log:          [LOG_CAP]ci.Effect,
	n_log:        int,
	hover_events: int,
	toggles:      int,
	clicks:       int,
	edge_pans:    int,
	last_click:   int, // bucket index of the last click, -1 none
	last_toggle:  int,
	flash:        int, // frames of visible click feedback left
	commands:     [CMD_CAP]Control, // host commands queued by controls
	n_cmd:        int,
	events:       int, // native events translated
}

adapter_init :: proc(a: ^Adapter, chart: ^ci.Chart) {
	a^ = {}
	a.chart = chart
	a.last_click = -1
	a.last_toggle = -1
}

// Lays out the control row and places the chart for a window of `width` logical points.
// Returns whether the chart geometry changed.
adapter_layout :: proc(a: ^Adapter, width, height: f32) -> bool {
	bw: f32 = 72
	bh: f32 = 24
	gap: f32 = 8
	y: f32 = 150
	for i in 0 ..< CONTROL_COUNT {
		a.controls[i] = charts.Rect2{MARGIN + f32(i) * (bw + gap), y, bw, bh}
	}
	cw := max(width - 2 * MARGIN, 0)
	before := ci.chart_bounds(a.chart)
	rect := charts.Rect2{CHART_X, CHART_Y, cw, CHART_HEIGHT}
	st := ci.chart_set_bounds(a.chart, rect, charts.Size2{width, height})
	return st == .Ok && before != ci.chart_bounds(a.chart)
}

// adapter_resize applies published metrics. Zero or invalid extents suspend input and
// drawing until valid metrics arrive; a stale revision is ignored (coalesced).
adapter_resize :: proc(a: ^Adapter, m: window.Metrics) -> Outcome {
	if !metrics_ok(m) {
		// Entering suspension ends whatever the pointer owned: capture, press and hover
		// would otherwise survive with geometry that no longer exists.
		if !a.suspended {
			_ = adapter_cancel(a)
		}
		a.suspended = true
		return Outcome{}
	}
	if m.revision < a.metrics_rev && a.metrics_rev != 0 {
		return Outcome{}
	}
	a.metrics_rev = m.revision
	a.suspended = false
	changed := adapter_layout(a, f32(m.width), f32(m.height))
	return Outcome{redraw = true || changed}
}

@(private = "file")
contains :: proc(r: charts.Rect2, x, y: f64) -> bool {
	return charts.contains(r, charts.Point2{f32(x), f32(y)})
}

@(private = "file")
control_at :: proc(a: ^Adapter, x, y: f64) -> Control {
	for i in 0 ..< CONTROL_COUNT {
		if contains(a.controls[i], x, y) {
			return Control(i + 1)
		}
	}
	return .None
}

// Consumes the ordered effects of one chart operation. Must run before the next chart
// operation: the slice is a view that the next dispatch invalidates.
adapter_consume :: proc(a: ^Adapter, effects: []ci.Effect) {
	for e in effects {
		if a.n_log < LOG_CAP {
			a.log[a.n_log] = e
			a.n_log += 1
		}
		switch v in e {
		case ci.Hover_Changed:
			a.hover_events += 1
		case ci.Legend_Toggled:
			a.toggles += 1
			a.last_toggle = v.index
		case ci.Bucket_Clicked:
			a.clicks += 1
			a.last_click = v.index
			a.flash = 30
		case ci.Edge_Pan:
			a.edge_pans += 1
		}
	}
}

@(private = "file")
chart_event :: proc(a: ^Adapter, ev: ci.Event) -> Outcome {
	// Preflight: lay the chart out first and reject the event, unapplied, when the layout
	// failed or the native measurer failed (the measurer is reinstalled for the retry).
	// A cancel always runs: it only releases a capture.
	if _, cancel := ev.(ci.Cancel); !cancel {
		if _, st := ci.chart_scene(a.chart); st != .Ok {
			a.errors += 1
			a.last_status = st
			return Outcome{failed = true}
		}
		if adapter_check_measure(a) {
			return Outcome{redraw = true}
		}
	}
	res := ci.chart_dispatch(a.chart, ev)
	adapter_consume(a, res.effects)
	out := Outcome{consumed = res.consumed, redraw = res.redraw}
	if res.status != .Ok {
		a.errors += 1
		a.last_status = res.status
		out.failed = true
	}
	if adapter_check_measure(a) {
		out.redraw = true
	}
	return out
}

// A native measurement failure answers zero widths and latches in the painter. The adapter
// reinstalls the measurer (which invalidates the chart's cached metrics) so the next layout
// measures again, and counts the failure for the host. True when one was handled.
@(private = "file")
adapter_check_measure :: proc(a: ^Adapter) -> bool {
	if a.painter == nil || !cv.painter_measure_failed(a.painter) {
		return false
	}
	a.measure_failures += 1
	cv.painter_attach(a.painter, a.chart)
	return true
}

@(private = "file")
queue_command :: proc(a: ^Adapter, c: Control) {
	if a.n_cmd < CMD_CAP {
		a.commands[a.n_cmd] = c
		a.n_cmd += 1
	}
}

// adapter_take_commands hands the queued host commands (data and theme changes) to the
// host, which runs them after the event hook has returned.
adapter_take_commands :: proc(a: ^Adapter, out: []Control) -> int {
	n := min(a.n_cmd, len(out))
	for i in 0 ..< n {
		out[i] = a.commands[i]
	}
	a.n_cmd = 0
	return n
}

@(private = "file")
run_control :: proc(a: ^Adapter, c: Control) -> Outcome {
	switch c {
	case .Start:
		return chart_event(a, ci.Start{})
	case .Latest:
		return chart_event(a, ci.Latest{})
	case .Append, .Replace, .Theme:
		queue_command(a, c)
		return Outcome{consumed = true, redraw = true}
	case .None:
	}
	return Outcome{}
}

adapter_pointer :: proc(a: ^Adapter, e: window.Pointer) -> Outcome {
	a.events += 1
	if a.suspended {
		return Outcome{}
	}
	pos := [2]f64{e.x, e.y}

	// Capture first: a press the chart owns continues outside its bounds.
	if ci.chart_capturing(a.chart) {
		return chart_event(a, pointer_event(e.kind, pos))
	}

	// Preflight the layout before any hit test or dispatch: a failed layout or a native
	// measurement failure must not mutate chart state from zero-width geometry.
	scene, st := ci.chart_scene(a.chart)
	if st != .Ok {
		a.errors += 1
		a.last_status = st
		if e.kind == .Leave {
			a.hot = .None
			a.press = .None
		}
		return Outcome{failed = true}
	}
	if adapter_check_measure(a) {
		if e.kind == .Leave {
			a.hot = .None
			a.press = .None
		}
		return Outcome{redraw = true}
	}
	panel := scene.tooltip.active && contains(scene.tooltip.bounds, e.x, e.y)
	ctl := Control.None
	if !panel {
		ctl = control_at(a, e.x, e.y)
	}

	out: Outcome
	switch e.kind {
	case .Enter, .Move:
		// Moves without a pressed button (a lost button or a fresh enter) end a control
		// press that never saw its release; it must not fire later.
		if a.press != .None {
			a.press = .None
			out.redraw = true
		}
		if ctl != a.hot {
			a.hot = ctl
			out.redraw = true
		}
		if ctl == .None {
			o := chart_event(a, ci.Move{pos = pos})
			out.consumed = o.consumed
			out.redraw = out.redraw || o.redraw
			out.failed = out.failed || o.failed
		} else {
			// Over a control the chart hover ends.
			o := chart_event(a, ci.Leave{})
			out.redraw = out.redraw || o.redraw
			out.failed = out.failed || o.failed
			out.consumed = true
		}
	case .Leave:
		a.hot = .None
		a.press = .None
		o := chart_event(a, ci.Leave{})
		out.redraw = true
		out.consumed = o.consumed
		out.failed = o.failed
	case .Down:
		if ctl != .None {
			a.press = ctl
			return Outcome{consumed = true, redraw = true}
		}
		// A press outside every control replaces (cancels) a stale control press.
		stale := a.press != .None
		a.press = .None
		o := chart_event(a, ci.Down{pos = pos})
		o.redraw = o.redraw || stale
		return o
	case .Drag:
		if a.press != .None {
			return Outcome{consumed = true}
		}
		return chart_event(a, ci.Drag{pos = pos})
	case .Up:
		if a.press != .None {
			pressed := a.press
			a.press = .None
			if pressed == ctl {
				o := run_control(a, pressed)
				o.redraw = true
				return o
			}
			return Outcome{consumed = true, redraw = true}
		}
		return chart_event(a, ci.Up{pos = pos})
	}
	return out
}

@(private = "file")
pointer_event :: proc(kind: window.Pointer_Kind, pos: [2]f64) -> ci.Event {
	switch kind {
	case .Enter, .Move:
		return ci.Move{pos = pos}
	case .Leave:
		return ci.Leave{}
	case .Down:
		return ci.Down{pos = pos}
	case .Drag:
		return ci.Drag{pos = pos}
	case .Up:
		return ci.Up{pos = pos}
	}
	return ci.Leave{}
}

adapter_scroll :: proc(a: ^Adapter, e: window.Scroll) -> Outcome {
	a.events += 1
	if a.suspended {
		return Outcome{}
	}
	w := ci.Wheel {
		pos   = {e.x, e.y},
		dx    = e.dx,
		dy    = e.dy,
		lines = !e.precise,
		shift = .Shift in e.modifiers,
	}
	return chart_event(a, w)
}

// Focus loss and close cancel capture, presses and hover.
adapter_focus :: proc(a: ^Adapter, active: bool) -> Outcome {
	if active {
		return Outcome{}
	}
	return adapter_cancel(a)
}

adapter_cancel :: proc(a: ^Adapter) -> Outcome {
	a.press = .None
	a.hot = .None
	o := chart_event(a, ci.Cancel{})
	o.redraw = true
	return o
}

// Counts effects of a kind in the ordered log (tests and the smoke verdict).
log_count :: proc(a: ^Adapter, kind: typeid) -> int {
	n := 0
	for i in 0 ..< a.n_log {
		if reflect_is(a.log[i], kind) {
			n += 1
		}
	}
	return n
}

@(private = "file")
reflect_is :: proc(e: ci.Effect, kind: typeid) -> bool {
	switch _ in e {
	case ci.Hover_Changed:
		return kind == ci.Hover_Changed
	case ci.Legend_Toggled:
		return kind == ci.Legend_Toggled
	case ci.Bucket_Clicked:
		return kind == ci.Bucket_Clicked
	case ci.Edge_Pan:
		return kind == ci.Edge_Pan
	}
	return false
}
