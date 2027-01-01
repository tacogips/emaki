#+build darwin
#+test
package emaki_drawing_window

// Real offscreen GPU readback of the window's production rendering path: host_init_render,
// compose_prepare, compose_encode (toolbar_build, toolbar_validate, toolbar_emit and the
// drawing_view frame) into a private BGRA8 color at 1x and 2x, a staged copy and a waited
// completion. A missing device, an empty picture or a failed command fails the test (there is
// no skip path). No AppKit window is created and no file outside a sandbox below the Raven output directory is
// touched. Every positive check has a negative control, among them a blank picture, a stale
// highlight expectation, a wrong attachment, a held frame and a duplicate completion.
//
// Every GPU resource comes from vendor/gekko/gputest and vendor/gekko/gpu: this file holds no
// native handle, selector, blit or instrumentation of its own.

import "core:testing"
import "core:fmt"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import g "../drawing_input"
import v "../drawing_view"
import gpu "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import paths "../../vendor/gekko/paths"
import window "../../vendor/gekko/window"

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA, tightly packed, temp allocated
}

metrics_at :: proc(w, h, scale: f64, rev: u64) -> window.Metrics {
	return window.Metrics{width = w, height = h, scale = scale, pixel_w = int(w * scale), pixel_h = int(h * scale), revision = rev}
}

// The fixture owns the renderer. It lives in the test's own frame at one stable address on the
// creating thread, is destroyed last (after every host) and is never copied.
gpu_fixture :: proc(t: ^testing.T, fx: ^gt.Fixture) -> bool {
	if st := gt.init(fx); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {
		return false
	}
	rend := gt.renderer(fx)
	if !testing.expect(t, rend != nil && gpu.ready(rend), "the fixture borrows a ready renderer") {
		testing.expect_value(t, gt.destroy(fx), gt.Status.Ok)
		return false
	}
	return true
}

gpu_fixture_destroy :: proc(t: ^testing.T, fx: ^gt.Fixture) {
	testing.expect_value(t, gt.destroy(fx), gt.Status.Ok)
}

// Opens a headless demo host with real painters bound to the fixture's renderer and the given
// metrics delivered through the resize hook.
gpu_open :: proc(t: ^testing.T, fx: ^gt.Fixture, m: window.Metrics) -> (h: ^Host, ok: bool) {
	h, ok = host_make_demo(false)
	if !testing.expect(t, ok, "the demo opens") {
		return nil, false
	}
	return gpu_bind(t, h, fx, m)
}

gpu_open_file :: proc(t: ^testing.T, fx: ^gt.Fixture, path: string, m: window.Metrics) -> (h: ^Host, ok: bool) {
	h, ok = host_make_file(path, false)
	if !testing.expect(t, ok, "the file opens") {
		return nil, false
	}
	return gpu_bind(t, h, fx, m)
}

gpu_bind :: proc(t: ^testing.T, h: ^Host, fx: ^gt.Fixture, m: window.Metrics) -> (^Host, bool) {
	r := gt.renderer(fx)
	if !testing.expect(t, r != nil, "the fixture renderer is live") {
		host_free(h)
		return nil, false
	}
	if !testing.expectf(t, host_init_render(h, r), "render init: %s", diag_text(h)) {
		host_free(h)
		return nil, false
	}
	h.renderer = r
	host_resize(nil, h, m)
	return h, true
}

// Waits to a terminal status. `.Pending` keeps the pin and permits another wait.
wait_terminal :: proc(k: ^gt.Command) -> gt.Status {
	st := gt.wait(k)
	for st == .Pending {
		st = gt.wait(k)
	}
	return st
}

// Commits work that was recorded (even partially), waits to a terminal status and closes it.
// Used when the compose reported an error or staging failed recoverably: the recorded commands
// are still real work. A refused commit leaves the command unsubmitted, so it is discarded.
settle_recorded :: proc(t: ^testing.T, k: ^gt.Command) {
	if st := gt.commit(k); !testing.expectf(t, st == .Ok, "gputest.commit: %v", st) {
		testing.expect_value(t, gt.discard(k), gt.Status.Ok)
		return
	}
	st := wait_terminal(k)
	testing.expectf(t, st == .Ok, "settling wait: %v", st)
	testing.expect_value(t, gt.close(k), gt.Status.Ok)
}

