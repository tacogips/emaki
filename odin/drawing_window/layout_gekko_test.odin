#+test
#+build darwin
package emaki_drawing_window

// Self-contained tests of the Gekko-backed layout_compute: explicit geometry, fit
// thresholds on both sides, the raw size domain, scale independence through host_resize,
// the metrics limits, the public Gekko precision limits at scale 2 and the absence of any
// allocation. Expected values are written out here; no frozen implementation is imported
// (tests/drawing-layout/check.py compares against the hash-checked fixture separately).

import "core:math"
import "core:mem"
import "core:testing"
import layout "../../vendor/gekko/layout"
import window "../../vendor/gekko/window"

@(private = "file")
pred_f64 :: proc "contextless" (x: f64) -> f64 {
	return transmute(f64)(transmute(u64)x - 1)
}

@(private = "file")
succ_f64 :: proc "contextless" (x: f64) -> f64 {
	return transmute(f64)(transmute(u64)x + 1)
}

@(private = "file")
px_of :: proc(v, scale: f64) -> int {
	return max(1, int(math.round(v * scale)))
}

@(test)
test_gekko_default_single_row :: proc(t: ^testing.T) {
	l := layout_compute(1100, 720)
	testing.expect(t, l.valid && l.canvas_valid)
	testing.expect_value(t, l.rows, 1)
	testing.expect_value(t, l.toolbar_h, 76.0)
	testing.expect_value(t, l.status, Box{8, 44, 1084, 24})
	testing.expect_value(t, l.canvas, Box{0, 76, 1100, 644})
	x := 8.0
	for c in Ctl {
		testing.expect_value(t, l.cells[c], Box{x, 8, ctl_cell_width(c), 30})
		testing.expect(t, l.visible[c])
		x += ctl_cell_width(c) + 6
	}
}

@(test)
test_gekko_narrow_four_rows :: proc(t: ^testing.T) {
	l := layout_compute(360, 240)
	testing.expect(t, l.valid && l.canvas_valid)
	testing.expect_value(t, l.rows, 4)
	testing.expect_value(t, l.toolbar_h, 184.0)
	testing.expect_value(t, l.status, Box{8, 152, 344, 24})
	testing.expect_value(t, l.canvas, Box{0, 184, 360, 56})
	xs := [CTL_COUNT]f64{8, 70, 132, 194, 256, 8, 70, 150, 230, 8, 82, 156, 230, 8, 68, 128}
	rows := [CTL_COUNT]int{0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3}
	for c in Ctl {
		want := Box{xs[c], 8 + 36 * f64(rows[c]), ctl_cell_width(c), 30}
		testing.expect_value(t, l.cells[c], want)
		testing.expect(t, l.visible[c])
	}
}

// Save wraps exactly when the floored width drops below 1098 (1082 for the run plus 16).
@(test)
test_gekko_fit_thresholds :: proc(t: ^testing.T) {
	w := 1098.0
	for probe in ([3]f64{pred_f64(w), w, succ_f64(w)}) {
		l := layout_compute(probe, 720)
		testing.expect(t, l.valid)
		if probe < w {
			testing.expect_value(t, l.rows, 2)
			testing.expect_value(t, l.cells[Ctl.Save], Box{8, 44, 54, 30})
			testing.expect_value(t, l.toolbar_h, 112.0)
		} else {
			testing.expect_value(t, l.rows, 1)
			testing.expect_value(t, l.cells[Ctl.Save], Box{1036, 8, 54, 30})
			testing.expect_value(t, l.toolbar_h, 76.0)
		}
	}
	// Visibility is the raw right edge at the raw width, independent of the right inset:
	// the first cell always starts a line and is visible exactly when 8 + 56 <= w.
	for probe in ([3]f64{pred_f64(64), 64, succ_f64(64)} ) {
		l := layout_compute(probe, 720)
		testing.expect(t, l.valid)
		testing.expect_value(t, l.visible[Ctl.Select], probe >= 64)
		testing.expect_value(t, l.cells[Ctl.Select], Box{8, 8, 56, 30})
	}
	// The canvas starts at the toolbar bottom; validity is the raw positive residual.
	for probe in ([3]f64{pred_f64(76), 76, succ_f64(76)}) {
		l := layout_compute(1100, probe)
		testing.expect_value(t, l.canvas_valid, probe > 76)
		testing.expect_value(t, l.canvas.h, max(probe - 76, 0))
	}
}

