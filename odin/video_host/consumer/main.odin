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
import ev "../../editor_video"
import vs "../../video_source"
import pb "../../../vendor/gekko/pixel_buffer"

must :: proc(cond: bool, msg: string) {
	if !cond {
		fmt.eprintfln("VIDEO_HOST_CONSUMER_FAIL %s", msg)
		os.exit(1)
	}
}

// Stage markers go to stderr only (separate diagnostic lines): if a
// native crash ever recurs, the last marker localizes the trial
// instead of leaving a bare Metal-validation line in the log.
stage :: proc(name: string) {
	fmt.eprintfln("VIDEO_HOST_STAGE %s", name)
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

// Scroll back to the document top and settle to a current layout, so
// slot geometry for the clip trials is deterministic regardless of
// where earlier insert reveals left the scroll offset.
scroll_to_top :: proc(panel: ^re.Panel, h: ^vh.Host) {
	_ = re.dispatch(panel, {kind = .Scroll, x = 320, y = 240, dy = 1000000, precise = true})
	must(re.layout(panel) == .None, "layout scroll top")
	for _ in 0 ..< 10000 {
		pump(h)
		if re.state(panel).current {break}
		time.sleep(time.Millisecond)
	}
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

Trial_Mode :: enum {Normal, Edit_Midflight, Abandon, Remove_Midflight, GPU_Error}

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
	if mode == .Remove_Midflight {
		sel := re.dispatch(ctx.panel, {kind = .Key, key = "a", mods = {.Command}})
		must(sel.handled || sel.changed, "select all before removal")
		del := re.dispatch(ctx.panel, {kind = .Key, key = "backspace"})
		must(del.changed, "explicit removal between commit and observation")
		for item in re.state(ctx.panel).content.elements {
			must(item.id != ctx.id, "video element must be removed in flight")
		}
		must(re.layout(ctx.panel) == .None, "layout after removal")
	}
	sub := vh.drive_observe(ctx.h, ticket, .Submitted)
	must(sub.err == .None, fmt.tprintf("submitted err=%v", sub.err))
	must(gt.wait(&tr.work) == .Ok, "wait")
	if mode == .GPU_Error {
		// Post-issue GPU failure evidence: the attempt retires exactly
		// once, never publishes, and the preserved failure surfaces.
		term := vh.drive_observe(ctx.h, ticket, .Terminal_Error)
		if !term.retired {
			for _ in 0 ..< 10000 {
				term = vh.drive_observe(ctx.h, ticket, .Retry)
				if term.retired {break}
				time.sleep(time.Millisecond)
			}
		}
		must(term.retired && !term.publish && term.err == .GPU,
			fmt.tprintf("gpu error must retire unpublished with err GPU, got %v/%v/%v", term.retired, term.publish, term.err))
		must(re.frame_finished(ctx.panel, ticket.damage, false) == .None, "gpu error ack retains damage")
		px, st := gt.take_bgra(&tr.work, context.allocator)
		must(st == .Ok && len(px) == 640 * 480 * 4, "take_bgra gpu")
		rf.release(&tr)
		return px, ticket
	}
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
	// Explicit bounds guard: under -o:speed an unchecked index is a
	// native segfault with no diagnostic, here it is a named failure.
	if x < 0 || y < 0 || 4 * (640 * y + x) + 3 >= len(pixels) {
		must(false, "px out of bounds")
	}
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
	h:             ^vh.Host,
	id:            u64,
	ticks:         int,
	last_issue:    int,
	play_issues:   int,
	pause_issues:  int,
	seek_issues:   int,
	session:       u64,
	first:         u64,
	second:        u64,
	first_req:     u64,
	second_req:    u64,
	cur_stamp:     mp.Display_Stamp,
	have_cur:      bool,
	have_first:    bool,
	have_second:   bool,
	seek_issued:   bool,
	focused_ticks: int,
	rec_ticks:     int,
	publish_ticks: int,
	last_state:    int,
	start:         time.Tick,
	start_set:     bool,
	focus_tick:    time.Tick,
	focus_set:     bool,
}

live_service :: proc(user: rawptr, view: re.Service_View) -> re.Service_Action {
	ctx := (^Live_Ctx)(user)
	if ctx == nil || ctx.h == nil {
		return {kind = .Close}
	}
	ctx.ticks += 1
	// Monotonic deadlines, not a tick count: service ticks arrive on
	// the 20ms timer regardless of focus, so a tick budget can expire
	// almost entirely unfocused (retry-22 diag: 2001 ticks, only 22
	// focused, play issued once, pause/seek never offered, clip ran
	// to Ended). The absolute deadline bounds the focus-never-arrives
	// case; the focused deadline bounds time after focus first
	// arrives. Both stay inside the supervisor's 60s live budget and
	// the live_main progress loop.
	now := time.tick_now()
	if !ctx.start_set {
		ctx.start = now
		ctx.start_set = true
	}
	if view.focused && !ctx.focus_set {
		ctx.focus_tick = now
		ctx.focus_set = true
	}
	if time.tick_since(ctx.start) > 40 * time.Second {
		return {kind = .Close}
	}
	if ctx.focus_set && time.tick_since(ctx.focus_tick) > 25 * time.Second {
		return {kind = .Close}
	}
	// Playback state comes from the offered Service_View snapshot
	// (copied under the callback guard), never a live visual lookup.
	state: rich.Playback_State
	rec_found := false
	for ci in 0 ..< view.control_count {
		if view.controls[ci].id == ctx.id {
			state = view.controls[ci].state
			rec_found = true
			break
		}
	}
	if view.focused {ctx.focused_ticks += 1}
	if rec_found {
		ctx.rec_ticks += 1
		ctx.last_state = int(state)
	}
	// Record terminal publications before returning any action.
	// Publication itself only occurs for a stamp stable enough to
	// copy, so any published stamp is genuine evidence; the seek
	// gates below (not the offered playback state) keep a
	// free-running Playing frame from masquerading as the seek
	// result: the second stamp additionally requires an issued
	// seek Down and a new request_gen on a distinct slot. (In
	// speed mode a Playing frame can publish a different slot
	// under the play job's request_gen before the pause lands;
	// counting it as the seek result shared first_req ==
	// second_req. Gating promotion on the offered Paused state
	// instead starved recording entirely whenever the pause
	// toggle had not yet landed, closing with no stamps at all.)
	frame := vh.last_frame(ctx.h)
	for place in frame.places[:frame.place_count] {
		if !frame.publish || place.id != ctx.id {continue}
		stamp := place.stamp
		if stamp.session_id == 0 {continue}
		ctx.publish_ticks += 1
		if !ctx.have_first {
			ctx.session = stamp.session_id
			ctx.first = stamp.slot
			ctx.first_req = stamp.id.request_gen
			ctx.have_first = true
		} else if !ctx.have_second && ctx.seek_issued && stamp.session_id == ctx.session && stamp.slot != ctx.first && stamp.id.request_gen != ctx.first_req {
			ctx.second = stamp.slot
			ctx.second_req = stamp.id.request_gen
			ctx.have_second = true
		}
		if stamp.session_id == ctx.session {
			ctx.cur_stamp = stamp
			ctx.have_cur = true
		}
	}
	if ctx.have_second {
		return {kind = .Close}
	}
	if !rec_found || !view.focused || !view.current {
		return {kind = .Continue}
	}
	// Two ticks (40ms) between issues: a dispatched Down changes the
	// playback state synchronously, so the next offered snapshot
	// already reflects it and re-issue cannot double-toggle; a
	// dropped Down is retried promptly instead of after 100ms.
	if ctx.ticks - ctx.last_issue < 2 {
		return {kind = .Continue}
	}
	for ci in 0 ..< view.control_count {
		rec := view.controls[ci]
		if rec.id != ctx.id {continue}
		toggle_x := rec.slot_rect.x + 12
		toggle_y := rec.slot_rect.y + rec.slot_rect.height - 10
		// Never offer a Down outside the effective clip: validation
		// refuses it as Invalid and fails the host, instead of the
		// drop-and-reissue path a stale Down takes. Wait for
		// geometry that actually contains the control strip.
		toggle_in_clip := toggle_x >= rec.clip.x && toggle_x < rec.clip.x + rec.clip.width &&
			toggle_y >= rec.clip.y && toggle_y < rec.clip.y + rec.clip.height
		if !ctx.have_first {
			// Play from Ready (or restart from Ended with no stamp
			// yet), then pause while Playing; a Paused display
			// publishes the first stamp on a later tick.
			if state == .Ready || state == .Ended {
				if !toggle_in_clip || ctx.play_issues >= 300 {return {kind = .Continue}}
				ctx.play_issues += 1
				ctx.last_issue = ctx.ticks
				return {kind = .Down, x = toggle_x, y = toggle_y}
			}
			if state == .Playing {
				if !toggle_in_clip || ctx.pause_issues >= 300 {return {kind = .Continue}}
				ctx.pause_issues += 1
				ctx.last_issue = ctx.ticks
				return {kind = .Down, x = toggle_x, y = toggle_y}
			}
			return {kind = .Continue}
		}
		// Seek to a frame time distinct from the first slot. Track
		// fractions map to slots at 100ms per slot over the 2000ms
		// live fixture: 0.25 -> slot 5 and 0.75 -> slot 15.
		target_frac: f64 = 0.75
		if ctx.first >= 15 {
			target_frac = 0.25
		}
		if state == .Playing {
			// Pause first so the seek lands on a stable stamp.
			if !toggle_in_clip || ctx.pause_issues >= 300 {return {kind = .Continue}}
			ctx.pause_issues += 1
			ctx.last_issue = ctx.ticks
			return {kind = .Down, x = toggle_x, y = toggle_y}
		}
		if state == .Ready || state == .Ended {
			// Restart an ended (or ready) session; the next ticks
			// pause it, then seek from the stable Paused display.
			if !toggle_in_clip || ctx.play_issues >= 300 {return {kind = .Continue}}
			ctx.play_issues += 1
			ctx.last_issue = ctx.ticks
			return {kind = .Down, x = toggle_x, y = toggle_y}
		}
		if state != .Paused {
			return {kind = .Continue}
		}
		seek_x := rec.slot_rect.x + 24 + (rec.slot_rect.width - 24) * target_frac
		seek_in_clip := seek_x >= rec.clip.x && seek_x < rec.clip.x + rec.clip.width &&
			toggle_y >= rec.clip.y && toggle_y < rec.clip.y + rec.clip.height
		if !seek_in_clip || ctx.seek_issues >= 300 {return {kind = .Continue}}
		ctx.seek_issues += 1
		ctx.last_issue = ctx.ticks
		ctx.seek_issued = true
		return {kind = .Down, x = seek_x, y = toggle_y}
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
	// A sufficiently long clip (design.md §27): 20 frames at 100ms
	// spacing, 2000ms duration. The earlier 400ms fixture raced the
	// 20ms service ticks in speed mode — playback reached Ended
	// before the pause/seek Downs could land (retry-22 diag:
	// play=1 pause=0 seek=0 last_state=Ended). Two seconds of
	// playback leaves ample focused ticks for play -> pause -> seek.
	frames: [20]fg.Frame_Spec
	for &fr, i in frames {
		fr = {pts_value = i64(i) * 100, quad = {{230, 30, 30}, {30, 200, 30}, {30, 30, 230}, {230, 230, 30}}, marker = {30, 230, 230}}
		// Distinct content prevents a stale texture from passing a seek check.
		fr.quad[0][0] = u8(230 - i * 10)
	}
	okf, why := fg.write_clip(path, {w = 64, h = 64, timescale = 1000, frames = frames[:], end_value = 2000})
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
	for _ in 0 ..< 45000 {
		if out.status == .Done {break}
		must(out.status == .Pending, fmt.tprintf("live run status %v", out.status))
		time.sleep(time.Millisecond)
		out = vh.progress(&h)
	}
	must(out.status == .Done, "live run never Done")
	must(!out.timed_out, "live run timed out")
	if !ctx.have_first || !ctx.have_second || ctx.second_req == ctx.first_req {
		fmt.eprintfln("VIDEO_HOST_LIVE_DIAG ticks=%d focused=%d rec=%d publishes=%d play=%d pause=%d seek=%d last_state=%d seek_issued=%v have_first=%v have_second=%v status=%v host_err=%v timed_out=%v submitted=%d finished=%d failed=%d",
			ctx.ticks, ctx.focused_ticks, ctx.rec_ticks, ctx.publish_ticks,
			ctx.play_issues, ctx.pause_issues, ctx.seek_issues, ctx.last_state,
			ctx.seek_issued, ctx.have_first, ctx.have_second,
			out.status, out.host_err, out.timed_out,
			out.result.gpu.submitted, out.result.gpu.finished, out.result.gpu.failed)
	}
	must(ctx.second_req != ctx.first_req,
		fmt.tprintf("live seek must carry a new request_gen first=%d second=%d", ctx.first_req, ctx.second_req))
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
	poster_path := fmt.tprintf("%s-poster", path)
	ins_vid := re.dispatch(&panel, {kind = .Insert_Element, media = rich.Video{src = path, poster = {true, poster_path}}})
	must(ins_vid.changed, "insert video")
	must(re.layout(&panel) == .None, "layout")
	img_id: u64
	vid_id: u64
	for item in re.state(&panel).content.elements {
		if _, is_img := item.media.(rich.Image); is_img {img_id = item.id}
		if _, is_vid := item.media.(rich.Video); is_vid {vid_id = item.id}
	}
	must(img_id != 0 && vid_id != 0, "element ids")

	poster_thumb: ev.Thumbnail
	poster_thumb.width = 2
	poster_thumb.height = 2
	for i in 0 ..< 4 {poster_thumb.cells[i] = {255, 0, 255, 255}}
	posters := []ev.Preloaded_Poster{{path = poster_path, image = &poster_thumb}}

	h: vh.Host
	must(vh.attach(&h, &panel, context.allocator, {}, {}, posters) == .None, "vh attach")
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

	stage("poster")
	// Preloaded poster: before any play/seek there is no decoded
	// stamp, so the content region must show the poster pixels.
	px0, _ := encode_trial(&ctx, .Normal)
	{
		c := px(px0, int(slot.x + slot.width / 2), int(slot.y + slot.height / 4))
		must(abs(int(c[0]) - 255) <= 2 && abs(int(c[1]) - 0) <= 2 && abs(int(c[2]) - 255) <= 2,
			fmt.tprintf("poster pixel must be magenta, got %v", c))
	}
	delete(px0)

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

	stage("seek_frames")
	// Trial 1: seek to frame 1 (100ms), publish, pixel-compare.
	seek_to(&ctx, 0.25, 1, "seek frame 1")
	slot, _ = slot_of(&panel, vid_id)
	px1, tk1 := encode_trial(&ctx, .Normal)
	defer delete(px1)
	check_content(px1, ref100, stride100, slot, "trial1")
	// Controls strip base color below the seek track.
	{
		sc := px(px1, int(slot.x + 60), int(slot.y + slot.height - 2))
		must(abs(int(sc[0]) - 38) <= 3 && abs(int(sc[1]) - 28) <= 3 && abs(int(sc[2]) - 23) <= 3,
			fmt.tprintf("controls strip pixel, got %v", sc))
	}
	// Stale settlement: a fabricated ticket and a duplicate terminal
	// observation on the retired ticket are both refused as Stale.
	{
		bad_tk := tk1
		bad_tk.seq += 999
		sr := vh.drive_observe(&h, bad_tk, .Terminal_Ok)
		must(sr.err == .Stale && !sr.retired, fmt.tprintf("stale ticket must be refused, got %v", sr.err))
		dup := vh.drive_observe(&h, tk1, .Terminal_Ok)
		must(dup.err == .Stale && !dup.retired, fmt.tprintf("duplicate terminal must be refused, got %v", dup.err))
	}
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

	stage("occluder")
	// Occluding sibling: flow layout stacks block media disjointly, so a
	// later sibling can cover the video only if its plan rect overlaps
	// the video rect. Move the occluder image's raw+published plan rects
	// onto the video control strip (the same slices production paint and
	// press consume), then prove on the same command that the foreground
	// sibling wins the covered pixels and that a Down on the covered
	// toggle does not toggle playback. Geometry is restored afterwards
	// and the occluder undone so later trials keep their layout.
	{
		must(re.dispatch(&panel, {kind = .Insert_Element, media = rich.Image{src = "occ.png", alt = "occ"}}).changed, "insert occluder image")
		must(re.layout(&panel) == .None, "layout occluder")
		occ_id: u64
		for item in re.state(&panel).content.elements {
			if im, is_img := item.media.(rich.Image); is_img && im.src == "occ.png" {occ_id = item.id}
		}
		must(occ_id != 0, "occluder id")
		// Pump to a current layout before querying slots: slot_of
		// reads re.view, which reports not-live (a zero rect) while
		// the insert is still settling.
		for _ in 0 ..< 10000 {
			pump(&h)
			if re.state(&panel).current {break}
			time.sleep(time.Millisecond)
		}
		main_slot, mpre_ok := slot_of(&panel, vid_id)
		must(mpre_ok, "main slot live for occluder trial")
		plan_view, plan_live := re.view(&panel)
		must(plan_live, "plan live for occluder trial")
		origin := [2]f64{panel.vp.bounds.x, panel.vp.bounds.y}
		occ_raw, occ_pub := -1, -1
		for raw, i in plan_view.raw_media {
			if raw.id == occ_id {occ_raw = i}
		}
		for pub, i in plan_view.media {
			if pub.id == occ_id {occ_pub = i}
		}
		must(occ_raw >= 0 && occ_pub >= 0, "occluder plan rects")
		saved_raw := plan_view.raw_media[occ_raw].rect
		saved_pub := plan_view.media[occ_pub].rect
		target := saved_raw
		target.x = i32(main_slot.x - origin[0])
		target.y = i32(main_slot.y + main_slot.height - 20 - origin[1])
		target.w = 120
		target.h = 20
		plan_view.raw_media[occ_raw].rect = target
		plan_view.media[occ_pub].rect = target
		px8, _ := encode_trial(&ctx, .Normal)
		// Foreground wins inside the overlap; the uncovered strip and
		// the decoded content still match the paused frame 3 resident.
		cov := px(px8, int(main_slot.x) + 30, int(main_slot.y + main_slot.height) - 10)
		must(abs(int(cov[0]) - 51) <= 3 && abs(int(cov[1]) - 230) <= 3 && abs(int(cov[2]) - 26) <= 3,
			fmt.tprintf("occluder foreground pixel, got %v", cov))
		unc := px(px8, int(main_slot.x) + 250, int(main_slot.y + main_slot.height) - 2)
		must(abs(int(unc[0]) - 38) <= 3 && abs(int(unc[1]) - 28) <= 3 && abs(int(unc[2]) - 23) <= 3,
			fmt.tprintf("uncovered controls strip pixel, got %v", unc))
		check_content(px8, ref300, stride300, main_slot, "occluder-main-video")
		delete(px8)
		// Hit occlusion: a Down on the covered toggle must not toggle.
		// The press walk sees the occluding image first and does not
		// handle the press, so the Down falls through to caret
		// selection; the resulting generation change revokes the
		// resident (visual_snapshot reports !ok/Unloaded) until it is
		// re-admitted under the new layout. A toggle that did land
		// would instead keep the live resident and show Playing
		// during the settle pumps. Poll boundedly: fail iff Playing
		// is ever observed, pass once the resident is live again in
		// any non-Playing state (Paused if it survived, Ready if it
		// was replaced after the fall-through).
		covered_down := re.Event{kind = .Down, x = main_slot.x + 12, y = main_slot.y + main_slot.height - 10}
		_ = re.dispatch(&panel, covered_down)
		covered_ok := false
		st_cov: rich.Playback_State
		ok_cov := false
		for cov_i in 0 ..< 10000 {
			pump(&h)
			st_cov, _, _, _, ok_cov = vh.visual_snapshot(&h, vid_id)
			if ok_cov && st_cov == .Playing {
				must(false, "covered toggle must not toggle")
			}
			if cov_i >= 50 && ok_cov && st_cov != .Unloaded {
				covered_ok = true
				break
			}
			if !ok_cov {
				// Resident revoked by the fall-through caret move:
				// rebuild layout so it can be re-admitted.
				_ = re.layout(&panel)
			}
			time.sleep(time.Millisecond)
		}
		must(covered_ok, fmt.tprintf("covered toggle must not toggle, state=%v ok=%v", st_cov, ok_cov))
		// Restore the real geometry; the same Down now toggles again.
		// The settle poll above rebuilds layout while the resident is
		// revoked, which frees and reallocates the plan slices cached
		// in plan_view: writing the saved rects through those stale
		// slices is a use-after-free (the speed-mode segfault: in
		// -o:none it happened to survive, in -o:speed the freed
		// backing is reused and corrupts the heap). Settle to a
		// current layout, re-query the view, and re-find the
		// occluder indices by id before restoring.
		for _ in 0 ..< 10000 {
			pump(&h)
			if re.state(&panel).current {break}
			time.sleep(time.Millisecond)
		}
		fresh_view, fresh_live := re.view(&panel)
		must(fresh_live, "plan live for occluder restore")
		occ_raw2, occ_pub2 := -1, -1
		for raw2, i2 in fresh_view.raw_media {
			if raw2.id == occ_id {occ_raw2 = i2}
		}
		for pub2, i2 in fresh_view.media {
			if pub2.id == occ_id {occ_pub2 = i2}
		}
		must(occ_raw2 >= 0 && occ_pub2 >= 0, "occluder plan rects for restore")
		fresh_view.raw_media[occ_raw2].rect = saved_raw
		fresh_view.media[occ_pub2].rect = saved_pub
		must(re.layout(&panel) == .None, "layout after occluder restore")
		for _ in 0 ..< 10000 {
			pump(&h)
			if re.state(&panel).current {break}
			time.sleep(time.Millisecond)
		}
		must(re.dispatch(&panel, covered_down).handled, "uncovered toggle after restore")
		wait_state(&h, vid_id, .Playing, "uncovered toggle never played")
		must(re.dispatch(&panel, covered_down).handled, "pause after uncovered toggle")
		wait_state(&h, vid_id, .Paused, "never re-paused after occluder trial")
		must(re.dispatch(&panel, {kind = .Key, key = "z", mods = {.Command}}).changed, "undo occluder")
		must(re.layout(&panel) == .None, "layout after occluder undo")
		for _ in 0 ..< 10000 {
			pump(&h)
			if re.state(&panel).current {break}
			time.sleep(time.Millisecond)
		}
	}

	stage("edit_abandon")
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

	stage("second_unsupported")
	// Repeated source with a distinct ID: a second element over the
	// same file gets its own resident, transport and decoded stamp.
	{
		must(re.dispatch(&panel, {kind = .Insert_Element, media = rich.Video{src = path}}).changed, "insert second video")
		must(re.layout(&panel) == .None, "layout second video")
		vid2_id: u64
		for item in re.state(&panel).content.elements {
			if _, is_vid := item.media.(rich.Video); is_vid && item.id != vid_id {vid2_id = item.id}
		}
		must(vid2_id != 0 && vid2_id != vid_id, "second video distinct id")
		ctx2 := ctx
		ctx2.id = vid2_id
		wait_state(&h, vid2_id, .Ready, "second movie never Ready")
		slot2, sok2 := slot_of(&panel, vid2_id)
		must(sok2, "second video slot")
		tog2 := re.Event{kind = .Down, x = slot2.x + 12, y = slot2.y + slot2.height - 10}
		must(re.dispatch(&panel, tog2).handled, "second play dispatch")
		wait_state(&h, vid2_id, .Playing, "second never Playing")
		must(re.dispatch(&panel, tog2).handled, "second pause dispatch")
		wait_state(&h, vid2_id, .Paused, "second never Paused")
		seek_to(&ctx2, 0.25, 1, "second seek frame 1")
		slot2, _ = slot_of(&panel, vid2_id)
		px6, _ := encode_trial(&ctx2, .Normal)
		check_content(px6, ref100, stride100, slot2, "second-video")
		delete(px6)
		_, _, _, stamp2, ok2 := vh.visual_snapshot(&h, vid2_id)
		must(ok2 && stamp2.slot == 1 && stamp2.session_id != 0, "second video decoded stamp")
	}

	// Unsupported video: fallback paint is matte plus controls with
	// no decoded or poster content pixels.
	{
		must(re.dispatch(&panel, {kind = .Insert_Element, media = rich.Video{src = "/nonexistent/video-host-nope.mov"}}).changed, "insert unsupported video")
		must(re.layout(&panel) == .None, "layout unsupported")
		bad_id: u64
		for item in re.state(&panel).content.elements {
			if v, is_vid := item.media.(rich.Video); is_vid && v.src == "/nonexistent/video-host-nope.mov" {bad_id = item.id}
		}
		must(bad_id != 0, "unsupported id")
		for _ in 0 ..< 10000 {
			pump(&h)
			break
		}
		px7, _ := encode_trial(&ctx, .Normal)
		bad_slot, bok := slot_of(&panel, bad_id)
		must(bok, "unsupported slot")
		mc := px(px7, int(bad_slot.x + bad_slot.width / 2), int(bad_slot.y + bad_slot.height / 4))
		must(abs(int(mc[0]) - 20) <= 3 && abs(int(mc[1]) - 14) <= 3 && abs(int(mc[2]) - 10) <= 3,
			fmt.tprintf("unsupported matte pixel, got %v", mc))
		sc := px(px7, int(bad_slot.x + 60), int(bad_slot.y + bad_slot.height - 2))
		must(abs(int(sc[0]) - 38) <= 3 && abs(int(sc[1]) - 28) <= 3 && abs(int(sc[2]) - 23) <= 3,
			fmt.tprintf("unsupported controls pixel, got %v", sc))
		delete(px7)
	}

	stage("scroll_trials")
	// Scroll clipping: a cut viewport never paints video below the
	// clip. Scroll to the top first so the main slot geometry is
	// deterministic after the later insert reveals.
	scroll_to_top(&panel, &h)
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
	must(below_y >= 240 && below_y < 480, fmt.tprintf("clipped slot must extend below clip, below_y=%d", below_y))
	{
		bp := px(px5, int(slot_cut.x + 10), below_y)
		must(abs(int(bp[0]) - 250) <= 1 && abs(int(bp[1]) - 247) <= 1 && abs(int(bp[2]) - 247) <= 1,
			fmt.tprintf("below-clip pixel must be clear, got %v", bp))
	}
	delete(px5)
	must(re.configure(&panel, vp_full, style).err == .None, "restore configure")
	must(re.layout(&panel) == .None, "restore layout")

	// Negative-origin clipping: shifting the viewport origin above
	// the framebuffer paints only the visible part of the frame,
	// with source rows offset by the negative origin. From the
	// document top the main slot starts at y=220 (the 200-tall
	// leading image plus the 20pt origin), so a 320pt shift puts
	// its top above the frame while its lower half stays visible
	// for the pixel comparison.
	scroll_to_top(&panel, &h)
	ensure_decoded(&ctx)
	vp_neg := vp_full
	vp_neg.bounds.y -= 320
	vp_neg.clip.y -= 320
	vp_neg.metrics.revision += 1
	must(re.configure(&panel, vp_neg, style).err == .None, "configure negative origin")
	must(re.layout(&panel) == .None, "layout negative origin")
	for _ in 0 ..< 10000 {
		pump(&h)
		if re.state(&panel).current {break}
		time.sleep(time.Millisecond)
	}
	wait_decoded(&h, vid_id, "no decoded stamp for negative-origin trial")
	slot_neg, nok := slot_of(&panel, vid_id)
	must(nok && slot_neg.y < 0, fmt.tprintf("negative-origin slot must start above frame, y=%v", slot_neg.y))
	px9, _ := encode_trial(&ctx, .Normal)
	check_content(px9, ref100, stride100, slot_neg, "negative-origin")
	delete(px9)
	must(re.configure(&panel, vp_full, style).err == .None, "restore configure neg")
	must(re.layout(&panel) == .None, "restore layout neg")

	stage("midflight_trials")
	// Post-issue GPU error evidence retires unpublished (see
	// encode_trial .GPU_Error) and surfaces .GPU.
	ensure_decoded(&ctx)
	px10, _ := encode_trial(&ctx, .GPU_Error)
	delete(px10)

	// Explicit removal in flight: deleting the whole document
	// between commit and observation vetoes publication.
	px11, _ := encode_trial(&ctx, .Remove_Midflight)
	delete(px11)

	stage("shutdown")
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

	// Counter balance: every retained pixel-buffer input/command and
	// wrapper/upload was released, and no video-source scratch or
	// ticket remains live after drained close. Upload leases are the
	// checked copy path for sources without an IOSurface; AVFoundation
	// frames here are IOSurface-backed and take the zero-copy wrapper
	// path, so upload_made legitimately stays 0 while input/command/
	// wrapper counts prove frames actually flowed and balanced.
	{
		pc := pb.counters()
		must(pc.input_retained == pc.input_released && pc.input_retained > 0,
			fmt.tprintf("pb input balance %d/%d", pc.input_retained, pc.input_released))
		must(pc.command_retained == pc.command_released && pc.command_retained > 0,
			fmt.tprintf("pb command balance %d/%d", pc.command_retained, pc.command_released))
		must(pc.wrapper_made == pc.wrapper_released && pc.wrapper_made > 0,
			fmt.tprintf("pb wrapper balance %d/%d", pc.wrapper_made, pc.wrapper_released))
		must(pc.upload_made == pc.upload_released,
			fmt.tprintf("pb upload balance %d/%d", pc.upload_made, pc.upload_released))
		vc := vs.counters()
		must(vc.scratch_live == 0 && vc.tickets_live == 0 && vc.upload_live_bytes == 0 &&
			vc.scratch_allocs == vc.scratch_frees &&
			vc.controls_made == vc.controls_freed &&
			vc.consumer_acquires == vc.consumer_drops,
			fmt.tprintf("vs live balance scratch=%d tickets=%d allocs=%d/%d controls=%d/%d acquires=%d/%d",
				vc.scratch_live, vc.tickets_live, vc.scratch_allocs, vc.scratch_frees,
				vc.controls_made, vc.controls_freed, vc.consumer_acquires, vc.consumer_drops))
	}

	fmt.println("VIDEO_HOST_CONSUMER_OK")
}
