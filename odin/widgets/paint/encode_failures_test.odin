#+build darwin
#+test
package paint

import "core:testing"
import widgets ".."
import decor "../../decor"
import gpu "../../gekko/gpu"
import gt "../../gekko/gputest"

when #config(WIDGETS_TEST_HOOKS, false) {
 @(test)
 encode_failure_retirement :: proc(t: ^testing.T) {
  f: gt.Fixture
  if !testing.expect_value(t,gt.init(&f),gt.Status.Ok) {return}
  defer testing.expect_value(t,gt.destroy(&f),gt.Status.Ok)
  v: View
  if !testing.expect_value(t,init(&v,gt.renderer(&f),context.allocator),widgets.Error.None) {return}
  defer {encode_failpoint = 0; _, e := close(&v); testing.expect_value(t,e,widgets.Error.None)}
  pal: decor.Palette
  if !testing.expect_value(t,decor.palette_init_default(&pal),decor.Error.None) {return}
  defer decor.palette_destroy(&pal)
  items := [?]widgets.Item{widgets.button(1,"label",1)}
  rows := [?]widgets.Row{widgets.toolbar({0,0},{0,0,64,64},items[:])}
  _, e := update(&v,{64,64},1,rows[:],&pal,"",16)
  if !testing.expect_value(t,e,widgets.Error.None) {return}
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
  _, e = event(&v,{.Move,{10,10}})
  testing.expect_value(t,e,widgets.Error.None)
  for point in 1..=4 {
   encode_failpoint = point
   ticket, work, err := encode(&v,enc,target,size)
   testing.expect_value(t,err,widgets.Error.GPU)
   if point <= 2 {
    testing.expect(t,ticket == {} && !v.impl.pinned)
    if point == 1 {testing.expect(t,v.impl.upload_failed)}
   } else {
    testing.expect(t,ticket.serial != 0 && v.impl.pinned)
    if point == 3 {testing.expect(t,work.fill_draws == 0)} else {testing.expect(t,work.fill_draws == 1)}
    _, busy := update(&v,{64,64},1,rows[:],&pal,"",16)
    testing.expect_value(t,busy,widgets.Error.Busy)
    _,_, busy = encode(&v,enc,target,size)
    testing.expect_value(t,busy,widgets.Error.Busy)
    _, busy = close(&v)
    testing.expect_value(t,busy,widgets.Error.Busy)
    testing.expect_value(t,retire(&v,{}),widgets.Error.Invalid_Ticket)
    testing.expect_value(t,retire(&v,{owner=&v,serial=ticket.serial+1}),widgets.Error.Invalid_Ticket)
    _, e = event(&v,{.Move,{10,10}})
    testing.expect_value(t,e,widgets.Error.None)
    testing.expect_value(t,retire(&v,ticket),widgets.Error.None)
   }
   encode_failpoint = 0
   retry, retry_work, retry_err := encode(&v,enc,target,size)
   testing.expect(t,retry_err == .None && retry.serial != 0)
   if point == 1 {testing.expect_value(t,retry_work.fill_uploads,u64(1))}
   testing.expect_value(t,retire(&v,retry),widgets.Error.None)
  }
  _, e = update(&v,{64,64},1,rows[:],&pal,"",16)
  testing.expect_value(t,e,widgets.Error.None)
 }
} else {
 @(private) unused_failure_imports :: proc(_: ^testing.T) {
  _ = widgets.Error.None; _ = decor.Error.None; _ = gpu.Encoder{}; _ = gt.Status.Ok
 }
}
