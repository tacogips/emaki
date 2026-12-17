#+build darwin
#+test
package stream_composer

import "core:testing"
import "core:math"
import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import ui "../../vendor/gekko/ui"
import rl "../rich_layout"
import gpu "../../vendor/gekko/gpu"
import ime "../../vendor/gekko/ime"
import doc "../document"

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
 _,ok = clip_code_caret({math.nan_f32(),110,1,20},content)
 testing.expect(t,!ok, "non-finite measurements must not yield candidate geometry")
 _,ok = clip_code_caret({50,110,-1,20},content)
 testing.expect(t,!ok, "negative measurement width must be refused")
}

@(test)
native_screen_points_reject_nonfinite_coordinates :: proc(t: ^testing.T) {
	testing.expect(t,finite_screen_point(ime.Point{-12,34}))
	testing.expect(t,!finite_screen_point(ime.Point{math.nan_f64(),0}))
	testing.expect(t,!finite_screen_point(ime.Point{0,math.inf_f64(1)}))
	testing.expect(t,!finite_screen_point(ime.Point{math.inf_f64(-1),0}))
 p,ok := layout_point(-12,34)
 testing.expect(t,ok && p == (rl.Point{-12,34}))
 _,ok = layout_point(f64(max(f32))*2,0)
 testing.expect(t,!ok)
 _,ok = layout_point(0,-f64(max(f32))*2)
 testing.expect(t,!ok)
 _,ok = layout_point(math.nan_f64(),0)
 testing.expect(t,!ok)
}

@(test)
native_candidate_rejects_invalid_measurements_before_clipping :: proc(t: ^testing.T) {
 clip := gpu.Rect{10,20,100,40}
 r,ok := clip_native_candidate({15,25,0,10},clip)
 testing.expect(t,ok && r == (gpu.Rect{15,25,1,10}))
 _,ok = clip_native_candidate({math.nan_f32(),25,1,10},clip)
 testing.expect(t,!ok)
 _,ok = clip_native_candidate({15,25,-1,10},clip)
 testing.expect(t,!ok, "native candidate negative width must be rejected")
 _,ok = clip_native_candidate({15,25,1,math.inf_f32(1)},clip)
 testing.expect(t,!ok)
 _,ok = clip_native_candidate({15,25,1,10},{0,0,-1,10})
 testing.expect(t,!ok)
}

@(test)
code_native_selection_commands_extend_directed_selection :: proc(t: ^testing.T) {
	c: Composer
	testing.expect_value(t,init(&c,{initial="a漢b"},context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	testing.expect_value(t,layout_test(&c).err,Error.None)
	s,_ := access(&c)
	for names in ([2][2]cstring{
		{"moveToBeginningOfLineAndModifySelection:","moveToEndOfLineAndModifySelection:"},
		{"moveToLeftEndOfLineAndModifySelection:","moveToRightEndOfLineAndModifySelection:"},
	}) {
		_ = edit_command(s,ObjC.sel_registerName("moveToEndOfLine:"))
		r := edit_command(s,ObjC.sel_registerName(names[0]))
		d,_ := draft(&c)
		testing.expect(t,r.handled && r.changed && d.selection == (doc.Selection{5,0}))
		_ = edit_command(s,ObjC.sel_registerName("moveToBeginningOfLine:"))
		r = edit_command(s,ObjC.sel_registerName(names[1]))
		d,_ = draft(&c)
		testing.expect(t,r.handled && r.changed && d.selection == (doc.Selection{0,5}))
	}
	_ = edit_command(s,ObjC.sel_registerName("moveToEndOfLine:"))
	r := edit_command(s,ObjC.sel_registerName("moveBackwardAndModifySelection:"))
	d,_ := draft(&c)
	testing.expect(t,r.handled && d.selection == (doc.Selection{5,4}))
	r = edit_command(s,ObjC.sel_registerName("moveForwardAndModifySelection:"))
	d,_ = draft(&c)
	testing.expect(t,r.handled && d.selection == (doc.Selection{5,5}))
}

@(test)
native_screen_rect_rejects_invalid_conversion :: proc(t: ^testing.T) {
 testing.expect(t,valid_screen_rect(NS.Rect{origin={-100,30},size={1,20}}))
 testing.expect(t,!valid_screen_rect(NS.Rect{origin={math.nan_f64(),0},size={1,20}}))
 testing.expect(t,!valid_screen_rect(NS.Rect{origin={0,0},size={math.inf_f64(1),20}}))
 testing.expect(t,!valid_screen_rect(NS.Rect{origin={0,0},size={0,20}}))
 testing.expect(t,!valid_screen_rect(NS.Rect{origin={0,0},size={1,-1}}))
 testing.expect(t,!valid_screen_rect(NS.Rect{origin={max(f64),0},size={max(f64),1}}))
}
