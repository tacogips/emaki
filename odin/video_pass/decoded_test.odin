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
import pb "../../vendor/gekko/pixel_buffer"
import text "../../vendor/gekko/text"
import rf "../../vendor/gekko/gputest/frame"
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
	renderer: ^gpu.Renderer,
	fail: bool,
	stale_stamp: bool,
	stale_one: bool,
	// Independently decoded reference frame (software session on its own
	// store, seek 0), copied RGBA bytes + stride for the pixel oracle.
	ref_bytes: []u8,
	ref_stride: int,
}

decoded_fallback :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	h := (^Decoded_Host)(user)
	if h == nil || enc == nil || h.renderer == nil {return false}
	stats: gpu.Encode_Stats
	gpu.emit_quads(h.renderer, enc, req.logical, req.pixels, []gpu.Quad{{req.slot, req.clip, {1, 0, 1, 1}}}, &stats)
	return true
}

decoded_resolve :: proc(user: rawptr, req: rp.Media_Request, ordinal: int, layout, damage: u64) -> (Placement, bool) {
	if req.id == 99 {return {}, true} // non-video Media_Provider sibling
	h := (^Decoded_Host)(user)
	idx := -1
	for id, i in h.ids {if id == req.id {idx = i}}
	if idx < 0 {return {}, false}
	stamp := h.stamps[idx]
	if (h.stale_stamp && idx == 0) || (h.stale_one && idx == 1) {stamp.sequence += 1}
	return {video=true, selected=true, decoded=true, slot=1-idx, incarnation=1, layout=layout, damage=damage,
	        request=req, bridge=&h.bridges[idx], stamp=stamp, source=h.path}, true
}

decoded_paint :: proc(user: rawptr, enc: ^gpu.Encoder, stage: Stage, req: rp.Media_Request, p: Placement) -> bool {
	h := (^Decoded_Host)(user)
	return !(h.fail && stage == .Controls && req.id == h.ids[0])
}

// Flags whether a vs.run_pass visitor body was ever entered: a
// pre-body rejection must leave it false.
decoded_open_visitor :: proc(ctx: vs.Pass_Context, user: rawptr) -> pb.Status {
	_ = ctx
	if user != nil {(^bool)(user)^ = true}
	return .Ok
}

pump_video :: proc(s: ^mp.Session) -> bool {
	for _ in 0 ..< 10000 {
		_ = mp.pump(s)
		if mp.snapshot(s).phase == .Idle {return true}
		time.sleep(time.Millisecond)
	}
	return false
}

