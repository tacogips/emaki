#+build darwin
// A finite client exercising the public composer on an AppKit window. The
// timer stands in for a host's model updates. No network or files are used.
package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:time"
import NS "core:sys/darwin/Foundation"
import sc "emaki:stream_composer"
import win "../../../vendor/gekko/window"
import gpu "../../../vendor/gekko/gpu"
import ime "../../../vendor/gekko/ime"

Host :: struct {
	ctx: runtime.Context,
	c: sc.Composer,
	w: ^win.Window,
	timer: ^NS.Timer,
	block: ^NS.Block,
	ticket: sc.Frame_Ticket,
	sequence: u32,
	sent,shown,discarded,phase,ticks: int,
	deferred,failed,attached,closed: bool,
	reply: u64,
}

submitted :: proc(user: rawptr,event: sc.Event) {
	h := (^Host)(user)
	d,e := sc.draft(&h.c)
	v,found,err := sc.history_by_id(&h.c,event.id)
	h.failed = h.failed || e != .None || d.text != "" || err != .None || !found ||
	           v.content != event.text || event.text != "こんにちは" || event.id != 0
	h.sent += 1
}

released :: proc(user: rawptr,seq: u32,executed: bool) {
	h := (^Host)(user)
	if seq != h.sequence {h.failed = true}
	if executed {h.shown += 1} else {h.discarded += 1}
	h.ticket = 0
}

init_window :: proc(w: ^win.Window,user: rawptr,native: win.Native,r: ^gpu.Renderer) -> bool {
	h := (^Host)(user)
	h.w = w
	if sc.attach_renderer(&h.c,r) != .None {return false}
	h.attached = true
	h.block = NS.Block_createLocalWithParam(h,tick)
	if h.block == nil {return false}
	h.timer = NS.Timer.scheduledTimerWithTimeInterval_repeats_block(0.016,true,auto_cast h.block)
	if h.timer == nil {return false}
	h.timer->retain()
	win.request_display(w)
	return true
}

// Only reconcile outside the issuing draw. A missing callback by itself is
// insufficient evidence that a command buffer was discarded.
reconcile :: proc(h: ^Host,submitted_count: u32) -> sc.Error {
	if h.ticket == 0 {return .None}
	if h.sequence > submitted_count {return sc.discard_frame(&h.c,h.ticket)}
	return sc.service(&h.c)
}

refresh_geometry :: proc(h: ^Host) -> bool {
	m,ok := win.current_metrics(h.w)
	if !ok {return false}
	box := gpu.Rect{0,0,m.width,m.height}
	return sc.configure(&h.c,box,box,m,true).err == .None
}

on_pointer :: proc(w: ^win.Window,user: rawptr,event: win.Pointer) {
	h := (^Host)(user)
	if !h.attached || !refresh_geometry(h) {return}
	r := sc.pointer(&h.c,event)
	if r.err != .None {h.failed = true}
	if r.redraw {win.request_display(w)}
}

on_scroll :: proc(w: ^win.Window,user: rawptr,event: win.Scroll) {
	h := (^Host)(user)
	if !h.attached || !refresh_geometry(h) {return}
	r := sc.scroll(&h.c,event)
	if r.err != .None {h.failed = true}
	if r.redraw {win.request_display(w)}
}

draw :: proc(w: ^win.Window,user: rawptr,f: win.Frame) -> bool {
	h := (^Host)(user)
	if f.sequence == 0 {return false}
	status := reconcile(h,f.sequence-1)
	if status == .Busy {h.deferred = true;return win.defer_frame(w)}
	if status != .None {return false}
	m := f.metrics
	box := gpu.Rect{0,0,m.width,m.height}
	if sc.configure(&h.c,box,box,m,true).err != .None {return false}
	ticket,e := sc.encode_frame(&h.c,f)
	if e == .Busy {h.deferred = true;return win.defer_frame(w)}
	if e != .None {fmt.eprintln("encode",e);return false}
	h.ticket,h.sequence,h.deferred = ticket,f.sequence,false
	return true
}

