#+build darwin
package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:time"
import vs "../.."
import mp "../../../media_playback"
import av "../../../media_playback/avfoundation"
import fg "../../../media_playback/fixture_gen"
import "../../../rich"
import gt "../../../../vendor/gekko/gputest"
import pb "../../../../vendor/gekko/pixel_buffer"

#assert(vs.COUNTERS == pb.COUNTERS)
SIZE :: [2]int{1280,720}
N :: 120
Arm :: enum {Legacy, Full, Clip}
Sample :: struct {encode, completion, cycle: i64}
Scene :: struct {
	f: gt.Fixture,
	color: gt.Color,
	b: vs.Bridge,
	stamp: mp.Display_Stamp,
	pitch: int,
	heap, temp: Meter,
}

Meter :: struct {backing: runtime.Allocator, calls: int}
meter :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int,
              location: runtime.Source_Code_Location = #caller_location) -> ([]byte, runtime.Allocator_Error) {
	m := (^Meter)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {m.calls += 1}
	return m.backing.procedure(m.backing.data,mode,size,alignment,old,old_size,location)
}

check :: proc(ok: bool, message: string) {
	if !ok {
		fmt.eprintln("FAIL",message,vs.counters(),pb.counters())
		os.exit(1)
	}
}

pump :: proc(s: ^mp.Session) {
	for _ in 0 ..< 10000 {
		_ = mp.pump(s)
		if mp.snapshot(s).phase == .Idle {return}
		time.sleep(time.Millisecond)
	}
	check(false,"playback timeout")
}

frame :: proc(s: ^Scene, arm: Arm, read := false) -> (sample: Sample, pixels: []u8) {
	k: gt.Command
	full := pb.Pixel_Rect{0,0,1280,720}
	region := pb.Region{full,full,.Identity}
	if arm == .Clip {region.clip = {160,90,960,540}}
	t0 := time.tick_now()
	check(gt.begin(&s.f,&k,&s.color,SIZE) == .Ok,"begin")
	_, opened := gt.open(&k,.Clear,{})
	check(opened == .Ok && gt.end(&k) == .Ok,"clear")
	cmd, target := gt.handle(&k),gt.target(&s.color)
	r: vs.Result
	encoded := true
	{
		when vs.COUNTERS {
			context.allocator = {meter,&s.heap}
			context.temp_allocator = {meter,&s.temp}
		}
		t1 := time.tick_now()
		if arm == .Legacy {
			r = vs.encode(&s.b,cmd,target)
		} else {
			r,encoded = vs.encode_region(&s.b,gt.renderer(&s.f),cmd,target,region)
		}
		sample.encode = i64(time.tick_diff(t1,time.tick_now()))
		check(encoded && r.phase == .Bound && r.playback.kind == .OK && r.gpu == .Ok && r.cleanup == .Ok &&
		      r.receipt.route == .Native_Direct && vs.current(&s.b,r.receipt),"direct receipt")
	}
	if s.pitch == 0 {
		check(r.info.w == 1280 && r.info.h == 720 && r.info.stride >= 5120,"natural size")
		s.stamp,s.pitch = r.receipt.stamp,r.info.stride
	}
	check(r.receipt.stamp == s.stamp && r.info.stride == s.pitch,"paused frame")
	if read {check(gt.stage_bgra(&k,SIZE) == .Ok,"stage")}
	t2 := time.tick_now()
	check(gt.commit(&k) == .Ok && gt.wait(&k) == .Ok,"complete")
	sample.completion = i64(time.tick_diff(t2,time.tick_now()))
	if read {
		got,status := gt.take_bgra(&k)
		check(status == .Ok && len(got) == SIZE.x*SIZE.y*4,"readback")
		pixels = got
	}
	check(gt.close(&k) == .Ok,"close")
	{
		when vs.COUNTERS {
			context.allocator = {meter,&s.heap}
			context.temp_allocator = {meter,&s.temp}
		}
		done,publish := vs.poll(&s.b,r.receipt)
		check(done == .Ok && publish,"retire")
	}
	sample.cycle = i64(time.tick_diff(t0,time.tick_now()))
	check(sample.encode > 0 && sample.completion > 0 && sample.cycle >= sample.encode+sample.completion,"time")
	return
}

