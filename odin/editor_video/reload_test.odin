#+build darwin
#+test
package editor_video

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import d "./decisions"
import mp "../media_playback"
import fg "../media_playback/fixture_gen"
import "../media_playback/platform"
import r "../rich"
import codec "../rich_codec"
import re "../rich_editor"
import rp "../rich_paint"
import typography "../typography"
import gt "../../vendor/gekko/gputest"
import rf "../../vendor/gekko/gputest/frame"
import gtext "../../vendor/gekko/text"

@(test)
ended_movie_reloads_another_file :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	exe, e := os.get_executable_path(context.temp_allocator)
	if !testing.expect(t, e == nil) {return}
	prefix := fmt.tprintf("%s.%d", exe, os.get_pid())
	a, b := fmt.tprintf("%s.reload-a.mov", prefix), fmt.tprintf("%s.reload-b.mov", prefix)
	defer _ = os.remove(a)
	defer _ = os.remove(b)
	quads := [4][3]u8{{210, 20, 30}, {20, 210, 30}, {20, 30, 210}, {215, 215, 30}}
	frames: [10]fg.Frame_Spec
	for &f, i in frames {
		f = {pts_value = 100*i64(i), marker = {u8(i*20), 90, 200}, quad = quads}
	}
	ok, reason := fg.write_clip(a, {w = 100, h = 60, timescale = 1000, frames = frames[:], end_value = 1000})
	if !testing.expectf(t, ok, "first clip: %s", reason) {return}
	reversed := [4][3]u8{quads[3], quads[2], quads[1], quads[0]}
	for &f, i in frames {f.quad, f.marker = reversed, {90, u8(i*20), 40}}
	ok, reason = fg.write_clip(b, {w = 100, h = 60, timescale = 1000, frames = frames[:], end_value = 1000})
	if !testing.expectf(t, ok, "second clip: %s", reason) {return}

	p: re.Panel
	font, font_status := typography.named_font("Helvetica")
	if !testing.expect_value(t, font_status, typography.Status.Ok) {return}
	style := re.Style{font = {size = 16, weight = 400, line_height = 20, family = font}, font_key = 1}
	if !testing.expect_value(t, re.init(&p, "", nil, style), re.Error.None) {return}
	defer testing.expect_value(t, re.destroy(&p), re.Error.None)
	vp := re.Viewport{bounds = {10,20,600,440}, clip = {10,20,600,440}, focused = true,
		metrics = {width = 640, height = 480, pixel_w = 640, pixel_h = 480, scale = 1, revision = 1}}
	if !testing.expect_value(t, re.configure(&p, vp, style).err, re.Error.None) {return}
	h: Host
	if !testing.expect_value(t, attach(&h, &p, runtime.heap_allocator(), platform.source(.Software)), re.Error.None) {return}
	defer {
		for close(&h) == .Busy {time.sleep(time.Millisecond)}
	}
	if !testing.expect(t, re.dispatch(&p, {kind = .Insert_Element, media = r.Video{src = a}}).changed) {return}
	if !testing.expect_value(t, re.layout(&p), re.Error.None) {return}
	id := re.state(&p).content.elements[0].id
	old, found := binding(&h, id)
	if !testing.expect(t, found && current(&h, old)) {return}
	first := &h.residents[old.slot]
	if !reload_await(t, &h, first, .Ready) {return}
	box := first.request.slot
	press := re.Event{kind = .Down, x = box.x + 12, y = box.y + box.height - 10}
	if !testing.expect(t, re.dispatch(&p, press).redraw) {return}
	if !reload_await(t, &h, first, .Ended) {return}
	if !testing.expect(t, first.visual.position == 9 && first.visual.stamp.slot == 9) {return}
	check_controls(t, &h, first.request, .Software_Copy, 9, true)

	saved: codec.Encoded
	defer codec.encoded_destroy(&saved)
	if !testing.expect_value(t, re.save_document(&p, &saved), re.Error.None) {return}
	changed, replaced := strings.replace_all(codec.json(&saved), "reload-a.mov", "reload-b.mov", context.temp_allocator)
	if !testing.expect(t, replaced && changed != codec.json(&saved)) {return}
	if !testing.expect_value(t, re.load_document(&p, changed), re.Error.None) {return}
	testing.expect(t, !current(&h, old) && re.state(&p).history == {})
	if !testing.expect_value(t, re.layout(&p), re.Error.None) {return}
	fresh, present := binding(&h, id)
	if !testing.expect(t, present && fresh.incarnation != old.incarnation && current(&h, fresh)) {return}
	second := &h.residents[fresh.slot]
	if !testing.expect(t, second.visual.stamp == {} && second.visual.position == 0,
	                    "reload retained the old visual") {return}
	if !reload_await(t, &h, second, .Ready) {return}
	if !read_reloaded(t, &h, second, false, reversed) {return}
	box = second.request.slot
	press.x, press.y = box.x + 24, box.y + box.height - 10
	if !testing.expect(t, re.dispatch(&p, press).redraw) {return}
	// Seeking from Ready restores Ready after the frame arrives, as in Rust.
	if !reload_await(t, &h, second, .Ready, pictured = true) {return}
	testing.expect(t, second.visual.position == 0 && second.visual.stamp.slot == 0)
	_ = read_reloaded(t, &h, second, true, reversed)
}

