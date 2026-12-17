#+build darwin
#+test
package main

import "core:mem"
import "core:testing"
import w "emaki:widgets"
import paint "emaki:widgets/paint"
import decor "emaki:decor"
import gt "emaki:gekko/gputest"

// Tear down every caller allocation before inspecting or encoding the view.
// Poison first so that an accidental borrow also fails before allocator reuse.
publish_temporary :: proc(v: ^paint.View, scale: int, odd: bool, allocator: mem.Allocator) -> w.Error {
	pal := new(decor.Palette,allocator)
	defer free(pal,allocator)
	if decor.palette_init_default(pal,allocator) != .None { return .Invalid_Palette }
	defer decor.palette_destroy(pal)
	pal.status_bg,pal.text = {1,0,0,1},{0,1,0,1}
	if odd { pal.status_bg = {0,0,1,1} }
	label := "異" if odd else "A"
	buf := make([]u8,len(label),allocator)
	defer delete(buf,allocator)
	copy(buf,label)
	items := make([]w.Item,1,allocator)
	defer delete(items,allocator)
	items[0] = w.button(7,string(buf),19 if odd else 9)
	rows := make([]w.Row,1,allocator)
	defer delete(rows,allocator)
	rows[0] = w.toolbar({4,4},{0,0,100,40},items)
	_, err := paint.update(v,{256/f64(scale),80/f64(scale)},scale,rows,pal,"",16)
	for &b in buf { b = 0xff }
	items[0] = {}
	rows[0] = {}
	pal.status_bg,pal.text,pal.active_line = {},{},{}
	return err
}

@(test)
caller_storage_released_before_paint :: proc(t: ^testing.T) {
	f: gt.Fixture
	if !testing.expect_value(t,gt.init(&f),gt.Status.Ok) { return }
	defer testing.expect_value(t,gt.destroy(&f),gt.Status.Ok)
	v: paint.View
	if !testing.expect_value(t,paint.init(&v,gt.renderer(&f),context.allocator),w.Error.None) { return }
	defer {
		_, err := paint.close(&v)
		testing.expect_value(t,err,w.Error.None)
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track,context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	for scale in 1..=2 {
		baselines: [2][]u8
		defer for data in baselines { delete(data) }
		for i in 0..<6 {
			// A,A,B,B,A,A forces both slots to change text and palette.
			odd := (i/2)%2 == 1
			if !testing.expect_value(t,publish_temporary(&v,scale,odd,mem.tracking_allocator(&track)),w.Error.None) { return }
			testing.expect(t,len(track.allocation_map) == 0 && len(track.bad_free_array) == 0)
			s := paint.inspect(&v)
			testing.expect(t,s.initialized && s.hot == 0 && s.generation == u64((scale-1)*6+i+1))
			pixels := capture(&f,&v,1,1)
			index := int(odd)
			if baselines[index] == nil {
				baselines[index] = pixels
			} else {
				testing.expect(t,string(baselines[index]) == string(pixels))
				delete(pixels)
			}
			ink,fill := 0,0
			for j in 0..<len(baselines[index])/4 {
				if baselines[index][4*j+1] > 64 { ink += 1 }
				if baselines[index][4*j+(0 if odd else 2)] == 255 { fill += 1 }
			}
			testing.expect(t,ink > 0 && fill > 0)
			_, down := paint.event(&v,{.Down,{10,10}})
			testing.expect(t,down == .None && paint.inspect(&v).pressed == 7)
			pressed := capture(&f,&v,1,1)
			testing.expect(t,string(pressed) != string(baselines[index]))
			delete(pressed)
			out, up := paint.event(&v,{.Up,{10,10}})
			testing.expect(t,up == .None && out.activated && out.activation.id == 7 &&
				out.activation.action == (19 if odd else 9) && out.activation.generation == s.generation)
			_, leave := paint.event(&v,{.Leave,{}})
			testing.expect_value(t,leave,w.Error.None)
			repaint := capture(&f,&v,1,1)
			testing.expect(t,string(repaint) == string(baselines[index]))
			delete(repaint)
		}
	}
}
