#+build darwin
package main

// The native chart window. Run on the main thread. It owns the chart, the Metal painter,
// the adapter, the gauges and the service timer, and drives the painter's one in-flight
// frame through prepare, encode and reconciliation. The painter never commits or presents:
// Gekko owns the command buffer, the pass, the commit and the presentation.
//
// Frame discipline (see metal_notes/design.md): one outstanding frame. An encoded attempt is
// frozen and reconciled only after its draw hook has unwound (next draw, timer tick or the
// drained close) from the window's committed count and gpu_snapshot.settled. A busy or nested
// draw writes nothing, asks Gekko to defer and arranges a timer wake.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:time"
import cv ".."
import ci "../interaction"
import gm "../../../vendor/gekko/metal"
import paths "../../../vendor/gekko/paths"
import window "../../../vendor/gekko/window"
import MTL "vendor:darwin/Metal"
import NS "core:sys/darwin/Foundation"

WINDOW_TITLE :: "Chart view"
WINDOW_WIDTH :: 760.0
WINDOW_HEIGHT :: 560.0
TICK_INTERVAL :: 0.05 // seconds
SMOKE_DEADLINE_NS :: i64(20_000_000_000)

App :: struct {
	ctx:            runtime.Context,
	allocator:      runtime.Allocator,
	smoke:          bool,
	win:            ^window.Window,
	renderer:       ^gm.Renderer,
	chart:          ci.Chart,
	chart_ready:    bool,
	painter:        cv.Painter,
	painter_ready:  bool,
	ad:             Adapter,
	data:           Dataset,
	dark:           bool,
	metrics:        window.Metrics,
	have_metrics:   bool,
	// Gauges and controls, rebuilt in place each frame (no per-frame heap).
	donut:          ci.Donut,
	quotas:         [2]ci.Quota,
	fills:          [16]cv.Fill_Item,
	texts:          [16]cv.Text_Item,
	donut_items:    [1]cv.Donut_Item, // per-App storage lent to painter_prepare
	quota_items:    [2]cv.Quota_Item,
	feedback:       [96]u8,
	measure_retries: int, // consecutive Measure_Failed prepares
	// Frame and loop state.
	busy:           bool, // an event hook or mutation is running
	in_draw:        bool,
	need_display:   bool, // dirty retained across a deferral
	content_rev:    u64,
	encoded:        u64,
	rendered_rev:   u64, // window metrics revision of the last encoded frame
	deferred:       u64,
	failed:         bool,
	diag:           [160]u8,
	diag_len:       int,
	leaked:         bool, // the painter could not be destroyed: keep the memory alive
	close_calls:    int,
	close_asked:    bool,
	timer:          ^NS.Timer,
	timer_block:    ^NS.Block,
	timer_dead:     bool,
	smoke_state:    Smoke,
}

fail :: proc(a: ^App, format: string, args: ..any) {
	if a.failed {
		return
	}
	a.failed = true
	s := fmt.bprintf(a.diag[:], format, ..args)
	a.diag_len = len(s)
}

now_ns :: proc() -> i64 {
	return i64(time.tick_now()._nsec)
}

// finite is false for NaN and both infinities (x - x is NaN for them).
finite :: proc(v: f64) -> bool {
	return v - v == 0
}

metrics_ok :: proc(m: window.Metrics) -> bool {
	return finite(m.width) && finite(m.height) && m.width > 0 && m.height > 0 && m.pixel_w > 0 && m.pixel_h > 0
}

// ---------------------------------------------------------------------------
// Theme, data and gauges

app_theme :: proc(a: ^App) -> ci.Chart_Theme {
	return a.dark ? ci.theme_dark() : ci.theme_light()
}

app_background :: proc(a: ^App) -> ci.Hsla {
	return a.dark ? ci.Hsla{0.62, 0.12, 0.11, 1} : ci.Hsla{0.60, 0.20, 0.98, 1}
}

app_apply_theme :: proc(a: ^App) {
	th := app_theme(a)
	ci.chart_set_theme(&a.chart, th)
	ci.donut_apply_theme(&a.donut, th)
	for &q in a.quotas {
		ci.quota_apply_theme(&q, th)
	}
	a.content_rev += 1
}

