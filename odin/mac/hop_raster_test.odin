#+build darwin
#+test
package main

// Offscreen Metal readback of narrowed Rust Hop labels at 1x and 2x, as specified in
// hop_docs/narrowing.md. The production route and controller paint one image; a separate
// reference paints literal label strings at independently measured places over the same
// base frame. No AppKit window, file or pasteboard is involved. The text primitives are
// shared with the overlay, so this checks native painting, not Rust GPU output.

import "core:math"
import "core:slice"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import "../document"
import "../editor"
import hop "../hop"
import mv "../metalview"
import gm "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import text "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"
import rf "../../vendor/gekko/gputest/frame"
import hr "hop_route"

// 28 words on one row, 55 bytes, no newline.
@(private = "file")
RASTER_DOC :: "x x x x x x x x x x x x x x x x x x x x x x x x x x x x"
@(private = "file")
RASTER_W :: 1024
@(private = "file")
RASTER_H :: 200

@(private = "file")
Raster_Pair :: struct {
	byte:  int,
	label: string,
}

// The reviewed policy table in rank order, written as literals.
@(private = "file", rodata)
raster_full := [27]Raster_Pair {
	{2, "a"}, {4, "s"}, {6, "d"}, {8, "g"}, {10, "h"}, {12, "k"}, {14, "l"}, {16, "q"}, {18, "w"},
	{20, "e"}, {22, "r"}, {24, "t"}, {26, "y"}, {28, "u"}, {30, "i"}, {32, "o"}, {34, "p"},
	{36, "z"}, {38, "x"}, {40, "c"}, {42, "v"}, {44, "b"}, {46, "n"}, {48, "m"}, {50, "f"},
	{52, "ja"}, {54, "js"},
}

@(private = "file")
Raster_Fixture :: struct {
	eng:     editor.Engine,
	scene:   ui.Window,
	fixture: gt.Fixture,
	view:    mv.View,
	ctl:     hop.Controller,
	painter: text.Painter, // the reference's own sprites, never the controller's cache
}

@(private = "file")
Raster_Sprite :: struct {
	line:   text.Line,
	sprite: text.Sprite,
}

// Reference badges for one set of pairs, in rank order.
@(private = "file")
Raster_Badges :: struct {
	n:       int,
	sprites: [27]Raster_Sprite,
	quads:   [27]gm.Quad,
	draws:   [27]text.Draw,
}

@(private = "file")
raster_badges_destroy :: proc(b: ^Raster_Badges) {
	for i in 0 ..< b.n {
		text.sprite_destroy(&b.sprites[i].sprite)
		text.line_destroy(&b.sprites[i].line)
	}
	free(b)
}

// Measure the first row of capital ink separately from the overlay implementation.
@(private = "file")
raster_cap :: proc(t: ^testing.T, family: string, size: f64, scale: [2]f64) -> (int, bool) {
	capital: text.Line
	if !testing.expect_value(t, text.line_init(&capital, "H", family, size), text.Error.None) do return 0, false
	defer text.line_destroy(&capital)
	ink: text.Bitmap
	if !testing.expect_value(t, text.rasterize(&ink, &capital, {1, 1, 1, 1}, scale), text.Error.None) do return 0, false
	defer text.bitmap_destroy(&ink)
	for y in 0..<ink.height {
		for x in 0..<ink.width {
			if ink.pixels[y*ink.stride+4*x+3] >= 64 do return -(ink.top+y), true
		}
	}
	testing.expect(t, false, "the reference capital has no ink")
	return 0, false
}

