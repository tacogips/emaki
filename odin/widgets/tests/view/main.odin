#+build darwin
package main

import w "emaki:widgets"
import paint "emaki:widgets/paint"
import decor "emaki:decor"
import gt "emaki:gekko/gputest"

main :: proc() {
	f: gt.Fixture
	assert(gt.init(&f) == .Ok)
	defer assert(gt.destroy(&f) == .Ok)
	pal: decor.Palette
	assert(decor.palette_init_default(&pal) == .None)
	defer decor.palette_destroy(&pal)
	v: paint.View
	assert(paint.init(&v, gt.renderer(&f), context.allocator) == .None)
	items := [1]w.Item{w.button(7, "go", 9)}
	rows := [1]w.Row{w.toolbar({0,0}, {0,0,64,64}, items[:])}
	_, err := paint.update(&v, {64,64}, 1, rows[:], &pal, "", 14)
	assert(err == .None && paint.box_count(&v) == 1)
	_, err = paint.event(&v, {.Down,{12,12}})
	assert(err == .None && paint.inspect(&v).pressed == 7)
	_, err = paint.close(&v)
	assert(err == .None && paint.inspect(&v).closed)
}
