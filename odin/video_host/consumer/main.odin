#+build darwin
package main

// Production consumer for odin/video_host: a real rich panel with text, an
// ordinary image (fallback provider) and a generated H.264 movie, driven
// through the public offscreen driver against genuine GPU commands with
// independent software-reference pixel readback. Prints
// VIDEO_HOST_CONSUMER_OK alone only after every check passes.

import "core:fmt"
import "core:os"
import "core:time"
import NS "core:sys/darwin/Foundation"
import window "../../../vendor/gekko/window"
import gt "../../../vendor/gekko/gputest"
import gpu "../../../vendor/gekko/gpu"
import gtext "../../../vendor/gekko/text"
import rf "../../../tests/render_frame"
import mp "../../media_playback"
import av "../../media_playback/avfoundation"
import fg "../../media_playback/fixture_gen"
import re "../../rich_editor"
import rp "../../rich_paint"
import ty "../../typography"
import rich "../../rich"
import vh "../"

must :: proc(cond: bool, msg: string) {
	if !cond {
		fmt.eprintfln("VIDEO_HOST_CONSUMER_FAIL %s", msg)
		os.exit(1)
	}
}

fallback_draw :: proc(user: rawptr, enc: ^gpu.Encoder, draw: ^rp.Media_Draw) -> bool {
	stats: gpu.Encode_Stats
	gpu.emit_quads(draw.renderer, enc, draw.request.logical, draw.request.pixels, []gpu.Quad{{draw.request.slot, draw.request.clip, {0.1, 0.9, 0.2, 1}}}, &stats)
	return true
}

slot_of :: proc(panel: ^re.Panel, id: u64) -> (gpu.Rect, bool) {
	view, live := re.view(panel)
	if !live {
		return {}, false
	}
	origin := [2]f64{panel.vp.bounds.x, panel.vp.bounds.y}
	for raw in view.raw_media {
		if raw.id == id {
			return rp.irect_to_rect(raw.rect, origin), true
		}
	}
	return {}, false
}

pump :: proc(h: ^vh.Host) {
	_ = vh.service(h)
	_ = vh.reconcile_demand(h)
}

wait_state :: proc(h: ^vh.Host, id: u64, want: rich.Playback_State, what: string) {
	for _ in 0 ..< 10000 {
		pump(h)
		st, _, _, _, ok := vh.visual_snapshot(h, id)
		if ok && st == want {
			return
		}
		time.sleep(time.Millisecond)
	}
	must(false, what)
}

// The undo/redo pair above restarts the resident session (the element is
// revoked and re-admitted), so no frame is presented until a transport
// command runs. Re-present frame 1 with a seek while the full viewport
// still contains the seek track; under the cut clip the track hit would
// be clipped away. A decoded stamp then survives the clip change because
// the resident key (id/source/poster) is unchanged and the paused session
// does not refresh its visual.
ensure_decoded :: proc(ctx: ^Ctx) {
	for _ in 0 ..< 10000 {
		pump(ctx.h)
		st, _, _, stamp, ok := vh.visual_snapshot(ctx.h, ctx.id)
		if ok && stamp.session_id != 0 && stamp.slot == 1 && st != .Loading && st != .Unavailable && st != .Unloaded {
			return
		}
		if ok && (st == .Ready || st == .Paused || st == .Playing || st == .Ended) {
			slot, sok := slot_of(ctx.panel, ctx.id)
			if sok {
				x := slot.x + 24 + (slot.width - 24) * 0.25
				y := slot.y + slot.height - 10
				_ = re.dispatch(ctx.panel, {kind = .Down, x = x, y = y})
			}
		}
		time.sleep(time.Millisecond)
	}
	must(false, "no decoded stamp before scroll trial")
}

