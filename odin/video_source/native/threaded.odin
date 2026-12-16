#+build darwin
package main

import "core:fmt"
import "core:time"
import mp "../../media_playback"
import av "../../media_playback/avfoundation"
import "../../rich"
import v "../validation"
import vs ".."
import gt "../../../vendor/gekko/gputest"
import pb "../../../vendor/gekko/pixel_buffer"

idle :: proc(s: ^mp.Session) {
	for _ in 0 ..< 10000 {
		_ = mp.pump(s)
		if mp.snapshot(s).phase == .Idle {return}
		time.sleep(time.Millisecond)
	}
	v.check(false,"session idle deadline")
}

join :: proc(s: ^mp.Session) {
	for _ in 0 ..< 10000 {
		st := mp.join_destroy(s)
		if st.kind == .OK {return}
		v.check(st.kind == .Busy,"join status")
		time.sleep(time.Millisecond)
	}
	v.check(false,"join deadline")
}

Flight :: struct {
	color: gt.Color,
	cmd: gt.Command,
	result: vs.Result,
}

begin :: proc(x: ^Flight, f: ^gt.Fixture, b: ^vs.Bridge, size: [2]int) {
	v.check(gt.make_color(f,&x.color,size,.Shared) == .Ok,"color")
	v.check(gt.begin(f,&x.cmd,&x.color,size) == .Ok,"begin")
	_, status := gt.open(&x.cmd,.Clear,{1,1,1,1})
	v.check(status == .Ok && gt.end(&x.cmd) == .Ok,"clear")
	x.result = vs.encode(b,gt.handle(&x.cmd),gt.target(&x.color))
	v.check(x.result.gpu == .Ok && x.result.playback.kind == .OK && x.result.phase == .Bound &&
	        x.result.receipt.route == .Native_Direct,"bound direct")
	v.check(gt.stage_bgra(&x.cmd,size) == .Ok && vs.current(b,x.result.receipt),"stage")
}

finish :: proc(x: ^Flight, b: ^vs.Bridge, clip: v.Clip, publish: bool) {
	v.check(gt.wait(&x.cmd) == .Ok,"wait")
	data, status := gt.take_bgra(&x.cmd)
	defer delete(data)
	v.check(gt.close(&x.cmd) == .Ok,"close command")
	retired, allowed := vs.poll(b,x.result.receipt)
	v.check(retired == .Ok && allowed == publish,"publication")
	v.check(gt.release_color(&x.color) == .Ok,"release target")
	v.check(status == .Ok && v.check_pixels(data,clip.size,clip,int(x.result.info.slot)),"threaded readback")
}

play :: proc(f: ^gt.Fixture, bridge: ^vs.Bridge, s: ^mp.Session, clip: v.Clip) {
	v.check(mp.play(s).kind == .OK,"play")
	last: vs.Result
	count, repeated := 0,0
	for _ in 0 ..< 15000 {
		_ = mp.pump(s)
		snap := mp.snapshot(s)
		// Resume preserves the old slot for UI state until this request acknowledges a new display.
		if snap.last_ack.present && snap.shown_slot == snap.last_ack && (count == 0 || snap.shown_slot.value != last.info.slot) {
			x: Flight
			begin(&x,f,bridge,clip.size)
			info := x.result.info
			v.check(info.slot == snap.shown_slot.value && info.pts_ms == info.slot*100 && info.slot < 8,"slot/time")
			if count > 0 {
				v.check(info.slot > last.info.slot && info.emission_id != last.info.emission_id &&
				        x.result.receipt.ticket != last.receipt.ticket,"fresh emission and ticket")
				if info.slot/2 == last.info.slot/2 {
					v.check(info.backing_serial == last.info.backing_serial,"repeat serial")
					repeated += 1
				}
			}
			v.check(gt.commit(&x.cmd) == .Ok,"play submit")
			finish(&x,bridge,clip,true)
			last = x.result
			count += 1
		}
		if snap.phase == .Idle {
			v.check(count > 0 && snap.shown_slot.present && snap.shown_slot.value == 7,"play end")
			fmt.printfln("THREADED shown=%d repeated=%d last=7",count,repeated)
			return
		}
		time.sleep(time.Millisecond)
	}
	v.check(false,"play deadline")
}

