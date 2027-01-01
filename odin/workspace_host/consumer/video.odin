#+build darwin
package main

// The --video file check and its offscreen driver. The driver uses the same
// workspace hooks as the window draw: gate, strip encode, then region append.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import pdf "emaki:pdf_source"
import NS "core:sys/darwin/Foundation"
import host "emaki:workspace_host"
import page "emaki:page"
import wv "emaki:workspace_host/video"
import sw "emaki:strip_window"
import sc "emaki:sprite_cache"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"

foreign import system "system:System"

// Darwin `struct statfs` with 64-bit inodes. Only flags is read.
Statfs :: struct {
	bsize:   u32,
	iosize:  i32,
	blocks:  [5]u64, // blocks, bfree, bavail, files, ffree
	fsid:    [2]i32,
	owner:   u32,
	type:    u32,
	flags:   u32,
	rest:    [2100]u8,
}
#assert(size_of(Statfs) == 2168)
#assert(offset_of(Statfs, flags) == 64)

MNT_LOCAL :: u32(0x1000)

when ODIN_ARCH == .amd64 {
	FSTATFS_SYMBOL :: "fstatfs$INODE64"
} else {
	FSTATFS_SYMBOL :: "fstatfs"
}

@(default_calling_convention = "c")
foreign system {
	@(link_name = FSTATFS_SYMBOL)
	fstatfs :: proc(fd: posix.FD, out: ^Statfs) -> i32 ---
}

// A regular file on a local filesystem whose final component is not a symlink.
// AVFoundation later reopens the same name, which must stay stable.
movie_readable :: proc(path: string) -> bool {
	name, err := strings.clone_to_cstring(path)
	if err != nil {return false}
	defer delete(name)
	fd := posix.open(name, posix.O_Flags{.NONBLOCK, .NOFOLLOW, .CLOEXEC})
	if fd < 0 {return false}
	defer posix.close(fd)
	info: posix.stat_t
	if posix.fstat(fd, &info) != .OK || !posix.S_ISREG(info.st_mode) {return false}
	fs: Statfs
	return fstatfs(fd, &fs) == 0 && fs.flags & MNT_LOCAL != 0
}

MILESTONE :: 5 * time.Second

Drive :: struct {
	ws:  ^host.Workspace,
	f:   ^gt.Fixture,
	m:   win.Metrics,
	seq: u32,
	now: u64,
}

// One window turn without a window. False is a hard failure. With `out` set, a
// settled committed frame is also read back, and the caller owns the pixels.
video_turn :: proc(d: ^Drive, out: ^[]u8 = nil) -> bool {
	NS.scoped_autoreleasepool()
	app := d.ws.app
	h := &app.host
	d.now += 100
	d.seq += 1
	target := sw.target_of(sw.metrics_in(d.m))
	color: gt.Color
	if gt.make_color(d.f, &color, target.pixels, .Private) != .Ok {return false}
	defer gt.release_color(&color)
	k: gt.Command
	if gt.begin(d.f, &k, &color, target.pixels) != .Ok {return false}
	committed := false
	defer {
		if committed {gt.close(&k)} else {gt.discard(&k)}
	}
	pass, status := gt.pass(&k, .Clear)
	if status != .Ok || !host.workspace_metrics(d.ws, d.m) {return false}
	cmd := gt.handle(&k)
	if !host.frame_begin(d.ws, cmd, pass, app.renderer, &app.tp, target, d.m, -1, d.seq) {return false}
	if host.video_gate(d.ws, app.renderer) {
		host.frame_end(d.ws)
		host.video_service(d.ws)
		host.book_service(d.ws)
		return true
	}
	sw.host_damage(h)
	attempt, idx := sw.host_begin_attempt(h, d.now, d.seq, sw.metrics_in(d.m))
	if attempt != .Go {
		host.frame_end(d.ws)
		host.video_service(d.ws)
		return attempt != .Failed
	}
	d.ws.frame.slot = idx
	sample := out != nil && !h.anim
	if !sw.host_encode_slot(h, idx, app.renderer, &app.tp, cmd, pass, target) || !sw.host_encoded(h, idx) {
		sw.host_encode_failed(h, idx, d.now)
		sw.host_end_attempt(h, d.now)
		host.frame_end(d.ws)
		return false
	}
	inc := h.slots[idx].inc
	sw.host_end_attempt(h, d.now)
	host.frame_end(d.ws)
	if host.video_append(d.ws, app.renderer, cmd, pass, idx) {
		sw.host_reconcile(h, d.seq-1)
		return true
	}
	// The readback blit follows the appended movie region.
	if sample && gt.stage_bgra(&k, target.pixels) != .Ok {
		sw.host_reconcile(h, d.seq-1)
		return false
	}
	if gt.commit(&k) != .Ok {
		sw.host_reconcile(h, d.seq-1)
		return false
	}
	committed = true
	started := time.tick_now()
	st := gt.poll(&k)
	for st == .Pending {
		if time.tick_since(started) >= MILESTONE {
			// The command still borrows stack resources.
			fmt.eprintfln("video GPU timeout at frame %d", d.seq)
			os.exit(1)
		}
		time.sleep(100*time.Microsecond)
		st = gt.poll(&k)
	}
	sw.host_reconcile(h, d.seq)
	if sw.host_complete(h, idx, inc, st == .Ok) != .Done || st != .Ok {return false}
	if sample {
		pixels, result := gt.take_bgra(&k)
		if result != .Ok {return false}
		out^ = pixels
	}
	host.video_service(d.ws)
	// A poll after the readback would report pages the pixels do not show as
	// finished. A sampled turn leaves them outstanding for the caller to see.
	if !sample {host.book_service(d.ws)}
	return !d.ws.failed && !h.failed
}

