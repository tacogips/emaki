#+build darwin
#+test
package emaki_strip_window

// Real offscreen readback of the host's production composition and encoding path: the same
// host_begin_attempt, host_encode_slot and host_encoded the draw hook uses, a real text backend
// (CoreText shaping, Gekko painter), and a real color and command owned by the public Gekko
// gputest fixture. Rendering, staging, submission, waiting and readback go through
// vendor/gekko/gputest and vendor/gekko/gpu only. A missing device, an empty image or a failed
// command fails the test (there is no skip path). No window is created and no GUI is launched.

import "core:testing"
import NS "core:sys/darwin/Foundation"
import strip "../strip"
import gpu "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import gtext "../../vendor/gekko/text"

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA, tightly packed, temp allocated
}

Gpu_Text :: struct {
	tp: gtext.Painter,
}

gpu_text_make :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: Text_Made, ok: bool) {
	g := (^Gpu_Text)(user)
	line: gtext.Line
	if gtext.line_init(&line, text, "", size) != .None {
		return {}, false
	}
	defer gtext.line_destroy(&line)
	bm: gtext.Bitmap
	if gtext.rasterize(&bm, &line, rgba, scale) != .None {
		return {}, false
	}
	defer gtext.bitmap_destroy(&bm)
	sp: gtext.Sprite
	if gtext.upload(&sp, &g.tp, &bm) != .None {
		return {}, false
	}
	met := gtext.line_metrics(&line)
	return Text_Made{sprite = sp, bytes = bm.width * bm.height * 4, ascent = met.ascent, descent = met.descent, advance = met.advance}, true
}

gpu_text_destroy :: proc(user: rawptr, sprite: ^gtext.Sprite) {
	gtext.sprite_destroy(sprite)
}

@(private = "file")
Test_Slot :: enum u8 {
	None,
	Reserved, // begun, not yet accepted by host_encoded
	Accepted, // accepted, not yet committed
	Committed, // submitted: completed inline
}

@(private = "file")
Test_Cmd :: enum u8 {
	None,
	Recording, // begun and not submitted: discard
	Terminal, // submitted and waited to a terminal status: close
}