app_set_data :: proc(a: ^App) -> bool {
	series_buf: [SERIES_COUNT]ci.Series_In
	bucket_buf: [MAX_BUCKETS]ci.Bucket_In
	series := dataset_series(a.dark, series_buf[:])
	buckets := dataset_buckets(&a.data, bucket_buf[:])
	if st := ci.chart_set_data(&a.chart, series, buckets); st != .Ok {
		fail(a, "chart_set_data failed: %v", st)
		return false
	}
	return true
}

app_build_gauges :: proc(a: ^App) {
	th := app_theme(a)
	a.donut = ci.donut_make(0.72, th)
	ci.donut_set_size(&a.donut, 88)
	ci.donut_set_stroke(&a.donut, 8)
	a.donut.use_thresholds = true
	a.donut.mode = .Remaining
	a.donut.label = ci.opt_string("使用率")
	a.quotas[0] = ci.quota_make(64, th)
	a.quotas[0].label = ci.opt_string("5時間ウィンドウ")
	a.quotas[1] = ci.quota_make(12, th)
	a.quotas[1].mode = .Used
	a.quotas[1].label = ci.opt_string("週次上限")
	a.quotas[1].reset_subtitle = ci.opt_string("リセットまで 1時間12分")
}

// Runs the commands queued by controls and returns how many ran. The event hook has
// returned: the chart is idle.
app_run_commands :: proc(a: ^App) -> int {
	cmds: [CMD_CAP]Control
	n := adapter_take_commands(&a.ad, cmds[:])
	for i in 0 ..< n {
		switch cmds[i] {
		case .Append:
			a.data.n = min(a.data.n + 1, MAX_BUCKETS)
			dataset_fill(&a.data, a.data.n, a.data.seed)
			_ = app_set_data(a)
		case .Replace:
			dataset_fill(&a.data, a.data.n, a.data.seed + 1)
			_ = app_set_data(a)
		case .Theme:
			a.dark = !a.dark
			app_apply_theme(a)
			_ = app_set_data(a) // series colors follow the theme; labels keep the visibility
		case .Start, .Latest, .None:
		}
	}
	if n > 0 {
		a.content_rev += 1
	}
	return n
}

app_request_display :: proc(a: ^App) {
	if a.win == nil || a.close_asked {
		return
	}
	a.need_display = false
	window.request_display(a.win)
}

// Applies the outcome of an adapter call: queued commands, then display.
app_after :: proc(a: ^App, out: Outcome) {
	ran := app_run_commands(a)
	if out.failed {
		fail(a, "chart operation failed: %v", a.ad.last_status)
		return
	}
	// A native measurement failure was answered with zero widths and the measurer was
	// reinstalled by the adapter: draw again so the retry rebuilds the frame.
	if out.redraw || ran > 0 || a.ad.measure_failures > a.ad.measure_seen {
		a.ad.measure_seen = a.ad.measure_failures
		a.content_rev += 1
		app_request_display(a)
	}
}

// ---------------------------------------------------------------------------
// Timer

service_tick :: proc "c" (user_data: rawptr, timer: ^NS.Timer) {
	a := (^App)(user_data)
	if a == nil {
		return
	}
	context = a.ctx
	NS.scoped_autoreleasepool()
	app_tick(a)
}

timer_start :: proc(a: ^App) -> bool {
	blk := NS.Block_createLocalWithParam(a, service_tick)
	if blk == nil {
		return false
	}
	t := NS.Timer.scheduledTimerWithTimeInterval_repeats_block(TICK_INTERVAL, true, auto_cast blk)
	if t == nil {
		blk->release()
		return false
	}
	t->retain()
	a.timer = t
	a.timer_block = blk
	a.timer_dead = false
	return true
}

timer_invalidate :: proc(a: ^App) {
	if a.timer != nil && !a.timer_dead {
		a.timer->invalidate()
		a.timer_dead = true
	}
}

// Releases the timer and its block. Never from inside the timer's own callback.
timer_release :: proc(a: ^App) {
	if a.timer != nil {
		timer_invalidate(a)
		a.timer->release()
		a.timer = nil
	}
	if a.timer_block != nil {
		a.timer_block->release()
		a.timer_block = nil
	}
}

