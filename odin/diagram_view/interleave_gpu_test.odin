#+build darwin
#+test
package emaki_diagram_view

// Real offscreen Metal BGRA readback A/B parity tests comparing the scalar production
// `view_encode` (A) against the evaluated 127-sprite batched candidate (B) on identical
// prepared frames, targets, and clears under MTL_DEBUG_LAYER=1. Zero differing bytes allowed.

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import dg "../diagram"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

@(private = "file")
align256_bgra :: proc(v: int) -> int {
	return (v + 255) / 256 * 256
}

@(private = "file")
emit_sprite_span_batched_test :: proc(enc: ^MTL.RenderCommandEncoder, ops: []Sprite_Op) {
	consts: [127]text.Sprite_Constants = ---
	off := 0
	rem := len(ops)
	for rem > 0 {
		k := min(rem, 127)
		chunk := ops[off:off + k]
		for j in 0 ..< k {consts[j] = chunk[j].consts}
		nbytes := k * size_of(text.Sprite_Constants)
		enc->setVertexBytes(([^]byte)(&consts[0])[:nbytes], 0)
		for j in 0 ..< k {
			op := &chunk[j]
			enc->setFragmentTexture(op.rec.sprite.texture, 0)
			enc->setScissorRect(
				MTL.ScissorRect {
					x = NS.UInteger(op.scissor[0]),
					y = NS.UInteger(op.scissor[1]),
					width = NS.UInteger(op.scissor[2] - op.scissor[0]),
					height = NS.UInteger(op.scissor[3] - op.scissor[1]),
				},
			)
			enc->drawPrimitives(.TriangleStrip, NS.UInteger(4 * j), 4)
		}
		off += k
		rem -= k
	}
}

// Test-only batched candidate mirroring the evaluated 127-sprite batching design.
@(private = "file")
view_encode_batched_candidate :: proc(v: ^View, enc: ^MTL.RenderCommandEncoder, target: paths.Target) -> (sub: Submission, err: Error) {
	if !view_usable(v) {return {}, .Not_Ready}
	f := v.current
	if f == nil {return {}, .Not_Ready}
	if enc == nil {return {}, .Bad_Input}
	if f.target != target {return {}, .Stale}
	if enc->device() != v.renderer.device {return {}, .Metal}
	if e := validate_frame(v, f); e != .None {return {}, e}
	if len(f.spans) == 0 {return {}, .None}
	if perr := paths.validate_draws(v.path_painter, target, f.draws[:]); perr != .None {return {}, to_error_paths(perr)}

	w, h := target.pixels.x, target.pixels.y
	full := MTL.ScissorRect{x = 0, y = 0, width = NS.UInteger(w), height = NS.UInteger(h)}
	enc->setScissorRect(full)
	for sp in f.spans {
		switch sp.kind {
		case .Quads:
			metal.emit_quads(v.renderer, enc, target.logical, target.pixels, f.quads[sp.first:sp.first + sp.count], nil)
		case .Paths:
			if perr := paths.emit_paths(v.path_painter, enc, target, f.draws[sp.first:sp.first + sp.count]); perr != .None {
				enc->setScissorRect(full)
				return {}, to_error_paths(perr)
			}
		case .Sprites:
			enc->setRenderPipelineState(v.text_painter.pipeline)
			if sp.count == 1 {
				op := &f.sprites[sp.first]
				bytes := ([^]byte)(&op.consts)[:size_of(text.Sprite_Constants)]
				enc->setVertexBytes(bytes, 0)
				enc->setFragmentTexture(op.rec.sprite.texture, 0)
				enc->setScissorRect(
					MTL.ScissorRect {
						x = NS.UInteger(op.scissor[0]),
						y = NS.UInteger(op.scissor[1]),
						width = NS.UInteger(op.scissor[2] - op.scissor[0]),
						height = NS.UInteger(op.scissor[3] - op.scissor[1]),
					},
				)
				enc->drawPrimitives(.TriangleStrip, 0, 4)
			} else {
				#force_no_inline emit_sprite_span_batched_test(enc, f.sprites[sp.first:sp.first + sp.count])
			}
			enc->setScissorRect(full)
		}
	}
	enc->setScissorRect(full)
	f.in_flight += 1
	v.stats.encodes += 1
	return Submission{frame = f}, .None
}

@(private = "file")
BGRA_Readback :: struct {
	w, h, stride: int,
	bytes:        []byte, // raw BGRA with 256-byte row alignment, caller deletes
}

