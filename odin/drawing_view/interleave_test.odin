#+build darwin
#+test
package drawing_view

// Independent correctness, differential predicate, budget/limit, lifecycle/ticket,
// scissor-handoff and BGRA readback parity tests for the interleave culling optimizations
// (Candidate A: offscreen Rect fills; Candidate B: post-raster off-ink Text sprites).
// Rendering, staging, observation and readback go through vendor/gekko/gputest and
// vendor/gekko/gpu only.

import "core:fmt"
import "core:math"
import "core:testing"
import d "../drawing"
import di "../drawing_input"
import lc "lifecycle"
import gpu "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"

// ---------------------------------------------------------------------------------------
// Local BGRA8Unorm readback helper: validates the pass descriptor before observing, then
// stages, waits and takes the tightly packed active BGRA bytes (no row padding).
// ---------------------------------------------------------------------------------------

@(private = "file")
BGRA_Image :: struct {
	w, h: int,
	bgra: []u8, // tightly packed w * h * 4 BGRA bytes, temp allocated
}

// Measured by gputest.observe. Never derived from payload histograms or emitter statistics.
@(private = "file")
Obs :: struct {
	counts:      gt.Counts,
	event_count: int,
}

// Synchronous context for one observation: only the inputs and result slots it needs.
@(private = "file")
Obs_Ctx :: struct {
	f:      ^Frame,
	rpd:    ^gpu.Pass,
	tex:    ^gpu.Target,
	target: paths.Target,
	sub:    Submission, // kept even if encoding later fails
	err:    Error,
	opened: int,
	ended:  int,
}

// Uses only the borrowed observed command and the configured pass. A successful open is
// always ended once.
@(private = "file")
obs_callback :: proc(cmd: ^gpu.Command, user: rawptr) -> bool {
	c := (^Obs_Ctx)(user)
	enc := gpu.begin_overlay(cmd, c.rpd)
	if enc == nil {return false}
	c.opened += 1
	c.sub, c.err = frame_encode(c.f, enc, c.tex, c.target)
	gpu.end_overlay(enc)
	c.ended += 1
	return c.err == .None
}

// Abandons a failed observed render: unsubmitted work is discarded first, then the live
// ticket (if any) is retired exactly once.
@(private = "file")
obs_abandon :: proc(t: ^testing.T, cmd: ^gt.Command, sub: Submission) {
	testing.expect_value(t, gt.discard(cmd), gt.Status.Ok)
	if sub.frame != nil {
		testing.expect_value(t, frame_done(sub), Error.None)
	}
}

