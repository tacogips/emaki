#+build darwin
// Real workspace, real AVFoundation and real Metal commands, with no visible
// window. `offscreen` drives the public window hooks on gputest commands and
// reads pixels back. `cocoa` runs the unattended Gekko window.
//
// usage: native (offscreen|cocoa) <existing empty directory>
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import NS "core:sys/darwin/Foundation"
import host "emaki:workspace_host"
import wv "emaki:workspace_host/video"
import re "emaki:rich_editor"
import rm "emaki:rich"
import sw "emaki:strip_window"
import sc "emaki:sprite_cache"
import strip "emaki:strip"
import mp "emaki:media_playback"
import fg "emaki:media_playback/fixture_gen"
import gm "../../../../vendor/gekko/gpu"
import gt "../../../../vendor/gekko/gputest"
import text "../../../../vendor/gekko/text"
import win "../../../../vendor/gekko/window"

BOUND :: 5 * time.Second
// Less than half the step between frame grays, so a match names one frame.
GRAY_TOLERANCE :: 11
// The seek track runs from 24 points into the movie slot to its right edge, and
// the pane border clips the outer host.VIDEO_BORDER points. A press is a control
// press only inside the clip, so (width-24)*(1-END_SEEK) must exceed the border.
// `press` checks this. 0.99 of the 1000 ms movie seeks to 990 ms, in frame 9.
END_SEEK :: 0.99

// The declared top-left gray of fixture frame `i`.
frame_gray :: proc(i: int) -> int {
	return 20 + 24*i
}

check :: proc(ok: bool, what: string, loc := #caller_location) {
	if !ok {
		fmt.eprintfln("FAIL %s at %v", what, loc)
		os.exit(1)
	}
}

// Ten 100x60 frames at 100 ms. The top-left gray level names the frame. The
// other quadrants are green, blue and red, so orientation errors are visible.
write_fixture :: proc(path: string) {
	frames: [10]fg.Frame_Spec
	for &f, i in frames {
		g := u8(frame_gray(i))
		f = {pts_value = i64(100*i), quad = {{g, g, g}, {0, 255, 0}, {0, 0, 255}, {255, 0, 0}}, marker = {255, 255, 0}}
	}
	ok, why := fg.write_clip(path, {w = 100, h = 60, timescale = 1000, frames = frames[:], end_value = 1000})
	check(ok, why)
}

specs :: proc() -> [2]host.Pane_Spec {
	half := strip.proportion(1, 2)
	return {
		{kind = .Code, title = "Code", width = half, code_text = "let a = 1;\n"},
		{kind = .Rich, title = "Rich", width = half, rich_text = "Top\nBelow"},
	}
}

Mode :: enum {Commit, Discard, Undo_In_Flight}

Drive :: struct {
	ws:   ^host.Workspace,
	f:    ^gt.Fixture,
	m:    win.Metrics,
	seq:  u32,
	now:  u64,
	mode: Mode, // applies to the next turn that appends a region
	px:   []u8, // last committed frame, BGRA
	cover: bool, // draw a later quad over the next visible movie
	// Stamps of published regions, recorded as each region retires. Service may
	// replace the placement in the same turn, so a poll afterwards can miss one.
	appended, first, last: mp.Display_Stamp,
}

mount :: proc(d: ^Drive) -> ^wv.Mount {
	return host.video_mounted(d.ws)
}

rich_pane :: proc(ws: ^host.Workspace) -> (^host.Pane_Box, u64) {
	for b, i in ws.boxes[:ws.nboxes] {
		if b.kind == .Rich {return b, ws.dec_keys[i]}
	}
	return nil, 0
}

