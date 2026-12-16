#+build darwin
package main

import "core:fmt"
import "core:slice"
import mp "../../../media_playback"
import av "../../../media_playback/avfoundation"
import fg "../../../media_playback/fixture_gen"
import "../../../rich"
import vs "../.."
import gt "../../../../vendor/gekko/gputest"
import gpu "../../../../vendor/gekko/gpu"
import pb "../../../../vendor/gekko/pixel_buffer"

markers := [4][3]u8{{225,25,215},{20,210,210},{235,120,25},{115,20,220}}

moving_regions :: proc(f: ^gt.Fixture, path: string) {
	frames: [4]fg.Frame_Spec
	for &frame,i in frames {
		frame = {pts_value = 200*i64(i), quad = quadrants, marker = markers[i], marker_dx = 48*i-72}
	}
	for angle in ([2]int{0,90}) {
		movie := fmt.aprintf("%s-%d.mov",path,angle)
		defer delete(movie)
		ok,why := fg.write_clip(movie,{w = 320, h = 192, timescale = 1000, frames = frames[:], end_value = 800, rotation = angle})
		check(ok,why)
		if angle == 0 {
			moving_stream(f,movie,.Prefer_Native,{320,192},false,false,"direct")
			moving_stream(f,movie,.Software,{320,192},false,false,"software")
			moving_stream(f,movie,.Prefer_Native,{160,96},false,true,"resize")
		} else {
			moving_stream(f,movie,.Prefer_Native,{192,320},true,false,"rotate")
		}
	}
}

authored_pixels :: proc(data: []u8, size: [2]int, rotated: bool, index: int) {
	// Forward-map authored patch centers independently of the display sampler.
	for i := 3; i < len(data); i += 4 {check(data[i] == 255,"opaque AVC")}
	for point in 0 ..< 5 {
		x,y := 80+160*(point%2),48+96*(point/2)
		color := markers[index]
		if point == 4 {
			x,y = 88+48*index,96
		} else {
			color = quadrants[point]
		}
		if rotated {
			x,y = 191-y,x
		} else {
			x,y = x*size.x/320,y*size.y/192
		}
		for row in y-2 ..= y+2 {
			for col in x-2 ..= x+2 {
				for channel in 0 ..< 3 {
					value := data[4*(row*size.x+col)+channel]
					check(abs(int(value)-int(color[2-channel])) <= 48,"AVC quadrant or moving marker")
				}
			}
		}
	}
}

