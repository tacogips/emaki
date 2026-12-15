#+build darwin
package emaki_strip_window_example

// The finite, self-driving --smoke run. Every action is injected from the service tick (never
// from inside a draw) through the same dispatch the native hooks use: Gekko synthetic mouse,
// scroll and resize helpers for native delivery, direct host calls for keys and pan. Each
// phase waits until everything demanded has been committed, completed and settled (no
// pending wheel wake, no animation) before the next one starts. A real idle interval then
// proves no periodic redraw before the run asks to close.

import "core:fmt"
import "core:time"
import strip "../../strip"
import ctl "../../strip_controller"
import sw ".."
import window "../../../vendor/gekko/window"

SMOKE_WATCHDOG_NS :: i64(25_000_000_000)
SMOKE_MAX_TICKS :: 4000
SMOKE_PHASE_TICKS :: 600
SMOKE_IDLE_TICKS :: 30

Smoke_Phase :: enum u8 {
	Start,
	Typed,
	Canvas_Focus,
	Drag,
	Undo,
	Redo,
	Replay,
	Overview,
	Overview_Back,
	Stack,
	Unstack,
	Wheel,
	Blur,
	Resize,
	Idle,
	Done,
	Failed,
}

Smoke :: struct {
	phase:        Smoke_Phase,
	armed:        bool,
	phase_ticks:  int,
	total_ticks:  int,
	start_ns:     i64,
	mark:         int, // a counter sampled when the phase's action ran
	verified:     int,
	refocuses:    int, // scripted focus re-assertions after a genuine native blur
	idle_resizes: int,
	// Captured before the panes are destroyed at close.
	text:         [128]u8,
	text_len:     int,
	ids:          [96]u8,
	ids_len:      int,
	shapes:       int,
	columns:      u64,
	overview:     bool,
	focus_id:     sw.Pane_Id,
	cache_hits:   u64,
	cache_misses: u64,
	failure:      [160]u8,
	failure_len:  int,
}

smoke_fail :: proc(s: ^Smoke, format: string, args: ..any) {
	if s.phase == .Failed {
		return
	}
	msg := fmt.tprintf(format, ..args)
	n := min(len(msg), len(s.failure))
	copy(s.failure[:n], msg[:n])
	s.failure_len = n
	s.phase = .Failed
}

// Everything demanded is acknowledged, no slot is in flight, hits are fresh and neither a
// wheel wake nor an animation is pending.
settled :: proc(h: ^sw.Host) -> bool {
	if !sw.host_live(h) || h.cnt.completions < 1 {
		return false
	}
	if h.lc.ack < h.lc.demand || sw.lc_occupied(&h.lc) != 0 {
		return false
	}
	return h.hits_ok && !h.anim && !h.sched.has
}

snapshot_of :: proc(h: ^sw.Host) -> strip.Snapshot {
	snap, _ := ctl.snapshot(&h.ctl)
	return snap
}

press :: proc(app: ^sw.App, code: u16, mods: sw.Mods, text := "") {
	_ = sw.host_key(&app.host, sw.Key_In{code = code, mods = mods, text = text}, sw.now_ms(app))
}

pane_bounds :: proc(h: ^sw.Host, id: sw.Pane_Id) -> sw.Rect {
	i := sw.find_rec(h, id)
	if i < 0 {
		return {}
	}
	return h.recs[i].placed.bounds
}

