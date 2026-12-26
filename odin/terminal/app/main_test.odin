#+build darwin
#+test
package main

import "base:runtime"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"
import "../../../vendor/gekko/window"

@(private = "file")
Calls :: struct {starts, stops, runs, live_at_run, cancelled: int}

@(private = "file", thread_local)
calls: Calls

@(private = "file")
refused_start :: proc() -> ^thread.Thread {
	calls.starts += 1
	return nil
}

@(private = "file")
counted_start :: proc() -> ^thread.Thread {
	calls.starts += 1
	return start_watchdog()
}

@(private = "file")
counted_stop :: proc(wd: ^thread.Thread) {
	calls.stops += 1
	stop_watchdog(wd)
	calls.cancelled += int(sync.atomic_load(&watchdog_cancel))
}

@(private = "file")
recorded_run :: proc(_: window.Config, _: window.Hooks, _: rawptr) -> window.Result {
	calls.runs += 1
	calls.live_at_run += int(sync.atomic_load(&watchdog_cancel) == 0)
	return {}
}

@(private = "file")
open_smoke_host :: proc(t: ^testing.T, h: ^Host, allocator: runtime.Allocator) -> bool {
	if !testing.expect(t, host_init(h, .Smoke, SMOKE_CWD, SMOKE_HOME, 1, allocator), "setup: session") {return false}
	host_use_fake(h, smoke_respond)
	return true
}

@(test)
smoke_window_needs_its_watchdog :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)
	h, err := new(Host)
	if !testing.expect(t, err == nil && h != nil, "setup: host allocation") {return}
	defer free(h)

	calls = {}
	if !open_smoke_host(t, h, a) {return}
	_, ran := run_window(h, true, {refused_start, counted_stop}, recorded_run)
	testing.expectf(t, !ran && calls == {starts = 1}, "ran %v, %v", ran, calls)
	testing.expect(t, h.up == {} && g_host == nil, "a refusal unwinds the host")
	testing.expect_value(t, len(track.allocation_map), 0)
	if ran {host_teardown(h)}

	calls = {}
	if !open_smoke_host(t, h, a) {return}
	_, ran = run_window(h, true, {counted_start, counted_stop}, recorded_run)
	testing.expectf(t, ran && calls == {1, 1, 1, 1, 1}, "ran %v, %v", ran, calls)
	testing.expect(t, host_teardown(h))

	calls = {}
	if !open_smoke_host(t, h, a) {return}
	_, ran = run_window(h, false, {refused_start, counted_stop}, recorded_run)
	testing.expectf(t, ran && calls.starts == 0 && calls.stops == 0 && calls.runs == 1, "interactive: ran %v, %v", ran, calls)
	testing.expect(t, host_teardown(h))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// Synthetic paths only. The views are borrowed: no storage is needed, so a refusing
// allocator cannot change them, and host_init keeps its own copies.
@(test)
start_directories_are_borrowed_and_checked :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	Want :: struct {cwd_raw, home_raw: cstring, cwd, home: string}
	cases := [?]Want{
		{"/synthetic/work", "/synthetic/home", "/synthetic/work", "/synthetic/home"},
		{"relative", "also/relative", "/", ""},
		{"/bad\xff", "/bad\xff", "/", ""},
		{"", "", "/", ""},
		{nil, nil, "/", ""}, // a refused getcwd and no HOME
	}
	h, herr := new(Host)
	if !testing.expect(t, herr == nil && h != nil, "setup: host allocation") {return}
	defer free(h)
	for c in cases {
		cwd, home: string
		{
			context.allocator = runtime.nil_allocator()
			cwd, home = start_dirs(c.cwd_raw, c.home_raw)
		}
		testing.expectf(t, cwd == c.cwd && home == c.home, "%v: %q %q", c.cwd_raw, cwd, home)

		testing.expect(t, !host_init(h, .Smoke, cwd, home, 1, runtime.nil_allocator()), "a refused session fails")
		testing.expect(t, h.up == {})
		buf: [64]u8
		if c.cwd_raw != nil {copy(buf[:], string(c.cwd_raw))}
		cwd, home = start_dirs(cstring(raw_data(buf[:])) if c.cwd_raw != nil else nil, c.home_raw)
		if !testing.expect(t, host_init(h, .Smoke, cwd, home, 1, mem.tracking_allocator(&track))) {return}
		mem.zero_slice(buf[:]) // the session owns its copies
		testing.expectf(t, h.sess.cwd == c.cwd && h.sess.home == c.home, "%v: session %q %q", c.cwd_raw, h.sess.cwd, h.sess.home)
		testing.expect(t, host_teardown(h))
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
}
