#+build darwin
#+test
package drawing_view

// Acceptance matrix tests (design.md "Native acceptance matrix"): paint order across path,
// text and path ranges, selection and preview overlap, label clipping on every edge,
// ownership past a live Pen controller, encoder preflight and late-failure retirement,
// fractional anisotropic backing sizes, exact ceilings and the grid far-edge exclusion.
// Everything runs on a real GPU through the shared offscreen rig, which goes through
// vendor/gekko/gputest and vendor/gekko/gpu only.

import "core:math"
import "core:testing"
import d "../drawing"
import i "../drawing_input"
import lc "lifecycle"
import gpu "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import paths "../../vendor/gekko/paths"
import NS "core:sys/darwin/Foundation"

// ---------------------------------------------------------------------------------------
// Helpers.
// ---------------------------------------------------------------------------------------

Region_Stat :: struct {
	total, hit: int,
}

// Counts the pixels lying completely inside the logical box [x0, x1) x [y0, y1) (per-axis
// device scale) and how many of them satisfy `pred`.
region_stat :: proc(img: Image, sx, sy, x0, y0, x1, y1: f64, pred: proc(p: [4]u8) -> bool) -> (s: Region_Stat) {
	for y in int(math.ceil(y0 * sy)) ..< int(math.floor(y1 * sy)) {
		for x in int(math.ceil(x0 * sx)) ..< int(math.floor(x1 * sx)) {
			s.total += 1
			if pred(pixel(img, x, y)) {s.hit += 1}
		}
	}
	return
}

is_blue_px :: proc(p: [4]u8) -> bool {return p[0] <= 2 && p[1] <= 2 && p[2] >= 253}
is_red_px :: proc(p: [4]u8) -> bool {return p[0] >= 253 && p[1] <= 2 && p[2] <= 2}
has_green_px :: proc(p: [4]u8) -> bool {return p[1] > 100}

kinds_of :: proc(f: ^Frame) -> [dynamic]Range_Kind {
	out := make([dynamic]Range_Kind, context.temp_allocator)
	for rg in f.storage.payload.ranges {append(&out, rg.kind)}
	return out
}

expect_kinds :: proc(t: ^testing.T, f: ^Frame, want: []Range_Kind, what: string, loc := #caller_location) {
	got := kinds_of(f)
	same := len(got) == len(want)
	if same {
		for k in 0 ..< len(want) {
			if got[k] != want[k] {same = false}
		}
	}
	testing.expectf(t, same, "%s: range kinds %v want %v", what, got[:], want, loc = loc)
}

// ---------------------------------------------------------------------------------------
// Order: path -> text -> path on shared pixels, and the reverse text -> path.
// ---------------------------------------------------------------------------------------

@(test)
path_text_path_overlap_keeps_submission_order :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	under := d.Shape{id = 1, kind = d.Line{{10, 30}, {90, 30}}, stroke = RED, stroke_width = 12}
	label := d.Shape{id = 2, kind = d.Text{origin = {16, 24}, w = 70, h = 20, label = "WWWWWWW"}, stroke = WHITE, stroke_width = 1}
	over_ := d.Shape{id = 3, kind = d.Line{{50, 27}, {90, 27}}, stroke = BLUE, stroke_width = 6}
	for scale in SCALES {
		{
			// path -> text -> path: the red line is under the text, the blue line over it.
			doc: d.Canvas_Doc
			if !make_doc(t, &doc, []d.Shape{under, label, over_}) {return}
			defer d.canvas_destroy(&doc)
			f: Frame
			defer frame_destroy(&f)
			img, ok := prepare_render(t, &r, &f, input_of(&doc, scale))
			if ok {
				expect_kinds(t, &f, []Range_Kind{.Quads, .Paths, .Sprites, .Paths},"path text path")
				// The late blue line interior hides every glyph pixel beneath it (screen y 28..34).
				blue := region_stat(img, scale, scale, 60, 29.5, 90, 32.5, is_blue_px)
				testing.expectf(t, blue.total > 0 && blue.hit == blue.total, "%vx: %d of %d pixels under the late path are not its color", scale, blue.total - blue.hit, blue.total)
				// Left of it the glyphs show over the early red line.
				white := region_stat(img, scale, scale, 20, 30, 52, 40, has_green_px)
				testing.expectf(t, white.hit > 0, "%vx: no glyph ink over the early path", scale)
			}
		}
		{
			// text -> path: the opaque red line hides all text beneath it.
			doc: d.Canvas_Doc
			if !make_doc(t, &doc, []d.Shape{label, under}) {return}
			defer d.canvas_destroy(&doc)
			f: Frame
			defer frame_destroy(&f)
			img, ok := prepare_render(t, &r, &f, input_of(&doc, scale))
			if ok {
				expect_kinds(t, &f, []Range_Kind{.Quads, .Sprites, .Paths},"text path")
				red := region_stat(img, scale, scale, 20, 30.5, 90, 37.5, is_red_px)
				testing.expectf(t, red.total > 0 && red.hit == red.total, "%vx: %d of %d pixels over the text are not the path color", scale, red.total - red.hit, red.total)
			}
		}
	}
}

