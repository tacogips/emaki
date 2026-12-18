#+build darwin
#+test
package video_host

// Independent tests, fifteenth pass (after the retry-15 consumer
// occluder repair): a depth-seven mixed supplied/live counterexample
// against the oracle folds, a whole-State closing-Recording replay,
// the drive_encode guard matrix on an attached host, the same guards
// under a zero-budget allocator, and the ad_observe wrapper/internal
// stale-ticket identity. The retry-15 consumer failure (the occluder
// trial scrolled the video slot off-frame) lives in the separate
// consumer main package and is exercised only by the verify step's
// offscreen/live consumer runs. Expected values are hand-derived
// from proofs/VideoHost.lean, host.qnt, rich_editor/ordered.odin and
// the production signatures in host.odin/observe.odin; failures here
// indict production.

import "base:runtime"
import "core:testing"
import d "decisions"
import re "../rich_editor"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"

// Counterexample: every length-7 sequence over a four-symbol alphabet
// (exact Success; exact Drained with exact live; exact Drained with
// stale live; stale-supplied Drained with exact live) from every
// start phase, all flags true, against the literal-table oracle
// folds. Releases are bounded at one (zero from Idle/Gone) and
// publications never exceed releases; release, publication and
// release-without-publication witnesses all occur.
@(test)
counterexample_length7_mixed_live_flags_p15 :: proc(t: ^testing.T) {
	k := indep_key()
	stale := indep_flip(k, 6)
	facts := [4]d.Fact{.Success, .Drained, .Drained, .Drained}
	supplied_stale := [4]bool{false, false, false, true}
	live_stale := [4]bool{false, false, true, false}
	saw_rel := false
	saw_pub := false
	saw_rel_unpub := false
	for start in 0 ..< 8 {
		for code in 0 ..< 16384 {
			digits: [7]int
			tmp := code
			for pos in 0 ..< 7 {
				digits[pos] = tmp % 4
				tmp /= 4
			}
			ev: [7]d.Key_Event
			obs: [7]d.Observation
			for pos in 0 ..< 7 {
				sym := digits[pos]
				supplied := stale if supplied_stale[sym] else k
				live := stale if live_stale[sym] else k
				ev[pos] = {key = supplied, fact = facts[sym]}
				obs[pos] = {key = supplied, fact = facts[sym], live = live, token = true, pass_ok = true, open_now = true}
			}
			want_rel, want_pub := indep_oracle_counts(k, start, ev[:], obs[:])
			testing.expect_value(t, d.count_releases(k, d.Phase(start), ev[:]), want_rel)
			testing.expect_value(t, d.count_publications(k, d.Phase(start), obs[:]), want_pub)
			testing.expect(t, want_rel <= (0 if start == 0 || start == 7 else 1))
			testing.expect(t, want_pub <= want_rel)
			if want_rel > 0 {saw_rel = true}
			if want_pub > 0 {saw_pub = true}
			if want_rel > 0 && want_pub == 0 {saw_rel_unpub = true}
		}
	}
	testing.expect(t, saw_rel && saw_pub && saw_rel_unpub)
}

// Replay: closing while Recording freezes the global counters and
// refused begins, authorize under closing latches the veto without
// advancing, a pre-terminal drain is refused state-identical, and
// discard/drain still release exactly once unpublished. Whole-State
// literal at the end, hand-derived from host.qnt applyEvent.
@(test)
replay_closing_recording_global_ops_p15 :: proc(t: ^testing.T) {
	s := d.initial_state()
	acc_b, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, acc_b)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, creates = 1})
	acc_c, _ := d.apply_event(&s, .Close, 999, 5, true)
	testing.expect(t, acc_c && s.closing)
	before := s
	acc_c2, _ := d.apply_event(&s, .Close, 999, 5, true)
	testing.expect(t, !acc_c2)
	testing.expect_value(t, s, before)
	acc_b2, _ := d.apply_event(&s, .Begin, 999, 5, true)
	testing.expect(t, !acc_b2)
	testing.expect_value(t, s, before)
	acc_e, _ := d.apply_event(&s, .Edit, 999, 5, true)
	testing.expect(t, !acc_e)
	acc_se, _ := d.apply_event(&s, .Seek, 999, 5, true)
	testing.expect(t, !acc_se)
	acc_r, _ := d.apply_event(&s, .Resize, 999, 5, true)
	testing.expect(t, !acc_r)
	testing.expect_value(t, s, before)
	// Authorize with the exact serial while closing: not fresh, so
	// the veto latches and the phase stays Recording.
	acc_a, pub_a := d.apply_event(&s, .Authorize, 1, 0, true)
	testing.expect(t, acc_a && !pub_a)
	testing.expect(t, s.veto)
	testing.expect_value(t, s.phase, int(d.Phase.Recording))
	// A drain from Recording is refused state-identical.
	mid := s
	acc_d0, pub_d0 := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, !acc_d0 && !pub_d0)
	testing.expect_value(t, s, mid)
	acc_d1, pub_d1 := d.apply_event(&s, .Discard, 1, 0, true)
	testing.expect(t, acc_d1 && !pub_d1)
	testing.expect_value(t, s.phase, int(d.Phase.Discarded))
	testing.expect_value(t, s.outcome, 4)
	acc_d2, pub_d2 := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, acc_d2 && !pub_d2)
	testing.expect_value(t, s, d.State{phase = 7, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, veto = true, releases = 1, creates = 1, outcome = 4})
	testing.expect(t, !d.fresh(s))
	acc_d3, _ := d.apply_event(&s, .Drained, 1, 0, true)
	testing.expect(t, !acc_d3)
}

