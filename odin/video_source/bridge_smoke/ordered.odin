#+build darwin
package main

import "core:fmt"
import vs "../"
import mp "../../media_playback"
import "../../rich"
import gt "../../../vendor/gekko/gputest"
import gpu "../../../vendor/gekko/gpu"
import pb "../../../vendor/gekko/pixel_buffer"

Ordered :: struct {
	item: vs.Pass_Item,
	scope: vs.Pass_Context,
	duplicate, foreground, issued: bool,
}

ordered_paint :: proc(r: ^gpu.Renderer, enc: ^gpu.Encoder, pixels: [2]int, parent: gpu.Pixel_Box, user: rawptr) -> pb.Status {
	o := (^Ordered)(user)
	status, issued := vs.draw_pass(o.scope, o.item)
	check(status == .Busy && !issued, "draw during paint")
	check(vs.destroy(o.item.bridge) == .Busy, "bridge reentry")
	q := gpu.Quad{bounds = {0,0,6,4}, clip = {0,0,6,4}, rgba = {1,0,1,1}}
	if o.foreground {
		q.bounds = {3,2,1,1}
		q.rgba = {0,1,0,1}
	}
	gpu.emit_quads(r, enc, {6,4}, pixels, []gpu.Quad{q}, nil)
	return .Ok
}

ordered_visit :: proc(ctx: vs.Pass_Context, user: rawptr) -> pb.Status {
	o := (^Ordered)(user)
	o.scope = ctx
	if st := vs.paint_pass(ctx,ordered_paint,user); st != .Ok {return st}
	status, issued := vs.draw_pass(ctx,o.item)
	o.issued = issued
	if status != .Ok {return status}
	if o.duplicate {
		st, twice := vs.draw_pass(ctx,o.item)
		check(st == .Duplicate && !twice, "second draw")
		return .Ok // visitor cannot hide the failed sibling
	}
	o.foreground = true
	return vs.paint_pass(ctx,ordered_paint,user)
}

ordered_cases :: proc(f: ^gt.Fixture, direct: bool) {
	producer := Producer{direct = direct}
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	check(rich.buffer_init(&buf,"clip") == .None, "ordered buffer")
	defer rich.buffer_destroy(&buf)
	id, e := rich.append_element(&store,&buf,.Block,rich.Video{src="clip.mov"},rich.clamp_metrics(320,200,200))
	check(e == .None,"ordered element")
	s: mp.Session
	start(&s,&producer,&store,id,false)
	defer stop(&s)
	frame, read := mp.acquire_frame(&s)
	check(read.kind == .OK,"stamp")
	stamp := frame.stamp
	mp.release_frame(&frame)
	b: vs.Bridge
	r := gt.renderer(f)
	check(vs.init(&b,&s,r,1,context.allocator) == .Ok,"ordered bridge")
	size := [2]int{6,4}
	options := pb.Pass_Options{pixels=size,parent={0,0,6,4},load=.Clear,clear={0,0,0,1}}
	region := pb.Region{{2,1,2,2},{2,1,2,2},.Identity}
	color: gt.Color
	check(gt.make_color(f,&color,size,.Shared) == .Ok,"ordered target")
	defer gt.release_color(&color)
	for i in 0 ..< 3 {
		cmd: gt.Command
		check(gt.begin(f,&cmd,&color,size) == .Ok,"ordered begin")
		c, target := gt.handle(&cmd), gt.target(&color)
		key := vs.Pass_Key{1,u64(i+1)}
		actual := region
		if i == 1 {actual.clip = {0,0,1,1}}
		item, result := vs.prepare_pass(&b,r,c,target,key,7,actual,stamp)
		check(result.phase == .Ready && result.gpu == .Ok && result.playback.kind == .OK, "prepare")
		check(!mp.snapshot(&s).consumer_held,"consumer balanced")
		_, busy := vs.prepare_pass(&b,r,c,target,key,8,actual,stamp)
		check(busy.gpu == .Busy,"one reservation")
		o := Ordered{item=item,duplicate=i != 2}
		forged := item
		forged.region.destination.x += 1
		check(vs.run_pass(r,c,target,options,key,[]vs.Pass_Item{forged},ordered_visit,&o) == .Stale,"forged region")
		check(vs.run_pass(r,c,target,options,key,[]vs.Pass_Item{item,item},ordered_visit,&o) == .Input,"duplicate bridge")
		status := vs.run_pass(r,c,target,options,key,[]vs.Pass_Item{item},ordered_visit,&o)
		st, late := vs.draw_pass(o.scope,item)
		check(st == .Closed && !late,"expired pass")
		if i < 2 {
			check(status == .Duplicate && o.issued == (i == 0),"skip and issue consume exactly once")
			check(vs.current(&b,item.receipt) == o.issued,"bound only if issued")
			check(gt.discard(&cmd) == .Ok && vs.discarded(&b,item.receipt) == .Ok,"discard failed batch")
			continue
		}
		check(status == .Ok && o.issued && o.foreground,"ordered visitor")
		check(gt.stage_bgra(&cmd,size) == .Ok && vs.current(&b,item.receipt),"ordered stage")
		check(gt.commit(&cmd) == .Ok && gt.wait(&cmd) == .Ok,"ordered complete")
		done, publish := vs.poll(&b,item.receipt)
		check(done == .Ok && publish,"ordered publish")
		got, readback := gt.take_bgra(&cmd)
		check(readback == .Ok && len(got) == 96,"ordered readback")
		defer delete(got)
		for y in 0 ..< 4 {
			for x in 0 ..< 6 {
				pixel := [4]u8{255,0,255,255}
				if x >= 2 && x < 4 && y >= 1 && y < 3 {
					offset := 4*((y-1)*2+x-2)
					copy(pixel[:],expected[offset:offset+4])
				}
				if x == 3 && y == 2 {pixel = {0,255,0,255}}
				for channel in 0 ..< 4 {
					check(got[(y*6+x)*4+channel] == pixel[channel],"ordered pixel")
				}
			}
		}
		check(gt.close(&cmd) == .Ok,"ordered close")
	}
	check(vs.destroy(&b) == .Ok,"ordered destroy")
	fmt.printfln("PASS ordered direct=%v pixels=24 issued=2 skipped=1",direct)
}
