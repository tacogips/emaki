#+build darwin
#+test
package emaki_strip_window_example

// Real offscreen readback of the two example panes through the host's production composition
// and encode path (the same host_begin_attempt, host_encode_slot and host_encoded the draw hook
// uses): a real CoreText text backend, a real paths painter for the canvas pane's typed custom
// operation, and a private color and command owned by the public Gekko gputest fixture.
// Rendering, staging, submission, waiting and readback go through vendor/gekko/gputest and
// vendor/gekko/gpu only. A missing device or a failed command fails the test; no window is
// created and no GUI is launched.
//
// Geometry is literal: 960 x 600 points at 2x, two columns of one third at x = 0 and 328,
// header 24 points high, panes 576 high.

import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import sw ".."
import strip "../../strip"
import ctl "../../strip_controller"
import gpu "../../../vendor/gekko/gpu"
import gt "../../../vendor/gekko/gputest"
import gtext "../../../vendor/gekko/text"

SCALE :: 2

Shot :: struct {
	w, h: int,
	px:   []u8, // RGBA, tightly packed, temp allocated
}

Gpu_Text :: struct {
	tp: gtext.Painter,
}

gpu_text_make :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: sw.Text_Made, ok: bool) {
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
	return sw.Text_Made{sprite = sp, bytes = bm.width * bm.height * 4, ascent = met.ascent, descent = met.descent, advance = met.advance},
		true
}

gpu_text_destroy :: proc(user: rawptr, sprite: ^gtext.Sprite) {
	gtext.sprite_destroy(sprite)
}

Rig_Stage :: enum u8 {
	None,
	Fixture,
	Painter,
	Host,
}

// A rig lives at one stable heap address on its creating thread and is never copied.
Gpu_Rig :: struct {
	fixture:           gt.Fixture,
	renderer:          ^gpu.Renderer, // borrowed from the fixture
	gx:                Gpu_Text,
	host:              sw.Host,
	m:                 sw.Metrics_In,
	editor:            ^Editor_Pane,
	canvas:            ^Canvas_Pane,
	editor_registered: bool,
	canvas_registered: bool,
	stage:             Rig_Stage,
	seq:               u32,
	now:               u64,
}

// Unwinds whatever construction reached, in reverse dependency order: the host destroys the
// registered panes exactly once, unregistered panes are destroyed by their own callbacks, then
// the painter, the fixture and the storage.
rig_destroy :: proc(t: ^testing.T, g: ^Gpu_Rig) {
	if g.stage >= .Host {
		testing.expect(t, sw.host_destroy(&g.host), "host_destroy")
	}
	if g.editor != nil && !g.editor_registered {
		editor_destroy(0, g.editor)
	}
	if g.canvas != nil && !g.canvas_registered {
		canvas_destroy(0, g.canvas)
	}
	if g.stage >= .Painter {
		gtext.painter_destroy(&g.gx.tp)
	}
	if g.stage >= .Fixture {
		testing.expect_value(t, gt.destroy(&g.fixture), gt.Status.Ok)
	}
	free(g)
	free_all(context.temp_allocator)
}

// An editor column and a canvas column, the editor focused, a window that is active.
rig_make :: proc(t: ^testing.T) -> ^Gpu_Rig {
	g := new(Gpu_Rig)
	if st := gt.init(&g.fixture); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {
		free(g)
		return nil
	}
	g.stage = .Fixture
	g.renderer = gt.renderer(&g.fixture)
	if !testing.expect(t, g.renderer != nil && gpu.ready(g.renderer), "borrowed renderer is ready") {
		rig_destroy(t, g)
		return nil
	}
	if e := gtext.painter_init(&g.gx.tp, g.renderer); !testing.expectf(t, e == .None, "painter_init: %v", e) {
		rig_destroy(t, g)
		return nil
	}
	g.stage = .Painter
	env := sw.Env {
		user = &g.gx,
		text = sw.Text_Backend{user = &g.gx, make = gpu_text_make, destroy = gpu_text_destroy},
	}
	if !testing.expect_value(t, sw.host_init(&g.host, env, sw.host_default_config()), sw.Host_Status.Ok) {
		rig_destroy(t, g)
		return nil
	}
	g.stage = .Host
	g.m = sw.Metrics_In {
		width    = 960,
		height   = 600,
		scale    = SCALE,
		pixel_w  = 960 * SCALE,
		pixel_h  = 600 * SCALE,
		revision = 2,
	}
	sw.host_resize(&g.host, g.m, 0)
	g.editor = editor_pane_new(EDITOR_SEED)
	g.canvas = canvas_pane_new(g.renderer, &g.gx.tp)
	if !testing.expect(t, g.editor != nil && g.canvas != nil, "pane allocation") {
		rig_destroy(t, g)
		return nil
	}
	_, st1 := sw.host_add_pane(
		&g.host,
		sw.Registration{kind = ctl.Pane_Kind.Code_Editor, title = "編集 1", width = strip.proportion(1, 3), user = g.editor, ops = editor_ops()},
		0,
	)
	g.editor_registered = st1 == .Ok
	_, st2 := sw.host_add_pane(
		&g.host,
		sw.Registration{kind = ctl.Pane_Kind.Draw_Canvas, title = "描画 2", width = strip.proportion(1, 3), user = g.canvas, ops = canvas_ops()},
		0,
	)
	g.canvas_registered = st2 == .Ok
	if !testing.expect_value(t, st1, sw.Host_Status.Ok) || !testing.expect_value(t, st2, sw.Host_Status.Ok) {
		rig_destroy(t, g)
		return nil
	}
	_ = sw.host_command(&g.host, strip.cmd_focus_column(0), 0)
	sw.host_focus(&g.host, true, 0)
	return g
}