@(test)
test_gekko_domain_raw_size :: proc(t: ^testing.T) {
	nan := math.nan_f64()
	inf := math.inf_f64(1)
	bad := [?]f64{0, math.copy_sign(0.0, -1), -1, nan, -nan, inf, -inf, 1e7 + 1, succ_f64(1e7), 1e300}
	for b in bad {
		l := layout_compute(b, 720)
		testing.expect(t, !l.valid && !l.canvas_valid)
		testing.expect_value(t, transmute(u64)l.size[0], transmute(u64)b)
		testing.expect_value(t, transmute(u64)l.size[1], transmute(u64)f64(720))
		_, hit := layout_hit(&l, 10, 10)
		testing.expect(t, !hit)
		l2 := layout_compute(720, b)
		testing.expect(t, !l2.valid)
		testing.expect_value(t, transmute(u64)l2.size[1], transmute(u64)b)
	}
	smallest := transmute(f64)u64(1)
	tiny := [?]f64{smallest, 1e-6, pred_f64(1.0 / 512), 1.0 / 512, 1.0 / 256, 1, 2, 8388608, 8388609, 1e7}
	for v in tiny {
		l := layout_compute(v, 720)
		testing.expect(t, l.valid)
		testing.expect_value(t, l.size[0], v)
		testing.expect_value(t, l.canvas.w, v)
		testing.expect_value(t, l.status.w, max(v - 16, 0))
		testing.expect_value(t, l.canvas_valid, true)
		l2 := layout_compute(720, v)
		testing.expect(t, l2.valid)
		testing.expect_value(t, l2.canvas_valid, v - l2.toolbar_h > 0)
		both := layout_compute(v, v)
		testing.expect(t, both.valid)
	}
	one := layout_compute(1e-6, 720)
	testing.expect(t, one.canvas_valid, "a sub-tick width keeps a valid raw canvas")
	max_l := layout_compute(1e7, 1e7)
	testing.expect(t, max_l.valid && max_l.canvas_valid)
	testing.expect_value(t, max_l.rows, 1)
	testing.expect_value(t, max_l.canvas.h, 1e7 - 76)
	for c in Ctl {
		testing.expect(t, max_l.visible[c])
	}
}

@(test)
test_gekko_hits_and_bounds :: proc(t: ^testing.T) {
	l := layout_compute(360, 240)
	for c in Ctl {
		b := l.cells[c]
		cx, cy := cell_center(b)
		got, ok := layout_hit(&l, cx, cy)
		testing.expect(t, ok && got == c)
		got, ok = layout_hit(&l, b.x, b.y)
		testing.expect(t, ok && got == c, "left and top are inside")
		other, hit := layout_hit(&l, b.x + b.w, cy)
		testing.expect(t, !hit || other != c, "right edge is outside")
		_, hit = layout_hit(&l, cx, b.y + b.h)
		testing.expect(t, !hit, "bottom edge is outside")
	}
	testing.expect(t, layout_in_canvas(&l, 0, 184))
	testing.expect(t, !layout_in_canvas(&l, 0, pred_f64(184)))
	testing.expect(t, !layout_in_canvas(&l, 360, 200))
	testing.expect(t, !layout_in_canvas(&l, 10, 240))
	bounds := canvas_bounds(&l)
	testing.expect(t, bounds.present)
	// A sub-tick width stays valid but its f32 bounds keep the existing conversion.
	tiny := layout_compute(1e-6, 720)
	tb := canvas_bounds(&tiny)
	testing.expect_value(t, tb.present, true)
	invalid := layout_compute(-1, 720)
	testing.expect(t, !canvas_bounds(&invalid).present)
	testing.expect(t, !layout_in_canvas(&invalid, 0, 100))
	testing.expect(t, point_ok(1e7, -1e7) && !point_ok(succ_f64(1e7), 0) && !point_ok(0, math.inf_f64(1)))
}

