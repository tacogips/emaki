#+build darwin
#+test
package video_host

// Independent tests for the review round-2 production seams
// (review.md groups 1-2 as repaired in the latest implement step):
// the retry-quarantine predicate over every composer status, ticket
// phase and stage; frozen-resident freshness over every
// ordered_matches axis at counts 0/1/2; the ad_resolve
// fallback/poster rows against a genuinely matched resident; the
// ordered_unbind renderer/debt matrix; the same seams under a
// zero-budget allocator; and a whole-State replay of the
// Pending-continue then quarantine-refusal retry lifecycle.
// Oracles are hand-derived from design.md, proofs/VideoHost.lean,
// host.qnt and the production signatures in observe.odin,
// adapter.odin and editor_video/ordered.odin; failures here indict
// production, not this file.

import "base:runtime"
import "core:testing"
import d "decisions"
import ev "../editor_video"
import re "../rich_editor"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"
import vp "../video_pass"
import pb "../../vendor/gekko/pixel_buffer"
import vs "../video_source"

// Numerical: retry_quarantines holds exactly when both ticket
// results are .Vacant and the composer status is not .Pending,
// for every pb.Status (23), every vs.Phase pair (3x3) and both
// stages (.None/.Cleanup); the stage, accepted and retired axes
// do not enter the predicate. Exactly 44 of 414 combinations
// quarantine (22 non-Pending statuses x 2 stages, drained pair).
@(test)
numerical_retry_quarantine_matrix_p24 :: proc(t: ^testing.T) {
	statuses := [23]pb.Status{
		.Ok, .Owner, .Closed, .Busy, .Input, .Format, .Dimensions,
		.Layout, .Overflow, .Not_Shareable, .Full, .Exhausted,
		.Allocation, .Mapping, .Device, .Access, .Stale, .Duplicate,
		.Phase, .Target, .Encoding, .Pending, .GPU_Error,
	}
	stages := [2]vp.Stage{.None, .Cleanup}
	phases := [3]vs.Phase{.Vacant, .Ready, .Bound}
	quarantines := 0
	for status in statuses {
		for stage in stages {
			for p0 in phases {
				for p1 in phases {
					r: vp.Report
					r.status = status
					r.stage = stage
					r.results[0].phase = p0
					r.results[1].phase = p1
					want := p0 == .Vacant && p1 == .Vacant && status != .Pending
					testing.expect_value(t, retry_quarantines(r), want)
					if retry_quarantines(r) {quarantines += 1}
				}
			}
		}
	}
	testing.expect_value(t, quarantines, 44)
}

// visual_pack (editor_video/ordered.odin) over an all-zero Visual
// reduces to eleven zero mixes followed by the incarnation mix;
// restated here so fabricated residents can match it exactly.
@(private)
p24_zero_visual_pack :: proc(incarnation: u64) -> u64 {
	h: u64 = 1469598103934665603
	for _ in 0 ..< 11 {
		h = (h ~ 0) * 1099511628211
	}
	return (h ~ incarnation) * 1099511628211
}

@(private)
p24_resident :: proc(h: ^Host, slot: int, id: u64, incarnation: u64, layout: u64, req: rp.Media_Request) {
	s := &h.media.residents[slot]
	s.key.id = id
	s.key.state = .Live
	s.incarnation = incarnation
	s.layout = layout
	s.request = req
	s.visual = {}
	s.pinned = true
}

@(private)
p24_place :: proc(slot: int, id: u64, incarnation: u64, layout: u64, req: rp.Media_Request) -> ev.Frozen_Place {
	return {slot = slot, id = id, incarnation = incarnation, layout = layout, request = req, visual = p24_zero_visual_pack(incarnation)}
}

