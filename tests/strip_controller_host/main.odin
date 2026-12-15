package main

import "base:runtime"
import "core:fmt"
import s "../../odin/strip"
import c "../../odin/strip_controller"

// Exercise independent host slots sharing a timer queue. Both have the same
// deadlines and operations, so neither clock nor local sequence distinguishes them.
prepare :: proc(slot: ^c.Controller) -> c.Result {
	assert(c.init(slot, {64, 64, 8, 2048, 2}, c.default_config()) == .Ok)
	assert(c.measure(slot, {}, 800, 600, nil).status == .Ok)
	for _ in 0 ..< 64 {
		e := c.add_pane(slot, .Document_View, "日本語", s.fixed_width(400))
		assert(e.status == .Ok && e.has_id)
	}
	_, first := c.frame(slot, 0)
	assert(first.status == .Ok)
	update := c.wheel(slot, {dx = 300, time_ms = 10})
	assert(update.status == .Ok && update.has_deadline && update.deadline_ms == 160)
	return update
}

main :: proc() {
	a, b: c.Controller
	one := prepare(&a)
	two := prepare(&b)
	defer c.release(&b)
	defer c.release(&a)
	assert(c.timer(&b, one.token, 160).status == .Stale, "foreign window settled the burst")
	assert(c.timer(&b, two.token, 159).has_deadline)
	assert(c.timer(&b, two.token, 160).consumed)
	assert(c.timer(&b, two.token, 160).status == .Stale)
	c.release(&a)
	three := prepare(&a)
	assert(c.timer(&a, one.token, 160).status == .Stale)
	assert(c.timer(&a, three.token, 160).consumed)
	{
		context.allocator = runtime.panic_allocator()
		context.temp_allocator = runtime.panic_allocator()
		for i in 1 ..= 1024 {
			slot := &a if i % 2 == 0 else &b
			assert(c.command(slot, s.cmd_focus_column(u64(i % 64))).status == .Ok)
			f, r := c.frame(slot, 160 + 16 * u64(i))
			assert(f.status == .Ok && r.status == .Ok && f.focus_column == u64(i % 64))
		}
	}
	fmt.println("Two windows, stale timer rejection and 1024 allocation-free frames passed")
}
