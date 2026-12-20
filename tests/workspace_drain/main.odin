#+build darwin
package main

import "base:intrinsics"
import "base:runtime"
import ObjC "core:sys/darwin/ObjectiveC"
import "core:fmt"
import NS "core:sys/darwin/Foundation"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"
import win "../../vendor/gekko/window"
import gm "../../vendor/gekko/gpu"

foreign import libc "system:c"
foreign libc {
 backtrace :: proc "c" (buffer: ^rawptr, size: i32) -> i32 ---
 pthread_main_np :: proc "c" () -> i32 ---
}

Id :: ^NS.Object
observer_case: ^Case

// This state belongs only to the thread that runs the fault session.
@(thread_local) timing: Timing
Timing :: struct {
	c: ^Case,
	owner: int,
	armed, detached, busy, open, entered, polled, timed_out: bool,
	entry, poll_tick, poll_wall, timeout_tick, timeout_wall: i64,
}

@(instrumentation_enter)
instrumentation_enter :: proc "contextless" (addr, site: rawptr, loc: runtime.Source_Code_Location) {
	if !timing.armed || timing.busy {return}
	if addr != rawptr(win.window_drain_blocking) && addr != rawptr(win.window_drain_done) && addr != rawptr(win.window_drain_timeout) {return}
	timing.busy = true
	context = runtime.default_context()
	if int(sync.current_thread_id()) != timing.owner {os.exit(73)}
	if addr == rawptr(win.window_drain_blocking) {
		if !timing.detached || timing.entered {os.exit(73)}
		timing.entered, timing.open = true, true
		timing.entry = time.tick_now()._nsec
	} else if timing.open && addr == rawptr(win.window_drain_done) {
        if !timing.polled {
            timing.polled = true
            timing.poll_tick = time.tick_now()._nsec
            timing.poll_wall = time.now()._nsec
            capture_backtrace(timing.c, 1)
        } else if _, claimed := intrinsics.atomic_compare_exchange_strong(&timing.c.backtrace_request, 1, 2); claimed {
            capture_backtrace(timing.c, 2)
        }
	} else if timing.open && addr == rawptr(win.window_drain_timeout) {
		if !timing.polled || timing.timed_out {os.exit(73)}
		timing.timed_out = true
		timing.timeout_tick = time.tick_now()._nsec
		timing.timeout_wall = time.now()._nsec
		note(timing.c, fmt.tprintf("fault.timing.%d.%p.%p.%p.%d.%d.%d.%d.%d", timing.owner, rawptr(win.window_drain_blocking), rawptr(win.window_drain_done), rawptr(win.window_drain_timeout), timing.entry, timing.poll_tick, timing.poll_wall, timing.timeout_tick, timing.timeout_wall))
	}
	timing.busy = false
}

@(instrumentation_exit)
instrumentation_exit :: proc "contextless" (addr, site: rawptr, loc: runtime.Source_Code_Location) {
	if !timing.armed || timing.busy || addr != rawptr(win.window_drain_blocking) {return}
	timing.busy = true
	context = runtime.default_context()
	if !timing.open || !timing.timed_out {os.exit(73)}
	timing.open = false
	timing.busy = false
}

Case :: struct {
 baseline: i32,
 monitor_failed: bool,
	w: win.Window,
	fake: win.Fake,
	original: win.Backend,
	lock: sync.Mutex,
	journal: ^os.File,
	seq: int,
	ready: bool,
	active_frame: u32,
	candidate: u32,
	close_authorized: bool,
	closes: int,
	timer: ^NS.Timer,
	block: ^NS.Block,
	stop: u32,
    backtrace_request: u32,
}