// Clear pass into a fresh private color, opened through gputest.observe, then staged,
// submitted, waited and read back. `events` may be nil (counts only) or a fresh slice whose
// written prefix is returned in `obs.event_count`.
@(private = "file")
render_observed :: proc(
	t: ^testing.T,
	r: ^Rig,
	f: ^Frame,
	target: paths.Target,
	events: []gt.Event = nil,
) -> (
	img: BGRA_Image,
	sub_out: Submission,
	enc_err: Error,
	obs: Obs,
	ok: bool,
) {
	w, h := target.pixels.x, target.pixels.y
	size := [2]int{w, h}
	color: gt.Color
	if st := gt.make_color(&r.fixture, &color, size, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {return}
	defer testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
	cmd: gt.Command
	if st := gt.begin(&r.fixture, &cmd, &color, size); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {return}
	defer testing.expect_value(t, gt.discard(&cmd), gt.Status.Ok) // an empty no-op once closed

	clear := clear_color(CLEAR)
	rpd, pst := gt.pass(&cmd, .Clear, clear)
	if !testing.expectf(t, pst == .Ok && rpd != nil, "gputest.pass: %v", pst) {return}
	real_cmd := gt.handle(&cmd)
	tex := gt.target(&color)
	if !testing.expect(t, real_cmd != nil && tex != nil, "recording command handle and target") {return}
	if !testing.expect_value(t, text.validate_pass_descriptor(&r.tp, real_cmd, rpd, tex, target.logical, true, clear), text.Error.None) {
		return
	}

	ctx := Obs_Ctx{f = f, rpd = rpd, tex = tex, target = target}
	counts, event_count, invoked, callback_ok, ost := gt.observe(&cmd, obs_callback, &ctx, events)
	sub_out, enc_err = ctx.sub, ctx.err
	good := testing.expectf(
		t,
		invoked && callback_ok && ost == .Ok && ctx.opened == 1 && ctx.ended == 1 && counts.opens == 1 && counts.ends == 1,
		"observation: invoked=%v callback_ok=%v status=%v encode=%v opens/ends %d/%d counts=%v",
		invoked, callback_ok, ost, ctx.err, ctx.opened, ctx.ended, counts,
	)
	if good && events == nil {
		good = testing.expectf(t, event_count == 0, "events were not requested but %d were written", event_count)
	}
	if !good {
		// A false callback or imbalance requires discard: never stage or commit it.
		obs_abandon(t, &cmd, ctx.sub)
		sub_out = {}
		return
	}
	obs = Obs{counts = counts, event_count = event_count}

	if st := gt.stage_bgra(&cmd, size); !testing.expectf(t, st == .Ok, "gputest.stage_bgra: %v", st) {
		obs_abandon(t, &cmd, ctx.sub)
		sub_out = {}
		return
	}
	if st := gt.commit(&cmd); !testing.expectf(t, st == .Ok, "gputest.commit: %v", st) {
		obs_abandon(t, &cmd, ctx.sub)
		sub_out = {}
		return
	}
	st := wait_terminal(&cmd)
	waited := testing.expectf(t, st == .Ok, "command did not complete: %v", st)
	bgra: []u8
	if waited {
		got, tst := gt.take_bgra(&cmd, context.temp_allocator)
		if testing.expectf(t, tst == .Ok, "gputest.take_bgra: %v", tst) &&
		   testing.expectf(t, len(got) == 4 * w * h, "readback length %d want %d", len(got), 4 * w * h) {
			bgra = got
		}
	}
	closed := testing.expect_value(t, gt.close(&cmd), gt.Status.Ok)
	// The ticket is retired once, after the terminal wait.
	if ctx.sub.frame != nil {
		testing.expect_value(t, frame_done(ctx.sub), Error.None)
	}
	if !waited || !closed || bgra == nil {
		sub_out = {}
		return
	}
	img = BGRA_Image{w = w, h = h, bgra = bgra}
	return img, sub_out, enc_err, obs, true
}

// Positive observations: at least one draw and instance were really measured.
@(private = "file")
expect_drawn :: proc(t: ^testing.T, o: Obs, what: string, loc := #caller_location) {
	testing.expectf(t, o.counts.draws > 0 && o.counts.instances > 0, "%s: nothing was drawn: %v", what, o.counts, loc = loc)
}

// Both observations must have measured exactly the same real calls and bytes.
@(private = "file")
expect_same_counts :: proc(t: ^testing.T, a, b: Obs, what: string, loc := #caller_location) {
	testing.expectf(t, a.counts == b.counts, "%s: measured counts differ %v vs %v", what, a.counts, b.counts, loc = loc)
}

// Even though the clear pass opens and ends once, nothing was drawn or uploaded.
@(private = "file")
expect_undrawn :: proc(t: ^testing.T, o: Obs, what: string, loc := #caller_location) {
	want := gt.Counts{opens = 1, ends = 1}
	testing.expectf(t, o.counts == want, "%s: expected only the clear pass, measured %v", what, o.counts, loc = loc)
}

// Ordered events of one pass over the 5x3 grid dots (one 127-quad batch) followed by n visible
// sprites in batches of at most text.PREPARED_BATCH_CAP, then End, all on encoder 1.
@(private = "file")
expect_sprite_events :: proc(t: ^testing.T, ev: []gt.Event, o: Obs, n: int, what: string, loc := #caller_location) {
	cap_ := text.PREPARED_BATCH_CAP
	b := (n + cap_ - 1) / cap_
	want_events := 2 + 2 + b + n
	if !testing.expectf(t, o.event_count == want_events && want_events <= len(ev), "%s: %d events, want %d", what, o.event_count, want_events, loc = loc) {return}
	got := ev[:o.event_count]
	testing.expectf(t, got[0].kind == .Open && got[0].encoder == 1, "%s: first event %v", what, got[0], loc = loc)
	testing.expectf(t, got[1].kind == .Vertex && got[1].encoder == 1 && got[1].length == 32 * 15, "%s: grid upload %v", what, got[1], loc = loc)
	testing.expectf(
		t,
		got[2].kind == .Draw_Instanced && got[2].encoder == 1 && got[2].start == 0 && got[2].vertices == 4 && got[2].instances == 15,
		"%s: grid draw %v", what, got[2], loc = loc,
	)
	at := 3
	left := n
	for left > 0 {
		k := min(left, cap_)
		v := got[at]
		testing.expectf(t, v.kind == .Vertex && v.encoder == 1 && v.length == u64(32 * k), "%s: sprite upload %v for %d records", what, v, k, loc = loc)
		for j in 0 ..< k {
			dr := got[at + 1 + j]
			testing.expectf(
				t,
				dr.kind == .Draw && dr.encoder == 1 && dr.start == u64(4 * j) && dr.vertices == 4 && dr.instances == 1,
				"%s: sprite draw %d %v", what, j, dr, loc = loc,
			)
		}
		at += 1 + k
		left -= k
	}
	testing.expectf(t, got[at].kind == .End && got[at].encoder == 1 && at == o.event_count - 1, "%s: last event %v", what, got[at], loc = loc)
	c := o.counts
	testing.expectf(t, c.opens == 1 && c.ends == 1, "%s: opens/ends %d/%d", what, c.opens, c.ends, loc = loc)
	testing.expectf(t, c.draws == u64(n + 1) && c.instances == u64(n + 15), "%s: draws/instances %d/%d", what, c.draws, c.instances, loc = loc)
	testing.expectf(t, c.vertex_calls == u64(b + 1) && c.vertex_bytes == u64(32 * (15 + n)), "%s: vertex calls/bytes %d/%d", what, c.vertex_calls, c.vertex_bytes, loc = loc)
	testing.expectf(t, c.fragment_calls == 0 && c.fragment_bytes == 0, "%s: fragment uploads %d/%d", what, c.fragment_calls, c.fragment_bytes, loc = loc)
}

@(private = "file")
expect_bgra_identical :: proc(t: ^testing.T, a, b: BGRA_Image, label: string, loc := #caller_location) {
	if !testing.expectf(t, a.w == b.w && a.h == b.h, "%s: size mismatch %dx%d vs %dx%d", label, a.w, a.h, b.w, b.h, loc = loc) {
		return
	}
	ch_names := [4]string{"B", "G", "R", "A"}
	for y in 0 ..< a.h {
		for x in 0 ..< a.w {
			o := (y * a.w + x) * 4
			for ch in 0 ..< 4 {
				if a.bgra[o + ch] != b.bgra[o + ch] {
					testing.expectf(
						t,
						false,
						"%s: BGRA mismatch at (%d,%d) ch %s: got=%d want=%d",
						label, x, y, ch_names[ch], a.bgra[o + ch], b.bgra[o + ch],
						loc = loc,
					)
					return
				}
			}
		}
	}
}

// ---------------------------------------------------------------------------------------
// 1. Differential predicate tests: rect_fill_disjoint vs gpu.quad_pixel_box,
//    and bitmap_draw_invisible vs real uploaded text.Sprite + text.plan_draw.
// ---------------------------------------------------------------------------------------

@(test)
interleave_rect_fill_disjoint_sound_against_quad_pixel_box :: proc(t: ^testing.T) {
	targets := [?]paths.Target{
		{logical = {100, 70}, pixels = {100, 70}},
		{logical = {100, 70}, pixels = {200, 140}},
		{logical = {100.4, 70.2}, pixels = {201, 141}},
		{logical = {960, 640}, pixels = {1920, 1280}},
	}
	clips := [?]gpu.Rect{
		{0, 0, 100, 70},
		{10.25, 12.75, 55.5, 39.25},
		{15.5, 20.5, 0.25, 0.25}, // subpixel sliver around half-pixel boundary
		{20.1, 10.3, 60.4, 40.6},
	}
	// Probes covering touching on all 4 sides, tiny overlaps, slivers, and full misses.
	xs := [?]f64{-50, -0.5, 0, 10.25, 15.25, 15.5, 15.6, 15.75, 20.1, 65.75, 80.5, 100, 120}
	ws := [?]f64{0.001, 0.25, 0.5, 1.0, 10.0, 50.0}
	color := [4]f32{0.3, 0.5, 0.8, 0.5}

	rejected := 0
	retained := 0
	for target in targets {
		for clip_in in clips {
			eff := box_intersect(box_of(clip_in), Box{0, 0, target.logical.x, target.logical.y})
			if box_empty(eff) {continue}
			clip := box_rect(eff)
			for x in xs {
				for w in ws {
					for y in xs {
						bounds := gpu.Rect{x, y, w, w}
						disj := rect_fill_disjoint(bounds, clip, target.logical)
						_, vis := gpu.quad_pixel_box(
							gpu.Quad{bounds = bounds, clip = clip, rgba = color},
							target.logical.x, target.logical.y,
							target.pixels.x, target.pixels.y,
						)
						if disj {
							rejected += 1
							testing.expectf(t, !vis, "rect_fill_disjoint rejected visible quad bounds=%v clip=%v target=%v", bounds, clip, target)
						} else {
							retained += 1
						}
					}
				}
			}
		}
	}
	testing.expect(t, rejected > 0 && retained > 0, "differential sweep must cover both rejections and retentions")

	// Invalid bounds/clips must never be treated as disjoint.
	nan := math.nan_f64()
	inf := math.inf_f64(1)
	testing.expect(t, !rect_fill_disjoint(gpu.Rect{nan, 0, 10, 10}, gpu.Rect{0, 0, 50, 50}, {100, 70}))
	testing.expect(t, !rect_fill_disjoint(gpu.Rect{inf, 0, 10, 10}, gpu.Rect{0, 0, 50, 50}, {100, 70}))
	testing.expect(t, !rect_fill_disjoint(gpu.Rect{0, 0, -5, 10}, gpu.Rect{0, 0, 50, 50}, {100, 70}))
	testing.expect(t, !rect_fill_disjoint(gpu.Rect{0, 0, 10, 10}, gpu.Rect{0, 0, -1, 50}, {100, 70}))
}

@(test)
interleave_bitmap_draw_invisible_matches_plan_draw :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)

	targets := [?]paths.Target{
		{logical = {100, 70}, pixels = {100, 70}},
		{logical = {100, 70}, pixels = {200, 140}},
		{logical = {100.4, 70.2}, pixels = {201, 141}},
	}
	labels := [?]string{
		"Hi",
		"jW", // negative bearing / descender
		"絵巻", // Japanese
		"e\u0301a\u0308", // combining marks
	}
	clips := [?]gpu.Rect{
		{0, 0, 100, 70},
		{20.25, 15.75, 50.5, 35.25},
		{50.5, 30.5, 0.25, 0.25},
	}
	pens := [?][2]f64{
		{-80, 20},
		{-5, 20},
		{18, 25},
		{20.25, 25.5},
		{68, 25},
		{105, 25},
		{30, -20},
		{30, 85},
	}

	invis_count := 0
	vis_count := 0
	for target in targets {
		scale, sok := text.scale_for_target(target.logical.x, target.logical.y, target.pixels.x, target.pixels.y)
		if !testing.expect(t, sok, "scale_for_target") {return}
		for s in labels {
			line: text.Line
			if !testing.expect_value(t, text.line_init(&line, s, "", 14.0), text.Error.None) {return}
			defer text.line_destroy(&line)
			bm: text.Bitmap
			if !testing.expect_value(t, text.rasterize(&bm, &line, WHITE, scale), text.Error.None) {return}
			defer text.bitmap_destroy(&bm)
			if text.bitmap_empty(&bm) {continue}
			sp: text.Sprite
			if !testing.expect_value(t, text.upload(&sp, &r.tp, &bm), text.Error.None) {return}
			defer text.sprite_destroy(&sp)

			for clip in clips {
				for pen in pens {
					pred_invis := bitmap_draw_invisible(&bm, pen, clip, target, scale)
					_, plan_vis, perr := text.plan_draw(
						text.Draw{sprite = &sp, baseline = pen, clip = clip},
						target.logical.x, target.logical.y,
						target.pixels.x, target.pixels.y,
						scale,
					)
					testing.expect_value(t, perr, text.Error.None)
					testing.expectf(
						t,
						pred_invis == !plan_vis,
						"mismatch for %q pen=%v clip=%v target=%v: pred_invis=%v plan_vis=%v",
						s, pen, clip, target, pred_invis, plan_vis,
					)
					if pred_invis {invis_count += 1} else {vis_count += 1}
				}
			}
		}
	}
	testing.expect(t, invis_count > 0 && vis_count > 0, "must cover both visible and invisible sprite placements")
}

