#+build darwin
package rich_paint

// White-box Metal instancing and ownership regression tests (see optimization.md):
//   * Exact differential equivalence between batched instanced/mixed atlas draws and
//     unbatched single-sprite reference draws across batch boundaries (0, 1, 84, 85, 86,
//     170, 171, 200), overlapping premultiplied translucent colors over transparent and
//     partially opaque clears, negative origins, alternating scissors, uniform/mixed/uniform
//     batch sequences and A/B/A multi-page overdraw at 1x and 2x.
//   * Failing a second prepare_panel (OOM) after a good first panel preserves the first
//     panel's exact standalone image and leaves zero leaked allocations or pins.

import "base:runtime"
import "core:math"
import "core:testing"
import metal "../../vendor/gekko/metal"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

@(private = "file")
render_synthetic_custom :: proc(
	tt: ^testing.T,
	r: ^Rig,
	logical: [2]f64,
	scale: f64,
	clear: [4]f32,
	draws: []Sprite_Draw,
	pages: []u32,
	unbatched: bool,
) -> (
	img: Image,
	ok: bool,
) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	tr := make_target(tt, r, logical, scale) or_return
	defer tr.tex->release()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	att := rpd->colorAttachments()->object(0)
	att->setTexture(tr.tex)
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	clear_c := MTL.ClearColor{f64(clear[0]), f64(clear[1]), f64(clear[2]), f64(clear[3])}
	att->setClearColor(clear_c)

	cmd := r.renderer.queue->commandBuffer()
	if !testing.expect(tt, cmd != nil, "command buffer") {return}
	frame, berr := begin_frame(&r.painter, cmd, rpd, tr.tex, logical, true, clear_c)
	if !testing.expect_value(tt, berr, Error.None) {return}

	fr := &r.painter.frames[frame.slot]
	// For the unbatched reference, force each draw into its own 1-draw span so Metal
	// executes one setVertexBytes + one 1-instance strip draw per sprite in exact order.
	span_limit := 1 if unbatched else r.painter.limits.max_span
	for d in draws {
		append(&fr.draws, d)
		span_append(&fr.spans, 0, .Sprite, len(fr.draws) - 1, span_limit)
	}
	ph, perr := ledger_prepare(&r.painter.ledger, frame, pages)
	if !testing.expect_value(tt, perr, Error.None) {
		_ = abort(&r.painter, frame)
		return
	}
	append(&fr.panels, Panel_Rec{span_first = 0, span_count = len(fr.spans)})

	enc := cmd->renderCommandEncoderWithDescriptor(rpd)
	if !testing.expect(tt, enc != nil, "encoder") {
		_ = abort(&r.painter, frame)
		return
	}
	eerr := encode_panel(&r.painter, ph, enc)
	enc->endEncoding()
	if !testing.expect_value(tt, eerr, Error.None) {
		_ = abort(&r.painter, frame)
		return
	}
	token, serr := submit(&r.painter, frame)
	if !testing.expect_value(tt, serr, Error.None) {return}
	rb, rok := readback_encode(tt, r, cmd, tr)
	if !rok {return}
	defer rb.buffer->release()
	cmd->commit()
	cmd->waitUntilCompleted()
	status_ok := testing.expect_value(tt, cmd->status(), MTL.CommandBufferStatus.Completed)
	testing.expect_value(tt, complete(&r.painter, token), Error.None)
	if !status_ok {return}
	return readback_decode(rb), true
}

@(private = "file")
count_non_clear_rgba :: proc(img: Image, clear: [4]f32) -> int {
	cr := int(math.round(f64(clear[0]) * 255.0))
	cg := int(math.round(f64(clear[1]) * 255.0))
	cb := int(math.round(f64(clear[2]) * 255.0))
	ca := int(math.round(f64(clear[3]) * 255.0))
	n := 0
	for y in 0 ..< img.h {
		for x in 0 ..< img.w {
			p := pixel(img, x, y)
			if p[0] != cr || p[1] != cg || p[2] != cb || p[3] != ca {
				n += 1
			}
		}
	}
	return n
}

