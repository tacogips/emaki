#+build darwin
package validation

import "core:fmt"
import "core:os"
import "core:time"
import mp "../../media_playback"
import av "../../media_playback/avfoundation"
import fg "../../media_playback/fixture_gen"
import "../../rich"
import vs ".."
import gt "../../../vendor/gekko/gputest"
import pb "../../../vendor/gekko/pixel_buffer"

#assert(vs.COUNTERS && av.COUNTERS && pb.COUNTERS)

check :: proc(ok: bool, label: string, loc := #caller_location) {
	if !ok {
		fmt.eprintfln("FAIL %s %v decoder=%v bridge=%v pool=%v", label, loc, av.counters(), vs.counters(), pb.counters())
		os.exit(1)
	}
}

Clip :: struct {
	path: string,
	size: [2]int,
	samples, rotation, variant: int,
}

colors := [4][3]u8{{225,35,60},{30,195,65},{25,55,225},{220,215,35}}
markers := [6][3]u8{{225,25,215},{20,210,210},{235,120,25},{115,20,220},{25,125,125},{200,220,210}}

marker :: proc(clip: Clip, index: int) -> [3]u8 {
	return markers[(index+clip.variant)%len(markers)]
}

write :: proc(clip: Clip) {
	frames := make([]fg.Frame_Spec, clip.samples)
	defer delete(frames)
	for &frame, i in frames {
		frame = {pts_value = i64(i)*200, quad = colors, marker = marker(clip, i)}
	}
	ok, why := fg.write_clip(clip.path, {w = clip.size.x, h = clip.size.y, timescale = 1000,
	                                   frames = frames, end_value = i64(clip.samples)*200, rotation = clip.rotation})
	check(ok, why)
}

Options :: struct {
	mode: av.Output_Mode,
	resize: [2]int,
	validate: bool,
	round: int,
	warmup: int,
	inspect: proc(f: ^gt.Fixture, cmd: ^gt.Command),
}

dimensions :: proc(c: Clip, opt: Options) -> [2]int {
	if opt.resize.x > 0 {return opt.resize}
	if c.rotation == 90 || c.rotation == 270 {return {c.size.y,c.size.x}}
	return c.size
}

check_pixels :: proc(data: []u8, size: [2]int, c: Clip, frame: int) -> bool {
	if len(data) != 4*size.x*size.y {return false}
	permutation := [4][4]int{{0,1,2,3},{2,0,3,1},{3,2,1,0},{1,3,0,2}}
	for y in 0 ..< size.y {
		for x in 0 ..< size.x {
			offset := 4*(y*size.x+x)
			if data[offset+3] != 255 {return false}
			// Check a 5x5 interior patch in each quadrant and in the marker.
			if abs(y-size.y/2) <= 2 && abs(x-size.x/2) <= 2 {
				if !near(data[offset:], marker(c, frame/2)) {return false}
			} else if abs(y%(size.y/2)-size.y/4) <= 2 && abs(x%(size.x/2)-size.x/4) <= 2 {
				q := 2*int(y >= size.y/2)+int(x >= size.x/2)
				if !near(data[offset:], colors[permutation[c.rotation/90][q]]) {return false}
			}
		}
	}
	return true
}

near :: proc(data: []u8, rgb: [3]u8) -> bool {
	for ch in 0 ..< 3 {
		if abs(int(rgb[ch])-int(data[2-ch])) > 48 {return false}
	}
	return true
}

// Run separately from timing. The OS samples include other device users in
// this process. Record logical lease counters alongside each observation.
MEMORY_PROFILE :: #config(VIDEO_SOURCE_MEMORY_PROFILE, false)

@(private)
observe :: proc(f: ^gt.Fixture, opt: Options, slot: int, point: string) {
	when MEMORY_PROFILE {
		if opt.validate {return}
		m := gt.memory(f)
		check(m.device_valid && m.resident_valid, "memory observation")
		a, b, p := av.counters(), vs.counters(), pb.counters()
		fmt.printfln("MEM %d %v %d %s device=%d resident=%d cv=%d rgba=%d scratch=%d upload=%d tickets=%d wrappers=%d textures=%d commands=%d",
			opt.round, opt.mode, slot, point, m.device_allocated, m.resident, a.cv_live_bytes, a.rgba_live_bytes,
			b.scratch_live_bytes, b.upload_live_bytes, b.tickets_live, p.wrapper_made-p.wrapper_released,
			p.upload_made-p.upload_released, p.command_retained-p.command_released)
	}
}