// Reconciles an encoded frame from the window's counters. Outside any nested dispatch.
app_reconcile :: proc(a: ^App) {
	if !a.painter_ready || a.win == nil || cv.painter_idle(&a.painter) {
		return
	}
	phase := cv.painter_life(&a.painter).phase
	if phase != .Encoded && phase != .Submitted {
		return
	}
	snap := window.gpu_snapshot(a.win)
	if st := cv.painter_observe(&a.painter, snap.submitted, snap.settled, snap.failed > 0); st != .Ok {
		fail(a, "reconcile: %v", st)
		return
	}
	if a.smoke && a.smoke_state.resize_seq != 0 && cv.painter_idle(&a.painter) {
		life := cv.painter_life(&a.painter)
		if life.seq == a.smoke_state.resize_seq && life.reason == .Completed {
			a.smoke_state.resize_done = true
		}
		a.smoke_state.resize_seq = 0
	}
	if cv.painter_take_dirty(&a.painter) {
		a.need_display = true // an abandoned attempt: its content was never shown
	}
	if cv.painter_life(&a.painter).phase == .Faulted {
		fail(a, "the frame faulted (GPU error or protocol)")
	}
}

app_tick :: proc(a: ^App) {
	if a.win == nil || a.busy || a.in_draw || a.close_asked && a.smoke_state.step == .Done {
		return
	}
	app_reconcile(a)
	if a.failed {
		app_stop(a)
		return
	}
	if a.ad.flash > 0 {
		a.ad.flash -= 1
		if a.ad.flash == 0 {
			// The feedback fill disappears: the content changed, so the cached frame
			// (same revision) must not be served again.
			a.content_rev += 1
			a.need_display = true
		}
	}
	if a.need_display && cv.painter_idle(&a.painter) && a.have_metrics && metrics_ok(a.metrics) {
		app_request_display(a)
	}
	if a.smoke {
		smoke_tick(a)
	}
}

// Asks the window to close exactly once.
app_stop :: proc(a: ^App) {
	if a.win != nil && !a.close_asked {
		a.close_asked = true
		window.request_close(a.win)
	}
}

// ---------------------------------------------------------------------------
// Hooks

host_init :: proc(w: ^window.Window, user: rawptr, native: window.Native, renderer: ^gm.Renderer) -> bool {
	a := (^App)(user)
	a.ctx = context
	a.win = w
	a.renderer = renderer
	NS.scoped_autoreleasepool()

	if st := ci.chart_init(&a.chart, a.allocator); st != .Ok {
		fail(a, "chart_init: %v", st)
		return false
	}
	a.chart_ready = true
	cfg := cv.default_painter_config()
	if st := cv.painter_init(&a.painter, renderer, a.allocator, cfg); st != .Ok {
		fail(a, "painter_init: %v", st)
		return false
	}
	a.painter_ready = true

	a.dark = true
	app_build_gauges(a)
	ccfg := ci.default_config()
	ccfg.height = f32(CHART_HEIGHT)
	ccfg.min_slot_width = {value = 40, present = true}
	ccfg.empty_label = "データがありません"
	ccfg.total_label = "合計"
	if st := ci.chart_set_config(&a.chart, ccfg); st != .Ok {
		fail(a, "chart_set_config: %v", st)
		return false
	}
	ci.chart_set_formatter(&a.chart, ci.Formatter{format = format_value})
	cv.painter_attach(&a.painter, &a.chart)
	ci.chart_set_theme(&a.chart, app_theme(a))
	adapter_init(&a.ad, &a.chart)
	a.ad.painter = &a.painter // measurement failures are observed and the measurer reinstalled
	adapter_layout(&a.ad, WINDOW_WIDTH, WINDOW_HEIGHT)
	dataset_fill(&a.data, 30, 1)
	if !app_set_data(a) {
		return false
	}
	if !intrinsics.objc_send(bool, (^NS.Object)(native.window), "makeFirstResponder:", (^NS.Object)(native.view)) {
		fail(a, "the view refused first responder status")
		return false
	}
	if !timer_start(a) {
		fail(a, "cannot start the service timer")
		return false
	}
	if a.smoke {
		smoke_begin(a)
	}
	return true
}

host_resize :: proc(w: ^window.Window, user: rawptr, m: window.Metrics) {
	a := (^App)(user)
	if a.close_asked {
		return
	}
	a.metrics = m
	a.have_metrics = true
	a.busy = true
	out := adapter_resize(&a.ad, m)
	a.busy = false
	if metrics_ok(m) {
		app_after(a, out)
	} else {
		a.need_display = false // suspended until valid metrics arrive
	}
}