// Counterexample: frozen_fresh is the conjunction of
// ordered_matches over every frozen resident. Each single axis
// (both layouts, id, incarnation, request, pin, binding, closing,
// slot range, visual pack, slot state) vetoes at count 1, a
// .Failed resident still matches while .Draining does not, and at
// count 2 either resident going stale vetoes the whole set.
@(test)
counterexample_frozen_fresh_axes_p24 :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, false) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	layout := re.layout_generation(&panel)
	testing.expect(t, layout != 0)
	req0 := rp.Media_Request{id = 42}
	req0_alt := rp.Media_Request{id = 42, pixels = {1, 1}}
	req1 := rp.Media_Request{id = 43}
	p24_resident(&h, 0, 42, 7, layout, req0)
	p24_resident(&h, 1, 43, 8, layout, req1)
	h.media.ordered_bound = true
	h.frozen[0] = p24_place(0, 42, 7, layout, req0)
	h.frozen[1] = p24_place(1, 43, 8, layout, req1)
	h.frozen_count = 0
	testing.expect(t, frozen_fresh(&h, layout))
	h.frozen_count = 1
	testing.expect(t, frozen_fresh(&h, layout))
	// Single-axis vetoes at count 1, each restored to fresh.
	h.frozen[0].layout = layout + 1
	testing.expect(t, !frozen_fresh(&h, layout))
	h.frozen[0].layout = layout
	h.media.residents[0].layout = layout + 1
	testing.expect(t, !frozen_fresh(&h, layout))
	h.media.residents[0].layout = layout
	h.frozen[0].id = 44
	testing.expect(t, !frozen_fresh(&h, layout))
	h.frozen[0].id = 42
	h.frozen[0].incarnation = 9
	testing.expect(t, !frozen_fresh(&h, layout))
	h.frozen[0].incarnation = 7
	h.media.residents[0].pinned = false
	testing.expect(t, !frozen_fresh(&h, layout))
	h.media.residents[0].pinned = true
	h.media.residents[0].request = req0_alt
	testing.expect(t, !frozen_fresh(&h, layout))
	h.media.residents[0].request = req0
	h.media.ordered_bound = false
	testing.expect(t, !frozen_fresh(&h, layout))
	h.media.ordered_bound = true
	h.media.closing = true
	testing.expect(t, !frozen_fresh(&h, layout))
	h.media.closing = false
	h.frozen[0].slot = 2
	testing.expect(t, !frozen_fresh(&h, layout))
	h.frozen[0].slot = -1
	testing.expect(t, !frozen_fresh(&h, layout))
	h.frozen[0].slot = 0
	h.frozen[0].visual = h.frozen[0].visual ~ 1
	testing.expect(t, !frozen_fresh(&h, layout))
	h.frozen[0].visual = h.frozen[0].visual ~ 1
	h.media.residents[0].key.state = .Draining
	testing.expect(t, !frozen_fresh(&h, layout))
	h.media.residents[0].key.state = .Failed
	testing.expect(t, frozen_fresh(&h, layout))
	h.media.residents[0].key.state = .Live
	testing.expect(t, frozen_fresh(&h, layout))
	// Count 2: either resident stale vetoes the set.
	h.frozen_count = 2
	testing.expect(t, frozen_fresh(&h, layout))
	h.frozen[1].layout = layout + 1
	testing.expect(t, !frozen_fresh(&h, layout))
	h.frozen[1].layout = layout
	h.media.residents[0].pinned = false
	testing.expect(t, !frozen_fresh(&h, layout))
	h.media.residents[0].pinned = true
	testing.expect(t, frozen_fresh(&h, layout))
	// Restore the fabricated residents/binding so the deferred
	// close can detach (a bound or pinned fabricated resident
	// would refuse it and leak the panel).
	h.media.residents[0] = {}
	h.media.residents[1] = {}
	h.media.ordered_bound = false
}

// Ownership: ad_resolve on a genuinely matched non-decoded
// (fallback/poster) resident returns unselected chrome, carrying
// the poster flag only when present and content-visible; a stale
// resident, a request deviation, or a layout deviation is refused
// outright with the zero placement (never degraded chrome). The
// stale-layout row is the repair-1 regression from review.md §1.2.
@(test)
ownership_ad_resolve_fallback_matrix_p24 :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, true) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	st := re.state(&panel)
	layout := re.layout_generation(&panel)
	testing.expect(t, layout != 0 && layout <= st.generation)
	req := rp.Media_Request{id = 42}
	req_alt := rp.Media_Request{id = 42, pixels = {1, 1}}
	p24_resident(&h, 0, 42, 7, layout, req)
	h.media.ordered_bound = true
	h.has_ticket = true
	h.freeze_ok = true
	h.frozen[0] = p24_place(0, 42, 7, layout, req)
	h.frozen_count = 1
	// Matched fallback without poster: unselected placement, no slot.
	place, ok := ad_resolve(&h, req, 0, layout, st.generation)
	testing.expect(t, ok && place.video && !place.selected && !place.has_poster)
	testing.expect_value(t, place.slot, -1)
	testing.expect(t, place.bridge == nil)
	// Matched poster resident: poster flag follows place+visibility.
	h.frozen[0].has_poster = true
	h.frozen[0].content_visible = true
	place, ok = ad_resolve(&h, req, 0, layout, st.generation)
	testing.expect(t, ok && place.video && !place.selected && place.has_poster)
	testing.expect_value(t, place.slot, -1)
	h.frozen[0].has_poster = false
	h.frozen[0].content_visible = false
	// Stale resident (live layout moved): refused, zero placement.
	h.media.residents[0].layout = layout + 9
	place, ok = ad_resolve(&h, req, 0, layout, st.generation)
	testing.expect(t, !ok && !place.video)
	h.media.residents[0].layout = layout
	// Request deviation on the frozen place: refused.
	h.frozen[0].request = req_alt
	place, ok = ad_resolve(&h, req, 0, layout, st.generation)
	testing.expect(t, !ok && !place.video)
	h.frozen[0].request = req
	// Layout argument deviation from the frozen place: refused.
	place, ok = ad_resolve(&h, req, 0, layout + 1, st.generation)
	testing.expect(t, !ok && !place.video)
	// Restored exact row resolves again.
	place, ok = ad_resolve(&h, req, 0, layout, st.generation)
	testing.expect(t, ok && place.video && !place.selected)
	// Restore the fabricated resident/binding/ticket so the
	// deferred close can detach cleanly.
	h.media.residents[0] = {}
	h.media.ordered_bound = false
	h.has_ticket = false
}

