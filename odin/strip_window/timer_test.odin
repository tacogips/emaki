#+test
#+build darwin
package emaki_strip_window

import "core:testing"
import "core:mem"
import "core:thread"
import NS "core:sys/darwin/Foundation"
import window "../../vendor/gekko/window"

// The test runner of this package is not inline, so this is not the main thread.
@(test)
service_timer_refused_off_the_main_thread :: proc(t: ^testing.T) {
	app, app_err := new(App)
	if !testing.expect(t, app_err == nil && app != nil, "setup: app allocation") {return}
	defer free(app)
	testing.expect(t, !timer_start(app))
	testing.expect(t, app.timer == {})
}

Refused_Run :: struct {
	track:    mem.Tracking_Allocator,
	off:      bool,
	status:   int,
	verdicts: int,
	leaked:   bool,
	failure:  window.Failure,
}

// A refused run acquired no timer, so it judges and disposes of its App.
@(test)
run_refused_off_the_main_thread_releases_the_app :: proc(t: ^testing.T) {
	r := Refused_Run{}
	mem.tracking_allocator_init(&r.track, context.allocator)
	defer mem.tracking_allocator_destroy(&r.track)
	// lifetime: the worker borrows `r` and is joined below.
	worker := thread.create_and_start_with_poly_data(&r, proc(r: ^Refused_Run) {
		context.allocator = mem.tracking_allocator(&r.track)
		r.off = !bool(NS.Thread.isMainThreadStatic())
		if !r.off {return}
		r.status = run({
			title = "refused", width = 640, height = 480, host = host_default_config(), smoke = true, user = r,
			verdict = proc(app: ^App, user: rawptr, result: window.Result) -> bool {
				r := (^Refused_Run)(user)
				r.verdicts += 1
				r.leaked = app.leaked
				r.failure = result.failure
				return true
			},
		})
	})
	if !testing.expect(t, worker != nil) {return}
	thread.destroy(worker)
	testing.expect(t, r.off)
	testing.expect_value(t, r.status, 1)
	testing.expect_value(t, r.verdicts, 1)
	testing.expect(t, !r.leaked)
	testing.expect_value(t, r.failure, window.Failure.Not_Main_Thread)
	testing.expect_value(t, len(r.track.allocation_map), 0)
	testing.expect_value(t, len(r.track.bad_free_array), 0)
}
