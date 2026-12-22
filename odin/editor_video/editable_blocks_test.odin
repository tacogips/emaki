#+build darwin
#+test
package editor_video

// Video identity and scrubber delivery through the editable panel and its input path.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import d "decisions"
import re "../rich_editor"
import r "../rich"
import re_codec "../rich_codec"
import typography "../typography"
import gpu "../../vendor/gekko/gpu"
import fg "../media_playback/fixture_gen"

@(test)
resident_match_separates_id_source_and_optional_poster :: proc(t: ^testing.T) {
	key := d.Resident_Key{id = 4, src = "a.mov", poster_present = true, poster = ""}
	element :: proc(id: u64, src: string, present: bool, poster: string) -> r.Rich_Element {
		return {id = id, media = r.Video{src = src, poster = {present = present, value = poster}}}
	}
	testing.expect(t, matches(key, element(4, "a.mov", true, "")))
	testing.expect(t, !matches(key, element(5, "a.mov", true, "")))
	testing.expect(t, !matches(key, element(4, "b.mov", true, "")))
	testing.expect(t, !matches(key, element(4, "a.mov", false, "")))
	testing.expect(t, !matches(key, element(4, "a.mov", true, "p.png")))
	testing.expect(t, !matches(key, {id = 4, media = r.Custom{kind = "a.mov"}}))
}

@(private = "file")
editable_panel :: proc(t: ^testing.T, p: ^re.Panel, width: f64) -> (re.Style, re.Viewport, bool) {
	font, status := typography.named_font("Helvetica")
	if !testing.expect_value(t, status, typography.Status.Ok) {return {}, {}, false}
	style := re.Style{font = {size = 16, weight = 400, line_height = 20, family = font}, font_key = 1, wrap = true}
	vp := re.Viewport{bounds = {10, 20, width, 440}, clip = {10, 20, width, 440}, focused = true,
		metrics = {width = 640, height = 480, pixel_w = 640, pixel_h = 480, scale = 1, revision = 1}}
	if !testing.expect_value(t, re.init(p, "", nil, style), re.Error.None) {return {}, {}, false}
	return style, vp, testing.expect_value(t, re.configure(p, vp, style).err, re.Error.None)
}

@(private = "file")
close_video :: proc(t: ^testing.T, h: ^Host) {
	for i := 0; i < 2000; i += 1 {
		if close(h) != .Busy {break}
		time.sleep(time.Millisecond)
	}
	testing.expect(t, h.self == nil)
}

@(test)
editable_videos_keep_identity_per_element_until_reload :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: re.Panel
	_, _, ok := editable_panel(t, &p, 300)
	if !ok {return}
	defer testing.expect_value(t, re.destroy(&p), re.Error.None)
	b: re.Blocks
	if !testing.expect_value(t, re.attach_blocks(&p, &b, {}), re.Error.None) {return}
	defer testing.expect_value(t, re.close_blocks(&p), re.Error.None)
	h: Host
	if !testing.expect_value(t, attach(&h, &p, runtime.heap_allocator()), re.Error.None) {return}
	defer close_video(t, &h)
	for i in 0 ..< 2 {
		if i > 0 {re.dispatch(&p, {kind = .Insert, text = "\n"})}
		// The host admits only absolute local paths. A missing file still gets a resident.
		testing.expect(t, re.dispatch(&p, {kind = .Insert_Element, media = r.Video{src = "/emaki-fixture/absent.mov"}}).changed)
	}
	if !testing.expect_value(t, re.layout(&p), re.Error.None) {return}
	if !testing.expect_value(t, re.scroll_to_offset(&p, 0), re.Error.None) {return}
	if !testing.expect_value(t, re.layout(&p), re.Error.None) {return}
	elements := re.state(&p).content.elements
	if !testing.expect_value(t, len(elements), 2) {return}
	ids := [2]u64{elements[0].id, elements[1].id}
	first, first_ok := binding(&h, ids[0])
	second, second_ok := binding(&h, ids[1])
	if !testing.expect(t, first_ok && second_ok) {return}
	testing.expect(t, first.incarnation != second.incarnation && first.slot != second.slot)

	dst: re_codec.Encoded
	if !testing.expect_value(t, re.save_document(&p, &dst), re.Error.None) {return}
	defer re_codec.encoded_destroy(&dst)
	testing.expect(t, re.load_document(&p, "{") != .None)
	testing.expect_value(t, re.layout(&p), re.Error.None)
	kept, kept_ok := binding(&h, ids[0])
	testing.expect(t, kept_ok && kept.incarnation == first.incarnation)

	testing.expect_value(t, re.load_document(&p, string(dst.bytes)), re.Error.None)
	testing.expect_value(t, retry(&h, first), re.Error.Stale)
	for i := 0; i < 2000 && (h.residents[0].key.state == .Draining || h.residents[1].key.state == .Draining); i += 1 {
		testing.expect_value(t, service(&h), re.Error.None)
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, re.layout(&p), re.Error.None)
	testing.expect_value(t, service(&h), re.Error.None)
	testing.expect_value(t, re.layout(&p), re.Error.None)
	fresh, fresh_ok := binding(&h, ids[0])
	testing.expect(t, fresh_ok && fresh.incarnation != first.incarnation && fresh.incarnation != second.incarnation)
}

