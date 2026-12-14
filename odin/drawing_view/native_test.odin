#+build darwin
package drawing_view

// Native tests for text, ownership lifetime, failure atomicity and limits. Text is compared
// against independently positioned Gekko line draws on a fresh pass, so a wrong baseline,
// clip, line advance or ordering in production shows up as a pixel difference.

import "core:testing"
import "core:unicode/utf8"
import d "../drawing"
import i "../drawing_input"
import lc "lifecycle"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"

// ---------------------------------------------------------------------------------------
// Independent text oracle.
// ---------------------------------------------------------------------------------------

// Hard-break split written separately from production (CRLF once, blank lines kept).
split_lines :: proc(s: string) -> [dynamic]string {
	out := make([dynamic]string, context.temp_allocator)
	start, k := 0, 0
	for k < len(s) {
		r, w := utf8.decode_rune_in_string(s[k:])
		switch r {
		case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029:
			append(&out, s[start:k])
			k += w
			if r == 0x0D && k < len(s) && s[k] == 0x0A {k += 1}
			start = k
			continue
		}
		k += w
	}
	append(&out, s[start:])
	return out
}

rect_isect :: proc(a, b: metal.Rect) -> metal.Rect {
	x0, y0 := max(a.x, b.x), max(a.y, b.y)
	x1, y1 := min(a.x + a.width, b.x + b.width), min(a.y + a.height, b.y + b.height)
	return metal.Rect{x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

// The grid as plain quads, from an independent Rust-style loop.
oracle_grid :: proc(vp, clip: metal.Rect, pan: [2]f64, zoom: f64) -> [dynamic]metal.Quad {
	out := make([dynamic]metal.Quad, context.temp_allocator)
	eff := eff_of(vp, clip, LOGICAL)
	step := max(24 * zoom, 8)
	for x := rem_euclid(-pan.x * zoom, step); x < vp.width; x += step {
		for y := rem_euclid(-pan.y * zoom, step); y < vp.height; y += step {
			append(&out, metal.Quad{bounds = {vp.x + x, vp.y + y, 1.5, 1.5}, clip = eff, rgba = GRID_COLOR})
		}
	}
	return out
}

// Grid, then every line of `label` placed on its own, drawn with Gekko directly.
text_oracle :: proc(t: ^testing.T, r: ^Rig, target: paths.Target, label: string, origin: [2]f64, size, lh: f64, clip: metal.Rect, color: [4]f32, zoom: f64) -> (img: Image, ok: bool) {
	p, pok := pass_begin(t, r, target)
	if !pok {return}
	quads := oracle_grid(VIEWPORT, full_clip(), {0, 0}, zoom)
	metal.emit_quads(&r.renderer, p.enc, target.logical, target.pixels, quads[:], nil)

	scale, sok := text.scale_for_target(target.logical.x, target.logical.y, target.pixels.x, target.pixels.y)
	testing.expect(t, sok, "scale")
	draws := make([dynamic]text.Draw, context.temp_allocator)
	sprites := make([dynamic]^text.Sprite, context.temp_allocator)
	for ln, idx in split_lines(label) {
		if len(ln) == 0 {continue}
		line: text.Line
		if e := text.line_init(&line, ln, "", size); !testing.expectf(t, e == .None, "line_init: %v", e) {continue}
		m := text.line_metrics(&line)
		bm: text.Bitmap
		if e := text.rasterize(&bm, &line, color, scale); !testing.expectf(t, e == .None, "rasterize: %v", e) {
			text.line_destroy(&line)
			continue
		}
		if !text.bitmap_empty(&bm) {
			sp := new(text.Sprite)
			if e := text.upload(sp, &r.tp, &bm); testing.expectf(t, e == .None, "upload: %v", e) {
				append(&sprites, sp)
				append(&draws, text.Draw{sprite = sp, baseline = {origin.x, text.baseline_y(m, origin.y + f64(idx) * lh, lh)}, clip = clip})
			} else {
				free(sp)
			}
		}
		text.bitmap_destroy(&bm)
		text.line_destroy(&line)
	}
	if len(draws) > 0 {
		e := text.emit_draws(&r.tp, p.enc, p.tex, target.logical, draws[:])
		testing.expect_value(t, e, text.Error.None)
	}
	img, ok = pass_finish(t, &p)
	for sp in sprites {
		text.sprite_destroy(sp)
		free(sp)
	}
	return
}

// Production against the oracle for one label at one scale and zoom.
check_label :: proc(t: ^testing.T, r: ^Rig, label: string, w, h: f32, zoom: f32, scale: f64, extra: []d.Shape = nil, loc := #caller_location) -> (img: Image, ok: bool) {
	z := f64(zoom)
	shapes := make([dynamic]d.Shape, context.temp_allocator)
	append(&shapes, d.Shape{id = 1, kind = d.Text{origin = {10, 10}, w = w, h = h, label = label}, stroke = WHITE, stroke_width = 1})
	for e in extra {append(&shapes, e)}
	doc: d.Canvas_Doc
	if !make_doc(t, &doc, shapes[:]) {return}
	defer d.canvas_destroy(&doc)
	f: Frame
	defer frame_destroy(&f)
	in_ := input_of(&doc, scale, d.Canvas_Camera{0, 0, zoom})
	img, ok = prepare_render(t, r, &f, in_)
	if !ok {return}
	if len(extra) > 0 {return}

	o := [2]f64{VIEWPORT.x + 10 * z, VIEWPORT.y + 10 * z}
	box := metal.Rect{o.x, o.y, f64(w) * z, f64(h) * z}
	clip := rect_isect(box, eff_of(VIEWPORT, full_clip(), LOGICAL))
	want, wok := text_oracle(t, r, in_.target, label, o, 14 * z, 18 * z, clip, WHITE, z)
	if !wok {return img, false}
	testing.expectf(t, images_equal(img, want), "label %q at %vx zoom %v differs from independent Gekko draws", label, scale, zoom, loc = loc)
	return img, true
}

@(test)
text_matches_independent_gekko_lines :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	Case :: struct {
		label: string,
		w, h:  f32,
	}
	cases := [?]Case {
		{"Hello, Canvas", 80, 30},
		{"日本語のテキストを描画する", 80, 30},
		{"Aあ1い\r\nBb\n\nCc", 80, 50},
		{"a\x00b", 40, 20},
		{"line one line two\vline three", 80, 50},
	}
	for c in cases {
		for scale in SCALES {
			for zoom in ([?]f32{1, 1.5}) {
				img, ok := check_label(t, &r, c.label, c.w, c.h, zoom, scale)
				if ok {testing.expectf(t, ink_count(img) > 0, "label %q painted nothing", c.label)}
			}
		}
	}
}

@(test)
japanese_glyphs_are_distinct :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	for scale in SCALES {
		img, ok := check_label(t, &r, "日本", 80, 20, 1, scale)
		if !ok {continue}
		// Two full-width glyph cells, each 14 logical points wide, starting at the origin.
		cell := int(14 * scale)
		x0 := int(14 * scale)
		// Rows above the grid dot row at logical y = 28, so only glyph ink can differ.
		y0, y1 := int(14 * scale), int(27 * scale)
		same, inked := true, false
		for y in y0 ..< y1 {
			for x in 0 ..< cell {
				a, b := pixel(img, x0 + x, y), pixel(img, x0 + cell + x, y)
				if a != b {same = false}
				if a != clear_bytes() {inked = true}
			}
		}
		testing.expect(t, inked, "first glyph cell has no ink")
		testing.expect(t, !same, "two different Japanese glyphs rasterized identically")
	}
}