validate :: proc(s: ^Scene) {
	_,ref := frame(s,.Legacy,true)
	defer delete(ref)
	for arm in ([]Arm{.Full,.Clip}) {
		_,got := frame(s,arm,true)
		defer delete(got)
		for byte,i in got {
			x,y := i/4%1280,i/5120
			inside := arm == .Full || (x >= 160 && x < 1120 && y >= 90 && y < 630)
			check(byte == (ref[i] if inside else 0) && (i%4 != 3 || ref[i] == 255),"coverage")
		}
	}
}

audit :: proc(round: int, arm: Arm, b: vs.Counters,p: pb.Counters,provider: av.Counters) {
	v,q := vs.counters(),pb.counters()
	a := av.counters()
	check(v.consumer_acquires-b.consumer_acquires == N && v.consumer_drops-b.consumer_drops == N &&
	      v.acquire_calls-b.acquire_calls == N && v.polls-b.polls == N && v.draw_calls-b.draw_calls == N &&
	      v.tickets_live == 0 && v.tickets_peak == 1 && v.event_overflow == 0,"bridge")
	check(q.wrapper_made-p.wrapper_made == N && q.wrapper_released-p.wrapper_released == N &&
	      q.input_retained-p.input_retained == N && q.input_released-p.input_released == N &&
	      q.command_retained-p.command_retained == N && q.command_released-p.command_released == N &&
	      q.mapping_attempts-p.mapping_attempts == N && q.mapping_rollbacks == 0,"direct")
	check(q.draw_calls-p.draw_calls == N && q.draw_requests-p.draw_requests == N &&
	      q.encoder_begins-p.encoder_begins == N && q.encoder_ends-p.encoder_ends == N &&
	      q.submits_observed-p.submits_observed == N,"draw")
	check(q.upload_made == 0 && q.upload_released == 0 && q.upload_bytes == 0 &&
	      q.upload_calls == 0 && q.base_reads == 0 && q.locks == 0 && q.unlocks == 0 &&
	      v.scratch_allocs == 0 && v.scratch_frees == 0 && v.upload_peak_bytes == 0 &&
	      v.row_copies == 0 && v.swizzles == 0,"cpu work")
	check(a.locks == provider.locks && a.unlocks == provider.unlocks && a.base_reads == provider.base_reads &&
	      a.conversions == provider.conversions && a.swizzles == provider.swizzles &&
	      a.row_copies == provider.row_copies && a.rgba_allocs == provider.rgba_allocs &&
	      a.rgba_frees == provider.rgba_frees && a.event_overflow == 0,"provider cpu work")
	// Report measured deltas after the block. The external parser checks
	// these independently against the declared number of frames.
	fmt.printfln("BLOCK %d %v samples=%d accounting=ok allocations=0 consumers=%d/%d mappings=%d wrappers=%d/%d inputs=%d/%d commands=%d/%d primitives=%d encoders=%d/%d submits=%d polls=%d peak=%d upload_bytes=%d",
	             round,arm,N,v.consumer_acquires-b.consumer_acquires,v.consumer_drops-b.consumer_drops,
	             q.mapping_attempts-p.mapping_attempts,q.wrapper_made-p.wrapper_made,q.wrapper_released-p.wrapper_released,
	             q.input_retained-p.input_retained,q.input_released-p.input_released,
	             q.command_retained-p.command_retained,q.command_released-p.command_released,
	             q.draw_calls-p.draw_calls,q.encoder_begins-p.encoder_begins,q.encoder_ends-p.encoder_ends,
	             q.submits_observed-p.submits_observed,v.polls-b.polls,v.tickets_peak,q.upload_bytes-p.upload_bytes)
}

memory :: proc(f: ^gt.Fixture) -> [2]u64 {
	m := gt.memory(f)
	check(m.device_valid && m.resident_valid,"memory")
	return {m.device_allocated,m.resident}
}