// Prepares slot 0 and encodes it into a private color, stages the final copy, submits, waits
// for a terminal status and decodes. Unless `hold` is set the ticket is retired; with `hold` the
// live ticket is returned only after the image was built and the caller owes frame_done. Every
// failure retires a live ticket exactly once, after the terminal wait or the discard.
render_offscreen :: proc(t: ^testing.T, h: ^Host, fx: ^gt.Fixture, m: window.Metrics, want_canvas: bool, hold := false) -> (img: Image, sub: v.Submission, ok: bool) {
	hs := &h.slots[0]
	target: paths.Target
	perr: Compose_Error
	{
		NS.scoped_autoreleasepool()
		target, perr = compose_prepare(h, 0, m, nil)
	}
	if !testing.expectf(t, perr == .None, "compose_prepare: %v %s", perr, diag_text(h)) {
		return
	}
	defer toolbar_release(&hs.tb) // after the wait below: the sprites are no longer in flight
	w, ht := target.pixels.x, target.pixels.y
	size := [2]int{w, ht}
	color: gt.Color
	if st := gt.make_color(fx, &color, size, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {
		return
	}
	defer testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
	cmd: gt.Command
	if st := gt.begin(fx, &cmd, &color, size); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {
		return
	}
	defer testing.expect_value(t, gt.discard(&cmd), gt.Status.Ok) // an empty no-op once closed

	bg := CANVAS_BACKGROUND
	rpd, pst := gt.pass(&cmd, .Clear, gpu.Clear_Color{bg[0], bg[1], bg[2], bg[3]})
	if !testing.expectf(t, pst == .Ok && rpd != nil, "gputest.pass: %v", pst) {
		return
	}
	real_cmd := gt.handle(&cmd)
	if !testing.expect(t, real_cmd != nil, "recording command handle") {
		return
	}
	enc_sub: v.Submission
	eerr: Compose_Error
	{
		NS.scoped_autoreleasepool()
		enc_sub, eerr = compose_encode(h, 0, real_cmd, rpd, target)
	}
	if eerr != .None {
		// Partial compose: whatever was recorded is submitted and waited, then the debt is retired.
		settle_recorded(t, &cmd)
		if enc_sub.frame != nil {
			_ = v.frame_done(enc_sub)
		}
		testing.expectf(t, false, "compose_encode: %v %s", eerr, diag_text(h))
		return
	}
	testing.expectf(t, (enc_sub.frame != nil) == want_canvas, "a canvas submission exists exactly when the canvas is visible (got %v)", enc_sub.frame != nil)
	if st := gt.stage_bgra(&cmd, size); st != .Ok {
		// A recoverable failure before the blit leaves the render work valid: submit and wait, no capture.
		testing.expectf(t, false, "gputest.stage_bgra: %v", st)
		settle_recorded(t, &cmd)
		if enc_sub.frame != nil {
			_ = v.frame_done(enc_sub)
		}
		return
	}
	if st := gt.commit(&cmd); !testing.expectf(t, st == .Ok, "gputest.commit: %v", st) {
		testing.expect_value(t, gt.discard(&cmd), gt.Status.Ok)
		if enc_sub.frame != nil {
			_ = v.frame_done(enc_sub)
		}
		return
	}
	wst := wait_terminal(&cmd)
	good := testing.expectf(t, wst == .Ok, "command status %v", wst)
	bgra: []u8
	if good {
		got, tst := gt.take_bgra(&cmd)
		if testing.expectf(t, tst == .Ok, "gputest.take_bgra: %v", tst) &&
		   testing.expectf(t, len(got) == 4 * w * ht, "readback length %d want %d", len(got), 4 * w * ht) {
			bgra = got
		} else if got != nil {
			delete(got)
		}
	}
	closed := testing.expect_value(t, gt.close(&cmd), gt.Status.Ok)
	defer if bgra != nil {delete(bgra)}
	if !good || bgra == nil || !closed {
		// Failure: the live ticket is retired here, even when hold was requested.
		if enc_sub.frame != nil {
			testing.expect_value(t, v.frame_done(enc_sub), v.Error.None)
		}
		return
	}
	img = Image {
		w  = w,
		h  = ht,
		px = make([]u8, w * ht * 4, context.temp_allocator),
	}
	for i in 0 ..< w * ht {
		img.px[4 * i + 0] = bgra[4 * i + 2]
		img.px[4 * i + 1] = bgra[4 * i + 1]
		img.px[4 * i + 2] = bgra[4 * i + 0]
		img.px[4 * i + 3] = bgra[4 * i + 3]
	}
	if hold {
		// The explicitly requested obligation transfers only now, after a successful image.
		sub = enc_sub
	} else if enc_sub.frame != nil {
		testing.expect_value(t, v.frame_done(enc_sub), v.Error.None)
	}
	return img, sub, true
}

// ---- pixel helpers -------------------------------------------------------------------------------

rgb_of :: proc(c: [4]f32) -> [3]int {
	return {int(c[0] * 255 + 0.5), int(c[1] * 255 + 0.5), int(c[2] * 255 + 0.5)}
}

px_at :: proc(img: Image, lx, ly, scale: f64) -> [3]int {
	x := min(max(int(lx * scale), 0), img.w - 1)
	y := min(max(int(ly * scale), 0), img.h - 1)
	i := 4 * (y * img.w + x)
	return {int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}
}

rgb_near :: proc(a, b: [3]int, tol: int) -> bool {
	for k in 0 ..< 3 {
		if abs(a[k] - b[k]) > tol {
			return false
		}
	}
	return true
}

// Physical pixel range of a logical box, clamped to the image.
box_range :: proc(img: Image, b: Box, scale: f64) -> (x0, y0, x1, y1: int) {
	x0 = clamp(int(b.x * scale), 0, img.w)
	y0 = clamp(int(b.y * scale), 0, img.h)
	x1 = clamp(int((b.x + b.w) * scale), 0, img.w)
	y1 = clamp(int((b.y + b.h) * scale), 0, img.h)
	return
}

// Pixels of the box in which the two pictures differ in any channel.
diff_in :: proc(a, b: Image, bx: Box, scale: f64) -> int {
	if a.w != b.w || a.h != b.h {
		return -1
	}
	x0, y0, x1, y1 := box_range(a, bx, scale)
	n := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			i := 4 * (y * a.w + x)
			if a.px[i] != b.px[i] || a.px[i + 1] != b.px[i + 1] || a.px[i + 2] != b.px[i + 2] {
				n += 1
			}
		}
	}
	return n
}

