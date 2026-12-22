#+build darwin
package main

// The --video file check and its offscreen driver. The driver uses the same
// workspace hooks as the window draw: gate, strip encode, then region append.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import NS "core:sys/darwin/Foundation"
import host "emaki:workspace_host"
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

// One window turn without a window. False is a hard failure.
video_turn :: proc(d: ^Drive) -> bool {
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
	if !sw.host_encode_slot(h, idx, app.renderer, &app.tp, cmd, pass, target) || !sw.host_encoded(h, idx) {
		sw.host_encode_failed(h, idx)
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
	host.video_service(d.ws)
	return !d.ws.failed && !h.failed
}

Milestone :: enum {Ready, Played, Sought}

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
			// No frame is decoded until the first play or seek.
			if _, shown := wv.control_slot(m); shown && !wv.working(m) {return true}
		case .Played, .Sought:
			if current && m.counts.published > floor {return true}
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
		if !host.book_close(&ws.book) {ok = false}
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
	// The first turn lays out the requested pane before moving to the movie.
	if rich == 0 || !video_turn(&d) || host.focus(ws, rich, d.now) != .None {return false}
	if !video_until(&d, .Ready) || !video_press(&d, false) {return false}
	if !video_until(&d, .Played) {return false}
	played := host.video_mounted(ws).counts.published
	if !video_press(&d, true, 0.5) || !video_until(&d, .Sought, played) || !video_press(&d, false) {return false}
	fmt.printfln("WORKSPACE_VIDEO_OK published=%d", host.video_mounted(ws).counts.published)
	return true
}

video_offscreen :: proc(specs: []host.Pane_Spec, movie, title: string) -> bool {
	instance: host.Workspace
	if host.init(&instance, {requested_title = title, video = movie}, specs) != .None {return false}
	ok := video_case(&instance)
	return host.destroy(&instance) == .None && ok
}
