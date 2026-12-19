#+build darwin
package main

// The native Bento window. Run on the main thread. It owns the view, the Metal painter, the
// adapter, the demo data and the service timer, and drives the painter's one in-flight frame
// through prepare, encode and reconciliation. The painter never commits or presents: Gekko
// owns the command buffer, the pass, the commit and the presentation.
//
// Frame discipline is the chart_view one: one outstanding frame; an encoded attempt is
// reconciled only after its draw hook unwound, from the window's committed count and
// gpu_snapshot.settled; a busy or nested draw writes nothing and asks Gekko to defer.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:time"
import bv ".."
import bi "../interaction"
import gm "../../../vendor/gekko/gpu"
import window "../../../vendor/gekko/window"
import NS "core:sys/darwin/Foundation"

WINDOW_TITLE :: "Bento view"
WINDOW_WIDTH :: 560.0
WINDOW_HEIGHT :: 560.0
TICK_INTERVAL :: 0.05
SMOKE_DEADLINE_NS :: i64(30_000_000_000)
SPINNER_STEP :: f32(0.35)

App :: struct {
	ctx:           runtime.Context,
	allocator:     runtime.Allocator,
	smoke:         bool,
	win:           ^window.Window,
	renderer:      ^gm.Renderer,
	view:          bi.View,
	view_ready:    bool,
	painter:       bv.Painter,
	painter_ready: bool,
	ad:            Adapter,
	data:          Data,
	phase:         f32,
	metrics:       window.Metrics,
	have_metrics:  bool,
	measure_retries: int,
	busy:          bool,
	in_draw:       bool,
	need_display:  bool,
	content_rev:   u64,
	encoded:       u64,
	rendered_rev:  u64,
	deferred:      u64,
	failed:        bool,
	diag:          [160]u8,
	diag_len:      int,
	leaked:        bool,
	close_calls:   int,
	close_asked:   bool,
	timer:         ^NS.Timer,
	timer_block:   ^NS.Block,
	timer_dead:    bool,
	smoke_state:   Smoke,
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

finite :: proc(v: f64) -> bool {
	return v - v == 0
}

metrics_ok :: proc(m: window.Metrics) -> bool {
	return finite(m.width) && finite(m.height) && m.width > 0 && m.height > 0 && m.pixel_w > 0 && m.pixel_h > 0
}

// ---------------------------------------------------------------------------
// Theme and content

app_background :: proc(a: ^App) -> bi.Hsla {
	return a.data.dark ? bi.Hsla{0.62, 0.12, 0.11, 1} : bi.Hsla{0.60, 0.20, 0.98, 1}
}

app_apply_theme :: proc(a: ^App) -> bool {
	th := bi.theme_dark() if a.data.dark else bi.theme_light()
	if st := bi.view_set_theme(&a.view, th); st != .Ok {
		fail(a, "view_set_theme: %v", st)
		return false
	}
	if st := bi.view_set_icon_theme(&a.view, bi.icon_theme_from_bento(th)); st != .Ok {
		fail(a, "view_set_icon_theme: %v", st)
		return false
	}
	a.content_rev += 1
	return true
}

// A window manager may expand the window after Boot. Keep real scrollable
// content through every smoke rebuild, including refresh and spinner changes.
app_content :: proc(a: ^App) -> bi.Content {
	c := data_content(&a.data)
	if a.smoke {
		a.data.panels[PANEL_COUNT - 1].height = 4096
	}
	return c
}

// app_update_content rebuilds the Content from the host state and applies it as one staged
// replacement. The view keeps its arrangement, scroll and focus.
app_update_content :: proc(a: ^App, sync := true) -> bool {
	if sync {
		app_sync_catalog(a)
	}
	c := app_content(a)
	r := bi.view_update(&a.view, c)
	if r.status != .Ok {
		fail(a, "view_update: %v", r.status)
		return false
	}
	a.content_rev += 1
	return true
}

// app_apply_panel_activation updates host state for a control inside a panel.
app_apply_panel_activation :: proc(a: ^App, e: bi.Effect, rebuild: ^bool) -> bool {
	d := &a.data
	switch {
	case e.key.panel == PANEL_CONTROLS && e.key.role == .Icon_Button && e.key.local == ID_IN_MENU:
		d.menu_on = e.flag
	case e.key.panel == PANEL_CONTROLS && e.key.role == .Toggle && e.key.local == ID_IN_TOG_A:
		d.tog_a = e.flag
	case e.key.panel == PANEL_CONTROLS && e.key.role == .Toggle && e.key.local == ID_IN_TOG_B:
		d.tog_b = e.flag
	case e.key.panel == PANEL_CONTROLS && e.key.role == .Header_Button && e.key.local == ID_IN_HEADER:
		d.header_clicks += 1
	case e.key.panel == PANEL_CONTROLS && e.key.role == .Sidebar_Toggle && e.key.local == ID_IN_SIDEBAR:
		d.sidebar_collapsed = e.flag
	case e.key.panel == PANEL_ACTIVITY && e.key.role == .Pill && e.key.local == 2:
		d.pill = 0
	case e.key.panel == PANEL_ACTIVITY && e.key.role == .Pill && e.key.local == 3:
		d.pill = 1
	case:
		return true
	}
	rebuild^ = true
	return true
}

// app_sync_catalog mirrors the view's all-items order and each panel's visibility into the
// demo data, so the toolbar chips follow the grid (removable chip while shown, add chip
// while hidden).
app_sync_catalog :: proc(a: ^App) {
	ids: [PANEL_COUNT]u64
	n, st := bi.view_all_items(&a.view, ids[:])
	if st != .Ok || n != PANEL_COUNT {
		return
	}
	a.data.order = ids
	a.data.norder = n
	for i in 0 ..< n {
		k := int(ids[i]) - 1
		if k < 0 || k >= PANEL_COUNT {
			continue
		}
		vis, known := bi.view_visibility(&a.view, ids[i])
		a.data.hidden[k] = known && !vis
	}
}

// app_set_panel_visible rebuilds the toolbar chips first, then changes the grid. Focus on
// the old chip (or a control of the panel being hidden) then repairs to the counterpart
// chip of the same panel.
app_set_panel_visible :: proc(a: ^App, pid: u64, visible: bool) -> bool {
	k := int(pid) - 1
	if k < 0 || k >= PANEL_COUNT {
		return true
	}
	app_sync_catalog(a)
	a.data.hidden[k] = !visible
	if !app_update_content(a, false) {
		return false
	}
	if r := bi.view_set_visible(&a.view, pid, visible); r.status != .Ok && r.status != .Unknown_Id {
		fail(a, "set panel visibility: %v", r.status)
		return false
	}
	return true
}

// Applies the effects of the last dispatch. The event hook has returned control: the view is
// idle, so view calls are legal.
app_apply_effects :: proc(a: ^App) -> (changed: bool) {
	effects: [bi.MAX_EFFECTS]bi.Effect
	n := a.ad.neffects
	copy(effects[:n], a.ad.effects[:n])
	a.ad.neffects = 0
	rebuild := false
	for i in 0 ..< n {
		e := effects[i]
		switch e.kind {
		case .Activated:
			if e.key.scope == .Panel {
				if !app_apply_panel_activation(a, e, &rebuild) {
					return false
				}
				continue
			}
			switch {
			case e.key.role == .Icon_Button && e.key.local == ID_THEME:
				a.data.dark = !a.data.dark
				if !app_apply_theme(a) {
					return false
				}
				changed = true
			case e.key.role == .Icon_Label_Button && e.key.local == ID_REFRESH:
				a.data.refreshes += 1
				rebuild = true
			case e.key.role == .Toggle && e.key.local == ID_SPIN:
				a.data.spin_on = e.flag
				rebuild = true
			case e.key.role == .Pill && e.key.local == ID_PILL_A:
				a.data.pill = 0
				rebuild = true
			case e.key.role == .Pill && e.key.local == ID_PILL_B:
				a.data.pill = 1
				rebuild = true
			}
		case .Chip_Remove, .Chip_Add:
			if e.key.scope == .Panel {
				// An in-panel chip edits the host's own list; it never hides a panel.
				if e.kind == .Chip_Remove && e.key.local == ID_IN_ALPHA {
					a.data.alpha_on = false
					rebuild = true
				} else if e.kind == .Chip_Add && e.key.local == ID_IN_ADD_ALPHA {
					a.data.alpha_on = true
					rebuild = true
				}
				continue
			}
			if !app_set_panel_visible(a, e.id, e.kind == .Chip_Add) {
				return false
			}
			changed = true
		case .Hide_Panel:
			if !app_set_panel_visible(a, e.id, false) {
				return false
			}
			changed = true
		case .Drag_Committed:
			rebuild = true // all-items order may have changed: refresh the toolbar chips
		case .None, .Drag_Started, .Drag_Cancelled, .Hover_Changed, .Focus_Changed, .Scrolled:
		}
	}
	if rebuild {
		if !app_update_content(a) {
			return false
		}
		changed = true
	}
	return changed
}

app_request_display :: proc(a: ^App) {
	if a.win == nil || a.close_asked {
		return
	}
	a.need_display = false
	window.request_display(a.win)
}

app_after :: proc(a: ^App, out: Outcome) {
	changed := app_apply_effects(a)
	if out.failed {
		fail(a, "view operation failed: %v", a.ad.last)
		return
	}
	if out.redraw || changed {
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

app_reconcile :: proc(a: ^App) {
	if !a.painter_ready || a.win == nil || bv.painter_idle(&a.painter) {
		return
	}
	phase := bv.painter_life(&a.painter).phase
	if phase != .Encoded && phase != .Submitted {
		return
	}
	snap := window.gpu_snapshot(a.win)
	if st := bv.painter_observe(&a.painter, snap.submitted, snap.settled, snap.failed > 0); st != .Ok {
		fail(a, "reconcile: %v", st)
		return
	}
	if a.smoke && a.smoke_state.resize_seq != 0 && bv.painter_idle(&a.painter) {
		life := bv.painter_life(&a.painter)
		if life.seq == a.smoke_state.resize_seq && life.reason == .Completed {
			a.smoke_state.resize_done = true
		}
		a.smoke_state.resize_seq = 0
	}
	if bv.painter_take_dirty(&a.painter) {
		a.need_display = true
	}
	if bv.painter_life(&a.painter).phase == .Faulted {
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
	// --smoke freezes animation time: the spinner phase only changes through an explicit
	// smoke step, so every settled frame is tied to the step that requested it.
	if !a.smoke && a.data.spin_on && a.view_ready && a.have_metrics {
		a.phase += SPINNER_STEP
		if a.phase > 6.2831853 {
			a.phase -= 6.2831853
		}
		_ = bi.view_set_phase(&a.view, a.phase)
		a.need_display = true
	}
	if a.need_display && bv.painter_idle(&a.painter) && a.have_metrics && metrics_ok(a.metrics) {
		app_request_display(a)
	}
	if a.smoke {
		smoke_tick(a)
	}
}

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

	if st := bi.view_init(&a.view, bi.Config{max_panels = 32}, a.allocator); st != .Ok {
		fail(a, "view_init: %v", st)
		return false
	}
	a.view_ready = true
	if st := bv.painter_init(&a.painter, renderer, a.allocator, bv.default_painter_config()); st != .Ok {
		fail(a, "painter_init: %v", st)
		return false
	}
	a.painter_ready = true
	bv.painter_attach(&a.painter, &a.view)
	data_init(&a.data)
	if !app_apply_theme(a) {
		return false
	}
	adapter_init(&a.ad, &a.view)
	a.ad.painter = &a.painter
	c := app_content(a)
	if r := bi.view_load(&a.view, c); r.status != .Ok {
		fail(a, "view_load: %v", r.status)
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
	if !metrics_ok(m) {
		a.need_display = false
		return
	}
	a.busy = true
	out := adapter_resize(&a.ad, m)
	a.busy = false
	a.content_rev += 1
	app_after(a, out)
}

host_first_mouse :: proc(w: ^window.Window, user: rawptr, x, y: f64) -> bool {
	a := (^App)(user)
	return a != nil && a.win == w && !a.close_asked && !a.busy && !a.in_draw &&
	       a.view_ready && a.have_metrics && a.encoded > 0 && a.rendered_rev == a.metrics.revision &&
	       bi.view_grip_at(&a.view, x, y)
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

// Keys the view handles are consumed so AppKit does not beep.
host_key :: proc(w: ^window.Window, user: rawptr, k: window.Key) -> bool {
	a := (^App)(user)
	if a.close_asked || key_code(k.key_code) == .Other || k.kind == .Flags_Changed {
		return false
	}
	a.busy = true
	out := adapter_key(&a.ad, k)
	a.busy = false
	app_after(a, out)
	return out.consumed
}

host_focus :: proc(w: ^window.Window, user: rawptr, active: bool) {
	a := (^App)(user)
	a.busy = true
	out := adapter_focus(&a.ad, active)
	a.busy = false
	app_after(a, out)
}

app_defer :: proc(a: ^App) -> bool {
	a.deferred += 1
	return window.defer_frame(a.win)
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
		return app_defer(a)
	}
	if !a.have_metrics || a.metrics != m {
		a.metrics = m
		a.have_metrics = true
		_ = adapter_resize(&a.ad, m)
		a.content_rev += 1
	}
	app_reconcile(a)
	if a.failed {
		return false
	}
	if !bv.painter_idle(&a.painter) {
		a.need_display = true
		return app_defer(a)
	}

	input := bv.Scene_Input {
		view           = &a.view,
		background     = app_background(a),
		has_background = true,
		content_rev    = a.content_rev,
	}
	target := bv.Target {
		logical = {m.width, m.height},
		pixels  = {m.pixel_w, m.pixel_h},
	}
	tok, st := bv.painter_prepare(&a.painter, input, target)
	#partial switch st {
	case .Ok:
		a.measure_retries = 0
	case .Busy, .Zero_Target, .Suspended:
		a.need_display = true
		return app_defer(a)
	case .Measure_Failed:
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
	clear_color := bi.hsla_to_rgba(app_background(a))
	cc := gm.Clear_Color{f64(clear_color[0]), f64(clear_color[1]), f64(clear_color[2]), f64(clear_color[3])}
	if est := bv.painter_encode_pass(&a.painter, tok, f.command_buffer, f.pass, cc, f.sequence); est != .Ok {
		fail(a, "encode failed: %v", est)
		return false
	}
	a.encoded += 1
	a.rendered_rev = m.revision
	s := &a.smoke_state
	if a.smoke && s.step == .Resize && s.resized && m.revision != s.revision && (m.width != s.size_before[0] || m.height != s.size_before[1]) {
		s.resize_seq = f.sequence
	}
	return true
}

host_close :: proc(w: ^window.Window, user: rawptr, native: window.Native, reason: window.Reason) {
	a := (^App)(user)
	NS.scoped_autoreleasepool()
	a.close_calls += 1
	a.close_asked = true
	if a.view_ready {
		_ = adapter_cancel(&a.ad)
	}
	timer_invalidate(a)

	if a.painter_ready {
		snap := window.gpu_snapshot(w)
		if !bv.painter_idle(&a.painter) {
			_ = bv.painter_observe(&a.painter, snap.submitted, snap.settled, snap.failed > 0)
		}
		drained := snap.finished == snap.submitted
		_ = bv.painter_close(&a.painter, drained)
		if a.view_ready {
			bv.painter_detach(&a.view)
		}
		a.ad.painter = nil
		if bv.painter_destroy(&a.painter) == .Ok {
			a.painter_ready = false
		} else {
			a.leaked = true
			fail(a, "GPU work did not drain: the painter is kept alive")
		}
	}
	if a.view_ready && !a.leaked {
		bi.view_destroy(&a.view)
		a.view_ready = false
	}
	timer_release(a)
	a.win = nil
	a.renderer = nil
}
