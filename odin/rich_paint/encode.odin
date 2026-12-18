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

import gpu "../../vendor/gekko/gpu"
import ga "../../vendor/gekko/atlas"

// Shared calculations for legacy replay and the planned scoped traversal.
// The frame owns all referenced data.
@(private)
panel_sprite_range :: proc(spans: []Span) -> (first, last: int) {
	first = -1
	for span in spans {
		if span.kind != .Sprite {continue}
		if first < 0 {first = span.first}
		last = span.first + span.count
	}
	return
}

@(private)
media_request :: proc(fr: ^Frame_Rec, op: Media_Op) -> Media_Request {
	return {
		id      = op.id,
		slot    = op.slot,
		clip    = op.clip,
		clip_px = op.clip_px,
		logical = fr.logical,
		pixels  = fr.pixels,
		scale   = fr.scale,
	}
}

encode_panel :: proc(p: ^Painter, panel: Panel_Handle, enc: ^gpu.Encoder) -> Error {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	if painter_excluded(p) {
		return .Busy
	}
	if enc == nil {
		return .Bad_Input
	}
	if err := ledger_encode_check(&p.ledger, panel); err != .None {
		return err
	}
	p.traversing = true
	defer p.traversing = false
	fr := frame_rec(p, panel.frame.slot)
	rec := fr.panels[panel.index]
	spans := fr.spans[rec.span_first:rec.span_first + rec.span_count]
	if !gpu.owns_encoder(p.renderer, enc) {
		return .Metal
	}
	// Panel draws are appended in paint order. Validate just this panel's
	// contiguous slice once before the first quad or media callback.
	first, last := panel_sprite_range(spans)
	prepared: ga.Prepared
	if first >= 0 {
		checked, err := ga.preflight(&p.pipeline, enc, fr.target, fr.pixels,
		                            p.textures[:len(p.pages)], fr.draws[first:last])
		if err != .None {
			return .Metal
		}
		prepared = checked
	}
	gpu.restore_full(enc, fr.pixels)
	failure := Error.None
	quad_stats: gpu.Encode_Stats
	sprite_stats: ga.Stats
	media_calls: u64
	loop: for s in spans {
		switch s.kind {
		case .Quad:
			gpu.emit_quads(p.renderer, enc, fr.logical, fr.pixels, fr.quads[s.first:s.first + s.count], &quad_stats)
		case .Sprite:
			if ga.emit_prepared(&prepared, s.first - first, s.count, &sprite_stats) != .None {
				failure = .Metal
				break loop
			}
		case .Media:
			for op in fr.medias[s.first:s.first + s.count] {
				box := op.clip_px
				if !gpu.set_clip(enc, fr.pixels, box) {
					failure = .Bad_Input
					break loop
				}
				request := media_request(fr, op)
				media_calls += 1
				draw := Media_Draw{request = request, renderer = p.renderer, target = fr.target}
				ok := rec.provider.draw(rec.provider.user, enc, &draw)
				// The callback may have switched pipelines and scissors: rebind the
				// full target before anything else is drawn.
				gpu.restore_full(enc, fr.pixels)
				if !ok {
					failure = .Callback
					break loop
				}
			}
		}
	}
	add_stats(p,quad_stats,sprite_stats,media_calls)
	if failure != .None {
		ledger_encode_finish(&p.ledger, panel, true)
		return failure
	}
	gpu.restore_full(enc, fr.pixels)
	return ledger_encode_finish(&p.ledger, panel, false)
}
