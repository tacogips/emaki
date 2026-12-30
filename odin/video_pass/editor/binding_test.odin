#+build darwin
#+test
package video_pass_editor

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import gpu "../../../vendor/gekko/gpu"
import mp "../../media_playback"
import fg "../../media_playback/fixture_gen"
import "../../rich"
import vp "../"
import re "../../rich_editor"
import rp "../../rich_paint"
import ty "../../typography"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import pb "../../../vendor/gekko/pixel_buffer"
import rf "../../../vendor/gekko/gputest/frame"

@(test)
editor_generation_and_damage :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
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
	                  font_key=1, wrap=true, cursor=.Bar, foreground={0,0,0,1},
	                  caret={0,0,0,1}, composition={0.2,0.2,0.9,1}}
	panel: re.Panel
	if !testing.expect_value(t, re.init(&panel, "日本語と video", nil, style), .None) {return}
	defer testing.expect_value(t, re.destroy(&panel), .None)
	view := re.Viewport{bounds={0,0,160,40}, clip={0,0,160,40},
	                    metrics={width=160,height=40,scale=2,pixel_w=320,pixel_h=80,revision=1}}
	if !testing.expect_value(t, re.configure(&panel, view, style).err, .None) {return}
	if !testing.expect_value(t, re.layout(&panel), .None) {return}
	g := re.state(&panel).generation
	c: vp.Composer
	testing.expect_value(t, vp.init(&c, &p, r, &panel, 42), .Ok)
	defer testing.expect_value(t, vp.close(&c), .Ok)
	glyph_load_exterior(t, &fixture, &p, &panel, &c)
	tr: rf.Frame
	if !testing.expect_value(t, rf.begin(&tr, &fixture, {320,80}), .Ok) {return}
	defer rf.release(&tr)
	opt := pb.Pass_Options{pixels=tr.size, parent={4,0,250,80}, load=.Clear, clear={1,1,1,1}}
	stale := encode(&c, &panel, tr.cmd, tr.pass, {160,40}, opt, g+1, g+1, {})
	testing.expect(t, !stale.accepted && stale.painter == .Stale)
	testing.expect(t, panel.busy == 0)
	res := encode(&c, &panel, tr.cmd, tr.pass, {160,40}, opt, g, g, {})
	if !testing.expect_value(t, res.status, .Ok) {return}
	testing.expect(t, panel.busy == 0 && res.damage == g && re.state(&panel).dirty)
	auth := binding(&panel, 42, g, g, {})
	testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), .Ok)
	testing.expect_value(t, vp.authorize_commit(&c, res.key, tr.cmd, tr.target, auth), .Ok)
	testing.expect_value(t, rf.finish(&tr), .Ok)
	done := vp.report_terminal(&c, res.key, res.command, true, auth)
	testing.expect(t, done.publish && done.retired)
	testing.expect_value(t, re.frame_finished(&panel, done.damage, done.publish), .None)
	testing.expect(t, !re.state(&panel).dirty)
	bytes, read := gt.take_bgra(&tr.work, context.temp_allocator)
	if !testing.expect_value(t, read, .Ok) {return}
	inside, outside := 0, 0
	for i := 0; i < len(bytes); i += 4 {
		if bytes[i] == 255 {continue}
		x := i/4 % 320
		if x >= 4 && x < 250 {inside += 1} else {outside += 1}
	}
	testing.expect(t, inside > 0 && outside == 0)

	// Damage-only advance: layout stays at the confirmed generation g
	// while damage moves to g2; geometry is reused without reconfirmation.
	_ = re.dispatch(&panel, {kind=.Invalidate})
	if !testing.expect_value(t, re.layout(&panel), .None) {return}
	g2 := re.state(&panel).generation
	testing.expect(t, g2 > g)
	tr2: rf.Frame
	if !testing.expect_value(t, rf.begin(&tr2, &fixture, {320,80}), .Ok) {return}
	defer rf.release(&tr2)
	stale2 := encode(&c, &panel, tr2.cmd, tr2.pass, {160,40}, opt, g2, g, {})
	testing.expect(t, !stale2.accepted && stale2.painter == .Stale)
	testing.expect(t, panel.busy == 0)
	counts_before: pb.Counters
	_ = counts_before
	when pb.COUNTERS {counts_before = pb.counters()}
	res2 := encode(&c, &panel, tr2.cmd, tr2.pass, {160,40}, opt, g, g2, {})
	if !testing.expect_value(t, res2.status, .Ok) {return}
	testing.expect(t, res2.damage == g2 && panel.busy == 0)
	when pb.COUNTERS {
		after2 := pb.counters()
		testing.expect(t, after2.encoder_begins == counts_before.encoder_begins+1 && after2.encoder_ends == counts_before.encoder_ends+1)
	}
	auth2 := binding(&panel, 42, g, g2, {})
	testing.expect_value(t, gt.stage_bgra(&tr2.work, tr2.size), .Ok)
	testing.expect_value(t, vp.authorize_commit(&c, res2.key, tr2.cmd, tr2.target, auth2), .Ok)
	testing.expect_value(t, rf.finish(&tr2), .Ok)
	done2 := vp.report_terminal(&c, res2.key, res2.command, true, auth2)
	testing.expect(t, done2.publish && done2.retired && done2.damage == g2)
	testing.expect_value(t, re.frame_finished(&panel, done2.damage, done2.publish), .None)
	// A stale-damage authority cannot publish a newer generation frame:
	// freshness is damage, never layout (covered by trial 4 in
	// composer_test and the movie damage trial).
}

