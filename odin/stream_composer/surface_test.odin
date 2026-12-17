#+build darwin
#+test
package stream_composer

import "core:testing"
import "core:fmt"
import "core:time"
import NS "core:sys/darwin/Foundation"
import gt "../../vendor/gekko/gputest"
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
