#+build darwin
package rich_paint

// encode_panel: replays one prepared panel on the parent's active full-target encoder.
//
// Contract with the parent:
//   * `enc` is an exclusively borrowed, active encoder over the frame's target, opened
//     with the render pass that begin_frame validated and with default raster state.
//   * Panels may be encoded in any order the parent chooses; unrelated drawing may
//     happen between panels. Each panel binds everything it needs on entry.
//   * On return the viewport and the scissor are the full target. The pipeline, vertex
//     bytes and fragment texture 0 are dirty: the next user must rebind them.
//   * Nothing here clears, ends, commits, submits or presents.
//   * Any encoding or callback failure poisons the frame. The parent must abort it.

import metal "../../vendor/gekko/metal"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

@(private = "file")
bind_full :: proc(enc: ^MTL.RenderCommandEncoder, pixels: [2]int) {
	enc->setViewport(MTL.Viewport{0, 0, f64(pixels.x), f64(pixels.y), 0, 1})
	enc->setScissorRect(MTL.ScissorRect{x = 0, y = 0, width = NS.UInteger(pixels.x), height = NS.UInteger(pixels.y)})
}

Sprite_Encode_Stats :: struct {
	draws, flushes, page_switches, scissor_sets: u64,
}

@(private = "file")
flush_atlas_batch :: proc(
	enc: ^MTL.RenderCommandEncoder,
	consts: []Atlas_Constants,
	scissors: [][4]u32,
	uniform_scissor: bool,
	texture: ^MTL.Texture,
	bound_tex: ^^MTL.Texture,
	bound_scissor: ^[4]u32,
	stats: ^Sprite_Encode_Stats,
) {
	n := len(consts)
	if n == 0 {
		return
	}
	enc->setVertexBytes(([^]byte)(raw_data(consts))[:n * size_of(Atlas_Constants)], 0)
	if bound_tex^ != texture {
		enc->setFragmentTexture(texture, 0)
		if bound_tex^ != nil {
			stats.page_switches += 1
		}
		bound_tex^ = texture
	}
	if uniform_scissor {
		sc := scissors[0]
		if sc != bound_scissor^ {
			enc->setScissorRect(MTL.ScissorRect{x = NS.UInteger(sc[0]), y = NS.UInteger(sc[1]), width = NS.UInteger(sc[2] - sc[0]), height = NS.UInteger(sc[3] - sc[1])})
			bound_scissor^ = sc
			stats.scissor_sets += 1
		}
		enc->drawPrimitives(.TriangleStrip, 0, 4, NS.UInteger(n))
	} else {
		i := 0
		for i < n {
			sc := scissors[i]
			run := 1
			for i + run < n && scissors[i + run] == sc {
				run += 1
			}
			if sc != bound_scissor^ {
				enc->setScissorRect(MTL.ScissorRect{x = NS.UInteger(sc[0]), y = NS.UInteger(sc[1]), width = NS.UInteger(sc[2] - sc[0]), height = NS.UInteger(sc[3] - sc[1])})
				bound_scissor^ = sc
				stats.scissor_sets += 1
			}
			if run == 1 {
				enc->drawPrimitives(.TriangleStrip, NS.UInteger(i * 4), 4)
			} else {
				enc->drawPrimitives(.TriangleStrip, 0, 4, NS.UInteger(run), NS.UInteger(i))
			}
			i += run
		}
	}
	stats.flushes += 1
	stats.draws += u64(n)
}