threaded :: proc(f: ^gt.Fixture, a,b: v.Clip, lifetime: bool) {
	av.reset_counters()
	vs.reset_counters()
	pb.reset_counters()
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	text: rich.Text_Buffer
	v.check(rich.buffer_init(&text,"movies") == .None,"text")
	defer rich.buffer_destroy(&text)
	metrics := rich.clamp_metrics(320,192,192)
	aid, ae := rich.append_element(&store,&text,.Block,rich.Video{src = a.path},metrics)
	bid, be := rich.append_element(&store,&text,.Block,rich.Video{src = b.path},metrics)
	v.check(ae == .None && be == .None,"rows")
	s: mp.Session
	v.check(mp.session_init(&s,av.source_with_mode(.Prefer_Native),{rate = {true,10}},context.allocator) == .None,"threaded session")
	v.check(mp.bind(&s,&store,aid) == .None,"bind A")
	idle(&s)
	view, found := rich.playback(&store,aid)
	v.check(found && view.state == .Ready && view.rate == 10,"ready")
	bridge: vs.Bridge
	v.check(vs.init(&bridge,&s,gt.renderer(f),2,context.allocator) == .Ok,"bridge")
	if !lifetime {
		pause_active(f,&bridge,&s,a)
		play(f,&bridge,&s,a)
	}
	v.check(mp.seek_ms(&s,0).kind == .OK,"seek first")
	idle(&s)
	v.check(mp.pause(&s).kind == .OK,"pause")
	wait_closed(&s)
	first: Flight
	begin(&first,f,&bridge,a.size)
	v.check(gt.commit(&first.cmd) == .Ok,"submit first")
	if lifetime {
		v.check(first.result.info.slot == 0,"first slot")
		e0, ok0 := vs.event_at(0)
		e1, ok1 := vs.event_at(1)
		e2, ok2 := vs.event_at(2)
		v.check(ok0 && ok1 && ok2 && e0.kind == .BeforeAcquire && e1.kind == .AfterAcquire &&
		        e2.kind == .ConsumerDrop && e0.input_retained == 0 && e1.input_retained == 1 &&
		        e1.input_released == 0 && e2.input_released == 0 && e2.input_retained == 1 &&
		        e0.image != 0 && e0.image == e1.image && e1.image == e2.image,"pool retain before drop")
		v.check(av.counters().released == 0 && !mp.snapshot(&s).consumer_held,"display owns backing")
		mp.dispose(&s)
		join(&s)
		v.check(av.counters().released == 1 && av.native_balance() == 0 && pb.counters().input_released == 0,
		        "provider released while pool owns image")
		finish(&first,&bridge,a,false)
		v.check(pb.counters().input_released == 1,"pool released after poll")
	} else {
		second: Flight
		begin(&second,f,&bridge,a.size)
		v.check(vs.encode(&bridge,gt.handle(&second.cmd),gt.target(&second.color)).gpu == .Full,"full pool")
		v.check(gt.commit(&second.cmd) == .Ok,"submit second")
		finish(&second,&bridge,a,true)
		retry: Flight
		begin(&retry,f,&bridge,a.size)
		v.check(gt.discard(&retry.cmd) == .Ok && vs.discarded(&bridge,retry.result.receipt) == .Ok,"discard")
		v.check(gt.release_color(&retry.color) == .Ok,"discard release")
		v.check(mp.play(&s).kind == .OK,"resume")
		v.check(mp.seek_ms(&s,400).kind == .OK && mp.seek_ms(&s,200).kind == .OK,"burst seek")
		v.check(mp.bind(&s,&store,bid) == .None && mp.bind(&s,&store,aid) == .None,"burst bind")
		finish(&first,&bridge,a,false)
		v.check(mp.bind(&s,&store,bid) == .None,"final B")
		idle(&s)
		v.check(mp.seek_ms(&s,0).kind == .OK,"B seek")
		idle(&s)
		last: Flight
		begin(&last,f,&bridge,b.size)
		v.check(gt.commit(&last.cmd) == .Ok,"B submit")
		finish(&last,&bridge,b,true)
		held, hs := mp.acquire_frame(&s)
		v.check(hs.kind == .OK,"held")
		mp.dispose(&s)
		v.check(mp.join_destroy(&s).kind == .Busy,"consumer blocks join")
		read_held(f,&bridge,held,b)
		mp.release_frame(&held)
		join(&s)
	}
	v.check(vs.destroy(&bridge) == .Ok,"destroy bridge")
	p, dec, counts := pb.counters(), av.counters(), vs.counters()
	v.check(av.native_balance() == 0 && dec.live_readers == 0 && dec.retained == dec.released && dec.emissions == dec.emission_drops &&
	        dec.cv_live_bytes == 0 && dec.storage_errors == 0 && dec.event_overflow == 0 &&
	        dec.locks == 0 && p.locks == 0 && p.upload_calls == 0 && p.input_retained == p.input_released &&
	        p.wrapper_made == p.wrapper_released && counts.tickets_live == 0,"drain")
	fmt.printfln("PASS threaded lifetime=%v imports=%d peak=%d",lifetime,p.input_retained,counts.tickets_peak)
}