// Composes one frame of the host and encodes it with production borrowed-frame encoding into a
// private color of `f`, stages the readback, commits, waits and takes tight BGRA. `r` is the
// renderer the painter and the host's operations were made with. The slot's resources are
// retired through the production completion path. Teardown order on every exit: command
// discard or close, slot reconciliation, color release, attempt end.
@(private = "file")
render_frame :: proc(t: ^testing.T, h: ^Host, f: ^gt.Fixture, r: ^gpu.Renderer, tp: ^gtext.Painter, m: Metrics_In, seq: u32) -> (img: Image, ok: bool) {
	if !testing.expect(t, seq > 0, "frame sequence is positive") {
		return
	}
	now := u64(seq - 1) * 16
	att, idx := host_begin_attempt(h, now, seq, m)
	if !testing.expect_value(t, att, Attempt.Go) {
		return
	}
	attempt_open := true
	defer if attempt_open {
		host_end_attempt(h, now)
	}
	target := target_of(m)
	size := [2]int{target.pixels.x, target.pixels.y}
	color: gt.Color
	color_made := false
	defer if color_made {
		testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
	}
	slot := Test_Slot.Reserved
	defer {
		#partial switch slot {
		case .Reserved:
			host_encode_failed(h, idx)
		case .Accepted:
			host_reconcile(h, seq - 1) // refused commit: abandon, never a fictitious completion
		}
	}
	k: gt.Command
	cmd_state := Test_Cmd.None
	defer {
		switch cmd_state {
		case .None:
		case .Recording:
			testing.expect_value(t, gt.discard(&k), gt.Status.Ok)
		case .Terminal:
			testing.expect_value(t, gt.close(&k), gt.Status.Ok)
		}
	}
	if st := gt.make_color(f, &color, size, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {
		return
	}
	color_made = true
	if st := gt.begin(f, &k, &color, size); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {
		return
	}
	cmd_state = .Recording
	cmd := gt.handle(&k)
	if !testing.expect(t, cmd != nil, "command handle") {
		return
	}
	pass, pst := gt.pass(&k, .Clear)
	if !testing.expectf(t, pst == .Ok && pass != nil, "gputest.pass: %v", pst) {
		return
	}
	encoded: bool
	overlay: gpu.Pass_Error
	{
		NS.scoped_autoreleasepool()
		overlay = gpu.check_overlay(r, cmd, gt.target(&color), size)
		if overlay == .None {
			encoded = host_encode_slot(h, idx, r, tp, cmd, pass, target)
		}
	}
	if !testing.expect_value(t, overlay, gpu.Pass_Error.None) {
		return
	}
	if !testing.expect(t, encoded, "encode") {
		return
	}
	if st := gt.stage_bgra(&k, size); !testing.expectf(t, st == .Ok, "gputest.stage_bgra: %v", st) {
		return
	}
	if !testing.expect(t, host_encoded(h, idx), "the encoded slot is accepted") {
		return
	}
	slot = .Accepted
	inc := h.slots[idx].inc
	host_end_attempt(h, now)
	attempt_open = false
	if st := gt.commit(&k); !testing.expectf(t, st == .Ok, "gputest.commit: %v", st) {
		return
	}
	slot = .Committed
	st := gt.wait(&k)
	for st == .Pending {
		st = gt.wait(&k)
	}
	if st != .Ok && st != .GPU_Error {
		// Ownership or phase violation: pending resources must not be freed.
		testing.fail_now(t, "gputest.wait contract violation")
	}
	cmd_state = .Terminal
	good := st == .Ok
	testing.expectf(t, good, "command status %v", st)
	// Completion, the way the native path reports it: reconcile, then complete the slot.
	host_reconcile(h, seq)
	testing.expect_value(t, host_complete(h, idx, inc, good), Complete_Result.Done)
	if !good {
		return
	}
	plan := gt.plan_readback(size.x, size.y)
	if !testing.expect_value(t, plan.decision, gt.Readback_Decision.Ok) {
		return
	}
	bytes, tst := gt.take_bgra(&k, context.temp_allocator)
	if !testing.expectf(t, tst == .Ok, "gputest.take_bgra: %v", tst) {
		return
	}
	if !testing.expectf(t, len(bytes) == plan.packed, "readback length %d want %d", len(bytes), plan.packed) {
		return
	}
	for i in 0 ..< size.x * size.y {
		bytes[4 * i + 0], bytes[4 * i + 2] = bytes[4 * i + 2], bytes[4 * i + 0]
	}
	return Image{w = size.x, h = size.y, px = bytes}, true
}

// The shared entry for callers that own a renderer and a painter made with it. A scoped fixture
// per call owns the color and the command. The supplied renderer must share its device with the
// fixture's: gpu.check_overlay in render_frame fails the test otherwise. No public borrowed
// renderer fixture exists, so a different device is a recorded limitation, not a skip.
render_offscreen :: proc(t: ^testing.T, h: ^Host, r: ^gpu.Renderer, tp: ^gtext.Painter, m: Metrics_In, seq: u32) -> (img: Image, ok: bool) {
	f: gt.Fixture
	if st := gt.init(&f); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {
		return
	}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	return render_frame(t, h, &f, r, tp, m, seq)
}

probe_at :: proc(img: Image, lx, ly, scale: f64) -> [3]int {
	x := min(max(int(lx * scale), 0), img.w - 1)
	y := min(max(int(ly * scale), 0), img.h - 1)
	i := 4 * (y * img.w + x)
	return {int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}
}

near :: proc(a, b: [3]int, tol: int) -> bool {
	for k in 0 ..< 3 {
		if abs(a[k] - b[k]) > tol {
			return false
		}
	}
	return true
}

bytes_of :: proc(c: [4]f32) -> [3]int {
	return {int(c[0] * 255 + 0.5), int(c[1] * 255 + 0.5), int(c[2] * 255 + 0.5)}
}

// Pixels of the Probe pane's fill: (0.5, 0.2, 0.2).
PANE_FILL :: [3]int{128, 51, 51}