// ---------------------------------------------------------------------------------------
// 2. Rectangles: reversed/touching, fractional/anisotropic clip, missed fill with
//    visible thick stroke, selected clipped object, grid unchanged.
// ---------------------------------------------------------------------------------------

@(test)
interleave_rect_cull_preserves_thick_stroke_selection_and_fractional_clip :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)

	// Viewport/clip is [20.25, 80.75) x [15.25, 55.75).
	// Shape 1: reversed rect touching left clip edge ([10, 20.25) x [20, 45]) -> fill culled, thick stroke reaches clip!
	// Shape 2: offscreen rect right of clip ([84, 95] x [20, 40]) with selection -> fill culled, selection pad=4 reaches clip!
	// Shape 3: subpixel sliver overlapping clip ([20.0, 20.4] x [20, 40]) -> retained unchanged.
	// Shape 4: visible rect inside clip.
	// Shape 5: touching right clip edge ([80.75, 92] x [20, 35]) -> fill culled, thin stroke misses clip.
	// Shape 6: touching top clip edge ([30, 50] x [5, 15.25]) -> fill culled, thick stroke reaches clip.
	// Shape 7: touching bottom clip edge ([30, 50] x [55.75, 68]) -> fill culled, thick stroke reaches clip.
	shapes := []d.Shape{
		{id = 1, kind = d.Rect{{20.25, 45}, {10, 20}}, stroke = RED, fill = {true, {0, 0, 1, 0.5}}, stroke_width = 6},
		{id = 2, kind = d.Rect{{84.0, 20}, {95.0, 40}}, stroke = GREEN, fill = {true, {1, 0, 1, 0.5}}, stroke_width = 1},
		{id = 3, kind = d.Rect{{20.0, 20}, {20.4, 40}}, stroke = {0, 0, 0, 0}, fill = {true, {0, 1, 1, 0.7}}, stroke_width = 1},
		{id = 4, kind = d.Rect{{30, 22}, {70, 48}}, stroke = WHITE, fill = {true, {0.2, 0.6, 0.9, 0.4}}, stroke_width = 2},
		{id = 5, kind = d.Rect{{80.75, 20}, {92.0, 35}}, stroke = BLUE, fill = {true, {0.8, 0.2, 0.2, 0.5}}, stroke_width = 1},
		{id = 6, kind = d.Rect{{30, 5}, {50, 15.25}}, stroke = GREEN, fill = {true, {1, 1, 0, 0.5}}, stroke_width = 6},
		{id = 7, kind = d.Rect{{50, 68}, {30, 55.75}}, stroke = BLUE, fill = {true, {0, 1, 1, 0.5}}, stroke_width = 6},
	}

	doc: d.Canvas_Doc
	if !make_doc(t, &doc, shapes) {return}
	defer d.canvas_destroy(&doc)
	doc.selected_id = {true, 2}

	targets := [?]paths.Target{
		{logical = {100, 70}, pixels = {100, 70}},
		{logical = {100, 70}, pixels = {200, 140}},
		{logical = {100.4, 70.2}, pixels = {201, 141}},
	}
	for target in targets {
		in_ := Prepare_Input{
			doc      = &doc,
			camera   = {0, 0, 1},
			viewport = {0, 0, 100, 70},
			clip     = {20.25, 15.25, 60.5, 40.5},
			target   = target,
		}
		f: Frame
		defer frame_destroy(&f)
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.None)
		// Shapes 1, 2, 5, 6, 7 had fills culled -> has_omitted is true; only grid + shapes 3 & 4 fills remain.
		testing.expect(t, f.storage.payload.has_omitted, "expected omitted rect fills")
		// Surviving path draws: shape 1 stroke + shape 2 selection + shape 4 stroke + shape 5 stroke (pad=3 reaches 80.75) + shape 6 stroke + shape 7 stroke = 6.
		testing.expect_value(t, len(f.storage.payload.draws), 6)

		img, ok := render_expect(t, &r, &f, target)
		if !ok {return}
		scale_x := f64(target.pixels.x) / target.logical.x
		scale_y := f64(target.pixels.y) / target.logical.y
		// Thick red stroke of shape 1 must be visible just inside x=20.25 (e.g. x=21.5, y=30).
		p1 := pixel(img, int(math.floor(21.5 * scale_x)), int(math.floor(30.0 * scale_y)))
		testing.expectf(t, p1 != clear_bytes(), "thick stroke from culled-fill rect missing at target %v", target)
		// Selection outline of offscreen shape 2 (at x = 84 - 4 = 80) must be visible at x=80, y=30.
		p2 := pixel(img, int(math.floor(80.0 * scale_x)), int(math.floor(30.0 * scale_y)))
		testing.expectf(t, p2 != clear_bytes(), "selection outline of offscreen rect missing at target %v", target)
		// Thick green stroke of top-touching shape 6 must be visible just inside y=15.25 (x=40, y=16.5).
		p6 := pixel(img, int(math.floor(40.0 * scale_x)), int(math.floor(16.5 * scale_y)))
		testing.expectf(t, p6 != clear_bytes(), "thick stroke from top-touching culled-fill rect missing at target %v", target)
		// Thick blue stroke of bottom-touching shape 7 must be visible just inside y=55.75 (x=40, y=54.5).
		p7 := pixel(img, int(math.floor(40.0 * scale_x)), int(math.floor(54.5 * scale_y)))
		testing.expectf(t, p7 != clear_bytes(), "thick stroke from bottom-touching culled-fill rect missing at target %v", target)
		// Untouched margin outside clip must remain exact clear color.
		testing.expect_value(t, pixel(img, 2, 2), clear_bytes())
	}
}