// Pixels of the box that differ from `ref` by more than `tol` in some channel.
count_off :: proc(img: Image, bx: Box, scale: f64, ref: [3]int, tol: int) -> int {
	x0, y0, x1, y1 := box_range(img, bx, scale)
	n := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			i := 4 * (y * img.w + x)
			if !rgb_near({int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}, ref, tol) {
				n += 1
			}
		}
	}
	return n
}

// Pure blue pixels (the demo line's stroke).
count_blue :: proc(img: Image, bx: Box, scale: f64) -> int {
	x0, y0, x1, y1 := box_range(img, bx, scale)
	n := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			i := 4 * (y * img.w + x)
			if img.px[i] < 40 && img.px[i + 1] < 40 && img.px[i + 2] > 200 {
				n += 1
			}
		}
	}
	return n
}

blank_image :: proc(w, h: int) -> Image {
	img := Image {
		w  = w,
		h  = h,
		px = make([]u8, w * h * 4, context.temp_allocator),
	}
	bg := rgb_of({f32(CANVAS_BACKGROUND[0]), f32(CANVAS_BACKGROUND[1]), f32(CANVAS_BACKGROUND[2]), 1})
	for i in 0 ..< w * h {
		img.px[4 * i] = u8(bg[0])
		img.px[4 * i + 1] = u8(bg[1])
		img.px[4 * i + 2] = u8(bg[2])
		img.px[4 * i + 3] = 255
	}
	return img
}

