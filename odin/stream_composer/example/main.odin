#+build darwin
// A finite client exercising the public composer on an AppKit window. The
// timer stands in for a host's model updates. No network or files are used.
package main

import "base:runtime"
import "base:intrinsics"
import AK "vendor:darwin/AppKit"
import "core:fmt"
import "core:strings"
import "core:os"
import "core:time"
import "core:mem"
import NS "core:sys/darwin/Foundation"
import sc "emaki:stream_composer"
import ed "emaki:editor"
import win "../../../vendor/gekko/window"
import gpu "../../../vendor/gekko/gpu"
import ime "../../../vendor/gekko/ime"

Host :: struct {
	ctx: runtime.Context,
	view: ^NS.Object,
	bound,active,vim: bool,
	fail_entry,tripped: bool,
	c: sc.Composer,
	w: ^win.Window,
	timer: ^NS.Timer,
	block: ^NS.Block,
	ticket: sc.Frame_Ticket,
	sequence, presented_sequence, restore_sequence: u32,
	sent,shown,discarded,phase,ticks: int,
	deferred,failed,attached,closed: bool,
	reply: u64,
	clipboard: string,
	track: mem.Tracking_Allocator,
}

// The finite probe uses a private clipboard so that its synthetic shortcuts do
// not overwrite the user's system pasteboard. The value outlives each callback.
clipboard_write :: proc(user: rawptr, value: string) -> bool {
	h := (^Host)(user)
	next, err := strings.clone(value,h.ctx.allocator)
	if err != nil {return false}
	delete(h.clipboard,h.ctx.allocator)
	h.clipboard = next
	return true
}

clipboard_read :: proc(user: rawptr) -> (string,bool,bool) {
	h := (^Host)(user)
	return h.clipboard,true,true
}

probe_allocator :: proc(data: rawptr,mode: runtime.Allocator_Mode,size,alignment: int,
                        old: rawptr,old_size: int,loc := #caller_location) -> ([]byte,runtime.Allocator_Error) {
	h := (^Host)(data)
	#partial switch mode {
	case .Alloc,.Alloc_Non_Zeroed,.Resize,.Resize_Non_Zeroed:
		if h.fail_entry && loc.procedure == "entry_new" && strings.has_suffix(loc.file_path,"/stream/stream.odin") {
			h.tripped = true
			return nil,.Out_Of_Memory
		}
	}
	a := h.ctx.allocator
	return a.procedure(a.data,mode,size,alignment,old,old_size,loc)
}

rollback_probe :: proc(h: ^Host) -> bool {
	before := ime.bound_session(h.view)
	if before == nil {return false}
	h.fail_entry = true
	r := sc.key(&h.c,"enter",{.Command})
	h.fail_entry = false
	d,e := sc.draft(&h.c)
	n,he := sc.history_count(&h.c)
	return h.tripped && r.err == .Allocation && !r.submitted && h.sent == 0 &&
	       e == .None && d.text == "こんにちは" && n == 0 && he == .None &&
	       ime.bound_session(h.view) == before &&
	       intrinsics.objc_send(NS._NSRange,h.view,"selectedRange").location == 5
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
	if executed {h.shown += 1; h.presented_sequence = seq} else {h.discarded += 1}
	h.ticket = 0
}

init_window :: proc(w: ^win.Window,user: rawptr,native: win.Native,r: ^gpu.Renderer) -> bool {
	h := (^Host)(user)
	h.w = w
	if sc.attach_renderer(&h.c,r) != .None {return false}
	h.attached = true
	if sc.attach_input(&h.c,w,native) != .None {return false}
	h.bound = true
	h.view = (^NS.Object)(native.view)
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
	return sc.configure(&h.c,box,box,m,h.active).err == .None
}

on_focus :: proc(w: ^win.Window,user: rawptr,active: bool) {
	h := (^Host)(user)
	h.active = active
	if h.bound && !h.closed {
		_ = refresh_geometry(h)
		win.request_display(w)
	}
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
	if sc.configure(&h.c,box,box,m,h.active).err != .None {return false}
	ticket,e := sc.encode_frame(&h.c,f)
	if e == .Busy {h.deferred = true;return win.defer_frame(w)}
	if e != .None {fmt.eprintln("encode",e);return false}
	h.ticket,h.sequence,h.deferred = ticket,f.sequence,false
	return true
}