// ---------------------------------------------------------------------------------------
// 3. Visual order, range coalescing, preview over selection, scissor restoration,
//    and sprite capacity boundaries (126, 127, 128) across omitted spans.
// ---------------------------------------------------------------------------------------

@(test)
interleave_coalescing_order_preview_and_bgra_parity :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)

	// Reference visible-only scene:
	// - Visible translucent rect + stroke (id=1, selected)
	// - Crossing line covering part of selection (id=2)
	// - Visible text (id=3)
	// - Crossing path after text (id=4)
	// - Distant final rect fill after clipped text to catch leaked scissors (id=5)
	// Plus overlapping preview!
	vis_shapes := []d.Shape{
		{id = 1, kind = d.Rect{{10, 10}, {50, 45}}, stroke = RED, fill = {true, {0.1, 0.3, 0.9, 0.45}}, stroke_width = 2},
		{id = 2, kind = d.Line{{5, 14}, {65, 14}}, stroke = GREEN, stroke_width = 3},
		{id = 3, kind = d.Text{origin = {14, 18}, w = 48, h = 38, label = "絵巻\r\njW e\u0301a\u0308"}, stroke = WHITE, stroke_width = 1},
		{id = 4, kind = d.Line{{16, 12}, {48, 44}}, stroke = {1, 0.2, 0.8, 0.7}, stroke_width = 2.5},
		{id = 5, kind = d.Rect{{72, 48}, {94, 64}}, stroke = WHITE, fill = {true, {0.2, 0.8, 0.4, 0.6}}, stroke_width = 1.5},
	}

	// Same scene with dense offscreen filled rects and wide-box off-ink labels intermixed
	// between every visible shape.
	mixed := make([dynamic]d.Shape, 0, 64)
	defer delete(mixed)
	next_id: u64 = 100
	for s, idx in vis_shapes {
		// Inject offscreen filled rects on all 4 sides and a wide-box off-ink label before each visible shape.
		append(&mixed, d.Shape{id = next_id, kind = d.Rect{{-80, 10}, {-20, 40}}, stroke = RED, fill = {true, {1, 0, 0, 0.5}}, stroke_width = 1}); next_id += 1
		append(&mixed, d.Shape{id = next_id, kind = d.Rect{{120, 10}, {180, 40}}, stroke = BLUE, fill = {true, {0, 0, 1, 0.5}}, stroke_width = 1}); next_id += 1
		append(&mixed, d.Shape{id = next_id, kind = d.Text{origin = {-120, 20}, w = 200, h = 20, label = "Off"}, stroke = WHITE, stroke_width = 1}); next_id += 1
		append(&mixed, s)
		if idx == 1 {
			append(&mixed, d.Shape{id = next_id, kind = d.Rect{{10, -60}, {40, -10}}, stroke = GREEN, fill = {true, {0, 1, 0, 0.5}}, stroke_width = 1}); next_id += 1
			append(&mixed, d.Shape{id = next_id, kind = d.Rect{{10, 90}, {40, 140}}, stroke = WHITE, fill = {true, {1, 1, 1, 0.5}}, stroke_width = 1}); next_id += 1
		}
	}

	doc_ref, doc_mix: d.Canvas_Doc
	if !make_doc(t, &doc_ref, vis_shapes) {return}
	defer d.canvas_destroy(&doc_ref)
	if !make_doc(t, &doc_mix, mixed[:]) {return}
	defer d.canvas_destroy(&doc_mix)
	doc_ref.selected_id = {true, 1}
	doc_mix.selected_id = {true, 1}

	pv := di.Preview{
		kind         = d.Line{{6, 6}, {56, 52}},
		stroke       = {0.9, 0.9, 0.1, 0.8},
		stroke_width = 3,
	}

	for scale in ([2]f64{1, 2}) {
		target := target_at(scale)
		f_ref, f_mix: Frame
		defer frame_destroy(&f_ref)
		defer frame_destroy(&f_mix)

		in_ref := Prepare_Input{doc = &doc_ref, preview = &pv, camera = {0, 0, 1}, viewport = full_clip(), clip = full_clip(), target = target}
		in_mix := Prepare_Input{doc = &doc_mix, preview = &pv, camera = {0, 0, 1}, viewport = full_clip(), clip = full_clip(), target = target}
		testing.expect_value(t, frame_prepare(&f_ref, rig_painters(&r), in_ref), Error.None)
		testing.expect_value(t, frame_prepare(&f_mix, rig_painters(&r), in_mix), Error.None)

		// Every offscreen fill and wide-box off-ink label was culled -> identical retained counts and ranges!
		testing.expect_value(t, len(f_mix.storage.payload.quads), len(f_ref.storage.payload.quads))
		testing.expect_value(t, len(f_mix.storage.payload.draws), len(f_ref.storage.payload.draws))
		testing.expect_value(t, len(f_mix.storage.payload.sprites), len(f_ref.storage.payload.sprites))
		testing.expect_value(t, len(f_mix.storage.payload.ranges), len(f_ref.storage.payload.ranges))
		testing.expect(t, f_mix.storage.payload.has_omitted, "mixed payload must flag omitted work")

		img_ref, _, e1, obs_ref, ok1 := render_observed(t, &r, &f_ref, target)
		img_mix, _, e2, obs_mix, ok2 := render_observed(t, &r, &f_mix, target)
		if !ok1 || !ok2 {return}
		testing.expect_value(t, e1, Error.None)
		testing.expect_value(t, e2, Error.None)
		expect_bgra_identical(t, img_mix, img_ref, fmt.tprintf("mixed vs ref with preview scale=%.0f", scale))
		expect_drawn(t, obs_ref, "visible-only with preview")
		expect_drawn(t, obs_mix, "interspersed misses with preview")
		expect_same_counts(t, obs_mix, obs_ref, fmt.tprintf("with preview scale=%.0f", scale))

		// Remove preview and verify underlying colors match reference without preview.
		in_ref.preview = nil
		in_mix.preview = nil
		testing.expect_value(t, frame_prepare(&f_ref, rig_painters(&r), in_ref), Error.None)
		testing.expect_value(t, frame_prepare(&f_mix, rig_painters(&r), in_mix), Error.None)
		img_ref2, _, e3, obs_ref2, ok3 := render_observed(t, &r, &f_ref, target)
		img_mix2, _, e4, obs_mix2, ok4 := render_observed(t, &r, &f_mix, target)
		if !ok3 || !ok4 {return}
		testing.expect_value(t, e3, Error.None)
		testing.expect_value(t, e4, Error.None)
		expect_bgra_identical(t, img_mix2, img_ref2, fmt.tprintf("mixed vs ref without preview scale=%.0f", scale))
		expect_drawn(t, obs_ref2, "visible-only without preview")
		expect_drawn(t, obs_mix2, "interspersed misses without preview")
		expect_same_counts(t, obs_mix2, obs_ref2, fmt.tprintf("without preview scale=%.0f", scale))
	}
}

