#+build darwin
#+test
package rich_editor

import "core:math"
import "core:testing"
import gm "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import window "../../vendor/gekko/window"
import rc "../rich_commands"

@(test)
reading_areas_tile :: proc(t: ^testing.T) {
	insets := Reading_Insets{top = 40, left = 260}
	a := reading_areas({1000,800}, insets)
	testing.expect_value(t, a.body, gm.Rect{260,40,740,760})
	testing.expect_value(t, a.left, gm.Rect{0,40,260,760})
	run := Reading_Run{o = {insets = proc(_: rawptr, _: [2]f64) -> Reading_Insets {return {top = 40, left = 260}}}}
	m := test_metrics(1, 1000, 800)
	v := reading_options_viewport(&run, m, true)
	testing.expect_value(t, v.bounds, gm.Rect{292,72,676,696})
	testing.expect(t, v.clip == v.bounds && v.metrics == m && !v.focused)
	a = reading_areas({300,200}, {top = 70, left = 260, right = 90, bottom = 25})
	testing.expect_value(t, a.left, gm.Rect{0,70,140,120})
	testing.expect_value(t, a.right.width, f64(0))
	testing.expect_value(t, a.bottom, gm.Rect{0,190,300,10})
	testing.expect_value(t, reading_areas({300,200}, {left = math.nan_f64(), top = -1}).body, gm.Rect{0,0,300,200})
}

@(test)
reading_edge_table :: proc(t: ^testing.T) {
	cases := [?]struct {before, delta, limit: f64, target: f32, edge: Reading_Edge, points: f64}{
		{90,-30,100,100,.End,20},
		{10,25,100,0,.Start,15},
		{100,-28,100,100,.End,28},
		{90,-10,100,100,.End,0},
		{0,12,0,0,.Start,12},
		{0,-12,0,0,.End,12},
	}
	for c in cases {
		target, push, over, err := reading_scroll_target(c.before,c.delta,c.limit,{dy = c.delta})
		testing.expect(t, err == .None && target == c.target)
		testing.expect(t, over == (c.points > 0), "strict edge crossing")
		if over && c.points > 0 {
			testing.expect(t, push.edge == c.edge && push.points == c.points && push.event.dy == c.delta)
		}
	}
}

@(test)
reading_one_turn_per_gesture :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "Fits", 1, false) {return}
	defer fixture_destroy(t, &f)
	calls := 0
	// lifetime: the fixture and counter survive all synchronous hook calls.
	run := Reading_Run{o = {user = &calls, edge = proc(user: rawptr, _: ^Panel, _: Reading_Push) -> (bool, Error) {
		(^int)(user)^ += 1
		return true, .None
	}}}
	h := Host{panel = &f.p, reading = &run}
	ev := window.Scroll{x = 20, y = 30, dy = -30, precise = true, phase = 1}
	testing.expect_value(t, reading_route_scroll(&h, ev), Error.None)
	ev.phase, ev.momentum_phase = 0, 4
	for _ in 0 ..< 3 {testing.expect_value(t, reading_route_scroll(&h, ev), Error.None)}
	if !testing.expect(t, calls == 1, "momentum cannot turn again") {return}
	ev.phase, ev.momentum_phase = 1, 0
	testing.expect_value(t, reading_route_scroll(&h, ev), Error.None)
	testing.expect_value(t, calls, 2)
	ev.phase = 0
	for _ in 0 ..< 2 {testing.expect_value(t, reading_route_scroll(&h, ev), Error.None)}
	testing.expect_value(t, calls, 4)
}

@(private)
reading_replace_test :: proc(user: rawptr, p: ^Panel, key: Reading_Key) -> Error {
	if key != .Next || user == nil {return .Invalid}
	(^f32)(user)^ = p.scroll_y
	return replace_reading(p, "Replacement", nil)
}

@(test)
reading_start_offset_once :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "1\n2\n3\n4\n5\n6\n7\n8\n9\n10", 1, false) {return}
	defer fixture_destroy(t, &f)
	saved: f32
	// lifetime: run borrows the fixture and output observation until this test ends.
	run := Reading_Run{start = 30, o = {user = &saved, handler = reading_replace_test}}
	h := Host{panel = &f.p, reading = &run, client = {user = &run}, read_key = reading_options_key, have_metrics = true}
	testing.expect_value(t, reading_place(&h), Error.None)
	testing.expect(t, run.placed && f.p.scroll_y == 30)
	testing.expect(t, reading_route_key(&h, {key_code = 124}, ""))
	testing.expect(t, !h.failed && saved == 30)
	testing.expect_value(t, reading_place(&h), Error.None)
	testing.expect(t, panel_text(&f) == "Replacement" && f.p.scroll_y == 0)

	fake: window.Fake
	window.fake_init(&fake)
	defer window.fake_destroy(&fake)
	fake.preflight_fail = .Bad_Config
	exit := run_reader_with(&f.p, "Reader", {handler = reading_replace_test, start_y = 30, backend = &fake.b})
	testing.expect(t, !exit.ok && exit.safe && exit.scroll_y == 30)

	run.spent, run.placed, h.have_metrics = false, false, false
	testing.expect_value(t, reading_place(&h), Error.None)
	testing.expect(t, reading_route_key(&h, {key_code = 124}, ""))
	h.have_metrics = true
	testing.expect_value(t, reading_place(&h), Error.None)
	testing.expect(t, run.spent && !run.placed && f.p.scroll_y == 0)

	// The public path uses Gekko's fake native events and a real renderer for
	// painter initialization. No frame or native window is created.
	gpu: gt.Fixture
	if !testing.expect_value(t, gt.init(&gpu), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.destroy(&gpu), gt.Status.Ok)
	testing.expect_value(t, replace_reading(&f.p, "1\n2\n3\n4\n5\n6\n7\n8\n9\n10", nil), Error.None)
	fake.preflight_fail = .None
	fake.metrics = test_metrics(1, 400, 120)
	// lifetime: fake borrows the renderer fixture through run_reader_with.
	fake.user = &gpu
	fake.b.renderer = proc(b: ^window.Backend, _: ^window.Window) -> ^gm.Renderer {
		return gt.renderer((^gt.Fixture)(window.fake_of(b).user))
	}
	fake.loop_script = proc(w: ^window.Window, _: ^window.Fake) {
		window.window_deliver_focus(w, true)
		window.window_deliver_key(w, {key_code = 124})
		window.request_close(w)
	}
	saved = -1
	exit = run_reader_with(&f.p, "Reader", {user = &saved, handler = reading_replace_test, start_y = 30, backend = &fake.b})
	testing.expect(t, exit.ok && exit.safe && exit.err == .None && exit.scroll_y == 0 && saved == 30)
}