@(test)
instanced_atlas_batches_match_unbatched_reference_across_boundaries_and_clears :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	p := &rig.painter

	// Four distinct premultiplied BGRA regions on page 0 so overlapping blend order is observable.
	// Premultiplied values strictly obey c <= alpha.
	colors := [4][4]u8 {
		{18, 24, 110, 128}, // ~50% translucent red-ish
		{20, 140, 30, 160}, // ~63% translucent green-ish
		{170, 40, 22, 180}, // ~71% translucent blue-ish
		{35, 110, 150, 200}, // ~78% translucent amber-ish
	}
	regions: [4]Atlas_Region
	page0: u32
	for c, i in colors {
		pg, reg, ok := solid_region(tt, p, 14 + i * 2, 12 + i, c)
		if !ok {return}
		testing.expect_value(tt, pg, u32(0))
		page0 = pg
		regions[i] = reg
	}

	clears := [2][4]f32 {
		{0.0, 0.0, 0.0, 0.0}, // fully transparent clear
		{0.2, 0.4, 0.6, 0.5}, // partially opaque clear
	}
	counts := [?]int{0, 1, 84, 85, 86, 170, 171, 200}
	logical := [2]f64{220, 120}

	for scale in SCALES {
		pw := u32(int(math.round(logical.x * scale)))
		ph := u32(int(math.round(logical.y * scale)))
		full_sc := [4]u32{0, 0, pw, ph}
		sub_sc := [4]u32{12, 10, pw - 14, ph - 12}

		for clear in clears {
			for count in counts {
				draws := make([]Sprite_Draw, count, context.temp_allocator)
				for i in 0 ..< count {
					reg := regions[i % len(regions)]
					// Include negative origins on early items and overlapping clusters across 84/85/86 & 170/171.
					ox := i32(-6 + (i % 25) * 8)
					oy := i32(-4 + (i / 25) * 11 + (i % 3) * 2)
					draws[i] = Sprite_Draw {
						page    = page0,
						atlas   = {reg.x, reg.y},
						size    = {reg.w, reg.h},
						origin  = {ox, oy},
						scissor = sub_sc if (count == 85 || count == 171) else full_sc,
					}
				}

				before := painter_stats(p)
				batched, bok := render_synthetic_custom(tt, &rig, logical, scale, clear, draws, []u32{page0}, false)
				if !bok {return}
				after := painter_stats(p)

				// Independent boundary for the 48-byte records and 4096-byte limit.
				expected_flushes := u64((count + 84) / 85)
				testing.expect_value(tt, after.sprite_draws - before.sprite_draws, u64(count))
				testing.expect_value(tt, after.batch_flushes - before.batch_flushes, expected_flushes)
				testing.expect_value(tt, after.page_switches - before.page_switches, u64(0))
				want_sc := u64(1) if (count > 0 && (count == 85 || count == 171)) else u64(0)
				testing.expect_value(tt, after.scissor_sets - before.scissor_sets, want_sc)

				ref, rok := render_synthetic_custom(tt, &rig, logical, scale, clear, draws, []u32{page0}, true)
				if !rok {return}

				testing.expectf(
					tt,
					string(batched.px) == string(ref.px),
					"scale=%vx clear=%v count=%d: instanced pixels differ from unbatched reference",
					scale,
					clear,
					count,
				)
				ink := count_non_clear_rgba(batched, clear)
				if count > 0 {
					testing.expectf(tt, ink > 0, "scale=%vx count=%d: expected positive ink", scale, count)
				} else {
					testing.expect_value(tt, ink, 0)
				}
			}
		}
	}
}

