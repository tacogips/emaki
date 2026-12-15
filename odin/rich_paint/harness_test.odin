#+build darwin
#+test
package rich_paint

// Offscreen Metal harness. Only the tests create command buffers, blit to shared storage,
// wait and read back. Production code never does.

import "core:math"
import "core:testing"
import rl "../rich_layout"
import t_ "../typography"
import rf "../../tests/render_frame"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"

CLEAR :: [4]f32{0.9, 0.85, 0.7, 1}

Rig :: struct {
	fixture:  gt.Fixture,
	renderer: ^gpu.Renderer,
	tp:       text.Painter,
	painter:  Painter,
}

rig_init :: proc(tt: ^testing.T, r: ^Rig, limits := DEFAULT_LIMITS, allocator := context.allocator) -> bool {
	if !testing.expect_value(tt, gt.init(&r.fixture), gt.Status.Ok) {return false}
	r.renderer = gt.renderer(&r.fixture)
	if e := text.painter_init(&r.tp, r.renderer); !testing.expectf(tt, e == .None, "text.painter_init: %v", e) {
		testing.expect_value(tt, gt.destroy(&r.fixture), gt.Status.Ok)
		return false
	}
	if e := painter_init(&r.painter, r.renderer, &r.tp, allocator, limits); !testing.expectf(tt, e == .None, "painter_init: %v", e) {
		text.painter_destroy(&r.tp)
		testing.expect_value(tt, gt.destroy(&r.fixture), gt.Status.Ok)
		return false
	}
	return true
}

rig_destroy :: proc(tt: ^testing.T, r: ^Rig) {
	testing.expect_value(tt, painter_destroy(&r.painter), Error.None)
	text.painter_destroy(&r.tp)
	testing.expect_value(tt, gt.destroy(&r.fixture), gt.Status.Ok)
}

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA, tightly packed, temp allocated
}

clear_byte :: proc(k: int) -> int {
	c := CLEAR
	return int(math.round(f64(c[k]) * 255))
}

pixel :: proc(img: Image, x, y: int) -> [4]int {
	o := 4 * (y * img.w + x)
	return {int(img.px[o]), int(img.px[o + 1]), int(img.px[o + 2]), int(img.px[o + 3])}
}

is_clear :: proc(img: Image, x, y: int) -> bool {
	p := pixel(img, x, y)
	return p[0] == clear_byte(0) && p[1] == clear_byte(1) && p[2] == clear_byte(2) && p[3] == clear_byte(3)
}

// ink_in counts pixels differing from the clear color inside the half-open pixel box.
ink_in :: proc(img: Image, b: gpu.Pixel_Box) -> int {
	n := 0
	for y in max(b.top, 0) ..< min(b.bottom, img.h) {
		for x in max(b.left, 0) ..< min(b.right, img.w) {
			if !is_clear(img, x, y) {
				n += 1
			}
		}
	}
	return n
}

// ink_outside counts non-clear pixels outside the half-open pixel box.
ink_outside :: proc(img: Image, b: gpu.Pixel_Box) -> int {
	n := 0
	for y in 0 ..< img.h {
		for x in 0 ..< img.w {
			inside := x >= b.left && x < b.right && y >= b.top && y < b.bottom
			if !inside && !is_clear(img, x, y) {
				n += 1
			}
		}
	}
	return n
}

Panel_Case :: struct {
	view:   rl.View,
	params: Panel_Params,
}

// Open_Frame values can be copied into arrays while a command is pending.
// Keep their address-bound Gekko owners in stable, per-test storage.
make_target :: proc(tt: ^testing.T, r: ^Rig, logical: [2]f64, scale: f64) -> (tr: ^rf.Frame, ok: bool) {
	pixels := [2]int{int(math.round(logical.x * scale)), int(math.round(logical.y * scale))}
	tr = new(rf.Frame, context.temp_allocator)
	return tr, testing.expect_value(tt, rf.begin(tr, &r.fixture, pixels), gt.Status.Ok)
}

release_target :: proc(tr: ^rf.Frame) {
	rf.release(tr)
}

DEFAULT_CLEAR :: gpu.Clear_Color{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}

open_target :: proc(tr: ^rf.Frame, clear := DEFAULT_CLEAR) -> ^gpu.Encoder {
	enc, st := gt.open(&tr.work, .Clear, clear)
	if st != .Ok {panic("cannot open test encoder")}
	return enc
}

end_target :: proc(tr: ^rf.Frame) {
	if gt.end(&tr.work) != .Ok {panic("cannot end test encoder")}
}

commit_target :: proc(tr: ^rf.Frame) {
	if gt.commit(&tr.work) != .Ok {panic("cannot submit test frame")}
	tr.submitted = true
}

wait_target :: proc(tt: ^testing.T, tr: ^rf.Frame) -> bool {
	return testing.expect_value(tt, gt.wait(&tr.work), gt.Status.Ok)
}

Readback :: ^rf.Frame

readback_encode :: proc(tt: ^testing.T, tr: ^rf.Frame) -> (Readback, bool) {
	return tr, testing.expect_value(tt, gt.stage_bgra(&tr.work, tr.size), gt.Status.Ok)
}

readback_decode :: proc(rb: Readback) -> Image {
	bytes, st := gt.take_bgra(&rb.work, context.temp_allocator)
	if st != .Ok {panic("pixel readback failed")}
	for i := 0; i < len(bytes); i += 4 {
		bytes[i], bytes[i+2] = bytes[i+2], bytes[i]
	}
	return Image{w = rb.size.x, h = rb.size.y, px = bytes}
}

