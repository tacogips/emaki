#+build darwin
#+test
package stream_composer

import "core:testing"
import NS "core:sys/darwin/Foundation"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import win "../../vendor/gekko/window"

// Empty histories still paint their clipped pane background. Preparation of
// this case needs no GPU operations, so it can be checked without a device.
@(test)
history_empty_prepares_background :: proc(t: ^testing.T) {
	p: History_Painter
	p.renderer = (^gpu.Renderer)(rawptr(&p))
	tr: Transcript
	tr.view.viewport = {0,0,180,50}
	tr.view.clip = {10,5,150,45}
	s: Owner
	s.transcript.view = tr.view
	testing.expect(t,frame_visible(&s), "visible history must admit a frame")
	s.transcript.view.clip = {}
	testing.expect(t,!frame_visible(&s))
	s.usable = true
	testing.expect(t,frame_visible(&s))
	m := win.Metrics{width=180,height=100,scale=1,pixel_w=180,pixel_h=100,revision=1}
	testing.expect_value(t,paint_prepare(&p,&tr,m),Error.None)
	testing.expect(t,p.reserved && p.q == 1 && p.n == 0)
	testing.expect(t,p.quads[0].bounds == tr.view.viewport && p.quads[0].clip == tr.view.clip)
	paint_release(&p)
}

@(test)
empty_ancestor_clip_has_a_stable_geometry :: proc(t: ^testing.T) {
	c: Composer
	testing.expect_value(t,init(&c,{},context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	m := win.Metrics{width=180,height=100,scale=1,pixel_w=180,pixel_h=100,revision=1}
	testing.expect_value(t,configure(&c,{0,0,180,100},{200,0,10,100},m,true).err,Error.None)
	v,_ := history_view(&c)
	testing.expect(t,v.clip == {})
	r := configure(&c,{0,0,180,100},{250,10,10,20},m,true)
	after,_ := history_view(&c)
	testing.expect(t,r.err == .None && !r.redraw && after.clip == {} && after.generation == v.generation)
}

@(test)
history_strip_only_clip_does_not_prepare_text :: proc(t: ^testing.T) {
	c: Composer
	testing.expect_value(t,init(&c,{},context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	id,e := start_stream(&c)
	testing.expect_value(t,e,Error.None)
	ok,err := append_stream(&c,id,"visible text")
	testing.expect(t,ok && err == .None)
	m := win.Metrics{width=180,height=100,scale=1,pixel_w=180,pixel_h=100,revision=1}
	testing.expect_value(t,configure(&c,{0,0,180,100},{0,0,10,100},m,true).err,Error.None)
	s,_ := access(&c)
	p: History_Painter
	p.renderer = (^gpu.Renderer)(rawptr(&p))
	p.a = context.allocator
	page := &s.transcript.projection.pages[s.transcript.projection.active]
	line := page.lines[0]
	// Simulate a sprite cached by an earlier fully visible frame. Its zero
	// texture is safe to destroy without a GPU device.
	record := new(History_Sprite)
	record.owner,record.cached,record.scale,record.bytes = &p,true,{1,1},16
	line.sprite = record
	p.records,p.bytes = 1,16
	testing.expect_value(t,paint_prepare(&p,&s.transcript,m),Error.None)
	testing.expect(t,p.q == 2 && p.n == 0 && p.records == 0 && p.bytes == 0 && p.uploads == 0 && line.sprite == nil)
	paint_release(&p)
}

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
		testing.expect_value(t,configure(&c,{0,0,180,100},{20,5,140,90},m,true).err,Error.None)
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
				if y < 5*scale || y >= 50*scale || x < 20*scale || x >= 160*scale {
					if r != 255 || g != 0 || b != 0 {bleed += 1}
				} else if x < 22*scale {
					if g>120 && r<60 {indicator += 1}
				} else {
					if r<100 && g<100 && b<100 {ink += 1}
					if r>140 && r<180 && g>180 && b>235 {selected += 1}
				}
			}
		}
		testing.expect(t,bleed == 0, "history pixels must stay inside the ancestor clip")
		testing.expect(t,ink>10 && indicator == 0)
		testing.expect(t,selected>10, "history selection pixels must be visible")
	}
	testing.expect_value(t,paint_destroy(p,tr),Error.None)
}

// The 512-row projection ceiling is also the painted frame's storage bound:
// an oversized view is refused before any pin, quad or sprite work.
@(test)
history_prepare_rejects_rows_beyond_the_frame_ceiling :: proc(t: ^testing.T) {
	p: History_Painter
	p.renderer = (^gpu.Renderer)(rawptr(&p))
	p.a = context.allocator
	m := win.Metrics{width=180,height=20000,scale=1,pixel_w=180,pixel_h=20000,revision=1}
	rows512: [512]Row
	tr: Transcript
	tr.view.viewport = {0,0,180,10240}
	tr.view.clip = {0,0,180,10240}
	tr.view.anchor = {0,0}
	tr.view.rows = rows512[:]
	testing.expect_value(t,paint_prepare(&p,&tr,m),Error.Layout)
	testing.expect(t,!p.reserved && p.n == 0 && p.q == 0 && p.records == 0)
	rows513: [513]Row
	tr.view.rows = rows513[:]
	testing.expect_value(t,paint_prepare(&p,&tr,m),Error.Overflow)
	testing.expect(t,!p.reserved && p.n == 0 && p.q == 0 && p.records == 0 && p.uploads == 0)
}

// Ancestor clipping must not move the layout origin or the role strip.
@(test)
history_clip_preserves_layout_origin :: proc(t: ^testing.T) {
	v := History_View{viewport={0,0,180,50},clip={10,5,150,45},anchor={7,0},residual=3}
	rows := [1]Row{{entry={id=7},base=0}}
	v.rows = rows[:]
	origin,ok := history_origin(v)
	testing.expect(t,ok && origin == -3)
	box := history_row_box(v,origin)
	testing.expect(t,box.x == 10 && box.y == 5 && box.width == 150 && box.height == 12)
}
