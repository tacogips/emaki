#+build darwin
#+test
package viewer_test

import "base:intrinsics"
import "base:runtime"
import "core:os"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import "../../odin/lasso"
import native "../../odin/document_host/native"

TITLE :: "Emaki read-only viewer check"
BODY :: "# 東京😀\nexcluded\nSecond line of text"
Probe :: struct {ctx: runtime.Context, ticks,copies: int, exact: bool, results, cancelled: int, picked: bool, after_escape, after_blur: int, copied_pick, passive, cleared: bool}

capture :: proc(user:rawptr, text:string) -> bool {
	p := (^Probe)(user)
	p.copies += 1
	switch p.copies {
	case 1: p.exact = text == BODY
	case 2: p.copied_pick = text == "# 東京😀\nSecond line of text"
	}
	return true
}

capture_stroke :: proc(user: rawptr, e: lasso.Event) {
	p := (^Probe)(user)
	if e.kind == .Emitted {
		p.results += 1
		p.picked = len(e.selection.text) > 0 && e.token != 0
	}
	if e.kind == .Cancelled {p.cancelled += 1}
}

tick :: proc "c" (user:rawptr,timer:^NS.Timer) {
	p := (^Probe)(user)
	context = p.ctx
	NS.scoped_autoreleasepool()
	p.ticks += 1
	if p.ticks > 100 {os.exit(2)}
	list := AK.Application.sharedApplication()->windows()
	for i in 0..<list->count() {
		w := (^AK.Window)(list->objectAtIndex(i))
		if w->title()->odinString() != TITLE {continue}
		if p.ticks < 3 {return}
		if p.ticks == 3 {
			v := (^NS.Object)(w->contentView())
			for kind,i in ([2]AK.EventType{.LeftMouseDown,.LeftMouseUp}) {
				ev := AK.Event.mouseEventWithType(kind,{10,410},{},0,w->windowNumber(),nil,NS.Integer(i+1),1,1)
				if i == 0 {intrinsics.objc_send(nil,v,"mouseDown:",ev)}
				else {intrinsics.objc_send(nil,v,"mouseUp:",ev)}
			}
			return
		}
		if p.ticks == 5 {
			v := (^NS.Object)(w->contentView())
			intrinsics.objc_send(nil,v,"selectAll:",rawptr(nil))
			intrinsics.objc_send(nil,v,"insertText:replacementRange:",NS.id(NS.AT("X")),NS._NSRange{0,1})
			intrinsics.objc_send(nil,v,"copy:",rawptr(nil))
			return
		}
		if p.ticks == 8 {
			v := (^NS.Object)(w->contentView())
			p.passive = p.copies == 1
			cmd := transmute(AK.EventModifierFlags)NS.UInteger(1<<20)
			key := AK.Event.keyEventWithType(.KeyDown,{0,0},cmd,0,w->windowNumber(),nil,NS.AT("c"),NS.AT("c"),false,8)
			intrinsics.objc_send(nil,v,"keyDown:",key)
			intrinsics.objc_send(nil,v,"cancelOperation:",rawptr(nil))
			intrinsics.objc_send(nil,v,"copy:",rawptr(nil))
			p.cleared = p.copies == 2
			return
		}
		if p.ticks == 7 || p.ticks == 9 || p.ticks == 11 || p.ticks == 13 {
			v := (^NS.Object)(w->contentView())
			points := [8][2]f64{{1,419},{600,419},{600,404},{-10,404},{-10,376},{600,376},{600,362},{-10,362}}
			for xy,j in points {
				flags: AK.EventModifierFlags
				if j == 0 {flags = transmute(AK.EventModifierFlags)u64(1<<19)}
				kind := AK.EventType.LeftMouseDragged
				if j == 0 {kind = .LeftMouseDown}
				if j == len(points)-1 {kind = .LeftMouseUp}
				ev := AK.Event.mouseEventWithType(kind,{xy.x,xy.y},flags,0,w->windowNumber(),nil,NS.Integer(j+10),1,1)
				if j == 0 {intrinsics.objc_send(nil,v,"mouseDown:",ev)}
				else if j == len(points)-1 {intrinsics.objc_send(nil,v,"mouseUp:",ev)}
				else {intrinsics.objc_send(nil,v,"mouseDragged:",ev)}
				if p.ticks == 9 {
					esc := AK.Event.keyEventWithType(.KeyDown,{0,0},{},0,w->windowNumber(),nil,NS.AT("\u001b"),NS.AT("\u001b"),false,53)
					intrinsics.objc_send(nil,v,"keyDown:",esc)
					intrinsics.objc_send(nil,v,"keyDown:",esc) // no duplicate cancellation
					break
				}
				if p.ticks == 11 {
					p.after_escape = p.cancelled
					delegate := intrinsics.objc_send(^NS.Object,w,"delegate")
					note := NS.Notification.notificationWithName_object(NS.AT("NSWindowDidResignKeyNotification"),NS.id(w))
					intrinsics.objc_send(nil,delegate,"windowDidResignKey:",note)
					break
				}
				if p.ticks == 13 {
					p.after_blur = p.cancelled
					break
				} // close with an unfinished capture
			}
			return
		}
		if p.ticks >= 15 {
			timer->invalidate()
			w->performClose(nil)
		}
		return
	}
}

@(test)
open_copy_close :: proc(t:^testing.T) {
	NS.scoped_autoreleasepool()
	p := Probe{ctx=context}
	block := NS.Block_createLocalWithParam(&p,tick)
	if !testing.expect(t,block != nil) {return}
	defer block->release()
	timer := NS.Timer.scheduledTimerWithTimeInterval_repeats_block(0.1,true,auto_cast block)
	if !testing.expect(t,timer != nil) {return}
	timer->retain()
	defer timer->release()
	defer timer->invalidate()
	r := native.run_viewer({text=BODY,language=.Markdown},{title=TITLE,width=640,height=420},{&p,capture},{&p,capture_stroke},retain_lasso=true)
	testing.expect(t,r.ok && r.safe)
	testing.expect(t,r.window.gpu.submitted >= 3 && r.window.gpu.submitted == r.window.gpu.finished)
	testing.expect(t,p.copies == 2 && p.exact && p.passive && p.cleared && p.copied_pick)
	testing.expect_value(t,p.results,1)
	testing.expect_value(t,p.after_escape,1)
	testing.expect_value(t,p.after_blur,2)
	testing.expect_value(t,p.cancelled,3)
	testing.expect(t,p.picked)
}