// ---------------------------------------------------------------------------------------
// Order: the last preview over both a shape and the selection outline.
// ---------------------------------------------------------------------------------------

@(test)
preview_overlaps_shape_and_selection_outline_last :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	items := []d.Shape{{id = 7, kind = d.Rect{{10, 10}, {50, 50}}, stroke = RED, fill = {true, {0, 1, 0, 0.5}}, stroke_width = 2}}
	for scale in SCALES {
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, items) {return}
		defer d.canvas_destroy(&doc)
		doc.selected_id = {true, 7}
		// Screen y 40..48 crossing the outline at x = 10 (world 6) and the fill.
		pv := i.Preview{kind = d.Line{{0, 40}, {40, 40}}, stroke = BLUE, stroke_width = 8}
		f: Frame
		defer frame_destroy(&f)
		without, ok := prepare_render(t, &r, &f, input_of(&doc, scale))
		if !ok {continue}
		with_pv, ok2 := prepare_render(t, &r, &f, input_of(&doc, scale, preview = &pv))
		if !ok2 {continue}
		expect_kinds(t, &f, []Range_Kind{.Quads, .Paths},"grid, shape+outline, preview coalesce")
		// Without the preview the outline is visible at the crossing; with it, blue wins.
		got := sample(without, scale, 10.5, 44.5)
		testing.expectf(t, got != clear_bytes() && !is_blue_px(got), "%vx: outline missing at the crossing: %v", scale, got)
		expect_near(t, with_pv, scale, 10.5, 44.5, {0, 0, 1}, "preview over the outline", 2)
		expect_near(t, with_pv, scale, 30.5, 44.5, {0, 0, 1}, "preview over the fill", 2)
		// Outside the preview stroke the outline and fill are unchanged.
		fill_color := d.Rgba{0, 1, 0, 0.5}
		expect_near(t, with_pv, scale, 30.5, 20.5, seq(fill_color), "fill away from the preview", 2)
		testing.expectf(t, sample(with_pv, scale, 10.5, 20.5) == sample(without, scale, 10.5, 20.5), "%vx: outline changed away from the preview", scale)
	}
}

// ---------------------------------------------------------------------------------------
// Labels: explicit clipping of glyph ink on every edge.
// ---------------------------------------------------------------------------------------

// Paints `label` with `clip` and without; asserts nothing outside the clip, an exact match
// inside it, visible ink and a real cut.
check_clipped_label :: proc(t: ^testing.T, r: ^Rig, scale: f64, label: string, clip: gpu.Rect, what: string) {
	shapes := []d.Shape{{id = 1, kind = d.Text{origin = {10, 10}, w = 80, h = 24, label = label}, stroke = WHITE, stroke_width = 1}}
	doc, blank: d.Canvas_Doc
	if !make_doc(t, &doc, shapes) || !make_doc(t, &blank, nil) {return}
	defer d.canvas_destroy(&doc)
	defer d.canvas_destroy(&blank)
	fa, fb, fc: Frame
	defer frame_destroy(&fa)
	defer frame_destroy(&fb)
	defer frame_destroy(&fc)
	whole, ok1 := prepare_render(t, r, &fa, input_of(&doc, scale))
	cut, ok2 := prepare_render(t, r, &fb, input_of(&doc, scale, clip = clip))
	grid, ok3 := prepare_render(t, r, &fc, input_of(&blank, scale, clip = clip))
	if !ok1 || !ok2 || !ok3 {return}
	x0, y0, x1, y1 := clip.x, clip.y, clip.x + clip.width, clip.y + clip.height
	testing.expectf(t, ink_outside(cut, scale, x0, y0, x1, y1) == 0, "%s at %vx: ink outside the clip", what, scale)
	mismatch, glyph_ink := 0, 0
	for y in 0 ..< cut.h {
		for x in 0 ..< cut.w {
			px0, px1 := f64(x) / scale, f64(x + 1) / scale
			py0, py1 := f64(y) / scale, f64(y + 1) / scale
			if !(px0 >= x0 && px1 <= x1 && py0 >= y0 && py1 <= y1) {continue}
			if pixel(cut, x, y) != pixel(whole, x, y) {mismatch += 1}
			if pixel(cut, x, y) != pixel(grid, x, y) {glyph_ink += 1}
		}
	}
	testing.expectf(t, mismatch == 0, "%s at %vx: %d pixels inside the clip differ from the unclipped label", what, scale, mismatch)
	testing.expectf(t, glyph_ink > 0, "%s at %vx: no visible glyph ink inside the clip", what, scale)
	testing.expectf(t, !images_equal(whole, cut), "%s at %vx: the clip cut nothing", what, scale)
}