advance :: proc(h: ^Host) -> bool {
	c := &h.c
	switch h.phase {
	case 0:
		r := sc.deliver(c,.Mark,"こんにち",{4,0},ime.MISSING)
		if r.err != .None || sc.key(c,"enter",{.Command}).submitted {return false}
	case 1:
		if sc.deliver(c,.Insert,"こんにちは",ime.MISSING,ime.MISSING).err != .None {return false}
		if !sc.key(c,"enter",{.Command}).submitted || h.sent != 1 {return false}
		id,e := sc.start_stream(c)
		if e != .None || id != 1 {return false}
		h.reply = id
	case 2,3:
		part := "Hello, " if h.phase == 2 else "世界"
		ok,e := sc.append_stream(c,h.reply,part)
		if !ok || e != .None {return false}
	case 4:
		ok,e := sc.finish_stream(c,h.reply)
		if !ok || e != .None || !sc.insert_text(c,"次の質問").changed {return false}
	case 5:
		v,ok,e := sc.history_at(c,1)
		d,de := sc.draft(c)
		if !ok || e != .None || v.streaming || v.content != "Hello, 世界" ||
		   de != .None || d.text != "次の質問" {return false}
		h.phase += 1
		win.request_close(h.w)
		return true
	}
	h.phase += 1
	win.request_display(h.w)
	return true
}

tick :: proc "c" (user: rawptr,timer: ^NS.Timer) {
	h := (^Host)(user)
	context = h.ctx
	NS.scoped_autoreleasepool()
	h.ticks += 1
	if h.ticks > 1200 || h.failed {
		h.failed = true
		win.request_close(h.w)
		return
	}
	e := reconcile(h,win.gpu_snapshot(h.w).submitted)
	if e == .Busy {return}
	if e != .None {h.failed = true;return}
	if h.deferred {win.request_display(h.w);return}
	if h.shown > h.phase && !advance(h) {h.failed = true}
}

close_window :: proc(w: ^win.Window,user: rawptr,native: win.Native,reason: win.Reason) {
	h := (^Host)(user)
	if h.timer != nil {
		h.timer->invalidate()
		h.timer->release()
	}
	if h.block != nil {h.block->release()}
	if h.attached {
		e := reconcile(h,win.gpu_snapshot(w).submitted)
		for i := 0; e == .Busy && i < 2000; i += 1 {
			time.sleep(time.Millisecond)
			e = sc.service(&h.c)
		}
		if e != .None || sc.detach_renderer(&h.c) != .None {h.failed = true}
	}
	h.closed = true
}

run :: proc(mode: sc.Mode) -> bool {
	h := Host{ctx=context}
	o := sc.Options{mode=mode,user=&h,sink=submitted,release_frame=released}
	if sc.init(&h.c,o,context.allocator,context.allocator) != .None {return false}
	result := win.run({title="Emaki • Stream Composer",width=520,height=280,activate=true},
	                  {init=init_window,draw=draw,pointer=on_pointer,scroll=on_scroll,close=close_window},&h)
	err := sc.destroy(&h.c)
	fmt.println(mode,"phases",h.phase,"events",h.sent,"presented",h.shown,
	            "discarded",h.discarded,"gpu",result.gpu,"closed",h.closed,"destroy",err)
	if !win.result_ok(result) {fmt.eprintln(result.failure,win.result_diag(&result))}
	return !h.failed && h.closed && h.phase == 6 && h.sent == 1 && h.shown >= 6 &&
	       u32(h.shown) == result.gpu.submitted && win.result_ok(result) && err == .None
}

main :: proc() {
	if len(os.args) != 2 || (os.args[1] != "code" && os.args[1] != "rich") {
		fmt.eprintln("usage: composer code|rich")
		os.exit(2)
	}
	if !run(.Rich if os.args[1] == "rich" else .Code) {os.exit(1)}
}
