#+build darwin
#+test
package paint

import "core:testing"
import "base:runtime"
import "core:math"
import widgets ".."
import decor "../../decor"
import gt "../../gekko/gputest"

@(test)
validation_errors_and_precedence :: proc(t: ^testing.T) {
	f: gt.Fixture
	if !testing.expect_value(t, gt.init(&f), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	v: View
	if !testing.expect_value(t, init(&v, gt.renderer(&f), context.allocator), widgets.Error.None) {return}
	defer {_, err := close(&v); testing.expect_value(t, err, widgets.Error.None)}
	pal: decor.Palette
	if !testing.expect_value(t, decor.palette_init_default(&pal), decor.Error.None) {return}
	defer decor.palette_destroy(&pal)
	items := [?]widgets.Item{widgets.button(0, "", 0)}
	rows := [?]widgets.Row{widgets.toolbar({0,0},{0,0,64,64},items[:])}
	_, e := update(&v,{0,64},3,rows[:],nil,"",0)
	testing.expect_value(t,e,widgets.Error.Invalid_Scale)
	_, e = update(&v,{0,64},1,rows[:],nil,"",0)
	testing.expect_value(t,e,widgets.Error.Invalid_Viewport)
	_, e = update(&v,{64,64},1,rows[:],nil,"",0)
	testing.expect_value(t,e,widgets.Error.Invalid_Palette)
	pal.ready = false
	_, e = update(&v,{64,64},1,rows[:],&pal,"",0)
	testing.expect_value(t,e,widgets.Error.Invalid_Palette)
	pal.ready = true
	for color in ([?]^decor.Rgba{&pal.selection,&pal.status_bg,&pal.active_line,&pal.text}) {
		for bad in ([?]f32{math.nan_f32(),math.inf_f32(1),math.inf_f32(-1),-0.01,1.01}) {
			for i in 0..<4 {
				old := color[i]; color[i] = bad
				_, e = update(&v,{64,64},1,rows[:],&pal,"",0)
				testing.expect_value(t,e,widgets.Error.Invalid_Palette)
				color[i] = old
			}
		}
	}
	for size in ([?]f64{0,-1,4097,math.nan_f64(),math.inf_f64(1),math.inf_f64(-1)}) {
		_, e = update(&v,{64,64},1,rows[:],&pal,"",size)
		testing.expect_value(t,e,widgets.Error.Invalid_Font)
	}
	_, e = update(&v,{64,64},1,rows[:],&pal,"\xff",16)
	testing.expect_value(t,e,widgets.Error.Invalid_Font)
	long_family := make([]byte,1025)
	defer delete(long_family)
	_, e = update(&v,{64,64},1,rows[:],&pal,string(long_family),16)
	testing.expect_value(t,e,widgets.Error.Invalid_Font)
	for length in ([?]int{-1,1}) {
		malformed := transmute(string) runtime.Raw_String{nil,length}
		_, e = update(&v,{64,64},1,rows[:],&pal,malformed,16)
		testing.expect_value(t,e,widgets.Error.Invalid_Font)
	}
	_, e = update(&v,{64,64},1,rows[:],&pal,"",16)
	testing.expect_value(t,e,widgets.Error.Zero_ID)
	_,_, e = encode(&v,nil,nil,{64,64})
	testing.expect_value(t,e,widgets.Error.No_Frame)
}

@(test)
generation_exhaustion_preserves_frame :: proc(t: ^testing.T) {
	f: gt.Fixture
	if !testing.expect_value(t,gt.init(&f),gt.Status.Ok) {return}
	defer testing.expect_value(t,gt.destroy(&f),gt.Status.Ok)
	v: View
	if !testing.expect_value(t,init(&v,gt.renderer(&f),context.allocator),widgets.Error.None) {return}
	defer {_, e := close(&v); testing.expect_value(t,e,widgets.Error.None)}
	pal: decor.Palette
	if !testing.expect_value(t,decor.palette_init_default(&pal),decor.Error.None) {return}
	defer decor.palette_destroy(&pal)
	items := [?]widgets.Item{widgets.button(1,"live",1)}
	rows := [?]widgets.Row{widgets.toolbar({0,0},{0,0,64,64},items[:])}
	_, e := update(&v,{64,64},1,rows[:],&pal,"",16)
	if !testing.expect_value(t,e,widgets.Error.None) {return}
	before := inspect(&v)
	live := v.impl.live
	v.generation = max(u64)
	result: widgets.Result
	result, e = update(&v,{64,64},1,nil,&pal,"",16)
	testing.expect(t,result == widgets.Result{generation=max(u64)})
	testing.expect(t,e == .Exhausted && inspect(&v) == before && v.impl.live == live && box_count(&v) == 1)
}
