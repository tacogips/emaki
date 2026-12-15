#+build darwin
#+test
package emaki_diagram_view

// Round 2 regressions, one independent test per review finding (review.md R1). Each fails
// on the R1 source and passes on the fixed source. They use only the same harness as the
// other test files.

import "core:mem"
import "core:strings"
import "core:testing"
import dg "../diagram"
import metal "../../vendor/gekko/metal"

// ---------------------------------------------------------------------------------------
// 1. A narrow sprite scissor must never survive into the next span (real Metal readback).
// ---------------------------------------------------------------------------------------

@(test)
sprite_scissor_never_leaks_into_quads_after_sprites_or_invisible_paths :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	rev := u64(0)
	for scale in ([]f64{1.0, 2.0, 1.37}) {
		fx: Pixel_Fixture
		pixel_fixture(&fx, false, "Hi\nYo")
		rev += 1
		in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, scale, rev)
		if !testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None) {return}
		f := rig.view.current
		ns := len(f.sprites)
		if !testing.expectf(t, ns >= 2 && len(f.draws) >= 1, "need two sprites and a draw, got %d / %d", ns, len(f.draws)) {return}

		// Craft Sprites[0] -> Paths (all invisible: zero-size clip, so Gekko issues no
		// setter) -> Quads[0] -> Sprites[1:] -> Quads[1]. Any leaked scissor clips a quad.
		logical := in_.target.logical
		full := metal.Rect{0, 0, logical.x, logical.y}
		half := metal.Rect{0, 0, logical.x / 2, logical.y}
		clear(&f.quads)
		append(&f.quads, metal.Quad{bounds = full, clip = full, rgba = {1, 0, 0, 1}})
		append(&f.quads, metal.Quad{bounds = half, clip = half, rgba = {0, 1, 0, 1}})
		for &d in f.draws {
			d.clip = metal.Rect{}
		}
		// Keep sprite ink inside the final opaque green quad. Otherwise
		// the second line can paint valid text onto the red half.
		for &op in f.sprites {
			op.scissor = {0, 0, 8, 8}
		}
		clear(&f.spans)
		append(&f.spans, Span{.Sprites, 0, 1})
		append(&f.spans, Span{.Paths, 0, len(f.draws)})
		append(&f.spans, Span{.Quads, 0, 1})
		append(&f.spans, Span{.Sprites, 1, ns - 1})
		append(&f.spans, Span{.Quads, 1, 1})

		img, ok := render_published(t, &rig, in_.target)
		if !ok {return}
		mid := img.w / 2
		bad := 0
		for y in 0 ..< img.h {
			for x in 0 ..< img.w {
				i := 4 * (y * img.w + x)
				p := [3]u8{img.px[i], img.px[i + 1], img.px[i + 2]}
				if x < mid - 2 && p != ([3]u8{0, 255, 0}) {bad += 1}
				if x > mid + 2 && p != ([3]u8{255, 0, 0}) {bad += 1}
			}
		}
		testing.expectf(t, bad == 0, "scale %v: %d pixels were clipped by a stale scissor", scale, bad)
		free_all(context.temp_allocator)
	}
}

// ---------------------------------------------------------------------------------------
// 2. Sprite records belong to the view allocator, whatever context frees them.
// ---------------------------------------------------------------------------------------

@(test)
sprite_records_are_allocated_and_freed_with_the_view_allocator :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	view_destroy(&rig.view)

	va, ca, cb: mem.Tracking_Allocator
	mem.tracking_allocator_init(&va, context.allocator)
	mem.tracking_allocator_init(&ca, context.allocator)
	mem.tracking_allocator_init(&cb, context.allocator)
	defer {
		mem.tracking_allocator_destroy(&va)
		mem.tracking_allocator_destroy(&ca)
		mem.tracking_allocator_destroy(&cb)
	}
	if !testing.expect_value(t, view_init(&rig.view, &rig.renderer, &rig.pp, &rig.tp, mem.tracking_allocator(&va)), Error.None) {return}

	fx: Pixel_Fixture
	pixel_fixture(&fx, false, "Hi")
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 2, 1)
	{
		context.allocator = mem.tracking_allocator(&ca)
		testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	}
	live_in_view, live_in_ctx := false, false
	for _, e in va.allocation_map {
		if e.size == size_of(Sprite_Rec) {live_in_view = true}
	}
	for _, e in ca.allocation_map {
		if e.size == size_of(Sprite_Rec) {live_in_ctx = true}
	}
	testing.expect(t, live_in_view, "Sprite_Rec must come from View.allocator")
	testing.expect(t, !live_in_ctx, "Sprite_Rec must not come from context.allocator")
	{
		context.allocator = mem.tracking_allocator(&cb)
		view_destroy(&rig.view)
	}
	testing.expect_value(t, len(va.bad_free_array), 0)
	testing.expect_value(t, len(va.allocation_map), 0)
}

