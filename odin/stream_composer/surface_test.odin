#+build darwin
#+test
package stream_composer

import "core:testing"
import "core:fmt"
import "core:time"
import NS "core:sys/darwin/Foundation"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import win "../../vendor/gekko/window"
import policy "./decisions"

@(test)
discard_callback_is_not_submission :: proc(t: ^testing.T) {
	testing.expect_value(t,retirement_decision(true,0),policy.Release.Abandon)
	testing.expect_value(t,retirement_decision(true,2),policy.Release.Abandon)
	testing.expect(t,retirement_decision(false,0) == policy.Release.Hold,"pending frame must remain held")
	testing.expect_value(t,retirement_decision(false,1),policy.Release.Complete)
	testing.expect_value(t,retirement_decision(false,2),policy.Release.Complete)
}

Retired :: struct {discarded,executed: int}
record_release :: proc(user: rawptr,seq: u32,executed: bool) {
	r := (^Retired)(user)
	if executed {r.executed += 1} else {r.discarded += 1}
}

@(test)
same_target_both_editors_with_inflight_sends_and_abandonment :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: gt.Fixture
	if !testing.expect_value(t,gt.init(&f),gt.Status.Ok) {return}
	defer gt.destroy(&f)
	for mode in ([2]Mode{.Code,.Rich}) {
		c: Composer
		log: Retired
		o := Options{mode=mode,initial="INPUT こんにちは",user=&log,release_frame=record_release}
		if !testing.expect_value(t,init(&c,o,context.allocator,context.allocator),Error.None) {return}
		defer destroy(&c)
		if !testing.expect_value(t,attach_renderer(&c,gt.renderer(&f)),Error.None) {return}
		defer detach_renderer(&c)
		id,_ := start_stream(&c)
		ok,e := append_stream(&c,id,"HISTORY 履歴")
		testing.expect(t,ok && e == .None)
		s,_ := access(&c)
		stale: Frame_Ticket
		for iteration in 0..<3 {
			scale := 2 if iteration == 2 else 1
			size := [2]int{320*scale,121*scale}
			m := win.Metrics{width=320,height=121,pixel_w=size.x,pixel_h=size.y,scale=f64(scale),revision=u64(iteration+1)}
			testing.expect_value(t,configure(&c,{0,0,320,121},{0,0,320,121},m,true).err,Error.None)
			color: gt.Color
			testing.expect_value(t,gt.make_color(&f,&color,size,.Private),gt.Status.Ok)
			defer gt.release_color(&color)
			cmd: gt.Command
			testing.expect_value(t,gt.begin(&f,&cmd,&color,size),gt.Status.Ok)
			defer gt.close(&cmd)
			pass,status := gt.pass(&cmd,.Clear)
			testing.expect_value(t,status,gt.Status.Ok)
			frame := win.Frame{renderer=gt.renderer(&f),command_buffer=gt.handle(&cmd),pass=pass,metrics=m,sequence=u32(max(1,iteration))}
			old := s.input
			ticket,err := encode_frame(&c,frame)
			if err != .None {fmt.eprintln("encode error",mode,iteration,err)}
			if !testing.expect_value(t,err,Error.None) {gt.discard(&cmd);return}
			testing.expect(t,ticket != 0 && ticket != stale)
			_,busy := encode_frame(&c,frame)
			testing.expect_value(t,busy,Error.Busy)
			testing.expect_value(t,service(&c),Error.Busy)
			testing.expect_value(t,detach_renderer(&c),Error.Busy)
			testing.expect_value(t,destroy(&c),Error.Busy)
			testing.expect_value(t,discard_frame(&c,stale),Error.Invalid)
			stale = ticket
			if iteration == 0 {
				testing.expect_value(t,gt.discard(&cmd),gt.Status.Ok)
				testing.expect_value(t,discard_frame(&c,ticket),Error.None)
				testing.expect_value(t,discard_frame(&c,ticket),Error.Invalid)
				continue
			}
			if iteration == 1 {
				for _ in 0..<3 {
					r := key(&c,"enter",{.Command})
					testing.expect(t,r.submitted && r.err == .None)
					testing.expect(t,s.input != old && s.surface.slot.bundle == old)
					testing.expect(t,insert_text(&c,"new draft").changed)
				}
			}
			testing.expect_value(t,gt.stage_bgra(&cmd,size),gt.Status.Ok)
			testing.expect_value(t,gt.commit(&cmd),gt.Status.Ok)
			testing.expect_value(t,gt.wait(&cmd),gt.Status.Ok)
			for _ in 0..<1000 {
				err = service(&c)
				if err != .Busy {break}
				time.sleep(time.Millisecond)
			}
			testing.expect_value(t,err,Error.None)
			testing.expect_value(t,service(&c),Error.None)
			testing.expect(t,s.surface.slot.ticket == 0 && !s.surface.history.reserved)
			px,read := gt.take_bgra(&cmd)
			testing.expect_value(t,read,gt.Status.Ok)
			defer delete(px)
			upper,lower := 0,0
			for y in 0..<size.y {
				for x in 50*scale..<size.x {
					i := 4*(y*size.x+x)
					if px[i] < 140 && px[i+1] < 140 && px[i+2] < 140 {
						if y < size.y/2 {upper += 1} else {lower += 1}
					}
				}
			}
			testing.expect(t,upper > 8 && lower > 8)
		}
		testing.expect(t,log.discarded == 1 && log.executed == 2,"frame release notifications must distinguish discarded and executed frames")
		testing.expect_value(t,detach_renderer(&c),Error.None)
		d,_ := draft(&c)
		testing.expect_value(t,d.text,"new draft")
	}
}