moving_stream :: proc(f: ^gt.Fixture, path: string, mode: av.Output_Mode, size: [2]int, rotated,resized: bool, label: string) {
	av.reset_counters()
	vs.reset_counters()
	pb.reset_counters()
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	check(rich.buffer_init(&buf,"motion") == .None,"motion buffer")
	defer rich.buffer_destroy(&buf)
	id,err := rich.append_element(&store,&buf,.Block,rich.Video{src = path},rich.clamp_metrics(320,192,192))
	check(err == .None,"motion element")
	out := mp.Output{rate = {true,10}}
	if resized {out.w,out.h = {true,160},{true,96}}
	session: mp.Session
	check(mp.session_init_manual(&session,av.source_with_mode(mode),out,context.allocator) == .None,"session")
	check(mp.bind(&session,&store,id) == .None,"bind")
	{
		j, st := mp.take_work(&session)
		check(st.kind == .OK,"probe")
		defer mp.job_release(&j)
		info, e := j.source.probe(j.source.ctx,j.path,j.output,j.token)
		check(e == .None && info.rate == 10 && info.w == u32(size.x) && info.h == u32(size.y),"metadata")
		ev := mp.job_event(&j,info,e)
		check(mp.deliver(&session,&ev).accepted,"probe accepted")
	}
	b: vs.Bridge
	check(vs.init(&b,&session,gt.renderer(f),2,context.allocator) == .Ok,"pool")
	check(mp.play(&session).kind == .OK,"play")
	j, status := mp.take_work(&session)
	check(status.kind == .OK,"job")
	action := mp.job_advance(&j,{kind = .Start},nil)
	check(action.kind == .Open && action.slot == 0,"open")
	stream, oe := j.source.open(j.source.ctx,j.path,j.request.info,action.slot,j.token)
	check(oe == .None,"stream")
	action = mp.job_advance(&j,{kind = .Opened},nil)
	reason := mp.Fallback_Reason.None
	if mode == .Software {reason = .Requested}
	if rotated || resized {reason = .Transform}
	route := vs.Route.Native_Direct if reason == .None else vs.Route.Software_Copy
	scene := Scene{f,&b,route}
	bg := render_layers(scene,CANVAS,nil)
	defer delete(bg)
	rect := pb.Pixel_Rect{0,0,i64(size.x),i64(size.y)}
	when av.COUNTERS {serial,emission: u64; audit: Trace_Audit}
	for i in 0 ..< 8 {
		now := u64(i)*100
		check(action.kind == .Read,"next sample")
		item := stream.next(stream.ctx,j.token)
		frame := &item.frame
		check(item.kind == .Frame && frame.slot == u64(i) && frame.pts_ms == now &&
		      frame.reason == reason && frame.w == u32(size.x) && frame.h == u32(size.y),"slot and route")
		when av.COUNTERS {
			check(frame.emission_id > emission && frame.backing_serial > 0 &&
			      (frame.backing_serial == serial) == (i%2 == 1),"emission identity")
			serial,emission = frame.backing_serial,frame.emission_id
		}
		action = mp.job_advance(&j,{kind = .Item,item = .Frame,elapsed_ms = now},frame)
		check(action.kind == .Show,"show")
		event := mp.job_event(&j,{},.None)
		check(mp.deliver(&session,&event).accepted,"delivery")
		raw := render_layers(scene,size,nil,true)
		defer delete(raw)
		authored_pixels(raw,size,rotated,i/2)
		full := render_layers(scene,size,[]pb.Region{{rect,rect,.Identity}})
		defer delete(full)
		check(slice.equal(raw,full),"same display identity")
		layers := [1]pb.Region{{{-5,3,41,24},{4,-2,25,22},pb.Orientation(i)}}
		got := render_layers(scene,CANVAS,layers[:])
		defer delete(got)
		verify_region({raw,size,size.x*4},bg,got,layers[:],label)
		if i == 0 {
			shared_layers(scene,{raw,size,size.x*4},bg,label)
			rejected_layer(scene,label)
			interleaved_layers(scene,{raw,size,size.x*4},label)
			edge_regions(scene,{raw,size,size.x*4},bg,label)
			pure_skip(scene,{raw,size,size.x*4},bg,label)
		}
		when av.COUNTERS {
			audit_frame_events(&audit, &session, route, u64(i), serial, emission)
		}
		action = mp.job_advance(&j,{kind = .Ack,accepted = true,elapsed_ms = now},nil)
	}
	check(action.kind == .Read && stream.next(stream.ctx,j.token).kind == .EOF,"EOF")
	action = mp.job_advance(&j,{kind = .Item,item = .EOF,elapsed_ms = 800},nil)
	check(action.kind == .Close,"close")
	stream.close(stream.ctx)
	action = mp.job_advance(&j,{kind = .Done,elapsed_ms = 800},nil)
	check(action.kind == .Finish,"finish")
	end := mp.job_event(&j,{},.None)
	check(mp.deliver(&session,&end).accepted,"terminal event")
	mp.job_release(&j)
	check(vs.destroy(&b) == .Ok,"bridge teardown")
	mp.dispose(&session)
	check(mp.join_destroy(&session).kind == .OK,"join")
	when av.COUNTERS {
		audit_provider(route, size)
		a,v,p := av.counters(),vs.counters(),pb.counters()
		check(a.emissions == 8 && a.emission_drops == 8 && a.backings_made == 4 && a.backings_freed == 4 &&
		      a.retained == a.released && a.event_overflow == 0 && a.rgba_live_bytes == 0 && a.cv_live_bytes == 0,"provider balance")
		check(v.consumer_acquires == 59 && v.consumer_drops == 59 && v.tickets_live == 0 &&
		      v.event_overflow == 0 && p.command_retained == 46 && p.command_released == 46 &&
		      p.input_retained == 59 && p.input_released == 59 && p.submits_observed == 45,"motion retirement")
	}
	fmt.printfln("PASS motion %s slots=8 samples=4 readbacks=24",label)
	fmt.printfln("PASS pending %s repeated_current=1 unpublished=1",label)
}

