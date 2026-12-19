#+build darwin
package main

import "base:intrinsics"
import "core:fmt"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"
import win "../../vendor/gekko/window"
import gm "../../vendor/gekko/gpu"

Case :: struct {
	w: win.Window,
	fake: win.Fake,
	original: win.Backend,
	lock: sync.Mutex,
	journal: ^os.File,
	seq: int,
	ready: bool,
	active_frame: u32,
	timer: ^NS.Timer,
	block: ^NS.Block,
	stop: u32,
}

note :: proc(c: ^Case, event: string) {
	sync.mutex_lock(&c.lock)
	defer sync.mutex_unlock(&c.lock)
	c.seq += 1
	line := fmt.tprintf("%s %s %d %d %d %s\n",os.args[1],os.args[2],os.get_pid(),c.seq,time.tick_now()._nsec,event)
	n, err := os.write_string(c.journal,line)
	if err != nil || n != len(line) || os.sync(c.journal) != nil {os.exit(71)}
}

require :: proc(ok: bool, loc := #caller_location) {
	if !ok {fmt.eprintln("drain fixture failed",loc);os.exit(72)}
}

probe_tick :: proc "c" (data: rawptr,timer: ^NS.Timer) {
	w := (^win.Window)(data)
	context = w.ctx
	if !win.deliverable(w) {return}
	c := (^Case)(w.user)
	if c.active_frame != 0 && win.gpu_snapshot(w).completed >= c.active_frame && os.exists("activated") {
		win.request_close(w)
	} else {
		win.request_display(w)
	}
}

probe_init :: proc(w: ^win.Window, user: rawptr, _: win.Native, _: ^gm.Renderer) -> bool {
	c := (^Case)(user)
	c.block = NS.Block_createLocalWithParam(w,probe_tick)
	require(c.block != nil)
	c.timer = NS.Timer.scheduledTimerWithTimeInterval_repeats_block(0.025,true,auto_cast c.block)
	require(c.timer != nil)
	c.timer->retain()
	return true
}

probe_close :: proc(w: ^win.Window, user: rawptr, _: win.Native, _: win.Reason) {
	c := (^Case)(user)
	c.timer->invalidate()
	c.timer->release()
	c.block->release()
}

probe_draw :: proc(w: ^win.Window, user: rawptr, f: win.Frame) -> bool {
	c := (^Case)(user)
	if !c.ready {
		note(c,"probe.ready")
		c.ready = true
	}
	if c.active_frame == 0 && os.exists("activated") && bool(win.native_window(w)->isKeyWindow()) &&
	   bool(AK.RunningApplication.currentApplication()->isActive()) {
		note(c,"probe.active")
		c.active_frame = f.sequence
	}
	return true
}

fault_init :: proc(w: ^win.Window, user: rawptr, _: win.Native, _: ^gm.Renderer) -> bool {
	note((^Case)(user),"fault.init")
	return true
}

fault_close :: proc(w: ^win.Window, user: rawptr, _: win.Native, _: win.Reason) {
	c := (^Case)(user)
	note(c,"fault.close")
	require(win.gpu_snapshot(w).settled && w.drain_timed_out)
	note(c,"fault.close_return")
}

fault_loop :: proc(w: ^win.Window, f: ^win.Fake) {
	c := (^Case)(f.user)
	require(w.loop_active && w.phase == .Live && f.counts[.Front] == 1 && f.counts[.Run_Loop] == 1)
	note(c,"fault.loop")
	require(win.window_frame_cycle(w) == .Submitted && f.counts[.Frame_Commit] == 1)
	debt(c,"fault.submit")
	win.window_request_close(w)
}

debt :: proc(c: ^Case, name: string) {
	s := win.gpu_snapshot(&c.w)
	require(s.submitted == 1 && s.finished == 0 && s.failed == 0 && !s.settled)
	note(c,fmt.tprintf("%s.%d.%d.%d",name,s.submitted,s.finished,s.failed))
}

detach :: proc(b: ^win.Backend,w: ^win.Window) {
	c := (^Case)(w.user)
	note(c,"fault.detach")
	require(!w.loop_active)
	c.original.detach(b,w)
	note(c,"fault.detached")
}

close_native :: proc(b: ^win.Backend,w: ^win.Window) {
	c := (^Case)(w.user)
	note(c,"fault.native")
	c.original.close_native(b,w)
}

release :: proc(b: ^win.Backend,w: ^win.Window,slot: win.Slot) {
	c := (^Case)(w.user)
	note(c,fmt.tprintf("fault.release.%v",slot))
	c.original.release(b,w,slot)
}

// Only touch the public atomic GPU counters from the observer. The supervisor
// creates the request after sampling the owner's actual blocking drain.
observer :: proc(data: rawptr) {
	c := (^Case)(data)
	start := time.tick_now()
	for intrinsics.atomic_load(&c.stop) == 0 {
		if os.exists("snapshot") {
			debt(c,"fault.overdue")
			if os.args[1] == "late" {
				note(c,"fault.complete")
				win.fake_complete(&c.w,true)
			}
			return
		}
		require(time.tick_diff(start,time.tick_now()) < 50*time.Second)
		time.sleep(10*time.Millisecond)
	}
}

main :: proc() {
	require(win.DRAIN_DEADLINE_NS == 5_000_000_000)
	require(len(os.args)==3 && (os.args[1]=="late" || os.args[1]=="permanent"))
	c: Case
	file,err := os.create("events")
	require(err == nil)
	c.journal = file
	defer os.close(file)
	note(&c,"probe.start")
	cfg := win.Config{title="Emaki drain verification",width=320,height=180,activate=false}
	result := win.run(cfg,{init=probe_init,draw=probe_draw,close=probe_close},&c)
	require(win.result_ok(result) && c.active_frame != 0 && result.gpu.settled && result.gpu.completed >= c.active_frame)
	note(&c,"probe.settled")
	win.fake_init(&c.fake)
	defer win.fake_destroy(&c.fake)
	f := &c.fake
	f.user,f.loop_script = &c,fault_loop
	c.original = f.b
	f.b.detach,f.b.close_native,f.b.release = detach,close_native,release
	cfg.backend = &f.b
	hooks := win.Hooks{init=fault_init,close=fault_close,
		draw=proc(_: ^win.Window,_: rawptr,_: win.Frame) -> bool {return true}}
	require(win.window_begin(&c.w,cfg,hooks,&c,&f.b))
	th := thread.create_and_start_with_data(&c,observer)
	win.window_run_session(&c.w)
	note(&c,"fault.return")
	intrinsics.atomic_store(&c.stop,1)
	thread.join(th)
	thread.destroy(th)
	res := win.window_result(&c.w)
	require(os.args[1]=="late" && res.failure == .Drain_Timeout && res.gpu.settled &&
	        res.gpu.finished == 1 && res.gpu.completed == 1 && f.counts[.Release] == 5)
	note(&c,"fault.timeout_settled")
}
