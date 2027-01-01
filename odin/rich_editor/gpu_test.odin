#+build darwin
#+test
package rich_editor

// Real offscreen Metal at 1x and 2x: native CoreText plan, the real rich painter and the
// shared encode path (encode_frame) into a BGRA attachment, read back after Completed status.
// Only the tests create command buffers, blit to shared storage, commit and wait. A missing
// Metal device fails the test: skipped GPU checks never pass.

import "core:math"
import "core:testing"
import rc "../rich_commands"
import rich "../rich"
import rp "../rich_paint"
import rf "../../vendor/gekko/gputest/frame"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"

Rig :: struct {
	fixture:  gt.Fixture,
	tp:       gtext.Painter,
	painter:  rp.Painter,
}

rig_init :: proc(tt: ^testing.T, r: ^Rig, limits := rp.DEFAULT_LIMITS) -> bool {
	if !testing.expect_value(tt, gt.init(&r.fixture), gt.Status.Ok) {return false}
	if e := gtext.painter_init(&r.tp, gt.renderer(&r.fixture)); !testing.expectf(tt, e == .None, "text painter: %v", e) {
		testing.expect_value(tt, gt.destroy(&r.fixture), gt.Status.Ok)
		return false
	}
	if e := rp.painter_init(&r.painter, gt.renderer(&r.fixture), &r.tp, context.allocator, limits); !testing.expectf(tt, e == .None, "painter: %v", e) {
		gtext.painter_destroy(&r.tp)
		testing.expect_value(tt, gt.destroy(&r.fixture), gt.Status.Ok)
		return false
	}
	return true
}

rig_destroy :: proc(tt: ^testing.T, r: ^Rig) {
	testing.expect_value(tt, rp.painter_destroy(&r.painter), rp.Error.None) // nothing may stay pinned
	gtext.painter_destroy(&r.tp)
	testing.expect_value(tt, gt.destroy(&r.fixture), gt.Status.Ok)
}

Shot :: struct {
	w, h: int,
	px:   []u8, // RGBA, temp allocated
}

bg_byte :: proc(k: int) -> int {
	c := BACKGROUND
	return int(math.round([4]f64{c.red, c.green, c.blue, c.alpha}[k] * 255))
}

pixel :: proc(s: Shot, x, y: int) -> [4]int {
	o := 4 * (y * s.w + x)
	return {int(s.px[o]), int(s.px[o + 1]), int(s.px[o + 2]), int(s.px[o + 3])}
}

is_bg :: proc(s: Shot, x, y: int) -> bool {
	p := pixel(s, x, y)
	for k in 0 ..< 4 {
		if abs(p[k] - bg_byte(k)) > 1 {
			return false
		}
	}
	return true
}

Box :: struct {
	l, t, r, b: int,
}

// The device-pixel box of a logical rectangle: outward rounding on both edges.
pixel_box :: proc(x, y, w, h, scale: f64) -> Box {
	return Box{int(math.floor(x * scale)), int(math.floor(y * scale)), int(math.ceil((x + w) * scale)), int(math.ceil((y + h) * scale))}
}

ink_in :: proc(s: Shot, b: Box) -> int {
	n := 0
	for y in max(b.t, 0) ..< min(b.b, s.h) {
		for x in max(b.l, 0) ..< min(b.r, s.w) {
			if !is_bg(s, x, y) {
				n += 1
			}
		}
	}
	return n
}

ink_outside :: proc(s: Shot, b: Box) -> int {
	n := 0
	for y in 0 ..< s.h {
		for x in 0 ..< s.w {
			if !(x >= b.l && x < b.r && y >= b.t && y < b.b) && !is_bg(s, x, y) {
				n += 1
			}
		}
	}
	return n
}

count_where :: proc(s: Shot, b: Box, pred: proc(p: [4]int) -> bool) -> int {
	n := 0
	for y in max(b.t, 0) ..< min(b.b, s.h) {
		for x in max(b.l, 0) ..< min(b.r, s.w) {
			if pred(pixel(s, x, y)) {
				n += 1
			}
		}
	}
	return n
}