@(private = "file")
render_bgra_route :: proc(
	t: ^testing.T,
	r: ^Rig,
	target: paths.Target,
	use_batched: bool,
) -> (
	rb: BGRA_Readback,
	ok: bool,
) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	w, h := target.pixels.x, target.pixels.y
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(metal.PIXEL_FORMAT, NS.UInteger(w), NS.UInteger(h), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tex := r.renderer.device->newTextureWithDescriptor(td)
	if !testing.expect(t, tex != nil, "target texture") {return}
	defer tex->release()

	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	att := rpd->colorAttachments()->object(0)
	att->setTexture(tex)
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	att->setClearColor(MTL.ClearColor{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])})

	cmd := r.renderer.queue->commandBuffer()
	if !testing.expect(t, cmd != nil, "command buffer") {return}
	enc := cmd->renderCommandEncoderWithDescriptor(rpd)
	if !testing.expect(t, enc != nil, "encoder") {return}
	enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h), 0, 1})

	sub: Submission
	err: Error
	if use_batched {
		sub, err = view_encode_batched_candidate(&r.view, enc, target)
	} else {
		sub, err = view_encode(&r.view, enc, target)
	}
	enc->endEncoding()
	if !testing.expectf(t, err == .None, "encode route batched=%v failed: %v", use_batched, err) {return}

	stride := align256_bgra(4 * w)
	buf := r.renderer.device->newBufferWithLength(NS.UInteger(stride * h), MTL.ResourceOptions{})
	if !testing.expect(t, buf != nil, "readback buffer") {return}
	defer buf->release()
	blit := cmd->blitCommandEncoder()
	if !testing.expect(t, blit != nil, "blit encoder") {return}
	blit->copyFromTexture(
		tex, 0, 0, MTL.Origin{0, 0, 0}, MTL.Size{NS.UInteger(w), NS.UInteger(h), 1},
		buf, 0, NS.UInteger(stride), NS.UInteger(stride * h),
	)
	blit->endEncoding()
	cmd->commit()
	cmd->waitUntilCompleted()
	if !testing.expectf(t, cmd->status() == .Completed, "command status: %v", cmd->status()) {return}
	view_submission_done(&r.view, sub)

	out := make([]byte, stride * h)
	copy(out, ([^]byte)(buf->contents())[:stride * h])
	return BGRA_Readback{w = w, h = h, stride = stride, bytes = out}, true
}

@(private = "file")
compare_bgra_zero_diff :: proc(t: ^testing.T, a, b: BGRA_Readback, what: string) -> (non_clear_px: int, ok: bool) {
	if !testing.expect(t, a.w == b.w && a.h == b.h && a.stride == b.stride, "dimensions match") {return 0, false}
	clear_bgra := [4]byte{
		byte(math.round(f64(CLEAR[2]) * 255)),
		byte(math.round(f64(CLEAR[1]) * 255)),
		byte(math.round(f64(CLEAR[0]) * 255)),
		byte(math.round(f64(CLEAR[3]) * 255)),
	}
	mismatches := 0
	first_x, first_y := -1, -1
	first_a, first_b: [4]byte
	for y in 0 ..< a.h {
		row := y * a.stride
		for x in 0 ..< a.w {
			o := row + x * 4
			pa := [4]byte{a.bytes[o], a.bytes[o + 1], a.bytes[o + 2], a.bytes[o + 3]}
			pb := [4]byte{b.bytes[o], b.bytes[o + 1], b.bytes[o + 2], b.bytes[o + 3]}
			if pb != clear_bgra {non_clear_px += 1}
			if pa != pb {
				if mismatches == 0 {
					first_x, first_y = x, y
					first_a, first_b = pa, pb
				}
				for ch in 0 ..< 4 {
					if pa[ch] != pb[ch] {mismatches += 1}
				}
			}
		}
	}
	if mismatches > 0 {
		testing.expectf(
			t,
			false,
			"%s: %d BGRA bytes differ; first (%d,%d) scalar=%v batched=%v",
			what, mismatches, first_x, first_y, first_a, first_b,
		)
		return non_clear_px, false
	}
	return non_clear_px, true
}

// Helper to verify that sprites actually contributed visible pixels (comparing against a
// sprite-stripped copy of the same frame).
@(private = "file")
count_bgra_diff_pixels :: proc(a, b: BGRA_Readback) -> int {
	diff := 0
	for y in 0 ..< a.h {
		row := y * a.stride
		for x in 0 ..< a.w {
			o := row + x * 4
			if a.bytes[o] != b.bytes[o] || a.bytes[o + 1] != b.bytes[o + 1] ||
			   a.bytes[o + 2] != b.bytes[o + 2] || a.bytes[o + 3] != b.bytes[o + 3] {
				diff += 1
			}
		}
	}
	return diff
}