turn :: proc(d: ^Drive) {
	NS.scoped_autoreleasepool()
	app := d.ws.app
	h := &app.host
	d.now += 100
	d.seq += 1
	target := sw.target_of(sw.metrics_in(d.m))
	color: gt.Color
	check(gt.make_color(d.f, &color, target.pixels, .Private) == .Ok, "color")
	defer gt.release_color(&color)
	k: gt.Command
	check(gt.begin(d.f, &k, &color, target.pixels) == .Ok, "command")
	published := mount(d).counts.published
	committed := false
	defer {
		if committed {gt.close(&k)} else {gt.discard(&k)}
	}
	defer {
		host.video_service(d.ws)
		if mount(d).counts.published > published {
			if d.first == {} {d.first = d.appended}
			d.last = d.appended
		}
		check(!d.ws.failed && !h.failed, "workspace healthy")
	}
	pass, status := gt.pass(&k, .Clear)
	check(status == .Ok && host.workspace_metrics(d.ws, d.m), "pass")
	cmd := gt.handle(&k)
	check(host.frame_begin(d.ws, cmd, pass, app.renderer, &app.tp, target, d.m, -1, d.seq), "frame")
	if host.video_gate(d.ws, app.renderer) {
		host.frame_end(d.ws)
		return
	}
	sw.host_damage(h)
	attempt, idx := sw.host_begin_attempt(h, d.now, d.seq, sw.metrics_in(d.m))
	if attempt != .Go {
		host.frame_end(d.ws)
		check(attempt != .Failed, "attempt")
		return
	}
	d.ws.frame.slot = idx
	check(sw.host_encode_slot(h, idx, app.renderer, &app.tp, cmd, pass, target) && sw.host_encoded(h, idx), "encode")
	inc := h.slots[idx].inc
	sw.host_end_attempt(h, d.now)
	host.frame_end(d.ws)
	covering := false
	if d.cover {
		if _, shown := wv.candidate(mount(d)); shown {
			// A later slot item, as an overlay drawn after the Rich pane would be.
			list := &h.slots[idx].list
			all := gm.Rect{0, 0, d.m.width, d.m.height}
			append(&list.quads, gm.Quad{bounds = all, clip = all})
			append(&list.items, sw.Item{kind = .Quad, index = len(list.quads)-1})
			covering = true
		}
	}
	before := mount(d).counts.regions
	token, _ := wv.placement(mount(d))
	if host.video_append(d.ws, app.renderer, cmd, pass, idx) {
		sw.host_reconcile(h, d.seq-1)
		return
	}
	if covering {
		check(mount(d).counts.regions == before, "later foreground suppresses the movie")
		d.cover = false
	}
	mode := Mode.Commit
	if mount(d).counts.regions > before {
		mode, d.mode = d.mode, .Commit
		d.appended = token.stamp
	}
	if mode == .Discard {
		sw.host_reconcile(h, d.seq-1)
		return
	}
	check(gt.stage_bgra(&k, target.pixels) == .Ok, "stage")
	check(gt.commit(&k) == .Ok, "commit")
	committed = true
	if mode == .Undo_In_Flight {
		b, _ := rich_pane(d.ws)
		check(re.dispatch(&b.panel, {kind = .Key, key = "z", mods = {.Command}}).changed, "undo in flight")
	}
	started := time.tick_now()
	st := gt.poll(&k)
	for st == .Pending {
		check(time.tick_since(started) < BOUND, "GPU completion")
		time.sleep(100*time.Microsecond)
		st = gt.poll(&k)
	}
	sw.host_reconcile(h, d.seq)
	check(sw.host_complete(h, idx, inc, st == .Ok) == .Done && st == .Ok, "complete")
	px, result := gt.take_bgra(&k)
	check(result == .Ok, "readback")
	delete(d.px)
	d.px = px
}

current :: proc(d: ^Drive) -> bool {
	_, ok := wv.placement(mount(d))
	return ok
}

// Bounded wait for an observable state.
until :: proc(d: ^Drive, ready: proc(d: ^Drive, floor: u64) -> bool, floor: u64, what: string, loc := #caller_location) {
	started := time.tick_now()
	for {
		turn(d)
		if ready(d, floor) {return}
		if time.tick_since(started) >= BOUND {
			fmt.eprintfln("last state: current=%v working=%v demand=%v counts=%v",
			              current(d), wv.working(mount(d)), wv.needs_service(mount(d)), mount(d).counts)
			for &r in mount(d).host.residents {
				if r.key.state == .Live {fmt.eprintfln("session: %v", mp.snapshot(&r.session))}
			}
			check(false, what, loc)
		}
		time.sleep(2*time.Millisecond)
	}
}