// emit_sprites replays one span of adjacent sprite draws in order. Draws are batched
// only while consecutive draws sample the same page; a page change flushes the batch and
// rebinds the texture, so A/B/A stays A, B, A and the order is never changed. Each run
// of equal scissors uses one instanced draw, or a single strip for one sprite.
// Runs share the same constant upload. The span's scissor is
// restored to the full target on exit. Makes no heap allocation.
@(private = "file")
emit_sprites :: proc(p: ^Painter, enc: ^MTL.RenderCommandEncoder, pixels: [2]int, draws: []Sprite_Draw, stats: ^Sprite_Encode_Stats) {
	if len(draws) == 0 {
		return
	}
	w, h := pixels.x, pixels.y
	enc->setRenderPipelineState(p.pipeline)
	full := [4]u32{0, 0, u32(w), u32(h)}
	bound_scissor := full
	bound_tex: ^MTL.Texture
	consts: [ATLAS_BATCH_CAP]Atlas_Constants = ---
	scissors: [ATLAS_BATCH_CAP][4]u32 = ---
	n := 0
	page := NO_PAGE
	uniform := true
	for d in draws {
		if n > 0 && (d.page != page || n == ATLAS_BATCH_CAP) {
			flush_atlas_batch(enc, consts[:n], scissors[:n], uniform, p.pages[page].texture, &bound_tex, &bound_scissor, stats)
			n = 0
		}
		page = d.page
		if n == 0 {
			uniform = true
		} else if d.scissor != scissors[0] {
			uniform = false
		}
		consts[n] = Atlas_Constants {
			rect   = {
				metal.ndc_x(int(d.origin.x), w),
				metal.ndc_y(int(d.origin.y), h),
				metal.ndc_x(int(d.origin.x + d.size.x), w),
				metal.ndc_y(int(d.origin.y + d.size.y), h),
			},
			origin = d.origin,
			size   = d.size,
			atlas  = d.atlas,
		}
		scissors[n] = d.scissor
		n += 1
	}
	flush_atlas_batch(enc, consts[:n], scissors[:n], uniform, p.pages[page].texture, &bound_tex, &bound_scissor, stats)
	if bound_scissor != full {
		enc->setScissorRect(MTL.ScissorRect{x = 0, y = 0, width = NS.UInteger(w), height = NS.UInteger(h)})
	}
}

encode_panel :: proc(p: ^Painter, panel: Panel_Handle, enc: ^MTL.RenderCommandEncoder) -> Error {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	if enc == nil {
		return .Bad_Input
	}
	if err := ledger_encode_check(&p.ledger, panel); err != .None {
		return err
	}
	fr := frame_rec(p, panel.frame.slot)
	rec := fr.panels[panel.index]
	spans := fr.spans[rec.span_first:rec.span_first + rec.span_count]
	NS.scoped_autoreleasepool()
	if enc->device() != p.renderer.device {
		return .Metal
	}
	// Preflight every sprite span before the first encoder call: a rejected draw must
	// not leave half a panel on the encoder. The pins taken by prepare_panel keep every
	// page texture alive and unmodified, so only identity has to be checked.
	for s in spans {
		if s.kind == .Sprite {
			checked := NO_PAGE
			for d in fr.draws[s.first:s.first + s.count] {
				if d.page == checked {
					continue
				}
				if int(d.page) >= len(p.pages) || p.pages[d.page].texture == nil || p.pages[d.page].texture->device() != p.renderer.device {
					return .Metal
				}
				checked = d.page
			}
		}
	}
	bind_full(enc, fr.pixels)
	failure := Error.None
	quad_stats: metal.Encode_Stats
	sprite_stats: Sprite_Encode_Stats
	media_calls: u64
	loop: for s in spans {
		switch s.kind {
		case .Quad:
			metal.emit_quads(p.renderer, enc, fr.logical, fr.pixels, fr.quads[s.first:s.first + s.count], &quad_stats)
		case .Sprite:
			emit_sprites(p, enc, fr.pixels, fr.draws[s.first:s.first + s.count], &sprite_stats)
		case .Media:
			for op in fr.medias[s.first:s.first + s.count] {
				box := op.clip_px
				enc->setScissorRect(
					MTL.ScissorRect {
						x = NS.UInteger(box.left),
						y = NS.UInteger(box.top),
						width = NS.UInteger(box.right - box.left),
						height = NS.UInteger(box.bottom - box.top),
					},
				)
				request := Media_Request {
					id      = op.id,
					slot    = op.slot,
					clip    = op.clip,
					clip_px = box,
					logical = fr.logical,
					pixels  = fr.pixels,
					scale   = fr.scale,
				}
				media_calls += 1
				ok := rec.provider.draw(rec.provider.user, enc, &request)
				// The callback may have switched pipelines and scissors: rebind the
				// full target before anything else is drawn.
				bind_full(enc, fr.pixels)
				if !ok {
					failure = .Callback
					break loop
				}
			}
		}
	}
	p.stats.quad_draws += quad_stats.draws
	p.stats.sprite_draws += sprite_stats.draws
	p.stats.batch_flushes += sprite_stats.flushes
	p.stats.page_switches += sprite_stats.page_switches
	p.stats.scissor_sets += sprite_stats.scissor_sets
	p.stats.media_calls += media_calls
	if failure != .None {
		ledger_encode_finish(&p.ledger, panel, true)
		return failure
	}
	bind_full(enc, fr.pixels)
	return ledger_encode_finish(&p.ledger, panel, false)
}
