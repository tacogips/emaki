#+test
#+build darwin
package main

// Rich submission as an importing consumer sees it: public Config, attach and
// strip key delivery.

import "core:testing"
import gtext "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"
import strip "emaki:strip"
import sw "emaki:strip_window"
import host "emaki:workspace_host"

@(private = "file")
Recorder :: struct {
	code, rich: int,
	user:       rawptr,
	index:      int,
	key:        u64,
}

@(private = "file")
on_code :: proc(user: rawptr, index: int, key: u64) {
	(^Recorder)(user).code += 1
}

@(private = "file")
on_rich :: proc(user: rawptr, index: int, key: u64) {
	r := (^Recorder)(user)
	r.rich += 1
	r.user, r.index, r.key = user, index, key
}

@(private = "file")
stub_text :: proc(_: rawptr, _: string, _: f64, _: [4]f32, _: [2]f64) -> (sw.Text_Made, bool) {
	return {sprite = {ready = true}, bytes = 64, ascent = 10, descent = 3, advance = 7}, true
}

@(private = "file")
stub_drop :: proc(_: rawptr, _: ^gtext.Sprite) {}

@(test)
rich_submission_reaches_consumer :: proc(t: ^testing.T) {
	rec: Recorder
	specs := [2]host.Pane_Spec{
		{kind = .Code, title = "Code", width = strip.proportion(1, 2), code_text = "code"},
		{kind = .Rich, title = "Rich", width = strip.proportion(1, 2), rich_text = "rich"},
	}
	cfg := host.Config{
		observer = {user = &rec, submitted = on_code, rich_submitted = on_rich},
		requested_title = "Rich",
	}
	ws: host.Workspace
	app: sw.App
	if !testing.expect_value(t, host.init(&ws, cfg, specs[:]), host.Error.None) {return}
	defer testing.expect_value(t, host.destroy(&ws), host.Error.None)
	h := &app.host
	env := sw.Env{text = {make = stub_text, destroy = stub_drop}}
	if !testing.expect_value(t, sw.host_init(h, env, host.strip_config()), sw.Host_Status.Ok) {return}
	defer {
		sw.host_close(h)
		testing.expect(t, sw.host_destroy(h))
		ws.attached, ws.app = false, nil
	}
	m := win.Metrics{width = 960, height = 600, scale = 1, pixel_w = 960, pixel_h = 600, revision = 1}
	sw.host_resize(h, sw.metrics_in(m), 0)
	if !testing.expect_value(t, host.attach(&ws, &app, 0), host.Error.None) {return}
	for i in 0 ..< ws.nboxes {h.recs[i].ops.draw = nil}
	sw.host_focus(h, true, 0)

	// One frame through the public lifecycle places the panes.
	if !testing.expect(t, host.workspace_metrics(&ws, m)) {return}
	if !testing.expect(t, host.frame_begin(&ws, nil, nil, nil, nil, {}, m, -1, 1)) {return}
	attempt, idx := sw.host_begin_attempt(h, 0, 1, sw.metrics_in(m))
	if !testing.expect(t, attempt == .Go) {return}
	testing.expect(t, sw.host_encoded(h, idx))
	sw.host_end_attempt(h, 0)
	sw.host_reconcile(h, 1)
	if h.lc.slots[idx].state == .Submitted {_ = sw.host_complete(h, idx, h.lc.slots[idx].inc, true)}
	host.frame_end(&ws)

	rows: [host.MAX_PANES]host.Observation
	if !testing.expect_value(t, host.observe(&ws, rows[:]), 2) {return}
	testing.expect(t, sw.host_key(h, {code = 36, mods = {.Command}}, 2))
	testing.expect_value(t, rec.rich, 1)
	testing.expect_value(t, rec.code, 0)
	testing.expect(t, rec.user == rawptr(&rec))
	testing.expect_value(t, rec.index, 1)
	testing.expect_value(t, rec.key, rows[1].key)
	testing.expect(t, !ws.failed)
}