settled :: proc(d: ^Drive, _: u64) -> bool {
	return current(d) && !wv.working(mount(d)) && !wv.needs_service(mount(d))
}
// The controls accept input. No frame has to be decoded yet.
ready :: proc(d: ^Drive, _: u64) -> bool {
	_, shown := wv.control_slot(mount(d))
	return shown && !wv.working(mount(d)) && !wv.needs_service(mount(d))
}
first_published :: proc(d: ^Drive, _: u64) -> bool {
	return d.first != {}
}
advanced :: proc(d: ^Drive, _: u64) -> bool {
	return d.last != d.first
}
published_past :: proc(d: ^Drive, floor: u64) -> bool {
	return current(d) && mount(d).counts.published > floor
}
abandoned_past :: proc(d: ^Drive, floor: u64) -> bool {
	return mount(d).counts.abandoned > floor
}
broken :: proc(d: ^Drive, _: u64) -> bool {
	return wv.failed(mount(d))
}
regions_past :: proc(d: ^Drive, floor: u64) -> bool {
	return mount(d).counts.regions > floor
}

movies :: proc(ws: ^host.Workspace) -> (n: int) {
	b, _ := rich_pane(ws)
	for el in re.state(&b.panel).content.elements {
		if _, movie := el.media.(rm.Video); movie {n += 1}
	}
	return
}
inserted :: proc(d: ^Drive, _: u64) -> bool {
	return movies(d.ws) == 1
}

// Click the control row. A negative fraction toggles play and pause.
press :: proc(d: ^Drive, fraction := -1.0) {
	started := time.tick_now()
	// A paused seek disables the controls until its frame is decoded.
	for {
		if _, shown := wv.control_slot(mount(d)); shown && (current(d) || ready(d, 0)) {break}
		turn(d)
		check(time.tick_since(started) < BOUND, "controls before press")
		time.sleep(2*time.Millisecond)
	}
	slot, _ := wv.control_slot(mount(d))
	x, y := slot.x+12, slot.y+slot.height-10
	if fraction >= 0 {x = slot.x+24+(slot.width-24)*fraction}
	check(x < slot.x+slot.width-host.VIDEO_BORDER, "press inside the visible control area")
	h := &d.ws.app.host
	down := sw.Pointer_In{button = .Left, pos = {x, y}, click_count = 1, phase = .Down, token = h.next_token}
	h.next_token += 1
	_ = host.route_pointer(d.ws, down, d.now)
	_ = host.route_pointer(d.ws, {button = .Left, pos = {x, y}, click_count = 1, phase = .Up}, d.now)
	check(!d.ws.failed, "press")
}

// The committed RGB at the centre of one quadrant of the aspect fitted picture.
// `sx` and `sy` are -1 for left or top and 1 for right or bottom.
quadrant :: proc(d: ^Drive, sx, sy: int, loc := #caller_location) -> [3]int {
	box, visible := wv.candidate(mount(d))
	check(visible && d.px != nil, "visible movie", loc)
	w, h := int(box.right-box.left), int(box.bottom-box.top)
	x := int(box.left)+w/2+sx*(min(w, h*5/3)/4)
	y := int(box.top)+h/2+sy*(min(h, w*3/5)/4)
	o := (y*d.m.pixel_w+x)*4
	return {int(d.px[o+2]), int(d.px[o+1]), int(d.px[o])}
}

green :: proc(c: [3]int) -> bool {
	return c.g > c.r+60 && c.g > c.b+60
}

// Sample the four quadrant centres and return the top-left gray level.
sample :: proc(d: ^Drive, loc := #caller_location) -> int {
	tl := quadrant(d, -1, -1, loc)
	tr := quadrant(d, 1, -1, loc)
	bl := quadrant(d, -1, 1, loc)
	br := quadrant(d, 1, 1, loc)
	check(abs(tl.r-tl.g) < 25 && abs(tl.g-tl.b) < 25, "top left gray", loc)
	check(green(tr), "top right green", loc)
	check(bl.b > bl.r+60 && bl.b > bl.g+60, "bottom left blue", loc)
	check(br.r > br.g+60 && br.r > br.b+60, "bottom right red", loc)
	return tl.g
}

// Settle, then draw one more frame so the pixels show the settled picture.
picture :: proc(d: ^Drive, loc := #caller_location) -> int {
	until(d, settled, 0, "playback settles", loc)
	until(d, published_past, mount(d).counts.published, "settled frame publishes", loc)
	return sample(d, loc)
}

only_slot_changed :: proc(d: ^Drive, a, b: []u8) -> bool {
	token, ok := wv.placement(mount(d))
	if !ok || len(a) != len(b) {return false}
	s, k := token.request.slot, d.m.scale
	for y in 0 ..< d.m.pixel_h {
		for x in 0 ..< d.m.pixel_w {
			inside := f64(x) >= s.x*k-1 && f64(x) <= (s.x+s.width)*k && f64(y) >= s.y*k-1 && f64(y) <= (s.y+s.height)*k
			o := (y*d.m.pixel_w+x)*4
			if !inside && !slice.equal(a[o:o+4], b[o:o+4]) {return false}
		}
	}
	return true
}