@(test)
narrow_box_clips_all_sides_and_scissor_is_restored :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	long := "jあいうえおかきくけこさしすせそ\nさらにもう一行ぎゃ"
	for scale in SCALES {
		// Text alone: zero ink outside the box [14, 38) x [14, 32).
		img, ok := check_label(t, &r, long, 24, 18, 1, scale)
		if ok {
			// The grid alone, from the production painter (verified by its own test).
			blank: d.Canvas_Doc
			if !make_doc(t, &blank, nil) {return}
			defer d.canvas_destroy(&blank)
			fb: Frame
			defer frame_destroy(&fb)
			base, bok := prepare_render(t, &r, &fb, input_of(&blank, scale))
			if bok {
				testing.expectf(t, !images_equal(img, base), "narrow label painted nothing at %vx", scale)
				// Outside the box [14, 38) x [14, 32) every pixel is exactly the grid-only image.
				spill := 0
				for y in 0 ..< img.h {
					for x in 0 ..< img.w {
						px0, px1 := f64(x) / scale, f64(x + 1) / scale
						py0, py1 := f64(y) / scale, f64(y + 1) / scale
						inside := px0 >= 14 && px1 <= 38 && py0 >= 14 && py1 <= 32
						if !inside && pixel(img, x, y) != pixel(base, x, y) {spill += 1}
					}
				}
				testing.expectf(t, spill == 0, "%d pixels outside the clip box differ at %vx", spill, scale)
			}
		}

		// A distant fill after the text must not inherit a narrow scissor.
		far := []d.Shape{{id = 2, kind = d.Rect{{75, 45}, {85, 55}}, stroke = RED, fill = {true, RED}, stroke_width = 2}}
		after, ok2 := check_label(t, &r, long, 24, 18, 1, scale, far)
		if ok2 {expect_near(t, after, scale, 84.0, 54.0, seq(RED), "fill after clipped text", 2)}
	}
}