native_text :: proc(h: ^Host,text: string,mark: bool) -> bool {
	obj := NS.String.alloc()->initWithBytes(raw_data(text),NS.UInteger(len(text)),NS.UTF8StringEncoding)
	if obj == nil {return false}
	defer obj->release()
	missing := NS._NSRange{NS.UInteger(ime.NOT_FOUND),0}
	if mark {
		intrinsics.objc_send(nil,h.view,"setMarkedText:selectedRange:replacementRange:",obj,NS._NSRange{4,0},missing)
	} else {
		intrinsics.objc_send(nil,h.view,"insertText:replacementRange:",obj,missing)
	}
	return intrinsics.objc_send(bool,h.view,"hasMarkedText") == mark && sc.input_error(&h.c) == .None
}

type_key :: proc(h: ^Host,chars: string,code: u16) -> bool {
	text := NS.String.alloc()->initWithBytes(raw_data(chars),NS.UInteger(len(chars)),NS.UTF8StringEncoding)
	if text == nil {return false}
	defer text->release()
	ev := AK.Event.keyEventWithType(.KeyDown,{},transmute(AK.EventModifierFlags)NS.UInteger(0),0,0,nil,text,text,false,code)
	if ev == nil {return false}
	intrinsics.objc_send(nil,h.view,"keyDown:",ev)
	return sc.input_error(&h.c) == .None
}

vim_probe :: proc(h: ^Host) -> bool {
	// Normal rejects unsolicited insertions. Insert accepts text. Escape
	// routes back to Normal where x is an edit rather than a literal.
	if !native_text(h,"blocked",false) || !type_key(h,"i",34) || !type_key(h,"a",0) {return false}
	d,e := sc.draft(&h.c)
	if e != .None || d.text != "a" {return false}
	if !type_key(h,"\x1b",53) || !type_key(h,"x",7) {return false}
	d,e = sc.draft(&h.c)
	if e != .None || d.text != "" {return false}
	if !type_key(h,"u",32) {return false}
	d,e = sc.draft(&h.c)
	if e != .None || d.text != "a" {return false}
	if !type_key(h,"x",7) || !type_key(h,"i",34) {return false}
	// Escape while marked belongs to the text system. The second Escape
	// leaves Insert. An unsolicited insertion must then be ignored.
	if !native_text(h,"こんにち",true) || !type_key(h,"\x1b",53) {return false}
	d,e = sc.draft(&h.c)
	if e != .None || d.marked || d.text != "" {fmt.eprintln("marked escape failed",d.marked,len(d.text));return false}
	if !type_key(h,"a",0) || !type_key(h,"\x1b",53) || !native_text(h,"blocked",false) {return false}
	d,e = sc.draft(&h.c)
	if e != .None || d.text != "a" {return false}
	return type_key(h,"x",7) && type_key(h,"i",34)
}


command_return :: proc(h: ^Host,repeated: bool,keypad := false) -> bool {
	text := "\x03" if keypad else "\r"
	obj := NS.String.alloc()->initWithBytes(raw_data(text),1,NS.UTF8StringEncoding)
	if obj == nil {return false}
	defer obj->release()
	flags := NS.UInteger(1<<20)
	if keypad {flags |= 1<<21}
	event := AK.Event.keyEventWithType(.KeyDown,{},transmute(AK.EventModifierFlags)flags,0,0,nil,obj,obj,repeated,76 if keypad else 36)
	if event == nil || !intrinsics.objc_send(bool,h.view,"performKeyEquivalent:",event) {return false}
	if keypad {
		if h.vim && !type_key(h,"i",34) {return false}
		if !type_key(h,"x",7) {return false}
	}
	intrinsics.objc_send(nil,h.view,"keyDown:",event)
	if keypad {
		d,e := sc.draft(&h.c)
		if e != .None || d.text != "x" {return false}
		intrinsics.objc_send(nil,h.view,"doCommandBySelector:",intrinsics.objc_find_selector("deleteBackward:"))
		d,e = sc.draft(&h.c)
		if e != .None || d.text != "" {return false}
	}
	return sc.input_error(&h.c) == .None
}

