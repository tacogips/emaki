#+build darwin
#+test
package main

import "core:testing"
import w "emaki:widgets"
import paint "emaki:widgets/paint"
import decor "emaki:decor"
import gt "emaki:gekko/gputest"

@(test)
fractional_cuts_and_disabled_ink :: proc(t: ^testing.T) {
	f: gt.Fixture
	if !testing.expect_value(t, gt.init(&f), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	v: paint.View
	if !testing.expect_value(t, paint.init(&v, gt.renderer(&f), context.allocator), w.Error.None) {return}
	defer {
		_, err := paint.close(&v)
		testing.expect_value(t, err, w.Error.None)
	}
	pal: decor.Palette
	if !testing.expect_value(t, decor.palette_init_default(&pal), decor.Error.None) {return}
	defer decor.palette_destroy(&pal)
	pal.status_bg, pal.text = {1,0,0,1}, {0,1,0,1}
	for scale in 1..=2 {
		q := f64(scale)
		viewport := [2]f64{256/q,80/q}
		for mode in 0..<4 {
			items := [1]w.Item{w.button(7, "MMMM", 9)}
			x := 99.75 if mode == 0 else 99.625
			if mode >= 2 {x = 0}
			if mode == 3 {items[0] = w.disabled(items[0])}
			cut := 4.0 if mode == 2 else 99.75
			rows := [1]w.Row{w.toolbar({x/q,0}, {0,0,cut/q,80/q}, items[:])}
			_, err := paint.update(&v, viewport, scale, rows[:], &pal, "", 16)
			if !testing.expect_value(t, err, w.Error.None) {return}
			update := paint.last_update_work(&v)
			if mode < 2 {
				testing.expect(t, update.rasters == 0 && update.atlas_uploads == 0 && update.fill_uploads == 0)
			} else {
				testing.expect_value(t, update.atlas_uploads, u64(1) if mode == 3 else u64(0))
			}
			data := capture(&f, &v, 1 if mode >= 2 else 0, 1 if mode == 3 else 0)
			defer delete(data)
			if mode == 2 {
				// Move over padding, leave, then submit. The final color is
				// unchanged and must not trigger another instance upload.
				_, move := paint.event(&v, {.Move, {1, 10}})
				testing.expect(t, move == .None && paint.inspect(&v).hot == 7)
				_, leave := paint.event(&v, {.Leave, {}})
				testing.expect(t, leave == .None && paint.inspect(&v).hot == 0)
				again := capture(&f, &v, 1, 0, 0)
				defer delete(again)
				testing.expect(t, string(data) == string(again))
				_, move = paint.event(&v, {.Move, {1, 10}})
				testing.expect_value(t, move, w.Error.None)
				hover := capture(&f, &v, 1, 0, 1)
				defer delete(hover)
				testing.expect(t, string(data) != string(hover))
				_, leave = paint.event(&v, {.Leave, {}})
				testing.expect_value(t, leave, w.Error.None)
			}
			bad, fill, ink := 0,0,0
			for i in 0..<len(data)/4 {
				b,g,r,a := data[4*i],data[4*i+1],data[4*i+2],data[4*i+3]
				if b != 0 || a != 255 {bad += 1}
				if mode < 2 || i%256 >= (4 if mode == 2 else 100) {
					if g != 0 || r != 0 {bad += 1}
				} else if mode == 2 {
					if g != 0 {bad += 1}
					if r == 255 {fill += 1}
				} else {
					// Half-alpha red over opaque black, then half-alpha green.
					if r > 130 || g > 130 {bad += 1}
					if g == 0 && r >= 125 {fill += 1}
					if g >= 123 && r >= 60 && r <= 69 {ink += 1}
				}
			}
			testing.expectf(t, bad == 0 && (mode < 2 || fill > 0) && (mode != 3 || ink > 0),
				"scale %d mode %d bad %d fill %d ink %d", scale, mode, bad, fill, ink)
		}
	}
}