// render draws `panels` in order into a fresh target at `scale`, waits for completed
// status and returns the readback. The frame is submitted and completed.
render :: proc(
	tt: ^testing.T,
	r: ^Rig,
	logical: [2]f64,
	scale: f64,
	panels: []Panel_Case,
	hook: proc(user: rawptr) = nil,
	user: rawptr = nil,
) -> (
	img: Image,
	ok: bool,
) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	tr := make_target(tt, r, logical, scale) or_return
	defer release_target(tr)
	frame, err := begin_frame(&r.painter, tr.cmd, tr.pass, tr.target, logical, true, DEFAULT_CLEAR)
	if !testing.expectf(tt, err == .None, "begin_frame: %v", err) {return}
	handles := make([]Panel_Handle, len(panels), context.temp_allocator)
	for i in 0 ..< len(panels) {
		handles[i], err = prepare_panel(&r.painter, frame, panels[i].view, &panels[i].params)
		if !testing.expectf(tt, err == .None, "prepare_panel %d: %v", i, err) {
			abort(&r.painter, frame)
			return
		}
	}
	if hook != nil {
		hook(user) // e.g. destroy the layout: prepared panels must not depend on it
	}
	enc := open_target(tr)
	if !testing.expect(tt, enc != nil, "encoder") {
		abort(&r.painter, frame)
		return
	}
	for h, i in handles {
		if e := encode_panel(&r.painter, h, enc); !testing.expectf(tt, e == .None, "encode_panel %d: %v", i, e) {
			end_target(tr)
			abort(&r.painter, frame)
			return
		}
	}
	end_target(tr)
	token, serr := submit(&r.painter, frame)
	if !testing.expectf(tt, serr == .None, "submit: %v", serr) {return}
	rb, rok := readback_encode(tt, tr)
	if !rok {
		return
	}

	commit_target(tr)
	status_ok := wait_target(tt, tr)
	testing.expect_value(tt, complete(&r.painter, token), Error.None)
	if !status_ok {return}
	return readback_decode(rb), true
}

// ---------------------------------------------------------------------------
// Fixtures

Layout :: struct {
	plan: rl.Plan,
	work: rl.Workspace,
}

layout_init :: proc(tt: ^testing.T, l: ^Layout) -> bool {
	return testing.expect_value(tt, rl.workspace_init(&l.work, context.allocator), rl.Error.None)
}

layout_destroy :: proc(l: ^Layout) {
	rl.plan_destroy(&l.plan)
	rl.workspace_destroy(&l.work)
}

// layout_build shapes `body` with Helvetica 16 / line height 20 inside a viewport whose
// left edge is `viewport_x` (40 when a gutter is drawn).
layout_build :: proc(tt: ^testing.T, l: ^Layout, body: string, viewport_x: i32, width: i32, height: i32) -> (rl.View, bool) {
	font, status := t_.named_font("Helvetica")
	if !testing.expect_value(tt, status, t_.Status.Ok) {
		return {}, false
	}
	options := rl.Options {
		inputs = rl.Inputs{viewport = rl.IRect{viewport_x, 0, width, height}, wrap_width = width, wrap = true},
		font = t_.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		foreground = rl.Color{0, 0, 0, 1},
	}
	err := rl.build(&l.plan, &l.work, rl.Content{text = body}, options)
	if !testing.expect_value(tt, err, rl.Error.None) {
		return {}, false
	}
	return rl.view(&l.plan), true
}

default_params :: proc(v: rl.View, logical: [2]f64) -> Panel_Params {
	return Panel_Params {
		bounds = gpu.Rect{0, 0, logical.x, logical.y},
		clip = gpu.Rect{0, 0, logical.x, logical.y},
		composition = Color{0.2, 0.2, 0.9, 1},
		cursor = Color{0, 0, 0, 1},
		content_key = v.inputs.content_key,
		font_key = v.inputs.font_key,
	}
}

SCALES :: [2]f64{1, 2}

// An open frame over a fresh target, for tests that inspect or break the lifecycle.
Open_Frame :: struct {
	tr:    ^rf.Frame,
	frame: Frame_Handle,
}

open_frame :: proc(tt: ^testing.T, r: ^Rig, logical: [2]f64, scale: f64) -> (of: Open_Frame, ok: bool) {
	of.tr = make_target(tt, r, logical, scale) or_return
	err: Error
	of.frame, err = begin_frame(&r.painter, of.tr.cmd, of.tr.pass, of.tr.target, logical, true, DEFAULT_CLEAR)
	if !testing.expectf(tt, err == .None, "begin_frame: %v", err) {
		release_target(of.tr)
		return
	}
	return of, true
}

// close_frame abandons the frame if it is still pending and releases the target.
close_frame :: proc(r: ^Rig, of: Open_Frame) {
	abort(&r.painter, of.frame) // Stale when the test already retired it
	release_target(of.tr)
}

frame_slabs :: proc(r: ^Rig, of: Open_Frame) -> ^Frame_Rec {
	return &r.painter.frames[of.frame.slot]
}

// synthetic_view builds a View without shaping: only what the painter consumes.
synthetic_view :: proc(viewport: rl.IRect, rows: []rl.Row, backgrounds: []rl.Background) -> rl.View {
	return rl.View{inputs = rl.Inputs{viewport = viewport}, rows = rows, backgrounds = backgrounds}
}