Milestone :: enum {Ready, Played, Sought, Settled}

SEEK_FRACTION :: 0.5

// Turn until the movie reaches the milestone, bounded in time.
video_until :: proc(d: ^Drive, goal: Milestone, floor: u64 = 0) -> bool {
	started := time.tick_now()
	for time.tick_since(started) < MILESTONE {
		if !video_turn(d) {return false}
		m := host.video_mounted(d.ws)
		if m == nil || wv.failed(m) {return false}
		_, current := wv.placement(m)
		switch goal {
		case .Ready:
			// Controls can lie outside the window while the strip is moving.
			// No frame is decoded until the first play or seek.
			if _, shown := wv.control_slot(m); shown && !d.ws.app.host.anim && !wv.working(m) {return true}
		case .Played, .Sought:
			if current && m.counts.published > floor {return true}
		case .Settled:
			if current && !wv.working(m) && !wv.needs_service(m) {return true}
		}
		time.sleep(2*time.Millisecond)
	}
	fmt.eprintfln("video milestone timed out: %v", goal)
	return false
}

// Press the control row of the current placement at a fraction of the slot.
video_press :: proc(d: ^Drive, seek: bool, fraction := 0.0) -> bool {
	slot, shown := wv.control_slot(host.video_mounted(d.ws))
	if !shown {return false}
	at := [2]f64{slot.x+12, slot.y+slot.height-10}
	if seek {at.x = slot.x+24+(slot.width-24)*fraction}
	h := &d.ws.app.host
	down := sw.Pointer_In{button = .Left, pos = {at.x, at.y}, click_count = 1, phase = .Down, token = h.next_token}
	h.next_token += 1
	_ = host.route_pointer(d.ws, down, d.now)
	up := sw.Pointer_In{button = .Left, pos = {at.x, at.y}, click_count = 1, phase = .Up}
	_ = host.route_pointer(d.ws, up, d.now)
	return !d.ws.failed
}

video_case :: proc(ws: ^host.Workspace) -> (ok: bool) {
	NS.scoped_autoreleasepool()
	f: gt.Fixture
	if gt.init(&f) != .Ok {return false}
	defer if gt.destroy(&f) != .Ok {ok = false}
	app := new(sw.App)
	defer free(app)
	app.renderer = gt.renderer(&f)
	if text.painter_init(&app.tp, app.renderer) != .None {return false}
	defer text.painter_destroy(&app.tp)
	app.sprites = sc.Native{painter = &app.tp, allocator = context.allocator}
	h := &app.host
	if sw.host_init(h, {text = sc.native_backend(&app.sprites)}, host.strip_config()) != .Ok {return false}
	defer {
		sw.host_close(h)
		if !host.video_shutdown(ws) {
			// Live media work still borrows the renderer.
			fmt.eprintln("video resources did not drain")
			os.exit(1)
		}
		if !sw.host_destroy(h) || ws.destroys != ws.nboxes {ok = false}
		if !host.book_close(&ws.book) || !host.book_close(&ws.scans) {ok = false}
		ws.attached, ws.app = false, nil
	}
	d := Drive{ws = ws, f = &f, now = 1}
	d.m = {width = 980, height = 640, pixel_w = 980, pixel_h = 640, scale = 1, revision = 1}
	if host.attach(ws, app, d.now) != .None {return false}
	sw.host_focus(h, true, d.now)
	sw.host_resize(h, sw.metrics_in(d.m), d.now)
	rich := u64(0)
	for b, i in ws.boxes[:ws.nboxes] {
		if b.kind == .Rich {rich = ws.dec_keys[i]}
	}
	// The requested pane is observed and read back before any scripted move.
	if rich == 0 || !video_first(&d) || host.focus(ws, rich, d.now) != .None {return false}
	if !video_until(&d, .Ready) || !video_press(&d, false) {return false}
	if !video_until(&d, .Played) {return false}
	// Pause, so that later playback cannot replace the sampled frames.
	if !video_press(&d, false) || !video_frame(&d, "play") {return false}
	played := host.video_mounted(ws).counts.published
	if !video_press(&d, true, SEEK_FRACTION) || !video_until(&d, .Sought, played) || !video_frame(&d, "seek") {return false}
	fmt.printfln("WORKSPACE_VIDEO_OK published=%d", host.video_mounted(ws).counts.published)
	return true
}