// Numerical: the drive_encode guard matrix on a genuinely attached
// host (directed_attach), rows in production guard order: unattached
// and nil command/pass are Invalid, host/panel busy are Busy, an
// uninitialised or closed composer (or a nil renderer) is Closed, an
// occupied or decisions-active attempt is Busy, a saturated offscreen
// incarnation counter is Overflow with the counter unchanged, and an
// unfocused panel whose layout is not current is Stale. Every refusal
// returns the zero ticket and installs no ticket.
@(test)
numerical_drive_encode_guard_matrix_p15 :: proc(t: ^testing.T) {
	cmd_p15: gpu.Command
	pass_p15: gpu.Pass
	rend_p15: gpu.Renderer
	zero_h_p15: Host
	tk_z, ready_z, err_z := drive_encode(&zero_h_p15, &cmd_p15, &pass_p15, {640, 480}, {640, 480}, rp.Media_Provider{})
	testing.expect_value(t, err_z, re.Error.Invalid)
	testing.expect_value(t, tk_z, re.Frame_Ticket{})
	testing.expect(t, !ready_z)
	panel_p15: re.Panel
	h_p15: Host
	if !directed_attach(t, &panel_p15, &h_p15, true) {return}
	defer {
		_ = close(&h_p15)
		_ = re.destroy(&panel_p15)
	}
	testing.expect(t, re.state(&panel_p15).current)
	reset_p15 :: proc(h: ^Host, rend: ^gpu.Renderer) {
		h.busy = false
		h.composer_inited = false
		h.composer_closed = false
		h.renderer = rend
		h.has_ticket = false
		h.ticket = {}
		h.dec = d.initial_state()
		h.off_inc = 0
		h.off_seq = 0
		h.off_rev = 0
	}
	mk_p15 :: proc(t: ^testing.T, h: ^Host, cmd: ^gpu.Command, pass: ^gpu.Pass, want: re.Error) {
		tk, ready, err := drive_encode(h, cmd, pass, {640, 480}, {640, 480}, rp.Media_Provider{})
		testing.expect_value(t, err, want)
		testing.expect_value(t, tk, re.Frame_Ticket{})
		testing.expect(t, !ready)
	}
	mk_p15(t, &h_p15, nil, &pass_p15, .Invalid)
	mk_p15(t, &h_p15, &cmd_p15, nil, .Invalid)
	h_p15.busy = true
	mk_p15(t, &h_p15, &cmd_p15, &pass_p15, .Busy)
	h_p15.busy = false
	panel_p15.busy = 1
	mk_p15(t, &h_p15, &cmd_p15, &pass_p15, .Busy)
	panel_p15.busy = 0
	mk_p15(t, &h_p15, &cmd_p15, &pass_p15, .Closed)
	h_p15.composer_inited = true
	h_p15.composer_closed = true
	h_p15.renderer = &rend_p15
	mk_p15(t, &h_p15, &cmd_p15, &pass_p15, .Closed)
	reset_p15(&h_p15, nil)
	h_p15.composer_inited = true
	mk_p15(t, &h_p15, &cmd_p15, &pass_p15, .Closed)
	reset_p15(&h_p15, &rend_p15)
	h_p15.composer_inited = true
	h_p15.has_ticket = true
	mk_p15(t, &h_p15, &cmd_p15, &pass_p15, .Busy)
	reset_p15(&h_p15, &rend_p15)
	h_p15.composer_inited = true
	_, _ = d.apply_event(&h_p15.dec, .Begin, 1, 0, true)
	testing.expect(t, d.active(h_p15.dec))
	mk_p15(t, &h_p15, &cmd_p15, &pass_p15, .Busy)
	reset_p15(&h_p15, &rend_p15)
	h_p15.composer_inited = true
	h_p15.off_inc = max(u64)
	mk_p15(t, &h_p15, &cmd_p15, &pass_p15, .Overflow)
	testing.expect_value(t, h_p15.off_inc, max(u64))
	testing.expect(t, !h_p15.has_ticket)
	// Stale row on a second, unfocused panel with no layout taken.
	panel2_p15: re.Panel
	h2_p15: Host
	if !directed_attach(t, &panel2_p15, &h2_p15, false) {return}
	defer {
		_ = close(&h2_p15)
		_ = re.destroy(&panel2_p15)
	}
	if !testing.expect(t, !re.state(&panel2_p15).current) {return}
	h2_p15.composer_inited = true
	h2_p15.renderer = &rend_p15
	mk_p15(t, &h2_p15, &cmd_p15, &pass_p15, .Stale)
	testing.expect(t, !h2_p15.has_ticket)
}