@(test)
test_gekko_scale_independent_resize :: proc(t: ^testing.T) {
	h, ok := host_make_demo(false)
	testing.expect(t, ok, "the demo opens")
	if !ok {
		return
	}
	defer host_free(h)
	sizes := [?][2]f64 {
		{1100, 720},
		{700, 500},
		{360, 240},
		{1098, 720},
		{pred_f64(1098), 720},
		{1090, 720},
		{1097.75, 720},
		{1100, 76},
		{1100, 76.25},
		{1100, 75.75},
		{360, 184},
		{360, 184.25},
		{360, 183.75},
	}
	revision := u64(1)
	for size in sizes {
		at_two: Layout
		for scale in ([2]f64{2, 1}) {
			m := HEADLESS_METRICS
			m.width, m.height, m.scale = size[0], size[1], scale
			m.pixel_w, m.pixel_h = px_of(size[0], scale), px_of(size[1], scale)
			revision += 1
			m.revision = revision
			testing.expect(t, !metrics_same(h.metrics, m), "the sample must change the metrics")
			before := h.layout_rev
			host_resize(nil, h, m)
			testing.expect(t, !h.failed)
			testing.expect(t, h.have_metrics)
			testing.expect_value(t, h.metrics, m)
			testing.expect_value(t, h.layout_rev, before + 1)
			testing.expect_value(t, h.layout, layout_compute(size[0], size[1]))
			if scale == 2 {
				at_two = h.layout
			} else {
				testing.expect_value(t, h.layout, at_two)
			}
		}
	}
}

@(test)
test_gekko_metrics_limits :: proc(t: ^testing.T) {
	mk :: proc(w, h: f64, pw, ph: int) -> window.Metrics {
		m := HEADLESS_METRICS
		m.width, m.height, m.pixel_w, m.pixel_h = w, h, pw, ph
		return m
	}
	testing.expect(t, metrics_ok(mk(800, 600, 800, 600)))
	testing.expect(t, metrics_ok(mk(800, 600, 100, 75)), "ratio 1/8 inclusive")
	testing.expect(t, !metrics_ok(mk(800, 600, 99, 75)))
	testing.expect(t, !metrics_ok(mk(800, 600, 100, 74)))
	testing.expect(t, metrics_ok(mk(2048, 2048, 16384, 16384)), "ratio 8 and axis 16384 inclusive")
	testing.expect(t, !metrics_ok(mk(2048, 2048, 16385, 16384)))
	testing.expect(t, !metrics_ok(mk(2047, 2048, 16384, 16384)), "ratio above 8")
	testing.expect(t, !metrics_ok(mk(800, 600, 0, 600)))
	testing.expect(t, !metrics_ok(mk(800, 600, 800, 0)))
	testing.expect(t, metrics_ok(mk(8, 8, 1, 1)))
	bad := mk(800, 600, 800, 600)
	bad.scale = 0
	testing.expect(t, !metrics_ok(bad))
	testing.expect(t, !metrics_ok(mk(0, 600, 800, 600)))
	testing.expect(t, !metrics_ok(mk(1e7 + 1, 600, 800, 600)))
}

@(private = "file")
Control :: struct {
	root: [1]layout.Node,
	work: [1]layout.Work,
	out:  [1]layout.Result,
}

