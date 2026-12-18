#+build darwin
#+test
package stream_composer

import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import eh "../element_host"
import gpu "../../vendor/gekko/gpu"
import re "../rich_editor"
import rich "../rich"
import rp "../rich_paint"
import gt "../../vendor/gekko/gputest"
import win "../../vendor/gekko/window"

Custom_Probe :: struct {
	route_calls, custom_calls, media_calls: int,
	width, height: u32,
	kind, payload: string,
	tag: eh.Result_Tag,
	media_id: u64,
}

custom_route_draw :: proc(user: rawptr,kind,payload: string,req: eh.Request) -> (eh.Result,eh.Error) {
	p := (^Custom_Probe)(user)
	p.route_calls += 1
	p.width,p.height,p.kind,p.payload = req.width,req.height,kind,payload
	return {tag=.Token,token=77},.None
}

custom_probe_draw :: proc(user: rawptr,enc: ^gpu.Encoder,req: ^rp.Media_Request,value: eh.Result) -> bool {
	p := (^Custom_Probe)(user)
	p.custom_calls += 1
	p.tag = value.tag
	return true
}

custom_media_probe :: proc(user: rawptr,enc: ^gpu.Encoder,req: ^rp.Media_Request) -> bool {
	p := (^Custom_Probe)(user)
	p.media_calls += 1
	p.media_id = req.id
	return true
}

custom_dummy :: proc(user: rawptr,enc: ^gpu.Encoder,req: ^rp.Media_Request,value: eh.Result) -> bool {return true}

@(test)
custom_configuration_is_rejected_outside_rich_pairs :: proc(t: ^testing.T) {
	r: eh.Registry
	testing.expect_value(t,eh.init(&r,context.allocator),eh.Error.None)
	defer eh.destroy(&r)
	c: Composer
	code := Options{registry=&r,custom=custom_dummy}
	testing.expect_value(t,init(&c,code,context.allocator,context.allocator),Error.Unsupported)
	rich_only_registry := Options{mode=.Rich,registry=&r}
	testing.expect_value(t,init(&c,rich_only_registry,context.allocator,context.allocator),Error.Unsupported)
	rich_only_custom := Options{mode=.Rich,custom=custom_dummy}
	testing.expect_value(t,init(&c,rich_only_custom,context.allocator,context.allocator),Error.Unsupported)
}