// A skip-only command is discarded. Read the same initialized texture through
// a separate command, then prove that the bridge can immediately draw again.
pure_skip :: proc(scene: Scene, src: Reference, bg: []u8, label: string) {
	color: gt.Color
	check(gt.make_color(scene.f,&color,CANVAS,.Shared) == .Ok,"skip color")
	defer check(gt.release_color(&color) == .Ok,"skip color release")
	check(gt.clear_sync(scene.f,&color,CANVAS,{0.125,0.25,0.375,0.5}) == .Ok,"skip initialize")
	k: gt.Command
	check(gt.begin(scene.f,&k,&color,CANVAS) == .Ok,"skip begin")
	cases := [6]pb.Region{
		{{0,0,4,4},{4,0,1,4},.Identity}, // touching
		{{0,0,4,4},{10,10,2,2},.Identity}, // disjoint
		{{0,0,4,4},{0,0,0,4},.Identity},
		{{0,0,4,4},{0,0,4,0},.Identity},
		{{-9223372036854775808,0,4,4},{0,0,4,4},.Identity},
		{{9223372036854775803,0,4,4},{0,0,4,4},.Identity},
	}
	for region in cases {
		before := pb.counters()
		bridge_before := vs.counters()
		r, encoded := vs.encode_region(scene.bridge,gt.renderer(scene.f),gt.handle(&k),gt.target(&color),region)
		after := pb.counters()
		bridge_after := vs.counters()
		check(r.playback.kind == .OK && r.gpu == .Ok && r.cleanup == .Ok && !encoded &&
		      r.phase == .Vacant && r.receipt == {},"pure skip result")
		check(before.draw_requests == after.draw_requests && before.draw_calls == after.draw_calls &&
		      before.encoder_begins == after.encoder_begins && before.encoder_ends == after.encoder_ends &&
		      before.command_retained == after.command_retained && before.submits_observed == after.submits_observed,
		      "pure skip command debt")
		when vs.COUNTERS && pb.COUNTERS {
			check(bridge_after.consumer_acquires == bridge_before.consumer_acquires+1 &&
			      bridge_after.consumer_drops == bridge_before.consumer_drops+1 &&
			      bridge_after.acquire_calls == bridge_before.acquire_calls+1 &&
			      bridge_after.cancels == bridge_before.cancels+1 &&
			      bridge_after.tickets_live == bridge_before.tickets_live &&
			      after.input_retained == before.input_retained+1 &&
			      after.input_released == before.input_released+1 &&
			      after.command_released == before.command_released, "pure skip ticket retirement")
			if scene.route == .Native_Direct {
				check(after.mapping_attempts == before.mapping_attempts+1 &&
				      after.upload_calls == before.upload_calls && after.upload_bytes == before.upload_bytes &&
				      bridge_after.swizzles == bridge_before.swizzles &&
				      bridge_after.row_copies == bridge_before.row_copies, "pure skip direct import")
			} else {
				check(after.upload_calls == before.upload_calls+1 &&
				      after.upload_bytes == before.upload_bytes+u64(4*src.size.x*src.size.y) &&
				      bridge_after.swizzles == bridge_before.swizzles+1 &&
				      bridge_after.row_copies == bridge_before.row_copies+u64(src.size.y), "pure skip copy import")
			}
		}
	}
	check(gt.discard(&k) == .Ok,"skip discard")
	read: gt.Command
	check(gt.begin(scene.f,&read,&color,CANVAS) == .Ok && gt.stage_bgra(&read,CANVAS) == .Ok &&
	      gt.commit(&read) == .Ok && gt.wait(&read) == .Ok,"skip readback")
	pixels, status := gt.take_bgra(&read)
	check(status == .Ok && slice.equal(pixels,bg),"skip untouched pixels")
	delete(pixels)
	check(gt.close(&read) == .Ok,"skip readback close")
	layers := [1]pb.Region{{{0,0,37,29},{0,0,37,29},.Identity}}
	visible := render_layers(scene,CANVAS,layers[:])
	verify_region(src,bg,visible,layers[:],label)
	delete(visible)
	fmt.printfln("PASS pure-skip %s cases=%d untouched=1 reuse=1",label,len(cases))
}

