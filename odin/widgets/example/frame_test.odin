#+build darwin
#+test
package main

import "core:testing"
import w "emaki:widgets"
import paint "emaki:widgets/paint"
import decor "emaki:decor"
import gpu "emaki:gekko/gpu"
import gt "emaki:gekko/gputest"

@(test)
painted_unicode_and_retirement :: proc(t: ^testing.T) {
	f: gt.Fixture
	if !testing.expect_value(t,gt.init(&f),gt.Status.Ok) {return}
	defer testing.expect_value(t,gt.destroy(&f),gt.Status.Ok)
	v: paint.View
	if !testing.expect_value(t,paint.init(&v,gt.renderer(&f),context.allocator),w.Error.None) {return}
	defer {
		_,err := paint.close(&v)
		testing.expect_value(t,err,w.Error.None)
	}
	pal: decor.Palette
	if !testing.expect_value(t,decor.palette_init_default(&pal),decor.Error.None) {return}
	defer decor.palette_destroy(&pal)
	pal.status_bg,pal.text,pal.active_line = {1,0,0,1},{1,1,1,1},{0,1,0,1}
	items := [1]w.Item{w.button(1,"日本語 Label",10)}
	rows := [1]w.Row{w.toolbar({4,4},{12,0,146,60},items[:])}
	for scale in 1..=2 {
		res,err := paint.update(&v,{160,64},scale,rows[:],&pal,"",16)
		if !testing.expect_value(t,err,w.Error.None) {return}
		testing.expect(t,res.changed && paint.last_update_work(&v).atlas_uploads == 1)
		before := paint.inspect(&v)
		bad := [2]w.Row{rows[0],rows[0]}
		other := [1]w.Item{w.button(2,"Other",20)}
		bad[1].items = other[:]
		_,failed := paint.update(&v,{160,64},scale,bad[:],&pal,"",16)
		testing.expect(t,failed == .Overlap && paint.inspect(&v) == before)
		// This label fits the scene but not a 4096-pixel atlas shelf.
		// Failure is after scene staging and must preserve the active slot.
		wide := [2]w.Item{w.button(4,"first",40), w.button(3,"WWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWW",30)}
		huge := [1]w.Row{w.toolbar({0,0},{0,0,8100,160},wide[:])}
		_,overflow := paint.update(&v,{8100,160},1,huge[:],&pal,"",100)
		testing.expect_value(t,overflow,w.Error.Capacity)
		testing.expect(t,paint.inspect(&v) == before && paint.last_update_work(&v).rasters == 2 && paint.last_update_work(&v).atlas_uploads > 0)
		size := [2]int{160*scale,64*scale}
		c: gt.Color
		if !testing.expect_value(t,gt.make_color(&f,&c,size,.Private),gt.Status.Ok) {return}
		defer testing.expect_value(t,gt.release_color(&c),gt.Status.Ok)
		cmd: gt.Command
		if !testing.expect_value(t,gt.begin(&f,&cmd,&c,size),gt.Status.Ok) {return}
		defer testing.expect_value(t,gt.discard(&cmd),gt.Status.Ok)
		pass,ps := gt.pass(&cmd,.Clear)
		if !testing.expect_value(t,ps,gt.Status.Ok) {return}
		enc := gpu.begin_clear(gt.renderer(&f),gt.handle(&cmd),pass,size,{0,0,0,1})
		if !testing.expect(t,enc != nil) {return}
		target := gpu.color_target(pass)
		zero,_,invalid := paint.encode(&v,enc,target,{1,1})
		testing.expect(t,invalid == .Invalid_Target && zero == {})
		ticket,work,code := paint.encode(&v,enc,target,size)
		testing.expect_value(t,code,w.Error.None)
		testing.expect(t,ticket.serial != 0 && work.fill_instances == 1 && work.stats.instances == 1)
		_,_,again := paint.encode(&v,enc,target,size)
		testing.expect_value(t,again,w.Error.Busy)
		gpu.end_overlay(enc)
		_,busy := paint.close(&v)
		testing.expect_value(t,busy,w.Error.Busy)
		_,busy = paint.update(&v,{160,64},scale,nil,&pal,"",16)
		testing.expect_value(t,busy,w.Error.Busy)
		testing.expect_value(t,paint.retire(&v,{owner=&v,serial=ticket.serial+1}),w.Error.Invalid_Ticket)
		testing.expect_value(t,gt.stage_bgra(&cmd,size),gt.Status.Ok)
		testing.expect_value(t,gt.commit(&cmd),gt.Status.Ok)
		status := gt.wait(&cmd)
		for status == .Pending {status = gt.wait(&cmd)}
		testing.expect_value(t,status,gt.Status.Ok)
		testing.expect_value(t,paint.retire(&v,ticket),w.Error.None)
		testing.expect_value(t,paint.retire(&v,ticket),w.Error.Invalid_Ticket)
		bytes,read := gt.take_bgra(&cmd)
		defer delete(bytes)
		testing.expect_value(t,gt.close(&cmd),gt.Status.Ok)
		if !testing.expect(t,read == .Ok && len(bytes) == 4*size.x*size.y) {return}
		fill,ink,leaks := 0,0,0
		for i in 0..<len(bytes)/4 {
			x := i%size.x
			if bytes[4*i+2] < 64 {continue}
			if x < 12*scale || x >= 146*scale {leaks += 1}
			if bytes[4*i+1] > 128 {ink += 1} else {fill += 1}
		}
		testing.expectf(t,fill > 300 && ink > 30 && leaks == 0,"scale %d fill %d ink %d leaks %d",scale,fill,ink,leaks)
	}
}
