#+build darwin
package main

// Demand-driven drawing and the GPU completion slot protocol.
//
// host_draw runs inside Gekko's frame cycle: it prepares the Metal view when needed,
// encodes the committed scene into the shared command buffer, adds a marked-text underline
// overlay pass, and registers one completion slot for the frame. A slot has an atomic
// state written once by the completion block (the only cross-thread write); everything
// else is main-thread only. Slots are drained before each draw, on the service timer and at
// close, so metalview.frame_complete runs exactly once per token. A frame the window did
// not commit (its submission number was never reached) is abandoned and reported failed.

import "base:intrinsics"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import "../editor"
import hop "../hop"
import "../metalview"
import vs "../vim_status"
import gm "../../vendor/gekko/gpu"
import ime "../../vendor/gekko/ime"
import window "../../vendor/gekko/window"

UNDERLINE_RGBA :: [4]f32{0.86, 0.90, 1.0, 1.0}
UNDERLINE_THICKNESS :: f32(1.5)
MAX_OVERLAY_QUADS :: 8

slot_complete :: proc "c" (user: rawptr, cmd: ^gm.Command) {
	context = runtime.default_context()
	s := (^Frame_Slot)(user)
	ok := gm.completed(cmd)
	intrinsics.atomic_store_explicit(&s.state, SLOT_OK if ok else SLOT_ERR, .Release)
}

record_completed :: proc(h: ^Host, meta: Frame_Meta, ok: bool) {
	h.completed[h.completed_n % COMPLETED_RING] = Completed{meta, ok}
	h.completed_n += 1
}

release_slot :: proc(h: ^Host, s: ^Frame_Slot) {
	if s.block != nil {
		s.block->release()
		s.block = nil
	}
	s.has_status = false
	s.status_ticket = {}
	s.tok = {}
	s.meta = {}
	intrinsics.atomic_store_explicit(&s.state, SLOT_FREE, .Release)
}

// The single completion path of a token: the Hop controller balances its outstanding count
// and forwards to metalview. Every token the host owns is reported exactly once.
token_complete :: proc(h: ^Host, tok: metalview.Frame_Token, ok: bool) {
	if .Hop in h.up {
		hop.controller_frame_complete(&h.hop, tok, ok)
	} else {
		metalview.frame_complete(&h.view, tok, ok)
	}
}

finish_slot :: proc(h: ^Host, s: ^Frame_Slot, ok: bool) {
	token_complete(h, s.tok, ok)
	if s.has_status && vs.retire(&h.vim_bar, s.status_ticket) != .None {
		diag(h, "status retirement failed"); h.failed = true; h.leaked = true
	}
	if h.pending_frames > 0 {
		h.pending_frames -= 1
	}
	if ok {
		h.frames_ok += 1
	} else {
		h.frame_errors += 1
	}
	record_completed(h, s.meta, ok)
	release_slot(h, s)
	if !ok {
		diag(h, "a GPU frame failed")
		h.failed = true
		if h.win != nil {
			window.request_close(h.win)
		}
	}
}

// Moves every finished slot to its terminal accounting. `in_draw_seq` is the submission
// number of the frame about to be drawn (0 outside a draw): an unfinished slot at or
// beyond it was never committed.
drain_slots :: proc(h: ^Host, in_draw_seq: u32 = 0) {
	if .View not_in h.up {
		return
	}
	snap: window.Gpu_Snapshot
	have_snap := false
	for i in 0 ..< MAX_SLOTS {
		s := &h.slots[i]
		st := intrinsics.atomic_load_explicit(&s.state, .Acquire)
		switch st {
		case SLOT_OK:
			finish_slot(h, s, true)
		case SLOT_ERR:
			finish_slot(h, s, false)
		case SLOT_ENCODED:
			abandoned := false
			if in_draw_seq != 0 && s.meta.seq >= in_draw_seq {
				abandoned = true
			} else if in_draw_seq == 0 && h.win != nil {
				if !have_snap {
					snap = window.gpu_snapshot(h.win)
					have_snap = true
				}
				abandoned = snap.submitted < s.meta.seq
			}
			if abandoned {
				// Never committed: no completion will ever arrive for this buffer.
				token_complete(h, s.tok, false)
				if s.has_status && vs.retire(&h.vim_bar, s.status_ticket) != .None {
					diag(h, "status abandonment failed"); h.failed = true; h.leaked = true
				}
				if h.pending_frames > 0 {
					h.pending_frames -= 1
				}
				release_slot(h, s)
				h.deferred_damage = true
				when EMAKI_SMOKE {
					if smoke_mode(h) {
						h.smoke.abandoned += 1
					}
				}
			}
		}
	}
}

