#+build darwin
package bento_view

// Encoding of the staged frame into a borrowed, active render encoder, and retirement.
//
// The host clears once, stores, sets a full viewport, lends an active encoder and the
// attachment texture, and ends encoding on every path. The painter never commits, presents
// or releases borrowed objects. Spans are emitted in strict paint order, the full viewport
// and scissor are restored between emitters and on return. After a failed encode the frame
// is retired as aborted and the host must abandon the whole command buffer: a partial pass
// is never submitted. The instance buffer is bound once per run; the run's first record is
// selected by a 16-byte constant, so no per-run buffer or heap allocation exists.

import gm "../../vendor/gekko/metal"
import gtext "../../vendor/gekko/text"
import bi "interaction"
import MTL "vendor:darwin/Metal"
import NS "core:sys/darwin/Foundation"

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
	for s in f.spans {
		switch s.kind {
		case .Inst:
			if f.buf == nil || s.count <= 0 || s.first < 0 || s.first > len(f.inst) || s.count > len(f.inst) - s.first || (s.first + s.count) * size_of(Inst) > f.buf_bytes || s.first > int(max(u32)) {
				return .Metal_Failed
			}
			consts := Frame_Constants {
				size = {f32(w), f32(h)},
				base = u32(s.first),
			}
			enc->setRenderPipelineState(p.pipeline)
			enc->setVertexBuffer(f.buf, 0, 0)
			enc->setVertexBytes(&consts, size_of(Frame_Constants), 1)
			enc->drawPrimitives(.TriangleStrip, 0, 4, NS.UInteger(s.count))
			p.stats.inst_draws += 1
			p.stats.draws += 1
		case .Text:
			if s.first < 0 || s.count <= 0 || s.first + s.count > len(f.tdraws) {
				return .Metal_Failed
			}
			stats: gtext.Sprite_Stats
			if e := gtext.emit_draws(&p.tp, enc, attachment, f.target.logical, f.tdraws[s.first:s.first + s.count], &stats); e != .None {
				return .Text_Failed
			}
			p.stats.text_draws += stats.draws
			p.stats.draws += stats.draws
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
painter_encode :: proc(p: ^Painter, tok: bi.Token, enc: ^MTL.RenderCommandEncoder, attachment: ^MTL.Texture, seq: u32) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	if enc == nil || attachment == nil || seq < 1 {
		return .Bad_Argument
	}
	if r := bi.life_verify(&p.life, tok, .Prepared); r != .Ok {
		return life_status(r)
	}
	NS.scoped_autoreleasepool()
	if !attachment_ok(p, attachment) || enc->device() != p.renderer.device {
		return .Metal_Failed
	}
	if st := emit_frame(p, enc, attachment); st != .Ok {
		bi.life_encode_aborted(&p.life, tok)
		return st
	}
	if r := bi.life_encoded(&p.life, tok, seq); r != .Ok {
		return life_status(r)
	}
	p.stats.encodes += 1
	return .Ok
}

// painter_encode_pass opens the pass described by `rpd` (clearing once and storing),
// encodes the frame and ends encoding on every path. The caller still owns the command
// buffer, the commit and any presentation or blit.
painter_encode_pass :: proc(p: ^Painter, tok: bi.Token, cmd: ^MTL.CommandBuffer, rpd: ^MTL.RenderPassDescriptor, clear_color: MTL.ClearColor, seq: u32) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	if cmd == nil || rpd == nil || seq < 1 {
		return .Bad_Argument
	}
	if r := bi.life_verify(&p.life, tok, .Prepared); r != .Ok {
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

// painter_discard releases an unencoded prepared frame. The staged content stays valid for
// an identical later prepare.
painter_discard :: proc(p: ^Painter, tok: bi.Token) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	return life_status(bi.life_discard(&p.life, tok))
}

// painter_observe reconciles an encoded frame after the draw hook has unwound: `submitted`
// and `settled` are the window's committed count and settled flag, `failed` whether any GPU
// error was recorded. Retirement is never inferred from a finished delta.
painter_observe :: proc(p: ^Painter, submitted: u32, settled: bool, failed: bool) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	return life_status(bi.life_reconcile(&p.life, submitted, settled, failed))
}

// painter_complete retires the matching generation after terminal GPU evidence (an
// offscreen caller's waitUntilCompleted). ok is false for any error status.
painter_complete :: proc(p: ^Painter, tok: bi.Token, ok: bool) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	return life_status(bi.life_complete(&p.life, tok, ok))
}

// painter_timeout records an expired bounded wait: the frame faults and its storage stays
// reachable until the drained close.
painter_timeout :: proc(p: ^Painter) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	return life_status(bi.life_timeout(&p.life))
}
