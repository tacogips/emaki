#+build darwin
#+test
package editor_video

import "core:testing"
import re "../rich_editor"
import rp "../rich_paint"
import rf "../../tests/render_frame"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"

@(private)
reject_video_fallback :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Request) -> bool {
	return false
}

// The test fixture is paused exactly halfway through the second request.
// Read back BGRA without a second conversion or an intermediate image.
@(private)
check_controls :: proc(t: ^testing.T, p: ^re.Panel, req: rp.Media_Request) {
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
	capture: rf.Frame
	if !testing.expect_value(t, rf.begin(&capture, &fixture, req.pixels), .Ok) {return}
	defer rf.release(&capture)
	frame, gen, err := re.encode_frame(p, &painter, capture.cmd, capture.pass, req.logical,
	                                   {draw = reject_video_fallback})
	if !testing.expect_value(t, err, .None) {return}
	token, submitted := rp.submit(&painter, frame)
	if !testing.expect_value(t, submitted, .None) {return}
	done := rf.finish(&capture, true)
	testing.expect_value(t, rp.complete(&painter, token), .None)
	if !testing.expect_value(t, done, .Ok) {return}
	testing.expect_value(t, re.frame_finished(p, gen, true), .None)
	bytes, read := gt.take_bgra(&capture.work, context.temp_allocator)
	if !testing.expect_value(t, read, .Ok) {return}
	b := req.slot
	y := b.y+b.height-10
	for point,i in ([5][2]f64{
		{b.x+4,b.y+4}, {b.x+10,y}, {b.x+24+(b.width-24)*0.25,y},
		{b.x+24+(b.width-24)*0.75,y}, {b.x-3,y},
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
		case 3: ok = blue < 130 && green < 120 && red < 120
		case 4: ok = blue > 225 && green > 225 && red > 225
		}
		testing.expectf(t, ok, "point %d at %v BGRA %v slot %v", i,point,bytes[at:at+4],b)
	}
}