expected_fill :: proc(f: Facts, ctl: Ctl) -> [3]int {
	st := ctl_state(f, ctl)
	switch {
	case !st.enabled:
		return rgb_of(COL_DISABLED)
	case st.active:
		return rgb_of(COL_ACTIVE)
	}
	return rgb_of(COL_CELL)
}

// The chip and its label are centred as a group. Find the chip from the real pixels
// so it cannot contribute to the glyph count and its x does not depend on the font.
chip_pixels :: proc(img: Image, cell: Box, scale: f64, rgb: [3]int) -> (bounds: [4]int, count: int) {
	x0, y0, x1, y1 := box_range(img, cell, scale)
	bounds = {x1, y1, x0, y0}
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			i := 4 * (y * img.w + x)
			got := [3]int{int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}
			if rgb_near(got, rgb, 4) {
				bounds = {min(bounds[0], x), min(bounds[1], y), max(bounds[2], x + 1), max(bounds[3], y + 1)}
				count += 1
			}
		}
	}
	return
}

// Whether the picture shows the toolbar of the facts: the bar background, every visible
// control's fill (the active highlight and the disabled state), the swatch chips, rendered
// label glyphs in every cell and the status line text. Returns the first mismatch.
toolbar_check :: proc(l: ^Layout, f: Facts, img: Image, scale: f64) -> (ok: bool, why: string) {
	if !rgb_near(px_at(img, l.size.x - 2, 2, scale), rgb_of(COL_BAR), 4) {
		return false, "the bar background is missing"
	}
	for ctl in Ctl {
		if !l.visible[ctl] {
			continue
		}
		cell := l.cells[ctl]
		fill := expected_fill(f, ctl)
		got := px_at(img, cell.x + 2, cell.y + 2, scale)
		if !rgb_near(got, fill, 4) {
			return false, fmt.tprintf("%v fill %v, expected %v", ctl, got, fill)
		}
		label := cell
		switch ctl {
		case .Cyan, .Green, .Red:
			chip, count := chip_pixels(img, cell, scale, rgb_of(swatch_rgba(ctl_swatch(ctl))))
			side := int(14 * scale)
			if count != side * side || chip[2]-chip[0] != side || chip[3]-chip[1] != side ||
			   chip[1] != int((cell.y+8)*scale) || chip[0] < int((cell.x+8)*scale) {
				return false, fmt.tprintf("%v chip has %d pixels in %v", ctl, count, chip)
			}
			label.x = f64(chip[2])/scale + 6
			label.w = cell.x + cell.w - 8 - label.x
		case .Select, .Pen, .Rect, .Ellipse, .Line, .Arrow, .Width_Minus, .Width_Plus, .Zoom_Minus, .Zoom_Plus, .Undo, .Redo, .Save:
		}
		if count_off(img, label, scale, fill, 40) < 15 {
			return false, fmt.tprintf("%v shows no label glyphs", ctl)
		}
	}
	if count_off(img, l.status, scale, rgb_of(COL_BAR), 12) < 50 {
		return false, "the status line shows no text"
	}
	return true, ""
}

// ---- the scene at 1x and 2x ------------------------------------------------------------------------

@(test)
test_gpu_toolbar_and_canvas_readback_at_1x :: proc(t: ^testing.T) {
	scene_at(t, 1)
}

@(test)
test_gpu_toolbar_and_canvas_readback_at_2x :: proc(t: ^testing.T) {
	scene_at(t, 2)
}