// Direct use of the public Gekko API at scale 2 with a single empty root container.
@(private = "file")
gekko_root :: proc(c: ^Control, w, h: f64) -> (layout.Diagnostic, layout.Publication) {
	c.root[0] = layout.Node {
		kind   = .Column,
		parent = -1,
		align  = .Stretch,
	}
	pub := layout.publication_make(c.out[:])
	req := layout.Request {
		nodes    = c.root[:],
		viewport = {0, 0, w, h},
		scale    = 2,
		primary  = .X,
	}
	return layout.update(req, c.work[:], &pub), pub
}

@(test)
test_gekko_precision_controls :: proc(t: ^testing.T) {
	sentinel := layout.Result {
		line = 77,
	}
	// Width axis.
	for w in ([?]f64{8388608, 8388609, 1e7}) {
		c: Control
		c.out[0] = sentinel
		diag, pub := gekko_root(&c, w, 1)
		if w == 8388608 {
			testing.expect_value(t, diag.code, layout.Code.None)
			testing.expect_value(t, pub.used, 1)
			testing.expect_value(t, c.out[0].logical.width, i64(8388608) * 256)
		} else {
			testing.expect_value(t, diag.code, layout.Code.Precision_Range)
			testing.expect_value(t, pub.used, 0)
			testing.expect_value(t, c.out[0], sentinel)
		}
		// Emaki keeps the raw logical size whatever Gekko would do at scale 2.
		l := layout_compute(w, 720)
		testing.expect(t, l.valid)
		testing.expect_value(t, l.size[0], w)
	}
	// Height axis.
	for h in ([?]f64{8388608, 8388609, 1e7}) {
		c: Control
		c.out[0] = sentinel
		diag, pub := gekko_root(&c, 1, h)
		if h == 8388608 {
			testing.expect_value(t, diag.code, layout.Code.None)
			testing.expect_value(t, pub.used, 1)
		} else {
			testing.expect_value(t, diag.code, layout.Code.Precision_Range)
			testing.expect_value(t, pub.used, 0)
			testing.expect_value(t, c.out[0], sentinel)
		}
		l := layout_compute(720, h)
		testing.expect(t, l.valid)
		testing.expect_value(t, l.size[1], h)
	}
	// Quantization: below half a tick is zero ticks, exactly 1/512 is one tick.
	for w in ([?]f64{pred_f64(1.0 / 512), 1.0 / 512, 1.0 / 256, 1e-6}) {
		c: Control
		diag, _ := gekko_root(&c, w, 1)
		testing.expect_value(t, diag.code, layout.Code.None)
		want := i64(0)
		if w >= 1.0 / 512 {
			want = 1
		}
		testing.expect_value(t, c.out[0].logical.width, want)
	}
}

@(private = "file")
Counter :: struct {
	calls: int,
}

@(private = "file")
counting_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	(^Counter)(data).calls += 1
	return nil, .Mode_Not_Implemented
}

@(test)
test_gekko_zero_allocation :: proc(t: ^testing.T) {
	main_calls, temp_calls, control_calls: Counter
	sink := 0.0
	{
		context.allocator = mem.Allocator{counting_proc, &main_calls}
		context.temp_allocator = mem.Allocator{counting_proc, &temp_calls}
		for i in 0 ..< 3000 {
			w := 1.0 + f64(i % 1300) + 0.25 * f64(i % 4)
			h := 1.0 + f64((i * 7) % 800)
			l := layout_compute(w, h)
			sink += l.toolbar_h + l.canvas.h + f64(l.rows)
		}
		invalid := layout_compute(math.nan_f64(), 5)
		sink += invalid.size[1]
	}
	{
		// Positive control: the counting allocator does see a request.
		context.allocator = mem.Allocator{counting_proc, &control_calls}
		_ = make([]byte, 8)
	}
	testing.expect_value(t, main_calls.calls, 0)
	testing.expect_value(t, temp_calls.calls, 0)
	testing.expect(t, control_calls.calls > 0, "the counter observes allocator requests")
	testing.expect(t, sink > 0)
}