// Bounded wait at close. A completion that still has not arrived leaves the host memory
// pinned (the block holds a pointer into it), reported through `leaked`.
drain_for_close :: proc(h: ^Host) {
	if .View not_in h.up {
		return
	}
	start := now_ns()
	for {
		drain_slots(h)
		busy := false
		for i in 0 ..< MAX_SLOTS {
			if intrinsics.atomic_load_explicit(&h.slots[i].state, .Acquire) != SLOT_FREE {
				busy = true
			}
		}
		if !busy {
			return
		}
		if now_ns() - start > CLOSE_WAIT_NS {
			h.leaked = true
			diag(h, "GPU completion did not arrive before close")
			h.failed = true
			return
		}
		sleep_short()
	}
}

free_slot :: proc(h: ^Host) -> ^Frame_Slot {
	for i in 0 ..< MAX_SLOTS {
		if intrinsics.atomic_load_explicit(&h.slots[i].state, .Acquire) == SLOT_FREE {
			return &h.slots[i]
		}
	}
	return nil
}

// Prepares the committed frame for these metrics; requests scene focus once the first
// commit exists (focus changes are part of the next frame's stamp).
ensure_prepared :: proc(h: ^Host, m: window.Metrics) -> metalview.Error {
	p, _, perr := host_params(h, m)
	if perr == .Suspended { return metalview.prepare(&h.view, p) }
	if perr != .None { return perr }
	for _ in 0 ..< 2 {
		p, _, perr = host_params(h, m)
		if perr != .None { return perr }
		if !h.view.committed || metalview.needs_redraw(&h.view, p) {
			if err := metalview.prepare(&h.view, p); err != .None {
				return err
			}
		}
		if h.view.committed && !h.focus_requested {
			h.focus_requested = true
			request_scene_focus(h)
			// The focus-only second pass reuses this pass's colors; further syntax
			// advancement waits for the next draw.
			metalview.syntax_hold_progress(&h.view)
			continue
		}
		break
	}
	return .None
}

// Underline quads for the active mark, one per covered fragment on the head row.
overlay_quads :: proc(h: ^Host, out: []gm.Quad) -> int {
	if h.view.suspended || !h.view.committed {
		return 0
	}
	v := ime.session_read(&h.sess)
	if !v.has_mark || v.mark_hi <= v.mark_lo || h.sync.proj.joined {
		return 0
	}
	base := h.sync.proj.base
	x0, top, hh, ok0 := point_of_offset(h, uint(base + v.mark_lo))
	x1, _, _, ok1 := point_of_offset(h, uint(base + v.mark_hi))
	if !ok0 || !ok1 || x1 <= x0 {
		return 0
	}
	c := metalview.committed_content(&h.view)
	y := top + hh - UNDERLINE_THICKNESS - 1
	clip := gm.Rect{f64(c.left), f64(c.top), f64(c.width), f64(c.height)}
	// Intersect the underline with the visible committed content (the upper
	// pane under Vim): a mark scrolled below the seam or outside the content
	// emits no quad, and callers skip the preserving pass entirely.
	ix0 := max(x0, c.left)
	iy0 := max(y, c.top)
	ix1 := min(x1, c.left + c.width)
	iy1 := min(y + UNDERLINE_THICKNESS, c.top + c.height)
	if ix1 <= ix0 || iy1 <= iy0 {
		return 0
	}
	out[0] = gm.Quad {
		bounds = gm.Rect{f64(ix0), f64(iy0), f64(ix1 - ix0), f64(iy1 - iy0)},
		clip   = clip,
		rgba   = UNDERLINE_RGBA,
	}
	return 1
}