scene_at :: proc(t: ^testing.T, scale: f64) {
	fx: gt.Fixture
	if !gpu_fixture(t, &fx) {
		return
	}
	defer gpu_fixture_destroy(t, &fx)
	m := metrics_at(1100, 720, scale, 2)
	h, ok := gpu_open(t, &fx, m)
	if !ok {
		return
	}
	defer host_free(h)
	l := &h.layout
	canvas := l.canvas
	testing.expect(t, l.valid && l.canvas_valid)

	// Base picture: the demo, Pen and the default swatch active, Undo and Redo disabled.
	img0, _, ok0 := render_offscreen(t, h, &fx, m, true)
	if !ok0 {return}
	f0 := host_facts(h)
	good, why := toolbar_check(l, f0, img0, scale)
	testing.expectf(t, good, "base toolbar @%vx: %s", scale, why)
	testing.expect(t, ctl_state(f0, .Pen).active && !ctl_state(f0, .Undo).enabled)
	// Negative controls of the checker itself: a blank picture and a stale expectation.
	blank := blank_image(img0.w, img0.h)
	bad, _ := toolbar_check(l, f0, blank, scale)
	testing.expect(t, !bad, "a blank picture must not pass as a toolbar")
	testing.expect(t, count_blue(img0, canvas, scale) > 10, "the demo line is drawn on the canvas")
	testing.expect(t, count_blue(blank, canvas, scale) == 0)

	// Erase only Red's chip on a copy. Every other pixel stays at the baseline.
	pixels, copy_err := make([]u8, len(img0.px), context.temp_allocator)
	if !testing.expect(t, copy_err == nil) do return
	copy(pixels, img0.px)
	missing := Image{w = img0.w, h = img0.h, px = pixels}
	chip, _ := chip_pixels(img0, l.cells[Ctl.Red], scale, rgb_of(swatch_rgba(ctl_swatch(.Red))))
	fill := expected_fill(f0, .Red)
	for y in chip[1] ..< chip[3] {
		for x in chip[0] ..< chip[2] {
			i := 4 * (y * missing.w + x)
			for component, channel in fill {
				missing.px[i + channel] = u8(component)
			}
		}
	}
	bad, why = toolbar_check(l, f0, missing, scale)
	testing.expect(t, !bad && strings.has_prefix(why, "Red chip"), "erasing Red's chip must fail the chip check")

	// Tool and swatch change: the highlights move, the canvas does not.
	press_ctl(h, .Rect)
	press_ctl(h, .Red)
	img1, _, ok1 := render_offscreen(t, h, &fx, m, true)
	if !ok1 {return}
	f1 := host_facts(h)
	testing.expect(t, ctl_state(f1, .Rect).active && ctl_state(f1, .Red).active && !ctl_state(f1, .Pen).active && !ctl_state(f1, .Cyan).active)
	good, why = toolbar_check(l, f1, img1, scale)
	testing.expectf(t, good, "Rect and Red active @%vx: %s", scale, why)
	stale, _ := toolbar_check(l, f0, img1, scale)
	testing.expect(t, !stale, "the old Pen highlight must no longer be painted")
	early, _ := toolbar_check(l, f1, img0, scale)
	testing.expect(t, !early, "the new highlight must not appear before the change")
	testing.expect_value(t, diff_in(img0, img1, canvas, scale), 0)

	// A live drag previews the rectangle inside its bounds and nowhere else on the canvas.
	rect := Box{canvas.x + 40, canvas.y + 48, 120, 64}
	zone := Box{rect.x - 6, rect.y - 6, rect.w + 12, rect.h + 12}
	pointer(h, .Down, rect.x, rect.y)
	pointer(h, .Drag, rect.x + rect.w, rect.y + rect.h)
	_, has_preview := g.preview(host_ctrl(h))
	testing.expect(t, has_preview, "a drag has a live preview")
	img_pv, _, okp := render_offscreen(t, h, &fx, m, true)
	if !okp {return}
	in_pv := diff_in(img1, img_pv, zone, scale)
	all_pv := diff_in(img1, img_pv, canvas, scale)
	testing.expectf(t, in_pv > 40, "the preview changes the pixels of its rectangle (%d)", in_pv)
	testing.expect_value(t, all_pv - in_pv, 0)

	// Release commits: the final picture differs from the base only inside the rectangle.
	pointer(h, .Up, rect.x + rect.w, rect.y + rect.h)
	img_fin, _, okf := render_offscreen(t, h, &fx, m, true)
	if !okf {return}
	in_fin := diff_in(img1, img_fin, zone, scale)
	testing.expectf(t, in_fin > 40, "the committed rectangle is visible (%d)", in_fin)
	testing.expect_value(t, diff_in(img1, img_fin, canvas, scale) - in_fin, 0)
	f_fin := host_facts(h)
	testing.expect(t, f_fin.undo_depth == 1 && ctl_state(f_fin, .Undo).enabled)
	good, why = toolbar_check(l, f_fin, img_fin, scale)
	testing.expectf(t, good, "toolbar after the edit @%vx: %s", scale, why)

	// Undo returns to the base canvas exactly; redo returns to the final one exactly.
	press_ctl(h, .Undo)
	img_un, _, oku := render_offscreen(t, h, &fx, m, true)
	if !oku {return}
	testing.expect_value(t, diff_in(img1, img_un, canvas, scale), 0)
	testing.expect(t, diff_in(img_fin, img_un, canvas, scale) > 40, "undo is visible")
	f_un := host_facts(h)
	good, why = toolbar_check(l, f_un, img_un, scale)
	testing.expectf(t, good, "toolbar after undo @%vx: %s", scale, why)
	press_ctl(h, .Redo)
	img_re, _, okr := render_offscreen(t, h, &fx, m, true)
	if !okr {return}
	testing.expect_value(t, diff_in(img_fin, img_re, canvas, scale), 0)
	ok2, why2 := lc_invariants(&h.lc)
	testing.expectf(t, ok2, "%s", why2)
}