wait_decoded :: proc(h: ^vh.Host, id: u64, what: string) {
	for _ in 0 ..< 10000 {
		pump(h)
		st, _, _, stamp, ok := vh.visual_snapshot(h, id)
		if ok && stamp.session_id != 0 && st != .Loading && st != .Unavailable && st != .Unloaded {
			return
		}
		time.sleep(time.Millisecond)
	}
	must(false, what)
}

wait_stamp_slot :: proc(h: ^vh.Host, id: u64, slot: u64, what: string) {
	last: mp.Display_Stamp
	stable := 0
	for _ in 0 ..< 10000 {
		pump(h)
		_, _, _, stamp, ok := vh.visual_snapshot(h, id)
		if ok && stamp.session_id != 0 && stamp.slot == slot {
			if stamp == last {
				stable += 1
				if stable >= 3 {
					return
				}
			} else {
				stable = 0
				last = stamp
			}
		}
		time.sleep(time.Millisecond)
	}
	must(false, what)
}

ref_capture :: proc(path: string, pts_ms: u64) -> ([]u8, int) {
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	must(rich.buffer_init(&buf, "ref") == .None, "ref buffer")
	defer rich.buffer_destroy(&buf)
	ref_id, e := rich.append_element(&store, &buf, .Block, rich.Video{src = path}, rich.clamp_metrics(320, 200, 200))
	must(e == .None, "ref element")
	sess: mp.Session
	must(mp.session_init(&sess, av.source_with_mode(.Software), {}, context.allocator) == .None, "ref session")
	defer {
		mp.dispose(&sess)
		for _ in 0 ..< 10000 {
			if mp.join_destroy(&sess).kind == .OK {break}
			time.sleep(time.Millisecond)
		}
	}
	must(mp.bind(&sess, &store, ref_id) == .None, "ref bind")
	idle := proc(s: ^mp.Session) -> bool {
		for _ in 0 ..< 10000 {
			_ = mp.pump(s)
			if mp.snapshot(s).phase == .Idle {return true}
			time.sleep(time.Millisecond)
		}
		return false
	}
	must(idle(&sess), "ref idle")
	must(mp.seek_ms(&sess, pts_ms).kind == .OK && idle(&sess), "ref seek")
	frame, read := mp.acquire_frame(&sess)
	must(read.kind == .OK, "ref acquire")
	defer mp.release_frame(&frame)
	must(frame.kind == .RGBA && frame.w == 64 && frame.h == 64 && frame.stride == 64 * 4, "ref frame shape")
	bytes := make([]u8, len(frame.bytes), context.allocator)
	copy(bytes, frame.bytes)
	return bytes, frame.stride
}

ref_sample :: proc(ref: []u8, stride: int, sx, sy: f64) -> [3]f64 {
	u := clamp(sx - 0.5, 0, 63)
	v := clamp(sy - 0.5, 0, 63)
	x0 := int(u)
	y0 := int(v)
	x1 := min(x0 + 1, 63)
	y1 := min(y0 + 1, 63)
	fx, fy := u - f64(x0), v - f64(y0)
	out: [3]f64
	for ch in 0 ..< 3 {
		c00 := f64(ref[y0 * stride + x0 * 4 + ch])
		c10 := f64(ref[y0 * stride + x1 * 4 + ch])
		c01 := f64(ref[y1 * stride + x0 * 4 + ch])
		c11 := f64(ref[y1 * stride + x1 * 4 + ch])
		out[ch] = (c00 * (1 - fx) + c10 * fx) * (1 - fy) + (c01 * (1 - fx) + c11 * fx) * fy
	}
	return out
}

Ctx :: struct {
	h:        ^vh.Host,
	panel:    ^re.Panel,
	fixture:  ^gt.Fixture,
	fallback: rp.Media_Provider,
	id:       u64,
}

Trial_Mode :: enum {Normal, Edit_Midflight, Abandon}