// Render one retired frame and return a copy of its BGRA pixels.
render_surface_pixels :: proc(t: ^testing.T,f: ^gt.Fixture,c: ^Composer,m: win.Metrics,seq: u32) -> []u8 {
	size := [2]int{m.pixel_w,m.pixel_h}
	box := gpu.Rect{0,0,m.width,m.height}
	testing.expect_value(t,configure(c,box,box,m,true).err,Error.None)
	color: gt.Color
	if !testing.expect_value(t,gt.make_color(f,&color,size,.Private),gt.Status.Ok) {return nil}
	defer gt.release_color(&color)
	cmd: gt.Command
	if !testing.expect_value(t,gt.begin(f,&cmd,&color,size),gt.Status.Ok) {return nil}
	defer gt.close(&cmd)
	pass,status := gt.pass(&cmd,.Clear)
	if !testing.expect_value(t,status,gt.Status.Ok) {gt.discard(&cmd);return nil}
	frame := win.Frame{renderer=gt.renderer(f),command_buffer=gt.handle(&cmd),pass=pass,metrics=m,sequence=seq}
	_,err := encode_frame(c,frame)
	if !testing.expect_value(t,err,Error.None) {gt.discard(&cmd);return nil}
	testing.expect_value(t,gt.stage_bgra(&cmd,size),gt.Status.Ok)
	testing.expect_value(t,gt.commit(&cmd),gt.Status.Ok)
	testing.expect_value(t,gt.wait(&cmd),gt.Status.Ok)
	for _ in 0..<1000 {
		err = service(c)
		if err != .Busy {break}
		time.sleep(time.Millisecond)
	}
	if !testing.expect_value(t,err,Error.None) {return nil}
	px,read := gt.take_bgra(&cmd)
	if !testing.expect_value(t,read,gt.Status.Ok) {return nil}
	out := make([]u8,len(px))
	copy(out,px)
	delete(px)
	return out
}

row_diffs :: proc(a,b: []u8,size: [2]int,y0,y1: int) -> int {
	n := 0
	for y in y0..<y1 {
		for i in 4*(y*size.x)..<4*((y+1)*size.x) {
			if a[i] != b[i] {n += 1}
		}
	}
	return n
}

dark_count :: proc(px: []u8,size: [2]int,y0,y1: int) -> int {
	n := 0
	for y in y0..<y1 {
		for x in 50..<size.x {
			i := 4*(y*size.x+x)
			if px[i] < 140 && px[i+1] < 140 && px[i+2] < 140 {n += 1}
		}
	}
	return n
}

@(test)
surface_pane_isolation_seam_and_caret :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: gt.Fixture
	if !testing.expect_value(t,gt.init(&f),gt.Status.Ok) {return}
	defer gt.destroy(&f)
	for mode in ([2]Mode{.Code,.Rich}) {
		c: Composer
		// Same widths as the passing same-target fixture: the x>=50 dark
		// oracle needs glyphs past x=50 in both panes, which short words
		// ("INPUT"/"HISTORY") do not reach.
		o := Options{mode=mode,initial="INPUT こんにちは"}
		if !testing.expect_value(t,init(&c,o,context.allocator,context.allocator),Error.None) {return}
		defer destroy(&c)
		if !testing.expect_value(t,attach_renderer(&c,gt.renderer(&f)),Error.None) {return}
		defer detach_renderer(&c)
		sid,_ := start_stream(&c)
		ok,_ := append_stream(&c,sid,"HISTORY 履歴")
		testing.expect(t,ok)
		m := win.Metrics{width=320,height=120,pixel_w=320,pixel_h=120,scale=1,revision=1}
		size := [2]int{320,120}
		split := 60
		a := render_surface_pixels(t,&f,&c,m,1)
		if a == nil {return}
		defer delete(a)
		testing.expectf(t,dark_count(a,size,0,split) > 8 && dark_count(a,size,split,size.y) > 8,"mode %v first frame must paint both panes: upper=%d lower=%d",mode,dark_count(a,size,0,split),dark_count(a,size,split,size.y))
		testing.expect(t,insert_text(&c,"XYZ").changed)
		b := render_surface_pixels(t,&f,&c,m,2)
		if b == nil {return}
		defer delete(b)
		testing.expect_value(t,row_diffs(a,b,size,0,split),0)
		testing.expect(t,row_diffs(a,b,size,split,size.y) > 0,"editor change must redraw lower pane")
		ok,_ = append_stream(&c,sid,"MORE")
		testing.expect(t,ok)
		cc := render_surface_pixels(t,&f,&c,m,3)
		if cc == nil {return}
		defer delete(cc)
		testing.expect_value(t,row_diffs(b,cc,size,split,size.y),0)
		testing.expect(t,row_diffs(b,cc,size,0,split) > 0,"history change must redraw upper pane")
		testing.expect_value(t,row_diffs(a,b,size,split-1,split),0)
		testing.expect(t,row_diffs(b,cc,size,split-1,split) > 0 || row_diffs(b,cc,size,0,split) > 0)
	}
}