@(test)
glyph_ink_is_clipped_on_left_top_and_below_the_baseline :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	for scale in SCALES {
		// Pen at screen x 14 is left of the clip; glyph tops and bottoms cross its top and bottom.
		check_clipped_label(t, &r, scale, "あいうえおかきくけこ", {20, 18, 50, 12}, "left, top and bottom edges")
		// The baseline (about screen y 26) lies below the clip bottom while the upper glyph ink stays inside.
		check_clipped_label(t, &r, scale, "HgあWy", {0, 0, 100, 22}, "baseline below the clip")
		// Only the lower part of the glyphs is inside: the top edge cuts through the ink.
		check_clipped_label(t, &r, scale, "HgあWy", {0, 24, 100, 30}, "top edge through the ink")
	}
}

// ---------------------------------------------------------------------------------------
// Lifetime: a live Pen controller's preview, destroyed between prepare and encode.
// ---------------------------------------------------------------------------------------

@(test)
payload_survives_pen_controller_mutation_and_destruction :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	for scale in SCALES {
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, lifetime_scene()) {return}
		c: i.Controller
		if e := i.init(&c, &doc, true); !testing.expect_value(t, e, d.Error.None) {
			d.canvas_destroy(&doc)
			return
		}
		live := true
		i.dispatch(&c, i.Set_Bounds{bounds = {true, i.Bounds{origin = {4, 4}, size = {92, 62}}}})
		i.dispatch(&c, i.Set_Tool{.Pen})
		i.dispatch(&c, i.Down{.Left, {14, 20}})
		st := i.state(&c)
		i.dispatch(&c, i.Move{capture = st.left, position = {20, 30}})
		i.dispatch(&c, i.Move{capture = st.left, position = {30, 50}})
		i.dispatch(&c, i.Move{capture = st.left, position = {45, 35}})
		i.dispatch(&c, i.Move{capture = st.left, position = {60, 55}})
		pv, pok := i.preview(&c)
		if !testing.expect(t, pok, "no pen preview") {
			i.destroy(&c)
			d.canvas_destroy(&doc)
			return
		}
		_, is_free := pv.kind.(d.Freehand)
		testing.expect(t, is_free, "a Pen gesture did not preview a Freehand")

		f: Frame
		in_ := input_of(&doc, scale, preview = &pv)
		first, ok := prepare_render(t, &r, &f, in_)
		// Overwrite the controller-owned point buffer, then free it and the document.
		i.dispatch(&c, i.Cancel{})
		i.dispatch(&c, i.Down{.Left, {80, 60}})
		st2 := i.state(&c)
		i.dispatch(&c, i.Move{capture = st2.left, position = {90, 10}})
		i.dispatch(&c, i.Move{capture = st2.left, position = {85, 40}})
		i.destroy(&c)
		live = false
		d.clear(&doc)
		d.canvas_destroy(&doc)
		pv = {}
		if ok {
			second, ok2 := render_expect(t, &r, &f, in_.target)
			if ok2 {testing.expect(t, images_equal(first, second), "encode after the controller was destroyed changed the image")}
			again, ok3 := render_expect(t, &r, &f, in_.target)
			if ok3 {testing.expect(t, images_equal(first, again), "repeated frame differs after controller destruction")}
		}
		testing.expect(t, !live, "controller leaked")
		frame_destroy(&f)
	}
}

// ---------------------------------------------------------------------------------------
// Failure: encoder preflight rejects each bad attachment before any setter.
// ---------------------------------------------------------------------------------------