// Allocation failure: the attached-host drive_encode guards (nil
// command, busy, panel busy, uninitialised composer, occupied
// attempt) plus the busy drive_authorize/drive_observe guards refuse
// before any allocation attempt under a zero-budget allocator. The
// host is attached under the real allocator first; assertions run
// after it is restored.
@(test)
allocation_failure_drive_encode_guards_p15 :: proc(t: ^testing.T) {
	panel_p15: re.Panel
	h_p15: Host
	if !directed_attach(t, &panel_p15, &h_p15, true) {return}
	defer {
		_ = close(&h_p15)
		_ = re.destroy(&panel_p15)
	}
	cmd_p15: gpu.Command
	pass_p15: gpu.Pass
	rend_p15: gpu.Renderer
	fa_p15 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p15 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p15}
	_, _, err_nil_p15 := drive_encode(&h_p15, nil, &pass_p15, {640, 480}, {640, 480}, rp.Media_Provider{})
	h_p15.busy = true
	_, _, err_busy_p15 := drive_encode(&h_p15, &cmd_p15, &pass_p15, {640, 480}, {640, 480}, rp.Media_Provider{})
	err_auth_p15 := drive_authorize(&h_p15, re.Frame_Ticket{})
	obs_busy_p15 := drive_observe(&h_p15, re.Frame_Ticket{}, .Retry)
	h_p15.busy = false
	panel_p15.busy = 1
	_, _, err_panel_p15 := drive_encode(&h_p15, &cmd_p15, &pass_p15, {640, 480}, {640, 480}, rp.Media_Provider{})
	panel_p15.busy = 0
	_, _, err_closed_p15 := drive_encode(&h_p15, &cmd_p15, &pass_p15, {640, 480}, {640, 480}, rp.Media_Provider{})
	h_p15.composer_inited = true
	h_p15.renderer = &rend_p15
	h_p15.has_ticket = true
	_, _, err_occ_p15 := drive_encode(&h_p15, &cmd_p15, &pass_p15, {640, 480}, {640, 480}, rp.Media_Provider{})
	h_p15.has_ticket = false
	context.allocator = old_p15
	testing.expect_value(t, err_nil_p15, re.Error.Invalid)
	testing.expect_value(t, err_busy_p15, re.Error.Busy)
	testing.expect_value(t, err_auth_p15, re.Error.Invalid)
	testing.expect_value(t, obs_busy_p15.err, re.Error.Invalid)
	testing.expect(t, !obs_busy_p15.retired && !obs_busy_p15.publish)
	testing.expect_value(t, err_panel_p15, re.Error.Busy)
	testing.expect_value(t, err_closed_p15, re.Error.Closed)
	testing.expect_value(t, err_occ_p15, re.Error.Busy)
	testing.expect_value(t, fa_p15.calls, 0)
	testing.expect_value(t, fa_p15.remaining, 0)
	testing.expect(t, !h_p15.has_ticket)
	testing.expect_value(t, h_p15.dec.phase, int(d.Phase.Idle))
}