// ---- clipping ----------------------------------------------------------------------------------------

@(test)
test_gpu_canvas_is_clipped_to_its_viewport_at_1x :: proc(t: ^testing.T) {
	clip_at(t, 1)
}

@(test)
test_gpu_canvas_is_clipped_to_its_viewport_at_2x :: proc(t: ^testing.T) {
	clip_at(t, 2)
}

clip_at :: proc(t: ^testing.T, scale: f64) {
	fx: gt.Fixture
	if !gpu_fixture(t, &fx) {
		return
	}
	defer gpu_fixture_destroy(t, &fx)
	m := metrics_at(1100, 720, scale, 2)
	h, ok := gpu_open(t, &fx, m)
	if !ok {
		return
	}
	defer host_free(h)
	canvas := h.layout.canvas
	above := Box{0, 0, h.layout.size.x, canvas.y}
	// Match the Modified indicator on both frames. A one-point horizontal
	// pan leaves the vertical clipping test and the demo line height intact.
	px, py := canvas.x + 600, canvas.y + 300
	_ = key(h, window.KEY_SPACE)
	pointer(h, .Down, px, py)
	pointer(h, .Drag, px + 1, py)
	pointer(h, .Up, px + 1, py)
	_ = key(h, window.KEY_SPACE, {}, .Up)
	testing.expect(t, !h.lc.clean)
	base, _, okb := render_offscreen(t, h, &fx, m, true)
	if !okb {return}
	inside_before := count_blue(base, canvas, scale)
	testing.expect(t, inside_before > 10, "the demo line is visible before panning")
	testing.expect_value(t, count_blue(base, above, scale), 0)
	// Space + drag pans the canvas up by 17 points: the 2.5 point line now straddles the top
	// edge of the canvas, mostly outside it.
	_ = key(h, window.KEY_SPACE)
	pointer(h, .Down, px, py)
	pointer(h, .Drag, px, py - 17)
	pointer(h, .Up, px, py - 17)
	_ = key(h, window.KEY_SPACE, {}, .Up)
	cam := host_canvas(h).camera
	testing.expect(t, cam.pan_y > 16.5 && cam.pan_y < 17.5, "the canvas was panned")
	img, _, okp := render_offscreen(t, h, &fx, m, true)
	if !okp {return}
	testing.expect_value(t, count_blue(img, above, scale), 0)
	testing.expect(t, count_blue(img, canvas, scale) < inside_before / 2, "the line left the visible canvas")
	// With matching status the entire toolbar must be byte identical.
	testing.expect_value(t, diff_in(base, img, above, scale), 0)
}

// ---- encode rejections and the debt protocol --------------------------------------------------------