// One bad attachment: a live diagnostic child of the fixture, borrowed through a separate
// recording command and color of the same fixture. The borrow stays unchanged through the
// validation; the unused command is discarded and the child released afterwards.
Bad_Attachment :: struct {
	diag:  gt.Diagnostic_Pass,
	color: gt.Color,
	cmd:   gt.Command,
	tex:   ^gpu.Target,
	live:  bool, // diagnostic child acquired
	cbind: bool, // color acquired
	rec:   bool, // command recording
}

bad_attachment_open :: proc(t: ^testing.T, r: ^Rig, b: ^Bad_Attachment, size: [2]int, kind: gt.Diagnostic_Kind) -> bool {
	if st := gt.make_diagnostic_pass(&r.fixture, &b.diag, size, kind); !testing.expectf(t, st == .Ok, "gputest.make_diagnostic_pass(%v): %v", kind, st) {return false}
	b.live = true
	if st := gt.make_color(&r.fixture, &b.color, size, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {
		bad_attachment_close(t, b)
		return false
	}
	b.cbind = true
	if st := gt.begin(&r.fixture, &b.cmd, &b.color, size); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {
		bad_attachment_close(t, b)
		return false
	}
	b.rec = true
	d_pass, pst := gt.diagnostic_pass(&b.diag, &b.cmd)
	if !testing.expectf(t, pst == .Ok && d_pass != nil, "gputest.diagnostic_pass: %v", pst) {
		bad_attachment_close(t, b)
		return false
	}
	b.tex = gpu.color_target(d_pass)
	if !testing.expect(t, b.tex != nil, "diagnostic attachment texture") {
		bad_attachment_close(t, b)
		return false
	}
	return true
}

// Discard the unused command first, then release its color, then the diagnostic child.
bad_attachment_close :: proc(t: ^testing.T, b: ^Bad_Attachment) {
	if b.rec {
		testing.expect_value(t, gt.discard(&b.cmd), gt.Status.Ok)
		b.rec = false
	}
	if b.cbind {
		testing.expect_value(t, gt.release_color(&b.color), gt.Status.Ok)
		b.cbind = false
	}
	if b.live {
		testing.expect_value(t, gt.release_diagnostic_pass(&b.diag), gt.Status.Ok)
		b.live = false
	}
	b.tex = nil
}

@(test)
encode_rejects_nil_encoder_and_bad_attachments_before_any_setter :: proc(t: ^testing.T) {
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

	// Opens a valid clear pass for the encoder, then encodes with the diagnostic attachment as
	// the only bad argument. Nothing may reach the clear pass and the slot stays Ready.
	reject :: proc(t: ^testing.T, r: ^Rig, f: ^Frame, target: paths.Target, kind: gt.Diagnostic_Kind, want: Error, what: string) {
		p, pok := pass_begin(t, r, target)
		if !pok {return}
		b: Bad_Attachment
		if !bad_attachment_open(t, r, &b, {target.pixels.x, target.pixels.y}, kind) {
			pass_discard(&p)
			return
		}
		sub: Submission
		e: Error
		{
			NS.scoped_autoreleasepool()
			sub, e = frame_encode(f, p.enc, b.tex, target)
		}
		testing.expectf(t, e == want, "%s: got %v want %v", what, e, want)
		testing.expectf(t, sub.frame == nil && sub.serial == 0, "%s returned a ticket", what)
		bad_attachment_close(t, &b)
		img, fok := pass_finish(t, &p)
		if fok {testing.expectf(t, is_clear(img), "%s touched the encoder", what)}
		testing.expectf(t, f.storage.slot.phase == lc.Phase.Ready, "%s left the slot %v", what, f.storage.slot.phase)
	}

	// A nil encoder with an otherwise valid attachment.
	{
		p, pok := pass_begin(t, &r, in_.target)
		if pok {
			sub, e := frame_encode(&f, nil, p.tex, in_.target)
			testing.expect_value(t, e, Error.Bad_Input)
			testing.expect(t, sub.frame == nil && sub.serial == 0, "nil encoder returned a ticket")
			img, fok := pass_finish(t, &p)
			if fok {testing.expect(t, is_clear(img), "nil encoder touched the pass")}
		}
	}

	reject(t, &r, &f, in_.target, .RGBA, .Metal, "RGBA8Unorm attachment")
	reject(t, &r, &f, in_.target, .Sample_Only, .Metal, "attachment without RenderTarget usage")
	// A real two-slice target isolates the texture-type guard at sample count one.
	reject(t, &r, &f, in_.target, .Array_2D, .Metal, "non-2D array attachment")
	testing.expect_value(t, f.storage.slot.serial, serial)
	again, ok2 := render_expect(t, &r, &f, in_.target)
	if ok2 {testing.expect(t, images_equal(good, again), "frame differs after rejected encodes")}
}

// ---------------------------------------------------------------------------------------
// Failure: an emit error after commands were recorded keeps the ticket live.
// ---------------------------------------------------------------------------------------

@(test)
late_emit_error_returns_live_ticket_that_frame_done_retires :: proc(t: ^testing.T) {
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
	testing.expect(t, len(f.storage.payload.ranges) > 1, "scene must have several ranges")

	test_hooks.late_error = .Metal
	defer test_hooks = {}
	p, pok := pass_begin(t, &r, in_.target)
	if !pok {return}
	sub, e := frame_encode(&f, p.enc, p.tex, in_.target)
	test_hooks = {}
	testing.expect_value(t, e, Error.Metal)
	testing.expect(t, sub.frame == &f && sub.serial != 0, "a late failure must return the live ticket")
	testing.expect_value(t, f.storage.slot.phase, lc.Phase.Held)
	// Held: every other operation is refused until the ticket is retired.
	testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.Busy)
	testing.expect_value(t, frame_destroy(&f), Error.Busy)
	_, e2 := frame_encode(&f, p.enc, p.tex, in_.target)
	testing.expect_value(t, e2, Error.Busy)
	// The first range was recorded and the scissor is full again: the commands are real.
	img, fok := pass_finish(t, &p)
	if fok {testing.expect(t, !is_clear(img), "the commands recorded before the failure are missing")}
	testing.expect_value(t, frame_done(Submission{frame = &f, serial = sub.serial + 1}), Error.Stale)
	testing.expect_value(t, frame_done(sub), Error.None)
	testing.expect_value(t, f.storage.slot.phase, lc.Phase.Ready)
	testing.expect_value(t, frame_done(sub), Error.Stale)
	again, ok2 := render_expect(t, &r, &f, in_.target)
	if ok2 {testing.expect(t, images_equal(good, again), "frame differs after a retired late failure")}
}

