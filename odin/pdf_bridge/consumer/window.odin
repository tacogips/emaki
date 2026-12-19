#+build darwin
package main

import "core:fmt"
import "core:os"
import "base:runtime"
import "base:intrinsics"
import bridge "emaki:pdf_bridge"
import re "emaki:rich_editor"
import eh "emaki:element_host"
import win "../../../vendor/gekko/window"
import gt "../../../vendor/gekko/gputest"
import gpu "../../../vendor/gekko/gpu"
import rf "../../../tests/render_frame"
import NS "core:sys/darwin/Foundation"

// Only the display loop is scripted. The editor host, command buffer,
// completion handlers, PDF provider and BGRA readback are production paths.
capture_window: rf.Frame
sources: bridge.Window_Sources
activated: u64
replace_on_acquire: bool
Window_Case :: enum { Normal, Exhaust, Resources, Allocation }
window_case: Window_Case
window_panel: ^re.Panel

exercise_window :: proc(provider: eh.Provider, md: string, scenario := Window_Case.Normal) {
	activated,window_case = 0,scenario
	NS.scoped_autoreleasepool()
	window_panel = make_panel(&c,md)
	defer drop_panel(window_panel)
	fake: win.Fake
	win.fake_init(&fake)
	defer win.fake_destroy(&fake)
	fake.metrics = window_panel.vp.metrics
	sources = {activate=proc(user:rawptr,epoch:u64) {
		check(&c,bridge.request_source_replacement(&sources) == .Busy,"no recursive activation")
		activated = epoch
	}}
	backend := win.fake_backend(&fake)
	backend.renderer = proc(b:^win.Backend,w:^win.Window) -> ^gpu.Renderer {return gt.renderer(&c.fx)}
	backend.frame_begin = proc(b:^win.Backend,w:^win.Window,f:^win.Frame) -> win.Frame_Decision {
		if rf.begin(&capture_window,&c.fx,{800,2000}) != .Ok {return .Fail}
		f.command_buffer,f.pass,f.metrics = capture_window.cmd,capture_window.pass,win.fake_of(b).metrics
		return .Draw
	}
	backend.frame_attach = proc(b:^win.Backend,w:^win.Window) -> bool {
		if gt.stage_bgra(&capture_window.work,capture_window.size) != .Ok {return false}
		block := NS.Block_createLocalWithParam(w,record_completion)
		if block == nil {return false}
		defer block->release()
		return gpu.on_complete(capture_window.cmd,block)
	}
	backend.frame_commit = proc(b:^win.Backend,w:^win.Window) {
		capture_window.submitted = gt.commit(&capture_window.work) == .Ok
		if !capture_window.submitted {
			win.fake_complete(w,false)
			check(&c,false,"window commit")
		}
	}
	backend.frame_abandon = proc(b:^win.Backend,w:^win.Window) {rf.release(&capture_window)}
	fake.loop_script = proc(w:^win.Window,f:^win.Fake) {
		check(&c,win.window_deliver_focus(w,true),"editor focus")
		if window_case == .Resources || window_case == .Allocation {
			edit := re.dispatch(window_panel,{kind=.Insert,text="入力 "})
			check(&c,edit.changed && edit.err == .None,"text beside unavailable PDF")
			win.request_display(w)
			outcome := win.window_frame_cycle(w)
			if window_case == .Allocation {
				check(&c,outcome == .Failed && win.gpu_snapshot(w).submitted == 0,"allocation failure cannot submit")
				if capture_window.submitted {
					_ = gt.wait(&capture_window.work)
					rf.release(&capture_window)
				}
				return
			}
			check(&c,outcome == .Submitted,"unavailable PDF still allows text")
			if capture_window.submitted && gt.wait(&capture_window.work) == .Ok {
				bytes := read_rgba(&c,&capture_window)
				if bytes != nil {
					slots := slots_of(&c,window_panel)
					check(&c,dark_count(&c,bytes,800,4,240,0,min(64,int(slots[0].y))) > 30,"text beside placeholders")
					probe(&c,bytes,800,slots[0],0.25,0.5,1,BG,"missing PDF placeholder")
					probe(&c,bytes,800,slots[1],0.25,0.5,1,BG,"corrupt PDF placeholder")
					r := slots[2]
					probe(&c,bytes,800,fit_rect(r,r.width,r.height,1),0.25,0.25,1,RED,"valid PDF after placeholders")
					release_shot(bytes)
				}
				rf.release(&capture_window)
			} else {check(&c,false,"placeholder frame completion")}
			win.request_close(w)
			return
		}
		before := c.renders
		// Compare ink in the first text line independently of the PDF probe.
		// Ignore the caret column and all pixels at or below the first page.
		ink: [64][160]bool
		for i in 0..<3 {
			if i == 1 {
				edit := re.dispatch(window_panel,{kind=.Insert,text="編集 "})
				check(&c,edit.changed && edit.err == .None,"editable PDF neighbor")
			}
			win.request_display(w)
			result := win.window_frame_cycle(w)
			if result != .Submitted {fmt.eprintln("window frame",i,result);check(&c,false,"window submission");break}
			if i == 1 {
				// Request before waiting. Even a fast GPU completion has not
				// been retired by the host while this owner turn is running.
				drops := c.drops
				check(&c,bridge.request_source_replacement(&sources) == .None,"replace source")
				check(&c,activated == 0 && c.drops == drops,"retain active mapping during flight")
			}
			if capture_window.submitted && gt.wait(&capture_window.work) == .Ok {
				bytes := read_rgba(&c,&capture_window)
				if bytes != nil {
					r := slots_of(&c,window_panel)[0]
					if i <= 1 {
						changed,dark := 0,0
						for y in 0..<min(len(ink),int(r.y)) {
							for x in 4..<len(ink[y]) {
								offset := 4*(800*y+x)
								mark := bytes[offset] < 90 && bytes[offset+1] < 90 && bytes[offset+2] < 90
								if mark {dark += 1}
								if i == 0 {ink[y][x] = mark} else if ink[y][x] != mark {changed += 1}
							}
						}
						check(&c,dark > 30 && (i == 0 || changed > 60),"window text ink after insertion")
					}
					fit := fit_rect(r,r.width,r.height,1)
					if i == 2 {
						probe(&c,bytes,800,fit,0.25,0.75,1,GREEN,"replacement PDF pixel")
					} else {
						probe(&c,bytes,800,fit,0.25,0.25,1,RED,"window PDF pixel")
					}
					release_shot(bytes)
				}
			} else {
				check(&c,false,"window completion")
			}
			rf.release(&capture_window)
			check(&c,c.renders == before+(6 if i == 2 else 3),"window reuse and replacement")
		}
		// A provider can invalidate the source while its pixels are being
		// prepared. No completion or presentation belongs to this attempt.
		check(&c,bridge.request_source_replacement(&sources) == .None,"request third mapping")
		replace_on_acquire = true
		win.request_display(w)
		prior := win.gpu_snapshot(w).submitted
		stale := win.window_frame_cycle(w)
		check(&c,!replace_on_acquire && activated == 3 && sources.requested == 4,"replacement observed")
		check(&c,stale == .Skipped && win.gpu_snapshot(w).submitted == prior,"old pixels never submitted")
		if stale == .Skipped {
			// Let the editor's real service timer wake the parked Gekko
			// window. A direct request_display here would hide a lost wake.
			displays := f.counts[.Display]
			Id :: ^NS.Object
			date := intrinsics.objc_send(Id,Id(intrinsics.objc_find_class("NSDate")),"dateWithTimeIntervalSinceNow:",f64(0.15))
			loop := intrinsics.objc_send(Id,Id(intrinsics.objc_find_class("NSRunLoop")),"currentRunLoop")
			intrinsics.objc_send(nil,loop,"runUntilDate:",date)
			check(&c,f.counts[.Display] == displays+1,"one retry wake")
			if window_case == .Exhaust {
				replace_on_acquire = true
				rejected := win.window_frame_cycle(w)
				check(&c,rejected == .Failed && !replace_on_acquire && sources.requested == 5,"second stale rejected")
				check(&c,win.gpu_snapshot(w).submitted == prior,"no stale retry submitted")
				return
			}
			check(&c,win.window_frame_cycle(w) == .Submitted,"service retry")
		}
		if capture_window.submitted && gt.wait(&capture_window.work) == .Ok {
			bytes := read_rgba(&c,&capture_window)
			if bytes != nil {
				r := slots_of(&c,window_panel)[0]
				probe(&c,bytes,800,fit_rect(r,r.width,r.height,1),0.25,0.25,1,RED,"retried PDF pixel")
				release_shot(bytes)
			}
			rf.release(&capture_window)
		} else {check(&c,false,"retry completion")}
		win.request_close(w)
	}
	client := re.Client{viewport=proc(user:rawptr,m:win.Metrics,active:bool) -> re.Viewport {
		vp := window_panel.vp
		vp.metrics = m
		vp.focused = true
		return vp
	}}
	result,err,quarantined := bridge.run_window(window_panel,{title="PDF",width=800,height=2000,backend=&backend},client,provider,bridge.DEFAULT_LIMITS,&sources)
	if quarantined {
		fmt.eprintln("PDF window still owns provider storage")
		os.exit(1)
	}
	if scenario == .Resources {
		check(&c,result.failure == .None && err == .None,"placeholder teardown")
	} else if scenario == .Allocation {
		check(&c,result.failure == .Draw_Rejected && err == .Allocation,"allocation failure propagated")
	} else if scenario == .Exhaust {
		check(&c,result.failure == .Draw_Rejected && err == .Stale && activated == 4,"stale retry exhaustion")
	} else {
		if result.failure != .None || err != .None {fmt.eprintln("window error",result.failure,err)}
		check(&c,result.failure == .None && err == .None && activated == 4,"window lifecycle")
	}
	check(&c,bridge.request_source_replacement(&sources) == .Closed && !sources.quarantined,"window closed")
	check(&c,c.native == 0 && c.acquires == c.drops,"window releases leases")
}

record_completion :: proc "c" (user: rawptr,cmd: ^gpu.Command) {
	context = runtime.default_context()
	win.fake_complete((^win.Window)(user),gpu.completed(cmd))
}
