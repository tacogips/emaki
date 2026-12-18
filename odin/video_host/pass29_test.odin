#+build darwin
#+test
package video_host

// Independent tests, twenty-ninth pass (after the retry-28
// pass27 switch repair and its two directed additions): the
// publish permutation axis no earlier pass enumerated (owner as
// the odd key, and all eight owner/supplied/live assignments);
// the attached-host precedence of the service/bind/
// reconcile_demand gates, which had only nil/zero/copied rows;
// visual_snapshot on a real attached host; those same seams
// under a zero-budget allocator; and a replay of count folds
// whose Drained observations permute supplied and live keys.
// Oracles are hand-derived from proofs/VideoHost.lean
// (publish = release from Succeeded with exact owner==live and
// all flags) and the production guard order in host.odin;
// failures here indict production, not this file. Every host
// row below stops at a refusal gate, so no composer, GPU or
// pump path is entered.

import "base:runtime"
import "core:testing"
import d "decisions"
import r "../rich"
import re "../rich_editor"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"

@(private)
p29_key :: proc() -> d.Key {
	return {lifetime = 101, surface = 202, frame = 303, batch = 404, layout = 505, damage = 606, placements = 707}
}

@(private)
p29_stale :: proc(k: d.Key) -> d.Key {
	out := k
	out.frame += 1
	return out
}

// Numerical: publish over all eight (owner, supplied, live)
// assignments from {exact, stale} at Succeeded/Drained with all
// flags true is true exactly for the all-equal assignments (all
// exact and all stale): releases needs owner==supplied and
// publish additionally needs owner==live. releases alone over
// the four (owner, supplied) assignments is true exactly twice.
// Empty count folds are 0 from every phase, and the owner-odd
// step never advances.
@(test)
numerical_publish_permutations_and_empty_folds_p29 :: proc(t: ^testing.T) {
	k_p29 := p29_key()
	stale_p29 := p29_stale(k_p29)
	testing.expect(t, stale_p29 != k_p29)
	keys_p29 := [2]d.Key{k_p29, stale_p29}
	pub_n_p29 := 0
	for combo_p29 in 0 ..< 8 {
		owner_p29 := keys_p29[(combo_p29 >> 0) & 1]
		supplied_p29 := keys_p29[(combo_p29 >> 1) & 1]
		live_p29 := keys_p29[(combo_p29 >> 2) & 1]
		got_p29 := d.publish(owner_p29, supplied_p29, live_p29, .Succeeded, .Drained, true, true, true)
		testing.expect_value(t, got_p29, owner_p29 == supplied_p29 && owner_p29 == live_p29)
		if got_p29 {pub_n_p29 += 1}
	}
	testing.expect_value(t, pub_n_p29, 2)
	rel_n_p29 := 0
	for combo_p29 in 0 ..< 4 {
		owner_p29 := keys_p29[(combo_p29 >> 0) & 1]
		supplied_p29 := keys_p29[(combo_p29 >> 1) & 1]
		got_p29 := d.releases(owner_p29, supplied_p29, .Succeeded, .Drained)
		want_p29 := (combo_p29 >> 0) & 1 == (combo_p29 >> 1) & 1
		testing.expect_value(t, got_p29, want_p29)
		if got_p29 {rel_n_p29 += 1}
	}
	testing.expect_value(t, rel_n_p29, 2)
	testing.expect_value(t, d.step(stale_p29, k_p29, .Succeeded, .Drained), d.Phase.Succeeded)
	testing.expect_value(t, d.step(k_p29, stale_p29, .Succeeded, .Drained), d.Phase.Succeeded)
	empty_ev_p29: []d.Key_Event
	empty_obs_p29: []d.Observation
	phases_p29 := [8]d.Phase{.Idle, .Recording, .Uncertain, .Submitted, .Discarded, .Succeeded, .Failed, .Gone}
	for ph_p29 in phases_p29 {
		testing.expect_value(t, d.count_releases(k_p29, ph_p29, empty_ev_p29), 0)
		testing.expect_value(t, d.count_publications(k_p29, ph_p29, empty_obs_p29), 0)
	}
}

