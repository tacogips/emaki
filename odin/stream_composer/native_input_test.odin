#+build darwin
#+test
package stream_composer

import "core:testing"
import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import ui "../../vendor/gekko/ui"
import rl "../rich_layout"

@(private = "file")
equivalent_calls: int

@(private = "file")
inherited_equivalent :: proc "c" (_: rawptr, _: NS.SEL, _: ^NS.Object) -> bool {
	equivalent_calls += 1
	return true
}

@(test)
unhandled_key_equivalent_reaches_inherited_implementation :: proc(t: ^testing.T) {
	base := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"),"EmakiEquivalentTestBase",0)
	if !testing.expect(t,base != nil) {return}
	if !testing.expect(t,bool(ObjC.class_addMethod(base,ObjC.sel_registerName("performKeyEquivalent:"),auto_cast inherited_equivalent,"B@:@"))) {return}
	ObjC.objc_registerClassPair(base)
	cls := ObjC.objc_allocateClassPair(base,"EmakiEquivalentTestChild",0)
	if !testing.expect(t,cls != nil) {return}
	if !testing.expect(t,install_equivalent(cls)) {return}
	ObjC.objc_registerClassPair(cls)
	view := intrinsics.objc_send(^NS.Object,(^NS.Object)(cls),"alloc")
	view = intrinsics.objc_send(^NS.Object,view,"init")
	defer view->release()
	equivalent_calls = 0
	testing.expect(t,intrinsics.objc_send(bool,view,"performKeyEquivalent:",(^NS.Object)(nil)), "inherited result must be returned")
	testing.expect(t,equivalent_calls == 1, "inherited handler must be called once")
}

@(test)
native_result_clears_recoverable_errors_but_latches_fatal_faults :: proc(t: ^testing.T) {
	s: Owner
	settle_native(&s,{handled=true,err=.Invalid})
	testing.expect_value(t,s.host.err,Error.Invalid)
	settle_native(&s,{handled=true})
	testing.expect_value(t,s.host.err,Error.None)
	for fault in ([2]Error{.Allocation,.Native}) {
		s.host.err = .None
		settle_native(&s,{handled=true,err=fault})
		settle_native(&s,{handled=true})
		testing.expect_value(t,s.host.err,fault)
	}
}

// A candidate rectangle cannot escape the actual code text viewport.
@(test)
code_candidate_rect_clips_to_text_content :: proc(t: ^testing.T) {
 content := ui.Rect{left=40,top=100,width=200,height=50}
 r,ok := clip_code_caret({30,90,20,20},content)
 testing.expect(t,ok)
 testing.expect_value(t,r,rl.Rect{40,100,10,10})
 _,ok = clip_code_caret({41,80,1,20},content)
 testing.expect(t,!ok)
 _,ok = clip_code_caret({0,110,40,20},content)
 testing.expect(t,!ok)
 r,ok = clip_code_caret({50,145,1,20},content)
 testing.expect(t,ok)
 testing.expect(t,r == (rl.Rect{50,145,1,5}), "candidate bottom must be clipped")
}
