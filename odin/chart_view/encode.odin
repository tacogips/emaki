#+build darwin
package chart_view

// Encoding of the staged frame into a borrowed, active render encoder, and retirement.
//
// The host clears once, stores, sets a full viewport, lends an active encoder and the
// attachment texture, and ends encoding on every path. The painter never commits, presents
// or releases borrowed objects. Spans are emitted in strict paint order and the full
// viewport and scissor are restored between emitters and on return. After a failed encode
// the frame is retired as aborted and the host must abandon the whole command buffer:
// a partial pass is never submitted.

import gm "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import gtext "../../vendor/gekko/text"
import MTL "vendor:darwin/Metal"
import NS "core:sys/darwin/Foundation"

// Checks the attachment against the staged target: same device, BGRA8Unorm, one sample,
// 2D, render-target usage, and exactly the staged pixel extent.
@(private = "file")
attachment_ok :: proc(p: ^Painter, tex: ^MTL.Texture) -> bool {
	if tex == nil || tex->device() != p.renderer.device {
		return false
	}
	if tex->pixelFormat() != gm.PIXEL_FORMAT || tex->sampleCount() != 1 || tex->textureType() != ._2D {
		return false
	}
	if .RenderTarget not_in tex->usage() {
		return false
	}
	return int(tex->width()) == p.frame.target.pixels.x && int(tex->height()) == p.frame.target.pixels.y
}

@(private = "file")
restore_state :: proc(enc: ^MTL.RenderCommandEncoder, w, h: int) {
	enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h), 0, 1})
	enc->setScissorRect(MTL.ScissorRect{x = 0, y = 0, width = NS.UInteger(w), height = NS.UInteger(h)})
}

@(private = "file")
emit_frame :: proc(p: ^Painter, enc: ^MTL.RenderCommandEncoder, attachment: ^MTL.Texture) -> Status {
	f := &p.frame
	w, h := f.target.pixels.x, f.target.pixels.y
	restore_state(enc, w, h)
	draws_before := p.stats.quad_draws + p.stats.path_draws + p.stats.text_draws
	defer p.stats.draw_runs += p.stats.quad_draws + p.stats.path_draws + p.stats.text_draws - draws_before
	for s in f.spans {
		switch s.kind {
		case .Quads:
			// Aligned run start inside the staged records, and inside the uploaded buffer.
			if f.buf == nil || s.count <= 0 || s.first < 0 || s.first % QUAD_ALIGN != 0 || s.first > len(f.inst) || s.count > len(f.inst) - s.first || (s.first + s.count) * size_of(gm.Quad_Constants) > f.buf_bytes {
				return .Metal_Failed
			}
			enc->setRenderPipelineState(p.renderer.pipeline)
			enc->setVertexBuffer(f.buf, NS.UInteger(s.first * size_of(gm.Quad_Constants)), 0)
			enc->drawPrimitives(.TriangleStrip, 0, 4, NS.UInteger(s.count))
			p.stats.quad_draws += 1
		case .Paths:
			if s.first < 0 || s.count <= 0 || s.first + s.count > len(f.pdraws) {
				return .Metal_Failed
			}
			stats: paths.Path_Stats
			if e := paths.emit_paths(&p.pp, enc, f.target, f.pdraws[s.first:s.first + s.count], &stats); e != .None {
				return .Path_Failed
			}
			p.stats.path_draws += stats.draws
		case .Text:
			if s.first < 0 || s.count <= 0 || s.first + s.count > len(f.tdraws) {
				return .Metal_Failed
			}
			stats: gtext.Sprite_Stats
			if e := gtext.emit_draws(&p.tp, enc, attachment, f.target.logical, f.tdraws[s.first:s.first + s.count], &stats); e != .None {
				return .Text_Failed
			}
			p.stats.text_draws += stats.draws
		}
		restore_state(enc, w, h)
	}
	return .Ok
}