Timing :: struct {decode, encode, completion, total: i64, provider, before, after, end: u64}

draw :: proc(f: ^gt.Fixture, b: ^vs.Bridge, target: ^gt.Color, c: Clip, opt: Options, i: int,
             timing: ^Timing, previous: ^vs.Result) -> bool {
	size := dimensions(c,opt)
	cmd: gt.Command
	if gt.begin(f, &cmd, target, size) != .Ok {return false}
	if opt.inspect != nil && i == 0 {opt.inspect(f,&cmd)}
	bg := f64(i%2)
	_, opened := gt.open(&cmd, .Clear, {bg,bg,bg,1})
	if opened != .Ok || gt.end(&cmd) != .Ok {
		_ = gt.discard(&cmd)
		return false
	}
	timing.provider, timing.before = av.counters().event_count, vs.counters().event_count
	start := time.tick_now()
	res := vs.encode(b,gt.handle(&cmd),gt.target(target))
	timing.encode = i64(time.tick_diff(start,time.tick_now()))
	timing.after = vs.counters().event_count
	check(timing.provider == av.counters().event_count, "provider advanced during encode")
	when MEMORY_PROFILE {observe(f,opt,i,"encoded")}
	if res.phase != .Bound || res.playback.kind != .OK || res.gpu != .Ok || res.cleanup != .Ok {
		if gt.discard(&cmd) == .Ok && res.phase != .Vacant {_ = vs.discarded(b,res.receipt)}
		fmt.eprintln("encode", res)
		return false
	}
	r := res.receipt
	if (opt.validate && gt.stage_bgra(&cmd,size) != .Ok) || !vs.current(b,r) {
		if gt.discard(&cmd) == .Ok {_ = vs.discarded(b,r)}
		return false
	}
	before := time.tick_now()
	if gt.commit(&cmd) != .Ok {
		if gt.discard(&cmd) == .Ok {_ = vs.discarded(b,r)}
		return false
	}
	done := gt.wait(&cmd)
	for done == .Pending {done = gt.wait(&cmd)}
	ok := done == .Ok
	if opt.validate && ok {
		data, status := gt.take_bgra(&cmd)
		ok = status == .Ok && check_pixels(data,size,c,i)
		delete(data)
	}
	closed := gt.close(&cmd)
	when MEMORY_PROFILE {observe(f,opt,i,"closed")}
	status, allowed := vs.poll(b,r)
	timing.completion = i64(time.tick_diff(before,time.tick_now()))
	timing.end = vs.counters().event_count
	check(timing.provider == av.counters().event_count, "provider advanced during submission")
	when MEMORY_PROFILE {observe(f,opt,i,"retired")}
	if !ok || closed != .Ok || status != .Ok || !allowed {return false}
	info := res.info
	if info.slot != u64(i) || info.pts_ms != u64(i)*100 || info.w != u32(size.x) || info.h != u32(size.y) ||
	   info.backing_serial == 0 || info.emission_id == 0 || r.stamp.slot != info.slot {return false}
	if i > 0 {
		if previous.receipt.ticket == r.ticket || previous.info.emission_id == info.emission_id {return false}
		if (previous.info.backing_serial == info.backing_serial) != (i%2 == 1) {return false}
	}
	if opt.mode == .Software {
		if info.reason != .Requested {return false}
	} else if c.rotation != 0 || opt.resize.x != 0 {
		if info.reason != .Transform {return false}
	} else if c.size.x == 318 {
		if info.reason != .None && info.reason != .Extended && info.reason != .Missing_Surface {return false}
	} else if info.reason != .None {
		return false
	}
	if r.route != (.Native_Direct if info.reason == .None else .Software_Copy) {return false}
	previous^ = res
	return true
}

