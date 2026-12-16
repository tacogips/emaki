#+build darwin
package main

import "core:fmt"
import "core:slice"
import vs ".."
import gpu "../../../vendor/gekko/gpu"
import gt "../../../vendor/gekko/gputest"
import pb "../../../vendor/gekko/pixel_buffer"

Completed_Check :: struct {
	scene: Scene,
	target: ^gpu.Target,
	empty: pb.Region,
	called: bool,
}

completed_region :: proc(cmd: ^gpu.Command, user: rawptr) {
	c := (^Completed_Check)(user)
	r, encoded := vs.encode_region(c.scene.bridge, gt.renderer(c.scene.f), cmd, c.target, c.empty)
	check(!encoded && r.gpu == .Phase && r.phase == .Vacant && r.receipt == {} && r.cleanup == .Ok,
	      "completed command before clip")
	c.called = true
}

check_no_draw :: proc(pre: pb.Counters) {
	post := pb.counters()
	check(post.draw_requests == pre.draw_requests && post.draw_calls == pre.draw_calls &&
	      post.encoder_begins == pre.encoder_begins && post.encoder_ends == pre.encoder_ends &&
	      post.command_retained == pre.command_retained && post.submits_observed == pre.submits_observed,
	      "hidden or rejected work reached GPU")
}

check_region_import :: proc(scene: Scene, info: vs.Frame_Info, before: vs.Counters, pre: pb.Counters, visible: bool) {
	when vs.COUNTERS && pb.COUNTERS {
		post, after := pb.counters(), vs.counters()
		check(after.consumer_acquires == before.consumer_acquires+1 &&
		      after.consumer_drops == before.consumer_drops+1 && info.w > 0 && info.h > 0, "region consumer lease")
		if scene.route == .Native_Direct {
			check(post.wrapper_made == pre.wrapper_made+1 && post.mapping_attempts == pre.mapping_attempts+1 &&
			      post.locks == pre.locks && post.base_reads == pre.base_reads && post.upload_calls == pre.upload_calls &&
			      post.upload_bytes == pre.upload_bytes && after.scratch_allocs == before.scratch_allocs &&
			      after.swizzles == before.swizzles && after.row_copies == before.row_copies, "direct import deltas")
		} else {
			check(after.swizzles == before.swizzles+1 && after.row_copies == before.row_copies+u64(info.h) &&
			      post.upload_calls == pre.upload_calls+1 &&
			      post.upload_bytes == pre.upload_bytes+4*u64(info.w)*u64(info.h), "copy import deltas")
		}
		if visible {
			check(post.encoder_begins == pre.encoder_begins+1 && post.encoder_ends == pre.encoder_ends+1 &&
			      post.draw_requests == pre.draw_requests+1 && post.draw_calls == pre.draw_calls+1 &&
			      post.command_retained == pre.command_retained+1, "visible region GPU deltas")
		} else {
			check_no_draw(pre)
		}
	}
}

region_boundaries :: proc(scene: Scene) {
	f, b := scene.f, scene.bridge
	color: gt.Color
	check(gt.make_color(f, &color, CANVAS, .Shared) == .Ok, "boundary color")
	defer check(gt.release_color(&color) == .Ok, "boundary release")
	target := gt.target(&color)
	all := pb.Pixel_Rect{0,0,37,29}
	empty := pb.Region{all, {0,0,0,29}, .Identity}
	initial: gt.Command
	check(gt.begin(f,&initial,&color,CANVAS) == .Ok, "boundary initial")
	_, opened := gt.open(&initial,.Clear,{0.25,0.5,0.125,0.75})
	check(opened == .Ok && gt.end(&initial) == .Ok && gt.stage_bgra(&initial,CANVAS) == .Ok, "boundary init pass")
	check(gt.commit(&initial) == .Ok && gt.wait(&initial) == .Ok, "boundary init commit")
	probe := Completed_Check{scene, target, empty, false}
	pre := pb.counters()
	check(gt.with_completed_command(&initial,completed_region,&probe) == .Ok && probe.called, "completed callback")
	check_no_draw(pre)
	bg, status := gt.take_bgra(&initial)
	defer delete(bg)
	check(status == .Ok && len(bg) == CANVAS.x*CANVAS.y*4 && gt.close(&initial) == .Ok, "boundary baseline")

	Case :: struct {region: pb.Region, want: pb.Status}
	lo, hi :: min(i64), max(i64)
	cases := []Case{
		{empty,.Ok},
		{{all,{0,0,37,0},.Identity},.Ok},
		{{all,{37,0,1,29},.Identity},.Ok},
		{{all,{-2,0,1,29},.Identity},.Ok},
		{{{lo,0,hi,1},all,.Identity},.Ok},
		{{{hi-1,0,1,1},all,.Identity},.Ok},
		{{all,{0,lo,1,hi},.Identity},.Ok},
		{{all,{0,hi-1,1,1},.Identity},.Ok},
		{{all,empty.clip,pb.Orientation(8)},.Input},
		{{all,empty.clip,pb.Orientation(255)},.Input},
		{{{0,0,0,1},empty.clip,.Identity},.Dimensions},
		{{{0,0,1,-1},empty.clip,.Identity},.Dimensions},
		{{all,{0,0,-1,0},.Identity},.Dimensions},
		{{all,{0,0,0,-1},.Identity},.Dimensions},
		{{{hi,0,1,1},empty.clip,.Identity},.Overflow},
		{{{0,hi,1,1},empty.clip,.Identity},.Overflow},
		{{all,{hi,0,1,0},.Identity},.Overflow},
		{{all,{0,hi,0,1},.Identity},.Overflow},
		{{{hi,0,1,0},empty.clip,.Identity},.Dimensions},
		{{{hi,0,1,0},empty.clip,pb.Orientation(8)},.Input},
	}
	for c, i in cases {
		k: gt.Command
		check(gt.begin(f,&k,&color,CANVAS) == .Ok, "boundary begin")
		before := vs.counters()
		pre = pb.counters()
		r, encoded := vs.encode_region(b,gt.renderer(f),gt.handle(&k),target,c.region)
		if r.gpu != c.want {fmt.eprintfln("case=%d want=%v got=%v",i,c.want,r.gpu)}
		check(!encoded && r.playback.kind == .OK && r.gpu == c.want && r.cleanup == .Ok &&
		      r.phase == .Vacant && r.receipt == {}, "region boundary status")
		check_region_import(scene,r.info,before,pre,false)
		check(gt.discard(&k) == .Ok, "discard unencoded command")
	}
	// Read the initialized texture through another command. No rejected
	// command above may be submitted, even for diagnostic readback.
	verify: gt.Command
	check(gt.begin(f,&verify,&color,CANVAS) == .Ok, "boundary reread")
	_, loaded := gt.open(&verify,.Load,{})
	check(loaded == .Ok && gt.end(&verify) == .Ok && gt.stage_bgra(&verify,CANVAS) == .Ok, "boundary load")
	check(gt.commit(&verify) == .Ok && gt.wait(&verify) == .Ok, "boundary reread commit")
	actual, st := gt.take_bgra(&verify)
	defer delete(actual)
	check(st == .Ok && slice.equal(actual,bg) && gt.close(&verify) == .Ok, "changed hidden target")
}