playback_script :: proc(d: ^Drive) {
	b, rich := rich_pane(d.ws)
	// Layout inserts while Code still holds focus.
	until(d, inserted, 0, "inserted while unfocused")
	check(!b.focused, "Rich was unfocused at insertion")
	check(host.focus(d.ws, rich, d.now) == .None, "focus Rich")
	until(d, ready, 0, "movie ready")
	check(!current(d) && mount(d).counts.published == 0, "matte before the first play or seek")
	content := re.state(&b.panel).content
	found := 0
	for el in content.elements {
		if el.id == mount(d).element {found += 1}
	}
	check(found == 1 && len(content.elements) == 1, "one inserted movie")
	text_before := strings.clone(content.text)
	defer delete(text_before)
	selection := re.selected_range(&b.panel)

	press(d)
	until(d, first_published, 0, "first decoded frame")
	check(d.first.slot == 0, "playback starts on frame 0")
	until(d, advanced, 0, "playback advances")
	ended := picture(d)

	// Restart, then pause before the decode finishes.
	press(d)
	press(d)
	until(d, settled, 0, "paused")
	press(d, 0.25)
	quarter := picture(d)
	quarter_px := slice.clone(d.px)
	defer delete(quarter_px)
	press(d, 0.5)
	middle := picture(d)
	check(only_slot_changed(d, quarter_px, d.px), "exterior pixels preserved")
	press(d, END_SEEK)
	last := picture(d)
	fmt.eprintfln("gray ended=%d quarter=%d middle=%d last=%d", ended, quarter, middle, last)
	check(middle-quarter >= 35 && last-middle >= 35, "seeks reach ordered frames")
	check(abs(last-ended) <= 10, "end seek shows the final frame")
	// Frames start every 100 ms of 1000 ms, so 250, 500 and 990 ms name 2, 5 and 9.
	check(abs(ended-frame_gray(9)) <= GRAY_TOLERANCE, "playback ends on frame 9")
	check(abs(quarter-frame_gray(2)) <= GRAY_TOLERANCE, "quarter seek shows frame 2")
	check(abs(middle-frame_gray(5)) <= GRAY_TOLERANCE, "midpoint seek shows frame 5")
	check(abs(last-frame_gray(9)) <= GRAY_TOLERANCE, "end seek shows frame 9")

	// A second seek replaces one that has not published yet.
	press(d, 0.25)
	press(d, END_SEEK)
	check(abs(picture(d)-last) <= 10, "stale seek does not win")

	// Paused: no decode demand and no repeated captures.
	until(d, settled, 0, "idle")
	captures := mount(d).counts.captures
	for _ in 0 ..< 5 {turn(d)}
	check(mount(d).counts.captures == captures && !wv.needs_service(mount(d)) && !wv.working(mount(d)), "paused stays idle")
	check(re.state(&b.panel).content.text == text_before && re.selected_range(&b.panel) == selection, "transport edits nothing")

	// A later item over the movie keeps the matte. The frames around it append.
	until(d, regions_past, mount(d).counts.regions, "uncovered frame appends")
	d.cover = true
	covered_at := time.tick_now()
	for d.cover {
		turn(d)
		check(time.tick_since(covered_at) < BOUND, "covered turn")
	}
	until(d, published_past, mount(d).counts.published, "recovered after foreground")

	// A refused receipt abandons the whole command. Its generation is not
	// retried, so a paused movie keeps the matte until a later command.
	mount(d).refuse_receipt = true
	until(d, abandoned_past, mount(d).counts.abandoned, "command abandoned")
	until(d, settled, 0, "abandoned command retired")
	refused, _ := wv.placement(mount(d))
	after := mount(d).counts
	for _ in 0 ..< 5 {turn(d)}
	check(mount(d).counts.regions == after.regions && mount(d).counts.published == after.published, "refused frame is not retried")
	check(!green(quadrant(d, 1, -1)), "abandoned frame leaves the matte")
	press(d, 0.25)
	check(abs(picture(d)-frame_gray(2)) <= GRAY_TOLERANCE, "seek after abandon shows frame 2")
	recovered, shown := wv.placement(mount(d))
	check(shown && recovered.stamp != refused.stamp && recovered.generation > refused.generation, "recovery uses a new placement")
	counts := mount(d).counts
	check(counts.published > after.published && counts.abandoned == after.abandoned &&
	      counts.regions == counts.published+counts.discarded && mount(d).decisions.region == .Vacant,
	      "recovered after abandon")

	// Discard before commit.
	discarded, published := mount(d).counts.discarded, mount(d).counts.published
	d.mode = .Discard
	started := time.tick_now()
	for d.mode == .Discard {
		turn(d)
		check(time.tick_since(started) < BOUND, "discarded turn")
	}
	check(mount(d).counts.discarded == discarded+1 && mount(d).counts.published == published, "discard publishes nothing")
	until(d, published_past, published, "recovered after discard")

	// Undo while the region is in flight: the old receipt cannot publish.
	published = mount(d).counts.published
	d.mode = .Undo_In_Flight
	started = time.tick_now()
	for d.mode == .Undo_In_Flight {
		turn(d)
		check(time.tick_since(started) < BOUND, "stale turn")
	}
	check(mount(d).counts.published == published && len(re.state(&b.panel).content.elements) == 0, "stale frame refused")
	for _ in 0 ..< 3 {turn(d)}
	check(re.dispatch(&b.panel, {kind = .Key, key = "z", mods = {.Command, .Shift}}).changed, "redo")
	until(d, ready, 0, "movie ready after redo")
	// The fresh session has no frame until it is asked for one.
	press(d, 0.5)
	check(abs(picture(d)-frame_gray(5)) <= GRAY_TOLERANCE, "redone movie seeks to frame 5")

	// Fractional scale resize.
	d.m = {width = 980, height = 640, pixel_w = 1470, pixel_h = 960, scale = 1.5, revision = 2}
	sw.host_resize(&d.ws.app.host, sw.metrics_in(d.m), d.now)
	until(d, published_past, mount(d).counts.published, "publishes after resize")

	// Focus switching keeps the session.
	check(host.focus(d.ws, d.ws.dec_keys[0], d.now) == .None, "focus Code")
	for _ in 0 ..< 10 {turn(d)}
	check(host.focus(d.ws, rich, d.now) == .None, "focus Rich again")
	until(d, published_past, mount(d).counts.published, "publishes after focus switch")
	check(movies(d.ws) == 1, "no reinsertion after redo, resize and focus")

	// Close while playing.
	press(d)
}

