#+build darwin
package main

// Deterministic finite --smoke script. The timer delivers pointer drags through NSWindow
// and other inputs through the adapter. It waits for one newly encoded frame before the next
// step. Each interaction asserts its own observable effect right after the injection. The run
// ends only after the resized frame completed and the window reports a settled GPU state; the
// verdict is computed in main from the window result and the script state.

import bv ".."
import bi "../interaction"
import window "../../../vendor/gekko/window"

// Hover 1, theme 1, refresh 1, spinner toggle 1, exact wheel sign 2, keyboard focus 1,
// selection 1, pill 1, disabled click 1, pointer drag preview and cancel 2, drag commit 1,
// keyboard reorder 2, deterministic spinner phase 1, chip remove 1, chip add 1.
SMOKE_CHECKS :: 18

Smoke_Step :: enum u8 {
	Boot,
	Hover,
	Theme,
	Refresh,
	Spin,
	Wheel,
	Focus,
	Select,
	Pill,
	Disabled,
	Drag_Cancel,
	Drag,
	Key_Reorder,
	Spinner,
	Chip_Remove,
	Chip_Add,
	Resize,
	Finish,
	Done,
}

Smoke :: struct {
	step:              Smoke_Step,
	started_ns:        i64,
	frames_seen:       u64,
	submitted_seen:    u32,
	revision:         u64,
	size_before:       [2]f64,
	resized:           bool,
	resize_seq:        u32,
	resize_done:       bool,
	retry_ns:          i64,
	complete:          bool,
	timed_out:         bool,
	checks:            int,
	settled_at_finish: bool,
}

smoke_begin :: proc(a: ^App) {
	a.smoke_state = Smoke{step = .Boot, started_ns = now_ns()}
}

// Drag scenarios must cross the AppKit hit test and capture boundary.
@(private = "file")
routed_pointer :: proc(a: ^App, kind: window.Pointer_Kind, x, y: f64) {
	sent := window.send_synthetic_mouse(a.win, kind, x, y, through_window = true)
	_ = require(a, sent, "could not send a window mouse event")
}

@(private = "file")
pointer :: proc(a: ^App, kind: window.Pointer_Kind, x, y: f64) {
	a.busy = true
	out := adapter_pointer(&a.ad, window.Pointer{kind = kind, x = x, y = y, click_count = 1})
	a.busy = false
	app_after(a, out)
}

@(private = "file")
key :: proc(a: ^App, code: u16, down: bool) {
	a.busy = true
	out := adapter_key(&a.ad, window.Key{kind = .Down if down else .Up, key_code = code})
	a.busy = false
	app_after(a, out)
}

@(private = "file")
center :: proc(r: bi.Rect) -> (f64, f64) {
	return f64(r.x + r.w * 0.5), f64(r.y + r.h * 0.5)
}

// reveal scrolls the content just enough to show a panel control, then returns its fresh
// screen rectangle. Toolbar controls never scroll.
@(private = "file")
reveal :: proc(a: ^App, k: bi.Key) -> (bi.Rect, bool) {
	r, ok := bi.view_slot_rect(&a.view, k)
	if !ok {
		return {}, false
	}
	if k.scope != .Panel {
		return r, true
	}
	snap, sok := bi.view_snapshot(&a.view)
	if !sok {
		return {}, false
	}
	vp := snap.viewport
	if r.y >= vp.y && r.y + r.h <= vp.y + vp.h {
		return r, true
	}
	off, _ := bi.view_scroll(&a.view)
	_ = bi.view_scroll_to(&a.view, max(off + (r.y - vp.y) - 8, 0))
	return bi.view_slot_rect(&a.view, k)
}

@(private = "file")
panel_key :: proc(panel: u64, role: bi.Role, local: u64) -> bi.Key {
	return bi.Key{scope = .Panel, has_panel = true, panel = panel, role = role, local = local}
}

@(private = "file")
order_of :: proc(a: ^App, out: []u64) -> int {
	n, _ := bi.view_all_items(&a.view, out)
	return n
}

@(private = "file")
click_key :: proc(a: ^App, k: bi.Key) -> bool {
	r, ok := reveal(a, k)
	if !ok {
		return false
	}
	x, y := center(r)
	pointer(a, .Move, x, y)
	pointer(a, .Down, x, y)
	pointer(a, .Up, x, y)
	return true
}

