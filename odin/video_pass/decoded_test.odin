#+build darwin
#+test
package video_pass

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"
import rf "../../tests/render_frame"
import rl "../rich_layout"
import rp "../rich_paint"
import vs "../video_source"
import mp "../media_playback"
import av "../media_playback/avfoundation"
import fg "../media_playback/fixture_gen"
import "../rich"

Decoded_Host :: struct {
	path: string,
	ids: [2]u64,
	bridges: [2]vs.Bridge,
	sessions: [2]mp.Session,
	stamps: [2]mp.Display_Stamp,
	fail: bool,
}

decoded_resolve :: proc(user: rawptr, req: rp.Media_Request, ordinal: int) -> (Placement, bool) {
	h := (^Decoded_Host)(user)
	if ordinal < 0 || ordinal > 1 || h.ids[ordinal] != req.id {return {}, false}
	return {video=true, selected=true, decoded=true, slot=1-ordinal, incarnation=1, layout=3, damage=7,
	        request=req, bridge=&h.bridges[ordinal], stamp=h.stamps[ordinal], source=h.path}, true
}

decoded_paint :: proc(user: rawptr, enc: ^gpu.Encoder, stage: Stage, req: rp.Media_Request, p: Placement) -> bool {
	h := (^Decoded_Host)(user)
	return !(h.fail && stage == .Controls && req.id == h.ids[0])
}

pump_video :: proc(s: ^mp.Session) -> bool {
	for _ in 0 ..< 10000 {
		_ = mp.pump(s)
		if mp.snapshot(s).phase == .Idle {return true}
		time.sleep(time.Millisecond)
	}
	return false
}

stop_video :: proc(t: ^testing.T, s: ^mp.Session) {
	mp.dispose(s)
	for _ in 0 ..< 10000 {
		if mp.join_destroy(s).kind == .OK {return}
		time.sleep(time.Millisecond)
	}
	testing.expect(t, false)
}