// ---------------------------------------------------------------------------------------
// Fractional, rounded, anisotropic backing size: 100.4 x 70.2 points on 201 x 141 pixels.
// ---------------------------------------------------------------------------------------

frac_target :: proc() -> paths.Target {
	return paths.Target{logical = {100.4, 70.2}, pixels = {201, 141}}
}

frac_input :: proc(doc: ^d.Canvas_Doc) -> Prepare_Input {
	return Prepare_Input{doc = doc, camera = d.Canvas_Camera{0, 0, 1}, viewport = VIEWPORT, clip = gpu.Rect{0, 0, 100.4, 70.2}, target = frac_target()}
}

@(test)
fractional_anisotropic_target_quads_match_the_oracle :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	clear_stroke := d.Rgba{0, 0, 0, 0}
	items := []d.Shape {
		{id = 1, kind = d.Rect{{10, 10}, {50, 40}}, stroke = clear_stroke, fill = {true, {0, 0, 1, 0.5}}, stroke_width = 1},
		{id = 2, kind = d.Rect{{30, 20}, {70, 50}}, stroke = clear_stroke, fill = {true, {1, 0, 0, 0.5}}, stroke_width = 1},
	}
	doc: d.Canvas_Doc
	if !make_doc(t, &doc, items) {return}
	defer d.canvas_destroy(&doc)
	f: Frame
	defer frame_destroy(&f)
	in_ := frac_input(&doc)
	img, ok := prepare_render(t, &r, &f, in_)
	if !ok {return}
	logical := in_.target.logical
	o := oracle_init(201, 141)
	eff := eff_of(VIEWPORT, in_.clip, logical)
	for x := 0.0; x < VIEWPORT.width; x += 24 {
		for y := 0.0; y < VIEWPORT.height; y += 24 {
			oracle_quad(&o, VIEWPORT.x + x, VIEWPORT.y + y, 1.5, 1.5, logical, GRID_COLOR, eff)
		}
	}
	oracle_quad(&o, 14, 14, 40, 30, logical, {0, 0, 1, 0.5}, eff)
	oracle_quad(&o, 34, 24, 40, 30, logical, {1, 0, 0, 0.5}, eff)
	compare_oracle(t, img, o, 2, "fractional anisotropic quads")
	testing.expect(t, ink_count(img) > 0, "nothing painted")
}

