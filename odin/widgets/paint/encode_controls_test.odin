#+build darwin
#+test
package paint

import "core:testing"
import widgets ".."
import decor "../../decor"
import gpu "../../gekko/gpu"
import gt "../../gekko/gputest"

@(test)
encode_empty_exhaustion_and_ownership :: proc(t: ^testing.T) {
 f: gt.Fixture
 if !testing.expect_value(t,gt.init(&f),gt.Status.Ok) {return}
 defer testing.expect_value(t,gt.destroy(&f),gt.Status.Ok)
 a,b: View
 if !testing.expect_value(t,init(&a,gt.renderer(&f),context.allocator),widgets.Error.None) {return}
 defer {_, e := close(&a); testing.expect_value(t,e,widgets.Error.None)}
 if !testing.expect_value(t,init(&b,gt.renderer(&f),context.allocator),widgets.Error.None) {return}
 defer {_, e := close(&b); testing.expect_value(t,e,widgets.Error.None)}
 pal: decor.Palette
 if !testing.expect_value(t,decor.palette_init_default(&pal),decor.Error.None) {return}
 defer decor.palette_destroy(&pal)
 size := [2]int{64,64}
 c: gt.Color
 if !testing.expect_value(t,gt.make_color(&f,&c,size,.Private),gt.Status.Ok) {return}
 defer testing.expect_value(t,gt.release_color(&c),gt.Status.Ok)
 cmd: gt.Command
 if !testing.expect_value(t,gt.begin(&f,&cmd,&c,size),gt.Status.Ok) {return}
 defer testing.expect_value(t,gt.discard(&cmd),gt.Status.Ok)
 pass, ps := gt.pass(&cmd,.Clear)
 if !testing.expect_value(t,ps,gt.Status.Ok) {return}
 enc := gpu.begin_clear(gt.renderer(&f),gt.handle(&cmd),pass,size,{0,0,0,1})
 if !testing.expect(t,enc != nil) {return}
 defer gpu.end_overlay(enc)
 target := gpu.color_target(pass)
 _, e := update(&a,{64,64},1,nil,&pal,"",16)
 if !testing.expect_value(t,e,widgets.Error.None) {return}
 a.impl.serial = max(u64)
 ticket, work, err := encode(&a,enc,target,{1,1})
 testing.expect(t,err == .Invalid_Target && ticket == {} && work == {})
 ticket, work, err = encode(&a,enc,target,size)
 testing.expect(t,err == .None && ticket == {} && work == {} && !a.impl.pinned)
 testing.expect_value(t,retire(&a,{}),widgets.Error.Invalid_Ticket)
 items := [?]widgets.Item{widgets.button(1,"live",1)}
 rows := [?]widgets.Row{widgets.toolbar({0,0},{0,0,64,64},items[:])}
 _, e = update(&a,{64,64},1,rows[:],&pal,"",16)
 if !testing.expect_value(t,e,widgets.Error.None) {return}
 before := inspect(&a)
 ticket, work, err = encode(&a,enc,target,size)
 testing.expect(t,err == .Exhausted && ticket == {} && work == {} && !a.impl.pinned && inspect(&a) == before)
 a.impl.serial = 0
 _, e = update(&b,{64,64},1,rows[:],&pal,"",16)
 if !testing.expect_value(t,e,widgets.Error.None) {return}
 ta, _, ea := encode(&a,enc,target,size)
 tb, _, eb := encode(&b,enc,target,size)
 testing.expect(t,ea == .None && eb == .None && ta.serial != 0 && tb.serial != 0)
 testing.expect_value(t,retire(&a,tb),widgets.Error.Invalid_Ticket)
 testing.expect(t,a.impl.pinned && b.impl.pinned)
 testing.expect_value(t,retire(&a,ta),widgets.Error.None)
 testing.expect_value(t,retire(&b,tb),widgets.Error.None)
}