// Counterexample: on a genuinely attached host, service, bind
// and reconcile_demand refuse in production order. A copied
// host is Invalid even while busy (attached_ok beats Busy).
// Each Busy axis (host busy, run_active, admitted-not-done
// continuation, panel busy) refuses alone; bind never reaches
// composer init, and refusals preserve the reconciliation
// pending from the focused attach.
// A non-current panel reconciles Stale, but Busy beats Stale.
// All flags are restored before the deferred close.
@(test)
counterexample_service_bind_reconcile_precedence_p29 :: proc(t: ^testing.T) {
	panel_p29: re.Panel
	h_p29: Host
	if !directed_attach(t, &panel_p29, &h_p29, true) {return}
	defer {
		_ = close(&h_p29)
		_ = re.destroy(&panel_p29)
	}
	painter_p29: rp.Painter
	rend_p29: gpu.Renderer
	// service: each Busy axis alone.
	h_p29.busy = true
	testing.expect_value(t, service(&h_p29), re.Error.Busy)
	h_p29.busy = false
	h_p29.run_active = true
	testing.expect_value(t, service(&h_p29), re.Error.Busy)
	h_p29.run_active = false
	h_p29.cont.admitted = true
	testing.expect_value(t, service(&h_p29), re.Error.Busy)
	h_p29.cont.admitted = false
	panel_p29.busy = 1
	testing.expect_value(t, service(&h_p29), re.Error.Busy)
	panel_p29.busy = 0
	// bind: nil arguments Invalid, each Busy axis alone.
	testing.expect_value(t, bind(&h_p29, nil, &rend_p29), re.Error.Invalid)
	testing.expect_value(t, bind(&h_p29, &painter_p29, nil), re.Error.Invalid)
	h_p29.busy = true
	testing.expect_value(t, bind(&h_p29, &painter_p29, &rend_p29), re.Error.Busy)
	h_p29.busy = false
	h_p29.run_active = true
	testing.expect_value(t, bind(&h_p29, &painter_p29, &rend_p29), re.Error.Busy)
	h_p29.run_active = false
	h_p29.cont.admitted = true
	testing.expect_value(t, bind(&h_p29, &painter_p29, &rend_p29), re.Error.Busy)
	h_p29.cont.admitted = false
	panel_p29.busy = 1
	testing.expect_value(t, bind(&h_p29, &painter_p29, &rend_p29), re.Error.Busy)
	panel_p29.busy = 0
	// reconcile_demand: each Busy axis alone, then the clean row.
	h_p29.busy = true
	testing.expect_value(t, reconcile_demand(&h_p29), re.Error.Busy)
	h_p29.busy = false
	h_p29.run_active = true
	testing.expect_value(t, reconcile_demand(&h_p29), re.Error.Busy)
	h_p29.run_active = false
	h_p29.cont.admitted = true
	testing.expect_value(t, reconcile_demand(&h_p29), re.Error.Busy)
	h_p29.cont.admitted = false
	panel_p29.busy = 1
	testing.expect_value(t, reconcile_demand(&h_p29), re.Error.Busy)
	panel_p29.busy = 0
	// Refusals preserve the pending reconciliation scheduled by
	// the focused attach; the clean path is not entered here.
	testing.expect(t, h_p29.media.reconcile_pending)
	// Copied host: Invalid beats Busy on all three seams.
	copied_p29 := h_p29
	copied_p29.busy = true
	testing.expect_value(t, service(&copied_p29), re.Error.Invalid)
	testing.expect_value(t, bind(&copied_p29, &painter_p29, &rend_p29), re.Error.Invalid)
	testing.expect_value(t, reconcile_demand(&copied_p29), re.Error.Invalid)
	// Non-current panel: Stale, with Busy taking precedence.
	panel2_p29: re.Panel
	h2_p29: Host
	if !directed_attach(t, &panel2_p29, &h2_p29, false) {return}
	defer {
		_ = close(&h2_p29)
		_ = re.destroy(&panel2_p29)
	}
	testing.expect_value(t, reconcile_demand(&h2_p29), re.Error.Stale)
	panel2_p29.busy = 1
	testing.expect_value(t, reconcile_demand(&h2_p29), re.Error.Busy)
	panel2_p29.busy = 0
	// Nothing reached init, service or a decisions transition.
	testing.expect_value(t, h_p29.dec, d.initial_state())
	testing.expect(t, !h_p29.composer_inited && !h_p29.has_ticket && !h_p29.busy && !h_p29.run_active && !h_p29.cont.admitted)
	testing.expect_value(t, h_p29.sticky, re.Error.None)
	testing.expect(t, panel_p29.busy == 0)
}