// Use an ordinary rich_paint frame as the glyph oracle. The composited frame
// must preserve the exact sentinel bytes outside the clipped load operation.
glyph_load_exterior :: proc(t: ^testing.T, fixture: ^gt.Fixture, p: ^rp.Painter, panel: ^re.Panel, c: ^vp.Composer) {
	g := re.state(panel).generation
	size := [2]int{320,80}
	parent := [4]int{24, 6, 112, 31}
	images: [2][]u8
	for trial in 0 ..< 2 {
		color: gt.Color
		if !testing.expect_value(t, gt.make_color(fixture, &color, size, .Shared), .Ok) {return}
		defer testing.expect_value(t, gt.release_color(&color), .Ok)
		if !testing.expect_value(t, gt.clear_sync(fixture, &color, size, {1,0,1,1}), .Ok) {return}
		k: gt.Command
		if !testing.expect_value(t, gt.begin(fixture, &k, &color, size), .Ok) {return}
		pass, st := gt.pass(&k, .Load)
		if !testing.expect_value(t, st, .Ok) {return}
		cmd, target := gt.handle(&k), gt.target(&color)
		if trial == 0 {
			frame, e := rp.begin_frame(p, cmd, pass, target, {160,40})
			if !testing.expect_value(t, e, .None) {return}
			handle, err := re.prepare(panel, p, frame, {})
			if !testing.expect_value(t, err, .None) {return}
			enc, opened := gt.open(&k, .Load)
			if !testing.expect_value(t, opened, .Ok) {return}
			testing.expect_value(t, rp.encode_panel(p, handle, enc), .None)
			testing.expect_value(t, gt.end(&k), .Ok)
			testing.expect_value(t, gt.stage_bgra(&k, size), .Ok)
			testing.expect_value(t, gt.commit(&k), .Ok)
			token, transferred := rp.submit(p, frame)
			testing.expect_value(t, transferred, .None)
			testing.expect_value(t, gt.wait(&k), .Ok)
			testing.expect_value(t, rp.complete(p, token), .None)
		} else {
			opt := pb.Pass_Options{pixels=size, parent={parent[0],parent[1],parent[2],parent[3]}, load=.Load}
			res := encode(c, panel, cmd, pass, {160,40}, opt, g, g, {})
			if !testing.expect_value(t, res.status, .Ok) {return}
			auth := binding(panel, 42, g, g, {})
			testing.expect_value(t, gt.stage_bgra(&k, size), .Ok)
			testing.expect_value(t, vp.authorize_commit(c, res.key, cmd, target, auth), .Ok)
			testing.expect_value(t, gt.commit(&k), .Ok)
			testing.expect_value(t, vp.report_submission(c, res.key, res.command), .Ok)
			testing.expect_value(t, gt.wait(&k), .Ok)
			done := vp.report_terminal(c, res.key, res.command, true, auth)
			testing.expect(t, done.publish && done.retired)
		}
		bytes, read := gt.take_bgra(&k, context.temp_allocator)
		testing.expect_value(t, gt.close(&k), .Ok)
		if !testing.expect_value(t, read, .Ok) || !testing.expect_value(t, len(bytes), 320*80*4) {return}
		images[trial] = bytes
	}
	sentinel := [4]u8{255,0,255,255}
	inside, outside, mismatches := 0, 0, 0
	for byte, i in images[0] {
		x, y := (i/4)%320, i/(4*320)
		visible := x >= parent[0] && y >= parent[1] && x < parent[2] && y < parent[3]
		want := byte if visible else sentinel[i%4]
		if images[1][i] != want {mismatches += 1}
		if byte != sentinel[i%4] {
			if visible {inside += 1} else {outside += 1}
		}
	}
	testing.expect(t, inside > 0 && outside > 0)
	testing.expectf(t, mismatches == 0, "glyph_load_exterior mismatched bytes %d", mismatches)
}