// ---------------------------------------------------------------------------------------
// 3. A hard line is wrapped before anything is rasterized, uploaded or cached.
// ---------------------------------------------------------------------------------------

@(test)
long_hard_lines_wrap_without_materializing_the_unwrapped_line :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// About 12000 points wide unwrapped: above text.MAX_BITMAP_DIM at 2x, tiny once wrapped
	// into the 40.9 point box.
	long, _ := strings.repeat("word ", 400, context.temp_allocator)
	rev := u64(0)
	for scale in ([]f64{1.0, 2.0}) {
		fx: Pixel_Fixture
		pixel_fixture(&fx, false, long)
		rev += 1
		in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, scale, rev)
		if !testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None) {return}
		testing.expect(t, len(rig.view.cache) >= 1)
		for k, r in rig.view.cache {
			// Every cached sprite is one wrapped visual line; none is the unwrapped paragraph.
			testing.expectf(t, r.metrics.advance <= 42.0, "scale %v: cached advance %v (%d key bytes)", scale, r.metrics.advance, len(k))
		}
		testing.expect(t, len(rig.view.current.sprites) >= 1)
		// Shaped once for wrapping plus the distinct pieces; never the paragraph twice.
		testing.expect(t, rig.view.stats.shaped_bytes < 4 * u64(len(long)))
		free_all(context.temp_allocator)
	}
}

// ---------------------------------------------------------------------------------------
// 4. Paint bounds cover offset connector labels and unrotated missing-shape labels.
// ---------------------------------------------------------------------------------------

@(test)
paint_index_covers_the_offset_connector_label_anchor :: proc(t: ^testing.T) {
	conns := [1]dg.Connector {
		{
			id = "c",
			z = "1",
			from = dg.Free_Endpoint{pt = {5000, 5000}},
			to = dg.Free_Endpoint{pt = {5100, 5000}},
			label_offset = [2]f64{-5000, -4970}, // midpoint (5050, 5000) -> label at (50, 30)
		},
	}
	doc := dg.Diagram_Doc {
		connectors = conns[:],
	}
	cat := fixture_catalog()
	labels := [1]Label_Entry{{id = "c", text = "Hi"}}
	side := Sidecar_Input {
		connector_labels = labels[:],
	}
	in_ := fixture_input(&doc, &cat, &side, 10000, 1, 1)

	s: Scene
	defer scene_destroy(&s)
	if !testing.expect_value(t, scene_build(&s, &in_, DEFAULT_LIMITS, context.allocator), Error.None) {return}
	hs, qe := scene_query(&s, dg.World_Rect{40, 20, 60, 40})
	testing.expect_value(t, qe, Error.None)
	testing.expect_value(t, len(hs), 1)

	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	// The shaft is far outside the canvas, the label inside: it must still be drawn.
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	testing.expect(t, len(rig.view.current.sprites) >= 1, "offset label was culled")
}

@(test)
paint_index_covers_the_unrotated_box_of_a_rotated_missing_shape :: proc(t: ^testing.T) {
	// 600 x 20 at 90 degrees: the rotated box is x 390..410, the label box x 100..700.
	els := [1]dg.Element{{id = "m", shape = "nope", x = 100, y = 22, w = 600, h = 20, rot = 90, z = "1"}}
	doc := dg.Diagram_Doc {
		elements = els[:],
	}
	cat := fixture_catalog()
	side := Sidecar_Input{}
	in_ := fixture_input(&doc, &cat, &side, 10000, 1, 1)
	s: Scene
	defer scene_destroy(&s)
	if !testing.expect_value(t, scene_build(&s, &in_, DEFAULT_LIMITS, context.allocator), Error.None) {return}
	hs, qe := scene_query(&s, dg.World_Rect{150, 30, 160, 34})
	testing.expect_value(t, qe, Error.None)
	testing.expect_value(t, len(hs), 1)
}

// ---------------------------------------------------------------------------------------
// 5. Budget, rollback and publication hygiene.
// ---------------------------------------------------------------------------------------

@(test)
checked_u64_helpers_match_the_proved_guards :: proc(t: ^testing.T) {
	m := max(u64)
	r, ok := checked_add(m - 1, 1)
	testing.expect(t, ok && r == m)
	_, ok = checked_add(m, 1)
	testing.expect(t, !ok)
	r, ok = checked_mul(1 << 32, 1 << 31)
	testing.expect(t, ok && r == 1 << 63)
	_, ok = checked_mul(1 << 32, 1 << 32)
	testing.expect(t, !ok)
	r, ok = checked_mul(m, 0)
	testing.expect(t, ok && r == 0)
}