@(private)
Reading_Recorder :: struct {
	count: [Reading_Action]int,
	sel: Reading_Selection,
	key_ok, focused: bool,
}

@(private)
reading_record :: proc(user: rawptr, p: ^Panel, action: Reading_Action, key: string, sel: Reading_Selection) -> Error {
	rec := (^Reading_Recorder)(user)
	rec.count[action] += 1
	rec.sel = sel
	rec.key_ok = key == "h" if action == .Key else key == ""
	rec.focused |= p.focused
	return .None
}

@(test)
reading_select_copy_act :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "第一章", 1, false) {return}
	defer fixture_destroy(t, &f)
	clip := Memory_Clip{write_ok = true}
	defer delete(clip.written)
	rec: Reading_Recorder
	// lifetime: all observed selection text is used before the fixture is destroyed.
	run := Reading_Run{o = {user = &rec, select = true, action = reading_record, clipboard = mem_clipboard(&clip)}}
	h := Host{panel = &f.p, reading = &run}
	span, visible := bounds_for_range(&f.p, {0,3})
	if !testing.expect(t, visible) {return}
	y := f64(span.y + span.h/2)
	testing.expect_value(t, reading_route_pointer(&h, {kind = .Down, x = f64(span.x), y = y}), Error.None)
	testing.expect_value(t, reading_route_pointer(&h, {kind = .Drag, x = PANEL_X+350, y = y}), Error.None)
	testing.expect_value(t, reading_route_pointer(&h, {kind = .Up}), Error.None)
	testing.expect(t, rec.count[.Released] == 1 && rec.sel.text == "第一章" && rec.sel.from == 0 && rec.sel.to == 9)
	testing.expect(t, rec.sel.units == rc.UTF16_Range{0,3} && rec.sel.visible)
	testing.expect(t, reading_route_key(&h, {key_code = 8, modifiers = {.Command}}, "c"))
	testing.expect(t, clip.written == "第一章" && rec.count[.Copied] == 1)
	clip.write_ok = false
	testing.expect(t, reading_route_key(&h, {key_code = 8, modifiers = {.Command}}, "c"))
	testing.expect(t, rec.count[.Copy_Refused] == 1 && clip.writes == 2)
	testing.expect(t, reading_route_key(&h, {key_code = 4, modifiers = {.Shift}}, "H"))
	testing.expect(t, rec.count[.Key] == 1 && rec.key_ok && !rec.focused)
	testing.expect_value(t, reading_clear_selection(&f.p), Error.None)
	_, selected := reading_selection(&f.p)
	testing.expect(t, !selected)
}

@(test)
reading_replace_ends_drag :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "First", 1, false) {return}
	defer fixture_destroy(t, &f)
	saved: f32
	// lifetime: both the run and panel remain live for the synchronous test routes.
	run := Reading_Run{o = {user = &saved, handler = reading_replace_test, select = true}}
	h := Host{panel = &f.p, reading = &run, read_key = reading_options_key, client = {user = &run}}
	span, ok := bounds_for_range(&f.p, {0,1})
	if !testing.expect(t, ok) {return}
	y := f64(span.y + span.h/2)
	testing.expect_value(t, reading_route_pointer(&h, {kind = .Down, x = f64(span.x), y = y}), Error.None)
	testing.expect(t, f.p.dragging)
	testing.expect(t, reading_route_key(&h, {key_code = 124}, ""))
	testing.expect(t, !h.failed && panel_text(&f) == "Replacement" && !f.p.dragging)
	testing.expect_value(t, reading_route_pointer(&h, {kind = .Drag, x = 80, y = y}), Error.None)
	_, selected := reading_selection(&f.p)
	testing.expect(t, !selected)
}

@(test)
reading_refuses_bad_options :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "Reader", 1, false) {return}
	defer fixture_destroy(t, &f)
	fake: window.Fake
	window.fake_init(&fake)
	defer window.fake_destroy(&fake)
	for o in ([?]Reading_Options{{backend = &fake.b}, {backend = &fake.b, handler = reading_replace_test, chrome = {user = &fake}}}) {
		exit := run_reader_with(&f.p, "Reader", o)
		testing.expect(t, exit.err == .Invalid && exit.safe && !exit.ok)
	}
	testing.expect(t, len(fake.ledger) == 0 && f.p.adapters == 0)
}