// Shapes, rasterizes and places each pair on row zero. Every badge must lie wholly inside
// the viewport, so no target is hidden by clipping.
// lifetime: the caller owns f and the returned badges own their sprites.
@(private = "file")
raster_badges :: proc(t: ^testing.T, f: ^Raster_Fixture, pairs: []Raster_Pair) -> (^Raster_Badges, bool) {
	family, size := mv.view_family(&f.view), mv.view_font_size(&f.view)
	cap, measured := raster_cap(t, family, size, f.view.scale)
	if !measured do return nil, false
	b, alloc_err := new(Raster_Badges)
	if !testing.expect(t, alloc_err == nil && b != nil) do return nil, false
	ready := false
	defer if !ready do raster_badges_destroy(b)
	row: text.Line
	if !testing.expect_value(t, text.line_init(&row, RASTER_DOC, family, size), text.Error.None) {
		return nil, false
	}
	defer text.line_destroy(&row)
	content := mv.committed_content(&f.view)
	top, height := mv.row_band(&f.eng.hm, content.top, editor.engine_scroll_top(&f.eng), 0)
	left := f64(max(content.left, 0))
	right := f64(min(content.left + content.width, RASTER_W))
	upper := f64(max(top, content.top, 0))
	lower := f64(min(top + height, content.top + content.height, RASTER_H))
	clip := gm.Rect{left, upper, right - left, lower - upper}
	style := hop.style_default()
	pad_x, pad_y := f64(style.pad_x), f64(style.pad_y)
	for pair, i in pairs {
		s := &b.sprites[i]
		b.n = i + 1
		if !testing.expect_value(t, text.line_init(&s.line, pair.label, family, size), text.Error.None) {
			return nil, false
		}
		bm: text.Bitmap
		defer text.bitmap_destroy(&bm)
		if !testing.expect_value(t, text.rasterize(&bm, &s.line, style.text, f.view.scale), text.Error.None) {
			return nil, false
		}
		if !testing.expect_value(t, text.upload(&s.sprite, &f.painter, &bm), text.Error.None) {
			return nil, false
		}
		caret, cerr := text.caret_at(&row, pair.byte)
		if !testing.expect_value(t, cerr, text.Error.None) {
			return nil, false
		}
		m := s.line.metrics
		bw := m.advance + 2 * pad_x
		bh := min(f64(height), m.height + 2 * pad_y)
		bx := f64(content.left) + f64(f32(caret.x))
		by := f64(top) + (f64(height) - bh) / 2
		if !testing.expectf(t, bx >= left && bx + bw <= right && by >= upper && by + bh <= lower, "badge at byte %d is not wholly visible", pair.byte) {
			return nil, false
		}
		b.quads[i] = gm.Quad{bounds = {bx, by, bw, bh}, clip = clip, rgba = style.fill}
		// Centre the independently measured capital between the covered device rows.
		sy := f.view.scale.y
		first := int(math.ceil(by*sy - 0.5))
		last := int(math.ceil((by+bh)*sy - 0.5))
		baseline := f64(first + (last-first+cap)/2) / sy
		b.draws[i] = text.Draw{sprite = &s.sprite, baseline = {bx + pad_x, baseline}, clip = clip}
	}
	ready = true
	return b, true
}

// The production frame: base editor plus the controller's labels.
@(private = "file")
raster_actual :: proc(t: ^testing.T, f: ^Raster_Fixture, p: mv.Prepare_Params) -> (pixels: []u8, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	frame: rf.Frame
	if !testing.expect_value(t, rf.begin(&frame, &f.fixture, p.pixels), gt.Status.Ok) {return}
	defer rf.release(&frame)
	tok, err, verr := hop.controller_encode(&f.ctl, frame.cmd, frame.pass, frame.target, p)
	if !testing.expectf(t, err == .None, "controller_encode: %v (view %v)", err, verr) {return}
	status := rf.finish(&frame, true)
	hop.controller_frame_complete(&f.ctl, tok, status == .Ok)
	if !testing.expect_value(t, status, gt.Status.Ok) {return}
	data, read := gt.take_bgra(&frame.work)
	if !testing.expect_value(t, read, gt.Status.Ok) {return}
	return data, true
}

// The reference frame: mv.encode, then the literal badges farthest first in a preserving
// pass. `omit` leaves out that rank's glyph only; its fill stays.
@(private = "file")
raster_reference :: proc(t: ^testing.T, f: ^Raster_Fixture, p: mv.Prepare_Params, b: ^Raster_Badges, omit := -1) -> (pixels: []u8, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	frame: rf.Frame
	if !testing.expect_value(t, rf.begin(&frame, &f.fixture, p.pixels), gt.Status.Ok) {return}
	defer rf.release(&frame)
	tok, verr := mv.encode(&f.view, frame.cmd, frame.pass, frame.target)
	if !testing.expect_value(t, verr, mv.Error.None) {return}
	completed := false
	defer if !completed {mv.frame_complete(&f.view, tok, false)}
	enc := gm.begin_preserving(frame.cmd, frame.pass, frame.target)
	if !testing.expect(t, enc != nil, "preserving pass") {return}
	emitted := text.Error.None
	for i := b.n - 1; i >= 0; i -= 1 {
		gm.emit_quads(gt.renderer(&f.fixture), enc, p.logical, p.pixels, b.quads[i:i + 1], nil)
		if i != omit && emitted == .None {
			emitted = text.emit_draws(&f.painter, enc, frame.target, p.logical, b.draws[i:i + 1], nil)
		}
	}
	gm.end_overlay(enc)
	status := rf.finish(&frame, true)
	mv.frame_complete(&f.view, tok, status == .Ok)
	completed = true
	if !testing.expect_value(t, emitted, text.Error.None) {return}
	if !testing.expect_value(t, status, gt.Status.Ok) {return}
	data, read := gt.take_bgra(&frame.work)
	if !testing.expect_value(t, read, gt.Status.Ok) {return}
	return data, true
}