audit :: proc(c: Clip, opt: Options, size: [2]int, frames: int, combined_peak: u64) {
	a, b, p := av.counters(), vs.counters(), pb.counters()
	n := u64(frames)
	check(a.retained == a.released && a.emissions == n && a.emission_drops == n &&
	      a.backings_made == u64(c.samples) && a.backings_made == a.backings_freed &&
	      a.rgba_live_bytes == 0 && a.cv_live_bytes == 0 && av.native_balance() == 0, "decoder balance")
	check(b.consumer_acquires == n && b.consumer_drops == n && b.acquire_calls == n && b.draw_calls == n && b.polls == n &&
	      b.tickets_live == 0 && b.tickets_peak == 1 && b.upload_live_bytes == 0 &&
	      b.scratch_live_bytes == 0 && b.scratch_live == 0 && b.scratch_allocs == b.scratch_frees &&
	      b.controls_made == b.controls_freed && a.event_overflow == 0 && b.event_overflow == 0, "bridge balance")
	check(p.input_retained == n && p.input_released == n && p.wrapper_made == p.wrapper_released &&
	      p.upload_made == p.upload_released && p.command_retained == p.command_released &&
	      p.cache_made == p.cache_released && p.pipelines_made == p.pipelines_released &&
	      p.state_made == p.state_released && p.device_retained == p.device_released &&
	      p.encoder_begins == n && p.encoder_ends == n && p.mapping_rollbacks == 0, "pool balance")
	direct, copies, evidence: u64
	pitch: u64
	for i in 0 ..< a.event_count {
		e, ok := av.event_at(i)
		check(ok, "decoder event")
		if e.kind == .Evidence {
			check(av.opaque_avc(e.evidence), "AVC evidence")
			evidence += 1
		}
		if e.kind != .Emit {continue}
		pitch = e.pitch
		if c.size.x == 318 {check(pitch > 1272, "real row padding")}
		if e.reason == .None {
			check(e.surface && e.left+e.right+e.top+e.bottom == 0, "surface")
			direct += 1
		} else {
			if e.reason == .Extended {check(e.left+e.right+e.top+e.bottom > 0, "extended")}
			if e.reason == .Missing_Surface {check(!e.surface && e.left+e.right+e.top+e.bottom == 0, "absent surface")}
			copies += 1
		}
	}
	if opt.mode == .Prefer_Native {check(evidence > 0, "track metadata")}
	check(direct+copies == n && p.wrapper_made == direct && p.mapping_attempts == direct &&
	      p.locks == copies && p.unlocks == copies && p.base_reads == copies && p.upload_calls == copies &&
	      p.upload_bytes == copies*u64(4*size.x*size.y), "copy accounting")
	if copies == 0 {
		check(a.locks == 0 && a.base_reads == 0 && a.conversions == 0 && a.rgba_allocs == 0 &&
		      a.swizzles == 0 && a.row_copies == 0 && b.swizzles == 0 && b.row_copies == 0 &&
		      b.upload_peak_bytes == 0 && b.scratch_peak_bytes == 0 && a.cv_peak_bytes > 0, "direct CPU work")
	} else {
		check(a.locks > 0 && a.locks == a.unlocks && a.conversions == a.locks && a.row_copies > 0 &&
		      a.rgba_allocs == a.rgba_frees && a.rgba_peak_bytes > 0 && b.upload_peak_bytes > 0 &&
		      b.scratch_peak_bytes > 0 && b.swizzles == copies, "software control")
	}
	fmt.printfln("PATH %d %v %dx%d rotation=%d pitch=%d frames=%d direct=%d copy=%d upload=%d locks=%d",
	             opt.round,opt.mode,size.x,size.y,c.rotation,pitch,n,direct,copies,p.upload_bytes,a.locks)
	fmt.printfln("PEAK %d %v rgba=%d scratch=%d upload=%d cv=%d tickets=%d live=%d,%d,%d,%d,%d",
	             opt.round,opt.mode,a.rgba_peak_bytes,b.scratch_peak_bytes,b.upload_peak_bytes,combined_peak,
	             b.tickets_peak,a.rgba_live_bytes,b.scratch_live_bytes,b.upload_live_bytes,a.cv_live_bytes,b.tickets_live)
}

memory :: proc(f: ^gt.Fixture, opt: Options, point: string) {
	s := gt.memory(f)
	check(s.device_valid, "device memory")
	fmt.printfln("DEVICE %d %v %s bytes=%d",opt.round,opt.mode,point,s.device_allocated)
}