@(test)
test_gpu_zero_canvas_encodes_the_toolbar_without_a_debt :: proc(t: ^testing.T) {
	fx: gt.Fixture
	if !gpu_fixture(t, &fx) {
		return
	}
	defer gpu_fixture_destroy(t, &fx)
	m := metrics_at(360, 100, 1, 2)
	h, ok := gpu_open(t, &fx, m)
	if !ok {
		return
	}
	defer host_free(h)
	testing.expect(t, h.layout.valid && !h.layout.canvas_valid, "no canvas remains below the toolbar")
	img, sub, okr := render_offscreen(t, h, &fx, m, false, true)
	if !okr {return}
	testing.expect(t, sub.frame == nil, "no canvas submission: nothing is owed to drawing_view")
	testing.expect_value(t, v.frame_done(sub), v.Error.Stale)
	testing.expect(t, rgb_near(px_at(img, 358, 2, 1), rgb_of(COL_BAR), 4), "the toolbar is drawn over the whole target")
	testing.expect(t, count_off(img, Box{0, 0, 360, 100}, 1, rgb_of(COL_BAR), 40) > 200, "labels and cells are painted")
	testing.expect_value(t, v.frame_destroy(&h.slots[0].frame), v.Error.None)
}

// Synchronous context of one rejected-attachment observation: the host, the borrowed diagnostic
// descriptor and the target, plus the route's own error and submission slots.
Reject_Ctx :: struct {
	h:      ^Host,
	pass:   ^gpu.Pass, // borrowed from the diagnostic child, unchanged through validation
	target: paths.Target,
	sub:    v.Submission,
	err:    Compose_Error,
}

// Uses only the supplied observed command. Success means the attachment was accepted.
reject_callback :: proc(cmd: ^gpu.Command, user: rawptr) -> bool {
	c := (^Reject_Ctx)(user)
	c.sub, c.err = compose_encode(c.h, 0, cmd, c.pass, c.target)
	return c.err == .None
}