@(test)
interleave_sprite_batch_capacity_boundaries_across_omitted_fills :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)

	// Test 126 (cap-1), 127 (cap), 128 (cap+1) visible sprites separated by offscreen
	// filled rects: all visible sprites coalesce into ONE .Sprites range and match the
	// un-intermixed reference pixel-for-pixel at 1x and 2x.
	counts := [3]int{126, 127, 128}
	for n in counts {
		ref_shapes := make([dynamic]d.Shape, 0, n)
		mix_shapes := make([dynamic]d.Shape, 0, n * 2)
		defer delete(ref_shapes)
		defer delete(mix_shapes)

		next_id: u64 = 1
		for k in 0 ..< n {
			x := f32(2 + (k % 16) * 6)
			y := f32(2 + (k / 16) * 8)
			s := d.Shape{id = next_id, kind = d.Text{origin = {x, y}, w = 30, h = 16, label = "a"}, stroke = WHITE, stroke_width = 1}
			next_id += 1
			append(&ref_shapes, s)
			append(&mix_shapes, s)
			append(&mix_shapes, d.Shape{id = next_id, kind = d.Rect{{-40, 0}, {-10, 20}}, stroke = RED, fill = {true, {1, 0, 0, 0.5}}, stroke_width = 1})
			next_id += 1
		}

		doc_ref, doc_mix: d.Canvas_Doc
		if !make_doc(t, &doc_ref, ref_shapes[:]) {return}
		defer d.canvas_destroy(&doc_ref)
		if !make_doc(t, &doc_mix, mix_shapes[:]) {return}
		defer d.canvas_destroy(&doc_mix)

		for scale in ([2]f64{1, 2}) {
			target := target_at(scale)
			f_ref, f_mix: Frame
			defer frame_destroy(&f_ref)
			defer frame_destroy(&f_mix)
			in_ref := Prepare_Input{doc = &doc_ref, camera = {0, 0, 1}, viewport = full_clip(), clip = full_clip(), target = target}
			in_mix := Prepare_Input{doc = &doc_mix, camera = {0, 0, 1}, viewport = full_clip(), clip = full_clip(), target = target}
			testing.expect_value(t, frame_prepare(&f_ref, rig_painters(&r), in_ref), Error.None)
			testing.expect_value(t, frame_prepare(&f_mix, rig_painters(&r), in_mix), Error.None)

			// Grid is 1 .Quads range + all n sprites coalesced into 1 .Sprites range = 2 ranges total!
			testing.expect_value(t, len(f_mix.storage.payload.ranges), 2)
			testing.expect_value(t, f_mix.storage.payload.ranges[1].kind, Range_Kind.Sprites)
			testing.expect_value(t, f_mix.storage.payload.ranges[1].count, n)
			testing.expect_value(t, len(f_mix.storage.payload.sprites), n)

			// A fresh event slice per observation, large enough for the longest prefix (134).
			ev_ref, ev_mix: [256]gt.Event
			img_ref, _, e1, obs_ref, ok1 := render_observed(t, &r, &f_ref, target, ev_ref[:])
			img_mix, _, e2, obs_mix, ok2 := render_observed(t, &r, &f_mix, target, ev_mix[:])
			if !ok1 || !ok2 {return}
			testing.expect_value(t, e1, Error.None)
			testing.expect_value(t, e2, Error.None)
			expect_bgra_identical(t, img_mix, img_ref, fmt.tprintf("sprite cap=%d scale=%.0f", n, scale))
			expect_sprite_events(t, ev_ref[:], obs_ref, n, fmt.tprintf("reference n=%d scale=%.0f", n, scale))
			expect_sprite_events(t, ev_mix[:], obs_mix, n, fmt.tprintf("interspersed n=%d scale=%.0f", n, scale))
			expect_same_counts(t, obs_mix, obs_ref, fmt.tprintf("sprite cap=%d scale=%.0f", n, scale))
		}
	}
}

// ---------------------------------------------------------------------------------------
// 4. Text edge cases & limits with omitted work preceding visible work.
// ---------------------------------------------------------------------------------------