// painter_encode emits the prepared frame into `enc`, an active encoder over `attachment`.
// `seq` is the submission number the host's attempt would have (window.Frame.sequence).
// On success the frame is frozen: its storage may be reused only after retirement. On a
// validation error before any setter the frame stays prepared (discard or retry); on an
// emission error it is retired as aborted.
painter_encode :: proc(p: ^Painter, tok: Token, enc: ^MTL.RenderCommandEncoder, attachment: ^MTL.Texture, seq: u32) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	if enc == nil || attachment == nil || seq < 1 {
		return .Bad_Argument
	}
	if r := life_verify(&p.life, tok, .Prepared); r != .Ok {
		return life_status(r)
	}
	NS.scoped_autoreleasepool()
	if !attachment_ok(p, attachment) || enc->device() != p.renderer.device {
		return .Metal_Failed
	}
	if st := emit_frame(p, enc, attachment); st != .Ok {
		life_encode_aborted(&p.life, tok)
		return st
	}
	if r := life_encoded(&p.life, tok, seq); r != .Ok {
		return life_status(r)
	}
	p.stats.encodes += 1
	return .Ok
}

// painter_encode_pass opens the pass described by `rpd` (clearing once and storing),
// encodes the frame and ends encoding on every path. The caller still owns the command
// buffer, the commit and any presentation or blit. Returns a status of the encode only.
painter_encode_pass :: proc(p: ^Painter, tok: Token, cmd: ^MTL.CommandBuffer, rpd: ^MTL.RenderPassDescriptor, clear_color: MTL.ClearColor, seq: u32) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	if cmd == nil || rpd == nil || seq < 1 {
		return .Bad_Argument
	}
	if r := life_verify(&p.life, tok, .Prepared); r != .Ok {
		return life_status(r)
	}
	NS.scoped_autoreleasepool()
	att := rpd->colorAttachments()->object(0)
	tex := att->texture()
	if !attachment_ok(p, tex) || cmd->device() != p.renderer.device {
		return .Metal_Failed
	}
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	att->setClearColor(clear_color)
	enc := cmd->renderCommandEncoderWithDescriptor(rpd)
	if enc == nil {
		return .Metal_Failed
	}
	st := painter_encode(p, tok, enc, tex, seq)
	enc->endEncoding()
	return st
}

// painter_discard releases an unencoded prepared frame (resize or replacement before use).
// The staged content stays valid for an identical later prepare.
painter_discard :: proc(p: ^Painter, tok: Token) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	return life_status(life_discard(&p.life, tok))
}

// painter_observe reconciles an encoded frame after the draw hook has unwound, outside any
// nested dispatch: `submitted` and `settled` are the window's committed count and
// gpu_snapshot.settled, `failed` whether any GPU error was recorded. With no intervening
// submission, submitted = seq - 1 proves the attempt was abandoned (retired, redraw
// needed); submitted = seq needs settled for successful retirement; any other count is a
// protocol error and faults the frame. Retirement is never inferred from a finished delta.
painter_observe :: proc(p: ^Painter, submitted: u32, settled: bool, failed: bool) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	return life_status(life_reconcile(&p.life, submitted, settled, failed))
}

// painter_complete retires the matching generation after terminal GPU evidence (an
// offscreen caller's waitUntilCompleted). ok is false for any error status.
painter_complete :: proc(p: ^Painter, tok: Token, ok: bool) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	return life_status(life_complete(&p.life, tok, ok))
}

// painter_timeout records an expired bounded wait: the frame faults and its storage stays
// reachable until the drained close.
painter_timeout :: proc(p: ^Painter) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	return life_status(life_timeout(&p.life))
}

// True when the frame can be prepared again (the lifetime record is idle).
painter_idle :: proc(p: ^Painter) -> bool {
	return p != nil && p.ready && life_reusable(&p.life)
}

// The redraw obligation left by a stage failure or an abandoned attempt.
painter_take_dirty :: proc(p: ^Painter) -> bool {
	d := p.life.dirty
	p.life.dirty = false
	return d
}