@(test)
test_gpu_wrong_attachments_are_rejected_before_any_debt :: proc(t: ^testing.T) {
	fx: gt.Fixture
	if !gpu_fixture(t, &fx) {
		return
	}
	defer gpu_fixture_destroy(t, &fx)
	m := metrics_at(1100, 720, 1, 2)
	h, ok := gpu_open(t, &fx, m)
	if !ok {
		return
	}
	defer host_free(h)
	hs := &h.slots[0]
	target: paths.Target
	perr: Compose_Error
	{
		NS.scoped_autoreleasepool()
		target, perr = compose_prepare(h, 0, m, nil)
	}
	if !testing.expectf(t, perr == .None, "compose_prepare: %v %s", perr, diag_text(h)) {
		return
	}
	defer toolbar_release(&hs.tb)
	full := [2]int{target.pixels.x, target.pixels.y}
	// Wrong size, then wrong pixel format: both refused, neither leaves a held frame.
	cases := [2]struct {
		size: [2]int,
		kind: gt.Diagnostic_Kind,
	}{{{target.pixels.x - 1, target.pixels.y}, .BGRA}, {full, .RGBA}}
	for c, i in cases {
		// A valid full-size color and recording command, plus the bad attachment as a diagnostic child.
		color: gt.Color
		if st := gt.make_color(&fx, &color, full, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {
			return
		}
		cmd: gt.Command
		if st := gt.begin(&fx, &cmd, &color, full); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {
			testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
			return
		}
		diag: gt.Diagnostic_Pass
		if st := gt.make_diagnostic_pass(&fx, &diag, c.size, c.kind); !testing.expectf(t, st == .Ok, "gputest.make_diagnostic_pass %d: %v", i, st) {
			testing.expect_value(t, gt.discard(&cmd), gt.Status.Ok)
			testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
			return
		}
		d_pass, dst := gt.diagnostic_pass(&diag, &cmd)
		if testing.expectf(t, dst == .Ok && d_pass != nil, "gputest.diagnostic_pass %d: %v", i, dst) {
			ctx := Reject_Ctx{h = h, pass = d_pass, target = target}
			counts, event_count, invoked, callback_ok, ost := gt.observe(&cmd, reject_callback, &ctx, nil)
			testing.expectf(t, invoked && !callback_ok && ost == .Ok, "case %d observation: invoked=%v callback_ok=%v status=%v", i, invoked, callback_ok, ost)
			testing.expectf(t, ctx.err != .None, "case %d is rejected", i)
			testing.expectf(t, ctx.sub.frame == nil, "case %d leaves no submission debt", i)
			testing.expect_value(t, event_count, 0)
			// A rejected attachment never opens or ends an encoder and never draws.
			testing.expectf(t, counts == gt.Counts{}, "case %d reached the encoder: %v", i, counts)
		}
		// Discard the unused command, release its color, then the diagnostic child.
		testing.expect_value(t, gt.discard(&cmd), gt.Status.Ok)
		testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
		testing.expect_value(t, gt.release_diagnostic_pass(&diag), gt.Status.Ok)
		testing.expect_value(t, v.frame_destroy(&h.slots[0].frame), v.Error.None)
		if i == 0 {
			// The rejected encoder acquired no debt. Retire its toolbar
			// payload too, as host_draw does before reusing the slot.
			toolbar_release(&hs.tb)
			{
				NS.scoped_autoreleasepool()
				target, perr = compose_prepare(h, 0, m, nil)
			}
			if !testing.expectf(t, perr == .None, "compose_prepare again: %v", perr) {
				return
			}
		}
	}
}

@(test)
test_gpu_held_frame_cannot_be_destroyed_and_completes_once :: proc(t: ^testing.T) {
	fx: gt.Fixture
	if !gpu_fixture(t, &fx) {
		return
	}
	defer gpu_fixture_destroy(t, &fx)
	m := metrics_at(1100, 720, 1, 2)
	h, ok := gpu_open(t, &fx, m)
	if !ok {
		return
	}
	defer host_free(h)
	_, sub, okr := render_offscreen(t, h, &fx, m, true, true)
	if !okr {return}
	testing.expect(t, sub.frame != nil, "a visible canvas owes one completion")
	testing.expect_value(t, v.frame_destroy(&h.slots[0].frame), v.Error.Busy)
	testing.expect_value(t, v.frame_done(sub), v.Error.None)
	testing.expect_value(t, v.frame_done(sub), v.Error.Stale)
	testing.expect_value(t, v.frame_destroy(&h.slots[0].frame), v.Error.None)
}

// ---- saved and reopened -------------------------------------------------------------------------------

@(test)
test_gpu_saved_file_reopens_to_the_same_canvas_pixels :: proc(t: ^testing.T) {
	fx: gt.Fixture
	if !gpu_fixture(t, &fx) {
		return
	}
	// Registered before every host so each host releases before its renderer.
	defer gpu_fixture_destroy(t, &fx)
	dir, path, fok := fixture_sandbox(t)
	if !fok {return}
	defer sandbox_remove(dir, "fixture.json")
	m := metrics_at(1100, 720, 1, 2)
	ha, aok := gpu_open_file(t, &fx, path, m)
	if !aok {return}
	defer host_free(ha)
	hc, cok := gpu_open_file(t, &fx, path, m) // the unedited document, kept as the control
	if !cok {return}
	defer host_free(hc)
	canvas := ha.layout.canvas
	press_ctl(ha, .Rect)
	drag_rect(ha, 40, 48, 160, 112)
	zone := Box{canvas.x + 34, canvas.y + 42, 132, 76}
	final_img, _, ok1 := render_offscreen(t, ha, &fx, m, true)
	if !ok1 {return}
	orig_img, _, ok2 := render_offscreen(t, hc, &fx, m, true)
	if !ok2 {return}
	testing.expect(t, diff_in(orig_img, final_img, zone, 1) > 40, "the edit is visible")
	testing.expect(t, key(ha, window.KEY_S, {.Command}))
	testing.expect(t, ha.lc.baseline == 2 && ha.lc.clean, "the edit was saved")
	hb, bok := gpu_open_file(t, &fx, path, m)
	if !bok {return}
	defer host_free(hb)
	reopened, _, ok3 := render_offscreen(t, hb, &fx, m, true)
	if !ok3 {return}
	testing.expect_value(t, diff_in(final_img, reopened, canvas, 1), 0)
	testing.expect(t, diff_in(orig_img, reopened, zone, 1) > 40, "the reopened picture is not the original one")
}