@(test)
uniform_mixed_uniform_and_alternating_scissors_match_unbatched_reference :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	p := &rig.painter

	ra_pg, ra, aok := solid_region(tt, p, 24, 18, {20, 30, 180, 200})
	if !aok {return}
	rb_pg, rb, bok := solid_region(tt, p, 24, 18, {180, 40, 20, 170})
	if !bok {return}
	testing.expect_value(tt, ra_pg, u32(0))
	testing.expect_value(tt, rb_pg, u32(0))

	logical := [2]f64{200, 120}
	for scale in SCALES {
		pw := u32(int(math.round(logical.x * scale)))
		ph := u32(int(math.round(logical.y * scale)))
		sc_a := [4]u32{8, 8, pw - 8, ph - 8}
		sc_b := [4]u32{24, 16, pw - 24, ph - 16}

		// 200 draws:
		//   [0..85)   uniform batch with sc_a
		//   [85..170) mixed batch alternating sc_a and sc_b (overlapping draws!)
		//   [170..200) uniform batch with sc_b
		draws := make([]Sprite_Draw, 200, context.temp_allocator)
		for i in 0 ..< 200 {
			reg := ra if i % 2 == 0 else rb
			sc := sc_a
			if i >= 85 && i < 170 {
				sc = sc_a if i % 2 == 0 else sc_b
			} else if i >= 170 {
				sc = sc_b
			}
			draws[i] = Sprite_Draw {
				page    = 0,
				atlas   = {reg.x, reg.y},
				size    = {reg.w, reg.h},
				origin  = {i32(10 + (i % 20) * 7), i32(10 + (i / 20) * 8)},
				scissor = sc,
			}
		}

		before := painter_stats(p)
		batched, ok1 := render_synthetic_custom(tt, &rig, logical, scale, CLEAR, draws, []u32{0}, false)
		if !ok1 {return}
		after := painter_stats(p)
		// Batch splits remain strictly at 85 (3 flushes total); never split on scissor changes.
		testing.expect_value(tt, after.batch_flushes - before.batch_flushes, u64(3))
		testing.expect_value(tt, after.sprite_draws - before.sprite_draws, u64(200))

		ref, ok2 := render_synthetic_custom(tt, &rig, logical, scale, CLEAR, draws, []u32{0}, true)
		if !ok2 {return}
		testing.expectf(tt, string(batched.px) == string(ref.px), "scale=%vx: uniform/mixed/uniform differs from reference", scale)
		testing.expect(tt, count_non_clear_rgba(batched, CLEAR) > 100)

		// Also test contiguous multi-scissor runs inside one 85-record batch (exercising
		// baseInstance > 0 with instanceCount > 1: 20 sc_a + 30 sc_b + 1 sc_a + 34 sc_c).
		sc_c := [4]u32{16, 12, pw - 16, ph - 12}
		runs := make([]Sprite_Draw, 85, context.temp_allocator)
		for i in 0 ..< 85 {
			reg := ra if i % 2 == 0 else rb
			sc := sc_a
			if i >= 20 && i < 50 {
				sc = sc_b
			} else if i == 50 {
				sc = sc_a
			} else if i > 50 {
				sc = sc_c
			}
			runs[i] = Sprite_Draw {
				page    = 0,
				atlas   = {reg.x, reg.y},
				size    = {reg.w, reg.h},
				origin  = {i32(6 + (i % 19) * 8), i32(6 + (i / 19) * 14)},
				scissor = sc,
			}
		}
		before = painter_stats(p)
		batched_runs, ok3 := render_synthetic_custom(tt, &rig, logical, scale, {0.1, 0.2, 0.3, 0.5}, runs, []u32{0}, false)
		if !ok3 {return}
		after = painter_stats(p)
		testing.expect_value(tt, after.batch_flushes - before.batch_flushes, u64(1))
		testing.expect_value(tt, after.scissor_sets - before.scissor_sets, u64(4))
		ref_runs, ok4 := render_synthetic_custom(tt, &rig, logical, scale, {0.1, 0.2, 0.3, 0.5}, runs, []u32{0}, true)
		if !ok4 {return}
		testing.expectf(tt, string(batched_runs.px) == string(ref_runs.px), "scale=%vx: contiguous mixed runs differ from reference", scale)
	}
}

@(test)
instanced_aba_translucent_pages_preserve_exact_overdraw_order :: proc(tt: ^testing.T) {
	limits := DEFAULT_LIMITS
	limits.atlas_page_dim = 64
	limits.max_atlas_pages = 2
	rig: Rig
	if !rig_init(tt, &rig, limits) {return}
	defer rig_destroy(tt, &rig)
	p := &rig.painter

	// Fill page 0 with a translucent red region + filler, page 1 with a translucent blue region.
	pa, ra, aok := solid_region(tt, p, 64, 24, {10, 15, 160, 180})
	if !aok {return}
	_, _, fok := solid_region(tt, p, 64, 40, {0, 0, 0, 255})
	if !fok {return}
	pb, rb, bok := solid_region(tt, p, 64, 24, {170, 20, 10, 170})
	if !bok {return}
	testing.expect_value(tt, pa, u32(0))
	testing.expect_value(tt, pb, u32(1))

	logical := [2]f64{120, 80}
	for scale in SCALES {
		pw := u32(int(math.round(logical.x * scale)))
		ph := u32(int(math.round(logical.y * scale)))
		sc := [4]u32{0, 0, pw, ph}

		// 3 uniform batches: 4 draws on page 0, then 4 overlapping draws on page 1, then 4 on page 0.
		draws := make([]Sprite_Draw, 12, context.temp_allocator)
		for i in 0 ..< 4 {
			draws[i] = Sprite_Draw{pa, {ra.x, ra.y}, {ra.w, ra.h}, {i32(10 + i * 4), i32(10 + i * 2)}, sc}
		}
		for i in 0 ..< 4 {
			draws[4 + i] = Sprite_Draw{pb, {rb.x, rb.y}, {rb.w, rb.h}, {i32(14 + i * 4), i32(14 + i * 2)}, sc}
		}
		for i in 0 ..< 4 {
			draws[8 + i] = Sprite_Draw{pa, {ra.x, ra.y}, {ra.w, ra.h}, {i32(18 + i * 4), i32(18 + i * 2)}, sc}
		}

		before := painter_stats(p)
		batched, ok1 := render_synthetic_custom(tt, &rig, logical, scale, {0.2, 0.3, 0.4, 0.6}, draws, []u32{0, 1}, false)
		if !ok1 {return}
		after := painter_stats(p)
		testing.expect_value(tt, after.batch_flushes - before.batch_flushes, u64(3))
		testing.expect_value(tt, after.page_switches - before.page_switches, u64(2))

		ref, ok2 := render_synthetic_custom(tt, &rig, logical, scale, {0.2, 0.3, 0.4, 0.6}, draws, []u32{0, 1}, true)
		if !ok2 {return}
		testing.expectf(tt, string(batched.px) == string(ref.px), "scale=%vx: A/B/A instanced overdraw differs from reference", scale)
	}
}