@(test)
fractional_anisotropic_target_paints_quads_paths_and_text_together :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	clear_stroke := d.Rgba{0, 0, 0, 0}
	base_items := []d.Shape {
		{id = 1, kind = d.Rect{{10, 10}, {40, 25}}, stroke = clear_stroke, fill = {true, GREEN}, stroke_width = 1},
		{id = 2, kind = d.Line{{10, 50}, {80, 50}}, stroke = RED, stroke_width = 3},
	}
	label := d.Shape{id = 3, kind = d.Text{origin = {45, 8}, w = 30, h = 18, label = "Tx日本"}, stroke = WHITE, stroke_width = 1}
	with_items := []d.Shape{base_items[0], base_items[1], label}
	doc, base_doc: d.Canvas_Doc
	if !make_doc(t, &doc, with_items) || !make_doc(t, &base_doc, base_items) {return}
	defer d.canvas_destroy(&doc)
	defer d.canvas_destroy(&base_doc)
	f, fb: Frame
	defer frame_destroy(&f)
	defer frame_destroy(&fb)
	img, ok := prepare_render(t, &r, &f, frac_input(&doc))
	base, ok2 := prepare_render(t, &r, &fb, frac_input(&base_doc))
	if !ok || !ok2 {return}
	expect_kinds(t, &f, []Range_Kind{.Quads, .Paths, .Sprites},"fractional mixed frame")

	sx, sy := 201.0 / 100.4, 141.0 / 70.2
	// The opaque fill (screen 14..44 x 14..29) is exactly its color well inside.
	green := region_stat(img, sx, sy, 16, 16, 42, 27, proc(p: [4]u8) -> bool {return p[0] <= 2 && p[1] >= 253 && p[2] <= 2})
	testing.expectf(t, green.total > 0 && green.hit == green.total, "%d of %d fill pixels wrong", green.total - green.hit, green.total)
	// The 3 point horizontal line (screen y 54) covers 3 * sy device rows in a clean column.
	col := int(math.floor(60 * sx))
	row := int(math.floor(54 * sy))
	cov := coverage_sum(img, false, col, row - 8, row + 8, {255, 0, 0})
	testing.expectf(t, abs(cov - 3 * sy) < 0.4, "line coverage %v want %v", cov, 3 * sy)

	// Text: it differs from the text-free frame only inside its clip box (one device pixel slack).
	bx0, by0, bx1, by1 := 49.0, 12.0, 79.0, 30.0
	inside, outside := 0, 0
	for y in 0 ..< img.h {
		for x in 0 ..< img.w {
			if pixel(img, x, y) == pixel(base, x, y) {continue}
			px0, px1 := f64(x) / sx, f64(x + 1) / sx
			py0, py1 := f64(y) / sy, f64(y + 1) / sy
			if px1 > bx0 - 1 / sx && px0 < bx1 + 1 / sx && py1 > by0 - 1 / sy && py0 < by1 + 1 / sy {
				inside += 1
			} else {
				outside += 1
			}
		}
	}
	testing.expectf(t, inside > 0, "no text ink in the label box")
	testing.expectf(t, outside == 0, "%d differing pixels outside the label clip", outside)
}

// ---------------------------------------------------------------------------------------
// Grid: a dot exactly on the far viewport edge is excluded though the clip extends past it.
// ---------------------------------------------------------------------------------------

@(test)
grid_dot_on_far_viewport_edge_is_excluded :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	Edge_Case :: struct {
		name:     string,
		viewport: gpu.Rect,
		pan:      [2]f32,
		probe:    [2]f64, // a point inside the excluded dot (screen)
	}
	cases := [?]Edge_Case {
		{"x edge (dot at 48)", {4, 4, 48, 40}, {0, 0}, {52.25, 4.25}},
		{"y edge (dot at 48)", {4, 4, 40, 48}, {0, 0}, {4.25, 52.25}},
		{"both edges", {4, 4, 48, 48}, {0, 0}, {52.25, 52.25}},
		{"fractional phase 3.5, dot at 27.5", {4, 4, 27.5, 40}, {-3.5, 0}, {4 + 27.5 + 0.25, 4.25}},
	}
	for c in cases {
		for scale in SCALES {
			doc: d.Canvas_Doc
			if !make_doc(t, &doc, nil) {return}
			defer d.canvas_destroy(&doc)
			f: Frame
			defer frame_destroy(&f)
			clip := gpu.Rect{0, 0, 100, 70} // extends well past the viewport
			in_ := input_of(&doc, scale, d.Canvas_Camera{c.pan[0], c.pan[1], 1}, c.viewport, clip)
			img, ok := prepare_render(t, &r, &f, in_)
			if !ok {continue}
			o := oracle_init(in_.target.pixels.x, in_.target.pixels.y)
			eff := eff_of(c.viewport, clip, LOGICAL)
			x0 := rem_euclid(-f64(c.pan[0]), 24)
			y0 := rem_euclid(-f64(c.pan[1]), 24)
			for x := x0; x < c.viewport.width; x += 24 {
				for y := y0; y < c.viewport.height; y += 24 {
					oracle_quad(&o, c.viewport.x + x, c.viewport.y + y, 1.5, 1.5, LOGICAL, GRID_COLOR, eff)
				}
			}
			compare_oracle(t, img, o, 2, c.name)
			expect_clear(t, img, scale, c.probe.x, c.probe.y, c.name)
		}
	}
}