bluish :: proc(p: [4]int) -> bool {
	return p[2] - p[0] > 25
}

dark :: proc(p: [4]int) -> bool {
	return p[0] < 80 && p[1] < 80 && p[2] < 80
}

LOGICAL :: [2]f64{400, 300}

// FRAC_* is a fractional panel rectangle: the sentinel outside it must stay untouched.
FRAC_X :: 10.5
FRAC_Y :: 20.25
FRAC_W :: 200.0
FRAC_H :: 60.0

frac_viewport :: proc(scale: f64, focused := true) -> Viewport {
	box := gpu.Rect{FRAC_X, FRAC_Y, FRAC_W, FRAC_H}
	return Viewport{bounds = box, clip = box, metrics = test_metrics(scale, LOGICAL.x, LOGICAL.y), focused = focused}
}

start_frame :: proc(tt: ^testing.T, r: ^Rig, work: ^rf.Frame, scale: f64, logical := LOGICAL) -> bool {
	pixels := [2]int{int(math.round(logical.x * scale)), int(math.round(logical.y * scale))}
	return testing.expect_value(tt, rf.begin(work, &r.fixture, pixels), gt.Status.Ok)
}

// render_panel encodes the panel through the production encode path, commits, waits for
// Completed, retires the frame like the window adapter does, and reads the pixels back.
render_panel :: proc(tt: ^testing.T, r: ^Rig, f: ^Fixture, media: rp.Media_Provider = {}, logical := LOGICAL) -> (img: Shot, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	capture: rf.Frame
	if !start_frame(tt, r, &capture, f.scale, logical) {return}
	defer rf.release(&capture)
	frame, gen, err := encode_frame(&f.p, &r.painter, capture.cmd, capture.pass, logical, media)
	if !testing.expectf(tt, err == .None, "encode_frame: %v", err) {
		return
	}
	token, serr := rp.submit(&r.painter, frame)
	if !testing.expectf(tt, serr == .None, "submit: %v", serr) {
		return
	}
	status_ok := testing.expect_value(tt, rf.finish(&capture, true), gt.Status.Ok)
	testing.expect_value(tt, rp.complete(&r.painter, token), rp.Error.None)
	retire_block_frame(&f.p, frame)
	testing.expect(tt, rp.complete(&r.painter, token) != .None, "a duplicate token is rejected")
	if !status_ok {
		_ = frame_finished(&f.p, gen, false)
		return
	}
	testing.expect_value(tt, frame_finished(&f.p, gen, true), Error.None)
	bytes, read := rf.take_rgba(&capture.work, context.temp_allocator)
	if !testing.expect_value(tt, read, gt.Status.Ok) {return}
	img = Shot{w = capture.size.x, h = capture.size.y, px = bytes}
	return img, true
}

frac_fixture :: proc(tt: ^testing.T, f: ^Fixture, text: string, scale: f64, focused := true) -> bool {
	style, ok := test_style(tt)
	if !ok {
		return false
	}
	f.style = style
	f.scale = scale
	if !testing.expect_value(tt, init(&f.p, text, nil, style), Error.None) {
		return false
	}
	r := configure(&f.p, frac_viewport(scale, focused), style)
	if !testing.expect_value(tt, r.err, Error.None) {
		destroy(&f.p)
		return false
	}
	return testing.expect_value(tt, layout(&f.p), Error.None)
}