@(test)
interleave_gpu_bgra_parity_all_scales_and_edge_cases :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)

	// Build a multiline Unicode label that produces >255 visible lines in one dense element,
	// plus two overlapping translucent elements with singleton labels, plus crafted edge cases:
	// 1-pixel prepared scissor overrides, negative sprite origins, half-pixel baseline ties
	// on positive and negative sides, and a sentinel quad after a narrow sprite + invisible path.
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	samples := [6]string{
		"héllo wörld 日本語",
		"café au lait 42",
		"αβγδ Node A",
		"Edge 0 -> 1",
		"東京 / Zürich",
		"Σ⌈n/127⌉ ok",
	}
	for i in 0 ..< 260 {
		if i > 0 {strings.write_byte(&sb, '\n')}
		fmt.sbprintf(&sb, "%s #%03d", samples[i % len(samples)], i)
	}
	dense_text := strings.to_string(sb)

	// Scales: 1x, 2x, and fractional 1.37x with independently rounded dimensions.
	scales := [3]f64{1.0, 2.0, 1.37}
	for scale, si in scales {
		logical := [2]f64{360, 340}
		// Ensure unequal x/y ratios at 1.37: round(360*1.37)=493 (1.36944..), round(340*1.37)=466 (1.37058..).
		pixels := [2]int{int(math.round(logical.x * scale)), int(math.round(logical.y * scale))}
		if scale == 1.37 {
			testing.expect(t, f64(pixels.x) / logical.x != f64(pixels.y) / logical.y, "1.37 scale must expose unequal axis ratios")
		}

		els := [3]dg.Element {
			// Element 1: overlapping translucent red rect with singleton label.
			{id = "e1", shape = "rect", x = 12, y = 14, w = 130, h = 90, z = "1"},
			// Element 2: overlapping translucent blue rect with dense 260-line Unicode label (324pt > 260 * 1.2pt).
			{id = "e2", shape = "rect", x = 50, y = 8, w = 280, h = 324, z = "2"},
			// Element 3: partially offscreen (negative origin) with short label.
			{id = "e3", shape = "rect", x = -28, y = -18, w = 80, h = 50, z = "3"},
		}
		fills := [3]Style_Entry {
			{id = "e1", fields = Style_Fields{fill = "#ff2233", opacity = 0.55, font_size = 11.0}},
			{id = "e2", fields = Style_Fields{fill = "#2244ff", opacity = 0.45, font_size = 1.0}},
			{id = "e3", fields = Style_Fields{fill = "#22aa44", opacity = 0.50, font_size = 12.0}},
		}
		labels := [3]Label_Entry {
			{id = "e1", slot = "main", text = "Singleton α"},
			{id = "e2", slot = "main", text = dense_text},
			{id = "e3", slot = "main", text = "NegOrigin"},
		}
		doc := dg.Diagram_Doc{elements = els[:]}
		cat := fixture_catalog()
		side := Sidecar_Input{elements = fills[:], element_labels = labels[:]}
		in_ := Prepare_Input {
			doc            = &doc,
			catalog        = &cat,
			sidecar        = &side,
			scene_revision = u64(si + 1),
			camera         = dg.camera_make(0, 0, 10000),
			origin         = {0, 0},
			size           = logical,
			clip           = metal.Rect{0, 0, logical.x, logical.y},
			target         = paths.Target{logical = logical, pixels = pixels},
		}
		if !testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None) {return}
		f := rig.view.current
		if !testing.expect(t, f != nil) {return}

		// Confirm we got a dense span (>255 sprites) plus other spans.
		max_sprite_span := 0
		for sp in f.spans {
			if sp.kind == .Sprites && sp.count > max_sprite_span {max_sprite_span = sp.count}
		}
		testing.expectf(t, max_sprite_span >= 255, "scale %v: expected dense span >= 255, got %d", scale, max_sprite_span)

		// Inject edge-case prepared sprite ops into the dense span and tail:
		// 1) 1-pixel prepared scissor override across chunk boundaries (0, 127, 128, 254, 255).
		for idx in ([5]int{0, 127, 128, 254, 255}) {
			if idx < len(f.sprites) {
				sc := f.sprites[idx].scissor
				f.sprites[idx].scissor = {sc[0], sc[1], sc[0] + 1, sc[1] + 1}
			}
		}
		// 2) Half-pixel baseline tie sprites (positive and negative) + negative origin sprite
		// planned through `text.plan_draw` with the exact target scale.
		tscale, sok := text.scale_for_target(logical.x, logical.y, pixels.x, pixels.y)
		if !testing.expect(t, sok) {return}
		base_rec := f.sprites[0].rec
		// Choose negative half-pixel tie baselines that keep the bitmap overlapping [0, w) x [0, h)
		// while guaranteeing negative pixel origins (ox < 0 and oy < 0) at every tested scale.
		extra_baselines := [3][2]f64{
			{10.5 / tscale.x, 20.5 / tscale.y},     // positive half-pixel tie
			{-2.5 / tscale.x, -0.5 / tscale.y},     // negative half-pixel tie & negative origin
			{15.5 / tscale.x, 30.5 / tscale.y},     // positive tie with narrow 1px override
		}
		added_tail := 0
		saw_neg_ox := false
		saw_neg_oy := false
		for bl, bi in extra_baselines {
			pl, vis, perr := text.plan_draw(
				text.Draw{sprite = &base_rec.sprite, baseline = bl, clip = metal.Rect{0, 0, logical.x, logical.y}},
				logical.x, logical.y, pixels.x, pixels.y, tscale,
			)
			testing.expect_value(t, perr, text.Error.None)
			testing.expectf(t, vis, "scale=%.2f extra_baselines[%d] unexpectedly invisible (origin=%v size=%dx%d)", scale, bi, pl.origin, base_rec.sprite.width, base_rec.sprite.height)
			if vis {
				sp := &base_rec.sprite
				ox, oy := pl.origin.x, pl.origin.y
				if ox < 0 {saw_neg_ox = true}
				if oy < 0 {saw_neg_oy = true}
				sc := [4]int{pl.scissor.left, pl.scissor.top, pl.scissor.right, pl.scissor.bottom}
				if bi == 2 {
					sc = {sc[0], sc[1], sc[0] + 1, sc[1] + 1}
				}
				base_rec.refs += 1
				append(&f.sprites, Sprite_Op{
					rec = base_rec,
					consts = text.Sprite_Constants{
						rect   = {metal.ndc_x(ox, pixels.x), metal.ndc_y(oy, pixels.y), metal.ndc_x(ox + sp.width, pixels.x), metal.ndc_y(oy + sp.height, pixels.y)},
						origin = {i32(ox), i32(oy)},
						size   = {i32(sp.width), i32(sp.height)},
					},
					scissor = sc,
				})
				added_tail += 1
			}
		}
		testing.expect_value(t, added_tail, len(extra_baselines))
		testing.expectf(t, saw_neg_ox && saw_neg_oy, "scale=%.2f: expected negative sprite origin (ox<0=%v oy<0=%v)", scale, saw_neg_ox, saw_neg_oy)
		if added_tail > 0 {
			// Append narrow sprite span -> all-invisible path span -> sentinel quad span.
			s_first := len(f.sprites) - added_tail
			append(&f.spans, Span{.Sprites, s_first, added_tail})
			if len(f.draws) > 0 {
				inv_draw := f.draws[0]
				inv_draw.clip = metal.Rect{0, 0, 0, 0} // invisible path: issues zero setters
				d_first := len(f.draws)
				append(&f.draws, inv_draw)
				append(&f.spans, Span{.Paths, d_first, 1})
			}
			// Bright magenta sentinel quad in bottom-right corner outside any narrow sprite scissor.
			q_first := len(f.quads)
			append(&f.quads, metal.Quad{
				bounds = metal.Rect{logical.x - 30, logical.y - 24, 24, 18},
				clip   = metal.Rect{0, 0, logical.x, logical.y},
				rgba   = {1, 0, 1, 1},
			})
			append(&f.spans, Span{.Quads, q_first, 1})
		}

		if !testing.expect_value(t, validate_frame(&rig.view, f), Error.None) {return}

		rb_scalar, ok_s := render_bgra_route(t, &rig, in_.target, false)
		if !ok_s {return}
		defer delete(rb_scalar.bytes)
		rb_batched, ok_b := render_bgra_route(t, &rig, in_.target, true)
		if !ok_b {return}
		defer delete(rb_batched.bytes)

		what := fmt.tprintf("scale=%.2f (%dx%d)", scale, pixels.x, pixels.y)
		non_clear, eq := compare_bgra_zero_diff(t, rb_scalar, rb_batched, what)
		testing.expect(t, eq)
		testing.expectf(t, non_clear > 100, "%s: expected substantial non-clear coverage, got %d", what, non_clear)

		// Verify the sentinel quad painted full magenta (BGRA = 255, 0, 255, 255) at its center.
		sx := int(math.round((logical.x - 18) / logical.x * f64(pixels.x)))
		sy := int(math.round((logical.y - 15) / logical.y * f64(pixels.y)))
		so := sy * rb_batched.stride + sx * 4
		got_sentinel := [4]byte{rb_batched.bytes[so], rb_batched.bytes[so + 1], rb_batched.bytes[so + 2], rb_batched.bytes[so + 3]}
		testing.expectf(t, got_sentinel == ([4]byte{255, 0, 255, 255}), "%s: sentinel quad clipped or missing: got BGRA %v", what, got_sentinel)

		// Verify visible label coverage by comparing against a sprite-free encode of the same frame.
		saved_spans := make([]Span, len(f.spans))
		copy(saved_spans, f.spans[:])
		defer delete(saved_spans)
		saved_sprites := make([]Sprite_Op, len(f.sprites))
		copy(saved_sprites, f.sprites[:])
		defer delete(saved_sprites)
		clear(&f.spans)
		for sp in saved_spans {
			if sp.kind != .Sprites {append(&f.spans, sp)}
		}
		clear(&f.sprites)
		rb_nosprites, ok_ns := render_bgra_route(t, &rig, in_.target, true)
		// Restore sprites & spans so frame_destroy releases all records cleanly.
		clear(&f.spans)
		for sp in saved_spans {append(&f.spans, sp)}
		for op in saved_sprites {append(&f.sprites, op)}
		if !ok_ns {return}
		defer delete(rb_nosprites.bytes)
		sprite_px := count_bgra_diff_pixels(rb_batched, rb_nosprites)
		testing.expectf(t, sprite_px > 50, "%s: expected visible label pixels > 50, got %d", what, sprite_px)
		free_all(context.temp_allocator)
	}
}

