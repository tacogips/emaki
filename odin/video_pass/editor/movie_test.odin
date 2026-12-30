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
import rf "../../../vendor/gekko/gputest/frame"
import mp "../../media_playback"
import av "../../media_playback/avfoundation"
import fg "../../media_playback/fixture_gen"
import re "../../rich_editor"
import rp "../../rich_paint"
import ty "../../typography"
import "../../rich"
import vp "../"
import vs "../../video_source"

movie_idle :: proc(m: ^Movie) -> bool {
	for _ in 0 ..< 10000 {
		_ = mp.pump(&m.session)
		if mp.snapshot(&m.session).phase == .Idle {return true}
		time.sleep(time.Millisecond)
	}
	return false
}

movie_controls_rect :: proc(slot: gpu.Rect) -> gpu.Rect {
	strip := f64(20) if slot.width >= 48 && slot.height >= 32 else f64(0)
	return {slot.x+10, slot.y+slot.height-strip+8, 12, 4}
}

// Independent reference frame for the pixel oracles: a separate
// software session over the same fixture file (its own store, seek to
// pts_ms), one acquired RGBA frame copied out with the context
// allocator (the caller deletes it). The declared-pattern oracle could
// not absorb lossy-codec ringing past the sharp seams (overshoot past
// the neighbouring quadrant colour); the reference carries the actual
// decoded texels, mirroring decoded_test's oracle.
movie_ref_idle :: proc(s: ^mp.Session) -> bool {
	for _ in 0 ..< 10000 {
		_ = mp.pump(s)
		if mp.snapshot(s).phase == .Idle {return true}
		time.sleep(time.Millisecond)
	}
	return false
}

movie_ref_capture :: proc(path: string, pts_ms: u64) -> (bytes: []u8, stride: int, ok: bool) {
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	if rich.buffer_init(&buf, "ref") != .None {return}
	defer rich.buffer_destroy(&buf)
	ref_id, e := rich.append_element(&store, &buf, .Block, rich.Video{src=path}, rich.clamp_metrics(320, 200, 200))
	if e != .None {return}
	sess: mp.Session
	if mp.session_init(&sess, av.source_with_mode(.Software), {}, context.allocator) != .None {return}
	defer {
		mp.dispose(&sess)
		for _ in 0 ..< 10000 {
			if mp.join_destroy(&sess).kind == .OK {break}
			time.sleep(time.Millisecond)
		}
	}
	if mp.bind(&sess, &store, ref_id) != .None || !movie_ref_idle(&sess) {return}
	if mp.seek_ms(&sess, pts_ms).kind != .OK || !movie_ref_idle(&sess) {return}
	frame, read := mp.acquire_frame(&sess)
	if read.kind != .OK {return}
	defer mp.release_frame(&frame)
	if frame.kind != .RGBA || frame.w != 64 || frame.h != 64 || frame.stride != 64*4 ||
	   len(frame.bytes) != frame.stride*64 {return}
	bytes = make([]u8, len(frame.bytes), context.allocator)
	copy(bytes, frame.bytes)
	return bytes, frame.stride, true
}

// Bilinear sample of the reference frame at source coordinates (sx, sy),
// where texel centres sit at integer+0.5.
movie_ref_sample :: proc(ref: []u8, stride: int, sx, sy: f64) -> [3]f64 {
	u := clamp(sx-0.5, 0, 63)
	v := clamp(sy-0.5, 0, 63)
	x0 := int(u)
	y0 := int(v)
	x1 := min(x0+1, 63)
	y1 := min(y0+1, 63)
	fx, fy := u-f64(x0), v-f64(y0)
	out: [3]f64
	for ch in 0 ..< 3 {
		c00 := f64(ref[y0*stride+x0*4+ch])
		c10 := f64(ref[y0*stride+x1*4+ch])
		c01 := f64(ref[y1*stride+x0*4+ch])
		c11 := f64(ref[y1*stride+x1*4+ch])
		out[ch] = (c00*(1-fx)+c10*fx)*(1-fy) + (c01*(1-fx)+c11*fx)*fy
	}
	return out
}

