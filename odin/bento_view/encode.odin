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

import shapes "../../vendor/gekko/shapes"
import gm "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import bi "interaction"
import NS "core:sys/darwin/Foundation"

@(private = "file")
emit_frame :: proc(p: ^Painter, enc: ^gm.Encoder, attachment: ^gm.Target) -> Status {
	f := &p.frame
	gm.restore_full(enc, f.target.pixels)
	for s in f.spans {
		switch s.kind {
		case .Inst:
			if !shapes.emit(&p.shapes, enc, f.target.pixels, s.first, s.count) {
				return .Metal_Failed
			}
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
		gm.restore_full(enc, f.target.pixels)
	}
	return .Ok
}

// painter_encode emits the prepared frame into `enc`, an active encoder over `attachment`.
// `seq` is the submission number the host's attempt would have (window.Frame.sequence).
// On success the frame is frozen: its storage may be reused only after retirement. On a
// validation error before any setter the frame stays prepared (discard or retry); on an
// emission error it is retired as aborted.
painter_encode :: proc(p: ^Painter, tok: bi.Token, enc: ^gm.Encoder, attachment: ^gm.Target, seq: u32) -> Status {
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
	if size, ok := gm.encoder_extent(p.renderer, enc, attachment); !ok || size != p.frame.target.pixels {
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
painter_encode_pass :: proc(p: ^Painter, tok: bi.Token, cmd: ^gm.Command, rpd: ^gm.Pass, clear_color: gm.Clear_Color, seq: u32) -> Status {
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
	tex := gm.color_target(rpd)
	enc := gm.begin_clear(p.renderer, cmd, rpd, p.frame.target.pixels, clear_color)
	if enc == nil {
		return .Metal_Failed
	}
	st := painter_encode(p, tok, enc, tex, seq)
	gm.end_overlay(enc)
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