// Combined_Host wraps Movie in its first field so the stock
// movie_snapshot/movie_resolve procs can cast the shared Hooks.user.
Combined_Host :: struct {
	m: Movie,
	renderer: ^gpu.Renderer,
	video_id: u64,
	order: [8]u64,
	stages: [8]vp.Stage,
	count: int,
}

combined_quad :: proc(h: ^Combined_Host, enc: ^gpu.Encoder, req: rp.Media_Request, rect: gpu.Rect, color: rp.Color) {
	stats: gpu.Encode_Stats
	gpu.emit_quads(h.renderer, enc, req.logical, req.pixels, []gpu.Quad{{rect, req.clip, color}}, &stats)
}

combined_paint :: proc(user: rawptr, enc: ^gpu.Encoder, stage: vp.Stage, req: rp.Media_Request, p: vp.Placement) -> bool {
	h := (^Combined_Host)(user)
	if h == nil || enc == nil || h.count >= len(h.order) {return false}
	h.stages[h.count], h.order[h.count] = stage, req.id
	h.count += 1
	if stage == .Matte {combined_quad(h, enc, req, req.slot, {1, 0, 0, 1}); return true}
	if stage == .Controls {combined_quad(h, enc, req, movie_controls_rect(req.slot), {0, 0, 1, 1}); return true}
	return false
}

combined_fallback :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	h := (^Combined_Host)(user)
	if h == nil || enc == nil || h.count >= len(h.order) {return false}
	h.stages[h.count], h.order[h.count] = vp.Stage.Ordinary, req.id
	h.count += 1
	combined_quad(h, enc, req.request, req.slot, {1, 0, 1, 1})
	return true
}

combined_oracle_draw :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	h := (^Combined_Host)(user)
	if h == nil || enc == nil {return false}
	color := rp.Color{1, 0, 1, 1} if req.id != h.video_id else rp.Color{0, 1, 0, 1}
	combined_quad(h, enc, req.request, req.slot, color)
	return true
}