movie_paint :: proc(user: rawptr, enc: ^gpu.Encoder, stage: vp.Stage, req: rp.Media_Request, p: vp.Placement) -> bool {
	m := (^Movie)(user)
	if enc == nil || m == nil || m.renderer == nil || !p.decoded || req.id != p.request.id {return false}
	rect, color := req.slot, rp.Color{1, 0, 0, 1}
	if stage == .Controls {
		rect, color = movie_controls_rect(req.slot), rp.Color{0, 0, 1, 1}
	} else if stage != .Matte {return false}
	stats: gpu.Encode_Stats
	gpu.emit_quads(m.renderer, enc, req.logical, req.pixels, []gpu.Quad{{rect, req.clip, color}}, &stats)
	return true
}

@(test)
editor_movie_play_seek_and_retire :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	root := test_root()
	if !testing.expect(t, root != "") {return}
	path := fmt.tprintf("%s/editor-movie-%d.mov", root, os.get_pid())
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
	refs: [3][]u8
	ref_strides: [3]int
	defer {
		for r in refs {
			if r != nil {delete(r)}
		}
	}
	for pts, ri in ([3]u64{100, 200, 300}) {
		b, st, got := movie_ref_capture(path, pts)
		if !testing.expectf(t, got, "reference capture at %dms", pts) {return}
		refs[ri], ref_strides[ri] = b, st
	}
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
		hooks := vp.Hooks{user=&m, snapshot=movie_snapshot, resolve=movie_resolve, paint=movie_paint}
		auth := binding(&panel, 42, g, g, hooks)
		saved: mp.Display_Stamp
		for trial in 0 ..< 4 {
			if trial == 2 {
				if !testing.expect(t, mp.seek_ms(&m.session, 200).kind == .OK && movie_idle(&m)) {return}
				testing.expect(t, !mp.display_current(&m.session, saved))
			}
			gen := g
			layout_gen := g
			if trial == 3 {
				// Damage-only advance: the confirmed geometry generation
				// is reused, the newer display issues at damage gen
				// without reconfirming placement geometry. Trial 2's
				// Busy movie_close latched m.closing (close vetoes
				// resolution by design), so the movie is retired and
				// reopened on the redone panel first; the reopen stamps
				// m.place.layout with the post-redo generation
				// (layout_gen), NOT the pre-undo g. The stale pre-undo
				// layout g must then be rejected by movie_resolve, and
				// only (layout_gen, gen) exercises the damage advance.
				for _ in 0 ..< 10000 {
					if movie_close(&m) != .Busy {break}
					time.sleep(time.Millisecond)
				}
				if !testing.expect(t, m.self == nil) {return}
				if !testing.expect_value(t, movie_open(&m, &panel, id, r, mode, context.allocator), .Ok) {return}
				layout_gen = re.state(&panel).generation
				testing.expect_value(t, m.place.layout, layout_gen)
				if !testing.expect(t, movie_idle(&m) && mp.seek_ms(&m.session, 300).kind == .OK && movie_idle(&m)) {return}
				_ = re.dispatch(&panel, {kind=.Invalidate})
				if !testing.expect_value(t, re.layout(&panel), .None) {return}
				gen = re.state(&panel).generation
				if !testing.expect(t, gen > layout_gen) {return}
				// Stale-layout rejection, then the valid damage-only pair.
				_, stale_ok := movie_resolve(&m, m.place.request, 0, g, gen)
				testing.expect(t, !stale_ok)
				resolved, fresh_ok := movie_resolve(&m, m.place.request, 0, layout_gen, gen)
				testing.expect(t, fresh_ok && resolved.layout == layout_gen && resolved.damage == gen)
			}
			trial_auth := auth
			if trial == 3 {trial_auth = binding(&panel, 42, layout_gen, gen, hooks)}
			tr: rf.Frame
			if !testing.expect_value(t, rf.begin(&tr, &fixture, {640,480}), .Ok) {return}
			defer if tr.cmd != nil {rf.release(&tr)}
			opt := pb.Pass_Options{pixels=tr.size, parent={0,0,640,480}, load=.Clear, clear={0,0,0,1}}
			when pb.COUNTERS {counts := pb.counters()}
			// Per-trial snapshot: trial 2 intentionally undoes/redoes and
			// trial 3 invalidates+relayouts, each legitimately advancing
			// history/revision. The invariant under test is that encode +
			// frame_finished themselves mutate none of them.
			pre := re.state(&panel)
			res := encode(&c, &panel, tr.cmd, tr.pass, {640,480}, opt, layout_gen, gen, hooks)
			if !testing.expectf(t, res.status == .Ok, "encode %v %v %v", res.status, res.stage, res.painter) {
				rf.release(&tr)
				if res.accepted {_ = vp.report_discard(&c, res.key, res.command)}
				return
			}
			receipt := res.results[0].receipt
			testing.expect_value(t, res.results[0].phase, .Bound)
			testing.expect_value(t, receipt.route, .Native_Direct if mode == .Prefer_Native else .Software_Copy)
			if trial == 0 {saved = receipt.stamp}
			testing.expect(t, (receipt.stamp == saved) == (trial < 2) && mp.display_current(&m.session, receipt.stamp))
			testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), .Ok)
			testing.expect_value(t, vp.authorize_commit(&c, res.key, tr.cmd, tr.target, trial_auth), .Ok)
			testing.expect_value(t, gt.commit(&tr.work), .Ok)
			tr.submitted = true
			testing.expect_value(t, vp.report_submission(&c, res.key, res.command), .Ok)
			if trial == 2 {
				testing.expect_value(t, movie_close(&m), .Busy)
				testing.expect(t, re.dispatch(&panel, {kind=.Key,key="z",mods={.Command}}).changed)
			}
			testing.expect_value(t, gt.wait(&tr.work), .Ok)
			done := vp.report_terminal(&c, res.key, res.command, true, trial_auth)
			testing.expect(t, done.retired && done.publish == (trial != 2))
			when vs.COUNTERS {testing.expect_value(t, vs.counters().tickets_live, u64(0))}
			when pb.COUNTERS {
				after := pb.counters()
				// A route label alone cannot detect a redundant upload. Each
				// trial imports one 64x64 frame, including the withdrawn edit.
				copies := u64(0) if mode == .Prefer_Native else u64(1)
				wrappers := 1 - copies
				testing.expect_value(t, after.wrapper_made, counts.wrapper_made + wrappers)
				testing.expect_value(t, after.wrapper_released, counts.wrapper_released + wrappers)
				testing.expect_value(t, after.upload_made, counts.upload_made + copies)
				testing.expect_value(t, after.upload_released, counts.upload_released + copies)
				testing.expect_value(t, after.upload_calls, counts.upload_calls + copies)
				testing.expect_value(t, after.upload_bytes, counts.upload_bytes + copies * 64 * 64 * 4)
				testing.expect_value(t, after.base_reads, counts.base_reads + copies)
				testing.expect(t, after.encoder_begins == counts.encoder_begins+1 && after.encoder_ends == counts.encoder_ends+1)
				testing.expect(t, after.command_retained == counts.command_retained+1 && after.command_released == counts.command_released+1)
				testing.expect(t, after.draw_requests == counts.draw_requests+1 && after.draw_calls == counts.draw_calls+1)
			}
			pixels, read := gt.take_bgra(&tr.work, context.temp_allocator)
			if !testing.expect_value(t, read, .Ok) {return}
			// Full-frame oracle: every pixel is classified against the
			// independently decoded reference frame at this trial's seek
			// (bilinear-sampled at pixel centres; tolerance 48, widened
			// to 96 within 2.5 source pixels of a pattern seam where the
			// GPU sampler may differ), the matte, the controls mark, or
			// the clear colour. All non-video layers are exact.
			box := m.place.request.slot
			strip := f64(20) if box.width >= 48 && box.height >= 32 else f64(0)
			content_h := box.height-strip
			mark := movie_controls_rect(box)
			ref_i := 0 if trial < 2 else trial-1
			bad := 0
			printed := 0
			for y in 0 ..< 480 {
				for x in 0 ..< 640 {
					i := 4*(640*y+x)
					in_slot := f64(x) >= box.x && f64(x) < box.x+box.width && f64(y) >= box.y && f64(y) < box.y+box.height
					in_content := in_slot && f64(y) < box.y+content_h
					in_mark := f64(x) >= mark.x && f64(x) < mark.x+mark.width && f64(y) >= mark.y && f64(y) < mark.y+mark.height
					if in_mark {
						if pixels[i] != 255 || pixels[i+1] != 0 || pixels[i+2] != 0 || pixels[i+3] != 255 {bad += 1}
					} else if in_content {
						sx := (f64(x)+0.5-box.x)/box.width*64
						sy := (f64(y)+0.5-box.y)/content_h*64
						edge := min(min(abs(sx-32), abs(sy-32)), min(abs(sx-24), abs(sx-40)))
						edge = min(edge, min(abs(sy-24), abs(sy-40)))
						edge = min(edge, min(min(sx, 64-sx), min(sy, 64-sy)))
						s := movie_ref_sample(refs[ref_i], ref_strides[ref_i], sx, sy)
						want: [3]int
						for ch in 0 ..< 3 {want[ch] = int(s[ch]+0.5)}
						tol := 48 if edge >= 2.5 else 96
						mismatch := pixels[i+3] != 255
						for ch in 0 ..< 3 {
							if abs(int(pixels[i+ch])-want[2-ch]) > tol {mismatch = true; break}
						}
						if mismatch {
							bad += 1
							if printed < 4 {
								printed += 1
								fmt.printf("movie oracle bad px (%d,%d) got BGRA %v want RGB %v tol %d edge %.2f\n", x, y, pixels[i:i+4], want, tol, edge)
							}
						}
					} else if in_slot {
						if pixels[i] != 0 || pixels[i+1] != 0 || pixels[i+2] != 255 || pixels[i+3] != 255 {bad += 1}
					} else {
						if pixels[i] != 0 || pixels[i+1] != 0 || pixels[i+2] != 0 || pixels[i+3] != 255 {bad += 1}
					}
				}
			}
			testing.expectf(t, bad == 0, "trial %d full-frame mismatched pixels %d", trial, bad)
			if trial == 2 {
				testing.expect_value(t, re.frame_finished(&panel, g, done.publish), .Stale)
				testing.expect(t, re.state(&panel).dirty)
				testing.expect(t, re.dispatch(&panel, {kind=.Key,key="z",mods={.Command,.Shift}}).changed)
				testing.expect_value(t, re.layout(&panel), .None)
				testing.expect_value(t, re.state(&panel).content.elements[0].id, id)
			} else {
				testing.expect_value(t, re.frame_finished(&panel, gen, done.publish), .None)
				now := re.state(&panel)
				testing.expect(t, now.history == pre.history && now.content.revision == pre.content.revision)
				testing.expect(t, now.content.selection == pre.content.selection && now.content.marked == pre.content.marked)
			}
		}
	}
}

// The returned path belongs to the test's temporary allocator.
@(private = "file")
test_root :: proc() -> string {
	dir := os.get_env("RAVEN_OUTPUT_DIR", context.temp_allocator)
	if dir == "" {
		system, err := os.temp_directory(context.temp_allocator)
		if err != nil {return ""}
		dir = system
	}
	// Resolve links before handing the fixture to the no-follow file APIs.
	root, err := os.get_absolute_path(dir, context.temp_allocator)
	return "" if err != nil else root
}