host_draw :: proc(w: ^window.Window, user: rawptr, f: window.Frame) -> bool {
	h := (^Host)(user)
	if h.failed || .View not_in h.up {
		return false
	}
	if f.renderer == nil || f.renderer != h.renderer || f.pass == nil || f.command_buffer == nil {
		return false
	}
	drain_slots(h, f.sequence)
	// Exercise a skipped first drawable on every native smoke run. A retry
	// must receive the same sequence, with no completion for the skipped one.
	when EMAKI_SMOKE {
		if smoke_mode(h) && h.smoke.deferred_seq == 0 {
			h.smoke.deferred_seq = f.sequence
			return retain_damage(h) && window.defer_frame(w)
		}
	}
	when EMAKI_SMOKE {
		if smoke_mode(h) && h.frames_encoded == 0 && f.sequence != h.smoke.deferred_seq {
			smoke_fail(h, "skipping a drawable advanced the submission sequence")
			return false
		}
	}
	if h.pending_frames >= pending_limit(h) {
		return retain_damage(h) && window.defer_frame(w)
	}
	slot := free_slot(h)
	if slot == nil {
		return retain_damage(h) && window.defer_frame(w)
	}
	if err := ensure_prepared(h, f.metrics); err != .None {
		if err == .Suspended {
			return window.defer_frame(w) // zero size, wait for resize
		}
		fail(h, "prepare failed: %v %s", err, metalview.view_detail(&h.view))
		return false
	}
	target := gm.color_target(f.pass)
	if target == nil {
		return false
	}
	// Recheck any Hop session against the live facts after the reprepare and before
	// exposure: a stale session is removed so this very frame already shows the latest state.
	params, layout, perr := host_params(h, f.metrics)
	if perr != .None { return false }
	if !metalview.geometry_fresh(&h.view, params) { return retain_damage(h) && window.defer_frame(w) }
	hop.controller_sync(&h.hop, params)
	hop_present_in_draw(h)
	// One scene, one drawable, one command buffer: the controller encodes the base editor frame
	// once and composites the remaining label suffixes in a Load/Store pass only while Choosing.
	// Bounded retirement: a scale/font/size churn (or a full glyph cache) retires every cached
	// label sprite, and retired sprites are freed only when no frame is outstanding. Let the
	// in-flight frames drain to zero before another rebuild instead of growing the list.
	if hop_retirement_blocked(h) {
		h.hop_stats.retire_defers += 1
		return retain_damage(h) && window.defer_frame(w)
	}
	status_ticket: vs.Ticket
	status_owned := false
	defer if status_owned {
		cancel_status(h, status_ticket)
	}
	ctx: Status_Hook_Context
	if layout.present && gm.target_size(target) != layout.pixels {
		// Validate the drawable before acquiring status: a stale target
		// defers without uploading or pinning any presenter pages.
		return retain_damage(h) && window.defer_frame(w)
	}
	if layout.present {
		if .Vim_Status not_in h.up {
			if err := vs.init(&h.vim_bar, h.renderer, h.allocator); err != .None { fail(h, "status init failed: %v", err); return false }
			h.up += {.Vim_Status}
		}
		snap, present := editor.engine_vim_snapshot(&h.eng)
		if !present { return retain_damage(h) && window.defer_frame(w) }
		slot_index := -1
		for i in 0..<MAX_SLOTS { if slot == &h.slots[i] { slot_index = i; break } }
		ticket, err := vs.prepare_bar(&h.vim_bar, slot_index, snap, vs.default_theme(), layout)
		if err != .None { fail(h, "status preparation failed: %v", err); return false }
		status_ticket = ticket
		status_owned = true
		ctx = Status_Hook_Context{presenter = &h.vim_bar, ticket = ticket, logical = layout.logical, pixels = layout.pixels}
		if metalview.set_pass_hook(&h.view, status_hook, rawptr(&ctx)) != .None { fail(h, "status hook installation failed"); return false }
	}
	tok, herr, eerr := hop.controller_encode(&h.hop, f.command_buffer, f.pass, target, params)
	if layout.present {
		if metalview.clear_pass_hook(&h.view) != .None { fail(h, "status hook cleanup failed"); if eerr == .None && herr == .None { token_complete(h, tok, false) }; return false }
	}

	if eerr != .None {
		// Base failures return no token (pre-encode skips defer, nothing was submitted).
		if eerr == .Suspended {
			return window.defer_frame(w) // zero size: wait for the resize, no timer
		}
		if eerr == .Stale_Target || eerr == .Too_Many_Pending {
			return retain_damage(h) && window.defer_frame(w)
		}
		fail(h, "encode failed: %v %s", eerr, metalview.view_detail(&h.view))
		return false
	}
	if herr != .None {
		// The overlay failed after the base encode: the controller already failed the base
		// token and balanced its outstanding count. Gekko forbids deferral after encoding, so
		// the partial buffer is rejected and the host follows the failed-close path.
		hop.controller_cancel(&h.hop)
		hop_present_in_draw(h)
		h.hop_stats.errors += 1
		fail(h, "hop overlay failed: %v", herr)
		return false
	}
	if layout.present && (!ctx.called || ctx.err != .None) { token_complete(h, tok, false); fail(h, "status emission failed: %v", ctx.err); return false }
	hop_present_in_draw(h) // an encode that dropped a stale session already drew the base only
	// Marked-text underline overlay in its own load pass over the composited target.
	quads: [MAX_OVERLAY_QUADS]gm.Quad
	n := overlay_quads(h, quads[:])
	if n > 0 {
		enc := gm.begin_preserving(f.command_buffer, f.pass, target)
		if enc == nil {
			// Reject the entire unsubmitted command buffer. No handler has
			// been registered and the token still belongs to this call.
			token_complete(h, tok, false)
			diag(h, "cannot open the overlay encoder")
			return false
		}
		gm.emit_quads(f.renderer, enc, {f.metrics.width, f.metrics.height}, {f.metrics.pixel_w, f.metrics.pixel_h}, quads[:n], nil)
		gm.end_overlay(enc)
	}

	if !register_frame(h, slot, tok, f.sequence, f.metrics, f.command_buffer, status_ticket, status_owned, ctx.stats) {
		status_owned = false
		return false
	}

	status_owned = false

	// Approximate syntax rows remain: one coalesced follow-up through the existing
	// deferred-damage timer (never a draw-callback request, never when exact).
	return schedule_refinement(h, metalview.refinement_pending(&h.view))
}

