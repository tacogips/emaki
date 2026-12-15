package main

import "core:mem"
import rf "../render_frame"
import gt "../../vendor/gekko/gputest"
import text "../../vendor/gekko/text"
import re "../../odin/rich_editor"
import rp "../../odin/rich_paint"

// Render the production panel, including IME, and keep the full drawable.
// The parent owns submission and reads pixels only after the GPU finishes.
render :: proc(p: ^re.Panel, scale: int) -> []u32 {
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
	if rf.begin(&capture, &fixture, {600*scale, 400*scale}) != .Ok {panic("frame init failed")}
	defer rf.release(&capture)
	frame, _, err := re.encode_frame(p,&paint,capture.cmd,capture.pass,{600,400},{})
	assert(err == .None)
	token, se := rp.submit(&paint,frame)
	assert(se == .None)
	if rf.finish(&capture, true) != .Ok {panic("GPU capture failed")}
	if rp.complete(&paint, token) != .None {panic("frame retirement failed")}
	bytes, read := gt.take_bgra(&capture.work)
	if read != .Ok {panic("pixel readback failed")}
	defer delete(bytes)
	out := make([]u32, capture.size.x * capture.size.y)
	dst := mem.slice_to_bytes(out)
	assert(len(bytes) == len(dst))
	copy(dst, bytes)
	return out
}

compare_shift :: proc(first, second: []u32, scale: int) {
	width := 600*scale
	ink := 0
	for pixel, i in first {
		x, y := i%width, i/width
		if pixel != first[0] {
			assert(x >= 31*scale && x < 451*scale && y >= 47*scale && y < 277*scale)
			ink += 1
		}
		want := first[0]
		if x >= 40*scale && y >= 20*scale {want = first[i-(20*width+40)*scale]}
		assert(second[i] == want)
	}
	assert(ink > 50*scale*scale)
}
