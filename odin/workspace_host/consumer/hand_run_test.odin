#+test
#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import host "emaki:workspace_host"
import wv "emaki:workspace_host/video"
import sw "emaki:strip_window"
import pdf "emaki:pdf_source"
import re "emaki:rich_editor"
import rich "emaki:rich"
import pf "emaki:page_images/fixtures"
import fg "emaki:media_playback/fixture_gen"
import demo "./demo"

@(private="file")
clip :: proc(t: ^testing.T, dir, name: string) -> string {
	path := fmt.tprintf("%s/%s.mov", dir, name)
	os.remove(path)
	c := [3]u8{215,30,25}
	frames: [40]fg.Frame_Spec
	for &f,i in frames {f = {pts_value=i64(i)*100,quad={c,c,c,c},marker=c}}
	ok, why := fg.write_clip(path,{w=640,h=360,timescale=1000,frames=frames[:],end_value=4000})
	testing.expectf(t,ok,"clip %s",why)
	return path
}

@(private="file")
turns :: proc(t: ^testing.T, d: ^Drive, n: int, what: string, step := u64(16)) -> bool {
	for i in 0..<n {
		d.now += step - 100 if step > 100 else 0
		if step < 100 {d.now -= 100-step}
		host.rich_tools_service(d.ws)
		if !video_turn(d) || d.ws.failed {
			fmt.eprintfln("REFUSED during %s turn %d first_err=%v anim=%v",what,i,d.ws.first_err,d.ws.app.host.anim)
			for b in d.ws.boxes[:d.ws.nboxes] {if b != nil && b.tier != .Offscreen {fmt.eprintln(b.kind,b.tier,b.placement.bounds,b.placement.clip,b.body,b.body_clip)}}
			testing.expect(t,false,what)
			return false
		}
	}
	return true
}

@(private="file")
press_id :: proc(d: ^Drive, id: u64) -> bool {
	m := host.video_mounted(d.ws)
	m.element = id
	slot, shown := wv.control_slot(m)
	if !shown {return false}
	h := &d.ws.app.host
	at := [2]f64{slot.x+12,slot.y+slot.height-10}
	down := sw.Pointer_In{button=.Left,pos=at,click_count=1,phase=.Down,token=h.next_token}
	h.next_token += 1
	_ = host.route_pointer(d.ws,down,d.now)
	_ = host.route_pointer(d.ws,{button=.Left,pos=at,click_count=1,phase=.Up},d.now)
	return true
}

@(test)
leaving_rich_with_a_movie :: proc(t: ^testing.T) {
	hand_run(t, 2, false)
}

@(test)
leaving_rich_with_everything :: proc(t: ^testing.T) {
	hand_run(t, 1, true)
}