@(test)
empty_labels_and_degenerate_boxes_paint_nothing :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	for scale in SCALES {
		blank: d.Canvas_Doc
		if !make_doc(t, &blank, nil) {return}
		defer d.canvas_destroy(&blank)
		fb: Frame
		defer frame_destroy(&fb)
		base, ok := prepare_render(t, &r, &fb, input_of(&blank, scale))
		if !ok {continue}

		cases := [?]d.Text {
			{origin = {10, 10}, w = 60, h = 30, label = ""},
			{origin = {10, 10}, w = 0, h = 30, label = "abc"},
			{origin = {10, 10}, w = 60, h = 0, label = "abc"},
			{origin = {10, 10}, w = -60, h = 30, label = "abc"},
			{origin = {10, 10}, w = 60, h = -30, label = "abc"},
			{origin = {200, 10}, w = 60, h = 30, label = "off canvas"},
		}
		for c in cases {
			shapes := []d.Shape{{id = 1, kind = c, stroke = WHITE, stroke_width = 1}}
			doc: d.Canvas_Doc
			if !make_doc(t, &doc, shapes) {return}
			defer d.canvas_destroy(&doc)
			f: Frame
			defer frame_destroy(&f)
			img, ok2 := prepare_render(t, &r, &f, input_of(&doc, scale))
			if ok2 {testing.expectf(t, images_equal(base, img), "text %v at %vx painted ink", c, scale)}
		}
	}
}

// ---------------------------------------------------------------------------------------
// Lifetime.
// ---------------------------------------------------------------------------------------

lifetime_scene :: proc() -> []d.Shape {
	@(static) pts := [3]d.Pt{{10, 40}, {30, 50}, {50, 40}}
	@(static) items := [5]d.Shape{}
	items = {
		{id = 1, kind = d.Rect{{10, 10}, {40, 30}}, stroke = RED, fill = {true, {0, 0, 1, 0.5}}, stroke_width = 2},
		{id = 2, kind = d.Freehand{points = pts[:]}, stroke = GREEN, stroke_width = 2},
		{id = 3, kind = d.Text{origin = {50, 10}, w = 40, h = 20, label = "日本 lifetime"}, stroke = WHITE, stroke_width = 1},
		{id = 4, kind = d.Ellipse{{55, 35}, {85, 55}}, stroke = RED, stroke_width = 2},
		{id = 5, kind = d.Arrow{{10, 55}, {45, 55}}, stroke = BLUE, stroke_width = 2},
	}
	return items[:]
}