// ---------------------------------------------------------------------------------------
// Ceilings: exact cap succeeds and cap + 1 is Limit, through frame_prepare.
// ---------------------------------------------------------------------------------------

offscreen_freehand :: proc(id: u64, n: int) -> d.Shape {
	pts := make([]d.Pt, n, context.temp_allocator)
	for k in 0 ..< n {
		pts[k] = d.Pt{1000 + f32(k % 997), 1000 + f32(k % 991)}
	}
	return d.Shape{id = id, kind = d.Freehand{points = pts}, stroke = RED, stroke_width = 1}
}

// Prepares `items` into a fresh slot and returns the error; a success is verified to render.
prepare_items :: proc(t: ^testing.T, r: ^Rig, items: []d.Shape, render: bool) -> Error {
	doc: d.Canvas_Doc
	if !make_doc(t, &doc, items) {return .Bad_Input}
	defer d.canvas_destroy(&doc)
	f: Frame
	defer frame_destroy(&f)
	in_ := input_of(&doc, 1)
	e := frame_prepare(&f, rig_painters(r), in_)
	if e == .None && render {
		_, ok := render_expect(t, r, &f, in_.target)
		testing.expect(t, ok, "accepted frame did not render")
	} else if e != .None {
		testing.expect_value(t, f.storage.slot.phase, lc.Phase.Empty)
	}
	return e
}

@(test)
command_ceilings_are_inclusive :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	// MAX_COMMANDS_PER_PATH.
	testing.expect_value(t, prepare_items(t, &r, []d.Shape{offscreen_freehand(1, MAX_COMMANDS_PER_PATH)}, true), Error.None)
	testing.expect_value(t, prepare_items(t, &r, []d.Shape{offscreen_freehand(1, MAX_COMMANDS_PER_PATH + 1)}, false), Error.Limit)

	// MAX_COMMANDS: sixteen full paths are exactly the cap.
	exact := make([dynamic]d.Shape, context.temp_allocator)
	for k in 0 ..< MAX_COMMANDS / MAX_COMMANDS_PER_PATH {
		append(&exact, offscreen_freehand(u64(k + 1), MAX_COMMANDS_PER_PATH))
	}
	testing.expect_value(t, prepare_items(t, &r, exact[:], true), Error.None)

	// 15 * 65536 + 65535 + a two command line is the cap plus one (1048575 input points).
	over := make([dynamic]d.Shape, context.temp_allocator)
	for k in 0 ..< 15 {
		append(&over, offscreen_freehand(u64(k + 1), MAX_COMMANDS_PER_PATH))
	}
	append(&over, offscreen_freehand(100, MAX_COMMANDS_PER_PATH - 1))
	append(&over, d.Shape{id = 101, kind = d.Line{{1000, 1000}, {1100, 1000}}, stroke = RED, stroke_width = 1})
	testing.expect_value(t, prepare_items(t, &r, over[:], false), Error.Limit)
}

label_with_lines :: proc(id: u64, lines: int) -> d.Shape {
	// "A" followed by `lines - 1` breaks is exactly `lines` lines (all but the first blank).
	s := make([]u8, lines, context.temp_allocator)
	s[0] = 'A'
	for k in 1 ..< lines {s[k] = '\n'}
	return d.Shape{id = id, kind = d.Text{origin = {10, 10}, w = 80, h = 50, label = string(s)}, stroke = WHITE, stroke_width = 1}
}