run_ink_case :: proc(tt: ^testing.T, scale: f64) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(tt, &rig)
	f: Fixture
	if !frac_fixture(tt, &f, "日本語 Hello\nsecond", scale) {
		return
	}
	defer fixture_destroy(tt, &f)
	img, ok := render_panel(tt, &rig, &f)
	if !ok {
		return
	}
	box := pixel_box(FRAC_X, FRAC_Y, FRAC_W, FRAC_H, scale)
	testing.expect(tt, ink_in(img, box) > 50, "Japanese ink inside the panel")
	grown := Box{box.l - 1, box.t - 1, box.r + 1, box.b + 1} // one device pixel of edge slack
	testing.expect_value(tt, ink_outside(img, grown), 0) // the sentinel outside the fractional clip is untouched
	testing.expect(tt, !state(&f.p).dirty, "matching success cleared the damage")
	// Independent point/pixel edges: the first glyph's fragment maps to its device pixels.
	r, rok := bounds_for_range(&f.p, rc.UTF16_Range{0, 1})
	if rok {
		g := pixel_box(f64(r.x), f64(r.y), f64(r.w), f64(r.h), scale)
		testing.expect(tt, ink_in(img, g) > 0, "ink where the layout says the first glyph is")
	}
}

@(test)
gpu_japanese_ink_1x :: proc(tt: ^testing.T) {
	run_ink_case(tt, 1)
}

@(test)
gpu_japanese_ink_2x :: proc(tt: ^testing.T) {
	run_ink_case(tt, 2)
}

run_overlay_case :: proc(tt: ^testing.T, scale: f64) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(tt, &rig)

	// Selection fill.
	f: Fixture
	if !frac_fixture(tt, &f, "abc 日本語", scale) {
		return
	}
	dispatch(&f.p, Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{0, 3}}})
	testing.expect_value(tt, layout(&f.p), Error.None)
	sel_rect, sok := bounds_for_range(&f.p, rc.UTF16_Range{0, 3})
	img, ok := render_panel(tt, &rig, &f)
	if ok && sok {
		b := pixel_box(f64(sel_rect.x), f64(sel_rect.y), f64(sel_rect.w), f64(sel_rect.h), scale)
		testing.expect(tt, count_where(img, b, bluish) > 20, "native selection background")
	}
	fixture_destroy(tt, &f)

	// Marked text underline.
	f2: Fixture
	if !frac_fixture(tt, &f2, "ab", scale) {
		return
	}
	dispatch(&f2.p, Event{kind = .Key, key = "end"})
	dispatch(&f2.p, Event{kind = .Mark, text = "にほん"})
	testing.expect_value(tt, layout(&f2.p), Error.None)
	img2, ok2 := render_panel(tt, &rig, &f2)
	if ok2 {
		box := pixel_box(FRAC_X, FRAC_Y, FRAC_W, FRAC_H, scale)
		testing.expect(tt, count_where(img2, box, bluish) > 10, "marked underline in the composition color")
	}
	fixture_destroy(tt, &f2)

	// Caret: visible when focused, transparent on blur.
	for focused in ([2]bool{true, false}) {
		f3: Fixture
		if !frac_fixture(tt, &f3, "   ", scale, focused) {
			return
		}
		dispatch(&f3.p, Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{3, 3}}})
		if focused {
			testing.expect_value(tt, layout(&f3.p), Error.None)
		} else {
			// Unfocused selects are ignored; the caret is the initial one at offset 0.
			testing.expect_value(tt, layout(&f3.p), Error.None)
		}
		caret, cok := bounds_for_range(&f3.p, rc.UTF16_Range{0, 0} if !focused else rc.UTF16_Range{3, 3})
		img3, ok3 := render_panel(tt, &rig, &f3)
		if ok3 && cok {
			b := pixel_box(f64(caret.x) - 1, f64(caret.y), f64(caret.w) + 2, f64(caret.h), scale)
			n := count_where(img3, b, dark)
			if focused {
				testing.expect(tt, n > 0, "caret bar painted when focused")
			} else {
				// Spaces leave a blank background, so any ink is a stray caret.
				testing.expect(tt, ink_in(img3, b) == 0, "blurred caret adds no bar")
			}
		}
		fixture_destroy(tt, &f3)
	}
}

@(test)
gpu_overlays_1x :: proc(tt: ^testing.T) {
	run_overlay_case(tt, 1)
}

@(test)
gpu_overlays_2x :: proc(tt: ^testing.T) {
	run_overlay_case(tt, 2)
}