// Refresh the host display stamps strictly outside any pass, mirroring
// the production snapshot hook: a stamp captured at setup goes stale as
// the decoder publishes newer frames across trials, and schedule-time
// freshness must be judged against the current display.
refresh_stamps :: proc(h: ^Decoded_Host) {
	for &s, i in h.sessions {
		frame, read := mp.acquire_frame(&s)
		if read.kind == .OK {
			h.stamps[i] = frame.stamp
			mp.release_frame(&frame)
		}
	}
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
	root := test_root()
	if !testing.expect(t, root != "") {return}
	h := Decoded_Host{path=fmt.tprintf("%s/decoded-%d.mov", root, os.get_pid())}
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
	h.renderer = r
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
	// Independent decoded reference: a separate software session over
	// the same fixture file (its own store so the two bound sessions
	// above keep sole ownership of their rows), seek 0, one acquired
	// RGBA frame copied out before the session is torn down.
	{
		ref_store: rich.Rich_Store
		rich.store_init(&ref_store)
		ref_buf: rich.Text_Buffer
		if !testing.expect_value(t, rich.buffer_init(&ref_buf, "ref"), .None) {return}
		ref_id, re_err := rich.append_element(&ref_store, &ref_buf, .Block, rich.Video{src=h.path}, rich.clamp_metrics(320,200,200))
		if !testing.expect_value(t, re_err, .None) {rich.buffer_destroy(&ref_buf); rich.store_destroy(&ref_store); return}
		ref_sess: mp.Session
		got_ref := false
		ref_started := mp.session_init(&ref_sess, av.source_with_mode(.Software), {}, context.allocator) == .None
		if ref_started &&
		   mp.bind(&ref_sess, &ref_store, ref_id) == .None && pump_video(&ref_sess) &&
		   mp.seek_ms(&ref_sess, 0).kind == .OK && pump_video(&ref_sess) {
			frame, read := mp.acquire_frame(&ref_sess)
			if read.kind == .OK {
				if frame.kind == .RGBA && frame.w == 64 && frame.h == 64 && frame.stride == 64 * 4 &&
   len(frame.bytes) == frame.stride * 64 {
					h.ref_bytes = make([]u8, len(frame.bytes), context.temp_allocator)
					copy(h.ref_bytes, frame.bytes)
					h.ref_stride = frame.stride
					got_ref = true
				}
				mp.release_frame(&frame)
			}
		}
		if ref_started {stop_video(t, &ref_sess)}
		rich.buffer_destroy(&ref_buf)
		rich.store_destroy(&ref_store)
		if !testing.expect(t, got_ref) {return}
	}
	c: Composer
	testing.expect_value(t, init(&c, &p, r, &h, 1), .Ok)
	defer testing.expect_value(t, close(&c), .Ok)
	hooks := Hooks{user=&h, resolve=decoded_resolve, paint=decoded_paint, media={&h, decoded_fallback}}
	auth := Authority{1, 3, 7, &h, &h, test_current, decoded_resolve}
	slots := []rl.Media{{h.ids[0], {0, 0, 64, 84}}, {h.ids[1], {64, 0, 64, 84}}}
	view := rl.View{inputs={viewport={0, 0, 128, 84}}, media=slots, raw_media=slots}
	params := rp.Panel_Params{bounds={0, 0, 128, 84}, clip={0, 0, 128, 84}, media=rp.routing_provider()}
	// Every pixel of every trial is compared against an independent
	// oracle: the declared fixture pattern (four quadrants plus the
	// centre marker patch) sampled at full destination pixel centres,
	// composited in raw span order over the clear colour. Non-video
	// pixels must match exactly; video pixels allow codec/filter
	// tolerance (48, widened to the full quadrant separation within
	// 2.5 source pixels of a seam, where filtering may blend)
	// because the fixture is lossy-coded. Trials: 0 late controls
	// failure, 1 baseline, 2 negative origin with top/bottom parent
	// cuts, 3-4 overlapping videos in both orders, 5 fractional (2x)
	// scale, 6 stale stamp at first import, 7 content fully
	// parent-clipped (skip with zero retains). Trial 8 arms one cancel
	// refusal so the unused Ready suffix survives the pass and is
	// retried only after definite discard; trial 9 adds a non-video
	// fallback between the videos at fractional (1.5x) scale; trial
	// 10 puts the stale stamp on the SECOND video, so entry 0 imports
	// Ready and must be cancelled back to Vacant when entry 1 fails
	// import. The Load sentinel, the post-import pre-body open
	// rejection, and the nested-pass failure run as separate blocks
	// below.
	for trial in 0 ..< 11 {
		pixels := [2]int{128, 84}
		parent := gpu.Pixel_Box{8, 0, 120, 84}
		scale := f64(1)
		dests := [3]Decoded_Dest{{0, 0, 0, false, 64}, {1, 64, 0, false, 64}, {}}
		ndests := 2
		view.media, view.raw_media = slots, slots
		h.fail, h.stale_stamp, h.stale_one = false, false, false
		vs.arm_refusal(.Cancel, 0)
		switch trial {
		case 0: h.fail = true
		case 2:
			view.raw_media = []rl.Media{{h.ids[0], {-24, 0, 64, 84}}, slots[1]}
			view.media = []rl.Media{{h.ids[0], {0, 0, 40, 84}}, slots[1]}
			parent = {8, 10, 120, 74}
			dests[0].x = -24
		case 3:
			view.media = []rl.Media{{h.ids[0], {0, 0, 64, 84}}, {h.ids[1], {32, 0, 64, 84}}}
			view.raw_media = view.media
			parent = {0, 0, 128, 84}
			dests = {{0, 0, 0, false, 64}, {1, 32, 0, false, 64}, {}}
		case 4:
			view.media = []rl.Media{{h.ids[1], {32, 0, 64, 84}}, {h.ids[0], {0, 0, 64, 84}}}
			view.raw_media = view.media
			parent = {0, 0, 128, 84}
			dests = {{1, 32, 0, false, 64}, {0, 0, 0, false, 64}, {}}
		case 5:
			pixels = {256, 168}
			parent = {16, 0, 240, 168}
			scale = 2
		case 6: h.stale_stamp = true
		case 7: parent = {0, 64, 128, 84}
		case 8:
			h.fail = true
			vs.arm_refusal(.Cancel, 1)
		case 9:
			pixels = {192, 126}
			parent = {12, 0, 180, 126}
			scale = 1.5
			view.media = []rl.Media{{h.ids[0], {0, 0, 64, 84}}, {99, {48, 0, 32, 84}}, {h.ids[1], {64, 0, 64, 84}}}
			view.raw_media = view.media
			dests = {{0, 0, 0, false, 64}, {99, 48, 0, true, 84}, {1, 64, 0, false, 64}}
			ndests = 3
		case 10: h.stale_one = true
		}
		tr: rf.Frame
		if !testing.expect_value(t, rf.begin(&tr, &fixture, pixels), .Ok) {return}
		defer if tr.cmd != nil {rf.release(&tr)}
		f, fe := rp.begin_frame(&p, tr.cmd, tr.pass, tr.target, {128, 84}, true)
		if !testing.expect_value(t, fe, .None) {return}
		panel, pe := rp.prepare_panel(&p, f, view, &params)
		if !testing.expect_value(t, pe, .None) {return}
		target := rp.Scope_Target{command=tr.cmd, pass=tr.pass, renderer=r, target=tr.target, logical={128, 84},
		                          pixels=tr.size, parent=parent, clear=true, color={0, 0, 0, 1}}
		counts_before: pb.Counters
		_ = counts_before
		when pb.COUNTERS {counts_before = pb.counters()}
		refresh_stamps(&h)
		result := encode_prepared(&c, &h, panel, target, 3, 7, hooks)
		if !testing.expect(t, result.accepted) {rp.abort(&p, f); return}
		key, cookie := result.key, result.command
		when pb.COUNTERS {
			// Trials 6 and 10 refuse at import (stale stamp) before
			// run_pass, so no encoder is begun or ended for them; every
			// other trial opens exactly one pass (design: one encoder
			// per successful composition, zero on a pre-open refusal).
			after := pb.counters()
			want_delta: u64 = 1
			if trial == 6 || trial == 10 {want_delta = 0}
			testing.expect_value(t, after.encoder_begins, counts_before.encoder_begins+want_delta)
			testing.expect_value(t, after.encoder_ends, counts_before.encoder_ends+want_delta)
		}
		if trial == 6 || trial == 10 {
			testing.expect(t, result.status != .Ok)
			testing.expect_value(t, result.stage, Stage.Import)
			testing.expect_value(t, result.results[0].phase, .Vacant)
			testing.expect(t, h.bridges[0].used == 0 && h.bridges[1].used == 0)
			if trial == 10 {
				// Entry 0 imported Ready before entry 1 failed: the
				// walk's cancel_ready must have retired it to Vacant
				// (used == 0 above) with no live ticket left behind.
				when vs.COUNTERS {testing.expect_value(t, vs.counters().tickets_live, u64(0))}
			}
			when pb.COUNTERS {
				// Counters are cumulative totals, not live balances:
				// trial 6 imports nothing (all deltas 0), while trial 10
				// imports entry 0 Ready (+1 input_retained) and the walk
				// cancels it (+1 input_released). No draw is ever issued
				// or command-retained on either path, so the live
				// input/command balances return to their baselines.
				after193 := pb.counters()
				want_input: u64 = 1 if trial == 10 else 0
				testing.expect(t, after193.draw_requests == counts_before.draw_requests &&
				                after193.command_retained == counts_before.command_retained &&
				                after193.command_released == counts_before.command_released &&
				                after193.input_retained == counts_before.input_retained+want_input &&
				                after193.input_released == counts_before.input_released+want_input)
			}
			rf.release(&tr)
			testing.expect(t, report_discard(&c, key, cookie).retired)
			continue
		}
		// Trial 7 is fully parent-clipped at scan: no entry is imported,
		// so there is no receipt route or Bound phase to assert; its
		// Vacant/zero-retain expectations run below instead.
		if trial != 7 {
			want_route0, want_route1 := vs.Route.Native_Direct, vs.Route.Software_Copy
			if trial == 4 {want_route0, want_route1 = want_route1, want_route0}
			testing.expect_value(t, result.results[0].receipt.route, want_route0)
			testing.expect_value(t, result.results[1].receipt.route, want_route1)
			testing.expect_value(t, result.results[0].phase, .Bound)
		}
		if trial == 8 {
			// Cancel refusal: the unused Ready suffix stays live after
			// the pass (poisoning the batch) and is retried only after
			// definite discard of the command.
			testing.expect_value(t, result.results[1].phase, .Ready)
			testing.expect(t, h.bridges[1].used == 1)
			when pb.COUNTERS {
				after8c := pb.counters()
				testing.expect_value(t, after8c.draw_requests, counts_before.draw_requests+1)
				testing.expect_value(t, after8c.command_retained, counts_before.command_retained+1)
			}
			rf.release(&tr)
			testing.expect(t, report_discard(&c, key, cookie).retired)
			testing.expect(t, h.bridges[0].used == 0 && h.bridges[1].used == 0)
			when vs.COUNTERS {testing.expect_value(t, vs.counters().tickets_live, u64(0))}
			vs.arm_refusal(.Cancel, 0)
			continue
		}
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
		if trial == 7 {
			testing.expect(t, result.results[0].phase == .Vacant && result.results[1].phase == .Vacant)
			testing.expect(t, h.bridges[0].used == 0 && h.bridges[1].used == 0)
			when pb.COUNTERS {
				after221 := pb.counters()
				testing.expect(t, after221.draw_requests == counts_before.draw_requests &&
				                after221.command_retained == counts_before.command_retained)
			}
		} else {
			testing.expect_value(t, result.results[1].phase, .Bound)
			when pb.COUNTERS {
				after228 := pb.counters()
				testing.expect_value(t, after228.draw_requests, counts_before.draw_requests+2)
				testing.expect_value(t, after228.command_retained, counts_before.command_retained+2)
			}
		}
		testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), .Ok)
		testing.expect_value(t, authorize_commit(&c, key, tr.cmd, tr.target, auth), .Ok)
		testing.expect_value(t, gt.commit(&tr.work), .Ok)
		tr.submitted = true
		testing.expect_value(t, report_submission(&c, key, cookie), .Ok)
		testing.expect_value(t, gt.wait(&tr.work), .Ok)
		done := report_terminal(&c, key, cookie, true, auth)
		testing.expect(t, done.retired && done.publish)
		when vs.COUNTERS {testing.expect_value(t, vs.counters().tickets_live, u64(0))}
		bytes, st := gt.take_bgra(&tr.work, context.temp_allocator)
		if !testing.expect_value(t, st, .Ok) {return}
		bad := decoded_oracle_bad(bytes, pixels.x, pixels.y, scale, parent, dests[:ndests], quadrants, {30, 230, 230}, {0, 0, 0, 255}, h.ref_bytes, h.ref_stride)
		testing.expectf(t, bad == 0, "%sdecoded trial %d mismatched pixels %d", "negative_origin_uv " if trial == 2 else "", trial, bad)
	}

	// Trial 8: Load preserves the sentinel outside the parent while
	// decoded video is issued inside it (full-frame oracle).
	{
		parent := gpu.Pixel_Box{8, 0, 120, 84}
		dests := [2]Decoded_Dest{{0, 0, 0, false, 64}, {1, 64, 0, false, 64}}
		view.media, view.raw_media = slots, slots
		h.fail, h.stale_stamp, h.stale_one = false, false, false
		color8: gt.Color
		if !testing.expect_value(t, gt.make_color(&fixture, &color8, {128, 84}, .Shared), .Ok) {return}
		defer testing.expect_value(t, gt.release_color(&color8), .Ok)
		if !testing.expect_value(t, gt.clear_sync(&fixture, &color8, {128, 84}, {1, 0, 1, 1}), .Ok) {return}
		k8: gt.Command
		if !testing.expect_value(t, gt.begin(&fixture, &k8, &color8, {128, 84}), .Ok) {return}
		pass8, st8 := gt.pass(&k8, .Load)
		if !testing.expect_value(t, st8, .Ok) {return}
		cmd8, target8 := gt.handle(&k8), gt.target(&color8)
		f8, fe8 := rp.begin_frame(&p, cmd8, pass8, target8, {128, 84})
		if !testing.expect_value(t, fe8, .None) {return}
		panel8, pe8 := rp.prepare_panel(&p, f8, view, &params)
		if !testing.expect_value(t, pe8, .None) {return}
		target := rp.Scope_Target{command=cmd8, pass=pass8, renderer=r, target=target8, logical={128, 84},
		                          pixels={128, 84}, parent=parent, clear=false, color={0, 0, 0, 1}}
		counts8: pb.Counters
		_ = counts8
		when pb.COUNTERS {counts8 = pb.counters()}
		refresh_stamps(&h)
		result8 := encode_prepared(&c, &h, panel8, target, 3, 7, hooks)
		if !testing.expect_value(t, result8.status, .Ok) {return}
		testing.expect_value(t, result8.results[1].phase, .Bound)
		when pb.COUNTERS {
			after8 := pb.counters()
			testing.expect_value(t, after8.draw_requests, counts8.draw_requests+2)
			testing.expect_value(t, after8.command_retained, counts8.command_retained+2)
			testing.expect_value(t, after8.encoder_begins, counts8.encoder_begins+1)
		}
		testing.expect_value(t, gt.stage_bgra(&k8, {128, 84}), .Ok)
		testing.expect_value(t, authorize_commit(&c, result8.key, cmd8, target8, auth), .Ok)
		testing.expect_value(t, gt.commit(&k8), .Ok)
		testing.expect_value(t, report_submission(&c, result8.key, result8.command), .Ok)
		testing.expect_value(t, gt.wait(&k8), .Ok)
		done8 := report_terminal(&c, result8.key, result8.command, true, auth)
		testing.expect(t, done8.retired && done8.publish)
		bytes8, read8 := gt.take_bgra(&k8, context.temp_allocator)
		testing.expect_value(t, gt.close(&k8), .Ok)
		if !testing.expect_value(t, read8, .Ok) {return}
		bad8 := decoded_oracle_bad(bytes8, 128, 84, 1, parent, dests[:], quadrants, {30, 230, 230}, {255, 0, 255, 255}, h.ref_bytes, h.ref_stride)
		testing.expectf(t, bad8 == 0, "decoded load trial mismatched pixels %d", bad8)
	}

	// Pre-body open rejection AFTER imports: both tickets import Ready
	// outside any pass, then vs.run_pass rejects a forged item before
	// pb.with_pass opens — the visitor never runs, no encoder begins,
	// no draw is retained, and both Ready tickets cancel to Vacant.
	{
		view.media, view.raw_media = slots, slots
		h.fail, h.stale_stamp, h.stale_one = false, false, false
		tr_o: rf.Frame
		if !testing.expect_value(t, rf.begin(&tr_o, &fixture, {128, 84}), .Ok) {return}
		defer if tr_o.cmd != nil {rf.release(&tr_o)}
		counts_o: pb.Counters
		_ = counts_o
		when pb.COUNTERS {counts_o = pb.counters()}
		refresh_stamps(&h)
		key_o := vs.Pass_Key{991, 12}
		region_o := pb.Region{{0, 0, 64, 64}, {0, 0, 64, 64}, .Identity}
		item_o0, res_o0 := vs.prepare_pass(&h.bridges[0], r, tr_o.cmd, tr_o.target, key_o, 0, region_o, h.stamps[0])
		item_o1, res_o1 := vs.prepare_pass(&h.bridges[1], r, tr_o.cmd, tr_o.target, key_o, 1, region_o, h.stamps[1])
		testing.expect(t, res_o0.phase == .Ready && res_o0.gpu == .Ok && res_o0.playback.kind == .OK)
		testing.expect(t, res_o1.phase == .Ready && res_o1.gpu == .Ok && res_o1.playback.kind == .OK)
		testing.expect(t, h.bridges[0].used == 1 && h.bridges[1].used == 1)
		counts_imp: pb.Counters
		_ = counts_imp
		when pb.COUNTERS {counts_imp = pb.counters()}
		forged_o := item_o1
		forged_o.region.destination.x += 1
		entered_o := false
		options_o := pb.Pass_Options{pixels={128, 84}, parent={0, 0, 128, 84}, load=.Clear, clear={0, 0, 0, 1}}
		st_o := vs.run_pass(r, tr_o.cmd, tr_o.target, options_o, key_o,
		                    []vs.Pass_Item{item_o0, forged_o}, decoded_open_visitor, &entered_o)
		testing.expect_value(t, st_o, pb.Status.Stale)
		testing.expect(t, !entered_o)
		when pb.COUNTERS {
			// The rejection itself begins no encoder and issues no
			// draw: every counter stays at its post-import value.
			after_o := pb.counters()
			testing.expect(t, after_o.encoder_begins == counts_imp.encoder_begins &&
			                after_o.encoder_ends == counts_imp.encoder_ends &&
			                after_o.draw_requests == counts_imp.draw_requests &&
			                after_o.command_retained == counts_imp.command_retained &&
			                after_o.input_retained == counts_imp.input_retained)
		}
		testing.expect_value(t, vs.discarded(&h.bridges[0], res_o0.receipt), pb.Status.Ok)
		testing.expect_value(t, vs.discarded(&h.bridges[1], res_o1.receipt), pb.Status.Ok)
		when pb.COUNTERS {
			// Counters are cumulative: importing both tickets added
			// +2 input_retained and discarding both Ready tickets
			// added +2 input_released, so the live input balance
			// returns to its pre-import value. No draw was issued,
			// so draw_requests and both command counters are unchanged.
			after_d := pb.counters()
			testing.expect(t, after_d.command_retained == counts_o.command_retained &&
			                after_d.command_released == counts_o.command_released &&
			                after_d.input_retained == counts_o.input_retained+2 &&
			                after_d.input_released == counts_o.input_released+2 &&
			                after_d.draw_requests == counts_o.draw_requests)
		}
		testing.expect(t, h.bridges[0].used == 0 && h.bridges[1].used == 0)
		when vs.COUNTERS {testing.expect_value(t, vs.counters().tickets_live, u64(0))}
		rf.release(&tr_o)
	}

	// Nested-pass failure: a composition attempted inside a foreign
	// pass refuses at Import (the pool guard rejects acquire under
	// tls_in_pass before any ticket imports — contrast the pre-body
	// open block above, where Ready tickets already exist), every
	// import is reconciled by discard, and the inner batch retains
	// nothing.
	{
		view.media, view.raw_media = slots, slots
		h.fail, h.stale_stamp, h.stale_one = false, false, false
		tr11: rf.Frame
		if !testing.expect_value(t, rf.begin(&tr11, &fixture, {128, 84}), .Ok) {return}
		defer if tr11.cmd != nil {rf.release(&tr11)}
		f11, fe11 := rp.begin_frame(&p, tr11.cmd, tr11.pass, tr11.target, {128, 84}, true)
		if !testing.expect_value(t, fe11, .None) {return}
		panel11, pe11 := rp.prepare_panel(&p, f11, view, &params)
		if !testing.expect_value(t, pe11, .None) {return}
		target11 := rp.Scope_Target{command=tr11.cmd, pass=tr11.pass, renderer=r, target=tr11.target, logical={128, 84},
		                           pixels={128, 84}, parent={8, 0, 120, 84}, clear=true, color={0, 0, 0, 1}}
		ctx11 := Nested_Ctx{c=&c, h=&h, panel=panel11, target=target11, hooks=hooks}
		counts11: pb.Counters
		_ = counts11
		when pb.COUNTERS {counts11 = pb.counters()}
		refresh_stamps(&h)
		st11 := pb.with_pass(r, tr11.cmd, tr11.target,
		                     pb.Pass_Options{pixels={128, 84}, parent={0, 0, 128, 84}, load=.Clear, clear={0, 0, 0, 1}},
		                     nested_body, &ctx11)
		testing.expect_value(t, st11, .Ok)
		testing.expect(t, ctx11.result.accepted && ctx11.result.status != .Ok)
		testing.expect_value(t, ctx11.result.stage, Stage.Import)
		when pb.COUNTERS {
			after11 := pb.counters()
			testing.expect(t, after11.encoder_begins == counts11.encoder_begins+1 &&
			                after11.encoder_ends == counts11.encoder_ends+1)
			testing.expect(t, after11.draw_requests == counts11.draw_requests &&
			                after11.command_retained == counts11.command_retained)
		}
		rf.release(&tr11)
		testing.expect(t, report_discard(&c, ctx11.result.key, ctx11.result.command).retired)
		testing.expect(t, h.bridges[0].used == 0 && h.bridges[1].used == 0)
		when vs.COUNTERS {testing.expect_value(t, vs.counters().tickets_live, u64(0))}
	}
}