// The first published focus, which is the requested pane or the first row, and
// the requested book or scan content as displayed on this workspace.
video_first :: proc(d: ^Drive) -> bool {
	ws := d.ws
	h := &ws.app.host
	started := time.tick_now()
	for time.tick_since(started) < MILESTONE {
		pixels: []u8
		defer delete(pixels)
		if !video_turn(d, &pixels) {return false}
		// A frame that left work outstanding cannot show that work.
		if pixels != nil && !host.book_busy(&ws.book) && !host.book_busy(&ws.scans) {
			return video_first_content(d, pixels)
		}
		for _ in 0 ..< 2000 {
			if !host.book_busy(&ws.book) && !host.book_busy(&ws.scans) {break}
			host.book_service(ws)
			time.sleep(time.Millisecond)
		}
		sw.host_damage(h)
	}
	fmt.eprintln("first published frame timed out")
	return false
}

video_first_content :: proc(d: ^Drive, pixels: []u8) -> bool {
	ws := d.ws
	seen: [host.MAX_PANES]host.Observation
	count := host.observe(ws, seen[:])
	expected := ws.specs[0].title
	for spec in ws.specs {
		if spec.title == ws.cfg.requested_title {expected = spec.title}
	}
	for row in seen[:count] {
		if !row.effective_focus {continue}
		if row.title != expected {break}
		fmt.printfln("WORKSPACE_VIDEO_FIRST focus=%s", row.title)
		b := ws.boxes[row.index]
		#partial switch row.kind {
		case .Reader, .Catalog:
			return book_body_pixels(b, pixels, d.m, 0)
		case .Scans:
			rgb, sampled := body_center(b, pixels, d.m)
			if !sampled {return false}
			fmt.printfln("WORKSPACE_VIDEO_SCAN rgb=%d,%d,%d", rgb.x, rgb.y, rgb.z)
		}
		return true
	}
	fmt.eprintfln("first focus was not %s", expected)
	return false
}

// Report the displayed color inside the upper left part of the fitted picture
// after playback has settled. The caller compares it with its own fixture.
video_frame :: proc(d: ^Drive, stage: string) -> bool {
	if !video_until(d, .Settled) {return false}
	m := host.video_mounted(d.ws)
	floor := m.counts.published
	started := time.tick_now()
	for time.tick_since(started) < MILESTONE {
		pixels: []u8
		defer delete(pixels)
		if !video_turn(d, &pixels) {return false}
		box, visible := wv.candidate(m)
		_, current := wv.placement(m)
		if pixels != nil && visible && current && m.counts.published > floor {
			w, h := int(box.right-box.left), int(box.bottom-box.top)
			// Within the upper left quadrant of any fit up to a 5:3 picture.
			x := int(box.left) + w/2 - min(w, h)/4
			y := int(box.top) + h/2 - min(w, h)/4
			if x < 0 || y < 0 || x >= d.m.pixel_w || y >= d.m.pixel_h {return false}
			o := (y*d.m.pixel_w+x)*4
			fmt.printfln("WORKSPACE_VIDEO_FRAME stage=%s rgb=%d,%d,%d", stage, pixels[o+2], pixels[o+1], pixels[o])
			return true
		}
		time.sleep(2*time.Millisecond)
	}
	fmt.eprintfln("video frame readback timed out: %s", stage)
	return false
}

video_offscreen :: proc(specs: []host.Pane_Spec, title, movie: string, doc: ^pdf.Source, scan_pages: page.Page_Source) -> bool {
	instance: host.Workspace
	if host.init(&instance, consumer_config(title, movie, doc, scan_pages), specs) != .None {return false}
	ok := video_case(&instance)
	return host.destroy(&instance) == .None && ok
}