@(test)
custom_elements_report_route_and_rotate_hosts_on_submit :: proc(t: ^testing.T) {
	p := Custom_Probe{}
	rt := eh.Renderer{user=&p,draw=custom_route_draw}
	r: eh.Registry
	testing.expect_value(t,eh.init(&r,context.allocator),eh.Error.None)
	testing.expect_value(t,eh.register(&r,"probe",&rt),eh.Error.None)
	defer eh.destroy(&r)
	c: Composer
	o := Options{mode=.Rich,registry=&r,custom=custom_probe_draw,user=&p,
		media={user=&p,draw=custom_media_probe}}
	testing.expect_value(t,init(&c,o,context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	testing.expect_value(t,layout_test(&c).err,Error.None)
	testing.expect_value(t,insert_text(&c,"hi").err,Error.None)
	testing.expect_value(t,rich_event(&c,{kind=.Insert_Element,media=rich.Custom{"probe","p"}}).err,Error.None)
	s,e := access(&c)
	testing.expect_value(t,e,Error.None)
	elements := re.state(&s.input.panel).content.elements
	testing.expect(t,len(elements) == 1)
	id1 := elements[0].id
	testing.expect_value(t,report_custom(s,s.input),Error.None)
	testing.expect(t,s.input.reported && len(s.input.report) == 1 && s.input.report[0].id == id1)
	testing.expect_value(t,report_custom(s,s.input),Error.None)
	req := rp.Media_Request{id=id1,slot={0,0,10,5},scale={2,3}}
	testing.expect(t,custom_media_draw(s,nil,&req))
	testing.expect(t,p.route_calls == 1 && p.width == 20 && p.height == 15 && p.kind == "probe" && p.payload == "p")
	testing.expect(t,p.custom_calls == 1 && p.tag == .Token)
	testing.expect_value(t,rich_event(&c,{kind=.Insert_Element,media=rich.Custom{"absent","q"}}).err,Error.None)
	elements = re.state(&s.input.panel).content.elements
	id2 := elements[len(elements)-1].id
	testing.expect_value(t,report_custom(s,s.input),Error.None)
	testing.expect(t,len(s.input.report) == 2)
	req.id = id2
	testing.expect(t,custom_media_draw(s,nil,&req))
	testing.expect(t,p.custom_calls == 2 && p.route_calls == 1)
	testing.expect_value(t,rich_event(&c,{kind=.Insert_Element,media=rich.Image{src="x"}}).err,Error.None)
	elements = re.state(&s.input.panel).content.elements
	req.id = elements[len(elements)-1].id
	testing.expect(t,custom_media_draw(s,nil,&req))
	testing.expect(t,p.media_calls == 1 && p.media_id == req.id && p.custom_calls == 2)
	req.id = 9999
	testing.expect(t,!custom_media_draw(s,nil,&req))
	req.id = id1
	req.slot.width = 0
	testing.expect(t,!custom_media_draw(s,nil,&req))
	testing.expect(t,p.route_calls == 1 && p.custom_calls == 2)
	testing.expect(t,key(&c,"enter",{.Command}).submitted)
	n,ne := history_count(&c)
	testing.expect(t,ne == .None && n == 1)
	testing.expect(t,s.input.host_open && !s.input.reported && len(s.input.report) == 0)
}

// A failing eh.report must free the staged keys/clones (test memory tracking
// fails on the leak) and retain the prior (empty) report.
@(test)
custom_report_failure_frees_staged_and_retains_prior :: proc(t: ^testing.T) {
	p := Custom_Probe{}
	rt := eh.Renderer{user=&p,draw=custom_route_draw}
	r: eh.Registry
	testing.expect_value(t,eh.init(&r,context.allocator),eh.Error.None)
	testing.expect_value(t,eh.register(&r,"probe",&rt),eh.Error.None)
	defer eh.destroy(&r)
	c: Composer
	o := Options{mode=.Rich,registry=&r,custom=custom_probe_draw,user=&p}
	testing.expect_value(t,init(&c,o,context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	testing.expect_value(t,layout_test(&c).err,Error.None)
	testing.expect_value(t,insert_text(&c,"hi").err,Error.None)
	testing.expect_value(t,rich_event(&c,{kind=.Insert_Element,media=rich.Custom{"probe","p"}}).err,Error.None)
	s,_ := access(&c)
	testing.expect_value(t,report_custom(s,s.input),Error.None)
	testing.expect(t,s.input.reported && s.input.visible && len(s.input.report) == 1)
	// Hide externally and simulate a failed show: the next report of the
	// same keys must retry set_visible(true), not early-return hidden.
	testing.expect_value(t,eh.set_visible(&r,s.input.host,1,false),eh.Error.None)
	s.input.visible = false
	testing.expect_value(t,report_custom(s,s.input),Error.None)
	testing.expect(t,s.input.visible,"failed show must be retried on the next report")
	// Suspended panes hide: set_bundle_visible(false) is the encode_input path.
	testing.expect_value(t,set_bundle_visible(s,s.input,false),Error.None)
	testing.expect(t,!s.input.visible)
	testing.expect_value(t,set_bundle_visible(s,s.input,false),Error.None)
	// Failing report: release the host underneath the bundle. Staged clones
	// must be freed and the prior report retained.
	prior := s.input.report
	testing.expect_value(t,eh.release(&r,s.input.host),eh.Error.None)
	testing.expect_value(t,rich_event(&c,{kind=.Insert_Element,media=rich.Custom{"probe","q"}}).err,Error.None)
	testing.expect(t,report_custom(s,s.input) != .None)
	testing.expect(t,s.input.reported && len(s.input.report) == len(prior))
	testing.expect(t,report_custom(s,s.input) != .None,"repeated failing report must keep failing without leaking")
	// Prevent drop_bundle from releasing the already-released host twice.
	s.input.host_open = false
}

// Rich submit must reset every piece of rich state, not just the text: a
// caller store, pending toggle style, block alignment, spans, elements and
// undo/redo history.
@(test)
rich_submit_resets_store_style_align_spans_blocks_elements :: proc(t: ^testing.T) {
	store: rich.Rich_Store
	rich.store_init(&store,context.allocator)
	defer rich.store_destroy(&store)
	c: Composer
	o := Options{mode=.Rich,store=&store}
	testing.expect_value(t,init(&c,o,context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	testing.expect_value(t,layout_test(&c).err,Error.None)
	testing.expect_value(t,rich_event(&c,{kind=.Insert,text="hi"}).err,Error.None)
	testing.expect_value(t,rich_event(&c,{kind=.Toggle_Style,style=.Bold}).err,Error.None)
	testing.expect_value(t,insert_text(&c,"!").err,Error.None)
	testing.expect_value(t,rich_event(&c,{kind=.Align,align=.Center}).err,Error.None)
	testing.expect_value(t,rich_event(&c,{kind=.Insert_Element,media=rich.Image{src="x"}}).err,Error.None)
	before,_ := draft(&c)
	testing.expect(t,before.text != "" && before.elements == 1 && before.undo > 0)
	testing.expect(t,before.spans > 0 || before.blocks > 0,"expected rich formatting before submit")
	s,_ := access(&c)
	st := re.state(&s.input.panel)
	testing.expect(t,len(st.content.blocks) == 0 || st.content.blocks[0].layout.align == .Center || before.blocks == 0)
	r := rich_event(&c,{kind=.Key,key="enter",mods={.Command}})
	testing.expect(t,r.submitted && r.err == .None)
	after,_ := draft(&c)
	testing.expect_value(t,after.text,"")
	testing.expect_value(t,after.elements,0)
	testing.expect_value(t,after.spans,0)
	testing.expect_value(t,after.undo,0)
	testing.expect_value(t,after.redo,0)
	testing.expect(t,after.blocks <= 1)
	// Pending bold and center alignment must not leak into the fresh editor.
	st2 := re.state(&s.input.panel)
	for sp in st2.content.spans {
		testing.expect(t,sp.bold != rich.Opt(bool){present=true,value=true})
	}
	for b in st2.content.blocks {
		testing.expect_value(t,b.layout.align,rich.Block_Align.Left)
	}
	testing.expect(t,insert_text(&c,"new").changed)
	fresh,_ := draft(&c)
	testing.expect_value(t,fresh.text,"new")
	st3 := re.state(&s.input.panel)
	for sp in st3.content.spans {
		testing.expect(t,sp.bold != rich.Opt(bool){present=true,value=true})
	}
}

render_custom_once :: proc(t: ^testing.T,f: ^gt.Fixture,c: ^Composer,m: win.Metrics,size: [2]int,seq: u32) -> []u8 {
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

// Real encode_frame path: Image slots must reach Options.media and Custom
// slots must reach the element_host route and Options.custom during GPU
// encoding (not just the nil-encoder probe above).
@(test)
encode_frame_drives_media_and_custom_providers :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: gt.Fixture
	if !testing.expect_value(t,gt.init(&f),gt.Status.Ok) {return}
	defer gt.destroy(&f)
	p := Custom_Probe{}
	rt := eh.Renderer{user=&p,draw=custom_route_draw}
	r: eh.Registry
	testing.expect_value(t,eh.init(&r,context.allocator),eh.Error.None)
	testing.expect_value(t,eh.register(&r,"probe",&rt),eh.Error.None)
	defer eh.destroy(&r)
	c: Composer
	o := Options{mode=.Rich,registry=&r,custom=custom_probe_draw,user=&p,
		media={user=&p,draw=custom_media_probe}}
	testing.expect_value(t,init(&c,o,context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	testing.expect_value(t,attach_renderer(&c,gt.renderer(&f)),Error.None)
	defer detach_renderer(&c)
	// Configure before editing: inserts are dropped while the viewport is
	// unfocused, so asserting only err == None would encode an empty editor
	// and never reach a media slot. Each block element is 200pt tall in a
	// ~60pt pane, so encode after each insertion while it is the visible one.
	m := win.Metrics{width=320,height=121,pixel_w=320,pixel_h=121,scale=1,revision=1}
	box := gpu.Rect{0,0,320,121}
	testing.expect_value(t,configure(&c,box,box,m,true).err,Error.None)
	size := [2]int{320,121}
	testing.expect(t,insert_text(&c,"hi there this is a long line of text ").changed)
	testing.expect(t,rich_event(&c,{kind=.Insert_Element,media=rich.Image{src="x"}}).changed)
	px1 := render_custom_once(t,&f,&c,m,size,1)
	if px1 == nil {return}
	defer delete(px1)
	testing.expectf(t,p.media_calls >= 1,"encode_frame must forward Image slots to Options.media, got %d",p.media_calls)
	testing.expect(t,rich_event(&c,{kind=.Insert_Element,media=rich.Custom{"probe","p"}}).changed)
	px := render_custom_once(t,&f,&c,m,size,2)
	if px == nil {return}
	defer delete(px)
	testing.expectf(t,p.route_calls >= 1 && p.custom_calls >= 1,"encode_frame must route Custom slots, route=%d custom=%d",p.route_calls,p.custom_calls)
	testing.expect_value(t,p.tag,eh.Result_Tag.Token)
	lower := 0
	for y in size.y/2..<size.y {
		for x in 12..<size.x {
			i := 4*(y*size.x+x)
			if px[i] < 140 && px[i+1] < 140 && px[i+2] < 140 {lower += 1}
		}
	}
	testing.expect(t,lower > 8,"rich editor pane with media/custom must paint dark pixels")
}