@(private = "file")
raster_pairs :: proc(t: ^testing.T, f: ^Raster_Fixture, p: mv.Prepare_Params, pairs: []Raster_Pair, omit := -1) -> (pixels: []u8, ok: bool) {
	b := raster_badges(t, f, pairs) or_return
	defer raster_badges_destroy(b)
	return raster_reference(t, f, p, b, omit)
}

// The glyph of survivor `rank` leaves ink inside its own badge, and the production image
// differs from the omission exactly where and how the reference does.
@(private = "file")
raster_check_ink :: proc(t: ^testing.T, f: ^Raster_Fixture, p: mv.Prepare_Params, actual, expected: []u8, pairs: []Raster_Pair, rank: int) {
	b, ok := raster_badges(t, f, pairs)
	if !ok {return}
	defer raster_badges_destroy(b)
	without, wok := raster_reference(t, f, p, b, rank)
	if !wok {return}
	defer delete(without)
	if !testing.expect(t, len(actual) == len(expected) && len(actual) == len(without), "image sizes") {return}
	sx, sy := f64(p.pixels.x) / p.logical.x, f64(p.pixels.y) / p.logical.y
	r := b.quads[rank].bounds
	x0, x1 := int(math.floor(r.x * sx)), int(math.ceil((r.x + r.width) * sx))
	y0, y1 := int(math.floor(r.y * sy)), int(math.ceil((r.y + r.height) * sy))
	ink, mismatched := 0, 0
	for i := 0; i + 3 < len(actual); i += 4 {
		got := !slice.equal(actual[i:i + 4], without[i:i + 4])
		want := !slice.equal(expected[i:i + 4], without[i:i + 4])
		if got != want || (want && !slice.equal(actual[i:i + 4], expected[i:i + 4])) {
			mismatched += 1
		}
		x, y := (i / 4) % p.pixels.x, (i / 4) / p.pixels.x
		if want && x >= x0 && x < x1 && y >= y0 && y < y1 {
			ink += 1
		}
	}
	testing.expectf(t, ink > 0, "the suffix at byte %d paints no ink", pairs[rank].byte)
	testing.expect_value(t, mismatched, 0)
}

@(private = "file")
raster_refresh :: proc(t: ^testing.T, f: ^Raster_Fixture, p: mv.Prepare_Params) -> bool {
	if !f.view.committed || mv.needs_redraw(&f.view, p) {
		return testing.expect_value(t, mv.prepare(&f.view, p), mv.Error.None)
	}
	return true
}

// Word, then a plain j, through the production transitions.
@(private = "file")
raster_start :: proc(t: ^testing.T, f: ^Raster_Fixture, p: mv.Prepare_Params) -> bool {
	st := hr.apply(&f.ctl, .Start, .Word, 0, p)
	testing.expect_value(t, st.err, hop.Error.None) or_return
	testing.expect_value(t, st.after.phase, hop.Phase.Choosing) or_return
	return testing.expect_value(t, st.after.live, uint(27))
}

@(private = "file")
raster_narrow :: proc(t: ^testing.T, f: ^Raster_Fixture, p: mv.Prepare_Params) -> bool {
	st := hr.apply(&f.ctl, .Feed, .None, 'j', p)
	testing.expect_value(t, st.err, hop.Error.None) or_return
	testing.expect_value(t, st.after.phase, hop.Phase.Choosing) or_return
	testing.expect_value(t, st.after.used, uint(1)) or_return
	return testing.expect_value(t, st.after.live, uint(2))
}