failure_script :: proc(d: ^Drive) {
	_, rich := rich_pane(d.ws)
	turn(d)
	check(host.focus(d.ws, rich, d.now) == .None, "focus Rich")
	until(d, broken, 0, "bad movie is reported")
	// Posters are read below the movie's own folder and nowhere else.
	movie := d.ws.cfg.video
	folder := movie[:max(strings.last_index_byte(movie, '/'), 0)]
	roots := &mount(d).host.roots
	check(roots.count == 1 && roots.items[0].given == folder, "the movie folder is the only poster root")
}

// Foreground overlap uses half open device pixels rounded outward.
cover_rules :: proc() {
	list: sw.Draw_List
	sw.draw_list_init(&list)
	defer sw.draw_list_destroy(&list)
	all := gm.Rect{0, 0, 1000, 1000}
	box := wv.Box{100, 100, 200, 200}
	// Keep only the newest entry of one kind as the slot's single item.
	only :: proc(list: ^sw.Draw_List, kind: sw.Item_Kind) {
		index := 0
		switch kind {
		case .Quad: index = len(list.quads)-1
		case .Text: index = len(list.draws)-1
		case .Custom: index = len(list.customs)-1
		}
		clear(&list.items)
		append(&list.items, sw.Item{kind = kind, index = index})
	}
	covered :: proc(list: ^sw.Draw_List, box: wv.Box, pixels := 1000, start := 0) -> bool {
		return host.video_covered(list, start, box, 1000, 1000, pixels, pixels)
	}
	quad :: proc(list: ^sw.Draw_List, bounds, clip: gm.Rect) {
		append(&list.quads, gm.Quad{bounds = bounds, clip = clip})
		only(list, .Quad)
	}
	check(!covered(&list, box), "empty list")
	quad(&list, {200, 100, 50, 50}, all)
	check(!covered(&list, box), "touching the right edge")
	quad(&list, {199, 100, 50, 50}, all)
	check(covered(&list, box), "one pixel inside")
	check(!covered(&list, box, start = 1), "items before the start are ignored")
	quad(&list, all, {0, 0, 100, 1000})
	check(!covered(&list, box), "clipped to the left edge")
	check(host.video_covered(&list, 0, box, 0, 1000, 1000, 1000), "unknown metrics suppress")

	// At scale 1.5 the box below starts and ends on logical 100 and 200.
	scaled := wv.Box{150, 150, 300, 300}
	quad(&list, {200, 120, 10, 10}, all)
	check(!covered(&list, scaled, 1500), "scaled edge")
	quad(&list, {199.9, 120, 10, 10}, all)
	check(covered(&list, scaled, 1500), "partial pixel on the right")
	quad(&list, {0, 120, 100.2, 10}, all)
	check(covered(&list, scaled, 1500), "partial pixel on the left")

	append(&list.customs, sw.Custom_Rec{op = {clip = {150, 150, 10, 10}}})
	only(&list, .Custom)
	check(covered(&list, box), "later custom clip")
	append(&list.customs, sw.Custom_Rec{})
	only(&list, .Custom)
	check(!covered(&list, box), "empty custom clip")

	sprite := text.Sprite{width = 10, height = 10, scale = {1, 1}}
	unscaled := text.Sprite{width = 10, height = 10}
	append(&list.draws, text.Draw{sprite = &sprite, baseline = {150, 150}, clip = all})
	only(&list, .Text)
	check(covered(&list, box), "later text")
	append(&list.draws, text.Draw{sprite = &sprite, baseline = {300, 300}, clip = all})
	only(&list, .Text)
	check(!covered(&list, box), "distant text")
	append(&list.draws, text.Draw{sprite = &sprite, baseline = {150, 150}})
	only(&list, .Text)
	check(!covered(&list, box), "clipped text")
	append(&list.draws, text.Draw{sprite = &unscaled, baseline = {300, 300}, clip = all})
	only(&list, .Text)
	check(covered(&list, box), "unusable sprite scale suppresses")
}