// Ownership: the stale-ticket identity at the observe seam. The
// internal entry refuses a wrong ticket, a ticketless host and a nil
// host with Stale before update_live or any save, leaving decisions,
// live counters, ticket occupancy and sticky identical. The delegate
// wrapper refuses nil and copied hosts with Invalid instead, while
// the internal entry on a copied host with the exact ticket reaches
// the phase gate (Discard from Succeeded is Invalid) with the
// decisions state likewise untouched; the original stays intact.
@(test)
ownership_ad_observe_stale_ticket_p15 :: proc(t: ^testing.T) {
	h_p15: Host
	rv_succeeded_host(&h_p15)
	dec_before_p15 := h_p15.dec
	last_before_p15 := h_p15.last
	wrong_p15 := h_p15.ticket
	wrong_p15.seq = 999
	res_wrong_p15 := ad_observe_internal(&h_p15, wrong_p15, .Discard, h_p15.ticket.metrics, true, false, 999, 888, 777)
	testing.expect_value(t, res_wrong_p15.err, re.Error.Stale)
	testing.expect(t, !res_wrong_p15.retired && !res_wrong_p15.publish)
	testing.expect_value(t, h_p15.dec, dec_before_p15)
	testing.expect_value(t, h_p15.last, last_before_p15)
	testing.expect_value(t, h_p15.live_layout, u64(55))
	testing.expect_value(t, h_p15.live_damage, u64(66))
	testing.expect_value(t, h_p15.live_surface, u64(22))
	testing.expect(t, h_p15.has_ticket)
	testing.expect_value(t, h_p15.sticky, re.Error.None)
	// The wrapper passes the Stale refusal through for a genuine host.
	res_wrap_p15 := ad_observe(&h_p15, wrong_p15, .Discard, h_p15.ticket.metrics, true, false, 999, 888, 777)
	testing.expect_value(t, res_wrap_p15.err, re.Error.Stale)
	testing.expect_value(t, h_p15.dec, dec_before_p15)
	// A ticketless host refuses Stale even for the zero ticket.
	nt_p15: Host
	nt_p15.self = &nt_p15
	res_nt_p15 := ad_observe_internal(&nt_p15, re.Frame_Ticket{}, .Retry, window.Metrics{}, false, false, 0, 0, 0)
	testing.expect_value(t, res_nt_p15.err, re.Error.Stale)
	testing.expect_value(t, nt_p15.dec, d.State{})
	testing.expect(t, !nt_p15.has_ticket)
	// A nil internal host is Stale; a nil wrapper user is Invalid.
	res_nil_p15 := ad_observe_internal(nil, re.Frame_Ticket{}, .Retry, window.Metrics{}, false, false, 0, 0, 0)
	testing.expect_value(t, res_nil_p15.err, re.Error.Stale)
	res_wraynil_p15 := ad_observe(nil, h_p15.ticket, .Discard, h_p15.ticket.metrics, false, false, 0, 0, 0)
	testing.expect_value(t, res_wraynil_p15.err, re.Error.Invalid)
	// A copied host is Invalid at the wrapper and never reaches the
	// internal phase gate through it.
	copied_p15 := h_p15
	res_copied_p15 := ad_observe(&copied_p15, h_p15.ticket, .Discard, h_p15.ticket.metrics, true, false, 55, 66, 22)
	testing.expect_value(t, res_copied_p15.err, re.Error.Invalid)
	testing.expect_value(t, copied_p15.dec, dec_before_p15)
	// The internal entry itself performs no self check: on the copy
	// with the exact ticket and unchanged counters it reaches the
	// Discard phase gate and refuses Invalid, decisions identical.
	res_cint_p15 := ad_observe_internal(&copied_p15, h_p15.ticket, .Discard, h_p15.ticket.metrics, true, false, 55, 66, 22)
	testing.expect_value(t, res_cint_p15.err, re.Error.Invalid)
	testing.expect(t, !res_cint_p15.retired && !res_cint_p15.publish)
	testing.expect_value(t, copied_p15.dec, dec_before_p15)
	testing.expect_value(t, copied_p15.live_layout, u64(55))
	testing.expect_value(t, copied_p15.live_damage, u64(66))
	testing.expect_value(t, copied_p15.live_surface, u64(22))
	// The original host is untouched by every refusal above.
	testing.expect_value(t, h_p15.dec, dec_before_p15)
	testing.expect(t, h_p15.has_ticket)
	testing.expect_value(t, h_p15.sticky, re.Error.None)
}