@(private = "file")
raster_script :: proc(t: ^testing.T, f: ^Raster_Fixture, p: mv.Prepare_Params) {
	if !raster_refresh(t, f, p) {return}
	base, base_ok := raster_actual(t, f, p)
	if !base_ok {return}
	defer delete(base)

	if !raster_start(t, f, p) {return}
	full, full_ok := raster_actual(t, f, p)
	if !full_ok {return}
	defer delete(full)
	full_pairs := raster_full
	want_full, wf_ok := raster_pairs(t, f, p, full_pairs[:])
	if !wf_ok {return}
	defer delete(want_full)
	testing.expect(t, !slice.equal(full, base), "full labels change pixels")
	testing.expect(t, slice.equal(full, want_full), "full labels equal the reference")

	if !raster_narrow(t, f, p) {return}
	narrowed, n_ok := raster_actual(t, f, p)
	if !n_ok {return}
	defer delete(narrowed)
	pairs := [2]Raster_Pair{{52, "a"}, {54, "s"}}
	want, w_ok := raster_pairs(t, f, p, pairs[:])
	if !w_ok {return}
	defer delete(want)
	testing.expect(t, slice.equal(narrowed, want), "narrowed suffixes equal the reference")
	testing.expect(t, !slice.equal(narrowed, full), "stale full labels")
	for rank in 0 ..< len(pairs) {
		raster_check_ink(t, f, p, narrowed, want, pairs[:], rank)
	}

	// Negative controls: untrimmed survivor codes and suffixes on the wrong targets.
	for wrong in ([][2]Raster_Pair{{{52, "ja"}, {54, "js"}}, {{52, "s"}, {54, "a"}}}) {
		controls := wrong
		other, ok := raster_pairs(t, f, p, controls[:])
		if !ok {return}
		testing.expectf(t, !slice.equal(narrowed, other), "narrowed frame matches %v", controls)
		delete(other)
	}

	// Escape restores the base pixels.
	cs := hr.apply(&f.ctl, .Cancel, .None, 0, p)
	testing.expect_value(t, cs.after.phase, hop.Phase.Idle)
	cancelled, c_ok := raster_actual(t, f, p)
	if !c_ok {return}
	defer delete(cancelled)
	testing.expect(t, slice.equal(cancelled, base), "Escape restores the base frame")

	// The idle frame with the caret placed directly at byte 54, taken before the jump.
	editor.engine_set_selection(&f.eng, document.selection_cursor(54))
	if !raster_refresh(t, f, p) {return}
	placed, p_ok := raster_actual(t, f, p)
	if !p_ok {return}
	defer delete(placed)
	editor.engine_set_selection(&f.eng, document.selection_cursor(0))
	if !raster_refresh(t, f, p) {return}

	if !raster_start(t, f, p) || !raster_narrow(t, f, p) {return}
	st := hr.apply(&f.ctl, .Feed, .None, 's', p)
	testing.expect_value(t, st.after.phase, hop.Phase.Idle)
	testing.expect_value(t, editor.engine_selection(&f.eng), document.selection_cursor(54))
	if !raster_refresh(t, f, p) {return}
	jumped, j_ok := raster_actual(t, f, p)
	if !j_ok {return}
	defer delete(jumped)
	testing.expect(t, slice.equal(jumped, placed), "the jumped frame equals a directly placed caret")
	testing.expect(t, !slice.equal(jumped, base), "the caret moved in pixels")
	testing.expect_value(t, f.ctl.outstanding, 0)
}

@(test)
test_native_hop_raster_rust_narrowed_suffixes_at_1x_and_2x :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	testing.expect_value(t, len(RASTER_DOC), 55)
	for scale in 1 ..= 2 {
		f := new(Raster_Fixture)
		defer free(f)
		if !testing.expect_value(t, editor.engine_init(&f.eng, RASTER_DOC, editor.config_default(), context.allocator), editor.Error.None) {return}
		defer editor.engine_destroy(&f.eng)
		ui.window_init(&f.scene)
		defer ui.window_close(&f.scene)
		if !testing.expect_value(t, gt.init(&f.fixture), gt.Status.Ok) {return}
		defer testing.expect_value(t, gt.destroy(&f.fixture), gt.Status.Ok)
		id, id_ok := ui.window_allocate_id(&f.scene)
		if !testing.expect(t, id_ok, "scene id") {return}
		if !testing.expect_value(t, mv.init(&f.view, &f.eng, &f.scene, id, gt.renderer(&f.fixture), mv.style_default()), mv.Error.None) {return}
		defer mv.destroy(&f.view)
		// Nothing focuses an offscreen view. Without this no caret is painted and the jumped
		// frame could not be told from the base frame.
		f.view.adapter.caret_visible = true
		if !testing.expect_value(t, hop.controller_init(&f.ctl, &f.eng, &f.view, hop.DEFAULT_KEYS, {}, context.allocator, .Rust), hop.Error.None) {return}
		defer hop.controller_destroy(&f.ctl)
		if !testing.expect_value(t, text.painter_init(&f.painter, gt.renderer(&f.fixture)), text.Error.None) {return}
		defer text.painter_destroy(&f.painter)

		editor.engine_set_selection(&f.eng, document.selection_cursor(0))
		r := ui.Rect{0, 0, RASTER_W, RASTER_H}
		p := mv.Prepare_Params {
			logical  = {RASTER_W, RASTER_H},
			pixels   = {RASTER_W * scale, RASTER_H * scale},
			viewport = r,
			bounds   = r,
		}
		raster_script(t, f, p)
	}
}