with_workspace :: proc(movie: string, script: proc(d: ^Drive)) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	track.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
	defer mem.tracking_allocator_destroy(&track)
	ws: host.Workspace
	seeds := specs()
	check(host.init(&ws, {video = movie, clipboard = re.Clipboard{}}, seeds[:], mem.tracking_allocator(&track)) == .None, "init")
	{
		NS.scoped_autoreleasepool()
		f: gt.Fixture
		check(gt.init(&f) == .Ok, "gpu")
		app := new(sw.App)
		defer free(app)
		app.renderer = gt.renderer(&f)
		check(text.painter_init(&app.tp, app.renderer) == .None, "painter")
		app.sprites = sc.Native{painter = &app.tp, allocator = context.allocator}
		h := &app.host
		check(sw.host_init(h, {text = sc.native_backend(&app.sprites)}, host.strip_config()) == .Ok, "host")
		d := Drive{ws = &ws, f = &f, now = 1}
		d.m = {width = 980, height = 640, pixel_w = 980, pixel_h = 640, scale = 1, revision = 1}
		check(host.attach(&ws, app, d.now) == .None, "attach")
		sw.host_focus(h, true, d.now)
		sw.host_resize(h, sw.metrics_in(d.m), d.now)
		script(&d)
		sw.host_close(h)
		check(host.video_shutdown(&ws), "video released")
		check(sw.host_destroy(h) && ws.destroys == ws.nboxes, "host destroyed")
		check(h.lc.created == h.lc.released, "no outstanding frames")
		check(host.book_close(&ws.book), "book closed")
		ws.attached, ws.app = false, nil
		delete(d.px)
		text.painter_destroy(&app.tp)
		check(gt.destroy(&f) == .Ok, "gpu destroyed")
	}
	check(host.destroy(&ws) == .None, "destroy")
	check(len(track.allocation_map) == 0 && len(track.bad_free_array) == 0, "workspace allocations returned")
}

Probe :: struct {
	step:  int,
	floor: u64,
	done:  bool,
	seen:  int, // step that `since` belongs to
	since: u64, // when it started, zero before the first tick
	refused: mp.Display_Stamp, // picture shown when the later seek was pressed
}