@(test)
text_line_ceiling_is_inclusive :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	// "A" followed by lines-1 breaks: exactly `lines` lines (all but the first blank).
	testing.expect_value(t, prepare_items(t, &r, []d.Shape{label_with_lines(1, MAX_TEXT_LINES)}, true), Error.None)
	testing.expect_value(t, prepare_items(t, &r, []d.Shape{label_with_lines(1, MAX_TEXT_LINES + 1)}, false), Error.Limit)
	// The ceiling is per frame: two labels sharing it.
	split_ok := []d.Shape{label_with_lines(1, MAX_TEXT_LINES / 2), label_with_lines(2, MAX_TEXT_LINES / 2)}
	testing.expect_value(t, prepare_items(t, &r, split_ok, false), Error.None)
	split_bad := []d.Shape{label_with_lines(1, MAX_TEXT_LINES / 2), label_with_lines(2, MAX_TEXT_LINES / 2 + 1)}
	testing.expect_value(t, prepare_items(t, &r, split_bad, false), Error.Limit)
}

@(test)
grid_candidate_ceiling_is_inclusive_through_prepare :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	doc: d.Canvas_Doc
	if !make_doc(t, &doc, nil, d.Canvas_Camera{0, 0, 0.25}) {return}
	defer d.canvas_destroy(&doc)
	// Step 8: a viewport of 4088 yields 512 padded candidates per axis, 512 * 512 = the cap.
	exact_target := paths.Target{logical = {4088, 4088}, pixels = {4088, 4088}}
	exact := Prepare_Input {
		doc      = &doc,
		camera   = d.Canvas_Camera{0, 0, 0.25},
		viewport = gpu.Rect{0, 0, 4088, 4088},
		clip     = gpu.Rect{0, 0, 4088, 4088},
		target   = exact_target,
	}
	f: Frame
	defer frame_destroy(&f)
	testing.expect_value(t, frame_prepare(&f, rig_painters(&r), exact), Error.None)
	// The dot exactly on the far edge is excluded: 511 x 511 dots remain.
	testing.expect_value(t, len(f.storage.payload.quads), 511 * 511)
	serial := f.storage.slot.serial
	// 513 candidates on one axis exceeds the cap and leaves the slot as it was.
	over_target := paths.Target{logical = {4096, 4088}, pixels = {4096, 4088}}
	over := exact
	over.viewport = gpu.Rect{0, 0, 4096, 4088}
	over.clip = over.viewport
	over.target = over_target
	testing.expect_value(t, frame_prepare(&f, rig_painters(&r), over), Error.Limit)
	testing.expect_value(t, f.storage.slot.phase, lc.Phase.Ready)
	testing.expect_value(t, f.storage.slot.serial, serial)
	testing.expect_value(t, len(f.storage.payload.quads), 511 * 511)
}

@(test)
retained_byte_ceiling_is_inclusive_and_failure_is_atomic :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	doc, prior: d.Canvas_Doc
	if !make_doc(t, &doc, lifetime_scene()) {return}
	if !make_doc(t, &prior, []d.Shape{{id = 1, kind = d.Rect{{10, 10}, {60, 40}}, stroke = RED, fill = {true, {0, 0, 1, 0.5}}, stroke_width = 2}}) {
		d.canvas_destroy(&doc)
		return
	}
	defer d.canvas_destroy(&doc)
	defer d.canvas_destroy(&prior)
	defer test_hooks = {}

	probe: Frame
	defer frame_destroy(&probe)
	if e := frame_prepare(&probe, rig_painters(&r), input_of(&doc, 1)); !testing.expect_value(t, e, Error.None) {return}
	need := probe.storage.payload.bytes
	testing.expect(t, need > 1, "the scene retains nothing")

	f: Frame
	defer frame_destroy(&f)
	before, ok := prepare_render(t, &r, &f, input_of(&prior, 1))
	if !ok {return}
	serial := f.storage.slot.serial
	test_hooks.max_bytes = need - 1
	testing.expect_value(t, frame_prepare(&f, rig_painters(&r), input_of(&doc, 1)), Error.Limit)
	testing.expect_value(t, f.storage.slot.phase, lc.Phase.Ready)
	testing.expect_value(t, f.storage.slot.serial, serial)
	after, ok2 := render_expect(t, &r, &f, input_of(&prior, 1).target)
	if ok2 {testing.expect(t, images_equal(before, after), "a byte-limit failure changed the prior frame")}
	test_hooks.max_bytes = need
	testing.expect_value(t, frame_prepare(&f, rig_painters(&r), input_of(&doc, 1)), Error.None)
	testing.expect_value(t, f.storage.payload.bytes, need)
}