run :: proc(f: ^gt.Fixture, c: Clip, opt: Options) {
	av.reset_counters()
	vs.reset_counters()
	pb.reset_counters()
	memory(f,opt,"before")
	when MEMORY_PROFILE {observe(f,opt,-1,"before")}
	size := dimensions(c,opt)
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	check(rich.buffer_init(&buf,"film") == .None,"buffer")
	defer rich.buffer_destroy(&buf)
	id, err := rich.append_element(&store,&buf,.Block,rich.Video{src = c.path},rich.clamp_metrics(320,192,192))
	check(err == .None,"video")
	out := mp.Output{rate = {true,10}}
	if opt.resize.x > 0 {out.w, out.h = {true,u32(size.x)}, {true,u32(size.y)}}
	session: mp.Session
	check(mp.session_init_manual(&session,av.source_with_mode(opt.mode),out,context.allocator) == .None,"session")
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
	color: gt.Color
	check(gt.make_color(f,&color,size,.Shared) == .Ok,"target")
	when MEMORY_PROFILE {observe(f,opt,-1,"target")}
	check(mp.play(&session).kind == .OK,"play")
	j, status := mp.take_work(&session)
	check(status.kind == .OK,"job")
	action := mp.job_advance(&j,{kind = .Start},nil)
	check(action.kind == .Open && action.slot == 0,"open")
	stream, oe := j.source.open(j.source.ctx,j.path,j.request.info,action.slot,j.token)
	check(oe == .None,"stream")
	when MEMORY_PROFILE {observe(f,opt,-1,"stream")}
	action = mp.job_advance(&j,{kind = .Opened},nil)
	timings := make([]Timing,2*c.samples)
	defer delete(timings)
	prev: vs.Result
	for &t,i in timings {
		if i == len(timings)/2 {memory(f,opt,"during")}
		check(action.kind == .Read,"read")
		now := u64(i)*100
		start := time.tick_now()
		item := stream.next(stream.ctx,j.token)
		if item.kind != .Frame || item.frame.slot != u64(i) {fmt.eprintln("unexpected item",i,item.kind,item.err,item.frame.slot)}
		check(item.kind == .Frame && item.frame.slot == u64(i),"frame")
		action = mp.job_advance(&j,{kind = .Item,item = .Frame,elapsed_ms = now},&item.frame)
		check(action.kind == .Show,"show")
		ev := mp.job_event(&j,{},.None)
		check(mp.deliver(&session,&ev).accepted,"delivery")
		t.decode = i64(time.tick_diff(start,time.tick_now()))
		when MEMORY_PROFILE {observe(f,opt,i,"delivered")}
		if !draw(f,&b,&color,c,opt,i,&t,&prev) {
			fmt.eprintln("frame",i,opt.mode,size,c.rotation)
			check(false,"draw")
		}
		action = mp.job_advance(&j,{kind = .Ack,accepted = true,elapsed_ms = now},nil)
		t.total = i64(time.tick_diff(start,time.tick_now()))
	}
	check(action.kind == .Read && stream.next(stream.ctx,j.token).kind == .EOF,"EOF")
	action = mp.job_advance(&j,{kind = .Item,item = .EOF,elapsed_ms = u64(len(timings))*100},nil)
	check(action.kind == .Close,"close")
	stream.close(stream.ctx)
	when MEMORY_PROFILE {observe(f,opt,-1,"decoder_closed")}
	action = mp.job_advance(&j,{kind = .Done,elapsed_ms = u64(len(timings))*100},nil)
	check(action.kind == .Finish,"finish")
	end := mp.job_event(&j,{},.None)
	check(mp.deliver(&session,&end).accepted,"terminal event")
	mp.job_release(&j)
	check(vs.destroy(&b) == .Ok,"bridge teardown")
	when MEMORY_PROFILE {observe(f,opt,-1,"bridge_destroyed")}
	check(gt.release_color(&color) == .Ok,"target teardown")
	when MEMORY_PROFILE {observe(f,opt,-1,"target_released")}
	mp.dispose(&session)
	check(mp.join_destroy(&session).kind == .OK,"join")
	when MEMORY_PROFILE {observe(f,opt,-1,"joined")}
	memory(f,opt,"after")
	audit(c,opt,size,len(timings),storage_peak(timings))
	if !opt.validate && !MEMORY_PROFILE {
		for t,i in timings {
			if i < opt.warmup {continue}
			fmt.printfln("TIME %d %v %d %d %d %d %d",opt.round,opt.mode,i,t.decode,t.encode,t.completion,t.total)
		}
	}
}