host_pointer :: proc(w: ^window.Window, user: rawptr, e: window.Pointer) {
	a := (^App)(user)
	if a.close_asked {
		return
	}
	a.busy = true
	out := adapter_pointer(&a.ad, e)
	a.busy = false
	app_after(a, out)
}

host_scroll :: proc(w: ^window.Window, user: rawptr, e: window.Scroll) {
	a := (^App)(user)
	if a.close_asked {
		return
	}
	a.busy = true
	out := adapter_scroll(&a.ad, e)
	a.busy = false
	app_after(a, out)
}

host_key :: proc(w: ^window.Window, user: rawptr, k: window.Key) -> bool {
	return false
}

host_focus :: proc(w: ^window.Window, user: rawptr, active: bool) {
	a := (^App)(user)
	a.busy = true
	out := adapter_focus(&a.ad, active)
	a.busy = false
	if !active {
		app_after(a, out)
	}
}

app_defer :: proc(a: ^App) -> bool {
	a.deferred += 1
	return window.defer_frame(a.win)
}

// Builds the borrowed host input of one frame in place.
app_input :: proc(a: ^App, m: window.Metrics) -> cv.Scene_Input {
	th := app_theme(a)
	nf, nt := 0, 0

	title := cv.Text_Item{text = "チャート表示（Metal）", x = MARGIN, top = 10, height = 20, size = 14, color = th.value_text, opacity = 1}
	a.texts[nt] = title
	nt += 1

	for i in 0 ..< CONTROL_COUNT {
		c := Control(i + 1)
		r := a.ad.controls[i]
		col := th.track_bg
		if a.ad.press == c {
			col = th.hover_column_bg
			col.a = 0.6
		} else if a.ad.hot == c {
			col = th.hover_column_bg
		}
		a.fills[nf] = cv.Fill_Item{rect = r, color = col, radius = 6}
		nf += 1
		a.texts[nt] = cv.Text_Item {
			text    = control_label(c),
			x       = r.x,
			top     = r.y,
			width   = r.width,
			height  = r.height,
			size    = 12,
			color   = th.value_text,
			opacity = 1,
			align   = .Center,
		}
		nt += 1
	}

	// Visible click feedback.
	fb: string
	if a.ad.last_click >= 0 {
		fb = fmt.bprintf(a.feedback[:], "クリック: %s", ci.chart_bucket_label(&a.chart, a.ad.last_click))
	} else if a.ad.last_toggle >= 0 {
		fb = fmt.bprintf(a.feedback[:], "凡例を切替: %s", ci.chart_series_label(&a.chart, a.ad.last_toggle))
	} else {
		fb = fmt.bprintf(a.feedback[:], "クリック・ホイール・ドラッグで操作")
	}
	fx := a.ad.controls[CONTROL_COUNT - 1].x + a.ad.controls[CONTROL_COUNT - 1].width + 12
	if a.ad.flash > 0 {
		a.fills[nf] = cv.Fill_Item{rect = {fx - 6, 150, 280, 24}, color = th.hover_column_bg, radius = 6}
		nf += 1
	}
	a.texts[nt] = cv.Text_Item{text = fb, x = fx, top = 150, height = 24, size = 12, color = th.label_text, opacity = 1}
	nt += 1

	qw := f32(m.width) - 124 - MARGIN
	a.quotas[0].label = ci.opt_string("5時間ウィンドウ")
	return cv.Scene_Input {
		chart = &a.chart,
		background = app_background(a),
		has_background = true,
		content_rev = a.content_rev,
		fills = a.fills[:nf],
		texts = a.texts[:nt],
		donuts = donut_items(a),
		quotas = quota_items(a, qw),
	}
}

// The gauge items live in the App (one host, one window): no process-global storage.
donut_items :: proc(a: ^App) -> []cv.Donut_Item {
	a.donut_items[0] = cv.Donut_Item{x = MARGIN, y = 40, d = a.donut}
	return a.donut_items[:]
}