@(test)
payload_survives_document_and_preview_mutation :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	for scale in SCALES {
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, lifetime_scene()) {return}
		pv := i.Preview{kind = d.Line{{0, 0}, {40, 40}}, stroke = {1, 1, 0, 0.85}, stroke_width = 3}
		f: Frame
		defer frame_destroy(&f)
		in_ := input_of(&doc, scale, preview = &pv)
		first, ok := prepare_render(t, &r, &f, in_)
		if !ok {
			d.canvas_destroy(&doc)
			continue
		}
		// The document, its strings and the preview expire at prepare return.
		d.clear(&doc)
		d.canvas_destroy(&doc)
		pv = {}
		second, ok2 := render_expect(t, &r, &f, in_.target)
		if ok2 {testing.expect(t, images_equal(first, second), "encode after mutation changed the image")}
		// Repeated frames after done are identical.
		for _ in 0 ..< 3 {
			again, ok3 := render_expect(t, &r, &f, in_.target)
			if ok3 {testing.expect(t, images_equal(first, again), "repeated frame differs")}
		}
	}
}

@(test)
slots_alternate_sizes_and_complete_in_reverse :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	doc: d.Canvas_Doc
	if !make_doc(t, &doc, lifetime_scene()) {return}
	defer d.canvas_destroy(&doc)
	fa, fb: Frame
	defer frame_destroy(&fa)
	defer frame_destroy(&fb)
	ia := input_of(&doc, 1)
	ib := input_of(&doc, 2)
	a0, ok1 := prepare_render(t, &r, &fa, ia)
	b0, ok2 := prepare_render(t, &r, &fb, ib)
	if !ok1 || !ok2 {return}

	// Alternate.
	for _ in 0 ..< 2 {
		a, oka := render_expect(t, &r, &fa, ia.target)
		b, okb := render_expect(t, &r, &fb, ib.target)
		if oka {testing.expect(t, images_equal(a, a0), "slot A changed")}
		if okb {testing.expect(t, images_equal(b, b0), "slot B changed")}
	}
	// A frame never encodes into the other slot's target.
	_, e, ok := render_frame(t, &r, &fa, ib.target)
	if ok {testing.expect_value(t, e, Error.Stale)}

	// Both held at once, completed in reverse.
	pa, oka := pass_begin(t, &r, ia.target)
	pb, okb := pass_begin(t, &r, ib.target)
	if !oka || !okb {return}
	suba, ea := frame_encode(&fa, pa.enc, pa.tex, ia.target)
	subb, eb := frame_encode(&fb, pb.enc, pb.tex, ib.target)
	testing.expect_value(t, ea, Error.None)
	testing.expect_value(t, eb, Error.None)
	testing.expect(t, suba.serial != 0 && subb.serial != 0, "no tickets")

	// Held: prepare, encode and destroy are Busy without effect; bad tickets are Stale.
	testing.expect_value(t, frame_prepare(&fa, rig_painters(&r), ia), Error.Busy)
	testing.expect_value(t, frame_destroy(&fa), Error.Busy)
	extra, okx := pass_begin(t, &r, ia.target)
	if okx {
		sub, ebusy := frame_encode(&fa, extra.enc, extra.tex, ia.target)
		testing.expect_value(t, ebusy, Error.Busy)
		testing.expect(t, sub.frame == nil && sub.serial == 0, "busy encode returned a ticket")
		img, fok := pass_finish(t, &extra)
		if fok {testing.expect(t, is_clear(img), "busy encode touched the encoder")}
	}
	testing.expect_value(t, frame_done(Submission{frame = &fa, serial = suba.serial + 7}), Error.Stale)
	testing.expect_value(t, frame_done(Submission{frame = &fa, serial = 0}), Error.Stale)
	testing.expect_value(t, frame_done(Submission{}), Error.Stale)
	testing.expect_value(t, fa.storage.slot.phase, lc.Phase.Held)

	imgb, fb_ok := pass_finish(t, &pb)
	testing.expect_value(t, frame_done(subb), Error.None)
	imga, fa_ok := pass_finish(t, &pa)
	testing.expect_value(t, frame_done(suba), Error.None)
	if fb_ok {testing.expect(t, images_equal(imgb, b0), "slot B image differs after reverse completion")}
	if fa_ok {testing.expect(t, images_equal(imga, a0), "slot A image differs after reverse completion")}
	testing.expect_value(t, frame_done(suba), Error.Stale) // duplicate

	// Discard before submit, then retire.
	pd, okd := pass_begin(t, &r, ia.target)
	if okd {
		sub, ed := frame_encode(&fa, pd.enc, pd.tex, ia.target)
		testing.expect_value(t, ed, Error.None)
		pass_discard(&pd)
		testing.expect_value(t, frame_done(sub), Error.None)
		again, okr := render_expect(t, &r, &fa, ia.target)
		if okr {testing.expect(t, images_equal(again, a0), "encode after discard differs")}
	}
}