@(test)
interleave_text_cull_preserves_limits_invalid_tails_and_special_lines :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	defer test_hooks = {}

	target := target_at(1)
	// Wide intersecting box with short text wholly to the left + blank lines + CRLF + embedded NUL:
	// ink misses clip => 0 uploaded sprites, has_omitted=true, still counts against max_sprites and max_bytes!
	{
		nul_bytes := [?]u8{'O', 0, 'f', '\r', '\n', '\r', '\n', 'X'}
		nul_label := string(nul_bytes[:])
		shapes := []d.Shape{
			{id = 1, kind = d.Text{origin = {-150, 10}, w = 200, h = 60, label = nul_label}, stroke = WHITE, stroke_width = 1},
		}
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, shapes) {return}
		defer d.canvas_destroy(&doc)

		f: Frame
		defer frame_destroy(&f)
		in_ := Prepare_Input{doc = &doc, camera = {0, 0, 1}, viewport = {20, 0, 80, 70}, clip = {20, 0, 80, 70}, target = target}
		// 2 nonempty lines ("O\0f" and "X"): exact max_sprites=2 succeeds, max_sprites=1 returns .Limit!
		test_hooks.max_sprites = 1
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.Limit)
		test_hooks.max_sprites = 2
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.None)
		testing.expect_value(t, len(f.storage.payload.sprites), 0)
		testing.expect_value(t, len(f.storage.payload.text_draws), 0)
		testing.expect(t, f.storage.payload.has_omitted, "omitted nonempty sprite must set has_omitted")
		test_hooks = {}
	}

	// Omitted rect fills preceding visible work must still count toward max_bytes!
	{
		// Place clip outside grid dots (or zoom/viewport so grid has 0 dots? Use clip with 1 dot or measure exact).
		// Use a tiny viewport [0.5, 0.5, 1, 1] with pan so grid has 0 dots: pan=0 -> grid dots at 0, 24, 48...
		// In [5, 5, 10, 10], grid dots at 0 and 24 miss [5, 15)! So 0 grid dots!
		off_rects := []d.Shape{
			{id = 1, kind = d.Rect{{-40, 5}, {-10, 15}}, stroke = {0, 0, 0, 0}, fill = {true, RED}, stroke_width = 1},
			{id = 2, kind = d.Rect{{-40, 5}, {-10, 15}}, stroke = {0, 0, 0, 0}, fill = {true, BLUE}, stroke_width = 1},
			{id = 3, kind = d.Rect{{6, 6}, {12, 12}}, stroke = {0, 0, 0, 0}, fill = {true, GREEN}, stroke_width = 1},
		}
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, off_rects) {return}
		defer d.canvas_destroy(&doc)

		f: Frame
		defer frame_destroy(&f)
		in_ := Prepare_Input{doc = &doc, camera = {0, 0, 1}, viewport = full_clip(), clip = {5, 5, 10, 10}, target = target}
		// 2 omitted quads + 1 visible quad = 3 * size_of(gpu.Quad) would-be bytes!
		need := u64(3 * size_of(gpu.Quad))
		test_hooks.max_bytes = need - 1
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.Limit)
		test_hooks.max_bytes = need
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.None)
		// Retained payload.bytes reflects ONLY the 1 surviving visible quad!
		testing.expect_value(t, f.storage.payload.bytes, u64(size_of(gpu.Quad)))
		testing.expect_value(t, len(f.storage.payload.quads), 1)
		testing.expect(t, f.storage.payload.has_omitted)
		test_hooks = {}
	}

	// Oversized invisible line (raster Too_Large) still returns .Limit even when ink misses clip.
	{
		big := make([]u8, 4096)
		defer delete(big)
		for idx in 0 ..< len(big) {big[idx] = 'W'}
		shapes := []d.Shape{
			{id = 1, kind = d.Text{origin = {-100, 10}, w = 150, h = 40, label = string(big)}, stroke = WHITE, stroke_width = 1},
		}
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, shapes) {return}
		defer d.canvas_destroy(&doc)
		f: Frame
		defer frame_destroy(&f)
		// Large zoom -> huge bitmap width > MAX_BITMAP_DIM -> .Limit
		in_ := Prepare_Input{doc = &doc, camera = {0, 0, 4}, viewport = {20, 0, 80, 70}, clip = {20, 0, 80, 70}, target = target}
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.Limit)
	}

	// Invalid hidden tail after omitted offscreen rect still returns .Bad_Input and preserves Ready frame.
	{
		good_doc: d.Canvas_Doc
		if !make_doc(t, &good_doc, []d.Shape{{id = 1, kind = d.Rect{{10, 10}, {40, 40}}, stroke = RED, fill = {true, BLUE}, stroke_width = 2}}) {return}
		defer d.canvas_destroy(&good_doc)

		f: Frame
		defer frame_destroy(&f)
		in_good := Prepare_Input{doc = &good_doc, camera = {0, 0, 1}, viewport = full_clip(), clip = full_clip(), target = target}
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_good), Error.None)
		img_before, _, e1, obs_before, ok1 := render_observed(t, &r, &f, target)
		if !ok1 {return}
		testing.expect_value(t, e1, Error.None)
		serial_before := f.storage.slot.serial

		bad_doc: d.Canvas_Doc
		if !make_doc(t, &bad_doc, []d.Shape{
			{id = 1, kind = d.Rect{{-80, 10}, {-20, 40}}, stroke = RED, fill = {true, BLUE}, stroke_width = 1},
			{id = 2, kind = d.Rect{{-90, 10}, {-50, 40}}, stroke = {2, 0, 0, 1}, stroke_width = 1}, // invalid color in hidden tail
		}) {return}
		defer d.canvas_destroy(&bad_doc)
		in_bad := Prepare_Input{doc = &bad_doc, camera = {0, 0, 1}, viewport = full_clip(), clip = full_clip(), target = target}
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_bad), Error.Bad_Input)
		testing.expect_value(t, f.storage.slot.phase, lc.Phase.Ready)
		testing.expect_value(t, f.storage.slot.serial, serial_before)

		img_after, _, e2, obs_after, ok2 := render_observed(t, &r, &f, target)
		if !ok2 {return}
		testing.expect_value(t, e2, Error.None)
		expect_drawn(t, obs_before, "before invalid tail")
		expect_drawn(t, obs_after, "after invalid tail")
		expect_same_counts(t, obs_after, obs_before, "invalid tail before/after")
		expect_bgra_identical(t, img_after, img_before, "prior frame preserved after bad hidden tail")
	}
}

// ---------------------------------------------------------------------------------------
// 5. Zero work vs omitted-only work: ticket issuance, serial exhaustion, full-scissor
//    handoff, re-encode immutability, destroy reset, zero encode allocs, OOM unwind.
// ---------------------------------------------------------------------------------------

