#+build darwin
#+test
package main

import "core:testing"
import w "emaki:widgets"
import paint "emaki:widgets/paint"
import decor "emaki:decor"
import gt "emaki:gekko/gputest"

@(test)
label_reuse_matches_independent_render :: proc(t: ^testing.T) {
	f: gt.Fixture
	if !testing.expect_value(t,gt.init(&f),gt.Status.Ok) {return}
	defer testing.expect_value(t,gt.destroy(&f),gt.Status.Ok)
	v: paint.View
	if !testing.expect_value(t,paint.init(&v,gt.renderer(&f),context.allocator),w.Error.None) {return}
	defer {
		_, err := paint.close(&v)
		testing.expect_value(t,err,w.Error.None)
	}
	pal: decor.Palette
	if !testing.expect_value(t,decor.palette_init_default(&pal),decor.Error.None) {return}
	defer decor.palette_destroy(&pal)
	pal.status_bg,pal.text = {1,0,0,1},{0,1,0,1}
	for scale in 1..=2 {
		vp := [2]f64{256/f64(scale),80/f64(scale)}
		for mode in 0..<6 {
			items := [2]w.Item{w.button(1,"日本",0),w.button(2,"日本",9)}
			if mode == 3 {items[1] = w.disabled(items[1])}
			if mode == 4 {items[1].label = "文字"}
			right := 22.0 if mode == 2 || mode == 5 else 64.0
			end := 85.0 if mode == 1 || mode == 5 else 128.0
			left := 76.0 if mode == 1 || mode == 5 else 64.0
			rows := [3]w.Row{
				w.toolbar({0,0},{0,0,right,40},items[:1]),
				w.toolbar({0,0},{0,0,128,40},nil),
				w.toolbar({64,0},{left,0,end,40},items[1:]),
			}
			_, err := paint.update(&v,vp,scale,rows[:],&pal,"",16)
			if !testing.expect_value(t,err,w.Error.None) {return}
			work := paint.last_update_work(&v)
			want := u64(1) if mode == 0 || mode == 1 || mode == 5 else u64(2)
			testing.expect_value(t,work.rasters,want)
			testing.expect_value(t,work.atlas_uploads,want)
			pair := capture(&f,&v,2,2)
			defer delete(pair)
			// An update with only the second row has no prior label to reuse.
			_, err = paint.update(&v,vp,scale,rows[2:],&pal,"",16)
			if !testing.expect_value(t,err,w.Error.None) {return}
			single := capture(&f,&v,1,1)
			defer delete(single)
			diffs, ink := 0,0
			for y in 0..<80 {
				for x in 64*scale..<256 {
					i := 4*(256*y+x)
					if single[i+1] > 40 {ink += 1}
					for channel in 0..<4 {
						if single[i+channel] != pair[i+channel] {diffs += 1}
					}
				}
			}
			testing.expectf(t,ink > 0 && diffs == 0,"scale %d mode %d ink %d differing bytes %d",scale,mode,ink,diffs)
		}
	}
}