geometry_probe :: proc(h: ^Host,visible: bool) -> bool {
	range := NS._NSRange{1,0}
	actual: NS._NSRange
	rect := intrinsics.objc_send(NS.Rect,h.view,"firstRectForCharacterRange:actualRange:",range,&actual)
	if !visible {
		return rect == NS.Rect{} && actual.location == NS.UInteger(ime.NOT_FOUND)
	}
	if actual != range || rect.size.width <= 0 || rect.size.height <= 0 {
		fmt.eprintln("missing candidate rectangle",actual,rect,h.active,intrinsics.objc_send(NS._NSRange,h.view,"selectedRange"),sc.input_error(&h.c))
		return false
	}
	point := NS.Point{rect.origin.x+0.25,rect.origin.y+rect.size.height*0.5}
	hit := intrinsics.objc_send(NS.UInteger,h.view,"characterIndexForPoint:",point)
	if hit != range.location {
		fmt.eprintln("candidate hit",hit,actual,rect)
		return false
	}
	// The history pane above the input must not be mapped to a draft byte.
	m,ok := win.current_metrics(h.w)
	if !ok {return false}
	point.y += m.height*0.25
	if intrinsics.objc_send(NS.UInteger,h.view,"characterIndexForPoint:",point) != NS.UInteger(ime.NOT_FOUND) {return false}
	requested := NS._NSRange{0,2}
	span := intrinsics.objc_send(NS.Rect,h.view,"firstRectForCharacterRange:actualRange:",requested,&actual)
	if actual != requested || span.size.width <= rect.size.width {return false}
	fmt.println("IME_GEOMETRY_OK",hit,rect.size,span.size)
	return true
}


