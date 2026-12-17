#+build darwin
#+test
package rich_paint

import "core:testing"
import NS "core:sys/darwin/Foundation"
import gpu "../../vendor/gekko/gpu"
import pb "../../vendor/gekko/pixel_buffer"

foreign import ordered_system "system:System"
@(private)
foreign ordered_system {
	pthread_main_np :: proc "c" () -> i32 ---
}

Ordered_Test :: struct {
	target: Scope_Target,
	cursor: Cursor,
	fail_after_encode: bool,
}

ordered_no_media :: proc(req: Media_Request, ordinal: int, user: rawptr) -> Error {
	return .Bad_Input
}

ordered_text :: proc(r: ^gpu.Renderer, enc: ^gpu.Encoder, pixels: [2]int, parent: gpu.Pixel_Box, user: rawptr) -> pb.Status {
	c := (^Ordered_Test)(user)
	if preflight_ordered(c.cursor,enc) != .None {return .Encoding}
	_,_,found,err := emit_until_media(c.cursor,enc)
	if found || err != .None {return .Encoding}
	return .Ok
}

ordered_body :: proc(cell: ^pb.Pass_Cell,id: pb.Pass_ID,user: rawptr) -> pb.Status {
	c := (^Ordered_Test)(user)
	return pb.paint_in_pass(cell,id,c.target.renderer,ordered_text,user)
}

ordered_visitor :: proc(cursor: Cursor,user: rawptr) -> Error {
	c := (^Ordered_Test)(user)
	c.cursor = cursor
	t := c.target
	if e := scan_media(cursor,ordered_no_media,user); e != .None {return e}
	opt := pb.Pass_Options{pixels=t.pixels,parent=t.parent,load=.Clear,clear=t.color}
	if pb.with_pass(t.renderer,t.command,t.target,opt,ordered_body,user) != .Ok {return .Metal}
	return .Callback if c.fail_after_encode else .None
}

@(test)
ordered_clipped_text_retains_pins_until_terminal :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	// pb.with_pass admits only the main thread and rejects any other caller
	// before touching its arguments. The non-inline rich_paint suite runs on
	// worker threads, so there the scenario can only witness that lazy
	// rejection; the full scenario runs inline in the video_pass checker
	// native stage (odin/video_pass/gates.py).
	if pthread_main_np() != 1 {
		testing.expect_value(t, pb.with_pass(nil, nil, nil, {}, nil, nil), pb.Status.Owner)
		return
	}
	r: Rig
	if !rig_init(t,&r) {return}
	defer rig_destroy(t,&r)
	l: Layout
	if !layout_init(t,&l) {return}
	defer layout_destroy(&l)
	view,built := layout_build(t,&l,"日本語 one two three",0,200,40)
	if !built {return}
	logical := [2]f64{200,40}
	params := default_params(view,logical)
	p := &r.painter
	for scale in SCALES {
		baseline,ok := render(t,&r,logical,scale,[]Panel_Case{{view,params}})
		if !ok {return}
		for trial in 0 ..< 3 {
			tr,made := make_target(t,&r,logical,scale)
			if !made {return}
			defer if tr.cmd != nil {release_target(tr)}
			f,err := begin_frame(p,tr.cmd,tr.pass,tr.target,logical,true,DEFAULT_CLEAR)
			if !testing.expect_value(t,err,.None) {return}
			marked := params
			marked.media = routing_provider()
			panel,perr := prepare_panel(p,f,view,&marked)
			if !testing.expect_value(t,perr,.None) {return}
			key := Frame_Binding{f,77,u64(trial+1),uintptr(tr.cmd)}
			box := gpu.Pixel_Box{7,3,tr.size.x/2,tr.size.y-1}
			if trial == 0 {box = {0,0,tr.size.x,tr.size.y}}
			target := Scope_Target{binding=key,pass=tr.pass,command=tr.cmd,target=tr.target,renderer=r.renderer,
			                       pixels=tr.size,logical=logical,parent=box,clear=true,color=DEFAULT_CLEAR}
			c := Ordered_Test{target=target,fail_after_encode=trial==2}
			wrong := target
			wrong.binding.command += 1
			testing.expect_value(t,visit_panel(p,panel,wrong,ordered_visitor,&c),.Stale)
			status := visit_panel(p,panel,target,ordered_visitor,&c)
			testing.expect_value(t,scan_media(c.cursor,ordered_no_media,&c),.Stale)
			testing.expect_value(t,abort(p,f),.Busy)
			if trial == 2 {
				testing.expect_value(t,status,.Callback)
				testing.expect_value(t,freeze_frame(p,key),.Poisoned)
				release_target(tr)
				testing.expect_value(t,release_discarded(p,key),.None)
				continue
			}
			if !testing.expect_value(t,status,.None) {return}
			rb,read := readback_encode(t,tr)
			if !read {return}
			testing.expect_value(t,freeze_frame(p,key),.None)
			testing.expect_value(t,transfer_frozen(p,wrong.binding),.Stale)
			_,blocked := submit(p,f)
			testing.expect_value(t,blocked,.Busy)
			commit_target(tr)
			testing.expect_value(t,transfer_frozen(p,key),.None)
			testing.expect_value(t,complete(p,{f.owner,f.slot,f.gen}),.Busy)
			if !wait_target(t,tr) {return}
			testing.expect_value(t,complete_owned(p,key),.None)
			testing.expect_value(t,complete_owned(p,key),.Stale)
			img := readback_decode(rb)
			mismatches,ink := 0,0
			for y in 0 ..< img.h {
				for x in 0 ..< img.w {
					if x >= box.left && x < box.right && y >= box.top && y < box.bottom {
						if pixel(img,x,y) != pixel(baseline,x,y) {mismatches += 1}
						if !is_clear(img,x,y) {ink += 1}
					} else if !is_clear(img,x,y) {mismatches += 1}
				}
			}
			testing.expectf(t,ink > 0 && mismatches == 0,"ink %d mismatched %d",ink,mismatches)
		}
	}
}