observe_retry :: proc(ctx: ^Ctx, ticket: re.Frame_Ticket) -> re.Observe_Result {
	for _ in 0 ..< 10000 {
		r := vh.drive_observe(ctx.h, ticket, .Retry)
		if r.retired {
			return r
		}
		time.sleep(time.Millisecond)
	}
	must(false, "retry never retired")
	return {}
}

encode_trial :: proc(ctx: ^Ctx, mode: Trial_Mode) -> (pixels: []u8, ticket: re.Frame_Ticket) {
	tr: rf.Frame
	must(rf.begin(&tr, ctx.fixture, {640, 480}) == .Ok, "rf begin")
	tk, ready, err := vh.drive_encode(ctx.h, tr.cmd, tr.pass, {640, 480}, tr.size, ctx.fallback)
	ticket = tk
	must(ready && err == .None, fmt.tprintf("drive_encode ready=%v err=%v", ready, err))
	if mode == .Abandon {
		rf.release(&tr) // genuine discard proof through the command owner
		r := vh.drive_observe(ctx.h, ticket, .Discard)
		if !r.retired {
			r = observe_retry(ctx, ticket)
		}
		must(r.retired && !r.publish, "abandon must retire without publish")
		must(re.frame_finished(ctx.panel, ticket.damage, false) == .None, "abandon ack")
		return nil, ticket
	}
	must(gt.stage_bgra(&tr.work, tr.size) == .Ok, "stage")
	must(vh.drive_authorize(ctx.h, ticket) == .None, "authorize")
	must(gt.commit(&tr.work) == .Ok, "commit")
	tr.submitted = true
	if mode == .Edit_Midflight {
		r := re.dispatch(ctx.panel, {kind = .Key, key = "z", mods = {.Command}})
		must(r.changed, "undo between commit and observation")
		must(re.layout(ctx.panel) == .None, "layout after undo")
	}
	sub := vh.drive_observe(ctx.h, ticket, .Submitted)
	must(sub.err == .None, fmt.tprintf("submitted err=%v", sub.err))
	must(gt.wait(&tr.work) == .Ok, "wait")
	term := vh.drive_observe(ctx.h, ticket, .Terminal_Ok)
	if !term.retired {
		term = observe_retry(ctx, ticket)
	}
	must(term.retired, "terminal retired")
	if mode == .Normal {
		must(term.publish, "normal trial must publish")
		must(re.frame_finished(ctx.panel, ticket.damage, true) == .None, "frame_finished publish")
	} else {
		must(!term.publish, "edit-in-flight must not publish")
		must(re.frame_finished(ctx.panel, ticket.damage, false) == .Stale, "stale ack after edit")
	}
	px, st := gt.take_bgra(&tr.work, context.allocator)
	must(st == .Ok && len(px) == 640 * 480 * 4, "take_bgra")
	rf.release(&tr)
	return px, ticket
}

check_content :: proc(pixels: []u8, ref: []u8, stride: int, slot: gpu.Rect, tag: string) {
	strip: f64 = 20 if slot.width >= 48 && slot.height >= 32 else 0
	ch := slot.height - strip
	bad := 0
	checked := 0
	for yi := 0; yi < int(ch); yi += 5 {
		for xi := 0; xi < int(slot.width); xi += 5 {
			x := int(slot.x) + xi
			y := int(slot.y) + yi
			if x < 0 || y < 0 || x >= 640 || y >= 480 {continue}
			sx := (f64(x) + 0.5 - slot.x) / slot.width * 64
			sy := (f64(y) + 0.5 - slot.y) / ch * 64
			edge := min(min(abs(sx - 32), abs(sy - 32)), min(abs(sx - 24), abs(sx - 40)))
			edge = min(edge, min(abs(sy - 24), abs(sy - 40)))
			edge = min(edge, min(min(sx, 64 - sx), min(sy, 64 - sy)))
			s := ref_sample(ref, stride, sx, sy)
			want: [3]int
			for c in 0 ..< 3 {want[c] = int(s[c] + 0.5)}
			tol := 48 if edge >= 2.5 else 96
			i := 4 * (640 * y + x)
			checked += 1
			for c in 0 ..< 3 {
				if abs(int(pixels[i + c]) - want[2 - c]) > tol {
					bad += 1
					break
				}
			}
		}
	}
	must(checked > 100 && bad == 0, fmt.tprintf("%s content mismatches %d/%d", tag, bad, checked))
}