@(test)
encode_makes_no_application_allocation_and_slots_balance :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	doc: d.Canvas_Doc
	if !make_doc(t, &doc, lifetime_scene()) {return}
	defer d.canvas_destroy(&doc)
	fa := Fail_Alloc{inner = context.allocator}
	{
		f: Frame
		alloc := fail_allocator(&fa)
		in_ := input_of(&doc, 2)
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_, alloc), Error.None)
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_, alloc), Error.None) // replacement
		count := fa.count

		p, ok := pass_begin(t, &r, in_.target)
		if ok {
			guard := Fail_Alloc{inner = context.allocator, fail_at = 1}
			sub: Submission
			e: Error
			{
				context.allocator = fail_allocator(&guard)
				sub, e = frame_encode(&f, p.enc, p.tex, in_.target)
			}
			testing.expect_value(t, e, Error.None)
			testing.expectf(t, guard.count == 0, "frame_encode made %d application allocations", guard.count)
			_, fok := pass_finish(t, &p)
			if fok {testing.expect_value(t, frame_done(sub), Error.None)}
		}
		testing.expect_value(t, fa.count, count)
		testing.expect_value(t, frame_destroy(&f), Error.None)
		testing.expect_value(t, frame_destroy(&f), Error.None) // idempotent
		testing.expect_value(t, f.storage.slot.phase, lc.Phase.Empty)
	}
	testing.expectf(t, fa.live == 0, "%d allocations outstanding after destroy", fa.live)
	testing.expect_value(t, frame_destroy(nil), Error.None)
}

// ---------------------------------------------------------------------------------------
// Failure.
// ---------------------------------------------------------------------------------------

@(test)
allocator_failure_at_every_stage_preserves_prior_frame :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	old_shapes := []d.Shape{{id = 1, kind = d.Rect{{10, 10}, {60, 40}}, stroke = RED, fill = {true, {0, 0, 1, 0.5}}, stroke_width = 2}}
	old_doc, new_doc: d.Canvas_Doc
	if !make_doc(t, &old_doc, old_shapes) || !make_doc(t, &new_doc, lifetime_scene()) {return}
	defer d.canvas_destroy(&old_doc)
	defer d.canvas_destroy(&new_doc)
	scale := 2.0
	f: Frame
	defer frame_destroy(&f)
	old_in := input_of(&old_doc, scale)
	new_in := input_of(&new_doc, scale)
	before, ok := prepare_render(t, &r, &f, old_in)
	if !ok {return}
	fa := Fail_Alloc{inner = context.allocator}
	succeeded := false
	for n in 1 ..= 600 {
		// Reading back the prior frame advances its submission serial.
		serial := f.storage.slot.serial
		acquired := f.storage.slot.acquired
		fa.count = 0
		fa.fail_at = n
		e := frame_prepare(&f, rig_painters(&r), new_in, fail_allocator(&fa))
		if e == .None {
			succeeded = true
			testing.expectf(t, fa.count < n, "attempt %d reported success although its allocation was injected", n)
			break
		}
		testing.expectf(t, e == .Allocation, "injected allocation failure %d reported %v, want Allocation", n, e)
		testing.expectf(t, f.storage.slot.serial == serial && f.storage.slot.acquired == acquired, "failed prepare %d changed the slot", n)
		after, ok2 := render_expect(t, &r, &f, old_in.target)
		if ok2 {testing.expectf(t, images_equal(before, after), "failed prepare %d changed the prior image", n)}
		if !ok2 {break}
	}
	testing.expect(t, succeeded, "prepare never succeeded within the allocation sweep")
	// Retry after failure with the normal allocator reaches the same image as a fresh slot.
	g: Frame
	defer frame_destroy(&g)
	fresh, ok3 := prepare_render(t, &r, &g, new_in)
	now, ok4 := render_expect(t, &r, &f, new_in.target)
	if ok3 && ok4 {testing.expect(t, images_equal(fresh, now), "image after a retried prepare differs")}
	testing.expect_value(t, frame_destroy(&f), Error.None)
	testing.expectf(t, fa.live == 0, "%d allocations leaked by the sweep", fa.live)
}