@(private = "file")
require :: proc(a: ^App, ok: bool, what: string, args: ..any) -> bool {
	if !ok {
		fail(a, "smoke %v: %s %v", a.smoke_state.step, what, args)
	}
	return ok
}

@(private = "file")
expect :: proc(a: ^App, ok: bool, what: string, args: ..any) -> bool {
	if !require(a, ok, what, ..args) {
		return false
	}
	a.smoke_state.checks += 1
	return true
}

@(private = "file")
tool_key :: proc(role: bi.Role, local: u64) -> bi.Key {
	return bi.Key{scope = .Toolbar, role = role, local = local}
}

@(private = "file")
grip_key :: proc(panel: u64) -> bi.Key {
	return bi.Key{scope = .Panel, has_panel = true, panel = panel, role = .Grip}
}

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
	// The script starts only after the window committed a first command buffer and the
	// initial frame settled (committed, completed and the painter idle).
	gsnap := window.gpu_snapshot(a.win)
	if gsnap.submitted == 0 {
		if a.encoded == 0 {
			app_request_display(a)
		}
		return
	}
	if s.step == .Boot && !(gsnap.settled && bv.painter_idle(&a.painter) && !a.need_display) {
		return
	}
	// Every later step waits for a newly encoded frame that has settled: animation time is
	// frozen in smoke mode, so this frame is the one the previous step's input produced.
	if s.step != .Boot && s.step != .Finish && !(s.step == .Resize && s.resized) {
		// An encode that was abandoned before commit never advances `submitted`, so it cannot
		// pass a step; the rendered revision must also match the current metrics.
		if a.encoded <= s.frames_seen || gsnap.submitted <= s.submitted_seen || !gsnap.settled || !bv.painter_idle(&a.painter) || a.rendered_rev != a.metrics.revision {
			return
		}
	}
	s.frames_seen = a.encoded
	s.submitted_seen = gsnap.submitted
	v := &a.view

	switch s.step {
	case .Boot:
		if !require(a, bi.view_panel_count(v) == PANEL_COUNT, "catalog not loaded", bi.view_panel_count(v)) {
			return
		}
		_, max_scroll := bi.view_scroll(v)
		if !require(a, max_scroll > 0, "the demo content must scroll, max_scroll", max_scroll) {
			return
		}
		s.step = .Hover
	case .Hover:
		r, ok := bi.view_slot_rect(v, tool_key(.Icon_Button, ID_THEME))
		if !require(a, ok, "theme button has no slot") {
			return
		}
		x, y := center(r)
		before := a.ad.hovers
		pointer(a, .Move, x, y)
		_, has := bi.view_hover(v)
		if !expect(a, has && a.ad.hovers > before, "pointer over a control must hover it") {
			return
		}
		s.step = .Theme
	case .Theme:
		was := a.data.dark
		if !require(a, click_key(a, tool_key(.Icon_Button, ID_THEME)), "theme button has no slot") {
			return
		}
		if !expect(a, a.data.dark != was, "clicking the theme button must flip the theme") {
			return
		}
		s.step = .Refresh
	case .Refresh:
		before := a.data.refreshes
		if !require(a, click_key(a, tool_key(.Icon_Label_Button, ID_REFRESH)), "refresh button has no slot") {
			return
		}
		if !expect(a, a.data.refreshes == before + 1, "clicking refresh must bump the counter", a.data.refreshes) {
			return
		}
		s.step = .Spin
	case .Spin:
		was := a.data.spin_on
		if !require(a, click_key(a, tool_key(.Toggle, ID_SPIN)), "spinner toggle has no slot") {
			return
		}
		if !expect(a, a.data.spin_on != was, "clicking the toggle must flip the spinner") {
			return
		}
		s.step = .Wheel
	case .Wheel:
		snap, sok := bi.view_snapshot(v)
		if !require(a, sok, "no snapshot") {
			return
		}
		x, y := center(snap.viewport)
		// Positive dy at the top leaves the offset at zero.
		a.busy = true
		out := adapter_scroll(&a.ad, window.Scroll{x = x, y = y, dy = 5})
		a.busy = false
		app_after(a, out)
		off, max_off := bi.view_scroll(v)
		if !expect(a, off == 0, "a positive wheel delta at the top must not scroll", off) {
			return
		}
		// Negative dy scrolls toward the end by 16 points per nonprecise line.
		a.busy = true
		out = adapter_scroll(&a.ad, window.Scroll{x = x, y = y, dy = -2})
		a.busy = false
		app_after(a, out)
		off, _ = bi.view_scroll(v)
		if !expect(a, off == min(f32(32), max_off) && off > 0, "a negative wheel delta must scroll by 16 points a line", off) {
			return
		}
		_ = bi.view_scroll_to(v, 0)
		s.step = .Focus
	case .Focus:
		key(a, window.KEY_TAB, true)
		key(a, window.KEY_TAB, false)
		_, has := bi.view_focus(v)
		if !expect(a, has, "Tab must focus a control") {
			return
		}
		s.step = .Select
	case .Select:
		was := a.data.menu_on
		if !require(a, click_key(a, panel_key(PANEL_CONTROLS, .Icon_Button, ID_IN_MENU)), "selectable icon button has no slot") {
			return
		}
		if !expect(a, a.data.menu_on != was, "clicking a selectable control must flip its selection") {
			return
		}
		s.step = .Pill
	case .Pill:
		if !require(a, click_key(a, panel_key(PANEL_ACTIVITY, .Pill, 3)), "pill has no slot") {
			return
		}
		if !expect(a, a.data.pill == 1, "clicking a pill must select it", a.data.pill) {
			return
		}
		_ = bi.view_scroll_to(v, 0)
		s.step = .Disabled
	case .Disabled:
		rev, activated := a.content_rev, a.ad.activated
		if !require(a, click_key(a, panel_key(PANEL_CONTROLS, .Icon_Button, 3)), "disabled button has no slot") {
			return
		}
		if !expect(a, a.ad.activated == activated && a.content_rev == rev, "a disabled control must not act") {
			return
		}
		_ = bi.view_scroll_to(v, 0)
		s.step = .Drag_Cancel
	case .Drag_Cancel:
		g, ok1 := bi.view_slot_rect(v, grip_key(1))
		t, ok2 := bi.view_cell_rect(v, 2)
		if !require(a, ok1 && ok2, "grip or target card not visible") {
			return
		}
		snap, sok := bi.view_snapshot(v)
		if !require(a, sok, "no snapshot") {
			return
		}
		gx, gy := center(g)
		tx, ty := center(bi.rect_offset(t, snap.origin.x, snap.origin.y))
		before: [PANEL_COUNT]u64
		after: [PANEL_COUNT]u64
		n0 := order_of(a, before[:])
		committed := a.ad.committed
		routed_pointer(a, .Move, gx, gy)
		routed_pointer(a, .Down, gx, gy)
		routed_pointer(a, .Drag, (gx + tx) * 0.5, (gy + ty) * 0.5)
		routed_pointer(a, .Drag, tx, ty)
		snap, sok = bi.view_snapshot(v)
		if !expect(a, sok && snap.dragging && snap.has_target && snap.has_ghost, "a drag over a card must show a preview") {
			return
		}
		routed_pointer(a, .Up, -40, -40) // released outside the window content: cancel
		snap, sok = bi.view_snapshot(v)
		n1 := order_of(a, after[:])
		if !expect(a, sok && !snap.dragging && a.ad.committed == committed && n0 == n1 && before == after, "a cancelled drag must keep the order") {
			return
		}
		s.step = .Drag
	case .Drag:
		a_id, b_id := u64(1), u64(2)
		g, ok1 := bi.view_slot_rect(v, grip_key(a_id))
		t, ok2 := bi.view_cell_rect(v, b_id)
		if !require(a, ok1 && ok2, "grip or target card not visible") {
			return
		}
		snap, sok := bi.view_snapshot(v)
		if !require(a, sok, "no snapshot") {
			return
		}
		gx, gy := center(g) // slot rects are screen space
		tx, ty := center(bi.rect_offset(t, snap.origin.x, snap.origin.y)) // cell rects are content space
		before := a.ad.committed
		routed_pointer(a, .Move, gx, gy)
		routed_pointer(a, .Down, gx, gy)
		routed_pointer(a, .Drag, (gx + tx) * 0.5, (gy + ty) * 0.5)
		routed_pointer(a, .Drag, tx, ty)
		routed_pointer(a, .Up, tx, ty)
		if !expect(a, a.ad.committed > before, "releasing a drag over a card must commit") {
			return
		}
		s.step = .Key_Reorder
	case .Key_Reorder:
		before: [PANEL_COUNT]u64
		after: [PANEL_COUNT]u64
		n0 := order_of(a, before[:])
		want := grip_key(3)
		found := false
		for _ in 0 ..< 64 {
			if f, has := bi.view_focus(v); has && f == want {
				found = true
				break
			}
			key(a, window.KEY_TAB, true)
			key(a, window.KEY_TAB, false)
		}
		if !require(a, found, "Tab never reached the grip of panel 3") {
			return
		}
		committed := a.ad.committed
		key(a, window.KEY_SPACE, true)
		key(a, window.KEY_SPACE, false)
		if !expect(a, bi.view_capture(v).kind == .Keyboard_Drag, "Space on a grip must begin a keyboard drag") {
			return
		}
		codes := [4]u16{window.KEY_LEFT, window.KEY_UP, window.KEY_RIGHT, window.KEY_DOWN}
		for code in codes {
			snap, sok := bi.view_snapshot(v)
			if sok && snap.has_target {
				break
			}
			key(a, code, true)
			key(a, code, false)
		}
		key(a, window.KEY_SPACE, true)
		key(a, window.KEY_SPACE, false)
		n1 := order_of(a, after[:])
		if !expect(a, a.ad.committed > committed && bi.view_capture(v).kind == .Idle && n0 == n1 && before != after, "a keyboard drag must reorder the panels") {
			return
		}
		s.step = .Spinner
	case .Spinner:
		if !require(a, bi.view_set_phase(v, 1.0) == .Ok, "view_set_phase failed") {
			return
		}
		snap, sok := bi.view_snapshot(v)
		if !expect(a, sok && snap.spinner_phase == 1.0, "the spinner phase must be exactly the commanded phase") {
			return
		}
		s.step = .Chip_Remove
	case .Chip_Remove:
		if !require(a, click_key(a, bi.Key{scope = .Toolbar, has_panel = true, panel = 5, role = .Chip_Remove, local = ID_CHIP_BASE + 4}), "chip remove has no slot") {
			return
		}
		vis, known := bi.view_visibility(v, 5)
		if !expect(a, known && !vis, "removing a chip must hide its panel") {
			return
		}
		s.step = .Chip_Add
	case .Chip_Add:
		if !require(a, click_key(a, bi.Key{scope = .Toolbar, has_panel = true, panel = 5, role = .Chip_Add, local = ID_ADD_BASE + 4}), "add chip has no slot") {
			return
		}
		vis, known := bi.view_visibility(v, 5)
		if !expect(a, known && vis, "adding the chip must restore its panel") {
			return
		}
		s.step = .Resize
	case .Resize:
		if s.resize_done {
			s.step = .Finish
		} else if !s.resized || (now_ns() >= s.retry_ns && s.resize_seq == 0) {
			s.revision = a.metrics.revision
			s.size_before = {a.metrics.width, a.metrics.height}
			s.resized = true
			s.retry_ns = now_ns() + 250_000_000
			if !window.resize_content_by(a.win, -120, -40) {
				fail(a, "smoke: resize refused")
				return
			}
			a.need_display = true
		}
		return
	case .Finish:
		snap := window.gpu_snapshot(a.win)
		if !(snap.settled && a.rendered_rev == a.metrics.revision && bv.painter_idle(&a.painter) && !a.need_display) {
			if a.rendered_rev != a.metrics.revision {
				a.need_display = true
			}
			return
		}
		s.settled_at_finish = true
		st := bv.painter_stats(&a.painter)
		if !require(a, st.inst_draws > 0 && st.text_draws > 0 && st.encodes == a.encoded, "painter drew nothing", st.inst_draws, st.text_draws) {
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
	if s.step != .Done && s.step != .Finish {
		a.need_display = true
	}
}
