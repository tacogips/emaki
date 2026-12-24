#+build darwin
#+test
package emaki_diagram_window

// Real offscreen GPU readback of the window's production assembly and encoding path:
// the same compose_prepare and compose_encode the draw hook uses, real painters, a private
// color and a command owned through vendor/gekko/gputest. A missing device, an empty image or
// a failed command fails the test (there is no skip path). No window is created.

import "core:testing"
import NS "core:sys/darwin/Foundation"
import dview "../diagram_view"
import gpu "../../vendor/gekko/gpu"
import gputest "../../vendor/gekko/gputest"
import window "../../vendor/gekko/window"

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA, tightly packed, temp allocated
}

// Discards unsubmitted work and checks the status. Safe on an already empty command.
command_discard :: proc(t: ^testing.T, k: ^gputest.Command) {
	testing.expect_value(t, gputest.discard(k), gputest.Status.Ok)
}

// Stages, submits, waits to a terminal status and takes tightly packed top-down BGRA. Every
// path leaves the command empty: unsubmitted work is discarded, submitted work is waited and
// closed. The caller deletes the returned bytes with the default allocator.
readback_bgra :: proc(t: ^testing.T, k: ^gputest.Command, size: [2]int) -> (bytes: []u8, ok: bool) {
	if st := gputest.stage_bgra(k, size); !testing.expectf(t, st == .Ok, "gputest.stage_bgra: %v", st) {
		command_discard(t, k)
		return
	}
	if st := gputest.commit(k); !testing.expectf(t, st == .Ok, "gputest.commit: %v", st) {
		command_discard(t, k)
		return
	}
	st := gputest.wait(k)
	for st == .Pending {
		st = gputest.wait(k)
	}
	waited := testing.expectf(t, st == .Ok, "command did not complete: %v", st)
	if waited {
		got, tst := gputest.take_bgra(k)
		if testing.expectf(t, tst == .Ok, "gputest.take_bgra: %v", tst) &&
		   testing.expectf(t, len(got) == 4 * size.x * size.y, "readback length %d want %d", len(got), 4 * size.x * size.y) {
			bytes = got
		} else if got != nil {
			delete(got)
		}
	}
	cst := gputest.close(k)
	testing.expectf(t, cst == .Ok, "gputest.close: %v", cst)
	ok = waited && bytes != nil && cst == .Ok
	if !ok && bytes != nil {
		delete(bytes)
		bytes = nil
	}
	return
}