px :: proc(pixels: []u8, x, y: int) -> [4]u8 {
	i := 4 * (640 * y + x)
	return {pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]}
}

// --- supervised live window mode -------------------------------------------
// `--live` runs the same panel/movie through vh.run_window in a real
// native window. Per design.md §27 the service callback: toggles play
// from Ready, pauses while Playing so the display stamp is stable,
// records a first terminal published Display_Stamp.slot, seeks via the
// visible track to a frame time distinct from that slot, records the
// second distinct published slot for the same session, then requests
// close. A Down that loses freshness is dropped by the ordered offer,
// so each desired transition is re-issued (spaced, bounded) until its
// observed state/stamp arrives; a single-shot Down can be lost before
// focus/layout settles and playback would never start. The evidence
// line is printed only after Done, a successful result, all GPU
// commands finished, and vh.close drained the media host (detached).

Live_Ctx :: struct {
	h:           ^vh.Host,
	id:          u64,
	ticks:       int,
	last_issue:  int,
	issues:      int,
	session:     u64,
	first:       u64,
	second:      u64,
	have_first:  bool,
	have_second: bool,
}

live_service :: proc(user: rawptr, view: re.Service_View) -> re.Service_Action {
	ctx := (^Live_Ctx)(user)
	if ctx == nil || ctx.h == nil {
		return {kind = .Close}
	}
	ctx.ticks += 1
	if ctx.ticks > 2000 {
		return {kind = .Close}
	}
	// Record terminal publications before returning any action.
	frame := vh.last_frame(ctx.h)
	for place in frame.places[:frame.place_count] {
		if !frame.publish || place.id != ctx.id {continue}
		stamp := place.stamp
		if stamp.session_id == 0 {continue}
		if !ctx.have_first {
			ctx.session = stamp.session_id
			ctx.first = stamp.slot
			ctx.have_first = true
		} else if !ctx.have_second && stamp.session_id == ctx.session && stamp.slot != ctx.first {
			ctx.second = stamp.slot
			ctx.have_second = true
		}
	}
	if ctx.have_second {
		return {kind = .Close}
	}
	state, _, _, stamp, ok := vh.visual_snapshot(ctx.h, ctx.id)
	if !ok || !view.focused || !view.current {
		return {kind = .Continue}
	}
	if ctx.ticks - ctx.last_issue < 10 || ctx.issues >= 100 {
		return {kind = .Continue}
	}
	for ci in 0 ..< view.control_count {
		rec := view.controls[ci]
		if rec.id != ctx.id {continue}
		toggle_y := rec.slot_rect.y + rec.slot_rect.height - 10
		if !ctx.have_first {
			// Play from Ready, then pause while Playing for a stable stamp.
			if state == .Ready || state == .Playing {
				ctx.issues += 1
				ctx.last_issue = ctx.ticks
				return {kind = .Down, x = rec.slot_rect.x + 12, y = toggle_y}
			}
			return {kind = .Continue}
		}
		// Seek (while Paused) to a frame time distinct from the first slot.
		// Track fractions map to slots as in the offscreen trials:
		// 0.25 -> slot 1 and 0.75 -> slot 3 of the four-frame fixture.
		target_frac: f64 = 0.75
		target_slot: u64 = 3
		if ctx.first > 1 {
			target_frac = 0.25
			target_slot = 1
		}
		if stamp.session_id == ctx.session && stamp.slot == target_slot {
			return {kind = .Continue}
		}
		if state == .Playing || state == .Ready || state == .Ended {
			// Pause a playing session (or restart an ended/ready one, which
			// the next ticks then pause) so the seek lands on a stable stamp.
			ctx.issues += 1
			ctx.last_issue = ctx.ticks
			return {kind = .Down, x = rec.slot_rect.x + 12, y = toggle_y}
		}
		if state != .Paused {
			return {kind = .Continue}
		}
		ctx.issues += 1
		ctx.last_issue = ctx.ticks
		return {kind = .Down, x = rec.slot_rect.x + 24 + (rec.slot_rect.width - 24) * target_frac, y = toggle_y}
	}
	return {kind = .Continue}
}