readback_at :: proc(t: ^testing.T, scale: f64) {
	defer free_all(context.temp_allocator)
	fixture: gt.Fixture
	if st := gt.init(&fixture); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {
		return
	}
	defer testing.expect_value(t, gt.destroy(&fixture), gt.Status.Ok)
	renderer := gt.renderer(&fixture)
	if !testing.expect(t, renderer != nil && gpu.ready(renderer), "borrowed renderer is ready") {
		return
	}
	gx := new(Gpu_Text)
	defer free(gx)
	if e := gtext.painter_init(&gx.tp, renderer); !testing.expectf(t, e == .None, "painter_init: %v", e) {
		return
	}
	defer gtext.painter_destroy(&gx.tp)

	env := Env {
		user = gx,
		text = Text_Backend{user = gx, make = gpu_text_make, destroy = gpu_text_destroy},
	}
	h := new(Host)
	defer free(h)
	// Probe logs outlive host_destroy (LIFO): they are registered before the host.
	probes: [3]Probe
	for i in 0 ..< 3 {
		probes[i].logs = make([dynamic]Probe_Log)
		probes[i].host = h
		probes[i].label = "編集 title"
	}
	defer for i in 0 ..< 3 {
		delete(probes[i].logs)
	}
	if !testing.expect_value(t, host_init(h, env, host_default_config()), Host_Status.Ok) {
		return
	}
	defer testing.expect(t, host_destroy(h))
	m := Metrics_In {
		width    = 960,
		height   = 600,
		scale    = scale,
		pixel_w  = int(960 * scale),
		pixel_h  = int(600 * scale),
		revision = 2,
	}
	host_resize(h, m, 0)
	for i in 0 ..< 3 {
		_, st := host_add_pane(
			h,
			Registration{kind = .Custom, title = "編集", width = strip.proportion(1, 3), user = &probes[i], ops = probe_ops()},
			0,
		)
		if !testing.expect_value(t, st, Host_Status.Ok) {
			return
		}
	}
	_ = host_command(h, strip.cmd_focus_column(0), 0)
	host_focus(h, true, 0)
	img, ok := render_frame(t, h, &fixture, renderer, &gx.tp, m, 1)
	if !ok {
		return
	}
	// Pane interiors are the probe fill; the focused column header is the focus color and its
	// neighbor the plain header color; the strip is not an empty or uniform image.
	for col in 0 ..< 3 {
		x := f64(col) * 328 + 160
		got := probe_at(img, x, 300, scale)
		testing.expectf(t, near(got, PANE_FILL, 6), "@%vx column %d interior %v", scale, col, got)
	}
	focus_hdr := probe_at(img, 310, 4, scale)
	testing.expectf(t, near(focus_hdr, bytes_of(HEADER_FOCUS_COLOR), 6), "@%vx focused header %v", scale, focus_hdr)
	plain_hdr := probe_at(img, 638, 4, scale)
	testing.expectf(t, near(plain_hdr, bytes_of(HEADER_COLOR), 6), "@%vx plain header %v", scale, plain_hdr)
	// Readable text: the Japanese title paints bright pixels inside the focused header.
	bright := 0
	for y in 0 ..< int(24 * scale) {
		for x in 0 ..< int(160 * scale) {
			i := 4 * (y * img.w + x)
			if int(img.px[i]) > 180 && int(img.px[i + 1]) > 180 && int(img.px[i + 2]) > 180 {
				bright += 1
			}
		}
	}
	testing.expectf(t, bright > 8, "@%vx the header title paints %d bright pixels", scale, bright)
	// DPI-aware clipping: nothing paints outside the strip. The band under the last pane is
	// background; with a 600-point strip the whole window is covered, so probe the far gap.
	gap := probe_at(img, 324, 300, scale)
	testing.expectf(t, !near(gap, PANE_FILL, 6), "@%vx the gap between columns is not pane fill: %v", scale, gap)
	testing.expect_value(t, tc_pin_count(&h.cache), 0)
	testing.expect_value(t, h.lc.created, h.lc.released)
}

@(test)
offscreen_readback_at_1x :: proc(t: ^testing.T) {
	readback_at(t, 1)
}

@(test)
offscreen_readback_at_2x :: proc(t: ^testing.T) {
	readback_at(t, 2)
}
