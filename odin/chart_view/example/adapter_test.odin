#+build darwin
package main

// Windowless adapter tests: same hits at 1x and 2x, wheel semantics, control press/release,
// focus cancel. Unverified: never compiled here.

import "core:testing"
import ci "../interaction"
import window "../../../vendor/gekko/window"

@(private = "file")
fixture :: proc(a: ^Adapter, c: ^ci.Chart, d: ^Dataset, scale: f64) -> bool {
	if ci.chart_init(c, context.allocator) != .Ok {
		return false
	}
	cfg := ci.default_config()
	cfg.height = CHART_HEIGHT
	cfg.min_slot_width = {value = 40, present = true}
	if ci.chart_set_config(c, cfg) != .Ok {
		return false
	}
	dataset_fill(d, 20, 1)
	sb: [SERIES_COUNT]ci.Series_In
	bb: [MAX_BUCKETS]ci.Bucket_In
	if ci.chart_set_data(c, dataset_series(true, sb[:]), dataset_buckets(d, bb[:])) != .Ok {
		return false
	}
	adapter_init(a, c)
	m := window.Metrics{width = 300 + 2 * f64(MARGIN), height = 560, scale = scale, pixel_w = int((300 + 2 * f64(MARGIN)) * scale), pixel_h = int(560 * scale), revision = 1}
	_ = adapter_resize(a, m)
	return true
}

@(test)
test_control_press_release :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	r := a.controls[int(Control.Append) - 1]
	x, y := f64(r.x + r.width / 2), f64(r.y + r.height / 2)
	_ = adapter_pointer(&a, window.Pointer{kind = .Move, x = x, y = y})
	_ = adapter_pointer(&a, window.Pointer{kind = .Down, x = x, y = y, click_count = 1})
	testing.expect_value(t, a.n_cmd, 0) // not before release
	_ = adapter_pointer(&a, window.Pointer{kind = .Up, x = x, y = y, click_count = 1})
	cmds: [CMD_CAP]Control
	n := adapter_take_commands(&a, cmds[:])
	testing.expect_value(t, n, 1)
	testing.expect_value(t, cmds[0], Control.Append)
	testing.expect_value(t, a.n_cmd, 0)
}

@(test)
test_same_hits_at_1x_and_2x :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		a: Adapter
		c: ci.Chart
		d: Dataset
		testing.expect(t, fixture(&a, &c, &d, scale))
		b := ci.chart_bounds(&c)
		px, py := f64(b.x + b.width * 0.5), f64(b.y + b.height * 0.5)
		_ = adapter_pointer(&a, window.Pointer{kind = .Move, x = px, y = py})
		testing.expect(t, a.hover_events >= 1, "hover is in logical points at any scale")
		ci.chart_destroy(&c)
	}
}

@(test)
test_focus_loss_cancels_press :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	r := a.controls[0]
	x, y := f64(r.x + r.width / 2), f64(r.y + r.height / 2)
	_ = adapter_pointer(&a, window.Pointer{kind = .Down, x = x, y = y, click_count = 1})
	_ = adapter_focus(&a, false)
	testing.expect_value(t, a.press, Control.None)
	_ = adapter_pointer(&a, window.Pointer{kind = .Up, x = x, y = y, click_count = 1})
	testing.expect_value(t, a.n_cmd, 0)
}

@(test)
test_vertical_wheel_propagates :: proc(t: ^testing.T) {
	a: Adapter
	c: ci.Chart
	d: Dataset
	testing.expect(t, fixture(&a, &c, &d, 1))
	defer ci.chart_destroy(&c)
	b := ci.chart_bounds(&c)
	out := adapter_scroll(&a, window.Scroll{x = f64(b.x + 10), y = f64(b.y + 10), dx = 0, dy = 5, precise = true})
	testing.expect(t, !out.consumed, "an ordinary vertical wheel is left to the host")
}