// Runs inside the unattended window's service hook.
tick :: proc(ws: ^host.Workspace, app: ^sw.App, now: u64) -> bool {
	p := (^Probe)(ws.cfg.user)
	h := &app.host
	if p.since == 0 || p.step != p.seen {p.seen, p.since = p.step, max(now, 1)}
	if now > 20000 || now-p.since > 5000 || ws.failed || h.failed {
		mounted := host.video_mounted(ws)
		fmt.eprintfln("cocoa probe stopped at step %d, counts=%v", p.step, mounted.counts if mounted != nil else wv.Counts{})
		win.request_close(app.win)
		return false
	}
	if !h.active {
		host.workspace_focus(app.win, app, true)
		return true
	}
	m := host.video_mounted(ws)
	if m == nil {return true}
	token, ok := wv.placement(m)
	switch p.step {
	case 0, 2, 5:
		slot, shown := wv.control_slot(m)
		if !shown || (p.step == 0 && wv.working(m)) || (p.step == 2 && (!ok || m.counts.published <= p.floor)) {return true}
		// The abandoned generation is not retried. Once its region is retired,
		// seek again so that a later command can publish.
		if p.step == 5 {
			if !ok || m.decisions.region != .Vacant {return true}
			p.refused = token.stamp
		}
		x := slot.x+12
		if p.step != 0 {x = slot.x+24+(slot.width-24)*(0.5 if p.step == 2 else 0.25)}
		y := slot.y+slot.height-10
		down := sw.Pointer_In{button = .Left, pos = {x, y}, click_count = 1, phase = .Down, token = h.next_token}
		h.next_token += 1
		_ = host.route_pointer(ws, down, now)
		_ = host.route_pointer(ws, {button = .Left, pos = {x, y}, click_count = 1, phase = .Up}, now)
		p.floor = m.counts.published
		p.step += 1
	case 1:
		if m.counts.published > p.floor {p.step, p.floor = 2, 0}
	case 3:
		if m.counts.published <= p.floor {return true}
		m.refuse_receipt = true
		sw.host_damage(h)
		p.step = 4
	case 4:
		// The window draw abandoned its command after strip encoding.
		if m.counts.abandoned == 0 {return true}
		p.step = 5
	case 6:
		if !ok || token.stamp == p.refused || m.counts.published <= p.floor {return true}
		p.done = true
		win.request_close(app.win)
		return false
	}
	return true
}

cocoa :: proc(movie: string) {
	p: Probe
	ws: host.Workspace
	seeds := specs()
	check(host.init(&ws, {video = movie, requested_title = "Rich", user = &p, clipboard = re.Clipboard{}}, seeds[:]) == .None, "init")
	report, ok := host.run_window(&ws, {title = "Emaki video", width = 980, height = 640, smoke = true, tick = tick})
	check(host.destroy(&ws) == .None && ok, "window run")
	check(p.done, "cocoa playback, seek and abandoned command recovery")
	check(report.submitted > 0 && report.submitted == report.finished && report.failed == 0 && report.released == len(seeds), "window accounting")
}

main :: proc() {
	check(len(os.args) == 3 && (os.args[1] == "offscreen" || os.args[1] == "cocoa"), "arguments")
	dir := os.args[2]
	movie := fmt.aprintf("%s/clip.mov", dir)
	defer delete(movie)
	write_fixture(movie)
	if os.args[1] == "cocoa" {
		cocoa(movie)
		fmt.println("WORKSPACE_VIDEO_COCOA_OK")
		return
	}
	cover_rules()
	with_workspace(movie, playback_script)

	corrupt := fmt.aprintf("%s/corrupt.mov", dir)
	defer delete(corrupt)
	check(os.write_entire_file(corrupt, transmute([]u8)string("not a movie")) == nil, "corrupt fixture")
	with_workspace(corrupt, failure_script)
	missing := fmt.aprintf("%s/missing.mov", dir)
	defer delete(missing)
	with_workspace(missing, failure_script)

	// A movie needs a Rich pane, and a refused init leaves reusable storage.
	ws: host.Workspace
	seeds := specs()
	check(host.init(&ws, {video = movie}, seeds[:1]) == .Invalid, "video without Rich")
	check(host.init(&ws, {}, seeds[:]) == .None && host.video_mounted(&ws) == nil, "no video, no mount")
	check(host.destroy(&ws) == .None, "destroy")
	fmt.println("WORKSPACE_VIDEO_NATIVE_OK")
}
