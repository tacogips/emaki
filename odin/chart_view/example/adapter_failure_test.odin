#+build darwin
package main

// R3-M1: adapter error propagation. Windowless.

import "base:runtime"
import "core:testing"
import cv ".."
import ci "../interaction"
import window "../../../vendor/gekko/window"

// A countdown allocator: the n-th allocation after arming fails.
@(private = "file")
Countdown :: struct {
	inner: runtime.Allocator,
	left:  int,
	armed: bool,
	hit:   bool,
}

@(private = "file")
countdown_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	f := (^Countdown)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.armed {
			f.left -= 1
			if f.left <= 0 {
				f.armed = false
				f.hit = true
				return nil, .Out_Of_Memory
			}
		}
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private = "file")
ptr_at :: proc(a: ^Adapter, kind: window.Pointer_Kind, x, y: f64) -> Outcome {
	return adapter_pointer(a, window.Pointer{kind = kind, x = x, y = y, click_count = 1})
}

// A move records hover but leaves the scene dirty. The next pointer event
// prepares that scene before hit testing. Arm between the two operations to
// exercise the first tooltip allocation without warming any tooltip buffers.
@(test)
test_pointer_failure_propagates :: proc(t: ^testing.T) {
	for kind in ([]window.Pointer_Kind{.Move, .Enter, .Leave}) {
		failed_seen := 0
		for k in 1 ..= 24 {
			cd := Countdown {
				inner = context.allocator,
			}
			a: Adapter
			c: ci.Chart
			d: Dataset
			if !testing.expect(t, fixture(&a, &c, &d, 1, runtime.Allocator{procedure = countdown_proc, data = &cd})) {
				return
			}
			sc, _ := ci.chart_scene(&c)
			x1, y1 := f64(sc.plot.x) + f64(sc.plot.width) * 0.5, f64(sc.plot.y) + f64(sc.plot.height) * 0.5
			first := ptr_at(&a, .Move, x1, f64(sc.plot.y) + f64(sc.plot.height) * 0.9)
			_, hovered := ci.chart_hover(&c)
			testing.expect(t, !first.failed && hovered)
			a.hot, a.press = .Append, .Append
			errors0 := a.errors
			cd.left, cd.armed, cd.hit = k, true, false
			r := a.controls[int(Control.Append)-1]
			if kind == .Move {
				x1, y1 = f64(r.x+r.width/2), f64(r.y+r.height/2)
			}
			out := ptr_at(&a, kind, x1, y1)
			cd.armed = false
			testing.expect_value(t, out.failed, a.errors > errors0)
			if out.failed {
				failed_seen += 1
				testing.expect(t, cd.hit, "a reported failure came from the injected allocation")
				testing.expect(t, a.last_status != .Ok)
				if kind == .Leave {
					testing.expect(t, a.hot == .None && a.press == .None)
				}
				_, st := ci.chart_scene(&c)
				testing.expect_value(t, st, ci.Status.Ok)
			}
			ci.chart_destroy(&c)
		}
		testing.expectf(t, failed_seen > 0, "no injected failure reached %v", kind)
	}
}

@(test)
test_leave_releases_controls :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	r := a.controls[int(Control.Append) - 1]
	x, y := f64(r.x + r.width / 2), f64(r.y + r.height / 2)
	_ = ptr_at(&a, .Move, x, y)
	_ = ptr_at(&a, .Down, x, y)
	testing.expect_value(t, a.press, Control.Append)
	out := ptr_at(&a, .Leave, x, y)
	testing.expect(t, !out.failed)
	testing.expect_value(t, a.hot, Control.None)
	testing.expect_value(t, a.press, Control.None)
}

@(test)
leave_during_measure_retry :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	if !testing.expect(t, fixture(&a, &c, &d, 1)) {return}
	defer ci.chart_destroy(&c)
	_, st := ci.chart_scene(&c)
	testing.expect_value(t, st, ci.Status.Ok)
	// Inject the latch after layout, without invoking a native text rasterizer.
	p: cv.Painter
	p.measure.failed = true
	a.painter = &p
	defer cv.painter_detach(&c)
	a.hot, a.press = .Append, .Append
	out := ptr_at(&a, .Leave, 0, 0)
	testing.expect(t, out.redraw && !out.failed)
	testing.expect(t, a.measure_failures == 1 && !cv.painter_measure_failed(&p))
	testing.expect(t, a.hot == .None && a.press == .None)
}
