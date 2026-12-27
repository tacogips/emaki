#+build darwin
package editor_video

import "core:sync"
import vs "../video_source"
import gpu "../../vendor/gekko/gpu"
import pb "../../vendor/gekko/pixel_buffer"
import d "decisions"

Region_Handle :: struct {
	lifetime, incarnation: u64,
	slot: int,
	receipt: vs.Receipt,
}

Disposition :: enum { Unsubmitted, Uncertain, Submitted, Completed, Failed, Discarded }

@(private)
Region_Record :: struct {
	phase: vs.Phase,
	disposition: Disposition,
	receipt: vs.Receipt,
	placement: Placement_Token,
	eligible: bool,
}

@(private)
owner_guard :: proc(h: ^Host) -> pb.Status {
	if h == nil || h.self != h || h.thread != int(sync.current_thread_id()) {return .Owner}
	if h.busy || h.panel.busy != 0 {return .Busy}
	return .Ok
}

@(private)
resolve_region :: proc(h: ^Host, key: Region_Handle) -> (^Resident, pb.Status) {
	if status := owner_guard(h); status != .Ok {return nil,status}
	if key.lifetime != h.lifetime {return nil,.Owner}
	if key.slot < 0 || key.slot >= len(h.residents) {return nil,.Stale}
	s := &h.residents[key.slot]
	if key.incarnation == 0 || key.incarnation != s.incarnation {return nil,.Stale}
	rec := s.region
	if rec.phase == .Vacant {
		if rec.receipt.ticket.owner != 0 && rec.receipt.ticket == key.receipt.ticket {return nil,.Duplicate}
		return nil,.Stale
	}
	if rec.receipt != key.receipt {return nil,.Stale}
	return s,.Ok
}

@(private)
setup_bridge :: proc(h: ^Host, s: ^Resident, renderer: ^gpu.Renderer) -> pb.Status {
	if s.bridge.self != nil {
		if renderer != s.bridge.renderer {return .Device}
		return .Ok
	}
	if s.setup != .Ok {return s.setup}
	s.setup = vs.init(&s.bridge, &s.session, renderer, 1, h.allocator)
	return s.setup
}

retry_bridge :: proc(h: ^Host, b: Binding, renderer: ^gpu.Renderer) -> pb.Status {
	if status := owner_guard(h); status != .Ok {return status}
	if !current(h,b) {return .Stale}
	s := &h.residents[b.slot]
	if renderer == nil {return .Input}
	if s.setup == .Ok || s.bridge.self != nil || s.region.phase != .Vacant {return .Phase}
	h.busy = true
	defer h.busy = false
	s.setup = .Ok
	return setup_bridge(h,s,renderer)
}

// The renderer must outlive the bridge. The caller retains the command and
// target through disposition and retirement, including failed encodes with
// outstanding receipts. The independent target must already be initialized.
encode_region :: proc(h: ^Host, token: Placement_Token, renderer: ^gpu.Renderer, cmd: ^gpu.Command,
                      target: ^gpu.Target) -> (key: Region_Handle, result: vs.Result, encoded: bool) {
	if st := owner_guard(h); st != .Ok {result.gpu = st; return}
	live, found := placement(h, token.binding.id)
	if !found || live != token {result.gpu = .Stale; return}
	index := token.binding.slot
	s := &h.residents[index]
	if s.region.phase != .Vacant {result.gpu = .Busy; return}
	if renderer == nil || cmd == nil || target == nil {result.gpu = .Input; return}
	if gpu.target_size(target) != token.request.pixels {result.gpu = .Dimensions; return}
	region, coverage := content_region(token.request)
	if coverage == d.Axis_Status.Invalid {result.gpu = .Layout; return}
	if coverage == .Empty {return}
	h.busy = true
	defer h.busy = false
	if st := setup_bridge(h,s,renderer); st != .Ok {result.gpu = st; return}
	result,encoded = vs.encode_region(&s.bridge, renderer, cmd, target, region)
	if result.phase != .Vacant || result.receipt != {} {
		key = {h.lifetime,s.incarnation,index,result.receipt}
		s.region = {phase = result.phase, receipt = result.receipt, placement = token}
		s.region.eligible = result.phase == .Bound && encoded && result.receipt.stamp == token.stamp &&
		                    result.playback.kind == .OK && result.gpu == .Ok && result.cleanup == .Ok
	} else if encoded {result.gpu = .Phase}
	return
}

// Recheck immediately before committing. No callback may intervene.
can_submit :: proc(h: ^Host, key: Region_Handle) -> bool {
	s, st := resolve_region(h,key)
	if st != .Ok || !s.region.eligible || s.region.disposition != .Unsubmitted {return false}
	return placement_current(h,s.region.placement) && vs.current(&s.bridge,key.receipt)
}

// Report facts even if the placement became stale after submission.
// Discard is permitted only after actual abandonment by the command owner.
report_region :: proc(h: ^Host, key: Region_Handle, disposition: Disposition) -> pb.Status {
	s, st := resolve_region(h,key)
	if st != .Ok {return st}
	prev := s.region.disposition
	switch disposition {
	case .Unsubmitted: return .Phase
	case .Discarded:
		if prev != .Unsubmitted && prev != .Discarded {return .Phase}
		s.region.disposition = .Discarded
		h.busy = true
		defer h.busy = false
		status := vs.discarded(&s.bridge,key.receipt)
		if status == .Ok {s.region = {receipt = key.receipt}}
		return status
	case .Uncertain, .Submitted:
		if !s.region.eligible || (prev != .Unsubmitted && !(prev == .Uncertain && disposition == .Submitted)) {return .Phase}
	case .Completed, .Failed:
		// A terminal command result also resolves an uncertain submission;
		// the owner need not manufacture an intermediate observation.
		if prev != .Submitted && prev != .Uncertain {return .Phase}
	}
	s.region.disposition = disposition
	return .Ok
}

poll_region :: proc(h: ^Host, key: Region_Handle) -> (pb.Status, bool) {
	s, st := resolve_region(h,key)
	if st != .Ok {return st,false}
	rec := s.region
	if rec.phase != .Bound || (rec.disposition != .Completed && rec.disposition != .Failed) {return .Phase,false}
	h.busy = true
	status, publishable := vs.poll(&s.bridge,key.receipt)
	h.busy = false
	if status != .Ok && status != .GPU_Error {return status,false}
	s.region = {receipt = key.receipt}
	return status, d.publishable(placement_current(h,rec.placement), key.receipt.stamp == s.visual.stamp, status == .Ok && rec.disposition == .Completed, publishable)
}

// Drop renderer-specific state while retaining a paused playback session.
// The owner may replace the renderer only after successful release.
release_renderer :: proc(h: ^Host, renderer: ^gpu.Renderer) -> pb.Status {
	if st := owner_guard(h); st != .Ok {return st}
	if renderer == nil {return .Input}
	for &s in h.residents {
		if s.bridge.renderer == renderer && s.region.phase != .Vacant {return .Busy}
	}
	h.busy = true
	defer h.busy = false
	for &s in h.residents {
		if s.bridge.renderer == renderer {
			if st := vs.destroy(&s.bridge); st != .Ok {return st}
		}
	}
	// Painters and poster textures go too; the bitmaps stay for the next renderer.
	if h.paint.renderer == renderer {release_painters(h)}
	return .Ok
}
