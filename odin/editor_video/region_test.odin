#+build darwin
#+test
package editor_video

import "core:testing"
import "core:sync"
import vs "../video_source"
import re "../rich_editor"
import gt "../../vendor/gekko/gputest"

@(test)
uncertain_region_requires_terminal_evidence :: proc(t: ^testing.T) {
	panel: re.Panel
	host: Host
	host.self, host.panel = &host, &panel
	host.thread, host.lifetime = int(sync.current_thread_id()), 1
	s := &host.residents[0]
	s.incarnation = 2
	s.region = {phase = .Bound, eligible = true}
	key := Region_Handle{lifetime = 1, incarnation = 2, slot = 0}
	testing.expect_value(t, report_region(&host,key,.Completed), .Phase)
	testing.expect_value(t, report_region(&host,key,.Uncertain), .Ok)
	testing.expect_value(t, report_region(&host,key,.Discarded), .Phase)
	testing.expect_value(t, report_region(&host,key,.Completed), .Ok)
	testing.expect_value(t, s.region.disposition, .Completed)
	s.region.disposition = .Uncertain
	testing.expect_value(t, report_region(&host,key,.Failed), .Ok)
	testing.expect_value(t, s.region.disposition, .Failed)
}

@(private)
check_region :: proc(t: ^testing.T, h: ^Host, token: Placement_Token, fixture: ^gt.Fixture, route: vs.Route, inflight := false) {
	size := token.request.pixels
	renderer := gt.renderer(fixture)
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(fixture,&color,size,.Shared), .Ok) {return}
	defer testing.expect_value(t, gt.release_color(&color), .Ok)
	defer testing.expect_value(t, release_renderer(h, renderer), .Ok)
	if !testing.expect_value(t, gt.clear_sync(fixture,&color,size,{1,0,1,1}), .Ok) {return}
	passes := 3 if inflight else 2
	for pass in 0 ..< passes {
		cmd: gt.Command
		if !testing.expect_value(t, gt.begin(fixture,&cmd,&color,size), .Ok) {return}
		bad := token
		bad.generation += 1
		_, rejected, _ := encode_region(h,bad,renderer,gt.handle(&cmd),gt.target(&color))
		testing.expect_value(t, rejected.gpu, .Stale)
		key, result, encoded := encode_region(h,token,renderer,gt.handle(&cmd),gt.target(&color))
		if !testing.expectf(t, encoded && result.phase == .Bound, "encode %v", result) {
			testing.expect_value(t, gt.discard(&cmd), .Ok)
			if result.phase != .Vacant {testing.expect_value(t, report_region(h,key,.Discarded), .Ok)}
			return
		}
		testing.expect_value(t, key.receipt.route, route)
		_, busy, _ := encode_region(h,token,renderer,gt.handle(&cmd),gt.target(&color))
		testing.expect_value(t, busy.gpu, .Busy)
		forged := key
		forged.receipt.stamp.slot += 1
		testing.expect_value(t, report_region(h,forged,.Discarded), .Stale)
		if st, _ := poll_region(h,key); st != .Phase {testing.expect(t,false,"premature poll")}
		if pass == 0 {
			testing.expect_value(t, gt.discard(&cmd), .Ok)
			testing.expect_value(t, report_region(h,key,.Discarded), .Ok)
			testing.expect_value(t, report_region(h,forged,.Discarded), .Duplicate)
			continue
		}
		if !testing.expect(t, gt.stage_bgra(&cmd,size) == .Ok && can_submit(h,key)) {
			testing.expect_value(t, gt.discard(&cmd), .Ok)
			testing.expect_value(t, report_region(h,key,.Discarded), .Ok)
			return
		}
		// A receipt owns its placement independently of capture scratch.
		saved_capture, saved_token := h.capture, h.residents[token.binding.slot].token
		h.capture.serial += 1
		h.residents[token.binding.slot].token = {}
		testing.expect(t, !still_visible(h, token) && can_submit(h, key))
		if !testing.expect_value(t, gt.commit(&cmd), .Ok) {return}
		testing.expect_value(t, report_region(h,key,.Uncertain), .Ok)
		testing.expect_value(t, report_region(h,key,.Discarded), .Phase)
		testing.expect_value(t, report_region(h,key,.Submitted), .Ok)
		if pass == 2 {
			// Undo after a real commit loses display authority but retains
			// command ownership and the borrowed renderer until retirement.
			res := re.dispatch(h.panel, {kind = .Key, key = "z", mods = {.Command}})
			testing.expect(t, res.changed && !current(h,token.binding))
			testing.expect_value(t, service(h), .None)
			testing.expect_value(t, release_renderer(h,renderer), .Busy)
			testing.expect_value(t, close(h), .Busy)
			testing.expect_value(t, re.destroy(h.panel), .Busy)
		}
		if !testing.expect_value(t, gt.wait(&cmd), .Ok) {return}
		defer testing.expect_value(t, gt.close(&cmd), .Ok)
		testing.expect_value(t, report_region(h,key,.Completed), .Ok)
		status, publish := poll_region(h,key)
		h.capture, h.residents[token.binding.slot].token = saved_capture, saved_token
		if !testing.expect(t, status == .Ok && publish == (pass == 1)) {return}
		repeated, again := poll_region(h,key)
		testing.expect(t, repeated == .Duplicate && !again)
		if !publish {continue}
		bytes, read := gt.take_bgra(&cmd,context.temp_allocator)
		if !testing.expect_value(t, read, .Ok) {return}
		region, coverage := content_region(token.request)
		if !testing.expect_value(t, coverage, .Visible) {return}
		b := region.destination
		for i in 0 ..< 4 {
			x := int(b.x + b.width*i64(1+2*(i%2))/4)
			y := int(b.y + b.height*i64(1+2*(i/2))/4)
			at := 4*(y*size.x+x)
			blue, green, red := bytes[at], bytes[at+1], bytes[at+2]
			ok := (red > 140) == (i == 0 || i == 3) && (green > 140) == (i == 1 || i == 3) && (blue > 140) == (i == 2)
			testing.expectf(t, ok, "quadrant %d BGRA %v", i,bytes[at:at+4])
		}
		// The fixture marker is {20*slot, 90, 200}. The centre patch separates
		// the paused slot from the first and last frames, which share all four
		// quadrant colours. A restart that kept the end frame would read 180.
		cx, cy := int(b.x + b.width/2), int(b.y + b.height/2)
		mid := 4*(cy*size.x+cx)
		want_red := 20*int(token.stamp.slot)
		got_red, got_green, got_blue := int(bytes[mid+2]), int(bytes[mid+1]), int(bytes[mid])
		near := proc(a, b: int) -> bool {return a-b <= 40 && b-a <= 40}
		testing.expectf(t, near(got_red, want_red) && near(got_green, 90) && near(got_blue, 200),
		                "slot %v marker BGRA %v", token.stamp.slot, bytes[mid:mid+4])
		// The separate video pass must not touch the controls or the exterior.
		for at in ([]int{0,4*(int(b.y+b.height+1)*size.x+int(b.x+1))}) {
			testing.expect(t, bytes[at] == 255 && bytes[at+1] == 0 && bytes[at+2] == 255)
		}
	}
}
