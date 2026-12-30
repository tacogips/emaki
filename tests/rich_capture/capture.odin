#+build darwin
package rich_capture

import rf "../../vendor/gekko/gputest/frame"
import gt "../../vendor/gekko/gputest"
import text "../../vendor/gekko/text"
import re "../../odin/rich_editor"
import rp "../../odin/rich_paint"

// Render the production panel, including IME, and keep the full drawable.
// The parent owns submission and reads pixels only after the GPU finishes.
// Returns owned BGRA bytes. This blocking capture is for test consumers.
render :: proc(p: ^re.Panel, logical: [2]f64, pixels: [2]int, media := rp.Media_Provider{}) -> []u8 {
	fixture: gt.Fixture
	if gt.init(&fixture) != .Ok {panic("GPU fixture init failed")}
	defer {
		if gt.destroy(&fixture) != .Ok {panic("GPU fixture still busy")}
	}
	r := gt.renderer(&fixture)
	t: text.Painter
	if text.painter_init(&t, r) != .None {panic("text painter init failed")}
	defer text.painter_destroy(&t)
	paint: rp.Painter
	if rp.painter_init(&paint, r, &t, context.allocator, rp.DEFAULT_LIMITS) != .None {panic("paint init failed")}
	defer {
		if rp.painter_destroy(&paint) != .None {panic("paint cleanup failed")}
	}
	capture: rf.Frame
	if rf.begin(&capture, &fixture, pixels) != .Ok {panic("frame init failed")}
	defer rf.release(&capture)
	frame, _, err := re.encode_frame(p,&paint,capture.cmd,capture.pass,logical,media)
	if err != .None {panic("panel encoding failed")}
	token, se := rp.submit(&paint,frame)
	if se != .None {panic("panel submission failed")}
	if rf.finish(&capture, true) != .Ok {panic("GPU capture failed")}
	if rp.complete(&paint, token) != .None {panic("frame retirement failed")}
	bytes, read := gt.take_bgra(&capture.work)
	if read != .Ok {panic("pixel readback failed")}
	return bytes
}

// Borrow one four-byte array per pixel from the original allocation.
// Reinterpreting a slice header directly would retain the byte count.
pixels_bgra :: proc(bytes: []u8) -> [][4]u8 {
	assert(len(bytes)%4 == 0)
	return ([^][4]u8)(raw_data(bytes))[:len(bytes)/4]
}