@(private = "file")
hand_run :: proc(t: ^testing.T, scale: int, everything: bool) {
	NS.scoped_autoreleasepool()
	doc, e, r := demo.open()
	testing.expect(t, e == .None && r == .None)
	defer pdf.close(&doc)
	base, _ := pane_inputs({}, nil)
	st: [host.MAX_PANES]host.Pane_Spec
	copy(st[:],base[:])
	st[1].doc_text, st[2].rich_text = demo.MARKDOWN, demo.RICH
	st[5] = {kind=.Reader,title="Reader",width=base[0].width}
	st[6] = {kind=.Catalog,title="Catalog",width=base[0].width}
	specs := interactive_specs(st[:],7)
	dir, err := os.make_directory_temp("", "emaki-hand-run-", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	m1 := clip(t, dir, "movie1")
	img, m2: string
	if everything {
		m2 = clip(t, dir, "movie2")
		img = fmt.tprintf("%s/diagram.png", dir)
		pixels := make([]u8, 640 * 400 * 4) or_else nil
		if !testing.expect(t, pixels != nil) {return}
		defer delete(pixels)
		for &byte in pixels {byte = 200}
		for i in 0..<640*400 {pixels[4*i+3] = 255}
		data := pf.png(640, 400, 6, pixels)
		defer delete(data)
		if !testing.expect(t, data != nil && os.write_entire_file(img, data) == nil) {return}
	}
	cfg := interactive_config("",m1,&doc,{})
	cfg.clipboard = re.Clipboard{}
	s, ok := stage_open(t,specs,scale,cfg)
	if !ok {return}
	defer stage_close(t,s)
	s.m = {width=1200,height=760,pixel_w=1200*scale,pixel_h=760*scale,scale=f64(scale),revision=2}
	sw.host_resize(&s.app.host,sw.metrics_in(s.m),s.now)
	d := Drive{ws=&s.ws,f=&s.f,m=s.m,now=s.now}
	if !turns(t,&d,30,"start") {return}
	_ = host.focus(&s.ws,s.ws.dec_keys[2],d.now)
	if !turns(t,&d,80,"focus rich") {return}
	b := s.ws.boxes[2]
	ins :: proc(t: ^testing.T, b: ^host.Pane_Box, at: uint, media: rich.Media_Kind) {
		_ = re.dispatch(&b.panel,{kind=.Select,target={present=true,value={at,at}}})
		r := re.edit(&b.panel,{kind=.Insert_Element,media=media})
		testing.expectf(t,r.err==.None&&r.changed,"insert %v",r)
	}
	if everything {ins(t,b,6,rich.Video{src=m2}); if !turns(t,&d,20,"movie2") {return}}
	if everything {ins(t,b,6,rich.Image{src=img,alt="diagram.png"}); if !turns(t,&d,40,"image") {return}}
	if everything {
		for _ in 0..<2 {
			for el in re.state(&b.panel).content.elements {
				if _, mv := el.media.(rich.Video); mv {
					if !testing.expect(t, press_id(&d, el.id), "movie has no playback control") {return}
				}
				if !turns(t,&d,20,"play") {return}
			}
		}
	}
	if everything {
		_ = re.dispatch(&b.panel,{kind=.Select,target={present=true,value={5,5}}})
		testing.expect(t,re.insert_drawing(&b.panel,"Drawing").err == .None)
		if !turns(t,&d,60,"canvas") {return}
	}
	step := u64(8)
	order := [?]int{4, 0}
	small := 0
	for target in order {
		_ = host.focus(&s.ws,s.ws.dec_keys[target],d.now)
		for i in 0..<400 {
			if !turns(t,&d,1,"sweep",step) {return}
			if b.placement.visible && b.placement.clip.width > 0 && b.placement.clip.width < 2 {small += 1}
			if !s.app.host.anim && i > 4 {break}
		}
	}
	testing.expect(t,!s.ws.failed)
	testing.expect(t, s.app.host.cnt.refusals == 0, "leaving Rich refused a frame")
	testing.expect(t, small > 0, "Rich never reached a visible width below its 2 point movie border")
}

@(private)
sliver_draw :: proc(id: sw.Pane_Id, user: rawptr, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	b := (^host.Pane_Box)(user)
	// The eight-point right margin issues no Rich content ticket.
	widths := [?]f64{2, 7.5, 8, 9}
	width := widths[b.ws.frame.seq - 31]
	sample := pl
	sample.clip.x = pl.bounds.x + pl.bounds.width - width
	sample.clip.width = width
	c.clip = sample.clip
	return host.pane_draw(id, user, sample, c)
}

@(test)
sliver_needs_no_ticket :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	dir, err := os.make_directory_temp("", "emaki-sliver-", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	base, _ := pane_inputs({}, nil)
	s, ok := stage_open(t, base[2:3], 1, {video = clip(t, dir, "seed")})
	if !ok {return}
	defer stage_close(t, s)
	d := Drive{ws = &s.ws, f = &s.f, m = s.m, seq = 0, now = s.now}
	if !turns(t, &d, 30, "initialize Rich movie") {return}
	b := s.ws.boxes[0]
	if !testing.expect(t, b.video != nil && b.video_inserted) {return}
	h := &s.app.host
	h.recs[sw.find_rec(h, b.host_id)].ops.draw = sliver_draw
	for i in 0..<4 {
		issued := s.ws.st.panes[0].issued
		// This test isolates the strip draw from the asynchronous movie capture gate.
		sw.host_damage(h)
		pixels, captured := capture(&s.ws, &s.f, s.m, u32(31+i), d.now + 100 + u64(i))
		delete(pixels)
		if !testing.expect(t, captured, "draw Rich sliver") {return}
		testing.expect_value(t, s.ws.st.panes[0].issued - issued, u64(1 if i == 3 else 0))
	}
	testing.expect_value(t, h.cnt.refusals, u64(0))
}

@(private)
bad_rich_metrics :: proc(id: sw.Pane_Id, user: rawptr, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	placement := pl
	placement.pixels[0] += 1
	return host.pane_draw(id, user, placement, c)
}

@(test)
refused_pane_is_named :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	base, _ := pane_inputs({}, nil)
	s, ok := stage_open(t, base[2:4], 1)
	if !ok {return}
	defer stage_close(t, s)
	before := stage_frame(t, s)
	defer delete(before)
	if !testing.expect(t, len(before) > 0) {return}
	rich_box, draw_box := s.ws.boxes[0], s.ws.boxes[1]
	h := &s.app.host
	h.recs[sw.find_rec(h, rich_box.host_id)].ops.draw = bad_rich_metrics
	sw.host_damage(h)
	after, drawn := capture(&s.ws, &s.f, s.m, s.seq + 1, s.now + 100)
	defer delete(after)
	if !testing.expect(t, drawn && len(after) == len(before)) {return}
	refusal := sw.host_last_refusal(h)
	testing.expect(t, refusal.pane == rich_box.host_id && refusal.stage == .Draw && !s.ws.failed && !h.failed)
	testing.expect_value(t, sw.refusal_text(&refusal), "viewport metrics mismatch")
	for box in ([2]^host.Pane_Box{rich_box, draw_box}) {
		r := box.body_clip
		if !testing.expect(t, r.w > 10 && r.h > 10) {return}
		x, y := int(r.x) + 5, int(r.y + r.h) - 5
		i := 4 * (s.m.pixel_w * y + x)
		if box == rich_box {
			for channel, j in ([3]f32{sw.REFUSAL_COLOR[2], sw.REFUSAL_COLOR[1], sw.REFUSAL_COLOR[0]}) {
				testing.expect(t, abs(int(after[i+j]) - int(channel * 255)) <= 1)
			}
		} else {
			testing.expect(t, before[i] == after[i] && before[i+1] == after[i+1] && before[i+2] == after[i+2] && before[i+3] == after[i+3])
		}
	}
}