@(test)
decoded_opposite_slots_and_late_failure :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	root, err := os.get_working_directory(context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	h := Decoded_Host{path=fmt.tprintf("%s/.raven/decoded-%d.mov", root, os.get_pid())}
	quadrants := [4][3]u8{{230,30,30},{30,200,30},{30,30,230},{230,230,30}}
	frames: [4]fg.Frame_Spec
	for &frame, i in frames {frame = {pts_value=i64(i)*100, quad=quadrants, marker={30,230,230}}}
	ok, why := fg.write_clip(h.path, {w=64, h=64, timescale=1000, frames=frames[:], end_value=400})
	if !testing.expectf(t, ok, "%s", why) {return}
	defer testing.expect(t, os.remove(h.path) == nil)
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), .Ok) {return}
	defer testing.expect_value(t, gt.destroy(&fixture), .Ok)
	r := gt.renderer(&fixture)
	tp: text.Painter
	if !testing.expect_value(t, text.painter_init(&tp, r), .None) {return}
	defer text.painter_destroy(&tp)
	p: rp.Painter
	if !testing.expect_value(t, rp.painter_init(&p, r, &tp, context.allocator, rp.DEFAULT_LIMITS), .None) {return}
	defer testing.expect_value(t, rp.painter_destroy(&p), .None)
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	if !testing.expect_value(t, rich.buffer_init(&buf, "clip"), .None) {return}
	defer rich.buffer_destroy(&buf)
	for &id in h.ids {
		element, e := rich.append_element(&store, &buf, .Block, rich.Video{src=h.path}, rich.clamp_metrics(320,200,200))
		if !testing.expect_value(t, e, .None) {return}
		id = element
	}
	initialized, bound := 0, 0
	defer {
		for i in 0 ..< bound {testing.expect_value(t, vs.destroy(&h.bridges[i]), .Ok)}
		for i in 0 ..< initialized {stop_video(t, &h.sessions[i])}
	}
	for &s, i in h.sessions {
		src := av.source_with_mode(.Prefer_Native if i == 0 else .Software)
		if !testing.expect_value(t, mp.session_init(&s, src, {}, context.allocator), .None) {return}
		initialized += 1
		if !testing.expect_value(t, mp.bind(&s, &store, h.ids[i]), .None) || !pump_video(&s) {testing.expect(t,false); return}
		if !testing.expect_value(t, mp.seek_ms(&s, 0).kind, .OK) || !pump_video(&s) {testing.expect(t,false); return}
		frame, read := mp.acquire_frame(&s)
		if !testing.expect_value(t, read.kind, .OK) {return}
		h.stamps[i] = frame.stamp
		mp.release_frame(&frame)
		if !testing.expect_value(t, vs.init(&h.bridges[i], &s, r, 1, context.allocator), .Ok) {return}
		bound += 1
	}
	c: Composer
	testing.expect_value(t, init(&c, &p, r, &h, 1), .Ok)
	defer testing.expect_value(t, close(&c), .Ok)
	hooks := Hooks{user=&h, resolve=decoded_resolve, paint=decoded_paint}
	auth := Authority{1, 3, 7, &h, &h, test_current, decoded_resolve}
	slots := []rl.Media{{h.ids[0], {0, 0, 64, 84}}, {h.ids[1], {64, 0, 64, 84}}}
	view := rl.View{inputs={viewport={0, 0, 128, 84}}, media=slots, raw_media=slots}
	params := rp.Panel_Params{bounds={0, 0, 128, 84}, clip={0, 0, 128, 84}, media=rp.routing_provider()}
	// Retain the first decoded readback as a pixel oracle for a translated
	// replay of the exact same pair of displays, before seeking.
	reference: []u8
	for trial in 0 ..< 3 {
		if trial == 2 {
			view.raw_media = []rl.Media{{h.ids[0], {-24,0,64,84}}, slots[1]}
			view.media = []rl.Media{{h.ids[0], {0,0,40,84}}, slots[1]}
		}
		h.fail = trial == 0
		tr: rf.Frame
		if !testing.expect_value(t, rf.begin(&tr, &fixture, {128, 84}), .Ok) {return}
		defer if tr.cmd != nil {rf.release(&tr)}
		f, fe := rp.begin_frame(&p, tr.cmd, tr.pass, tr.target, {128, 84}, true)
		if !testing.expect_value(t, fe, .None) {return}
		panel, pe := rp.prepare_panel(&p, f, view, &params)
		if !testing.expect_value(t, pe, .None) {return}
		target := rp.Scope_Target{command=tr.cmd, pass=tr.pass, renderer=r, target=tr.target, logical={128, 84},
		                          pixels=tr.size, parent={8, 0, 120, 84}, clear=true, color={0, 0, 0, 1}}
		result := encode_prepared(&c, &h, panel, target, 3, 7, hooks)
		if !testing.expect(t, result.accepted) {rp.abort(&p, f); return}
		key, cookie := result.key, result.command
		testing.expect_value(t, result.results[0].receipt.route, .Native_Direct)
		testing.expect_value(t, result.results[1].receipt.route, .Software_Copy)
		testing.expect_value(t, result.results[0].phase, .Bound)
		if h.fail || result.status != .Ok {
			testing.expect(t, h.fail)
			testing.expect_value(t, result.stage, .Controls)
			testing.expectf(t, result.results[1].phase == .Vacant && h.bridges[1].used == 0,
			                "failure_before_second unused ticket remained live")
			testing.expect_value(t, vs.destroy(&h.bridges[0]), .Busy)
			rf.release(&tr)
			testing.expect(t, report_discard(&c, key, cookie).retired)
			continue
		}
		testing.expect_value(t, result.results[1].phase, .Bound)
		testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), .Ok)
		testing.expect_value(t, authorize_commit(&c, key, tr.cmd, tr.target, auth), .Ok)
		testing.expect_value(t, gt.commit(&tr.work), .Ok)
		tr.submitted = true
		testing.expect_value(t, report_submission(&c, key, cookie), .Ok)
		testing.expect_value(t, gt.wait(&tr.work), .Ok)
		if trial == 2 {
			// Release both tickets before the owner reports terminal success.
			// A seek can invalidate a previously publishable poll.
			polled := drain(&c, key, cookie, auth)
			testing.expect_value(t, polled.status, .Pending)
			testing.expect(t, !polled.publish && !polled.retired)
			for result in polled.results {testing.expect_value(t, result.phase, .Vacant)}
			testing.expect_value(t, mp.seek_ms(&h.sessions[1], 0).kind, .OK)
		}
		done := report_terminal(&c, key, cookie, true, auth)
		testing.expect(t, done.retired && done.publish == (trial != 2))
		if trial == 2 {testing.expect_value(t, done.status, .Stale)}
		bytes, st := gt.take_bgra(&tr.work, context.temp_allocator)
		if !testing.expect_value(t, st, .Ok) {return}
		if trial == 1 {reference = bytes}
		bad, shifted := 0, 0
		for y in 0 ..< 84 {
			for x in 0 ..< 128 {
				base := (128*y+x)*4
				if trial == 2 && x >= 8 && x < 40 && y < 64 {
					for ch in 0 ..< 4 {
						if bytes[base+ch] != reference[base+24*4+ch] {shifted += 1}
					}
				} else if x < 8 || x >= 120 || y >= 64 || (trial == 2 && x >= 40 && x < 64) {
					if bytes[base] != 0 || bytes[base+1] != 0 || bytes[base+2] != 0 {bad += 1}
				} else if (x%64 == 16 || x%64 == 48) && (y == 16 || y == 48) {
					rgb := quadrants[2*(y/32)+(x%64)/32]
					for ch in 0 ..< 3 {
						if abs(int(bytes[base+ch])-int(rgb[2-ch])) > 48 {bad += 1}
					}
				}
			}
		}
		testing.expectf(t, shifted == 0, "negative_origin_uv mismatched bytes %d", shifted)
		testing.expect_value(t, bad, 0)
	}
}