// The first opaque quad supplies the background, the last covers both video
// and background. The separately rendered red-clear image supplies a video
// reference while verify_region checks that reference against the CPU oracle.
interleaved_layers :: proc(scene: Scene, src: Reference, label: string) {
	a := pb.Region{{-5,3,41,24},{4,-2,25,22},.Identity}
	skip := pb.Region{{0,0,4,4},{4,0,1,4},.Identity}
	b := pb.Region{{2,-3,35,32},{13,8,22,18},.Mirror_CW90}
	layers := [3]pb.Region{a,skip,b}
	red := gpu.Clear_Color{1,0,0,1}
	background := render_layers(scene,CANVAS,nil,clear = red)
	defer delete(background)
	reference := render_layers(scene,CANVAS,layers[:],clear = red)
	defer delete(reference)
	verify_region(src,background,reference,layers[:],label)
	actual := render_layers(scene,CANVAS,layers[:],interleave = true)
	defer delete(actual)
	covered_video, covered_background := 0, 0
	for y in 0 ..< CANVAS.y {
		for x in 0 ..< CANVAS.x {
			i := 4*(y*CANVAS.x+x)
			if x < 18 && y < 18 {
				check(actual[i] == 255 && actual[i+1] == 0 && actual[i+2] == 0 && actual[i+3] == 255, "quad overlay pixel")
				if inside(a.destination,x,y) && inside(a.clip,x,y) {covered_video += 1} else {covered_background += 1}
			} else {
				check(slice.equal(actual[i:][:4],reference[i:][:4]), "interleaved pixel")
			}
		}
	}
	check(covered_video > 0 && covered_background > 0, "quad overlap witness")
	fmt.printfln("PASS interleaved %s quads=2 skips=1",label)
}

// Each placement crosses one target edge; the last two cover an interior
// crop, a single surviving target pixel and oversized transformed regions. The independent oracle also
// requires every pixel outside the intersection to retain the background.
edge_regions :: proc(scene: Scene, src: Reference, bg: []u8, label: string) {
	cases := [8]pb.Region{
		{{-8,4,20,16},{0,0,37,29},.Identity},
		{{29,4,20,16},{0,0,37,29},.Identity},
		{{4,-8,20,16},{0,0,37,29},.Identity},
		{{4,25,20,16},{0,0,37,29},.Identity},
		{{2,2,30,24},{10,8,7,6},.Identity},
		{{36,28,8,8},{0,0,37,29},.Identity},
		{{-1000,-700,2048,1536},{3,4,25,17},.CW90},
		{{-500,-900,1200,2048},{-100,-100,300,300},.Mirror_CW90},
	}
	for region in cases {
		layers := [1]pb.Region{region}
		got := render_layers(scene,CANVAS,layers[:])
		verify_region(src,bg,got,layers[:],label)
		delete(got)
	}
	fmt.printfln("PASS edges %s cases=8",label)
}

rejected_layer :: proc(scene: Scene, label: string) {
	layers := [2]pb.Region{
		{{0,0,20,20},{0,0,20,20},.Identity},
		{{0,0,-1,20},{0,0,20,20},.Identity},
	}
	got := render_layers(scene,CANVAS,layers[:],reject_last = true)
	check(got == nil,"rejected command has no readback")
	fmt.printfln("PASS rejected %s siblings=1 duplicate=1",label)
}

shared_layers :: proc(scene: Scene, src: Reference, bg: []u8, label: string) {
	a := pb.Region{{-5,3,41,24},{4,-2,25,22},.Identity}
	b := pb.Region{{2,-3,35,32},{13,8,22,18},.Mirror_CW90}
	skip := pb.Region{{0,0,4,4},{4,0,1,4},.Identity}
	for pass in 0 ..< 2 {
		if pass == 1 {b.clip = {29,0,8,29}}
		ab := [3]pb.Region{a,skip,b}
		ba := [3]pb.Region{b,skip,a}
		first := render_layers(scene,CANVAS,ab[:])
		second := render_layers(scene,CANVAS,ba[:])
		verify_region(src,bg,first,ab[:],label)
		verify_region(src,bg,second,ba[:],label)
		changed,shared,only_a,only_b := 0,0,0,0
		for y in 0 ..< CANVAS.y {
			for x in 0 ..< CANVAS.x {
				idx := 4*(y*CANVAS.x+x)
				in_a := inside(a.destination,x,y) && inside(a.clip,x,y)
				in_b := inside(b.destination,x,y) && inside(b.clip,x,y)
				equal := slice.equal(first[idx:][:4],second[idx:][:4])
				if in_a && in_b {
					shared += 1
					if !equal {changed += 1}
				} else {
					check(equal,"order changed non-overlap pixel")
					if in_a {only_a += 1}
					if in_b {only_b += 1}
				}
			}
		}
		check(only_a > 0 && only_b > 0 && (shared > 0) == (pass == 0) &&
		      (changed > 0) == (pass == 0),"shared layer witness")
		delete(first)
		delete(second)
	}
	fmt.printfln("PASS shared %s orders=4 skips=4",label)
}