Media_Log :: struct {
	calls:  int,
	clip:   gpu.Rect,
	failed: bool,
}

media_draw :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	log := (^Media_Log)(user)
	log.calls += 1
	log.clip = req.clip
	return !log.failed
}

@(test)
gpu_media_callback_crop :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(tt, &rig)
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !frac_fixture(tt, &f, "x", scale) {
			return
		}
		dispatch(&f.p, Event{kind = .Key, key = "end"})
		r := dispatch(&f.p, Event{kind = .Insert_Element, media = rich.Custom{"k", "p"}})
		testing.expect(tt, r.changed, "marker inserted")
		testing.expect_value(tt, layout(&f.p), Error.None)
		log := Media_Log{}
		_, ok := render_panel(tt, &rig, &f, rp.Media_Provider{user = &log, draw = media_draw})
		testing.expect(tt, ok, "frame with media")
		testing.expect(tt, log.calls >= 1, "the provider received the visible slot")
		c := log.clip
		testing.expect(tt, c.x >= FRAC_X && c.y >= FRAC_Y && c.x + c.width <= FRAC_X + FRAC_W + 1e-6 && c.y + c.height <= FRAC_Y + FRAC_H + 1e-6, "callback clip is inside the panel clip")
		fixture_destroy(tt, &f)
	}
}

// A media callback that fails poisons the frame: encode_frame reports the error and aborts the
// frame itself, nothing stays pinned (rig_destroy proves zero live pins through painter_destroy),
// the damage is retained and a clean retry paints.
@(test)
gpu_poisoned_media_frame_aborts :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(tt, &rig)
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !frac_fixture(tt, &f, "x", scale) {
			return
		}
		dispatch(&f.p, Event{kind = .Key, key = "end"})
		dispatch(&f.p, Event{kind = .Insert_Element, media = rich.Custom{"k", "p"}})
		testing.expect_value(tt, layout(&f.p), Error.None)

		pool := NS.AutoreleasePool.alloc()->init()
		capture: rf.Frame
		if start_frame(tt, &rig, &capture, scale) {
			defer rf.release(&capture)
			log := Media_Log{failed = true}
			_, _, err := encode_frame(&f.p, &rig.painter, capture.cmd, capture.pass, LOGICAL, rp.Media_Provider{user = &log, draw = media_draw})
			testing.expect(tt, err != .None, "a failing media callback fails the frame")
			testing.expect(tt, log.calls >= 1, "the provider was reached")
			testing.expect(tt, state(&f.p).dirty, "the damage is retained")
		}
		pool->drain()

		ok_log := Media_Log{}
		_, ok := render_panel(tt, &rig, &f, rp.Media_Provider{user = &ok_log, draw = media_draw})
		testing.expect(tt, ok, "a clean retry renders")
		testing.expect(tt, !state(&f.p).dirty, "the retry cleared the damage")
		fixture_destroy(tt, &f)
	}
}

@(test)
gpu_stale_abandon_and_retry :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(tt, &rig)
	f: Fixture
	if !frac_fixture(tt, &f, "retry", 1) {
		return
	}
	defer fixture_destroy(tt, &f)
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	// A stale layout is never painted.
	dispatch(&f.p, key("x"))
	capture: rf.Frame
	if !start_frame(tt, &rig, &capture, 1) {return}
	_, _, err := encode_frame(&f.p, &rig.painter, capture.cmd, capture.pass, LOGICAL, {})
	testing.expect_value(tt, err, Error.Stale)
	rf.release(&capture)

	// Abandonment: encode, never commit, abort. Damage is retained and the retry succeeds.
	testing.expect_value(tt, layout(&f.p), Error.None)
	if !start_frame(tt, &rig, &capture, 1) {return}
	frame, gen, err2 := encode_frame(&f.p, &rig.painter, capture.cmd, capture.pass, LOGICAL, {})
	testing.expect_value(tt, err2, Error.None)
	if err2 == .None {
		testing.expect_value(tt, rp.abort(&rig.painter, frame), rp.Error.None)
		testing.expect_value(tt, frame_finished(&f.p, gen, false), Error.None)
		testing.expect(tt, state(&f.p).dirty, "abandoned frame retains the damage")
	}
	rf.release(&capture)
	img, ok := render_panel(tt, &rig, &f)
	testing.expect(tt, ok, "retry renders")
	testing.expect(tt, ok && ink_in(img, pixel_box(FRAC_X, FRAC_Y, FRAC_W, FRAC_H, 1)) > 0, "retry paints")
	testing.expect(tt, !state(&f.p).dirty, "retry cleared the damage")
}