@(private)
reload_await :: proc(t: ^testing.T, h: ^Host, s: ^Resident, state: r.Playback_State, pictured := false) -> bool {
	start := time.tick_now()
	for time.tick_since(start) < 10*time.Second {
		if !serviced(t, h) {return false}
		if s.visual.state == state && (!pictured || s.visual.stamp.session_id != 0) {return true}
		frame, acquired := mp.acquire_frame(&s.session)
		if acquired.kind == .OK {mp.release_frame(&frame)}
		time.sleep(time.Millisecond)
	}
	return testing.expectf(t, false, "wanted %v, got %v (session %v)", state, s.visual, mp.snapshot(&s.session))
}

@(private)
read_reloaded :: proc(t: ^testing.T, h: ^Host, s: ^Resident, pictured: bool, quads: [4][3]u8) -> bool {
	req := s.request
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), .Ok) {return false}
	defer testing.expect_value(t, gt.destroy(&fixture), .Ok)
	renderer := gt.renderer(&fixture)
	defer testing.expect_value(t, release_renderer(h, renderer), .Ok)
	tp: gtext.Painter
	if !testing.expect_value(t, gtext.painter_init(&tp, renderer), .None) {return false}
	defer gtext.painter_destroy(&tp)
	painter: rp.Painter
	if !testing.expect_value(t, rp.painter_init(&painter, renderer, &tp, context.allocator), .None) {return false}
	defer testing.expect_value(t, rp.painter_destroy(&painter), .None)
	capture: rf.Frame
	if !testing.expect_value(t, rf.begin(&capture, &fixture, req.pixels), .Ok) {return false}
	defer rf.release(&capture)
	frame, _, serial, err := encode_capture(h, &painter, capture.cmd, capture.pass, req.logical)
	if !testing.expect_value(t, err, re.Error.None) {return false}
	token, submitted := rp.submit(&painter, frame)
	if !testing.expect_value(t, submitted, .None) {
		_ = rp.abort(&painter, frame)
		_ = finish_capture(h, serial, frame, false)
		return false
	}
	done := rf.finish(&capture, true)
	testing.expect_value(t, rp.complete(&painter, token), .None)
	testing.expect_value(t, finish_capture(h, serial, frame, done == .Ok), .None)
	if !testing.expect_value(t, done, .Ok) {return false}
	bytes, read := rf.take_rgba(&capture.work, context.temp_allocator)
	if !testing.expect_value(t, read, .Ok) {return false}
	// Ready and paused both have a Play glyph and zero cyan across the track.
	sample :: proc(data: []u8, width, x, y: int) -> [3]u8 {
		at := 4*(y*width + x)
		return {data[at], data[at+1], data[at+2]}
	}
	b := req.slot
	y := int(b.y + b.height - 10)
	icon := sample(bytes, req.pixels.x, int(b.x + 10), y)
	testing.expect(t, icon.r > 220 && icon.g > 220 && icon.b > 220)
	for x in int(b.x + 24) ..< int(b.x + b.width) {
		c := sample(bytes, req.pixels.x, x, y)
		if !testing.expect(t, c.g < 120 && c.b < 130, "unexpected progress before any elapsed time") {return false}
	}
	placed, visible := placement(h, req.id)
	if !testing.expect(t, visible == pictured && (pictured || s.visual.stamp == {})) {return false}
	if !pictured {return true}

	picture: rf.Frame
	if !testing.expect_value(t, rf.begin(&picture, &fixture, req.pixels), .Ok) {return false}
	_, opened := gt.open(&picture.work, .Clear)
	if !testing.expect_value(t, opened, .Ok) || !testing.expect_value(t, gt.end(&picture.work), .Ok) {
		rf.release(&picture)
		return false
	}
	key, result, encoded := encode_region(h, placed, renderer, picture.cmd, picture.target)
	if !testing.expect(t, encoded && can_submit(h, key)) {
		rf.release(&picture)
		if result.receipt != {} {_ = report_region(h, key, .Discarded)}
		return false
	}
	done = rf.finish(&picture, true)
	if !picture.submitted {
		rf.release(&picture)
		_ = report_region(h, key, .Discarded)
		return testing.expect_value(t, done, .Ok)
	}
	defer rf.release(&picture)
	testing.expect_value(t, report_region(h, key, .Submitted), .Ok)
	testing.expect_value(t, report_region(h, key, .Completed if done == .Ok else .Failed), .Ok)
	status, published := poll_region(h, key)
	if !testing.expect(t, done == .Ok && status == .Ok && published) {return false}
	bytes, read = rf.take_rgba(&picture.work, context.temp_allocator)
	if !testing.expect_value(t, read, .Ok) {return false}
	region, coverage := content_region(placed.request)
	if !testing.expect_value(t, coverage, d.Axis_Status.Visible) {return false}
	box := region.destination
	for want, i in quads {
		c := sample(bytes, req.pixels.x, int(box.x+box.width*i64(1+2*(i%2))/4), int(box.y+box.height*i64(1+2*(i/2))/4))
		for channel in 0 ..< 3 {testing.expectf(t, abs(int(c[channel])-int(want[channel])) <= 40, "quadrant %d: %v", i, c)}
	}
	marker := sample(bytes, req.pixels.x, int(box.x+box.width/2), int(box.y+box.height/2))
	testing.expectf(t, marker.r >= 50 && marker.r <= 130 && marker.g <= 40 && marker.b <= 80, "new slot zero marker: %v", marker)
	return true
}