@(test)
interleave_omitted_only_work_preserves_ticket_serial_and_lifecycle :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	defer test_hooks = {}

	target := target_at(1)
	// Viewport full_clip() with clip [5, 5, 10, 10] and pan=0 has ZERO grid dots (step=24)!
	clip_nogrid := gpu.Rect{5, 5, 10, 10}

	// Case 1: genuinely empty doc -> ticket == 0, phase stays .Ready.
	{
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, nil) {return}
		defer d.canvas_destroy(&doc)
		f: Frame
		defer frame_destroy(&f)
		in_ := Prepare_Input{doc = &doc, camera = {0, 0, 1}, viewport = full_clip(), clip = clip_nogrid, target = target}
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.None)
		testing.expect_value(t, len(f.storage.payload.ranges), 0)
		testing.expect(t, !f.storage.payload.has_omitted)
		_, sub, err, obs, ok := render_observed(t, &r, &f, target)
		if !ok {return}
		testing.expect_value(t, err, Error.None)
		expect_undrawn(t, obs, "empty frame")
		testing.expect_value(t, sub.serial, u64(0))
		testing.expect_value(t, f.storage.slot.phase, lc.Phase.Ready)
	}

	// Case 2: omitted-only offscreen filled rect (no grid dots, stroke culled) ->
	// len(ranges) == 0, has_omitted == true -> MUST issue a nonzero ticket, enter Held,
	// hit .Limit at serial exhaustion, stay immutable across re-encode, and clear on destroy!
	{
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, []d.Shape{
			{id = 1, kind = d.Rect{{-50, 5}, {-20, 15}}, stroke = RED, fill = {true, BLUE}, stroke_width = 1},
		}) {return}
		defer d.canvas_destroy(&doc)
		f: Frame
		defer frame_destroy(&f)
		in_ := Prepare_Input{doc = &doc, camera = {0, 0, 1}, viewport = full_clip(), clip = clip_nogrid, target = target}
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.None)
		testing.expect_value(t, len(f.storage.payload.ranges), 0)
		testing.expect_value(t, len(f.storage.payload.quads), 0)
		testing.expect(t, f.storage.payload.has_omitted, "omitted-only rect fill must set has_omitted")

		// Zero encode allocations check!
		fa := Fail_Alloc{inner = context.allocator, fail_at = 1}
		p, pok := pass_begin(t, &r, target)
		if !pok {return}
		sub: Submission
		e: Error
		{
			context.allocator = fail_allocator(&fa)
			sub, e = frame_encode(&f, p.enc, p.tex, target)
		}
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, fa.count, 0)
		testing.expect(t, sub.frame == &f && sub.serial == 1, "omitted-only work must issue ticket 1")
		testing.expect_value(t, f.storage.slot.phase, lc.Phase.Held)
		// Busy while Held
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.Busy)
		testing.expect_value(t, frame_destroy(&f), Error.Busy)
		pass_discard(&p)
		// Stale ticket rejected, matching ticket retires
		testing.expect_value(t, frame_done(Submission{frame = &f, serial = 999}), Error.Stale)
		testing.expect_value(t, frame_done(sub), Error.None)
		testing.expect_value(t, f.storage.slot.phase, lc.Phase.Ready)

		// Re-encode with serial exhaustion at max_serial = 1 -> MUST return .Limit!
		test_hooks.max_serial = 1
		p2, pok2 := pass_begin(t, &r, target)
		if !pok2 {return}
		sub2, e2 := frame_encode(&f, p2.enc, p2.tex, target)
		testing.expect_value(t, e2, Error.Limit)
		testing.expect_value(t, sub2.serial, u64(0))
		pass_discard(&p2)
		test_hooks.max_serial = 0

		// Re-encode succeeds with ticket 2 (has_omitted stayed immutable).
		_, sub3, e3, obs3, ok3 := render_observed(t, &r, &f, target)
		if !ok3 {return}
		testing.expect_value(t, e3, Error.None)
		expect_undrawn(t, obs3, "omitted-only re-encode")
		testing.expect_value(t, sub3.serial, u64(2))

		// Destroy clears has_omitted.
		testing.expect_value(t, frame_destroy(&f), Error.None)
		testing.expect(t, !f.storage.payload.has_omitted)
	}

	// Case 3: omitted-only off-ink wide-box text sprite (no grid dots) -> nonzero ticket!
	{
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, []d.Shape{
			{id = 1, kind = d.Text{origin = {-120, 5}, w = 130, h = 10, label = "Hi"}, stroke = WHITE, stroke_width = 1},
		}) {return}
		defer d.canvas_destroy(&doc)
		f: Frame
		defer frame_destroy(&f)
		in_ := Prepare_Input{doc = &doc, camera = {0, 0, 1}, viewport = full_clip(), clip = clip_nogrid, target = target}
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.None)
		testing.expect_value(t, len(f.storage.payload.ranges), 0)
		testing.expect_value(t, len(f.storage.payload.sprites), 0)
		testing.expect(t, f.storage.payload.has_omitted, "omitted-only sprite must set has_omitted")
		_, sub, e, obs, ok := render_observed(t, &r, &f, target)
		if !ok {return}
		testing.expect_value(t, e, Error.None)
		expect_undrawn(t, obs, "off-ink text only")
		testing.expect_value(t, sub.serial, u64(1))
	}
}

@(test)
interleave_oom_unwind_and_reverse_slot_completion :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)

	target := target_at(1)
	shapes := []d.Shape{
		{id = 1, kind = d.Rect{{-80, 10}, {-20, 40}}, stroke = RED, fill = {true, BLUE}, stroke_width = 1},
		{id = 2, kind = d.Text{origin = {-120, 10}, w = 150, h = 20, label = "Off"}, stroke = WHITE, stroke_width = 1},
		{id = 3, kind = d.Rect{{10, 10}, {50, 40}}, stroke = GREEN, fill = {true, {0.2, 0.4, 0.8, 0.5}}, stroke_width = 2},
		{id = 4, kind = d.Text{origin = {15, 18}, w = 40, h = 20, label = "On"}, stroke = WHITE, stroke_width = 1},
	}
	doc: d.Canvas_Doc
	if !make_doc(t, &doc, shapes) {return}
	defer d.canvas_destroy(&doc)
	in_ := Prepare_Input{doc = &doc, camera = {0, 0, 1}, viewport = full_clip(), clip = full_clip(), target = target}

	// Sweep allocation failure at every allocation point; live allocations must return to 0!
	for fail_at in 1 ..< 250 {
		fa := Fail_Alloc{inner = context.allocator, fail_at = fail_at}
		f: Frame
		e := frame_prepare(&f, rig_painters(&r), in_, fail_allocator(&fa))
		if e == .None {
			testing.expect_value(t, frame_destroy(&f), Error.None)
			testing.expect_value(t, fa.live, 0)
			break
		}
		testing.expect_value(t, e, Error.Allocation)
		testing.expect_value(t, fa.live, 0)
	}

	// Two slots completing in reverse order after source destruction.
	f1, f2: Frame
	defer frame_destroy(&f1)
	defer frame_destroy(&f2)
	{
		tmp_doc: d.Canvas_Doc
		if !make_doc(t, &tmp_doc, shapes) {return}
		defer d.canvas_destroy(&tmp_doc)
		in_tmp := Prepare_Input{doc = &tmp_doc, camera = {0, 0, 1}, viewport = full_clip(), clip = full_clip(), target = target}
		testing.expect_value(t, frame_prepare(&f1, rig_painters(&r), in_tmp), Error.None)
		testing.expect_value(t, frame_prepare(&f2, rig_painters(&r), in_tmp), Error.None)
	}
	p1, ok1 := pass_begin(t, &r, target)
	p2, ok2 := pass_begin(t, &r, target)
	if !ok1 || !ok2 {return}
	sub1, e1 := frame_encode(&f1, p1.enc, p1.tex, target)
	sub2, e2 := frame_encode(&f2, p2.enc, p2.tex, target)
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, e2, Error.None)
	img2, ok_f2 := pass_finish(t, &p2)
	img1, ok_f1 := pass_finish(t, &p1)
	if !ok_f1 || !ok_f2 {return}
	testing.expect_value(t, frame_done(sub2), Error.None)
	testing.expect_value(t, frame_done(sub1), Error.None)
	testing.expect(t, images_equal(img1, img2), "reverse-completed slots must match")
}