@(test)
failed_candidates_restore_the_stamps_of_reused_sprites :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Pixel_Fixture
	pixel_fixture(&fx, false, "Hi")
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 2, 1)
	if !testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None) {return}
	stamps := make(map[string]u64, context.temp_allocator)
	for k, r in rig.view.cache {
		stamps[k] = r.used
	}
	hits := rig.view.stats.sprite_hits
	made := rig.view.stats.sprites_made
	// A pan reuses the sprite, then the candidate fails at the sprite limit.
	in_.camera = dg.camera_make(300, 200, 10000)
	rig.view.limits.sprites = 0
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.Limit)
	rig.view.limits.sprites = DEFAULT_LIMITS.sprites
	for k, r in rig.view.cache {
		testing.expect_value(t, r.used, stamps[k])
	}
	testing.expect_value(t, rig.view.stats.sprite_hits, hits)
	testing.expect_value(t, rig.view.stats.sprites_made, made)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
}

@(test)
raised_generation_limits_never_allocate_after_publication :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Pixel_Fixture
	pixel_fixture(&fx, false, "")
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 1, 1)
	rig.view.limits.generations = 12
	// Keep every generation "in flight" so each swap retires one.
	for i in 0 ..< 10 {
		in_.camera = dg.camera_make(i64(i) * 100, 0, 10000)
		if !testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None) {return}
		rig.view.current.in_flight += 1
		testing.expect(t, cap(rig.view.retired) >= rig.view.limits.generations + 1)
	}
	testing.expect_value(t, len(rig.view.retired), 9)
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None) // unchanged: reuse
	for f in rig.view.retired {
		f.in_flight = 0
	}
	rig.view.current.in_flight = 0
}

// ---------------------------------------------------------------------------------------
// 6. Acceptance matrix additions: path -> text -> path order and multi-line Unicode, read
//    back from Metal and compared with independently placed Gekko bitmaps.
// ---------------------------------------------------------------------------------------

@(test)
labels_interleave_with_later_translucent_paths_at_every_scale_and_zoom :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	rev := u64(0)
	for scale in SCALES {
		for zoom in ZOOMS {
			fx: Pixel_Fixture
			pixel_fixture(&fx, false, "Hi")
			fx.labels[0].id = "a" // z 1: the translucent z 2 element paints over its glyphs
			rev += 1
			in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, zoom, scale, rev)
			img, ok := render_input(t, &rig, &in_)
			if !ok {return}
			f := rig.view.current
			paths_before, sprites_seen, paths_after := false, false, false
			for sp in f.spans {
				switch sp.kind {
				case .Paths:
					if sprites_seen {paths_after = true} else {paths_before = true}
				case .Sprites:
					sprites_seen = true
				case .Quads:
				}
			}
			testing.expectf(t, paths_before && sprites_seen && paths_after, "scale %v zoom %v: spans do not interleave", scale, zoom)
			o := oracle_init(img.w, img.h)
			paint_oracle(&o, &fx, &in_)
			if !compare_image(t, img, o, 3, "path-text-path") {
				testing.expectf(t, false, "scale %v zoom %v", scale, zoom)
				return
			}
			free_all(context.temp_allocator)
		}
	}
}

@(test)
multiline_unicode_labels_match_independent_placement :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	rev := u64(0)
	for scale in SCALES {
		for zoom in ZOOMS {
			fx: Pixel_Fixture
			pixel_fixture(&fx, false, "日本\ncafé")
			rev += 1
			in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, zoom, scale, rev)
			img, ok := render_input(t, &rig, &in_)
			if !ok {return}
			testing.expect(t, len(rig.view.current.sprites) >= 1)
			// Oracle: fills without labels, then each hard line placed on its own.
			bare: Pixel_Fixture
			pixel_fixture(&bare, false, "")
			o := oracle_init(img.w, img.h)
			paint_oracle(&o, &bare, &in_)
			z := dg.camera_zoom_f64(in_.camera)
			pan := [2]f64{f64(in_.camera.pan_x) / 100.0, f64(in_.camera.pan_y) / 100.0}
			el := fx.els[1] // "b"
			pa := [2]f64{in_.origin.x + (el.x - pan.x) * z, in_.origin.y + (el.y - pan.y) * z}
			pb := [2]f64{in_.origin.x + (el.x + el.w - pan.x) * z, in_.origin.y + (el.y + el.h - pan.y) * z}
			oracle_label(&o, &in_, pa, pb, "日本", 14 * z, 0, 2)
			oracle_label(&o, &in_, pa, pb, "café", 14 * z, 1, 2)
			if !compare_image(t, img, o, 3, "multiline unicode") {
				testing.expectf(t, false, "scale %v zoom %v", scale, zoom)
				return
			}
			free_all(context.temp_allocator)
		}
	}
}