// Called only by the owner while the blocking drain is open and hooks are guarded.
capture_backtrace :: proc(c: ^Case, which: int) {
    pcs: [128]rawptr
    start_tick := time.tick_now()._nsec
    start_wall := time.now()._nsec
    count := backtrace(&pcs[0], len(pcs))
    end_tick := time.tick_now()._nsec
    end_wall := time.now()._nsec
    if count <= 0 || count >= len(pcs) {os.exit(73)}
    event := fmt.tprintf("fault.backtrace.%d.%d.%d.%d.%d.%d", which, timing.owner, start_tick, start_wall, end_tick, end_wall)
    for i in 0..<int(count) {
        event = fmt.tprintf("%s.%p", event, pcs[i])
    }
    note(c, event)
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

front :: proc() -> i32 {
 ws := intrinsics.objc_send(Id, Id(intrinsics.objc_find_class("NSWorkspace")), "sharedWorkspace")
 app := intrinsics.objc_send(Id, ws, "frontmostApplication")
 if app == nil {return 0}
 return intrinsics.objc_send(i32, app, "processIdentifier")
}

sample :: proc(c: ^Case, label: string) {
 pid := front()
 note(c, fmt.tprintf("probe.front.%s.%d", label, pid))
 if pid != c.baseline || pid == i32(os.get_pid()) {c.monitor_failed = true}
}

workspace_activation :: proc "c" (_: rawptr, _: ObjC.SEL, notification: rawptr) {
 context = runtime.default_context()
 c := observer_case
 if c == nil {return}
 info := intrinsics.objc_send(Id, Id(notification), "userInfo")
 key := NS.String.alloc()->initWithOdinString("NSWorkspaceApplicationKey")
 app := intrinsics.objc_send(Id, info, "objectForKey:", key)
 intrinsics.objc_send(nil, key, "release")
 if app == nil {
  note(c, "probe.workspace.missing")
  c.monitor_failed = true
 } else {
  pid := intrinsics.objc_send(i32, app, "processIdentifier")
  note(c, fmt.tprintf("probe.workspace.%d", pid))
  if pid != c.baseline || pid == i32(os.get_pid()) {c.monitor_failed = true}
 }
 sample(c, "workspace")
}

app_activation :: proc "c" (_: rawptr, _: ObjC.SEL, _: rawptr) {
 context = runtime.default_context()
 if observer_case != nil {
  note(observer_case, "probe.app.active")
  observer_case.monitor_failed = true
  sample(observer_case, "app")
 }
}

probe_tick :: proc "c" (data: rawptr,timer: ^NS.Timer) {
	w := (^win.Window)(data)
	context = w.ctx
	if !win.deliverable(w) {return}
	c := (^Case)(w.user)
 sample(c, "during")
	if c.active_frame != 0 {
		s := win.gpu_snapshot(w)
		if !c.close_authorized && s.settled && s.submitted == s.finished && s.finished == s.completed && s.completed >= c.active_frame && s.failed == 0 {
			c.close_authorized = true
			note(c,fmt.tprintf("probe.close_authorized.%d.%d.%d.%d.%d",c.active_frame,s.submitted,s.finished,s.completed,s.failed))
			win.request_close(w)
		}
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
	sample(c, "close")
	require(c.close_authorized && c.closes == 0)
	c.closes += 1
	note(c,"probe.close")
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
	require(c.candidate == 0)
	nw := win.native_window(w)
	nv := win.native_view(w)
	require(nw != nil && nv != nil)
	require(intrinsics.objc_send(bool, nw, "isKindOfClass:", intrinsics.objc_find_class("NSPanel")))
	if c.active_frame == 0 && intrinsics.objc_send(bool, nw, "isKeyWindow") &&
	   intrinsics.objc_send(rawptr, nw, "firstResponder") == rawptr(nv) {
		require(f.sequence > 0)
		c.candidate = f.sequence
	}
	return true
}

probe_disposition :: proc(user: rawptr, sequence: u32, committed: bool) {
	c := (^Case)(user)
	if c.candidate != 0 {
		require(c.candidate == sequence)
		if committed {
			c.active_frame = sequence
			note(c,fmt.tprintf("probe.owned_commit.%d",sequence))
		}
		c.candidate = 0
	}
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
	note(c,fmt.tprintf("fault.detached.%d.%d",time.tick_now()._nsec,time.now()._nsec))
	timing.detached = true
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
		if os.exists("backtrace") {
            intrinsics.atomic_compare_exchange_strong(&c.backtrace_request, 0, 1)
        }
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
	c.baseline = front()
 note(&c, fmt.tprintf("probe.baseline.%d", c.baseline))
 if c.baseline == i32(os.get_pid()) {c.monitor_failed = true}
 observer_case = &c
 cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "EmakiDrainObserver", 0)
 require(cls != nil)
 require(bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("workspaceActivated:"), auto_cast workspace_activation, "v@:@")))
 require(bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("appActivated:"), auto_cast app_activation, "v@:@")))
 ObjC.objc_registerClassPair(cls)
 notification_observer := intrinsics.objc_send(Id, Id(cls), "new")
 ws := intrinsics.objc_send(Id, Id(intrinsics.objc_find_class("NSWorkspace")), "sharedWorkspace")
 center := intrinsics.objc_send(Id, ws, "notificationCenter")
 local_center := intrinsics.objc_send(Id, Id(intrinsics.objc_find_class("NSNotificationCenter")), "defaultCenter")
 workspace_name := NS.String.alloc()->initWithOdinString("NSWorkspaceDidActivateApplicationNotification")
 app_name := NS.String.alloc()->initWithOdinString("NSApplicationDidBecomeActiveNotification")
 require(notification_observer != nil && ws != nil && center != nil && local_center != nil && workspace_name != nil && app_name != nil)
 intrinsics.objc_send(nil, center, "addObserver:selector:name:object:", notification_observer, ObjC.sel_registerName("workspaceActivated:"), workspace_name, rawptr(nil))
 intrinsics.objc_send(nil, local_center, "addObserver:selector:name:object:", notification_observer, ObjC.sel_registerName("appActivated:"), app_name, rawptr(nil))
 sample(&c, "registration")
 cfg := win.Config{title="Emaki drain verification",width=320,height=180,utility_panel=true,activate=false}
	result := win.run(cfg,{init=probe_init,draw=probe_draw,disposition=probe_disposition,close=probe_close},&c)
	sample(&c, "after")
 intrinsics.objc_send(nil, center, "removeObserver:", notification_observer)
 intrinsics.objc_send(nil, local_center, "removeObserver:", notification_observer)
 observer_case = nil
 intrinsics.objc_send(nil, notification_observer, "release")
 intrinsics.objc_send(nil, workspace_name, "release")
 intrinsics.objc_send(nil, app_name, "release")
 require(!c.monitor_failed)
 require(win.result_ok(result) && c.active_frame != 0 && c.close_authorized && c.closes == 1 &&
	        result.gpu.settled && result.gpu.submitted == result.gpu.finished &&
	        result.gpu.finished == result.gpu.completed && result.gpu.completed >= c.active_frame && result.gpu.failed == 0)
	note(&c,fmt.tprintf("probe.settled.%d.%d.%d.%d.%d",c.active_frame,result.gpu.submitted,result.gpu.finished,result.gpu.completed,result.gpu.failed))
	win.fake_init(&c.fake)
	defer win.fake_destroy(&c.fake)
	f := &c.fake
	f.user,f.loop_script = &c,fault_loop
	c.original = f.b
	f.b.detach,f.b.close_native,f.b.release = detach,close_native,release
	cfg.utility_panel = false
	cfg.backend = &f.b
	hooks := win.Hooks{init=fault_init,close=fault_close,
		draw=proc(_: ^win.Window,_: rawptr,_: win.Frame) -> bool {return true}}
	require(win.window_begin(&c.w,cfg,hooks,&c,&f.b))
	th := thread.create_and_start_with_data(&c,observer)
	require(pthread_main_np() == 1)
	note(&c, fmt.tprintf("fault.owner.%d", int(sync.current_thread_id())))
	timing = Timing{c=&c, owner=int(sync.current_thread_id()), armed=true}
	defer timing = {}
	win.window_run_session(&c.w)
	timing.armed = false
	require(timing.entered && timing.polled && timing.timed_out && !timing.open)
	note(&c,"fault.return")
	intrinsics.atomic_store(&c.stop,1)
	thread.join(th)
	thread.destroy(th)
	res := win.window_result(&c.w)
	require(os.args[1]=="late" && res.failure == .Drain_Timeout && res.gpu.settled &&
	        res.gpu.finished == 1 && res.gpu.completed == 1 && f.counts[.Release] == 5)
	note(&c,"fault.timeout_settled")
}
