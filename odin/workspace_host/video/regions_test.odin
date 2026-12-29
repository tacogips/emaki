#+build darwin
#+test
package workspace_video

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import ev "../../editor_video"
import fg "../../media_playback/fixture_gen"
import re "../../rich_editor"
import rich "../../rich"
import typography "../../typography"
import gt "../../../vendor/gekko/gputest"
import rf "../../../vendor/gekko/gputest/frame"
import gtext "../../../vendor/gekko/text"

@(test)
two_movies_one_command :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), .Ok) {return}
	defer testing.expect_value(t, gt.destroy(&fixture), .Ok)
	renderer := gt.renderer(&fixture)
	tp: gtext.Painter
	if !testing.expect_value(t, gtext.painter_init(&tp, renderer), .None) {return}
	defer gtext.painter_destroy(&tp)

	exe, exe_error := os.get_executable_path(context.temp_allocator)
	if !testing.expect(t, exe_error == nil) {return}
	colours := [2][3]u8{{215, 30, 25}, {25, 205, 35}}
	paths: [2]string
	defer for path in paths {if path != "" {_ = os.remove(path)}}
	for colour, i in colours {
		paths[i] = fmt.tprintf("%s.%d.batch-%d.mov", exe, os.get_pid(), i)
		frames := [2]fg.Frame_Spec{
			{pts_value = 0, quad = {colour, colour, colour, colour}, marker = colour},
			{pts_value = 100, quad = {colour, colour, colour, colour}, marker = colour},
		}
		ok, reason := fg.write_clip(paths[i], {w = 100, h = 60, timescale = 1000, frames = frames[:], end_value = 200})
		if !testing.expectf(t, ok, "fixture %s", reason) {return}
	}

	p: re.Panel
	font, font_status := typography.named_font("Helvetica")
	if !testing.expect_value(t, font_status, typography.Status.Ok) {return}
	style := re.Style{font = {size = 16, weight = 400, line_height = 20, family = font}, font_key = 1}
	if !testing.expect_value(t, re.init(&p, "", nil, style), re.Error.None) {return}
	defer testing.expect_value(t, re.destroy(&p), re.Error.None)
	vp := re.Viewport{bounds = {20, 20, 600, 600}, clip = {20, 20, 600, 600}, focused = true,
		metrics = {width = 640, height = 640, pixel_w = 640, pixel_h = 640, scale = 1, revision = 1}}
	if !testing.expect_value(t, re.configure(&p, vp, style).err, re.Error.None) {return}
	m: Mount
	if !testing.expect(t, attach(&m, &p, runtime.heap_allocator())) {return}
	defer testing.expect(t, close_wait(&m))
	for path in paths {
		if !testing.expect(t, re.dispatch(&p, {kind = .Insert_Element, media = rich.Video{src = path}}).changed) {return}
	}
	if !testing.expect_value(t, re.layout(&p), re.Error.None) {return}
	if !batch_wait_idle(t, &m) {return}
	ids: [2]u64
	elements := re.state(&p).content.elements
	if !testing.expect_value(t, len(elements), len(ids)) {return}
	for el, i in elements {ids[i] = el.id}
	for id in ids {
		m.element = id
		box, ok := control_slot(&m)
		if !testing.expect(t, ok) {return}
		hit := re.dispatch(&p, {kind = .Down, x = box.x + 24, y = box.y + box.height - 10})
		if !testing.expect(t, hit.handled && hit.redraw) {return}
	}
	if !batch_wait_idle(t, &m) {return}
	if !testing.expect(t, gate(&m, true, true, renderer, &tp, {})) {return}
	if !batch_wait_idle(t, &m) {return}
	if !testing.expect(t, !gate(&m, true, true, renderer, &tp, {})) {return}
	testing.expect_value(t, m.counts.captures, 1)

	storage: [ev.MAX_MOVIES]Area
	visible := areas(&m, &storage)
	if !testing.expect_value(t, len(visible), 2) {return}
	if !batch_frame(t, &m, &fixture, ids[:], visible, colours, 1) {return}
	if !testing.expect(t, m.counts.published == 2, "both movies must publish") {return}

	// Exclude the covered first area from the command.
	if !batch_frame(t, &m, &fixture, ids[1:], visible, colours, 2) {return}
	testing.expect_value(t, m.counts.published, 3)
	testing.expect_value(t, m.counts.captures, 1)

	frame: rf.Frame
	if !testing.expect_value(t, rf.begin(&frame, &fixture, {640, 640}), .Ok) {return}
	_, opened := gt.open(&frame.work, .Clear)
	if !testing.expect(t, opened == .Ok && gt.end(&frame.work) == .Ok) {rf.release(&frame); return}
	m.refuse_receipt = true
	abandon := append_regions(&m, renderer, frame.cmd, frame.target, ids[:], 0, 3)
	rf.release(&frame)
	retire(&m, 0, 3, false, false)
	testing.expect(t, abandon, "a refused first receipt must abandon the whole batch")
	testing.expect_value(t, m.counts.abandoned, 1)
	testing.expect_value(t, m.counts.discarded, 2)
	testing.expect(t, idle(&m))
}

@(private)
batch_wait_idle :: proc(t: ^testing.T, m: ^Mount, loc := #caller_location) -> bool {
	start := time.tick_now()
	for time.tick_since(start) < 10*time.Second {
		_ = service(m)
		if idle(m) && !working(m) {return true}
		time.sleep(time.Millisecond)
	}
	return testing.expectf(t, false, "video service did not settle (working=%v, decisions=%v, counts=%v)",
	                       working(m), m.decisions, m.counts, loc = loc)
}

@(private)
batch_frame :: proc(t: ^testing.T, m: ^Mount, fixture: ^gt.Fixture, show: []u64, visible: []Area,
                    colours: [2][3]u8, serial: u64) -> bool {
	frame: rf.Frame
	if !testing.expect_value(t, rf.begin(&frame, fixture, {640, 640}), .Ok) {return false}
	_, opened := gt.open(&frame.work, .Clear, {0, 0, 0, 1})
	if !testing.expect(t, opened == .Ok && gt.end(&frame.work) == .Ok) {rf.release(&frame); return false}
	if !testing.expect(t, !append_regions(m, gt.renderer(fixture), frame.cmd, frame.target, show, 0, serial)) {
		rf.release(&frame)
		retire(m, 0, serial, false, false)
		return false
	}
	done := rf.finish(&frame, true)
	if !frame.submitted {
		rf.release(&frame)
		retire(m, 0, serial, false, false)
		return testing.expect_value(t, done, .Ok)
	}
	defer rf.release(&frame)
	retire(m, 0, serial, true, done == .Ok)
	if !testing.expect(t, done == .Ok && idle(m)) {return false}
	bytes, read := rf.take_rgba(&frame.work, context.temp_allocator)
	if !testing.expect_value(t, read, .Ok) {return false}
	for area, i in visible {
		box := area.box
		at := 4*(int((box.top + box.bottom)/2)*640 + int((box.left + box.right)/2))
		want := colours[i] if len(show) == 2 || area.id == show[0] else [3]u8{}
		for channel in 0 ..< 3 {
			testing.expectf(t, abs(int(bytes[at + channel]) - int(want[channel])) <= 40,
			                "both movies must publish in their boxes: id %d RGB %v expected %v", area.id, bytes[at:at+3], want)
		}
	}
	return true
}
