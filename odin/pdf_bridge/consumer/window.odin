#+build darwin
package main

import "core:fmt"
import "core:strings"
import rc "emaki:rich_commands"
import "core:os"
import "base:runtime"
import "base:intrinsics"
import bridge "emaki:pdf_bridge"
import re "emaki:rich_editor"
import rp "emaki:rich_paint"
import eh "emaki:element_host"
import win "../../../vendor/gekko/window"
import gt "../../../vendor/gekko/gputest"
import gpu "../../../vendor/gekko/gpu"
import rf "../../../vendor/gekko/gputest/frame"
import NS "core:sys/darwin/Foundation"

// Only the display loop is scripted. The editor host, command buffer,
// completion handlers, PDF provider and BGRA readback are production paths.
capture_window: rf.Frame
sources: bridge.Window_Sources
activated: u64
replace_on_acquire: bool
Window_Case :: enum { Normal, Exhaust, Resources, Allocation, Late }
window_case: Window_Case
window_panel: ^re.Panel

exercise_window :: proc(provider: eh.Provider, md: string, scenario := Window_Case.Normal) {
	activated,window_case = 0,scenario
	NS.scoped_autoreleasepool()
	// Leave space to scroll while keeping every PDF at the same demand.
	tail := strings.repeat("scrollable paragraph\n\n",120)
	defer delete(tail)
	content := strings.concatenate({md,tail})
	defer delete(content)
	window_panel = make_panel(&c,content)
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
		if window_case == .Late {
			win.request_display(w)
			rejected := win.window_frame_cycle(w)
			check(&c,rejected == .Skipped && win.gpu_snapshot(w).submitted == 0 &&
			         window_panel.dirty,"obsolete ticket rejected before submission")
			if rejected == .Submitted {
				_ = gt.wait(&capture_window.work)
				rf.release(&capture_window)
			} else if rejected == .Skipped {
				wait_for_service(f)
				check(&c,win.window_frame_cycle(w) == .Submitted,"current ticket submitted after stale rejection")
				if capture_window.submitted {
					check(&c,gt.wait(&capture_window.work) == .Ok,"replacement ticket completion")
					rf.release(&capture_window)
				}
			}
			win.request_close(w)
			return
		}
		if window_case == .Resources || window_case == .Allocation {
			check(&c,re.offscreen_insert(w,"入力 "),"text beside unavailable PDF")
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
		stable_acquires, stable_drops: int
		original, edited: []u8
		defer release_shot(edited)
		defer release_shot(original)
		warm: bridge.Stats
		first_y: f64
		for i in 0..<6 {
			if i == 1 {
				stable_acquires, stable_drops = c.acquires, c.drops
				warm = sources.last_encode
				for e in ([3]win.Pointer{{kind=.Down,x=1,y=10},{kind=.Drag,x=12,y=10},{kind=.Up,x=12,y=10}}) {
					check(&c,win.window_deliver_pointer(w,e),"deliver text selection")
				}
				check(&c,re.selected_range(window_panel) == rc.UTF16_Range{0,1} && !re.state(window_panel).dragging,"select first glyph through pointer hooks")
			}
			if i == 2 {
				check(&c,re.offscreen_insert(w,"編集 "),"commit through bound editor session")
				check(&c,strings.has_prefix(re.state(window_panel).content.text,"編集 eighbor"),"commit replaced selection")
			}
			if i == 3 || i == 4 {
				dy: f64 = -8 if i == 3 else 8
				check(&c,win.window_deliver_scroll(w,win.Scroll{x=20,y=20,dy=dy,precise=true}),"deliver window scroll")
				check(&c,re.state(window_panel).scroll_y == (8 if i == 3 else 0),"scroll moves and returns")
			}
			win.request_display(w)
			result := win.window_frame_cycle(w)
			if result != .Submitted {fmt.eprintln("window frame",i,result);check(&c,false,"window submission");break}
			if i > 0 && i < 5 {
				stats := sources.last_encode
				check(&c,warm.uploads == 3 && stats.uploads == warm.uploads && stats.attempts == warm.attempts &&
				         stats.rev == warm.rev && stats.releases == warm.releases,"no warm upload or remount")
				check(&c,c.acquires == stable_acquires && c.drops == stable_drops,"scroll, selection and typing retain PDF leases")
			}
			if i == 4 {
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
					fit := fit_rect(r,r.width,r.height,1)
					if i == 0 {first_y = r.y}
					if i == 0 || i == 2 || i == 4 {
						check(&c,dark_count(&c,bytes,800,4,160,0,min(64,int(r.y))) > 30,"window text ink")
					}
					if i == 3 || i == 4 {
						check(&c,r.y == first_y - (8 if i == 3 else 0),"PDF follows viewport")
					}
					if i == 5 {
						probe(&c,bytes,800,fit,0.25,0.75,1,GREEN,"replacement PDF pixel")
					} else {
						probe(&c,bytes,800,fit,0.25,0.25,1,RED,"window PDF pixel")
					}
					switch i {
					case 0: original = bytes
					case 2:
						edited = bytes
						check(&c,glyph_delta(original,edited,first_y) > 60,"neighbor glyph pixels changed")
					case 4:
						check(&c,glyph_delta(edited,bytes,first_y) == 0,"neighbor glyphs return after scroll")
						release_shot(bytes)
					case: release_shot(bytes)
					}
				}
			} else {
				check(&c,false,"window completion")
			}
			rf.release(&capture_window)
			check(&c,c.renders == before+(6 if i == 5 else 3),"window reuse and replacement")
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
			wait_for_service(f)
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
	if scenario == .Late {
		check_late_ticket(&backend,client)
		return
	}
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

// The first line is above the PDF. Skip the leading selection, composition
// and caret. The same unselected glyphs must return after scrolling back.
glyph_delta :: proc(a,b: []u8, top: f64) -> int {
	if len(a) != 800*2000*4 || len(b) != len(a) || top < 1 {return -1}
	changed := 0
	for y in 0..<min(32,int(top)) {
		for x in 64..<190 {
			k := (y*800+x)*4
			if a[k] != b[k] || a[k+3] != b[k+3] {changed += 1}
		}
	}
	return changed
}

record_completion :: proc "c" (user: rawptr,cmd: ^gpu.Command) {
	context = runtime.default_context()
	win.fake_complete((^win.Window)(user),gpu.completed(cmd))
}

wait_for_service :: proc(f: ^win.Fake) {
	displays := f.counts[.Display]
	Id :: ^NS.Object
	date := intrinsics.objc_send(Id,Id(intrinsics.objc_find_class("NSDate")),"dateWithTimeIntervalSinceNow:",f64(0.15))
	loop := intrinsics.objc_send(Id,Id(intrinsics.objc_find_class("NSRunLoop")),"currentRunLoop")
	intrinsics.objc_send(nil,loop,"runUntilDate:",date)
	check(&c,f.counts[.Display] == displays+1,"one retry wake")
}

// Let encoding succeed with a real painter handle. Only the host's final
// identity check can prevent the first candidate reaching Metal.
Ticket_Probe :: struct {
	encodes, obsolete, current, closed: int,
	frozen: bool,
}

check_late_ticket :: proc(backend: ^win.Backend,client: re.Client) {
	probe: Ticket_Probe
	layer := re.Window_Layer{
		user=&probe,
		open=proc(_:rawptr,_:^re.Panel,_:^gpu.Renderer) -> re.Error {return .None},
		encode=proc(user:rawptr,p:^re.Panel,painter:^rp.Painter,cmd:^gpu.Command,pass:^gpu.Pass,
		            logical:[2]f64,media:rp.Media_Provider) -> re.Layer_Result {
			t := (^Ticket_Probe)(user)
			t.encodes += 1
			debt: bool
			frame,gen,err := re.encode_frame(p,painter,cmd,pass,logical,media,debt=&debt)
			return {frame=frame,generation=gen,err=err,debt=debt,ticket={u64(t.encodes),1}}
		},
		current=proc(user:rawptr,_:^re.Panel,ticket:re.Layer_Ticket) -> bool {
			t := (^Ticket_Probe)(user)
			if ticket == (re.Layer_Ticket{1,1}) {t.obsolete += 1;return false}
			if ticket == (re.Layer_Ticket{2,1}) {t.current += 1;return true}
			return false
		},
		freeze=proc(user:rawptr) {(^Ticket_Probe)(user).frozen = true},
		close=proc(user:rawptr) -> re.Error {
			t := (^Ticket_Probe)(user)
			t.closed += 1
			return .None if t.frozen else .Invalid
		},
	}
	result,err,quarantined := re.run_layer_window(window_panel,{title="Late",width=800,height=2000,backend=backend},client,layer)
	if quarantined {os.exit(1)}
	check(&c,result.failure == .None && err == .None && probe.closed == 1 &&
	         probe.encodes == 2 && probe.obsolete == 1 && probe.current >= 1,"late ticket settlement")
}
