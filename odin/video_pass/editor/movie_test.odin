#+build darwin
#+test
package video_pass_editor

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import gt "../../../vendor/gekko/gputest"
import gpu "../../../vendor/gekko/gpu"
import text "../../../vendor/gekko/text"
import pb "../../../vendor/gekko/pixel_buffer"
import rf "../../../tests/render_frame"
import mp "../../media_playback"
import av "../../media_playback/avfoundation"
import fg "../../media_playback/fixture_gen"
import re "../../rich_editor"
import rp "../../rich_paint"
import ty "../../typography"
import "../../rich"
import vp "../"

movie_idle :: proc(m: ^Movie) -> bool {
	for _ in 0 ..< 10000 {
		_ = mp.pump(&m.session)
		if mp.snapshot(&m.session).phase == .Idle {return true}
		time.sleep(time.Millisecond)
	}
	return false
}

movie_paint :: proc(user: rawptr, enc: ^gpu.Encoder, stage: vp.Stage, req: rp.Media_Request, p: vp.Placement) -> bool {
	return enc != nil && p.decoded && req.id == p.request.id && (stage == .Matte || stage == .Controls)
}

@(test)
editor_movie_play_seek_and_retire :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	root, err := os.get_working_directory(context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	path := fmt.tprintf("%s/.raven/editor-movie-%d.mov", root, os.get_pid())
	frames: [4]fg.Frame_Spec
	for &frame, i in frames {
		frame = {pts_value=i64(i)*100, quad={{230,30,30},{30,200,30},{30,30,230},{230,230,30}}, marker={30,230,230}}
	}
	ok, why := fg.write_clip(path, {w=64,h=64,timescale=1000,frames=frames[:],end_value=400})
	if !testing.expectf(t, ok, "%s", why) {return}
	defer testing.expect(t, os.remove(path) == nil)
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), .Ok) {return}
	defer testing.expect_value(t, gt.destroy(&fixture), .Ok)
	r := gt.renderer(&fixture)
	tp: text.Painter
	if !testing.expect_value(t, text.painter_init(&tp, r), .None) {return}
	defer text.painter_destroy(&tp)
	p: rp.Painter
	if !testing.expect_value(t, rp.painter_init(&p, r, &tp, context.allocator), .None) {return}
	defer testing.expect_value(t, rp.painter_destroy(&p), .None)
	font, status := ty.named_font("Helvetica")
	if !testing.expect_value(t, status, .Ok) {return}
	style := re.Style{font={size=16, weight=400, line_height=20, family=font},
	                  font_key=1, wrap=true, cursor=.Bar, foreground={0,0,0,1}, caret={0,0,0,1}}
	panel: re.Panel
	if !testing.expect_value(t, re.init(&panel, "", nil, style), .None) {return}
	defer testing.expect_value(t, re.destroy(&panel), .None)
	view := re.Viewport{bounds={10,20,600,440}, clip={10,20,600,440}, focused=true,
	                    metrics={width=640,height=480,scale=1,pixel_w=640,pixel_h=480,revision=1}}
	if !testing.expect_value(t, re.configure(&panel, view, style).err, .None) {return}
	insert := re.dispatch(&panel, {kind=.Insert_Element, media=rich.Video{src=path}})
	if !testing.expect(t, insert.changed && re.layout(&panel) == .None) {return}
	id := re.state(&panel).content.elements[0].id
	c: vp.Composer
	if !testing.expect_value(t, vp.init(&c, &p, r, &panel, 42), .Ok) {return}
	defer testing.expect_value(t, vp.close(&c), .Ok)
	last: u64
	modes := []av.Output_Mode{.Prefer_Native,.Software}
	for mode in modes {
		m: Movie
		defer {
			for _ in 0 ..< 10000 {
				if movie_close(&m) != .Busy {break}
				time.sleep(time.Millisecond)
			}
			testing.expect(t, m.self == nil)
		}
		before := re.state(&panel)
		g := before.generation
		if !testing.expect_value(t, movie_open(&m, &panel, id, r, mode, context.allocator), .Ok) {return}
		testing.expect(t, m.place.incarnation != last)
		last = m.place.incarnation
		if !testing.expect(t, movie_idle(&m) && mp.play(&m.session).kind == .OK) {return}
		ended := false
		for _ in 0 ..< 10000 {
			_ = mp.pump(&m.session)
			frame, acquired := mp.acquire_frame(&m.session)
			if acquired.kind == .OK {mp.release_frame(&frame)}
			playback, present := rich.playback(&m.store, id)
			if present && playback.state == .Ended {
				ended = playback.last_slot_exact && playback.last_slot == 3
				break
			}
			time.sleep(time.Millisecond)
		}
		if !testing.expect(t, ended) {return}
		if !testing.expect(t, mp.seek_ms(&m.session, 100).kind == .OK && movie_idle(&m)) {return}
		hooks := vp.Hooks{user=&m, resolve=movie_resolve, paint=movie_paint}
		auth := binding(&panel, 42, g, hooks)
		saved: mp.Display_Stamp
		for trial in 0 ..< 3 {
			if trial == 2 {
				if !testing.expect(t, mp.seek_ms(&m.session, 200).kind == .OK && movie_idle(&m)) {return}
				testing.expect(t, !mp.display_current(&m.session, saved))
			}
			tr: rf.Frame
			if !testing.expect_value(t, rf.begin(&tr, &fixture, {640,480}), .Ok) {return}
			defer if tr.cmd != nil {rf.release(&tr)}
			opt := pb.Pass_Options{pixels=tr.size, parent={0,0,640,480}, load=.Clear, clear={0,0,0,1}}
			when pb.COUNTERS {counts := pb.counters()}
			res := encode(&c, &panel, tr.cmd, tr.pass, {640,480}, opt, g, hooks)
			if !testing.expectf(t, res.status == .Ok, "encode %v %v %v", res.status, res.stage, res.painter) {
				rf.release(&tr)
				if res.accepted {_ = vp.report_discard(&c, res.key, res.command)}
				return
			}
			receipt := res.results[0].receipt
			testing.expect_value(t, res.results[0].phase, .Bound)
			testing.expect_value(t, receipt.route, .Native_Direct if mode == .Prefer_Native else .Software_Copy)
			if trial == 0 {saved = receipt.stamp}
			testing.expect(t, (receipt.stamp == saved) == (trial != 2) && mp.display_current(&m.session, receipt.stamp))
			testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), .Ok)
			testing.expect_value(t, vp.authorize_commit(&c, res.key, tr.cmd, tr.target, auth), .Ok)
			testing.expect_value(t, gt.commit(&tr.work), .Ok)
			tr.submitted = true
			testing.expect_value(t, vp.report_submission(&c, res.key, res.command), .Ok)
			if trial == 2 {
				testing.expect_value(t, movie_close(&m), .Busy)
				testing.expect(t, re.dispatch(&panel, {kind=.Key,key="z",mods={.Command}}).changed)
			}
			testing.expect_value(t, gt.wait(&tr.work), .Ok)
			done := vp.report_terminal(&c, res.key, res.command, true, auth)
			testing.expect(t, done.retired && done.publish == (trial != 2))
			when pb.COUNTERS {
				after := pb.counters()
				testing.expect(t, after.encoder_begins == counts.encoder_begins+1 && after.encoder_ends == counts.encoder_ends+1)
				testing.expect(t, after.command_retained == counts.command_retained+1 && after.command_released == counts.command_released+1)
				testing.expect(t, after.draw_requests == counts.draw_requests+1 && after.draw_calls == counts.draw_calls+1)
			}
			pixels, read := gt.take_bgra(&tr.work, context.temp_allocator)
			if !testing.expect_value(t, read, .Ok) {return}
			box := m.place.request.slot
			for rgb, q in frames[0].quad {
				x := int(box.x+box.width*(0.25+0.5*f64(q%2)))
				y := int(box.y+(box.height-20)*(0.25+0.5*f64(q/2)))
				i := 4*(640*y+x)
				for channel, k in rgb {
					testing.expectf(t, abs(int(pixels[i+2-k])-int(channel)) < 60,
					                "quadrant %d expected RGB %v got BGRA %v", q, rgb, pixels[i:i+4])
				}
			}
			if trial == 2 {
				testing.expect_value(t, re.frame_finished(&panel, g, done.publish), .Stale)
				testing.expect(t, re.state(&panel).dirty)
				testing.expect(t, re.dispatch(&panel, {kind=.Key,key="z",mods={.Command,.Shift}}).changed)
				testing.expect_value(t, re.layout(&panel), .None)
				testing.expect_value(t, re.state(&panel).content.elements[0].id, id)
			} else {
				testing.expect_value(t, re.frame_finished(&panel, g, done.publish), .None)
				now := re.state(&panel)
				testing.expect(t, now.history == before.history && now.content.revision == before.content.revision)
				testing.expect(t, now.content.selection == before.content.selection && now.content.marked == before.content.marked)
			}
		}
	}
}
