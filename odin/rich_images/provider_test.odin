#+build darwin
#+test
package rich_images

import "core:testing"
import NS "core:sys/darwin/Foundation"
import f "../page_images/fixtures"
import rp "../rich_paint"
import rf "../../vendor/gekko/gputest/frame"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"

// Reuse one uploaded image on two simultaneously live, distinct frame targets.
// Only value geometry may survive from the first callback to the second.
@(test)
provider_borrows_each_frame_target :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), .Ok) {return}
	defer testing.expect_value(t, gt.destroy(&fixture), .Ok)
	s: Set
	defer destroy(&s)
	pixels := [4]byte{255, 0, 0, 255}
	data := f.png(1, 1, 6, pixels[:])
	defer delete(data)
	id, _, _ := add(&s, data)
	if !testing.expect(t, id != 0) {return}
	cb := provider(&s)
	renderer := gt.renderer(&fixture)
	frames: [2]rf.Frame
	if !testing.expect_value(t, rf.begin(&frames[0], &fixture, {8, 8}), .Ok) {return}
	defer rf.release(&frames[0])
	if !testing.expect_value(t, rf.begin(&frames[1], &fixture, {8, 8}), .Ok) {return}
	defer rf.release(&frames[1])
	testing.expect(t, frames[0].target != frames[1].target)
	request := rp.Media_Request{
		id = id, slot = {0, 0, 8, 8}, clip = {0, 0, 8, 8}, clip_px = {0, 0, 8, 8},
		logical = {8, 8}, pixels = {8, 8}, scale = {1, 1},
	}
	for &frame in frames {
		enc := gpu.begin_clear(renderer, frame.cmd, frame.pass, frame.size, {0, 0, 0, 1})
		if !testing.expect(t, enc != nil) {return}
		gpu.restore_full(enc, frame.size)
		draw := rp.Media_Draw{request = request, renderer = renderer, target = frame.target}
		ok := cb.draw(cb.user, enc, &draw)
		gpu.end_overlay(enc)
		if !testing.expect(t, ok) {return}
		if !testing.expect_value(t, rf.finish(&frame, true), .Ok) {return}
		bgra, read := gt.take_bgra(&frame.work, context.temp_allocator)
		if !testing.expect_value(t, read, .Ok) {return}
		at := 4 * (4*8 + 4)
		testing.expect(t, bgra[at] == 0 && bgra[at+1] == 0 && bgra[at+2] == 255 && bgra[at+3] == 255)
		testing.expect(t, s.uploads == 1)
	}
}