@(test)
interleave_omitted_only_scissor_handoff_text_bytes_and_late_error :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	defer test_hooks = {}

	target := target_at(1)
	clip_nogrid := gpu.Rect{5, 5, 10, 10}

	// 1. Omitted-only frame restores full scissor on encode even when caller had a narrow scissor.
	{
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, []d.Shape{
			{id = 1, kind = d.Rect{{-50, 5}, {-20, 15}}, stroke = RED, fill = {true, BLUE}, stroke_width = 1},
		}) {return}
		defer d.canvas_destroy(&doc)
		f: Frame
		defer frame_destroy(&f)
		in_ := Prepare_Input{doc = &doc, camera = {0, 0, 1}, viewport = full_clip(), clip = clip_nogrid, target = target}
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.None)
		testing.expect_value(t, len(f.storage.payload.ranges), 0)
		testing.expect(t, f.storage.payload.has_omitted)

		p, ok := pass_begin(t, &r, target)
		if !ok {return}
		// Host sets a narrow 4x4 scissor at top-left before calling frame_encode.
		testing.expect(t, gpu.set_clip(p.enc, target.pixels, gpu.Pixel_Box{left = 0, top = 0, right = 4, bottom = 4}), "narrow 4x4 clip")
		sub, err := frame_encode(&f, p.enc, p.tex, target)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, sub.serial == 1)
		// Emit a distant quad outside [0,4)x[0,4) without resetting scissor: must paint if full scissor was restored!
		q := [1]gpu.Quad{{bounds = {70, 45, 16, 16}, clip = full_clip(), rgba = GREEN}}
		gpu.emit_quads(&r.renderer, p.enc, target.logical, target.pixels, q[:], nil)
		img, fok := pass_finish(t, &p)
		if !fok {return}
		testing.expect_value(t, frame_done(sub), Error.None)
		testing.expectf(t, pixel(img, 78, 53) != clear_bytes(), "omitted-only encode must restore full scissor")
	}

	// 2. Omitted off-ink text sprite preceding a visible quad counts exact texel+struct bytes toward max_bytes.
	{
		shapes := []d.Shape{
			{id = 1, kind = d.Text{origin = {-120, 5}, w = 130, h = 10, label = "Hi"}, stroke = WHITE, stroke_width = 1},
			{id = 2, kind = d.Rect{{6, 6}, {12, 12}}, stroke = {0, 0, 0, 0}, fill = {true, GREEN}, stroke_width = 1},
		}
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, shapes) {return}
		defer d.canvas_destroy(&doc)

		// Compute exact omitted sprite cost via rasterize.
		scale, sok := text.scale_for_target(target.logical.x, target.logical.y, target.pixels.x, target.pixels.y)
		if !testing.expect(t, sok) {return}
		line: text.Line
		if !testing.expect_value(t, text.line_init(&line, "Hi", "", TEXT_SIZE), text.Error.None) {return}
		defer text.line_destroy(&line)
		bm: text.Bitmap
		if !testing.expect_value(t, text.rasterize(&bm, &line, WHITE, scale), text.Error.None) {return}
		defer text.bitmap_destroy(&bm)
		sprite_cost := u64(bm.width) * u64(bm.height) * 4 + size_of(text.Sprite) + size_of(text.Draw)
		need := sprite_cost + size_of(gpu.Quad)

		f: Frame
		defer frame_destroy(&f)
		in_ := Prepare_Input{doc = &doc, camera = {0, 0, 1}, viewport = full_clip(), clip = clip_nogrid, target = target}
		test_hooks.max_bytes = need - 1
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.Limit)
		test_hooks.max_bytes = need
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.None)
		testing.expect_value(t, f.storage.payload.bytes, u64(size_of(gpu.Quad)))
		testing.expect_value(t, len(f.storage.payload.sprites), 0)
		testing.expect(t, f.storage.payload.has_omitted)
		test_hooks = {}
	}

	// 3. Late emit error after surviving span with omitted fills returns live ticket, restores full scissor, and retires cleanly.
	{
		shapes := []d.Shape{
			{id = 1, kind = d.Rect{{-60, 10}, {-20, 40}}, stroke = RED, fill = {true, BLUE}, stroke_width = 1},
			{id = 2, kind = d.Rect{{10, 10}, {40, 40}}, stroke = RED, fill = {true, {0.2, 0.4, 0.8, 0.5}}, stroke_width = 2},
			{id = 3, kind = d.Text{origin = {15, 18}, w = 40, h = 20, label = "Hi"}, stroke = WHITE, stroke_width = 1},
		}
		doc: d.Canvas_Doc
		if !make_doc(t, &doc, shapes) {return}
		defer d.canvas_destroy(&doc)
		f: Frame
		defer frame_destroy(&f)
		in_ := Prepare_Input{doc = &doc, camera = {0, 0, 1}, viewport = full_clip(), clip = full_clip(), target = target}
		testing.expect_value(t, frame_prepare(&f, rig_painters(&r), in_), Error.None)
		testing.expect(t, f.storage.payload.has_omitted)
		testing.expect(t, len(f.storage.payload.ranges) >= 2)

		test_hooks.late_error = .Metal
		p, ok := pass_begin(t, &r, target)
		if !ok {return}
		sub, err := frame_encode(&f, p.enc, p.tex, target)
		testing.expect_value(t, err, Error.Metal)
		testing.expect(t, sub.frame == &f && sub.serial == 1)
		testing.expect_value(t, f.storage.slot.phase, lc.Phase.Held)
		testing.expect_value(t, frame_destroy(&f), Error.Busy)
		pass_discard(&p)
		test_hooks = {}
		testing.expect_value(t, frame_done(sub), Error.None)
		testing.expect_value(t, f.storage.slot.phase, lc.Phase.Ready)
	}
}