// Ownership: ordered_unbind refuses nil renderer, an unbound host
// and a nil host with .Invalid, holds .Busy (binding retained)
// while a loan is open or a resident is pinned, and on the exact
// matched renderer with no debt clears the binding and renderer
// exactly once. The mismatched-renderer row is pinned by
// directed_unbind_renderer_mismatch_refused.
@(test)
ownership_unbind_renderer_matrix_p24 :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, false) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	a, b: gpu.Renderer
	testing.expect_value(t, ev.ordered_unbind(nil, &a), re.Error.Invalid)
	testing.expect_value(t, ev.ordered_unbind(&h.media, nil), re.Error.Invalid)
	// Not bound: Invalid, nothing to clear.
	testing.expect_value(t, ev.ordered_unbind(&h.media, &a), re.Error.Invalid)
	testing.expect(t, !h.media.ordered_bound)
	// Matched renderer, no debt: cleared exactly once.
	h.media.ordered_bound = true
	h.media.bound_renderer = &a
	testing.expect_value(t, ev.ordered_unbind(&h.media, &b), re.Error.Invalid)
	testing.expect(t, h.media.ordered_bound)
	testing.expect_value(t, h.media.bound_renderer, &a)
	testing.expect_value(t, ev.ordered_unbind(&h.media, &a), re.Error.None)
	testing.expect(t, !h.media.ordered_bound)
	testing.expect(t, h.media.bound_renderer == nil)
	// Pinned resident: Busy with the binding retained.
	h.media.ordered_bound = true
	h.media.bound_renderer = &a
	h.media.residents[0].pinned = true
	testing.expect_value(t, ev.ordered_unbind(&h.media, &a), re.Error.Busy)
	testing.expect(t, h.media.ordered_bound)
	testing.expect_value(t, h.media.bound_renderer, &a)
	h.media.residents[0].pinned = false
	// Open loan: Busy with the binding retained.
	h.media.active_loan = 9
	testing.expect_value(t, ev.ordered_unbind(&h.media, &a), re.Error.Busy)
	testing.expect(t, h.media.ordered_bound)
	testing.expect_value(t, h.media.bound_renderer, &a)
	h.media.active_loan = 0
	testing.expect_value(t, ev.ordered_unbind(&h.media, &a), re.Error.None)
	testing.expect(t, !h.media.ordered_bound && h.media.bound_renderer == nil)
}

