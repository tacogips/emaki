#+build darwin
#+test
package editor_video

import "core:testing"
import vs "../video_source"
import re "../rich_editor"
import rp "../rich_paint"
import rf "../../vendor/gekko/gputest/frame"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"

@(private)
reject_video_fallback :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	return false
}

// The test fixture is paused exactly halfway through the second request.
// Read back BGRA without a second conversion or an intermediate image.
@(private)
check_controls :: proc(t: ^testing.T, h: ^Host, req: rp.Media_Request, route: vs.Route, want_slot: u64 = 5, ended := false, inflight := false) {
	p := h.panel
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), .Ok) {return}
	defer testing.expect_value(t, gt.destroy(&fixture), .Ok)
	renderer := gt.renderer(&fixture)
	tp: gtext.Painter
	if !testing.expect_value(t, gtext.painter_init(&tp, renderer), .None) {return}
	defer gtext.painter_destroy(&tp)
	painter: rp.Painter
	if !testing.expect_value(t, rp.painter_init(&painter, renderer, &tp, context.allocator), .None) {return}
	defer testing.expect_value(t, rp.painter_destroy(&painter), .None)
	abandoned: rf.Frame
	if !testing.expect_value(t, rf.begin(&abandoned, &fixture, req.pixels), .Ok) {return}
	dropped, _, drop_serial, drop_err := encode_capture(h, &painter, abandoned.cmd, abandoned.pass, req.logical)
	rf.release(&abandoned)
	if !testing.expect_value(t, drop_err, .None) {return}
	testing.expect_value(t, rp.abort(&painter, dropped), .None)
	testing.expect_value(t, finish_capture(h, drop_serial, dropped, false), .None)
	_, exposed := placement(h, req.id)
	testing.expect(t, !exposed && !h.capture.pending)
	capture: rf.Frame
	if !testing.expect_value(t, rf.begin(&capture, &fixture, req.pixels), .Ok) {return}
	defer rf.release(&capture)
	frame, gen, serial, err := encode_capture(h, &painter, capture.cmd, capture.pass, req.logical,
	                                   {draw = reject_video_fallback})
	if !testing.expect_value(t, err, .None) {return}
	defer {
		if h.capture.pending {testing.expect_value(t, finish_capture(h, serial, frame, false), .None)}
	}
	_, exposed = placement(h, req.id)
	testing.expect(t, !exposed && serial != drop_serial)
	_, _, _, again := encode_capture(h, &painter, capture.cmd, capture.pass, req.logical)
	testing.expect_value(t, again, .Busy)
	testing.expect_value(t, finish_capture(h, drop_serial, frame, true), .Stale)
	testing.expect_value(t, finish_capture(h, serial, dropped, true), .Stale)
	token, submitted := rp.submit(&painter, frame)
	if !testing.expect_value(t, submitted, .None) {
		testing.expect_value(t, rp.abort(&painter, frame), .None)
		return
	}
	done := rf.finish(&capture, true)
	testing.expect_value(t, rp.complete(&painter, token), .None)
	if !testing.expect_value(t, done, .Ok) {return}
	_, exposed = placement(h, req.id)
	testing.expect(t, !exposed)
	testing.expect_value(t, finish_capture(h, serial, frame, true), .None)
	testing.expect_value(t, finish_capture(h, serial, frame, true), .Stale)
	placed, visible := placement(h, req.id)
	testing.expect(t, visible && placed.serial == serial && placed.generation == gen &&
	                  placed.request == req && u64(placed.stamp.slot) == want_slot && current(h, placed.binding))
	testing.expect_value(t, re.frame_finished(p, gen, true), .None)
	bytes, read := gt.take_bgra(&capture.work, context.temp_allocator)
	if !testing.expect_value(t, read, .Ok) {return}
	b := req.slot
	y := b.y+b.height-10
	// Paused at slot 5 the bar is half filled. Ended at slot 9 it is 90 percent
	// filled, so 75 percent is cyan and 95 percent is the unfilled track.
	for point,i in ([6][2]f64{
		{b.x+4,b.y+4}, {b.x+10,y}, {b.x+24+(b.width-24)*0.25,y},
		{b.x+24+(b.width-24)*0.75,y}, {b.x-3,y}, {b.x+24+(b.width-24)*0.95,y},
	}) {
		xp := int(point.x*req.scale.x)
		yp := int(point.y*req.scale.y)
		if !testing.expect(t, xp >= 0 && yp >= 0 && xp < req.pixels.x && yp < req.pixels.y) {return}
		at := 4*(xp+yp*req.pixels.x)
		blue, green, red := bytes[at], bytes[at+1], bytes[at+2]
		ok := false
		switch i {
		case 0: ok = blue < 40 && red < 25
		case 1: ok = blue > 220 && green > 220 && red > 220
		case 2: ok = blue > 230 && green > 175 && red < 85
		case 3:
			if ended {ok = blue > 230 && green > 175 && red < 85}
			else {ok = blue < 130 && green < 120 && red < 120}
		case 4: ok = blue > 225 && green > 225 && red > 225
		case 5: ok = blue < 130 && green < 120 && red < 120
		}
		testing.expectf(t, ok, "point %d at %v BGRA %v slot %v", i,point,bytes[at:at+4],b)
	}
	if visible {check_region(t, h, placed, &fixture, route, inflight)}
}