@(test)
preflight_failures_leave_ready_slot_and_encoder_untouched :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	doc: d.Canvas_Doc
	if !make_doc(t, &doc, lifetime_scene()) {return}
	defer d.canvas_destroy(&doc)
	f: Frame
	defer frame_destroy(&f)
	in_ := input_of(&doc, 1)
	good, ok := prepare_render(t, &r, &f, in_)
	if !ok {return}
	serial := f.storage.slot.serial

	expect_untouched :: proc(t: ^testing.T, r: ^Rig, f: ^Frame, target: paths.Target, attach_target: paths.Target, nil_attach: bool, want: Error, what: string) {
		p, pok := pass_begin(t, r, attach_target)
		if !pok {return}
		tex := p.tex
		if nil_attach {tex = nil}
		sub, e := frame_encode(f, p.enc, tex, target)
		testing.expectf(t, e == want, "%s: got %v want %v", what, e, want)
		testing.expectf(t, sub.frame == nil && sub.serial == 0, "%s returned a ticket", what)
		img, fok := pass_finish(t, &p)
		if fok {testing.expectf(t, is_clear(img), "%s touched the encoder", what)}
	}
	other := target_at(2)
	expect_untouched(t, &r, &f, other, other, false, .Stale, "target mismatch")
	expect_untouched(t, &r, &f, in_.target, other, false, .Stale, "wrong attachment size")
	expect_untouched(t, &r, &f, in_.target, in_.target, true, .Bad_Input, "nil attachment")
	testing.expect_value(t, f.storage.slot.phase, lc.Phase.Ready)
	testing.expect_value(t, f.storage.slot.serial, serial)

	// A late-found invalid draw is a preflight failure: the slot stays Ready.
	saved := f.storage.payload.draws[0].color
	f.storage.payload.draws[0].color = {2, 0, 0, 1}
	p, pok := pass_begin(t, &r, in_.target)
	if pok {
		sub, e := frame_encode(&f, p.enc, p.tex, in_.target)
		testing.expectf(t, e != .None, "invalid late draw was accepted")
		testing.expect(t, sub.frame == nil, "invalid draw returned a ticket")
		img, fok := pass_finish(t, &p)
		if fok {testing.expect(t, is_clear(img), "invalid draw touched the encoder")}
	}
	f.storage.payload.draws[0].color = saved
	testing.expect_value(t, f.storage.slot.phase, lc.Phase.Ready)
	testing.expect_value(t, f.storage.slot.serial, serial)
	again, ok2 := render_expect(t, &r, &f, in_.target)
	if ok2 {testing.expect(t, images_equal(good, again), "frame differs after a rejected encode")}

	// Unready slot and unready painters.
	z: Frame
	pz, okz := pass_begin(t, &r, in_.target)
	if okz {
		_, ez := frame_encode(&z, pz.enc, pz.tex, in_.target)
		testing.expect_value(t, ez, Error.Not_Ready)
		pass_discard(&pz)
	}
	e := frame_prepare(&z, Painters{}, in_)
	testing.expect_value(t, e, Error.Not_Ready)
	testing.expect_value(t, z.storage.slot.phase, lc.Phase.Empty)
	testing.expect_value(t, frame_prepare(nil, rig_painters(&r), in_), Error.Bad_Input)
}

