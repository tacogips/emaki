#+build darwin
#+test
package stream_composer

import "core:testing"
import NS "core:sys/darwin/Foundation"
import gt "../../vendor/gekko/gputest"
import win "../../vendor/gekko/window"

// Seed an opaque red input surface. The overlay must change only the history
// clip and retain every submitted sprite even when the CPU projection changes.
@(test)
history_gpu_clip_selection_pins_and_budget :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: gt.Fixture
	if !testing.expect_value(t,gt.init(&f),gt.Status.Ok) {return}
	defer gt.destroy(&f)
	c: Composer
	testing.expect_value(t,init(&c,{},context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	s,_ := access(&c)
	tr := &s.transcript
	p := new(History_Painter)
	defer free(p)
	testing.expect_value(t,paint_init(p,gt.renderer(&f),context.allocator),Error.None)
	defer paint_destroy(p,tr)
	id,_ := start_stream(&c)
	ok,e := append_stream(&c,id,"漢字\tABC")
	testing.expect(t,ok && e == .None)
	testing.expect_value(t,select_history(&c,{0,0},{0,6}).err,Error.None)
	for scale in 1..=2 {
		size := [2]int{180*scale,100*scale}
		m := win.Metrics{width=180,height=100,scale=f64(scale),pixel_w=size.x,pixel_h=size.y,revision=u64(scale)}
		testing.expect_value(t,configure(&c,{0,0,180,100},{10,5,150,90},m,true).err,Error.None)
		p.budget = 1
		testing.expect_value(t,paint_prepare(p,tr,m),Error.Paint)
		testing.expect(t,!p.reserved && p.bytes == 0 && p.records == 0)
		p.budget = HISTORY_BYTES
		testing.expect_value(t,paint_prepare(p,tr,m),Error.None)
		if !testing.expect(t,p.n == 1 && p.bytes > 0 && p.peak_bitmap >= p.bytes) {return}
		uploads,charge := p.uploads,p.bytes
		first := p.pins[0]
		paint_release(p)
		testing.expect_value(t,paint_prepare(p,tr,m),Error.None)
		testing.expect(t,p.pins[0] == first && p.uploads == uploads)
		testing.expect_value(t,paint_prepare(p,tr,m),Error.Busy)
		testing.expect_value(t,paint_destroy(p,tr),Error.Busy)
		color: gt.Color
		testing.expect_value(t,gt.make_color(&f,&color,size,.Private),gt.Status.Ok)
		defer gt.release_color(&color)
		cmd: gt.Command
		testing.expect_value(t,gt.begin(&f,&cmd,&color,size),gt.Status.Ok)
		defer gt.close(&cmd)
		_,st := gt.open(&cmd,.Clear,{1,0,0,1})
		testing.expect_value(t,st,gt.Status.Ok)
		testing.expect_value(t,gt.end(&cmd),gt.Status.Ok)
		pass,status := gt.pass(&cmd,.Load)
		testing.expect_value(t,status,gt.Status.Ok)
		frame := win.Frame{renderer=gt.renderer(&f),command_buffer=gt.handle(&cmd),pass=pass,metrics=m,sequence=1}
		testing.expect_value(t,paint_encode(p,frame),Error.None)
		ok,e = append_stream(&c,id,"!")
		testing.expect(t,ok && e == .None && p.bytes == charge && !first.cached && first.pinned)
		testing.expect_value(t,gt.stage_bgra(&cmd,size),gt.Status.Ok)
		testing.expect_value(t,gt.commit(&cmd),gt.Status.Ok)
		testing.expect_value(t,gt.wait(&cmd),gt.Status.Ok)
		paint_release(p)
		testing.expect(t,p.records == 0 && p.bytes == 0 && p.n == 0)
		px,read := gt.take_bgra(&cmd)
		testing.expect_value(t,read,gt.Status.Ok)
		defer delete(px)
		ink,selected,indicator,bleed := 0,0,0,0
		for y in 0..<size.y {
			for x in 0..<size.x {
				i := 4*(y*size.x+x)
				b,g,r := px[i],px[i+1],px[i+2]
				if y < 5*scale || y >= 50*scale || x < 10*scale || x >= 160*scale {
					if r != 255 || g != 0 || b != 0 {bleed += 1}
				} else if x < 22*scale {
					if g>120 && r<60 {indicator += 1}
				} else {
					if r<100 && g<100 && b<100 {ink += 1}
					if r>140 && r<180 && g>180 && b>235 {selected += 1}
				}
			}
		}
		testing.expect_value(t,bleed,0)
		testing.expect(t,ink>10 && selected>10 && indicator>10)
	}
	testing.expect_value(t,paint_destroy(p,tr),Error.None)
}