// Ownership: visual_snapshot on a genuinely attached host with
// no residents is a pure zero read for unknown and zero ids,
// deterministic across repeated calls, and the copied host
// reads zero through the attached_ok gate. The host decisions
// state, ticket occupancy and sticky error are untouched.
@(test)
ownership_visual_snapshot_attached_unknown_p29 :: proc(t: ^testing.T) {
	panel_p29: re.Panel
	h_p29: Host
	if !directed_attach(t, &panel_p29, &h_p29, true) {return}
	defer {
		_ = close(&h_p29)
		_ = re.destroy(&panel_p29)
	}
	state1_p29, pos1_p29, dur1_p29, stamp1_p29, ok1_p29 := visual_snapshot(&h_p29, 4242)
	testing.expect(t, !ok1_p29)
	testing.expect_value(t, state1_p29, r.Playback_State.Unloaded)
	testing.expect_value(t, pos1_p29, u64(0))
	testing.expect_value(t, dur1_p29, u64(0))
	testing.expect_value(t, stamp1_p29.session_id, u64(0))
	testing.expect_value(t, stamp1_p29.sequence, u64(0))
	testing.expect_value(t, stamp1_p29.slot, u64(0))
	state2_p29, pos2_p29, dur2_p29, stamp2_p29, ok2_p29 := visual_snapshot(&h_p29, 4242)
	testing.expect(t, !ok2_p29 && state2_p29 == state1_p29 && pos2_p29 == pos1_p29 && dur2_p29 == dur1_p29)
	testing.expect(t, stamp2_p29.session_id == stamp1_p29.session_id && stamp2_p29.sequence == stamp1_p29.sequence && stamp2_p29.slot == stamp1_p29.slot)
	_, _, _, _, ok0_p29 := visual_snapshot(&h_p29, 0)
	testing.expect(t, !ok0_p29)
	copied_p29 := h_p29
	cstate_p29, cpos_p29, cdur_p29, cstamp_p29, cok_p29 := visual_snapshot(&copied_p29, 4242)
	testing.expect(t, !cok_p29)
	testing.expect_value(t, cstate_p29, r.Playback_State.Unloaded)
	testing.expect_value(t, cpos_p29, u64(0))
	testing.expect_value(t, cdur_p29, u64(0))
	testing.expect_value(t, cstamp_p29.slot, u64(0))
	testing.expect_value(t, h_p29.dec, d.initial_state())
	testing.expect(t, !h_p29.has_ticket)
	testing.expect_value(t, h_p29.sticky, re.Error.None)
}

// Allocation failure: the busy service refusal, nil-painter
// bind refusal, busy reconcile refusal, unknown-id visual
// snapshot and the eight-assignment publish count run under a
// zero-budget allocator with 0 allocation attempts and
// unchanged results. The host is fabricated under the real
// allocator first; assertions run after the restore.
@(test)
allocation_failure_seams_and_publish_count_p29 :: proc(t: ^testing.T) {
	panel_p29: re.Panel
	h_p29: Host
	if !directed_attach(t, &panel_p29, &h_p29, true) {return}
	defer {
		_ = close(&h_p29)
		_ = re.destroy(&panel_p29)
	}
	rend_p29: gpu.Renderer
	h_p29.busy = true
	k_p29 := p29_key()
	stale_p29 := p29_stale(k_p29)
	keys_p29 := [2]d.Key{k_p29, stale_p29}
	fa_p29 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p29 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p29}
	svc_p29 := service(&h_p29)
	bind_p29 := bind(&h_p29, nil, &rend_p29)
	rec_p29 := reconcile_demand(&h_p29)
	_, _, _, _, vis_p29 := visual_snapshot(&h_p29, 4242)
	pub_n_p29 := 0
	for combo_p29 in 0 ..< 8 {
		owner_p29 := keys_p29[(combo_p29 >> 0) & 1]
		supplied_p29 := keys_p29[(combo_p29 >> 1) & 1]
		live_p29 := keys_p29[(combo_p29 >> 2) & 1]
		if d.publish(owner_p29, supplied_p29, live_p29, .Succeeded, .Drained, true, true, true) {pub_n_p29 += 1}
	}
	context.allocator = old_p29
	h_p29.busy = false
	testing.expect_value(t, svc_p29, re.Error.Busy)
	testing.expect_value(t, bind_p29, re.Error.Invalid)
	testing.expect_value(t, rec_p29, re.Error.Busy)
	testing.expect(t, !vis_p29)
	testing.expect_value(t, pub_n_p29, 2)
	testing.expect_value(t, fa_p29.calls, 0)
	testing.expect_value(t, fa_p29.remaining, 0)
	testing.expect_value(t, h_p29.dec, d.initial_state())
}