@(test)
ticket_exhaustion_is_limit_before_mutation :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	doc: d.Canvas_Doc
	if !make_doc(t, &doc, lifetime_scene()) {return}
	defer d.canvas_destroy(&doc)
	f: Frame
	defer frame_destroy(&f)
	test_hooks.max_serial = 1
	defer test_hooks = {}
	in_ := input_of(&doc, 1)
	img, ok := prepare_render(t, &r, &f, in_)
	if !ok {return}
	_, e, ok2 := render_frame(t, &r, &f, in_.target)
	if ok2 {
		testing.expect_value(t, e, Error.Limit)
		testing.expect_value(t, f.storage.slot.phase, lc.Phase.Ready)
		testing.expect_value(t, f.storage.slot.serial, u64(1))
	}
	_ = img
}

@(test)
path_and_sprite_limits_fail_intact_and_hold_exactly :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	lines := []d.Shape {
		{id = 1, kind = d.Line{{10, 10}, {60, 10}}, stroke = RED, stroke_width = 2},
		{id = 2, kind = d.Line{{10, 20}, {60, 20}}, stroke = RED, stroke_width = 2},
		{id = 3, kind = d.Line{{10, 30}, {60, 30}}, stroke = RED, stroke_width = 2},
		{id = 4, kind = d.Text{origin = {10, 40}, w = 80, h = 30, label = "one\ntwo"}, stroke = WHITE, stroke_width = 1},
	}
	doc: d.Canvas_Doc
	if !make_doc(t, &doc, lines) {return}
	defer d.canvas_destroy(&doc)
	prior: d.Canvas_Doc
	if !make_doc(t, &prior, lifetime_scene()) {return}
	defer d.canvas_destroy(&prior)
	f: Frame
	defer frame_destroy(&f)
	base, ok := prepare_render(t, &r, &f, input_of(&prior, 1))
	if !ok {return}
	defer test_hooks = {}

	test_hooks = {max_draws = 2}
	testing.expect_value(t, frame_prepare(&f, rig_painters(&r), input_of(&doc, 1)), Error.Limit)
	test_hooks = {max_sprites = 1}
	testing.expect_value(t, frame_prepare(&f, rig_painters(&r), input_of(&doc, 1)), Error.Limit)
	test_hooks = {}
	after, ok2 := render_expect(t, &r, &f, input_of(&prior, 1).target)
	if ok2 {testing.expect(t, images_equal(base, after), "a Limit failure changed the prior frame")}

	test_hooks = {max_draws = 3, max_sprites = 2}
	testing.expect_value(t, frame_prepare(&f, rig_painters(&r), input_of(&doc, 1)), Error.None)
}

// The review's second reproduction: accepted at prepare, rejected at encode before the fix.
@(test)
text_placement_is_bounded_at_scale_8_and_prepare_never_defers_to_encode :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	items := []d.Shape{{id = 1, kind = d.Text{origin = {-2000000, 0}, w = 2000010, h = 10, label = "A"}, stroke = RED, stroke_width = 1}}
	doc: d.Canvas_Doc
	if !make_doc(t, &doc, items) {return}
	defer d.canvas_destroy(&doc)
	prior: d.Canvas_Doc
	if !make_doc(t, &prior, lifetime_scene()) {return}
	defer d.canvas_destroy(&prior)
	f: Frame
	defer frame_destroy(&f)
	pin := input_of(&prior, 8)
	base, ok := prepare_render(t, &r, &f, pin)
	if !ok {return}
	serial := f.storage.slot.serial
	in_ := input_of(&doc, 8, d.Canvas_Camera{0, 0, 100})
	testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.Limit)
	testing.expect_value(t, f.storage.slot.phase, lc.Phase.Ready)
	testing.expect_value(t, f.storage.slot.serial, serial)
	after, ok2 := render_expect(t, &r, &f, pin.target)
	if ok2 {testing.expect(t, images_equal(base, after), "a Limit failure changed the prior frame")}
}

