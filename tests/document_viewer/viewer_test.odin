#+build darwin
#+test
package viewer_test

import "base:intrinsics"
import "base:runtime"
import "core:os"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import native "../../odin/document_host/native"

TITLE :: "Emaki read-only viewer check"
BODY :: "# 東京😀\n\nSecond line of text"
Probe :: struct {ctx: runtime.Context, ticks,copies: int, exact: bool}

capture :: proc(user:rawptr, text:string) -> bool {
	p := (^Probe)(user)
	p.copies += 1
	p.exact = text == BODY
	return true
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
		if p.ticks >= 9 {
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
	r := native.run_viewer({text=BODY,language=.Markdown},{title=TITLE,width=640,height=420},{&p,capture})
	testing.expect(t,r.ok && r.safe)
	testing.expect(t,r.window.gpu.submitted >= 3 && r.window.gpu.submitted == r.window.gpu.finished)
	testing.expect(t,p.copies == 1 && p.exact)
}
