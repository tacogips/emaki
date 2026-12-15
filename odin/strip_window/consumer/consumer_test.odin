#+build darwin
#+test
package emaki_strip_window_consumer

// External-consumer test: a separate package that uses only the exported surface of
// emaki_strip_window (no access to package-private helpers or test support). It registers
// heterogeneous typed panes, drives a real draw attempt through the lifecycle (begin, encoded,
// end, reconcile, complete), routes pointer and key input, observes ordered strip events,
// closes a pane and tears down, checking the exactly-once destroy contract. No window and no
// device are created: the text backend is a counting fake.

import "core:testing"
import sw ".."
import strip "../../strip"
import gtext "../../../vendor/gekko/text"

Child :: struct {
	id:        sw.Pane_Id,
	has_draw:  bool,
	draws:     int,
	layouts:   int,
	downs:     int,
	keys:      int,
	texts:     int,
	gains:     int,
	blurs:     int,
	tiers:     int,
	destroyed: int,
}

World :: struct {
	children: [4]Child,
	events:   [dynamic]strip.Event,
	made:     int,
	freed:    int,
	closes:   int,
}

observe :: proc(user: rawptr, e: strip.Event) {
	w := (^World)(user)
	_, _ = append(&w.events, e)
}

request_close :: proc(user: rawptr) {
	(^World)(user).closes += 1
}

text_make :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: sw.Text_Made, ok: bool) {
	(^World)(user).made += 1
	return sw.Text_Made{sprite = gtext.Sprite{ready = true}, bytes = 64, ascent = 10, descent = 3, advance = 7}, true
}

text_free :: proc(user: rawptr, sprite: ^gtext.Sprite) {
	(^World)(user).freed += 1
}

visibility :: proc(id: sw.Pane_Id, user: rawptr, tier: sw.Tier) {
	(^Child)(user).tiers += 1
}

layout :: proc(id: sw.Pane_Id, user: rawptr, p: sw.Placement) {
	(^Child)(user).layouts += 1
}

draw :: proc(id: sw.Pane_Id, user: rawptr, p: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	ch := (^Child)(user)
	ch.draws += 1
	if !sw.canvas_fill(c, p.bounds, [4]f32{0.2, 0.3, 0.4, 1}) {
		return .Failed
	}
	return .Ok
}

focus :: proc(id: sw.Pane_Id, user: rawptr, active: bool) {
	ch := (^Child)(user)
	if active {
		ch.gains += 1
	} else {
		ch.blurs += 1
	}
}

event :: proc(id: sw.Pane_Id, user: rawptr, e: sw.Event) -> sw.Reply {
	ch := (^Child)(user)
	switch ev in e {
	case sw.Pointer_Event:
		if ev.phase == .Down {
			ch.downs += 1
		}
	case sw.Key_Event:
		ch.keys += 1
	case sw.Text_Event:
		ch.texts += 1
	case sw.Wheel_Event:
	case sw.Cancel_Event:
	}
	return sw.Reply{handled = true}
}

destroy :: proc(id: sw.Pane_Id, user: rawptr) {
	(^Child)(user).destroyed += 1
}

// Every capability present for index 0 and 1; index 2 has only draw and destroy (a
// heterogeneous pane with absent callbacks), index 3 nothing but destroy.
ops_for :: proc(i: int) -> sw.Pane_Ops {
	switch i {
	case 0, 1:
		return sw.Pane_Ops{visibility = visibility, layout = layout, draw = draw, focus = focus, event = event, destroy = destroy}
	case 2:
		return sw.Pane_Ops{draw = draw, destroy = destroy}
	}
	return sw.Pane_Ops{destroy = destroy}
}

make_host :: proc(t: ^testing.T, w: ^World, panes: int) -> ^sw.Host {
	env := sw.Env {
		user = w,
		close = request_close,
		observe = observe,
		text = sw.Text_Backend{user = w, make = text_make, destroy = text_free},
	}
	h := new(sw.Host)
	cfg := sw.host_default_config()
	if panes > 0 {
		cfg.limits.panes = panes
	}
	if !testing.expect_value(t, sw.host_init(h, env, cfg), sw.Host_Status.Ok) {
		free(h)
		return nil
	}
	return h
}

add :: proc(t: ^testing.T, h: ^sw.Host, w: ^World, i: int) -> sw.Host_Status {
	id, st := sw.host_add_pane(
		h,
		sw.Registration{kind = .Custom, title = "コンシューマ", width = strip.proportion(1, 3), user = &w.children[i], ops = ops_for(i)},
		0,
	)
	if st == .Ok {
		w.children[i].id = id
	}
	return st
}

METRICS :: sw.Metrics_In {
	width    = 960,
	height   = 600,
	scale    = 1,
	pixel_w  = 960,
	pixel_h  = 600,
	revision = 1,
}

// One full attempt through the public lifecycle: begin, encoded, end, reconcile, complete.
frame :: proc(t: ^testing.T, h: ^sw.Host, now: u64, seq: u32) {
	att, idx := sw.host_begin_attempt(h, now, seq, METRICS)
	if !testing.expect_value(t, att, sw.Attempt.Go) {
		return
	}
	testing.expect(t, sw.host_encoded(h, idx))
	sw.host_end_attempt(h, now)
	sw.host_reconcile(h, seq)
	_ = sw.host_complete(h, idx, h.lc.slots[idx].inc, true)
}