Nested_Ctx :: struct {
	c: ^Composer,
	h: ^Decoded_Host,
	panel: rp.Panel_Handle,
	target: rp.Scope_Target,
	hooks: Hooks,
	result: Report,
}

// The inner composition runs while the foreign pass is open: imports
// refuse at .Import under the pool guard (tls_in_pass), so no draw is
// ever issued for the inner batch and no Ready ticket exists to
// cancel — the post-import .Open path is covered by the forged-item
// block above instead.
nested_body :: proc(cell: ^pb.Pass_Cell, id: pb.Pass_ID, user: rawptr) -> pb.Status {
	x := (^Nested_Ctx)(user)
	x.result = encode_prepared(x.c, x.h, x.panel, x.target, 3, 7, x.hooks)
	return .Ok
}

Decoded_Dest :: struct {idx, x, y: int, fb: bool, h: int}

// Bilinear sample of the independently decoded reference frame
// (RGBA bytes, 64x64) at source pixel coordinates (sx, sy), where
// texel centres sit at integer+0.5.
decoded_ref_sample :: proc(ref: []u8, stride: int, sx, sy: f64) -> [3]f64 {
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

// Compare every BGRA pixel against the independently decoded
// reference frame (bilinear-sampled at destination pixel centres),
// falling back to the declared fixture pattern only when no
// reference was captured: clear colour outside the parent, and
// inside it the last covering destination (in raw order).
decoded_oracle_bad :: proc(bytes: []u8, w, h: int, scale: f64, parent: gpu.Pixel_Box, dests: []Decoded_Dest, quadrants: [4][3]u8, marker: [3]u8, outside: [4]u8, ref: []u8, ref_stride: int) -> int {
	bad := 0
	printed := 0
	for y in 0 ..< h {
		for x in 0 ..< w {
			i := 4*(w*y+x)
			if x < parent.left || x >= parent.right || y < parent.top || y >= parent.bottom {
				if bytes[i] != outside[0] || bytes[i+1] != outside[1] || bytes[i+2] != outside[2] || bytes[i+3] != outside[3] {bad += 1}
				continue
			}
			lx, ly := (f64(x)+0.5)/scale, (f64(y)+0.5)/scale
			cover := -1
			for d, di in dests {
				dw := 32 if d.fb else 64
				if lx >= f64(d.x) && lx < f64(d.x+dw) && ly >= f64(d.y) && ly < f64(d.y+d.h) {cover = di}
			}
			if cover < 0 {
				if bytes[i] != outside[0] || bytes[i+1] != outside[1] || bytes[i+2] != outside[2] || bytes[i+3] != outside[3] {bad += 1}
				continue
			}
			d := dests[cover]
			if d.fb {
				if bytes[i] != 255 || bytes[i+1] != 0 || bytes[i+2] != 255 || bytes[i+3] != 255 {bad += 1}
				continue
			}
			sx, sy := lx-f64(d.x), ly-f64(d.y)
			edge := min(min(abs(sx-32), abs(sy-32)), min(abs(sx-24), abs(sx-40)))
			edge = min(edge, min(abs(sy-24), abs(sy-40)))
			edge = min(edge, min(min(sx, 64-sx), min(sy, 64-sy)))
			// Expected value comes from the independently decoded
			// reference (codec ringing included), bilinear-sampled at
			// this destination pixel centre. Within 2.5 source pixels
			// of a pattern seam the GPU sampler's half-texel placement
			// may differ from this sampling, so tolerance widens there;
			// interiors stay at the strict 48 bound. Without a captured
			// reference, fall back to the declared pattern (any value
			// within the full 200 quadrant separation at seams).
			want: [3]int
			tol := 48
			if len(ref) != 0 {
				s := decoded_ref_sample(ref, ref_stride, sx, sy)
				for ch in 0 ..< 3 {want[ch] = int(s[ch]+0.5)}
				if edge < 2.5 {tol = 96}
			} else {
				rgb := marker if sx >= 24 && sx < 40 && sy >= 24 && sy < 40 else quadrants[2*(sy >= 32 ? 1 : 0)+(sx >= 32 ? 1 : 0)]
				for ch in 0 ..< 3 {want[ch] = int(rgb[ch])}
				if edge < 2.5 {tol = 200}
			}
			mismatch := bytes[i+3] != 255
			for ch in 0 ..< 3 {
				if abs(int(bytes[i+ch])-want[2-ch]) > tol {mismatch = true; break}
			}
			if mismatch {
				bad += 1
				if printed < 4 {
					printed += 1
					fmt.printf("decoded oracle bad px (%d,%d) got BGRA %v want RGB %v tol %d edge %.2f\n", x, y, bytes[i:i+4], want, tol, edge)
				}
			}
		}
	}
	return bad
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