@(test)
interleave_gpu_boundary_lengths_exact_bgra_parity :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)

	lengths := [?]int{1, 2, 126, 127, 128, 254, 255}
	scales := [2]f64{1.0, 2.0}
	rev := u64(100)

	for scale in scales {
		logical := [2]f64{320, 340}
		pixels := [2]int{int(logical.x * scale), int(logical.y * scale)}
		for n in lengths {
			rev += 1
			sb := strings.builder_make()
			for i in 0 ..< n {
				if i > 0 {strings.write_byte(&sb, '\n')}
				fmt.sbprintf(&sb, "L%03d", i)
			}
			txt := strings.to_string(sb)
			els := [1]dg.Element{{id = "b", shape = "rect", x = 8, y = 8, w = 300, h = 324, z = "1"}}
			fills := [1]Style_Entry{{id = "b", fields = Style_Fields{fill = "#eef2f8", opacity = 1.0, font_size = 1.0}}}
			labels := [1]Label_Entry{{id = "b", slot = "main", text = txt}}
			doc := dg.Diagram_Doc{elements = els[:]}
			cat := fixture_catalog()
			side := Sidecar_Input{elements = fills[:], element_labels = labels[:]}
			in_ := Prepare_Input {
				doc            = &doc,
				catalog        = &cat,
				sidecar        = &side,
				scene_revision = rev,
				camera         = dg.camera_make(0, 0, 10000),
				origin         = {0, 0},
				size           = logical,
				clip           = metal.Rect{0, 0, logical.x, logical.y},
				target         = paths.Target{logical = logical, pixels = pixels},
			}
			prep_err := view_prepare(&rig.view, &in_)
			strings.builder_destroy(&sb)
			if !testing.expect_value(t, prep_err, Error.None) {return}
			f := rig.view.current
			// Trim or confirm exact n sprites in the single sprite span.
			if !testing.expectf(t, len(f.sprites) >= n, "scale=%v n=%d: prepared only %d sprites", scale, n, len(f.sprites)) {return}
			for len(f.sprites) > n {
				last := pop(&f.sprites)
				rec_release(last.rec)
			}
			for &sp in f.spans {
				if sp.kind == .Sprites {sp.count = n}
			}
			if !testing.expect_value(t, validate_frame(&rig.view, f), Error.None) {return}

			rb_a, oka := render_bgra_route(t, &rig, in_.target, false)
			if !oka {return}
			defer delete(rb_a.bytes)
			rb_b, okb := render_bgra_route(t, &rig, in_.target, true)
			if !okb {return}
			defer delete(rb_b.bytes)

			what := fmt.tprintf("boundary scale=%.0fx n=%d", scale, n)
			non_clear, eq := compare_bgra_zero_diff(t, rb_a, rb_b, what)
			testing.expect(t, eq)
			testing.expect(t, non_clear > 0)
			free_all(context.temp_allocator)
		}
	}
}