// Replay: count folds over Drained observations that permute
// the supplied and live keys after an exact Success. Stream A
// probes with a stale-supplied Drained (no advance), then the
// exact Drained publishes exactly once. Stream B probes the
// same stale-supplied Drained, then an exact-supplied but
// stale-live Drained, which still retires via step (phase
// Gone) without publishing, so the later exact Drained is a
// no-op: one release, zero publications. Phases are asserted
// step by step with hand-derived literals.
@(test)
replay_permuted_drained_observations_p29 :: proc(t: ^testing.T) {
	k_p29 := p29_key()
	stale_p29 := p29_stale(k_p29)
	testing.expect_value(t, d.step(k_p29, k_p29, .Uncertain, .Success), d.Phase.Succeeded)
	testing.expect_value(t, d.step(k_p29, stale_p29, .Succeeded, .Drained), d.Phase.Succeeded)
	testing.expect_value(t, d.step(k_p29, k_p29, .Succeeded, .Drained), d.Phase.Gone)
	testing.expect_value(t, d.step(k_p29, k_p29, .Gone, .Drained), d.Phase.Gone)
	obs_a_p29 := []d.Observation{
		{key = k_p29, fact = .Success, live = k_p29, token = true, pass_ok = true, open_now = true},
		{key = stale_p29, fact = .Drained, live = k_p29, token = true, pass_ok = true, open_now = true},
		{key = k_p29, fact = .Drained, live = k_p29, token = true, pass_ok = true, open_now = true},
		{key = k_p29, fact = .Drained, live = k_p29, token = true, pass_ok = true, open_now = true},
	}
	ev_a_p29 := []d.Key_Event{
		{key = k_p29, fact = .Success},
		{key = stale_p29, fact = .Drained},
		{key = k_p29, fact = .Drained},
		{key = k_p29, fact = .Drained},
	}
	testing.expect_value(t, d.count_publications(k_p29, .Uncertain, obs_a_p29), 1)
	testing.expect_value(t, d.count_releases(k_p29, .Uncertain, ev_a_p29), 1)
	obs_b_p29 := []d.Observation{
		{key = k_p29, fact = .Success, live = k_p29, token = true, pass_ok = true, open_now = true},
		{key = stale_p29, fact = .Drained, live = k_p29, token = true, pass_ok = true, open_now = true},
		{key = k_p29, fact = .Drained, live = stale_p29, token = true, pass_ok = true, open_now = true},
		{key = k_p29, fact = .Drained, live = k_p29, token = true, pass_ok = true, open_now = true},
	}
	ev_b_p29 := []d.Key_Event{
		{key = k_p29, fact = .Success},
		{key = stale_p29, fact = .Drained},
		{key = k_p29, fact = .Drained},
		{key = k_p29, fact = .Drained},
	}
	testing.expect_value(t, d.count_publications(k_p29, .Uncertain, obs_b_p29), 0)
	testing.expect_value(t, d.count_releases(k_p29, .Uncertain, ev_b_p29), 1)
	// Owner-odd replay: no assignment with a stale owner ever
	// advances, so the same streams count zero throughout.
	testing.expect_value(t, d.count_publications(stale_p29, .Uncertain, obs_a_p29), 0)
	testing.expect_value(t, d.count_releases(stale_p29, .Uncertain, ev_a_p29), 0)
}