@(test)
gpu_repeated_lifecycle_has_no_leak :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(tt, &rig)
	for scale in ([2]f64{1, 2}) {
		for _ in 0 ..< 3 {
			f: Fixture
			if !frac_fixture(tt, &f, "日本語", scale) {
				return
			}
			dispatch(&f.p, key("x"))
			_ = layout(&f.p)
			_, ok := render_panel(tt, &rig, &f)
			testing.expect(tt, ok, "frame")
			fixture_destroy(tt, &f)
		}
	}
}

// Keep the selection identical in every frame. A history entry alone cannot
// satisfy this check if the rich layout or painter ignores its decoration.
@(test)
gpu_format_shortcuts :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !frac_fixture(tt, &f, "Editor 文字", scale) {return}
		defer fixture_destroy(tt, &f)
		dispatch(&f.p, key("a", {.Command}))
		if !testing.expect_value(tt, layout(&f.p), Error.None) {return}
		base, ready := render_panel(tt, &rig, &f)
		if !ready {return}
		for ev in ([]Event{key("b", {.Command}), key("i", {.Command}), key("u", {.Command}), key("x", {.Command, .Shift})}) {
			for action, i in ([2]Event{ev, key("z", {.Command})}) {
				if !testing.expect(tt, dispatch(&f.p, action).changed) {return}
				if !testing.expect_value(tt, layout(&f.p), Error.None) {return}
				frame, ok := render_panel(tt, &rig, &f)
				if !ok {return}
				different := 0
				for b, k in frame.px {
					if b != base.px[k] {different += 1}
				}
				if i == 0 {
					testing.expectf(tt, different > 30, "Command %s at %v× did not alter ink (%d bytes)", ev.key, scale, different)
				} else {
					testing.expectf(tt, different == 0, "undo %s at %v× changed %d bytes", ev.key, scale, different)
				}
			}
		}
	}
}

@(test)
dress_keeps_the_published_layout_current :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	f: Fixture
	if !frac_fixture(t, &f, "日本語 Hello", 2) {return}
	defer fixture_destroy(t, &f)
	p := &f.p // lifetime: the test fixture owns the panel through preparation
	style, built := p.style, p.built_vp.style
	view_before, ok := view(p)
	if !testing.expect(t, ok && len(view_before.rows) == 1 && len(view_before.rows[0].pieces) > 0) {return}
	row := view_before.rows[0]
	piece := row.pieces[0]

	capture: rf.Frame
	if !start_frame(t, &rig, &capture, 2) {return}
	defer rf.release(&capture)
	frame, err := rp.begin_frame(&rig.painter, capture.cmd, capture.pass, gpu.color_target(capture.pass), LOGICAL, false)
	if !testing.expect_value(t, err, rp.Error.None) {return}
	defer testing.expect_value(t, rp.abort(&rig.painter, frame), rp.Error.None)
	dress := Dress{caret = rp.Color{1, 0, 1, 1}, composition = rp.Color{0, 1, 1, 1}}
	_, prepared := prepare(p, &rig.painter, frame, {}, dress)
	if !testing.expect_value(t, prepared, Error.None) {return}
	after, current := view(p)
	if !testing.expect(t, current && is_current(p)) {return}
	testing.expect(t, p.style == style && p.built_vp.style == built)
	testing.expect(t, raw_data(after.rows) == raw_data(view_before.rows) && after.rows[0].pieces[0].style == piece.style)
}