live_viewport :: proc(user: rawptr, m: window.Metrics, active: bool) -> re.Viewport {
	margin := min(32.0, m.width / 8, m.height / 8)
	box := re.Viewport{metrics = m}
	box.bounds = {margin, margin, m.width - 2 * margin, m.height - 2 * margin}
	box.clip = box.bounds
	box.focused = active
	return box
}

live_main :: proc() {
	NS.scoped_autoreleasepool()
	root, rerr := os.get_working_directory(context.temp_allocator)
	must(rerr == nil, "live cwd")
	path := fmt.tprintf("%s/.raven/video-host-live-%d.mov", root, os.get_pid())
	frames: [4]fg.Frame_Spec
	for &fr, i in frames {
		fr = {pts_value = i64(i) * 100, quad = {{230, 30, 30}, {30, 200, 30}, {30, 30, 230}, {230, 230, 30}}, marker = {30, 230, 230}}
		// Distinct content prevents a stale texture from passing a seek check.
		fr.quad[0][0] = u8(230 - i * 60)
	}
	okf, why := fg.write_clip(path, {w = 64, h = 64, timescale = 1000, frames = frames[:], end_value = 400})
	must(okf, fmt.tprintf("live fixture %s", why))
	defer _ = os.remove(path)

	font, fstatus := ty.named_font("Helvetica")
	must(fstatus == .Ok, "live font")
	style := re.Style{
		font = {size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1, wrap = true, cursor = .Bar,
		foreground = {0, 0, 0, 1}, caret = {0, 0, 0, 1},
	}
	panel: re.Panel
	must(re.init(&panel, "Hello\n", nil, style) == .None, "live panel init")
	defer _ = re.destroy(&panel)
	vp0 := re.Viewport{
		bounds = {10, 20, 600, 440}, clip = {10, 20, 600, 440}, focused = true,
		metrics = {width = 640, height = 480, scale = 1, pixel_w = 640, pixel_h = 480, revision = 1},
	}
	must(re.configure(&panel, vp0, style).err == .None, "live configure")
	must(re.dispatch(&panel, {kind = .Insert_Element, media = rich.Image{src = "dot.png", alt = "dot"}}).changed, "live insert image")
	must(re.dispatch(&panel, {kind = .Insert_Element, media = rich.Video{src = path}}).changed, "live insert video")
	must(re.layout(&panel) == .None, "live layout")
	vid_id: u64
	for item in re.state(&panel).content.elements {
		if _, is_vid := item.media.(rich.Video); is_vid {vid_id = item.id}
	}
	must(vid_id != 0, "live video id")

	h: vh.Host
	must(vh.attach(&h, &panel, context.allocator) == .None, "live vh attach")

	ctx := Live_Ctx{h = &h, id = vid_id}
	base := re.Client{viewport = live_viewport, media = {draw = fallback_draw}}
	out := vh.run_window(&h, window.Config{activate = true, title = "video-host live", width = 820, height = 720}, base, live_service, &ctx)
	for _ in 0 ..< 10000 {
		if out.status == .Done {break}
		must(out.status == .Pending, fmt.tprintf("live run status %v", out.status))
		time.sleep(time.Millisecond)
		out = vh.progress(&h)
	}
	must(out.status == .Done, "live run never Done")
	must(out.host_err == .None, fmt.tprintf("live host err %v", out.host_err))
	must(window.result_ok(out.result), "live window result not ok")
	must(ctx.have_first && ctx.have_second && ctx.first != ctx.second,
		fmt.tprintf("live distinct stamps first=%d second=%d have=%v/%v", ctx.first, ctx.second, ctx.have_first, ctx.have_second))
	must(out.result.gpu.submitted >= 2 && out.result.gpu.finished == out.result.gpu.submitted && out.result.gpu.failed == 0,
		fmt.tprintf("live gpu submitted=%d finished=%d failed=%d", out.result.gpu.submitted, out.result.gpu.finished, out.result.gpu.failed))
	close_err := re.Error.Busy
	for _ in 0 ..< 10000 {
		close_err = vh.close(&h)
		if close_err != .Busy {break}
		time.sleep(time.Millisecond)
	}
	must(close_err == .None, fmt.tprintf("live close %v", close_err))
	must(h.media.self == nil, "live media host not drained on close")
	fmt.printf("VIDEO_HOST_WINDOW_OK first=%d second=%d submitted=%d finished=%d failed=0 detached=1\n",
		ctx.first, ctx.second, out.result.gpu.submitted, out.result.gpu.finished)
}

main :: proc() {
	if len(os.args) > 1 && os.args[1] == "--live" {
		live_main()
		return
	}
	NS.scoped_autoreleasepool()
	root, rerr := os.get_working_directory(context.temp_allocator)
	must(rerr == nil, "cwd")
	path := fmt.tprintf("%s/.raven/video-host-consumer-%d.mov", root, os.get_pid())
	frames: [4]fg.Frame_Spec
	for &fr, i in frames {
		fr = {pts_value = i64(i) * 100, quad = {{230, 30, 30}, {30, 200, 30}, {30, 30, 230}, {230, 230, 30}}, marker = {30, 230, 230}}
		// Distinct content prevents a stale texture from passing a seek check.
		fr.quad[0][0] = u8(230 - i * 60)
	}
	okf, why := fg.write_clip(path, {w = 64, h = 64, timescale = 1000, frames = frames[:], end_value = 400})
	must(okf, fmt.tprintf("fixture %s", why))
	defer _ = os.remove(path)

	fixture: gt.Fixture
	must(gt.init(&fixture) == .Ok, "gt init")
	defer _ = gt.destroy(&fixture)
	r := gt.renderer(&fixture)
	tp: gtext.Painter
	must(gtext.painter_init(&tp, r) == .None, "text painter")
	defer gtext.painter_destroy(&tp)
	painter: rp.Painter
	must(rp.painter_init(&painter, r, &tp, context.allocator) == .None, "rich painter")
	defer _ = rp.painter_destroy(&painter)

	font, fstatus := ty.named_font("Helvetica")
	must(fstatus == .Ok, "font")
	style := re.Style{
		font = {size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1, wrap = true, cursor = .Bar,
		foreground = {0, 0, 0, 1}, caret = {0, 0, 0, 1},
	}
	panel: re.Panel
	must(re.init(&panel, "Hello\n", nil, style) == .None, "panel init")
	defer _ = re.destroy(&panel)
	vp_full := re.Viewport{
		bounds = {10, 20, 600, 440}, clip = {10, 20, 600, 440}, focused = true,
		metrics = {width = 640, height = 480, scale = 1, pixel_w = 640, pixel_h = 480, revision = 1},
	}
	must(re.configure(&panel, vp_full, style).err == .None, "configure")
	ins_img := re.dispatch(&panel, {kind = .Insert_Element, media = rich.Image{src = "dot.png", alt = "dot"}})
	must(ins_img.changed, "insert image")
	ins_vid := re.dispatch(&panel, {kind = .Insert_Element, media = rich.Video{src = path}})
	must(ins_vid.changed, "insert video")
	must(re.layout(&panel) == .None, "layout")
	img_id: u64
	vid_id: u64
	for item in re.state(&panel).content.elements {
		if _, is_img := item.media.(rich.Image); is_img {img_id = item.id}
		if _, is_vid := item.media.(rich.Video); is_vid {vid_id = item.id}
	}
	must(img_id != 0 && vid_id != 0, "element ids")

	h: vh.Host
	must(vh.attach(&h, &panel, context.allocator) == .None, "vh attach")
	defer {
		for _ in 0 ..< 10000 {
			if vh.close(&h) != .Busy {break}
			time.sleep(time.Millisecond)
		}
	}
	must(vh.bind(&h, &painter, r) == .None, "vh bind")

	ref100, stride100 := ref_capture(path, 100)
	defer delete(ref100)
	ref300, stride300 := ref_capture(path, 300)
	defer delete(ref300)

	ctx := Ctx{h = &h, panel = &panel, fixture = &fixture, fallback = {draw = fallback_draw}, id = vid_id}

	wait_state(&h, vid_id, .Ready, "movie never Ready")
	slot, sok := slot_of(&panel, vid_id)
	must(sok, "video slot")

	// Play, then pause for a stable display.
	toggle_x := slot.x + 12
	toggle_y := slot.y + slot.height - 10
	// A play request can enter Loading before the first decoded frame.
	// Another toggle there cancels the pending play.
	toggle := re.Event{kind = .Down, x = toggle_x, y = toggle_y}
	must(re.dispatch(&panel, toggle).handled, "play dispatch")
	wait_state(&h, vid_id, .Playing, "never Playing")
	must(re.dispatch(&panel, toggle).handled, "pause dispatch")
	wait_state(&h, vid_id, .Paused, "never Paused")

	seek_to :: proc(ctx: ^Ctx, frac: f64, slot_index: u64, what: string) {
		slot, ok := slot_of(ctx.panel, ctx.id)
		must(ok, "slot for seek")
		x := slot.x + 24 + (slot.width - 24) * frac
		y := slot.y + slot.height - 10
		r := re.dispatch(ctx.panel, {kind = .Down, x = x, y = y})
		must(r.handled, "seek dispatch handled")
		wait_stamp_slot(ctx.h, ctx.id, slot_index, what)
	}

	// Trial 1: seek to frame 1 (100ms), publish, pixel-compare.
	seek_to(&ctx, 0.25, 1, "seek frame 1")
	slot, _ = slot_of(&panel, vid_id)
	px1, _ := encode_trial(&ctx, .Normal)
	defer delete(px1)
	check_content(px1, ref100, stride100, slot, "trial1")
	// Untouched clear corner (BACKGROUND as BGRA).
	corner := px(px1, 2, 2)
	must(abs(int(corner[0]) - 250) <= 1 && abs(int(corner[1]) - 247) <= 1 && abs(int(corner[2]) - 247) <= 1 && corner[3] == 255, "clear corner")
	// Ordinary image fallback quad present.
	img_slot, iok := slot_of(&panel, img_id)
	must(iok && img_slot.width > 4 && img_slot.height > 4, "ordinary image slot")
	{
		c := px(px1, int(img_slot.x + 2), int(img_slot.y + 2))
		must(abs(int(c[0]) - 51) <= 3 && abs(int(c[1]) - 230) <= 3 && abs(int(c[2]) - 26) <= 3, "image fallback pixel")
	}
	// Both media elements were inserted at the initial caret before Hello.
	text_top := int(slot.y + slot.height)
	must(text_top >= 20 && text_top + 20 <= 460, "visible text row")
	ink := 0
	for y in text_top ..< text_top + 20 {
		for x in 10 ..< 300 {
			p := px(px1, x, y)
			if int(p[0]) + int(p[1]) + int(p[2]) < 300 {ink += 1}
		}
	}
	must(ink > 20, "text ink")

	// Trial 2: seek to frame 3 (300ms), distinct published frame.
	seek_to(&ctx, 0.75, 3, "seek frame 3")
	slot, _ = slot_of(&panel, vid_id)
	px2, _ := encode_trial(&ctx, .Normal)
	defer delete(px2)
	check_content(px2, ref300, stride300, slot, "trial2")
	diff := 0
	n := 0
	strip: f64 = 20 if slot.width >= 48 && slot.height >= 32 else 0
	for yi := 0; yi < int(slot.height - strip); yi += 7 {
		for xi := 0; xi < int(slot.width); xi += 7 {
			a := px(px1, int(slot.x) + xi, int(slot.y) + yi)
			b := px(px2, int(slot.x) + xi, int(slot.y) + yi)
			for c in 0 ..< 3 {diff += abs(int(a[c]) - int(b[c]))}
			n += 3
		}
	}
	must(n > 0 && diff / n > 5, "seek frames must differ")

	// Repeated placement of the same paused frame publishes again.
	px3, t3 := encode_trial(&ctx, .Normal)
	delete(px3)
	_, _, _, stamp3, _ := vh.visual_snapshot(&h, vid_id)
	_ = t3
	must(stamp3.slot == 3, "repeated placement stamp")

	// Edit in flight: undo between commit and observation vetoes publish.
	seek_to(&ctx, 0.25, 1, "seek back frame 1")
	px4, _ := encode_trial(&ctx, .Edit_Midflight)
	delete(px4)
	redo := re.dispatch(&panel, {kind = .Key, key = "z", mods = {.Command, .Shift}})
	must(redo.changed, "redo")
	must(re.layout(&panel) == .None, "layout after redo")
	for _ in 0 ..< 10000 {
		pump(&h)
		if _, _, _, _, vok := vh.visual_snapshot(&h, vid_id); vok {break}
		time.sleep(time.Millisecond)
	}

	// Abandonment: proven discard retires without publish.
	_, _ = encode_trial(&ctx, .Abandon)

	// Scroll clipping: a cut viewport never paints video below the clip.
	ensure_decoded(&ctx)
	vp_cut := vp_full
	vp_cut.clip = {10, 20, 600, 220}
	vp_cut.metrics.revision += 1
	must(re.configure(&panel, vp_cut, style).err == .None, "configure cut")
	must(re.layout(&panel) == .None, "layout cut")
	for _ in 0 ..< 10000 {
		pump(&h)
		if re.state(&panel).current {break}
		time.sleep(time.Millisecond)
	}
	wait_decoded(&h, vid_id, "no decoded stamp for scroll trial")
	px5, _ := encode_trial(&ctx, .Normal)
	slot_cut, _ := slot_of(&panel, vid_id)
	below_y := int(slot_cut.y + slot_cut.height - 5)
	if below_y >= 240 && below_y < 480 {
		bp := px(px5, int(slot_cut.x + 10), below_y)
		must(abs(int(bp[0]) - 250) <= 1 && abs(int(bp[1]) - 247) <= 1 && abs(int(bp[2]) - 247) <= 1,
			fmt.tprintf("below-clip pixel must be clear, got %v", bp))
	}
	delete(px5)
	must(re.configure(&panel, vp_full, style).err == .None, "restore configure")
	must(re.layout(&panel) == .None, "restore layout")

	// Drained shutdown and close.
	for _ in 0 ..< 10000 {
		if vh.drive_shutdown(&h) != .Busy {break}
		time.sleep(time.Millisecond)
	}
	for _ in 0 ..< 10000 {
		if vh.close(&h) != .Busy {break}
		time.sleep(time.Millisecond)
	}
	must(h.media.self == nil, "media host drained on close")

	fmt.println("VIDEO_HOST_CONSUMER_OK")
}