// One pass with real text, a non-video fallback, matte, decoded video
// and controls in document order. The oracle is a separate ordinary
// painter readback of the same panel (text + fallback exact), with the
// video content and its matte/controls layers replaced by the
// independently decoded reference frame; every other byte must match
// the ordinary readback.
@(test)
editor_text_image_video_ordered :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	root := test_root()
	if !testing.expect(t, root != "") {return}
	path := fmt.tprintf("%s/editor-combined-%d.mov", root, os.get_pid())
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
	style.gutter = rp.Gutter{enabled=true, family="Helvetica", size=16, line_height=20,
	                         background={0.85, 0.85, 0.85, 1}, foreground={0, 0, 0.6, 1}}
	panel: re.Panel
	if !testing.expect_value(t, re.init(&panel, "Hello video", nil, style), .None) {return}
	defer testing.expect_value(t, re.destroy(&panel), .None)
	view := re.Viewport{bounds={10,20,600,440}, clip={10,20,600,440}, focused=true,
	                    metrics={width=640,height=480,scale=1,pixel_w=640,pixel_h=480,revision=1}}
	if !testing.expect_value(t, re.configure(&panel, view, style).err, .None) {return}
	if !testing.expect(t, re.dispatch(&panel, {kind=.Insert_Element, media=rich.Image{src="img"}}).changed) {return}
	if !testing.expect(t, re.dispatch(&panel, {kind=.Insert_Element, media=rich.Video{src=path}}).changed) {return}
	if !testing.expect(t, re.dispatch(&panel, {kind=.Insert_Element, media=rich.Image{src="img2"}}).changed) {return}
	if !testing.expect_value(t, re.layout(&panel), .None) {return}
	image_id, video_id, image2_id: u64
	for item in re.state(&panel).content.elements {
		switch v in item.media {
		case rich.Image:
			if image_id == 0 {image_id = item.id} else {image2_id = item.id}
		case rich.Video: video_id = item.id
		case rich.Canvas, rich.Custom:
		}
	}
	if !testing.expect(t, image_id != 0 && video_id != 0 && image2_id != 0 &&
	                   image_id != video_id && image2_id != video_id && image_id != image2_id) {return}
	g0 := re.state(&panel).generation
	h := Combined_Host{renderer=r, video_id=video_id}
	m := &h.m
	if !testing.expect_value(t, movie_open(m, &panel, video_id, r, .Prefer_Native, context.allocator), .Ok) {return}
	defer {
		for _ in 0 ..< 10000 {
			if movie_close(m) != .Busy {break}
			time.sleep(time.Millisecond)
		}
		testing.expect(t, m.self == nil)
	}
	if !testing.expect(t, movie_idle(m) && mp.play(&m.session).kind == .OK) {return}
	ended := false
	for _ in 0 ..< 10000 {
		_ = mp.pump(&m.session)
		frame, acquired := mp.acquire_frame(&m.session)
		if acquired.kind == .OK {mp.release_frame(&frame)}
		playback, present := rich.playback(&m.store, video_id)
		if present && playback.state == .Ended {ended = true; break}
		time.sleep(time.Millisecond)
	}
	if !testing.expect(t, ended) {return}
	if !testing.expect(t, mp.seek_ms(&m.session, 100).kind == .OK && movie_idle(m)) {return}
	ref, ref_stride, ref_got := movie_ref_capture(path, 100)
	if !testing.expect(t, ref_got) {return}
	defer delete(ref)

	// Ordinary painter oracle for the identical panel.
	oracle: []u8
	{
		tr: rf.Frame
		if !testing.expect_value(t, rf.begin(&tr, &fixture, {640,480}), .Ok) {return}
		defer rf.release(&tr)
		f, e := rp.begin_frame(&p, tr.cmd, tr.pass, tr.target, {640,480}, true, {0,0,0,1})
		if !testing.expect_value(t, e, .None) {return}
		handle, perr := re.prepare(&panel, &p, f, {&h, combined_oracle_draw})
		if !testing.expect_value(t, perr, .None) {return}
		enc, opened := gt.open(&tr.work, .Clear, {0,0,0,1})
		if !testing.expect_value(t, opened, .Ok) {return}
		testing.expect_value(t, rp.encode_panel(&p, handle, enc), .None)
		testing.expect_value(t, gt.end(&tr.work), .Ok)
		testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), .Ok)
		testing.expect_value(t, gt.commit(&tr.work), .Ok)
		tr.submitted = true
		token, transferred := rp.submit(&p, f)
		testing.expect_value(t, transferred, .None)
		testing.expect_value(t, gt.wait(&tr.work), .Ok)
		testing.expect_value(t, rp.complete(&p, token), .None)
		bytes, read := gt.take_bgra(&tr.work, context.temp_allocator)
		if !testing.expect_value(t, read, .Ok) {return}
		oracle = bytes
	}

	// Ordered composition through the opt-in binding.
	c: vp.Composer
	if !testing.expect_value(t, vp.init(&c, &p, r, &panel, 42), .Ok) {return}
	defer testing.expect_value(t, vp.close(&c), .Ok)
	hooks := vp.Hooks{user=&h, snapshot=movie_snapshot, resolve=movie_resolve, paint=combined_paint, media={&h, combined_fallback}}
	auth := binding(&panel, 42, g0, g0, hooks)
	tr: rf.Frame
	if !testing.expect_value(t, rf.begin(&tr, &fixture, {640,480}), .Ok) {return}
	defer rf.release(&tr)
	opt := pb.Pass_Options{pixels=tr.size, parent={0,0,640,480}, load=.Clear, clear={0,0,0,1}}
	counts_before: pb.Counters
	_ = counts_before
	when pb.COUNTERS {counts_before = pb.counters()}
	res := encode(&c, &panel, tr.cmd, tr.pass, {640,480}, opt, g0, g0, hooks)
	if !testing.expectf(t, res.status == .Ok, "combined encode %v %v %v", res.status, res.stage, res.painter) {
		if res.accepted {_ = vp.report_discard(&c, res.key, res.command)}
		return
	}
	testing.expect_value(t, res.results[0].phase, .Bound)
	testing.expect_value(t, h.count, 4)
	testing.expect_value(t, h.stages[0], vp.Stage.Ordinary)
	testing.expect_value(t, h.stages[1], vp.Stage.Matte)
	testing.expect_value(t, h.stages[2], vp.Stage.Controls)
	testing.expect_value(t, h.stages[3], vp.Stage.Ordinary)
	testing.expect_value(t, h.order[0], image_id)
	testing.expect_value(t, h.order[1], video_id)
	testing.expect_value(t, h.order[2], video_id)
	testing.expect_value(t, h.order[3], image2_id)
	when pb.COUNTERS {
		after := pb.counters()
		testing.expect(t, after.encoder_begins == counts_before.encoder_begins+1 && after.encoder_ends == counts_before.encoder_ends+1)
		testing.expect_value(t, after.draw_requests, counts_before.draw_requests+1)
		testing.expect_value(t, after.command_retained, counts_before.command_retained+1)
	}
	testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), .Ok)
	testing.expect_value(t, vp.authorize_commit(&c, res.key, tr.cmd, tr.target, auth), .Ok)
	testing.expect_value(t, gt.commit(&tr.work), .Ok)
	tr.submitted = true
	testing.expect_value(t, vp.report_submission(&c, res.key, res.command), .Ok)
	testing.expect_value(t, gt.wait(&tr.work), .Ok)
	done := vp.report_terminal(&c, res.key, res.command, true, auth)
	testing.expect(t, done.retired && done.publish)
	bytes, read2 := gt.take_bgra(&tr.work, context.temp_allocator)
	if !testing.expect_value(t, read2, .Ok) {return}
	if !testing.expect_value(t, len(bytes), len(oracle)) {return}
	box := m.place.request.slot
	strip := f64(20) if box.width >= 48 && box.height >= 32 else f64(0)
	content_h := box.height-strip
	mark := movie_controls_rect(box)
	bad := 0
	printed := 0
	for y in 0 ..< 480 {
		for x in 0 ..< 640 {
			i := 4*(640*y+x)
			in_slot := f64(x) >= box.x && f64(x) < box.x+box.width && f64(y) >= box.y && f64(y) < box.y+box.height
			in_content := in_slot && f64(y) < box.y+content_h
			in_mark := f64(x) >= mark.x && f64(x) < mark.x+mark.width && f64(y) >= mark.y && f64(y) < mark.y+mark.height
			if in_mark {
				if bytes[i] != 255 || bytes[i+1] != 0 || bytes[i+2] != 0 || bytes[i+3] != 255 {bad += 1}
			} else if in_content {
				sx := (f64(x)+0.5-box.x)/box.width*64
				sy := (f64(y)+0.5-box.y)/content_h*64
				edge := min(min(abs(sx-32), abs(sy-32)), min(abs(sx-24), abs(sx-40)))
				edge = min(edge, min(abs(sy-24), abs(sy-40)))
				edge = min(edge, min(min(sx, 64-sx), min(sy, 64-sy)))
				// Independently decoded reference frame (see
				// movie_ref_capture): tolerance 48 in interiors,
				// widened to 96 within 2.5 source pixels of a seam.
				s := movie_ref_sample(ref, ref_stride, sx, sy)
				want: [3]int
				for ch in 0 ..< 3 {want[ch] = int(s[ch]+0.5)}
				tol := 48 if edge >= 2.5 else 96
				mismatch := bytes[i+3] != 255
				for ch in 0 ..< 3 {
					if abs(int(bytes[i+ch])-want[2-ch]) > tol {mismatch = true; break}
				}
				if mismatch {
					bad += 1
					if printed < 4 {
						printed += 1
						fmt.printf("combined oracle bad px (%d,%d) got BGRA %v want RGB %v tol %d edge %.2f\n", x, y, bytes[i:i+4], want, tol, edge)
					}
				}
			} else if in_slot {
				if bytes[i] != 0 || bytes[i+1] != 0 || bytes[i+2] != 255 || bytes[i+3] != 255 {bad += 1}
			} else {
				for ch in 0 ..< 4 {if bytes[i+ch] != oracle[i+ch] {bad += 1; break}}
			}
		}
	}
	// The gutter band carries real ink (background fill and labels)
	// outside the video slot in the composed frame.
	gutter_ink := 0
	for y in 20 ..< 460 {
		for x in 10 ..< 50 {
			if f64(y) >= box.y && f64(y) < box.y+box.height {continue}
			i := 4*(640*y+x)
			if bytes[i] != 0 || bytes[i+1] != 0 || bytes[i+2] != 0 {gutter_ink += 1}
		}
	}
	testing.expect(t, gutter_ink > 0)
	testing.expectf(t, bad == 0, "combined mismatched pixels %d", bad)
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