smoke_action :: proc(app: ^sw.App, ex: ^Example) {
	s := &ex.smoke
	h := &app.host
	now := sw.now_ms(app)
	ed := ex.entries[0]
	cv := ex.entries[1]
	// A genuine native blur is delivered to the host like any other focus change (never
	// hidden). The script then re-asserts focus explicitly, as the user would by clicking back.
	if !h.active && s.phase != .Start {
		s.refocuses += 1
		sw.host_focus(h, true, now)
		if !h.active {
			return // not accepting: the watchdog decides
		}
	}
	switch s.phase {
	case .Start:
		sw.host_focus(h, true, now)
		b := pane_bounds(h, ed.id)
		_ = window.send_synthetic_mouse(app.win, .Down, b.x + 40, b.y + 10)
		_ = window.send_synthetic_mouse(app.win, .Up, b.x + 40, b.y + 10)
		press(app, 119, {}) // End
		for t in ([]string{"a", "b", "c", "編", "集"}) {
			press(app, 0, {}, t)
		}
		press(app, 51, {}) // Backspace
		s.phase = .Typed
	case .Typed:
		press(app, 37, {.Command}) // Cmd-L: focus the canvas column
		s.phase = .Canvas_Focus
	case .Canvas_Focus:
		b := pane_bounds(h, cv.id)
		_ = window.send_synthetic_mouse(app.win, .Down, b.x + 30, b.y + 40)
		_ = window.send_synthetic_mouse(app.win, .Drag, b.x + 140, b.y + 120)
		_ = window.send_synthetic_mouse(app.win, .Up, b.x + 140, b.y + 120)
		s.phase = .Drag
	case .Drag:
		press(app, 6, {.Command}) // undo
		s.phase = .Undo
	case .Undo:
		press(app, 6, {.Command, .Shift}) // redo
		s.phase = .Redo
	case .Redo:
		b := pane_bounds(h, cv.id)
		p := [2]f64{b.x + 60, b.y + 60}
		s.mark = h.cnt.replays
		_ = sw.host_pointer(h, sw.Pointer_In{phase = .Down, button = .Right, pos = p, token = 9001}, now)
		_ = sw.host_pointer(h, sw.Pointer_In{phase = .Up, button = .Right, pos = p}, now)
		s.phase = .Replay
	case .Replay:
		press(app, 31, {.Command}) // Cmd-O
		s.phase = .Overview
	case .Overview:
		press(app, 31, {.Command})
		s.phase = .Overview_Back
	case .Overview_Back:
		press(app, 4, {.Command}) // Cmd-H: focus the editor column
		press(app, 43, {.Command}) // Cmd-, consume the canvas into it
		s.phase = .Stack
	case .Stack:
		press(app, 47, {.Command}) // Cmd-. expel
		s.phase = .Unstack
	case .Unstack:
		s.mark = h.cnt.timer_services
		// Horizontal (second argument) and negative: from column 0 positive travel would clamp
		// at the left edge and move nothing.
		_, _ = window.send_synthetic_scroll(app.win, 0, -120)
		s.phase = .Wheel
	case .Wheel:
		s.mark = h.cnt.focus_calls
		sw.host_focus(h, false, now)
		sw.host_focus(h, true, now)
		s.phase = .Blur
	case .Blur:
		s.mark = h.cnt.resizes
		_ = window.resize_content_by(app.win, -40, -20)
		s.phase = .Resize
	case .Resize:
		s.idle_resizes = h.cnt.resizes
		s.mark = h.cnt.display_requests
		s.phase_ticks = 0
		s.phase = .Idle
	case .Idle, .Done, .Failed:
	}
}

// Verifies the effect of the action that moved the phase to `s.phase` once settled.
smoke_check :: proc(app: ^sw.App, ex: ^Example) -> bool {
	s := &ex.smoke
	h := &app.host
	ed := ex.entries[0]
	cv := ex.entries[1]
	snap := snapshot_of(h)
	switch s.phase {
	case .Typed:
		if editor_text(ed.editor) != "Helloabc編\nsecond line\n" {
			smoke_fail(s, "editor text %q", editor_text(ed.editor))
			return false
		}
	case .Canvas_Focus:
		if !snap.has_focus_pane || snap.focus_pane != cv.id {
			smoke_fail(s, "focus did not move to the canvas")
			return false
		}
	case .Drag:
		if canvas_shapes(cv.draw) != 1 {
			smoke_fail(s, "drag made %d shapes", canvas_shapes(cv.draw))
			return false
		}
	case .Undo:
		if canvas_shapes(cv.draw) != 0 {
			smoke_fail(s, "undo left %d shapes", canvas_shapes(cv.draw))
			return false
		}
	case .Redo:
		if canvas_shapes(cv.draw) != 1 {
			smoke_fail(s, "redo left %d shapes", canvas_shapes(cv.draw))
			return false
		}
	case .Replay:
		if h.cnt.replays <= s.mark {
			smoke_fail(s, "no synthetic click was replayed")
			return false
		}
	case .Overview:
		if snap.mode.kind != .Overview {
			smoke_fail(s, "overview did not open")
			return false
		}
	case .Overview_Back:
		if snap.mode.kind != .Normal {
			smoke_fail(s, "overview did not close")
			return false
		}
	case .Stack:
		if snap.columns != COLUMNS - 1 {
			smoke_fail(s, "stack left %d columns", snap.columns)
			return false
		}
	case .Unstack:
		if snap.columns != COLUMNS {
			smoke_fail(s, "expel left %d columns", snap.columns)
			return false
		}
	case .Wheel:
		if h.cnt.timer_services <= s.mark {
			smoke_fail(s, "the wheel deadline never fired")
			return false
		}
	case .Blur:
		if h.cnt.focus_calls <= s.mark || !h.fchild_has {
			smoke_fail(s, "blur did not cycle child focus")
			return false
		}
	case .Resize:
		if h.cnt.resizes <= s.mark {
			smoke_fail(s, "the resize never arrived")
			return false
		}
	case .Start, .Idle, .Done, .Failed:
	}
	s.verified += 1
	return true
}