advance :: proc(h: ^Host) -> bool {
	// request_close is asynchronous; timer callbacks can arrive before close.
	// A completed probe must remain completed until the window is torn down.
	if h.phase >= 8 {return true}
	c := &h.c
	switch h.phase {
	case 0:
		if h.vim && !vim_probe(h) {fmt.eprintln("Vim route failed");return false}
		if !native_text(h,"こんにち",true) || !geometry_probe(h,true) || !command_return(h,false) || h.sent != 0 {return false}
	case 1:
		if !native_text(h,"こんにちは",false) || !command_return(h,true) || h.sent != 0 {return false}
		if !rollback_probe(h) || !geometry_probe(h,true) {return false}
		if !command_return(h,false,true) || h.sent != 1 {return false}
		id,e := sc.start_stream(c)
		if e != .None || id != 1 {return false}
		h.reply = id
	case 2,3:
		part := "Hello, " if h.phase == 2 else "世界"
		ok,e := sc.append_stream(c,h.reply,part)
		if !ok || e != .None {return false}
	case 4:
		ok,e := sc.finish_stream(c,h.reply)
		if !ok || e != .None || !native_text(h,"次の質問",false) {return false}
	case 5:
		m,valid := win.current_metrics(h.w)
		if !valid {return false}
		box := gpu.Rect{0,0,m.width,m.height}
		stale := m
		stale.revision += 1
		if sc.configure(c,box,box,stale,true).err != .None || !geometry_probe(h,false) {return false}
		clip := gpu.Rect{m.width/2,0,m.width/2,m.height}
		if sc.configure(c,box,clip,m,true).err != .None || !geometry_probe(h,false) {return false}
		if sc.configure(c,box,box,m,true).err != .None {return false}
		h.restore_sequence = h.sequence
	case 6:
		// The restored viewport must be presented before the native geometry
		// probe: a resize or clip change invalidates the previous frame.
		if !geometry_probe(h,true) {return false}
		intrinsics.objc_send(nil,h.view,"selectAll:",rawptr(nil))
		r := intrinsics.objc_send(NS._NSRange,h.view,"selectedRange")
		if r.location != 0 || r.length != 4 {return false}
		intrinsics.objc_send(nil,h.view,"copy:",rawptr(nil))
		if sc.input_error(c) != .None || h.clipboard != "次の質問" {return false}
		intrinsics.objc_send(nil,h.view,"paste:",rawptr(nil))
		draft,derr := sc.draft(c)
		if sc.input_error(c) != .None || derr != .None || draft.text != "次の質問" {return false}
		if sc.focus(c,.History).err != .None || !geometry_probe(h,false) {return false}
		intrinsics.objc_send(nil,h.view,"selectAll:",rawptr(nil))
		intrinsics.objc_send(nil,h.view,"copy:",rawptr(nil))
		if sc.input_error(c) != .None || h.clipboard != "こんにちは\nHello, 世界" {return false}
		if intrinsics.objc_send(NS._NSRange,h.view,"selectedRange").location != NS.UInteger(ime.NOT_FOUND) {return false}
		if !command_return(h,false) || h.sent != 1 {return false}
		if sc.focus(c,.Editor).err != .None {return false}
		v,ok,e := sc.history_at(c,1)
		d,de := sc.draft(c)
		if !ok || e != .None || v.streaming || v.content != "Hello, 世界" ||
		   de != .None || d.text != "次の質問" {return false}
	case 7:
		// Real native interaction: multiline insertion, synthetic pointer
		// dispatch to each pane, wheel scrolling, and an AppKit resize.
		if sc.focus(c,.Editor).err != .None {return false}
		if !native_text(h,"行1\n行2",false) {return false}
		d7,de7 := sc.draft(c)
		if de7 != .None || !strings.contains(d7.text,"\n") {fmt.eprintln("multiline failed",d7.text);return false}
		m7,valid7 := win.current_metrics(h.w)
		if !valid7 {return false}
		if !win.send_synthetic_mouse(h.w,.Down,60,m7.height*0.25) ||
		   !win.send_synthetic_mouse(h.w,.Up,60,m7.height*0.25) {return false}
		d7,_ = sc.draft(c)
		if d7.focused {fmt.eprintln("history click kept editor focus");return false}
		if !win.send_synthetic_mouse(h.w,.Down,60,m7.height*0.75) ||
		   !win.send_synthetic_mouse(h.w,.Up,60,m7.height*0.75) {fmt.eprintln("editor click failed");return false}
		d7,_ = sc.draft(c)
		if !d7.focused {fmt.eprintln("editor click did not focus editor");return false}
		// The synthetic CG scroll carries no location (window origin), so
		// prove AppKit delivery here, then drive the pane-targeted wheel
		// through the same window hook a located event would reach.
		nat7,ok7 := win.send_synthetic_scroll(h.w,-3,0)
		if !ok7 || nat7.dy != -3 {return false}
		on_scroll(h.w,h,{x=60,y=m7.height*0.25,dy=-3})
		if h.failed {return false}
		hv7,he7 := sc.history_view(c)
		if he7 != .None || hv7.following {fmt.eprintln("scroll did not lock history",hv7.following);return false}
		intrinsics.objc_send(nil,h.view,"selectAll:",rawptr(nil))
		intrinsics.objc_send(nil,h.view,"doCommandBySelector:",intrinsics.objc_find_selector("deleteBackward:"))
		if !native_text(h,"次の質問",false) {return false}
		d7,_ = sc.draft(c)
		if d7.text != "次の質問" {fmt.eprintln("draft restore failed",d7.text);return false}
		if !win.resize_content_by(h.w,-60,-40) {return false}
		m8,valid8 := win.current_metrics(h.w)
		if !valid8 || m8.height == m7.height || !refresh_geometry(h) {fmt.eprintln("resize failed",m7.height,m8.height);return false}
		h.restore_sequence = h.sequence
	case 8:
		if !geometry_probe(h,true) {return false}
		d8,de8 := sc.draft(c)
		if de8 != .None || d8.text != "次の質問" {return false}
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
	if h.ticks > 300 || h.failed {
		if h.ticks > 300 && h.view != nil {
			window := intrinsics.objc_send(^AK.Window,h.view,"window")
			if window != nil {
				fmt.eprintln("waiting for active responder",window->isKeyWindow(),rawptr(window->firstResponder()) == rawptr(h.view),AK.Application.sharedApplication()->isActive())
			}
		}
		h.failed = true
		win.request_close(h.w)
		return
	}
	e := reconcile(h,win.gpu_snapshot(h.w).submitted)
	if e == .Busy {return}
	if e != .None {h.failed = true;return}
	if h.deferred {win.request_display(h.w);return}
	{
		window := intrinsics.objc_send(^AK.Window,h.view,"window")
		if !h.active || window == nil || !bool(window->isKeyWindow()) || rawptr(window->firstResponder()) != rawptr(h.view) {
			if activation_retry_due(h.ticks) && window != nil {
				// Launch Services can activate the app after the initial fronting
				// request. Retry both parts without treating a transient wait as
				// a diagnostic; the probe still requires a real key responder.
				// This is a standalone smoke application launched specifically to
				// exercise its own window; request foreground ownership explicitly.
				request_foreground(AK.Application.sharedApplication())
				window->makeKeyAndOrderFront(nil)
			}
			return
		}
	}
	if ready_to_advance(h) && !advance(h) {h.failed = true}
}

request_foreground :: proc(app: ^AK.Application) {
	app->activateIgnoringOtherApps(true)
}

// Retry throughout the bounded wait, including after the probe has begun.
activation_retry_due :: proc(ticks: int) -> bool {
	return ticks > 0 && ticks % 30 == 0
}

// A late completion for a frame encoded before restoration cannot satisfy
// the geometry probe, even if it increases the presentation count.
ready_to_advance :: proc(h: ^Host) -> bool {
	return h.shown > h.phase && (h.phase != 8 || h.presented_sequence > h.restore_sequence)
}

close_window :: proc(w: ^win.Window,user: rawptr,native: win.Native,reason: win.Reason) {
	h := (^Host)(user)
	if h.timer != nil {
		h.timer->invalidate()
		h.timer->release()
	}
	if h.block != nil {h.block->release()}
	if h.bound {
		if sc.input_error(&h.c) != .None {h.failed = true}
		if sc.detach_input(&h.c) != .None {h.failed = true}
		h.bound = false
		if intrinsics.objc_send(NS._NSRange,h.view,"selectedRange").location != NS.UInteger(ime.NOT_FOUND) {h.failed = true}
	}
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

run :: proc(mode: sc.Mode,vim: bool) -> bool {
	h := Host{vim=vim}
	mem.tracking_allocator_init(&h.track,context.allocator)
	h.ctx = context
	h.ctx.allocator = mem.tracking_allocator(&h.track)
	o := sc.Options{mode=mode,user=&h,sink=submitted,release_frame=released,
	                clipboard={user=&h,read=clipboard_read,write=clipboard_write}}
	if vim {o.code = ed.config_default();o.code.vim_enabled = true}
	if sc.init(&h.c,o,{procedure=probe_allocator,data=&h},h.ctx.allocator) != .None {return false}
	result := win.run({title="Emaki • Stream Composer",width=520,height=280,activate=true,key_mode=.Text_Client,installer=sc.install_input},
	                  {init=init_window,draw=draw,focus=on_focus,pointer=on_pointer,scroll=on_scroll,close=close_window},&h)
	err := sc.destroy(&h.c)
	delete(h.clipboard,h.ctx.allocator)
	leaks := len(h.track.allocation_map)
	bad_frees := len(h.track.bad_free_array)
	mem.tracking_allocator_destroy(&h.track)
	fmt.println(mode,"phases",h.phase,"events",h.sent,"presented",h.shown,
	            "discarded",h.discarded,"gpu",result.gpu,"closed",h.closed,"destroy",err,
	            "leaks",leaks,"bad_frees",bad_frees)
	if !win.result_ok(result) {fmt.eprintln(result.failure,win.result_diag(&result))}
	return !h.failed && h.closed && h.phase == 8 && h.sent == 1 && h.shown >= 8 &&
	       u32(h.shown) == result.gpu.submitted && win.result_ok(result) && err == .None &&
	       leaks == 0 && bad_frees == 0
}

main :: proc() {
	if len(os.args) != 2 || (os.args[1] != "code" && os.args[1] != "rich" && os.args[1] != "vim") {
		fmt.eprintln("usage: composer code|rich|vim")
		os.exit(2)
	}
	if !run(.Rich if os.args[1] == "rich" else .Code,os.args[1] == "vim") {os.exit(1)}
	fmt.println("NATIVE_OK",os.args[1])
}
