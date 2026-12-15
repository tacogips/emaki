// Package strip_controller_consumer is a headless stand-in for the native
// Gekko host. It owns a public controller, a fake monotonic clock, an event
// sink, the single outstanding wheel timer, the capture flag and the deferred
// replay queue, and it services every effect exactly as a real host would. It
// imports only the public API of odin/strip_controller and has no window,
// timer or GPU dependency.
package strip_controller_consumer

import ctl ".."
import strip "../../strip"
import gest "../../strip_gesture"

Host :: struct {
	c:           ctl.Controller,
	now:         u64,
	events:      [dynamic]strip.Event,
	captured:    bool,
	has_timer:   bool,
	timer_at:    u64,
	token:       ctl.Timer_Token,
	replays:     [dynamic]ctl.Replay_Pair,
	redraw_now:  bool,
	redraw_next: bool,
	frame:       ctl.Frame,
	gen:         u64,
	open:        bool,
}

default_limits :: proc() -> ctl.Limits {
	return ctl.Limits{columns = 8, panes = 8, stack = 4, title_bytes = 256, triggers = 4}
}

host_open :: proc(h: ^Host, lim: ctl.Limits, cfg: ctl.Config, allocator := context.allocator) -> ctl.Status {
	st := ctl.init(&h.c, lim, cfg, allocator)
	h.open = st == .Ok
	return st
}

host_close :: proc(h: ^Host) {
	ctl.release(&h.c)
	delete(h.events)
	delete(h.replays)
	h^ = {}
}

// absorb services the effects of one result.
absorb :: proc(h: ^Host, r: ctl.Result) -> ctl.Result {
	for i in 0 ..< r.count {
		append(&h.events, r.events[i])
	}
	switch r.capture {
	case .Acquire:
		h.captured = true
	case .Release:
		h.captured = false
	case .None:
	}
	h.has_timer = r.has_deadline
	h.timer_at = r.deadline_ms
	h.token = r.token
	if r.has_replay {
		append(&h.replays, r.replay)
	}
	h.redraw_now = r.redraw_now
	h.redraw_next = r.redraw_next_frame
	return r
}

add :: proc(h: ^Host, title: string, width := strip.Width_Spec{kind = .Proportion, num = 1, den = 2}) -> ctl.Result {
	return absorb(h, ctl.add_pane(&h.c, .Custom, title, width))
}

tick :: proc(h: ^Host, ms: u64) -> ctl.Frame {
	h.now += ms
	f, r := ctl.frame(&h.c, h.now)
	absorb(h, r)
	if f.status == .Ok {
		h.frame = f
		h.gen = f.generation
	}
	return f
}

// settle runs frames until the layout is idle; false if it never settles.
settle :: proc(h: ^Host) -> bool {
	for _ in 0 ..< 4000 {
		f := tick(h, 16)
		if f.status != .Ok {
			return false
		}
		if !f.animating {
			return true
		}
	}
	return false
}

pointer :: proc(h: ^Host, button: ctl.Button, pos: gest.Pos, mods := gest.Pan_Modifiers{}) -> ctl.Pointer {
	return ctl.Pointer{button = button, mods = mods, pos = pos, time_ms = h.now, generation = h.gen, over_strip = true, any_button = true, click_count = 1}
}

down :: proc(h: ^Host, button: ctl.Button, pos: gest.Pos, mods := gest.Pan_Modifiers{}) -> ctl.Result {
	return absorb(h, ctl.pointer_down(&h.c, pointer(h, button, pos, mods)))
}

move :: proc(h: ^Host, pos: gest.Pos, held := true) -> ctl.Result {
	p := pointer(h, .Left, pos)
	p.any_button = held
	return absorb(h, ctl.pointer_move(&h.c, p))
}

up :: proc(h: ^Host, button: ctl.Button, pos: gest.Pos) -> ctl.Result {
	return absorb(h, ctl.pointer_up(&h.c, pointer(h, button, pos)))
}

wheel :: proc(h: ^Host, dx, dy: f64, ended := false) -> ctl.Result {
	return absorb(h, ctl.wheel(&h.c, ctl.Wheel_Event{dx = dx, dy = dy, ended = ended, time_ms = h.now}))
}

// visible_center returns the screen center of the first hit pane whose center
// lies inside the viewport.
visible_center :: proc(h: ^Host) -> (pos: gest.Pos, id: ctl.Pane_Id, ok: bool) {
	f := h.frame
	for hit in f.hits {
		cx := hit.rect.x + hit.rect.w / 2
		cy := hit.rect.y + hit.rect.h / 2
		if cx >= f.origin.x && cx < f.origin.x + f32(f.viewport) && cy >= f.origin.y && cy < f.origin.y + f32(f.height) {
			return gest.Pos{cx, cy}, hit.id, true
		}
	}
	return {}, 0, false
}

has_event :: proc(h: ^Host, kind: strip.Event_Kind) -> bool {
	for e in h.events {
		if e.kind == kind {
			return true
		}
	}
	return false
}

// standard_setup opens a host, measures 1200 x 524 at origin (10, 20), adds
// `n` half-width panes titled "p0".. and settles.
standard_setup :: proc(h: ^Host, n: int, cfg: Maybe(ctl.Config) = nil, allocator := context.allocator) -> bool {
	if host_open(h, default_limits(), cfg.? or_else ctl.default_config(), allocator) != .Ok {
		return false
	}
	if r := absorb(h, ctl.measure(&h.c, gest.Pos{10, 20}, 1200, 524, nil)); r.status != .Ok {
		return false
	}
	titles := [8]string{"p0", "p1", "p2", "p3", "p4", "p5", "p6", "p7"}
	for i in 0 ..< n {
		if r := add(h, titles[i]); r.status != .Ok {
			return false
		}
	}
	return settle(h)
}