capture_results :: proc(app: ^sw.App, ex: ^Example) {
	s := &ex.smoke
	h := &app.host
	t := editor_text(ex.entries[0].editor)
	n := min(len(t), len(s.text))
	copy(s.text[:n], t[:n])
	s.text_len = n
	ids := smoke_ids(app)
	m := min(len(ids), len(s.ids))
	copy(s.ids[:m], ids[:m])
	s.ids_len = m
	s.shapes = canvas_shapes(ex.entries[1].draw)
	snap := snapshot_of(h)
	s.columns = snap.columns
	s.overview = snap.mode.kind == .Overview
	s.focus_id = snap.focus_pane
	s.cache_hits = h.cache.hits
	s.cache_misses = h.cache.misses
}

// Service tick driver. Returns true while it needs more ticks.
smoke_tick :: proc(app: ^sw.App, user: rawptr, now: u64) -> bool {
	ex := (^Example)(user)
	s := &ex.smoke
	h := &app.host
	if s.phase == .Done || s.phase == .Failed {
		return false
	}
	if s.start_ns == 0 {
		s.start_ns = i64(time.tick_now()._nsec)
	}
	s.total_ticks += 1
	s.phase_ticks += 1
	if i64(time.tick_now()._nsec) - s.start_ns > SMOKE_WATCHDOG_NS || s.total_ticks > SMOKE_MAX_TICKS {
		smoke_fail(s, "watchdog expired in %v", s.phase)
		sw.host_fail(h)
		return false
	}
	if s.phase_ticks > SMOKE_PHASE_TICKS && s.phase != .Idle {
		smoke_fail(s, "phase %v did not settle", s.phase)
		sw.host_fail(h)
		return false
	}
	if !settled(h) {
		if s.phase == .Idle {
			s.phase_ticks = 0 // the idle interval counts only settled ticks
		}
		return true
	}
	if s.phase == .Idle {
		// AppKit may restore a tiled window after the synthetic resize. Require a
		// full idle interval at stable geometry, bounded by the global watchdog.
		if h.cnt.resizes != s.idle_resizes {
			s.idle_resizes = h.cnt.resizes
			s.mark = h.cnt.display_requests
			s.phase_ticks = 0
			return true
		}
		if h.cnt.display_requests != s.mark {
			smoke_fail(s, "idle interval requested %d displays", h.cnt.display_requests - s.mark)
			sw.host_fail(h)
			return false
		}
		if s.phase_ticks >= SMOKE_IDLE_TICKS {
			capture_results(app, ex)
			s.phase = .Done
			window.request_close(app.win)
			return false
		}
		return true
	}
	if !smoke_check(app, ex) {
		sw.host_fail(h)
		return false
	}
	smoke_action(app, ex)
	s.phase_ticks = 0
	if s.phase == .Failed {
		sw.host_fail(h)
		return false
	}
	return true
}

// Judges the finished run and prints the deterministic result plus measured counters.
smoke_verdict :: proc(app: ^sw.App, ex: ^Example, r: window.Result) -> bool {
	s := &ex.smoke
	h := &app.host
	ok := true
	if s.phase != .Done {
		fmt.eprintfln("strip-window: smoke stopped in %v: %s", s.phase, string(s.failure[:s.failure_len]))
		ok = false
	}
	if r.reason != .Requested {
		fmt.eprintfln("strip-window: smoke closed with reason %v", r.reason)
		ok = false
	}
	live := sw.lc_occupied(&h.lc)
	if live != 0 || h.lc.created != h.lc.released || h.failed {
		fmt.eprintfln("strip-window: unsafe close: live slots %d, created %d, released %d", live, h.lc.created, h.lc.released)
		ok = false
	}
	c := h.cnt
	if c.inputs == 0 || c.tier_events == 0 || c.frames == 0 || c.child_draws == 0 || c.commits == 0 || c.completions != c.commits || c.replays == 0 || s.cache_hits == 0 {
		fmt.eprintfln("strip-window: missing real work: %v cache hits %d", c, s.cache_hits)
		ok = false
	}
	if ok {
		fmt.printfln(
			"strip-window smoke: ids=[%s] focus=%d overview=%v columns=%d text=%q shapes=%d",
			string(s.ids[:s.ids_len]),
			s.focus_id,
			s.overview,
			s.columns,
			string(s.text[:s.text_len]),
			s.shapes,
		)
		fmt.printfln(
			"strip-window counters: inputs=%d tiers=%d frames=%d draws=%d commits=%d completions=%d cache_hits=%d cache_misses=%d replays=%d abandoned=%d live_slots=%d verified=%d",
			c.inputs,
			c.tier_events,
			c.frames,
			c.child_draws,
			c.commits,
			c.completions,
			s.cache_hits,
			s.cache_misses,
			c.replays,
			c.abandoned,
			live,
			s.verified,
		)
	}
	return ok
}
