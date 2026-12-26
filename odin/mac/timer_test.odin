#+test
package main

import "base:intrinsics"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import window "../../vendor/gekko/window"
import "core:mem"
import "core:os"
import "core:thread"
import "core:strings"

// The service timer of a Host on the main run loop, without a native window (the test
// runner is inline, so this is the main thread).
@(test)
service_timer_parks_in_its_tick_and_restarts :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	h, h_err := new(Host)
	if !testing.expect(t, h_err == nil && h != nil, "setup: host allocation") {return}
	defer free(h)
	w: window.Window
	h.ctx, h.win = context, &w
	if !testing.expect(t, timer_start(h)) {return}
	armed := h.timer
	testing.expect(t, timer_start(h) && h.timer == armed, "a repeated start installs no second timer")
	loop := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSRunLoop")), "mainRunLoop")
	intrinsics.objc_send(nil, loop, "runUntilDate:", NS.Date_dateWithTimeIntervalSinceNow(NS.TimeInterval(TICK_INTERVAL * 4)))
	// Nothing pending: the tick invalidated, and the owner waits for a release outside it.
	testing.expect(t, !window.timer_active(&h.timer) && h.timer != {})
	testing.expect(t, timer_start(h) && window.timer_active(&h.timer), "restart releases the old timer first")
	for _ in 0 ..< 2 {
		window.timer_invalidate(&h.timer)
		testing.expect_value(t, window.timer_release(&h.timer), window.Timer_Error.None)
	}
	testing.expect(t, h.timer == {})
}

Refused_Load :: struct {
	track:  mem.Tracking_Allocator,
	path:   string,
	off:    bool,
	status: int,
}

// A load refused off the main thread acquired no timer, so the Host is freed.
@(test)
load_refused_off_the_main_thread_frees_the_host :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "emaki-refused-*", context.allocator)
	if !testing.expect(t, derr == nil) {return}
	defer delete(dir)
	defer os.remove(dir)
	path, path_err := strings.concatenate({dir, "/missing.txt"})
	if !testing.expect(t, path_err == nil, "setup: missing file path") {return}
	defer delete(path)
	r := Refused_Load{path = path}
	mem.tracking_allocator_init(&r.track, context.allocator)
	defer mem.tracking_allocator_destroy(&r.track)
	// lifetime: the worker borrows `r` and `path` and is joined below.
	worker := thread.create_and_start_with_poly_data(&r, proc(r: ^Refused_Load) {
		context.allocator = mem.tracking_allocator(&r.track)
		r.off = !bool(NS.Thread.isMainThreadStatic())
		if !r.off {return}
		args := [?]string{"emaki", r.path}
		r.status = run_app(args[:])
	})
	if !testing.expect(t, worker != nil) {return}
	thread.destroy(worker)
	testing.expect(t, r.off)
	testing.expect_value(t, r.status, 1)
	testing.expect_value(t, len(r.track.allocation_map), 0)
	testing.expect_value(t, len(r.track.bad_free_array), 0)
}