// Allocation failure: the retry predicate, frozen freshness on a
// bare host, and a Pending-continue/Drained decisions walk run
// under a zero-budget allocator with zero allocation attempts and
// unchanged results. Assertions run after the restore.
@(test)
allocation_failure_retry_seams_p24 :: proc(t: ^testing.T) {
	r_phase: vp.Report
	r_phase.status = .Phase
	r_phase.stage = .Cleanup
	r_bound := r_phase
	r_bound.results[1].phase = .Bound
	r_pending: vp.Report
	r_pending.status = .Pending
	h: Host
	h.frozen[0] = {slot = 5, id = 42, layout = 7}
	s := d.initial_state()
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	q_phase := retry_quarantines(r_phase)
	q_bound := retry_quarantines(r_bound)
	q_pending := retry_quarantines(r_pending)
	fresh_empty := frozen_fresh(&h, 7)
	h.frozen_count = 1
	fresh_stale := frozen_fresh(&h, 7)
	h.frozen_count = 0
	_, _ = d.apply_event(&s, .Begin, 999, 5, true)
	_, _ = d.apply_event(&s, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s, .Discard, 1, 0, true)
	acc_pend, pub_pend := d.apply_event(&s, .Pending, 1, 0, true)
	acc_drain, pub_drain := d.apply_event(&s, .Drained, 1, 0, true)
	context.allocator = old
	testing.expect(t, q_phase && !q_bound && !q_pending)
	testing.expect(t, fresh_empty && !fresh_stale)
	testing.expect(t, !acc_pend && !pub_pend)
	testing.expect(t, acc_drain && !pub_drain)
	testing.expect_value(t, s.phase, int(d.Phase.Gone))
	testing.expect_value(t, s.releases, 1)
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

// Replay: the decisions-level retry lifecycle. Episode 1 is
// discarded; repeated Pending observations (exact serial, stale
// serial, nonzero mismatch, failed good) are all refused
// state-identical while independent ticket drain continues, then
// the exact Drained releases exactly once unpublished. Episode 2
// reaches Succeeded with the token held, is then Faulted and
// Quarantined; its Drained is refused state-identical and the
// release count stays at one. Whole-State literals throughout.
@(test)
replay_retry_pending_then_quarantine_p24 :: proc(t: ^testing.T) {
	s := d.initial_state()
	testing.expect_value(t, s, d.State{layout = 1, damage = 1, surface = 1})
	acc_b, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b)
	ep1 := d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1}
	testing.expect_value(t, s, ep1)
	acc_a, _ := d.apply_event(&s, .Authorize, 1, 0, true)
	testing.expect(t, acc_a)
	ep1.phase = 2
	testing.expect_value(t, s, ep1)
	acc_x, pub_x := d.apply_event(&s, .Discard, 1, 0, true)
	testing.expect(t, acc_x && !pub_x)
	ep1.phase = 4
	ep1.outcome = 4
	testing.expect_value(t, s, ep1)
	// Pending continues the retry with no state change in any form.
	for call in ([4]struct {
		serial, mismatch: int,
		good:             bool,
	}{{1, 0, true}, {999, 0, true}, {1, 1, true}, {1, 0, false}}) {
		acc_p, pub_p := d.apply_event(&s, .Pending, call.serial, call.mismatch, call.good)
		testing.expect(t, !acc_p && !pub_p)
		testing.expect_value(t, s, ep1)
	}
	acc_d, pub_d := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, acc_d && !pub_d)
	testing.expect_value(t, s, d.State{phase = 7, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 1, outcome = 4})
	// Episode 2: submitted == seq == 1 (no submission in episode 1
	// ever stamped), token held through Success, then quarantined.
	acc_b2, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b2)
	testing.expect_value(t, s, d.State{phase = 1, serial = 2, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 2})
	_, _ = d.apply_event(&s, .Authorize, 2, 0, true)
	acc_s2, _ := d.apply_event(&s, .Submit, 2, 0, true)
	testing.expect(t, acc_s2)
	acc_ok2, _ := d.apply_event(&s, .Success, 2, 0, true)
	testing.expect(t, acc_ok2)
	testing.expect_value(t, s, d.State{phase = 5, serial = 2, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 2, outcome = 5})
	acc_f, _ := d.apply_event(&s, .Fault, 2, 0, false)
	testing.expect(t, acc_f)
	testing.expect_value(t, s, d.State{phase = 5, serial = 2, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, token = true, releases = 1, creates = 2, outcome = 5})
	acc_q, _ := d.apply_event(&s, .Quarantine, 2, 0, true)
	testing.expect(t, acc_q)
	quarantined := d.State{phase = 5, serial = 2, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, pinned = true, token = true, releases = 1, creates = 2, outcome = 5}
	testing.expect_value(t, s, quarantined)
	acc_d2, pub_d2 := d.apply_event(&s, .Drained, 2, 0, true)
	testing.expect(t, !acc_d2 && !pub_d2)
	testing.expect_value(t, s, quarantined)
	acc_p2, _ := d.apply_event(&s, .Pending, 2, 0, true)
	testing.expect(t, !acc_p2)
	testing.expect_value(t, s, quarantined)
	testing.expect_value(t, s.releases, 1)
}