@(test)
oom_on_second_prepare_panel_leaves_first_panel_matching_standalone_image :: proc(tt: ^testing.T) {
	lay1, lay2: Layout
	if !layout_init(tt, &lay1) {return}
	defer layout_destroy(&lay1)
	if !layout_init(tt, &lay2) {return}
	defer layout_destroy(&lay2)

	v1, b1 := layout_build(tt, &lay1, "First panel 日本語 12345", 0, 200, 50)
	if !b1 {return}
	v2, b2 := layout_build(tt, &lay2, "Second panel fails OOM 日本語 ABCDEFGHIJKLMNOPQRSTUVWXYZ", 0, 200, 50)
	if !b2 {return}
	logical := [2]f64{200, 100}

	for scale in SCALES {
		// Standalone reference image for panel 1 alone.
		ref_rig: Rig
		if !rig_init(tt, &ref_rig) {return}
		p1_ref := default_params(v1, logical)
		p1_ref.bounds = metal.Rect{0, 0, 200, 50}
		p1_ref.clip = p1_ref.bounds
		ref_img, rok := render(tt, &ref_rig, logical, scale, []Panel_Case{{v1, p1_ref}})
		if !rok {
			rig_destroy(tt, &ref_rig)
			return
		}
		ref_copy := make([]u8, len(ref_img.px))
		copy(ref_copy, ref_img.px)
		defer delete(ref_copy)
		rig_destroy(tt, &ref_rig)

		// Now fail allocation inside the second prepare_panel while panel 1 is already prepared.
		for k in ([?]int{1, 3, 7, 15}) {
			pool := NS.AutoreleasePool.alloc()->init()
			defer pool->drain()
			fa := Fail_Alloc{backing = context.allocator}
			rig: Rig
			if !rig_init(tt, &rig, DEFAULT_LIMITS, runtime.Allocator{fail_alloc_proc, &fa}) {return}

			of, ook := open_frame(tt, &rig, logical, scale)
			if !ook {
				rig_destroy(tt, &rig)
				return
			}
			p1 := default_params(v1, logical)
			p1.bounds = metal.Rect{0, 0, 200, 50}
			p1.clip = p1.bounds
			h1, err1 := prepare_panel(&rig.painter, of.frame, v1, &p1)
			testing.expect_value(tt, err1, Error.None)

			p2 := default_params(v2, logical)
			p2.origin = {0, 50}
			p2.bounds = metal.Rect{0, 50, 200, 50}
			p2.clip = p2.bounds
			fa.armed, fa.countdown = true, k
			_, err2 := prepare_panel(&rig.painter, of.frame, v2, &p2)
			fa.armed = false
			testing.expectf(tt, err2 == .Out_Of_Memory, "scale=%vx k=%d: expected OOM, got %v", scale, k, err2)
			testing.expect(tt, ledger_safe(&rig.painter.ledger))

			// Panel 1 must still encode, submit, complete and match its standalone image byte-for-byte.
			enc := of.cmd->renderCommandEncoderWithDescriptor(of.rpd)
			if testing.expect(tt, enc != nil) {
				testing.expect_value(tt, encode_panel(&rig.painter, h1, enc), Error.None)
				enc->endEncoding()
				tok, serr := submit(&rig.painter, of.frame)
				testing.expect_value(tt, serr, Error.None)
				rb, rbok := readback_encode(tt, &rig, of.cmd, of.tr)
				if rbok {
					of.cmd->commit()
					of.cmd->waitUntilCompleted()
					testing.expect_value(tt, of.cmd->status(), MTL.CommandBufferStatus.Completed)
					testing.expect_value(tt, complete(&rig.painter, tok), Error.None)
					got := readback_decode(rb)
					rb.buffer->release()
					testing.expectf(
						tt,
						string(got.px) == string(ref_copy),
						"scale=%vx k=%d: panel 1 differed from standalone image after panel 2 OOM",
						scale,
						k,
					)
				}
			}
			of.tr.tex->release()
			rig_destroy(tt, &rig)
		}
	}
}
