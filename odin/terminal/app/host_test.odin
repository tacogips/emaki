#+test
#+build darwin
package main

// Host decision tests. No window, no device, no process: the runner is the Fake_Runner
// and the clipboard is memory. They call the actual host procedures that the native
// callbacks call.

import "core:testing"
import tp "../process"
import tv "../view"
import term ".."
import window "../../../vendor/gekko/window"

respond_ok :: proc(user: rawptr, key: tp.Key, command, cwd, path: string) -> tp.Fake_Response {
	return tp.Fake_Response{stdout = "out\n"}
}

respond_hold :: proc(user: rawptr, key: tp.Key, command, cwd, path: string) -> tp.Fake_Response {
	return tp.Fake_Response{hold = true}
}

@(private = "file")
make_host :: proc(t: ^testing.T, h: ^Host, respond: tp.Fake_Respond) -> bool {
	if !host_init(h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	// The native hook starts this projection before accepting key events.
	if !tv.view_proj_start(&h.view) {
		host_teardown(h)
		testing.fail_now(t, "projection init failed")
	}
	host_use_fake(h, respond)
	host_focus(h, true)
	term.session_insert_text(&h.sess, "echo hi")
	tv_sync(h)
	return true
}

@(private = "file")
tv_sync :: proc(h: ^Host) {
	host_after(h)
}

@(private = "file")
ret :: proc(ts: f64, id: rawptr) -> Key_Input {
	return Key_Input{key_code = window.KEY_RETURN, timestamp = ts, identity = id}
}

@(test)
args_accept_none_or_smoke_only :: proc(t: ^testing.T) {
	testing.expect_value(t, parse_args({}), Args.Interactive)
	testing.expect_value(t, parse_args({"--smoke"}), Args.Smoke)
	testing.expect_value(t, parse_args({"--smoke", "x"}), Args.Invalid)
	testing.expect_value(t, parse_args({"x"}), Args.Invalid)
	testing.expect_value(t, parse_args({"--smoke="}), Args.Invalid)
	testing.expect_value(t, parse_args({""}), Args.Invalid)
}

@(test)
one_fresh_return_dispatches_once :: proc(t: ^testing.T) {
	h: Host
	make_host(t, &h, respond_ok)
	defer host_teardown(&h)
	marker := 0
	st, minted := host_return(&h, ret(10, &marker))
	testing.expect_value(t, st, term.Submit_Status.Dispatched)
	testing.expect(t, minted)
	testing.expect_value(t, h.stats.dispatched, 1)
	testing.expect_value(t, h.fake.starts, 1)
	// the same native event again, and an older one: nothing
	st, minted = host_return(&h, ret(10, &marker))
	testing.expect(t, st != .Dispatched && !minted)
	other := 0
	st, minted = host_return(&h, ret(9, &other))
	testing.expect(t, st != .Dispatched && !minted)
	testing.expect_value(t, h.stats.dispatched, 1)
	testing.expect_value(t, h.stats.deliveries, 1)
}

@(test)
busy_blurred_and_repeat_never_dispatch :: proc(t: ^testing.T) {
	h: Host
	make_host(t, &h, respond_hold)
	defer host_teardown(&h)
	a, b, c := 0, 0, 0
	rep := ret(10, &a)
	rep.is_repeat = true
	_, minted := host_return(&h, rep)
	testing.expect(t, !minted)
	testing.expect_value(t, h.stats.dispatched, 0)
	st, _ := host_return(&h, ret(11, &b))
	testing.expect_value(t, st, term.Submit_Status.Dispatched)
	st, minted = host_return(&h, ret(12, &c)) // phase is Running now
	testing.expect(t, st != .Dispatched && !minted)
	testing.expect_value(t, h.stats.dispatched, 1)
	host_focus(&h, false)
	testing.expect_value(t, h.stats.dispatched, 1)
}

@(test)
unfocused_return_never_dispatches :: proc(t: ^testing.T) {
	h: Host
	make_host(t, &h, respond_ok)
	defer host_teardown(&h)
	host_focus(&h, false)
	id := 0
	st, minted := host_return(&h, ret(10, &id))
	testing.expect(t, st != .Dispatched && !minted)
	testing.expect_value(t, h.fake.starts, 0)
}

@(test)
nothing_runs_at_startup_or_from_teardown :: proc(t: ^testing.T) {
	h: Host
	make_host(t, &h, respond_ok)
	testing.expect_value(t, h.fake.starts, 0)
	testing.expect_value(t, h.stats.dispatched, 0)
	testing.expect(t, host_teardown(&h))
	testing.expect_value(t, card(h.up), 0)
	testing.expect(t, host_teardown(&h)) // idempotent
}