// Malformed, huge and subnormal inputs through the whole preparation: each outcome is the
// documented error, nothing partial is painted and the slot stays exactly as it was.
@(test)
numeric_boundaries_through_prepare :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	one :: proc(kind: d.Shape_Kind, width: f32 = 2) -> []d.Shape {
		item := make([]d.Shape, 1, context.temp_allocator)
		item[0] = d.Shape{id = 1, kind = kind, stroke = RED, stroke_width = width}
		return item
	}
	Case :: struct {
		name:  string,
		items: []d.Shape,
		cam:   d.Canvas_Camera,
		want:  Error,
	}
	unit := d.Canvas_Camera{0, 0, 1}
	cases := [?]Case {
		{"huge crossing segment", one(d.Line{{-10000000, 0}, {10000000, 50}}), unit, .Limit},
		{"huge segment entirely off canvas", one(d.Line{{10000000, 10000000}, {12000000, 12000000}}), unit, .None},
		{"subnormal coordinate", one(d.Line{{f32_bits(SUB32), 0}, {5, 5}}), unit, .Bad_Input},
		{"largest finite coordinate", one(d.Line{{f32_bits(MAX32), 0}, {5, 5}}), unit, .Limit},
		{"largest finite width", one(d.Line{{0, 0}, {50, 50}}, f32_bits(MAX32)), unit, .Limit},
		{"coordinate bound at zoom 256", one(d.Line{{0, 0}, {16777216, 0}}), {0, 0, 256}, .Limit},
		{"same shape at unit zoom stays within the physical bound", one(d.Line{{0, 0}, {50, 0}}), unit, .None},
		{"tiny zoom", one(d.Line{{0, 0}, {50, 50}}), {0, 0, 1.0 / 1024.0}, .None},
		{"zero zoom", one(d.Line{{0, 0}, {50, 50}}), {0, 0, 0}, .Bad_Input},
		{"subnormal pan", one(d.Line{{0, 0}, {50, 50}}), {f32_bits(SUB32), 0, 1}, .Bad_Input},
		{"far arrow tail", one(d.Arrow{{-5000000, 0}, {20, 20}}), unit, .Limit},
		{"ellipse with zero axes", one(d.Ellipse{{20, 20}, {20, 20}}), unit, .None},
		{"zero length line", one(d.Line{{20, 20}, {20, 20}}), unit, .None},
		{"zero length arrow", one(d.Arrow{{20, 20}, {20, 20}}), unit, .None},
		{"crossing label pen beyond 65536 physical", one(d.Text{origin = {-100000, 10}, w = 100050, h = 20, label = "Hello"}), unit, .Limit},
		{"crossing label at zoom 100", one(d.Text{origin = {-2000000, 0}, w = 2000010, h = 10, label = "A"}), {0, 0, 100}, .Limit},
		{"crossing label top beyond bound", one(d.Text{origin = {10, -100000}, w = 50, h = 100050, label = "Hi"}), unit, .Limit},
		{"ordinary crossing label", one(d.Text{origin = {10, 10}, w = 80, h = 30, label = "Hi"}), unit, .None},
		{"label entirely off canvas far left", one(d.Text{origin = {-100000, 10}, w = 50, h = 20, label = "Hello"}), unit, .None},
	}
	for c in cases {
		for scale in SCALES {
			doc: d.Canvas_Doc
			if !make_doc(t, &doc, c.items) {return}
			defer d.canvas_destroy(&doc)
			f: Frame
			defer frame_destroy(&f)
			in_ := input_of(&doc, scale, c.cam)
			e := frame_prepare(&f, rig_painters(&r), in_)
			testing.expectf(t, e == c.want, "%s at %vx: got %v want %v", c.name, scale, e, c.want)
			if c.want != .None {
				testing.expect_value(t, f.storage.slot.phase, lc.Phase.Empty)
				testing.expect_value(t, f.storage.slot.acquired, u64(0))
			} else {
				_, ok := render_expect(t, &r, &f, in_.target)
				testing.expectf(t, ok, "%s: accepted frame did not render", c.name)
			}
		}
	}

	// Zero-size viewport and subnormal target extents.
	doc: d.Canvas_Doc
	if !make_doc(t, &doc, nil) {return}
	defer d.canvas_destroy(&doc)
	f: Frame
	defer frame_destroy(&f)
	in_ := input_of(&doc, 1, viewport = metal.Rect{10, 10, 0, 0})
	testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.None)
	in_.target = paths.Target{logical = {f64_bits(1), 70}, pixels = {100, 70}}
	testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.Bad_Input)
	testing.expect_value(t, frame_prepare(&f, rig_painters(&r), Prepare_Input{}), Error.Bad_Input)
}