@(test)
public_api_drives_a_host_end_to_end :: proc(t: ^testing.T) {
	w := new(World)
	w.events = make([dynamic]strip.Event)
	defer {
		delete(w.events)
		free(w)
	}
	h := make_host(t, w, 0)
	if h == nil {
		return
	}
	defer free(h)
	sw.host_resize(h, METRICS, 0)
	for i in 0 ..< 4 {
		testing.expect_value(t, add(t, h, w, i), sw.Host_Status.Ok)
	}
	testing.expect_value(t, w.children[0].id, sw.Pane_Id(0)) // zero is a stable ID
	testing.expect_value(t, sw.host_live_count(h), 4)
	sw.host_focus(h, true, 0)
	testing.expect_value(t, sw.host_command(h, strip.cmd_focus_column(0), 0), sw.Host_Status.Ok)
	frame(t, h, 0, 1)
	testing.expect(t, w.children[0].draws >= 1 && w.children[1].draws >= 1 && w.children[2].draws >= 1, "visible panes draw")
	testing.expect(t, w.children[0].layouts >= 1, "the layout callback ran")
	testing.expect(t, w.children[0].tiers >= 1, "the visibility callback ran")
	testing.expect_value(t, w.children[0].gains, 1) // the window activation focused the first child
	testing.expect(t, len(w.events) > 0, "strip events were observed in order")
	// Keys and committed text reach the focused child only.
	testing.expect(t, sw.host_key(h, sw.Key_In{code = 0, text = "a"}, 10))
	testing.expect_value(t, w.children[0].keys, 1)
	testing.expect_value(t, w.children[1].keys, 0)
	// A click in the second column activates and dispatches to it, then ends its sequence.
	_ = sw.host_pointer(h, sw.Pointer_In{phase = .Down, button = .Left, pos = {400, 100}, click_count = 1, token = 1}, 20)
	_ = sw.host_pointer(h, sw.Pointer_In{phase = .Up, button = .Left, pos = {400, 100}}, 21)
	testing.expect_value(t, w.children[1].downs, 1)
	testing.expect_value(t, w.children[0].blurs, 1)
	testing.expect_value(t, w.children[1].gains, 1)
	// Closing a pane destroys it exactly once; the others are untouched.
	testing.expect_value(t, sw.host_close_pane(h, w.children[3].id, 30), sw.Host_Status.Ok)
	testing.expect_value(t, w.children[3].destroyed, 1)
	testing.expect_value(t, sw.host_live_count(h), 3)
	// Teardown destroys the rest once each and releases every text sprite.
	testing.expect(t, sw.host_destroy(h))
	for i in 0 ..< 4 {
		testing.expect_value(t, w.children[i].destroyed, 1)
	}
	testing.expect_value(t, w.made, w.freed)
	// A destroyed host refuses everything.
	testing.expect_value(t, sw.host_command(h, strip.cmd_focus_column(0), 40), sw.Host_Status.Closed)
}

@(test)
rejected_registration_stays_with_the_caller :: proc(t: ^testing.T) {
	w := new(World)
	w.events = make([dynamic]strip.Event)
	defer {
		delete(w.events)
		free(w)
	}
	h := make_host(t, w, 2)
	if h == nil {
		return
	}
	defer free(h)
	testing.expect_value(t, add(t, h, w, 0), sw.Host_Status.Ok)
	testing.expect_value(t, add(t, h, w, 1), sw.Host_Status.Ok)
	testing.expect_value(t, add(t, h, w, 2), sw.Host_Status.Capacity)
	testing.expect_value(t, w.children[2].destroyed, 0) // never destroyed by the host
	testing.expect_value(t, sw.host_live_count(h), 2)
	testing.expect(t, sw.host_destroy(h))
	testing.expect_value(t, w.children[0].destroyed, 1)
	testing.expect_value(t, w.children[1].destroyed, 1)
	testing.expect_value(t, w.children[2].destroyed, 0)
}

@(test)
close_request_is_orderly_and_final :: proc(t: ^testing.T) {
	w := new(World)
	w.events = make([dynamic]strip.Event)
	defer {
		delete(w.events)
		free(w)
	}
	h := make_host(t, w, 0)
	if h == nil {
		return
	}
	defer free(h)
	sw.host_resize(h, METRICS, 0)
	testing.expect_value(t, add(t, h, w, 0), sw.Host_Status.Ok)
	sw.host_close(h)
	testing.expect_value(t, sw.host_command(h, strip.cmd_focus_column(0), 5), sw.Host_Status.Closed)
	att, _ := sw.host_begin_attempt(h, 6, 1, METRICS)
	testing.expect(t, att != sw.Attempt.Go, "a closing host does not start a frame")
	testing.expect(t, sw.host_destroy(h))
	testing.expect_value(t, w.children[0].destroyed, 1)
}
