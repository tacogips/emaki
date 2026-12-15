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

import qs "../../vendor/gekko/quad_store"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import gtext "../../vendor/gekko/text"

@(private = "file")
emit_frame :: proc(p: ^Painter, enc: ^gm.Encoder, attachment: ^gm.Target) -> Status {
	f := &p.frame
	gm.restore_full(enc, f.target.pixels)
	draws_before := p.stats.quad_draws + p.stats.path_draws + p.stats.text_draws
	defer p.stats.draw_runs += p.stats.quad_draws + p.stats.path_draws + p.stats.text_draws - draws_before
	for s in f.spans {
		switch s.kind {
		case .Quads:
			if qs.encode(&f.store, enc, s.first, s.count) != .None {
				return .GPU_Failed
			}
			p.stats.quad_draws += 1
		case .Paths:
			if s.first < 0 || s.count <= 0 || s.first + s.count > len(f.pdraws) {
				return .GPU_Failed
			}
			stats: paths.Path_Stats
			if e := paths.emit_paths(&p.pp, enc, f.target, f.pdraws[s.first:s.first + s.count], &stats); e != .None {
				return .Path_Failed
			}
			p.stats.path_draws += stats.draws
		case .Text:
			if s.first < 0 || s.count <= 0 || s.first + s.count > len(f.tdraws) {
				return .GPU_Failed
			}
			stats: gtext.Sprite_Stats
			if e := gtext.emit_draws(&p.tp, enc, attachment, f.target.logical, f.tdraws[s.first:s.first + s.count], &stats); e != .None {
				return .Text_Failed
			}
			p.stats.text_draws += stats.draws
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
painter_encode :: proc(p: ^Painter, tok: Token, enc: ^gm.Encoder, attachment: ^gm.Target, seq: u32) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	if enc == nil || attachment == nil || seq < 1 {
		return .Bad_Argument
	}
	if r := life_verify(&p.life, tok, .Prepared); r != .Ok {
		return life_status(r)
	}
	pixels, ok := gm.encoder_extent(p.renderer, enc, attachment)
	if !ok || pixels != p.frame.target.pixels {
		return .GPU_Failed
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
painter_encode_pass :: proc(p: ^Painter, tok: Token, cmd: ^gm.Command, rpd: ^gm.Pass, clear_color: gm.Clear_Color, seq: u32) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	if cmd == nil || rpd == nil || seq < 1 {
		return .Bad_Argument
	}
	if r := life_verify(&p.life, tok, .Prepared); r != .Ok {
		return life_status(r)
	}
	tex := gm.color_target(rpd)
	enc := gm.begin_clear(p.renderer, cmd, rpd, p.frame.target.pixels, clear_color)
	if enc == nil {
		return .GPU_Failed
	}
	defer gm.end_overlay(enc)
	return painter_encode(p, tok, enc, tex, seq)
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
