#+build darwin
#+test
package stream_composer

import "core:testing"
import eh "../element_host"
import gpu "../../vendor/gekko/gpu"
import re "../rich_editor"
import rich "../rich"
import rp "../rich_paint"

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