// Creates a slot's completion block. A variable so a test can force the failure path.
Block_Factory :: proc(slot: ^Frame_Slot) -> ^NS.Block

real_block :: proc(slot: ^Frame_Slot) -> ^NS.Block {
	return NS.Block_createLocalWithParam(slot, slot_complete)
}

cancel_status :: proc(h: ^Host, ticket: vs.Ticket) {
	if vs.cancel(&h.vim_bar, ticket) != .None {
		diag(h, "status cancellation failed")
		h.failed = true
		h.leaked = true
	}
}

block_factory: Block_Factory = real_block

// Publishes one encoded frame. The completion block is created first: a failure leaves no
// counter, sequence or slot metadata behind and completes the token exactly once as failed.
// `cmd` may be nil only when the factory fails (tests).
register_frame :: proc(h: ^Host, slot: ^Frame_Slot, tok: metalview.Frame_Token, seq: u32, m: window.Metrics, cmd: ^gm.Command, ticket: vs.Ticket = {}, has_status: bool = false, stats: vs.Emit_Stats = {}) -> bool {
	blk := block_factory(slot)
	if blk == nil || cmd == nil {
		if blk != nil {blk->release()}
		token_complete(h, tok, false)
		if has_status { cancel_status(h, ticket) }
		fail(h, "cannot create the GPU completion block")
		return false
	}
	if !gm.on_complete(cmd, blk) {
		blk->release(); token_complete(h, tok, false)
		if has_status { cancel_status(h, ticket) }
		fail(h, "cannot register GPU completion"); return false
	}
	if has_status && vs.register(&h.vim_bar, ticket) != .None {
		blk->release(); token_complete(h, tok, false); cancel_status(h, ticket)
		fail(h, "cannot register status frame"); return false
	}
	// From here the token is owned by the slot.
	h.frames_encoded += 1
	h.pending_frames += 1
	h.last_seq = seq
	sel := editor.engine_selection(&h.eng)
	slot.status_ticket = ticket
	slot.has_status = has_status
	slot.tok = tok
	slot.meta = Frame_Meta {
		seq       = seq,
		rev       = editor.engine_revision(&h.eng),
		marked    = ime.has_marked_text(&h.sess),
		sel_quad  = sel.anchor != sel.head,
		width     = m.width,
		height    = m.height,
		scroll    = editor.engine_scroll_top(&h.eng),
		shape     = editor.engine_cursor_shape(&h.eng),
		caret_w   = h.view.caret_quad.width if h.view.caret_set else 0,
		caret_h   = h.view.caret_quad.height if h.view.caret_set else 0,
		hop_gen   = h.hop_gen,
		hop_phase = h.hop_view.phase,
		hop_live  = h.hop_view.live,
		hop_used  = h.hop_view.used,
		hop_sel   = {sel.anchor, sel.head},
		status_present = has_status,
		status = stats if has_status else {},
	}
	slot.block = blk
	intrinsics.atomic_store_explicit(&slot.state, SLOT_ENCODED, .Release)
	return true
}

// Requests the coalesced follow-up for approximate syntax rows after the frame was fully
// encoded and registered. The result is whether Gekko should commit the command buffer:
// always true here. If the timer cannot start, retain_damage has already latched the
// failure and requested close; returning false would abandon a buffer whose slot and
// completion handler are registered (drain_for_close would then wait on or mark it).
schedule_refinement :: proc(h: ^Host, pending: bool, retain: proc(h: ^Host) -> bool = retain_damage) -> bool {
	if pending {
		_ = retain(h)
	}
	return true
}

Status_Hook_Context :: struct {
 presenter: ^vs.Presenter,
 ticket: vs.Ticket,
 logical: [2]f64,
 pixels: [2]int,
 called: bool,
 err: vs.Error,
 stats: vs.Emit_Stats,
}
status_hook :: proc(user: rawptr, enc: ^gm.Encoder, target: ^gm.Target, logical: [2]f64, pixels: [2]int) -> bool {
 c := (^Status_Hook_Context)(user)
 if c.called || c.logical != logical || c.pixels != pixels { c.err = .Invariant; return false }
 c.called = true
 c.stats, c.err = vs.emit(c.presenter, c.ticket, enc, target)
 return c.err == .None
}