@(test)
editable_video_removal_and_redo_require_a_fresh_binding :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: re.Panel
	_, _, ok := editable_panel(t, &p, 300)
	if !ok {return}
	defer testing.expect_value(t, re.destroy(&p), re.Error.None)
	h: Host
	if !testing.expect_value(t, attach(&h, &p, runtime.heap_allocator()), re.Error.None) {return}
	defer close_video(t, &h)
	testing.expect(t, re.dispatch(&p, {kind = .Insert_Element, media = r.Video{src = "/emaki-fixture/absent.mov"}}).changed)
	if !testing.expect_value(t, re.layout(&p), re.Error.None) {return}
	id := re.state(&p).content.elements[0].id
	held, bound := binding(&h, id)
	if !testing.expect(t, bound) {return}

	// Removal and redo with no layout between them. The same id comes back.
	testing.expect(t, re.dispatch(&p, {kind = .Key, key = "z", mods = {.Command}}).changed)
	_, survived := binding(&h, id)
	testing.expect(t, !survived && !current(&h, held))
	testing.expect(t, re.dispatch(&p, {kind = .Key, key = "z", mods = {.Command, .Shift}}).changed)
	testing.expect(t, !current(&h, held))
	testing.expect_value(t, retry(&h, held), re.Error.Stale)
	if !testing.expect_value(t, len(re.state(&p).content.elements), 1) {return}
	testing.expect_value(t, re.state(&p).content.elements[0].id, id)

	if !testing.expect_value(t, re.layout(&p), re.Error.None) {return}
	fresh, fresh_ok := binding(&h, id)
	testing.expect(t, fresh_ok && fresh.incarnation != held.incarnation)
	testing.expect(t, !current(&h, held))
}

@(test)
editable_scrubber_seeks_quarter_of_four_seconds :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	exe, err := os.get_executable_path(context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	path := fmt.tprintf("%s.%d.quarter.mov", exe, os.get_pid())
	defer _ = os.remove(path)
	frames: [40]fg.Frame_Spec
	for &frame, i in frames {
		frame.pts_value = 100 * i64(i)
		frame.marker = {u8(i * 5), 90, 200}
		frame.quad = {{210, 20, 30}, {20, 210, 30}, {20, 30, 210}, {215, 215, 30}}
	}
	written, why := fg.write_clip(path, {w = 100, h = 60, timescale = 1000, frames = frames[:], end_value = 4000})
	if !testing.expectf(t, written, "fixture %s", why) {return}

	p: re.Panel
	style, vp, ok := editable_panel(t, &p, 124)
	if !ok {return}
	defer testing.expect_value(t, re.destroy(&p), re.Error.None)
	h: Host
	if !testing.expect_value(t, attach(&h, &p, runtime.heap_allocator()), re.Error.None) {return}
	defer close_video(t, &h)
	testing.expect(t, re.dispatch(&p, {kind = .Insert_Element, media = r.Video{src = path}}).changed)
	if !testing.expect_value(t, re.layout(&p), re.Error.None) {return}
	found, bound := binding(&h, re.state(&p).content.elements[0].id)
	if !testing.expect(t, bound) {return}
	s := &h.residents[found.slot]
	for i := 0; i < 3000 && s.visual.state != .Ready; i += 1 {
		testing.expect_value(t, service(&h), re.Error.None)
		time.sleep(2 * time.Millisecond)
	}
	if !testing.expect_value(t, s.visual.state, r.Playback_State.Ready) {return}
	if !testing.expect_value(t, re.layout(&p), re.Error.None) {return}
	box := s.request.slot
	testing.expect_value(t, box.width, 124)
	history := re.state(&p).history

	miss := re.dispatch(&p, {kind = .Down, x = box.x + 49, y = box.y + box.height - 10, mods = {.Shift}})
	testing.expect(t, miss.handled && s.visual.position == 0)
	re.dispatch(&p, {kind = .Up})
	if !testing.expect_value(t, re.layout(&p), re.Error.None) {return}

	hit := re.dispatch(&p, {kind = .Down, x = box.x + 49, y = box.y + box.height - 10})
	testing.expect(t, hit.handled && !hit.changed && !re.state(&p).dragging)
	for i := 0; i < 3000 && needs_turn(&h); i += 1 {
		testing.expect_value(t, service(&h), re.Error.None)
		time.sleep(2 * time.Millisecond)
	}
	if testing.expect(t, s.visual.rate > 0) {
		testing.expect_value(t, s.visual.position * 1000 / u64(s.visual.rate), 1000)
	}
	testing.expect(t, re.state(&p).history == history)

	// A clip leaving 5 points of the 20 point strip still seeks. One leaving none does not.
	re.dispatch(&p, {kind = .Up})
	position :: proc(s: ^Resident) -> u64 {
		return s.visual.position * 1000 / u64(s.visual.rate) if s.visual.rate > 0 else 0
	}
	press_clipped :: proc(t: ^testing.T, p: ^re.Panel, h: ^Host, style: re.Style, vp: re.Viewport, box: gpu.Rect, bottom, x: f64) {
		clipped := vp
		clipped.clip.height = bottom - clipped.clip.y
		testing.expect_value(t, re.configure(p, clipped, style).err, re.Error.None)
		testing.expect_value(t, re.layout(p), re.Error.None)
		re.dispatch(p, {kind = .Down, x = x, y = box.y + box.height - 10})
		re.dispatch(p, {kind = .Up})
		for i := 0; i < 3000 && needs_turn(h); i += 1 {
			testing.expect_value(t, service(h), re.Error.None)
			time.sleep(2 * time.Millisecond)
		}
	}
	press_clipped(t, &p, &h, style, vp, box, box.y + box.height - 5, box.x + 74)
	testing.expect_value(t, s.request.slot, box)
	testing.expect_value(t, position(s), 2000)
	press_clipped(t, &p, &h, style, vp, box, box.y + box.height - 10, box.x + 99)
	testing.expect_value(t, position(s), 2000)
}