// Prepares and encodes the host's live state into a private color, stages, waits for
// completion and decodes. The fixture owns the renderer the host was initialized with.
render_offscreen :: proc(t: ^testing.T, h: ^Host, fx: ^gputest.Fixture, m: window.Metrics) -> (img: Image, ok: bool) {
	meta: Frame_Meta
	target, perr := compose_prepare(h, m, &meta)
	if !testing.expectf(t, perr == .None, "compose_prepare: %v %s", perr, diag_text(h)) {
		return
	}
	size := [2]int{target.pixels.x, target.pixels.y}
	color: gputest.Color
	if st := gputest.make_color(fx, &color, size, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {
		return
	}
	defer testing.expect_value(t, gputest.release_color(&color), gputest.Status.Ok)
	cmd: gputest.Command
	if st := gputest.begin(fx, &cmd, &color, size); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {
		return
	}
	defer command_discard(t, &cmd)
	// Production opens its own background clear, restores full state, encodes and ends: only
	// the descriptor and the real command are borrowed, no fixture encoder is opened.
	desc, pst := gputest.pass(&cmd, .Load)
	if !testing.expectf(t, pst == .Ok && desc != nil, "gputest.pass: %v", pst) {
		return
	}
	raw_cmd := gputest.handle(&cmd)
	if !testing.expect(t, raw_cmd != nil, "recording command handle") {
		return
	}
	sub: dview.Submission
	eerr: Compose_Error
	{
		NS.scoped_autoreleasepool()
		sub, eerr = compose_encode(h, raw_cmd, desc, target)
	}
	// A failed encode returns no token. With one, every path below runs readback_bgra, which
	// leaves the command either terminal-and-closed or discarded before the token is balanced.
	if !testing.expectf(t, eerr == .None, "compose_encode: %v %s", eerr, diag_text(h)) {
		dview.view_submission_done(&h.view, sub)
		return
	}
	if !testing.expect(t, sub.frame != nil, "a nonempty scene produces a submission") {
		return
	}
	bgra, rok := readback_bgra(t, &cmd, size)
	// Exactly once, after the terminal wait or the discard of unused work.
	dview.view_submission_done(&h.view, sub)
	if !rok {
		return
	}
	defer delete(bgra)
	img = Image {
		w  = size.x,
		h  = size.y,
		px = make([]u8, 4 * size.x * size.y, context.temp_allocator),
	}
	for i in 0 ..< size.x * size.y {
		img.px[4 * i + 0] = bgra[4 * i + 2]
		img.px[4 * i + 1] = bgra[4 * i + 1]
		img.px[4 * i + 2] = bgra[4 * i + 0]
		img.px[4 * i + 3] = bgra[4 * i + 3]
	}
	return img, true
}

probe :: proc(img: Image, lx, ly, scale: f64) -> [3]int {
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

count_red :: proc(img: Image) -> int {
	n := 0
	for i in 0 ..< img.w * img.h {
		if img.px[4 * i] > 240 && img.px[4 * i + 1] < 16 && img.px[4 * i + 2] < 16 {
			n += 1
		}
	}
	return n
}

RED :: [3]int{255, 0, 0}
BG :: [3]int{247, 247, 250} // BACKGROUND (0.97, 0.97, 0.98) in bytes

// Interior rectangle probes and background probes, before and after each document change.
expect_scene :: proc(t: ^testing.T, h: ^Host, fx: ^gputest.Fixture, m: window.Metrics, moved: bool, what: string) {
	img, ok := render_offscreen(t, h, fx, m)
	if !ok {
		return
	}
	scale := m.scale
	left_interior := probe(img, 95, 95, scale) // inside the box at x = 40..140
	right_interior := probe(img, 215, 95, scale) // inside the box at x = 160..260
	testing.expectf(t, near(left_interior, RED if !moved else BG, 3), "%s @%vx: left interior %v", what, scale, left_interior)
	testing.expectf(t, near(right_interior, RED if moved else BG, 3), "%s @%vx: right interior %v", what, scale, right_interior)
	far := probe(img, 305, 205, scale) // away from the 20-point grid dots
	testing.expectf(t, near(far, BG, 3), "%s @%vx: far background %v", what, scale, far)
	// Not an empty or uniform image: a box-sized region is red.
	red := count_red(img)
	area := int(100 * 100 * scale * scale)
	testing.expectf(t, red > area / 2 && red <= area, "%s @%vx: %d red pixels for an area of %d", what, scale, red, area)
	free_all(context.temp_allocator)
}

readback_at :: proc(t: ^testing.T, scale: f64) {
	// The fixture lives at this stable address and is destroyed last, after the host.
	fx: gputest.Fixture
	if st := gputest.init(&fx); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {
		return
	}
	defer testing.expect_value(t, gputest.destroy(&fx), gputest.Status.Ok)
	renderer := gputest.renderer(&fx)
	if !testing.expect(t, renderer != nil && gpu.ready(renderer), "ready fixture renderer") {
		return
	}
	h, opened := host_make_open(SMOKE_FIXTURE, false)
	if !opened {
		testing.expect(t, false, "open")
		return
	}
	defer host_free(h)
	if !testing.expectf(t, host_init_render(h, renderer), "render init: %s", diag_text(h)) {
		return
	}
	m := window.Metrics {
		width    = 320,
		height   = 240,
		scale    = scale,
		pixel_w  = int(320 * scale),
		pixel_h  = int(240 * scale),
		revision = 2,
	}
	host_resize(nil, h, m)
	expect_scene(t, h, &fx, m, false, "initial")
	drag_box(h, 90, 210)
	testing.expect_value(t, x_of(h, "box"), 160.0)
	expect_scene(t, h, &fx, m, true, "after move")
	testing.expect(t, press(h, window.KEY_Z, {.Command}))
	expect_scene(t, h, &fx, m, false, "after undo")
	testing.expect(t, press(h, window.KEY_Z, {.Command, .Shift}))
	expect_scene(t, h, &fx, m, true, "after redo")
}

@(test)
offscreen_readback_at_1x :: proc(t: ^testing.T) {
	readback_at(t, 1)
}

@(test)
offscreen_readback_at_2x :: proc(t: ^testing.T) {
	readback_at(t, 2)
}