quota_items :: proc(a: ^App, w: f32) -> []cv.Quota_Item {
	a.quota_items[0] = cv.Quota_Item{rect = {124, 40, w, 0}, q = a.quotas[0]}
	a.quota_items[1] = cv.Quota_Item{rect = {124, 40 + cv.quota_height(a.quotas[0]) + 10, w, 0}, q = a.quotas[1]}
	return a.quota_items[:]
}

host_draw :: proc(w: ^window.Window, user: rawptr, f: window.Frame) -> bool {
	a := (^App)(user)
	if a.failed {
		return false
	}
	if a.busy || a.in_draw {
		a.need_display = true
		return app_defer(a)
	}
	if a.close_asked || !a.painter_ready {
		return app_defer(a)
	}
	a.in_draw = true
	defer a.in_draw = false
	if f.renderer != a.renderer || f.pass == nil || f.command_buffer == nil {
		fail(a, "the frame does not match the host renderer")
		return false
	}
	m := f.metrics
	if !metrics_ok(m) {
		return app_defer(a) // suspended until valid metrics arrive
	}
	if !a.have_metrics || a.metrics != m {
		a.metrics = m
		a.have_metrics = true
		_ = adapter_resize(&a.ad, m)
		a.content_rev += 1
	}

	// Reconcile the previous attempt before reserving anything.
	app_reconcile(a)
	if a.failed {
		return false
	}
	if !cv.painter_idle(&a.painter) {
		a.need_display = true // still in flight: defer and wake from the timer
		return app_defer(a)
	}

	input := app_input(a, m)
	target := paths.Target {
		logical = {m.width, m.height},
		pixels  = {m.pixel_w, m.pixel_h},
	}
	tok, st := cv.painter_prepare(&a.painter, input, target)
	#partial switch st {
	case .Ok:
		a.measure_retries = 0
	case .Busy, .Zero_Target:
		a.need_display = true
		return app_defer(a)
	case .Measure_Failed:
		// The painter reinstalled the measurer; retry from the next frame. A measurement
		// that keeps failing is a real fault, not something to defer forever.
		a.measure_retries += 1
		if a.measure_retries > 3 {
			fail(a, "CoreText measurement failed %d times in a row", a.measure_retries)
			return false
		}
		a.need_display = true
		return app_defer(a)
	case:
		fail(a, "prepare failed: %v", st)
		return false
	}
	clear_color := ci.hsla_to_rgba(app_background(a))
	cc := MTL.ClearColor{f64(clear_color[0]), f64(clear_color[1]), f64(clear_color[2]), f64(clear_color[3])}
	if est := cv.painter_encode_pass(&a.painter, tok, f.command_buffer, f.pass, cc, f.sequence); est != .Ok {
		fail(a, "encode failed: %v", est)
		return false // the whole command buffer is abandoned by Gekko
	}
	a.encoded += 1
	a.rendered_rev = m.revision
	s := &a.smoke_state
	if a.smoke && s.step == .Resize && s.resized && m.revision != s.revision &&
	   (m.width != s.size_before[0] || m.height != s.size_before[1]) {
		s.resize_seq = f.sequence
	}
	return true
}

host_close :: proc(w: ^window.Window, user: rawptr, native: window.Native, reason: window.Reason) {
	a := (^App)(user)
	NS.scoped_autoreleasepool()
	a.close_calls += 1
	a.close_asked = true
	_ = adapter_cancel(&a.ad)
	timer_invalidate(a)

	// Gekko invokes close after every committed handler finished, before the renderer is
	// released: that is the drain barrier for faulted or still-submitted frames.
	if a.painter_ready {
		snap := window.gpu_snapshot(w)
		if !cv.painter_idle(&a.painter) {
			_ = cv.painter_observe(&a.painter, snap.submitted, snap.settled, snap.failed > 0)
		}
		drained := snap.finished == snap.submitted
		_ = cv.painter_close(&a.painter, drained)
		if a.chart_ready {
			cv.painter_detach(&a.chart)
		}
		a.ad.painter = nil
		if cv.painter_destroy(&a.painter) == .Ok {
			a.painter_ready = false
		} else {
			a.leaked = true
			fail(a, "GPU work did not drain: the painter is kept alive")
		}
	}
	if a.chart_ready && !a.leaked {
		ci.chart_destroy(&a.chart)
		a.chart_ready = false
	}
	timer_release(a)
	a.win = nil
	a.renderer = nil
}