main :: proc() {
	check(len(os.args) == 2,"expected movie path")
	path := os.args[1]
	frames: [4]fg.Frame_Spec
	for &frame,i in frames {
		frame = {pts_value = i64(i)*100, quad = {{230,30,30},{30,200,30},{30,30,230},{230,230,30}}, marker = {30,230,230}}
	}
	ok,why := fg.write_clip(path,{w = SIZE.x,h = SIZE.y,timescale = 1000,frames = frames[:],end_value = 400})
	check(ok,why)
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	check(rich.buffer_init(&buf,"bench") == .None,"buffer")
	defer rich.buffer_destroy(&buf)
	id,e := rich.append_element(&store,&buf,.Block,rich.Video{src = path},rich.clamp_metrics(1280,720,720))
	check(e == .None,"element")
	session: mp.Session
	initial := av.native_balance()
	check(mp.session_init(&session,av.source_with_mode(.Prefer_Native),{},context.allocator) == .None,"init")
	check(mp.bind(&session,&store,id) == .None,"bind")
	pump(&session)
	check(mp.seek_ms(&session,0).kind == .OK,"seek")
	pump(&session)

	s: Scene
	check(gt.init(&s.f) == .Ok,"fixture")
	defer gt.destroy(&s.f)
	name,status := gt.device_name(&s.f)
	check(status == .Ok,"device")
	defer delete(name)
	check(gt.make_color(&s.f,&s.color,SIZE,.Shared) == .Ok,"target")
	tracker: mem.Tracking_Allocator
	_ = &tracker
	alloc := context.allocator
	when vs.COUNTERS {
		mem.tracking_allocator_init(&tracker,alloc)
		defer mem.tracking_allocator_destroy(&tracker)
		alloc = mem.tracking_allocator(&tracker)
		s.heap.backing,s.temp.backing = alloc,context.temp_allocator
	}
	check(vs.init(&s.b,&session,gt.renderer(&s.f),1,alloc) == .Ok,"bridge")
	validate(&s)
	fmt.printfln("DEVICE %s pitch=%d queue=1 depth=1 coverage=921600,921600,518400 counters=%v",name,s.pitch,vs.COUNTERS)
	samples: [6][Arm][N]Sample
	before := memory(&s.f)
	peak := before
	for round in 0 ..< 6 {
		for offset in 0 ..< 3 {
			arm := Arm((round+offset)%3)
			for _ in 0 ..< 12 {_,_ = frame(&s,arm)}
			when vs.COUNTERS {b,p,provider := vs.counters(),pb.counters(),av.counters()}
			when vs.COUNTERS {calls := tracker.total_allocation_count}
			for &sample in samples[round][arm] {
				sample,_ = frame(&s,arm)
				cur := memory(&s.f)
				for v,j in cur {peak[j] = max(peak[j],v)}
			}
			when vs.COUNTERS {
				check(s.heap.calls == 0 && s.temp.calls == 0 && tracker.total_allocation_count == calls,"transient allocation")
				audit(round,arm,b,p,provider)
			}
		}
	}
	check(vs.destroy(&s.b) == .Ok && gt.release_color(&s.color) == .Ok,"drain")
	mp.dispose(&session)
	joined := false
	for _ in 0 ..< 10000 {
		if mp.join_destroy(&session).kind == .OK {joined = true; break}
		time.sleep(time.Millisecond)
	}
	check(joined && av.native_balance() == initial,"decoder balance")
	when vs.COUNTERS {
		q := pb.counters()
		check(tracker.current_memory_allocated == 0 && len(tracker.allocation_map) == 0 &&
		      q.cache_made == q.cache_released && q.state_made == q.state_released &&
		      q.device_retained == q.device_released && q.pipelines_made == q.pipelines_released,"resource balance")
		fmt.printfln("AUDIT wrappers=%d released=%d calls=%d temp=%d",q.wrapper_made,q.wrapper_released,s.heap.calls,s.temp.calls)
	}
	fmt.printfln("MEMORY device_rss before=%v peak=%v drained=%v",before,peak,memory(&s.f))
	for &arms,round in samples {
		for &series,arm in arms {
			for t,i in series {
				fmt.printfln("FRAME %d %v %d %d %d %d",round,arm,i,t.encode,t.completion,t.cycle)
			}
		}
	}
}
