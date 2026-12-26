#+build darwin
#+test
package main

import "core:sync"
import "core:testing"
import "core:thread"
import window "../../../../vendor/gekko/window"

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
	if wd == nil {return}
	stop_watchdog(wd)
	calls.cancelled += int(sync.atomic_load(&watchdog_cancel))
}

@(private = "file")
recorded_run :: proc(_: window.Config, _: window.Hooks, _: rawptr) -> window.Result {
	calls.runs += 1
	calls.live_at_run += int(sync.atomic_load(&watchdog_cancel) == 0)
	return {}
}

// Headless: the run callback records the call, so no window is created.
@(test)
smoke_window_needs_its_watchdog :: proc(t: ^testing.T) {
	calls = {}
	_, ran := run_window({refused_start, counted_stop}, recorded_run, nil)
	testing.expectf(t, !ran && calls == {starts = 1}, "ran %v, %v", ran, calls)

	calls = {}
	_, ran = run_window({counted_start, counted_stop}, recorded_run, nil)
	testing.expectf(t, ran && calls == {1, 1, 1, 1, 1}, "ran %v, %v", ran, calls)
}