Test_Slot :: enum u8 {
	None,
	Reserved, // begun, not yet accepted by host_encoded
	Accepted, // accepted, not yet committed
	Committed, // submitted: completed inline
}

Test_Cmd :: enum u8 {
	None,
	Recording, // begun and not submitted: discard
	Terminal, // submitted and waited to a terminal status: close
}

// Composes, encodes and reads back one frame. Each call advances the fake clock by 16 ms; the
// slot is completed through the production completion path. Teardown order on every exit:
// command discard or close, slot reconciliation, color release, attempt end.
render :: proc(t: ^testing.T, g: ^Gpu_Rig) -> (img: Shot, ok: bool) {
	if !testing.expect(t, g.seq < max(u32), "frame sequence does not overflow") {
		return
	}
	g.seq += 1
	g.now += 16
	seq, now := g.seq, g.now
	h := &g.host
	att, idx := sw.host_begin_attempt(h, now, seq, g.m)
	if !testing.expect_value(t, att, sw.Attempt.Go) {
		return
	}
	attempt_open := true
	defer if attempt_open {
		sw.host_end_attempt(h, now)
	}
	target := sw.target_of(g.m)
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
			sw.host_encode_failed(h, idx)
		case .Accepted:
			sw.host_reconcile(h, seq - 1) // refused commit: abandon, never a fictitious completion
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
	if st := gt.make_color(&g.fixture, &color, size, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {
		return
	}
	color_made = true
	if st := gt.begin(&g.fixture, &k, &color, size); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {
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
		overlay = gpu.check_overlay(g.renderer, cmd, gt.target(&color), size)
		if overlay == .None {
			encoded = sw.host_encode_slot(h, idx, g.renderer, &g.gx.tp, cmd, pass, target)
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
	if !testing.expect(t, sw.host_encoded(h, idx), "the encoded slot is accepted") {
		return
	}
	slot = .Accepted
	inc := h.slots[idx].inc
	sw.host_end_attempt(h, now)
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
	sw.host_reconcile(h, seq)
	testing.expect_value(t, sw.host_complete(h, idx, inc, good), sw.Complete_Result.Done)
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
	return Shot{w = size.x, h = size.y, px = bytes}, true
}

at :: proc(s: Shot, x, y: int) -> [3]int {
	i := 4 * (min(max(y, 0), s.h - 1) * s.w + min(max(x, 0), s.w - 1))
	return {int(s.px[i]), int(s.px[i + 1]), int(s.px[i + 2])}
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

bright :: proc(s: Shot, x, y: int) -> bool {
	p := at(s, x, y)
	return p[0] > 180 && p[1] > 180 && p[2] > 180
}

// Pixels of a device rectangle near a color.
count_near :: proc(s: Shot, x0, y0, x1, y1: int, c: [3]int, tol: int) -> int {
	n := 0
	for y in max(y0, 0) ..< min(y1, s.h) {
		for x in max(x0, 0) ..< min(x1, s.w) {
			if near(at(s, x, y), c, tol) {
				n += 1
			}
		}
	}
	return n
}

count_bright :: proc(s: Shot, x0, y0, x1, y1: int) -> int {
	n := 0
	for y in max(y0, 0) ..< min(y1, s.h) {
		for x in max(x0, 0) ..< min(x1, s.w) {
			if bright(s, x, y) {
				n += 1
			}
		}
	}
	return n
}

// Pixels whose RGB differ by more than `tol` between two shots of one rectangle.
count_changed :: proc(a, b: Shot, x0, y0, x1, y1: int, tol: int) -> int {
	n := 0
	for y in max(y0, 0) ..< min(y1, min(a.h, b.h)) {
		for x in max(x0, 0) ..< min(x1, min(a.w, b.w)) {
			if !near(at(a, x, y), at(b, x, y), tol) {
				n += 1
			}
		}
	}
	return n
}

// Positions where the bright-ink mask of a header box at `xa` differs from the one at `xb`.
mask_diff :: proc(s: Shot, xa, xb, width, y1: int) -> int {
	n := 0
	for y in 0 ..< y1 {
		for x in 0 ..< width {
			if bright(s, xa + x, y) != bright(s, xb + x, y) {
				n += 1
			}
		}
	}
	return n
}

// Pane regions in device pixels.
EDITOR_X0 :: 0
EDITOR_X1 :: 320 * SCALE
CANVAS_X0 :: 328 * SCALE
CANVAS_X1 :: 648 * SCALE
PANE_Y0 :: 24 * SCALE
PANE_Y1 :: 600 * SCALE

@(test)
offscreen_example_panes_render_real_content :: proc(t: ^testing.T) {
	g := rig_make(t)
	if g == nil {
		return
	}
	defer rig_destroy(t, g)
	first, ok := render(t, g)
	if !ok {
		return
	}
	// Editor: its own background, bright seed text and a caret while it holds focus.
	bg := bytes_of(EDITOR_BG)
	probe := at(first, 150 * SCALE, 500 * SCALE)
	testing.expectf(t, near(probe, bg, 6), "editor background %v want %v", probe, bg)
	seed_ink := count_bright(first, EDITOR_X0, PANE_Y0, EDITOR_X1, PANE_Y0 + 60 * SCALE)
	testing.expectf(t, seed_ink > 20, "the seed text paints ink (%d)", seed_ink)
	caret := count_near(first, EDITOR_X0, PANE_Y0, EDITOR_X1, PANE_Y1, bytes_of(EDITOR_CARET), 8)
	testing.expectf(t, caret > 0, "the focused editor paints a caret (%d)", caret)
	// Canvas: its background and no strokes yet.
	cbg := bytes_of(CANVAS_BG)
	cp := at(first, 480 * SCALE, 300 * SCALE)
	testing.expectf(t, near(cp, cbg, 6), "canvas background %v want %v", cp, cbg)
	// The two column headers show different Japanese titles: their ink masks differ.
	diff := mask_diff(first, 8 * SCALE, (328 + 8) * SCALE, 100 * SCALE, 20 * SCALE)
	testing.expectf(t, diff > 8, "editor and canvas titles render differently (%d differing pixels)", diff)
	// The header band itself differs between the focused and the plain column.
	testing.expect(t, !near(at(first, 4, 4), at(first, CANVAS_X0 + 4, 4), 3), "focused and plain headers differ")

	// Typing changes the editor's pixels and its document, through the real key path.
	g.now += 1
	typed := sw.host_key(&g.host, sw.Key_In{code = 6, text = "Z"}, g.now)
	testing.expect(t, typed, "the focused editor handled the key")
	testing.expect(t, strings.contains(editor_text(g.editor), "Z"), "the document holds the typed character")
	second, ok2 := render(t, g)
	if !ok2 {
		return
	}
	edited := count_changed(first, second, EDITOR_X0, PANE_Y0, EDITOR_X1, PANE_Y0 + 60 * SCALE, 10)
	testing.expectf(t, edited > 10, "typing changed the editor's pixels (%d)", edited)
	// The canvas column is untouched by editor input.
	testing.expect_value(t, count_changed(first, second, CANVAS_X0, PANE_Y0, CANVAS_X1, PANE_Y1, 10), 0)

	// Dragging a rectangle in the canvas column adds a shape and changes only its pixels.
	g.now += 1
	_ = sw.host_pointer(&g.host, sw.Pointer_In{phase = .Down, button = .Left, pos = {400, 200}, click_count = 1, token = 1}, g.now)
	g.now += 1
	_ = sw.host_pointer(&g.host, sw.Pointer_In{phase = .Move, button = .Left, pos = {520, 330}, any_button = true}, g.now)
	g.now += 1
	_ = sw.host_pointer(&g.host, sw.Pointer_In{phase = .Move, button = .Left, pos = {600, 450}, any_button = true}, g.now)
	g.now += 1
	_ = sw.host_pointer(&g.host, sw.Pointer_In{phase = .Up, button = .Left, pos = {600, 450}}, g.now)
	testing.expect_value(t, canvas_shapes(g.canvas), 1)
	third, ok3 := render(t, g)
	if !ok3 {
		return
	}
	shape := count_changed(second, third, CANVAS_X0, PANE_Y0, CANVAS_X1, PANE_Y1, 12)
	testing.expectf(t, shape > 100, "the rectangle changed the canvas pixels (%d)", shape)
	// The outline of the dragged rectangle lies inside the pane: the pixels outside the
	// canvas column's rectangle are unchanged apart from the focus move away from the editor
	// (the editor caret disappears and the header focus color moves).
	beyond := count_changed(second, third, CANVAS_X1 + 4 * SCALE, PANE_Y0, 960 * SCALE, PANE_Y1, 10)
	testing.expect_value(t, beyond, 0)
}
