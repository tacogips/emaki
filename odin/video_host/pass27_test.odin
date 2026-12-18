#+build darwin
#+test
package video_host

// Independent tests, twenty-seventh pass (after the retry-26
// directed2 syntax repair): the drive_encode guard precedence and
// the off_seq/off_rev saturation rows no earlier pass combined; the
// ad_authorize_internal freshness veto axes and exact-commit row,
// which had no direct test at all; the same seams under a
// zero-budget allocator; make_authority/ad_current, ad_snapshot and
// ad_paint ownership gates, likewise previously untested directly;
// and a whole-State replay of three authorize-veto episodes. The
// retry-26 failure was a declaration syntax error in the separate
// directed2 test file, already repaired by the implement step and
// exercised only by the verify step's test compile. Oracles are
// hand-derived from host.qnt applyEvent, proofs/VideoHost.lean,
// design.md and the production guard order in host.odin/adapter.odin;
// failures here indict production, not this file.

import "base:runtime"
import "core:testing"
import d "decisions"
import re "../rich_editor"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"

// Numerical: drive_encode guard precedence when several refusal
// conditions hold at once, in production order (Invalid nil/unattached,
// then busy Busy, then composer/renderer Closed, then occupied Busy,
// then unfocused Stale, then counter Overflow), plus the off_seq and
// off_rev saturation rows (only off_inc was pinned before). Every
// refusal returns the zero ticket, ready=false, counters unchanged.
@(test)
numerical_drive_encode_precedence_overflow_p27 :: proc(t: ^testing.T) {
	cmd_p27: gpu.Command
	pass_p27: gpu.Pass
	rend_p27: gpu.Renderer
	panel_p27: re.Panel
	h_p27: Host
	if !directed_attach(t, &panel_p27, &h_p27, true) {return}
	defer {
		_ = close(&h_p27)
		_ = re.destroy(&panel_p27)
	}
	reset_p27 :: proc(h: ^Host, rend: ^gpu.Renderer) {
		h.busy = false
		h.composer_inited = true
		h.composer_closed = false
		h.renderer = rend
		h.has_ticket = false
		h.ticket = {}
		h.dec = d.initial_state()
		h.off_inc = 0
		h.off_seq = 0
		h.off_rev = 0
	}
	mk_p27 :: proc(t: ^testing.T, h: ^Host, cmd: ^gpu.Command, pass: ^gpu.Pass, want: re.Error) {
		tk, ready, err := drive_encode(h, cmd, pass, {640, 480}, {640, 480}, rp.Media_Provider{})
		testing.expect_value(t, err, want)
		testing.expect_value(t, tk, re.Frame_Ticket{})
		testing.expect(t, !ready)
	}
	// Invalid (nil command) beats Busy and Closed together.
	reset_p27(&h_p27, &rend_p27)
	h_p27.busy = true
	h_p27.composer_inited = false
	mk_p27(t, &h_p27, nil, &pass_p27, .Invalid)
	// Busy (host) beats Closed; Busy (panel) beats Closed.
	mk_p27(t, &h_p27, &cmd_p27, &pass_p27, .Busy)
	h_p27.busy = false
	panel_p27.busy = 1
	mk_p27(t, &h_p27, &cmd_p27, &pass_p27, .Busy)
	panel_p27.busy = 0
	// Closed (uninitialised, or nil renderer) beats occupied Busy.
	h_p27.has_ticket = true
	mk_p27(t, &h_p27, &cmd_p27, &pass_p27, .Closed)
	reset_p27(&h_p27, nil)
	h_p27.has_ticket = true
	mk_p27(t, &h_p27, &cmd_p27, &pass_p27, .Closed)
	// Occupied Busy beats Overflow (saturated incarnation present).
	reset_p27(&h_p27, &rend_p27)
	h_p27.has_ticket = true
	h_p27.off_inc = max(u64)
	mk_p27(t, &h_p27, &cmd_p27, &pass_p27, .Busy)
	// Each saturated counter alone is Overflow, nothing moves.
	reset_p27(&h_p27, &rend_p27)
	h_p27.off_seq = max(u32)
	mk_p27(t, &h_p27, &cmd_p27, &pass_p27, .Overflow)
	testing.expect(t, h_p27.off_inc == 0 && h_p27.off_seq == max(u32) && h_p27.off_rev == 0)
	reset_p27(&h_p27, &rend_p27)
	h_p27.off_rev = max(u64)
	mk_p27(t, &h_p27, &cmd_p27, &pass_p27, .Overflow)
	testing.expect(t, h_p27.off_inc == 0 && h_p27.off_seq == 0 && h_p27.off_rev == max(u64))
	reset_p27(&h_p27, &rend_p27)
	h_p27.off_inc = max(u64)
	h_p27.off_seq = max(u32)
	h_p27.off_rev = max(u64)
	mk_p27(t, &h_p27, &cmd_p27, &pass_p27, .Overflow)
	testing.expect(t, h_p27.off_inc == max(u64) && h_p27.off_seq == max(u32) && h_p27.off_rev == max(u64))
	testing.expect(t, !h_p27.has_ticket)
	// Occupied Busy and unfocused Stale both beat Overflow; Stale
	// itself is only reached with a free, saturated host.
	panel2_p27: re.Panel
	h2_p27: Host
	if !directed_attach(t, &panel2_p27, &h2_p27, false) {return}
	defer {
		_ = close(&h2_p27)
		_ = re.destroy(&panel2_p27)
	}
	if !testing.expect(t, !re.state(&panel2_p27).current) {return}
	reset_p27(&h2_p27, &rend_p27)
	h2_p27.has_ticket = true
	h2_p27.off_inc = max(u64)
	mk_p27(t, &h2_p27, &cmd_p27, &pass_p27, .Busy)
	reset_p27(&h2_p27, &rend_p27)
	h2_p27.off_inc = max(u64)
	mk_p27(t, &h2_p27, &cmd_p27, &pass_p27, .Stale)
	testing.expect_value(t, h2_p27.off_inc, max(u64))
	testing.expect(t, !h2_p27.has_ticket)
}

// Fabricate an attached host occupying one Recording attempt for the
// authorize seam: decisions at Begin (serial 1, counters 1/1/1 saved
// 1/1/1), ticket layout/damage 1/1 with surface_epoch 7 and the
// panel's own metrics, live counters already at the authorize args
// (1/1/7) so update_live alone moves nothing, freeze_ok set, sticky
// preset .GPU and last.err preset .Overflow as sentinels.
@(private)
p27_authorize_host :: proc(t: ^testing.T, panel: ^re.Panel, h: ^Host) -> bool {
	if !directed_attach(t, panel, h, true) {return false}
	_, _ = d.apply_event(&h.dec, .Begin, 999, 5, true)
	h.ticket = {run = 1, slot = 0, inc = 1, seq = 1, surface_epoch = 7, metrics = panel.vp.metrics, active = true, layout = 1, damage = 1}
	h.has_ticket = true
	h.live_layout = 1
	h.live_damage = 1
	h.live_surface = 7
	h.freeze_ok = true
	h.frozen_count = 0
	h.sticky = .GPU
	h.last = {}
	h.last.err = .Overflow
	return true
}

@(private)
p27_recording_vetoed :: proc() -> d.State {
	return {phase = 1, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1}
}

// Counterexample: ad_authorize_internal vetoes with .Stale on each
// single freshness axis (caller metrics_stale, surface mismatch,
// ticket metrics_stale, panel metrics mismatch, panel busy, failed
// freeze, media closing, decisions closing, counter drift, stale
// frozen resident): the veto latches through Authorize(false), the
// phase stays Recording, preset sticky/last sentinels are preserved
// (no save_last on veto rows), and one differing only in metrics
// revision falls through to authorize_commit, whose zero-composer
// Owner refusal surfaces as .Invalid with sticky/save_last written.
// Pre-gates refuse Stale (wrong/absent ticket) or Invalid (wrong
// phase) before update_live, decisions and live counters identical.
@(test)
counterexample_authorize_veto_axes_p27 :: proc(t: ^testing.T) {
	for case_ix in 0 ..< 11 {
		panel_p27: re.Panel
		h_p27: Host
		if !p27_authorize_host(t, &panel_p27, &h_p27) {return}
		surface_now: u64 = 7
		metrics_stale := false
		layout_now: u64 = 1
		switch case_ix {
		case 0:
			metrics_stale = true
		case 1:
			surface_now = 8
			h_p27.live_surface = 8
		case 2:
			h_p27.ticket.metrics_stale = true
		case 3:
			h_p27.ticket.metrics.width += 1
		case 4:
			panel_p27.busy = 1
		case 5:
			h_p27.freeze_ok = false
		case 6:
			h_p27.media.closing = true
		case 7:
			h_p27.dec.closing = true
		case 8:
			layout_now = 2
		case 9:
			h_p27.frozen[0] = {slot = 0, id = 42, layout = 999}
			h_p27.frozen_count = 1
		case 10:
			h_p27.ticket.metrics.revision = panel_p27.vp.metrics.revision + 99
		case:
		}
		tk_p27 := h_p27.ticket
		err_p27 := ad_authorize_internal(&h_p27, &tk_p27, surface_now, metrics_stale, layout_now, 1)
		if case_ix == 10 {
			// Exact row: every gate passes (revision is zeroed out
			// of the metrics comparison), authorize_commit refuses
			// the zero composer as Owner -> Invalid, sticky and
			// last are written through save_last.
			testing.expect_value(t, err_p27, re.Error.Invalid)
			testing.expect_value(t, h_p27.sticky, re.Error.Invalid)
			testing.expect_value(t, h_p27.last.err, re.Error.Invalid)
			testing.expect(t, !h_p27.last.publish)
			testing.expect_value(t, h_p27.dec, p27_recording_vetoed())
		} else {
			testing.expect_value(t, err_p27, re.Error.Stale)
			testing.expect_value(t, h_p27.sticky, re.Error.GPU)
			testing.expect_value(t, h_p27.last.err, re.Error.Overflow)
			want_dec := p27_recording_vetoed()
			if case_ix == 6 || case_ix == 7 {
				want_dec.closing = true
			}
			if case_ix == 8 {
				want_dec.layout = 2
				want_dec.damage = 2
			}
			testing.expect_value(t, h_p27.dec, want_dec)
		}
		panel_p27.busy = 0
		_ = close(&h_p27)
		_ = re.destroy(&panel_p27)
	}
	// Pre-gate rows on one fabricated host.
	panel_p27: re.Panel
	h_p27: Host
	if !p27_authorize_host(t, &panel_p27, &h_p27) {return}
	defer {
		_ = close(&h_p27)
		_ = re.destroy(&panel_p27)
	}
	before_p27 := h_p27.dec
	wrong_p27 := h_p27.ticket
	wrong_p27.seq = 999
	testing.expect_value(t, ad_authorize_internal(&h_p27, &wrong_p27, 8, true, 99, 99), re.Error.Stale)
	testing.expect_value(t, h_p27.dec, before_p27)
	testing.expect(t, h_p27.live_layout == 1 && h_p27.live_damage == 1 && h_p27.live_surface == 7)
	testing.expect_value(t, h_p27.sticky, re.Error.GPU)
	tk_p27 := h_p27.ticket
	h_p27.has_ticket = false
	testing.expect_value(t, ad_authorize_internal(&h_p27, &tk_p27, 7, false, 1, 1), re.Error.Stale)
	testing.expect_value(t, h_p27.dec, before_p27)
	h_p27.has_ticket = true
	testing.expect_value(t, ad_authorize_internal(nil, &tk_p27, 7, false, 1, 1), re.Error.Stale)
	// Wrong phase: after a good Authorize the attempt is Uncertain
	// and the seam refuses Invalid before update_live.
	_, _ = d.apply_event(&h_p27.dec, .Authorize, 1, 0, true)
	uncertain_p27 := h_p27.dec
	testing.expect_value(t, uncertain_p27.phase, int(d.Phase.Uncertain))
	testing.expect_value(t, ad_authorize_internal(&h_p27, &tk_p27, 8, true, 99, 99), re.Error.Invalid)
	testing.expect_value(t, h_p27.dec, uncertain_p27)
	testing.expect(t, h_p27.live_layout == 1 && h_p27.live_damage == 1 && h_p27.live_surface == 7)
	// The delegate wrapper refuses nil and copied hosts Invalid.
	testing.expect_value(t, ad_authorize(nil, &tk_p27, 7, false, 1, 1), re.Error.Invalid)
	copied_p27 := h_p27
	testing.expect_value(t, ad_authorize(rawptr(&copied_p27), &tk_p27, 7, false, 1, 1), re.Error.Invalid)
	testing.expect_value(t, h_p27.dec, uncertain_p27)
}

// Allocation failure: an authorize veto row, the exact-commit row,
// ad_current on the exact ticket, and the ad_paint Poster-miss /
// default-stage / nil-encoder rows run under a zero-budget allocator
// with 0 allocation attempts and unchanged results. The host is
// fabricated under the real allocator first; assertions run after
// the restore.
@(test)
allocation_failure_authorize_current_paint_p27 :: proc(t: ^testing.T) {
	panel_p27: re.Panel
	h_p27: Host
	if !p27_authorize_host(t, &panel_p27, &h_p27) {return}
	defer {
		_ = close(&h_p27)
		_ = re.destroy(&panel_p27)
	}
	h_p27.ticket.layout = re.layout_generation(&panel_p27)
	h_p27.ticket.damage = re.state(&panel_p27).generation
	enc_p27: gpu.Encoder
	rend_p27: gpu.Renderer
	h_p27.renderer = &rend_p27
	tk_p27 := h_p27.ticket
	fa_p27 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p27 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p27}
	err_veto_p27 := ad_authorize_internal(&h_p27, &tk_p27, 7, true, 1, 1)
	err_exact_p27 := ad_authorize_internal(&h_p27, &tk_p27, 7, false, 1, 1)
	cur_p27 := ad_current(rawptr(&h_p27), rawptr(&panel_p27), h_p27.attach_lifetime, h_p27.ticket.layout, h_p27.ticket.damage)
	panel_p27.busy = 1
	paint_poster_p27 := ad_paint(&h_p27, &enc_p27, .Poster, {id = 4242}, {})
	paint_default_p27 := ad_paint(&h_p27, &enc_p27, .None, {id = 4242}, {})
	paint_nil_p27 := ad_paint(&h_p27, nil, .Poster, {id = 4242}, {})
	panel_p27.busy = 0
	context.allocator = old_p27
	testing.expect_value(t, err_veto_p27, re.Error.Stale)
	testing.expect_value(t, err_exact_p27, re.Error.Invalid)
	testing.expect_value(t, h_p27.sticky, re.Error.Invalid)
	testing.expect(t, cur_p27 && paint_poster_p27 && paint_default_p27 && !paint_nil_p27)
	testing.expect_value(t, fa_p27.calls, 0)
	testing.expect_value(t, fa_p27.remaining, 0)
}

// Ownership: make_authority copies host/layout/damage as values while
// its current callback re-reads the live host/ticket; ad_current
// fails closed on nil/copied user, wrong panel, host, layout or
// damage, either closing flag, layout beyond damage, and a
// non-current panel. ad_snapshot clears freeze state on a genuine
// host outside the busy pass and is a no-op for copied/nil hosts;
// ad_paint gates on encoder, renderer, copied host and panel busy.
@(test)
ownership_authority_snapshot_and_paint_p27 :: proc(t: ^testing.T) {
	panel_p27: re.Panel
	h_p27: Host
	if !directed_attach(t, &panel_p27, &h_p27, true) {return}
	defer {
		_ = close(&h_p27)
		_ = re.destroy(&panel_p27)
	}
	layout_p27 := re.layout_generation(&panel_p27)
	damage_p27 := re.state(&panel_p27).generation
	testing.expect(t, layout_p27 != 0 && layout_p27 <= damage_p27)
	h_p27.ticket.layout = layout_p27
	h_p27.ticket.damage = damage_p27
	auth_p27 := make_authority(&h_p27)
	testing.expect_value(t, auth_p27.host, h_p27.attach_lifetime)
	testing.expect_value(t, auth_p27.layout, layout_p27)
	testing.expect_value(t, auth_p27.damage, damage_p27)
	testing.expect(t, auth_p27.panel == rawptr(&panel_p27) && auth_p27.user == rawptr(&h_p27))
	testing.expect(t, auth_p27.current(auth_p27.user, auth_p27.panel, auth_p27.host, layout_p27, damage_p27))
	other_p27: re.Panel
	copied_p27 := h_p27
	testing.expect(t, !ad_current(nil, rawptr(&panel_p27), auth_p27.host, layout_p27, damage_p27))
	testing.expect(t, !ad_current(rawptr(&copied_p27), rawptr(&panel_p27), auth_p27.host, layout_p27, damage_p27))
	testing.expect(t, !ad_current(rawptr(&h_p27), rawptr(&other_p27), auth_p27.host, layout_p27, damage_p27))
	testing.expect(t, !ad_current(rawptr(&h_p27), rawptr(&panel_p27), auth_p27.host + 1, layout_p27, damage_p27))
	testing.expect(t, !ad_current(rawptr(&h_p27), rawptr(&panel_p27), auth_p27.host, layout_p27 + 1, damage_p27))
	testing.expect(t, !ad_current(rawptr(&h_p27), rawptr(&panel_p27), auth_p27.host, layout_p27, damage_p27 + 1))
	h_p27.media.closing = true
	testing.expect(t, !auth_p27.current(auth_p27.user, auth_p27.panel, auth_p27.host, layout_p27, damage_p27))
	h_p27.media.closing = false
	h_p27.dec.closing = true
	testing.expect(t, !auth_p27.current(auth_p27.user, auth_p27.panel, auth_p27.host, layout_p27, damage_p27))
	h_p27.dec.closing = false
	// Layout beyond damage fails even when both match the ticket.
	h_p27.ticket.layout = damage_p27 + 1
	testing.expect(t, !auth_p27.current(auth_p27.user, auth_p27.panel, auth_p27.host, damage_p27 + 1, damage_p27))
	h_p27.ticket.layout = layout_p27
	// The authority fields are value copies; the callback re-reads
	// the ticket, so mutating it revokes the same authority call.
	h_p27.ticket.layout = layout_p27 + 1
	testing.expect_value(t, auth_p27.layout, layout_p27)
	testing.expect(t, !auth_p27.current(auth_p27.user, auth_p27.panel, auth_p27.host, layout_p27, damage_p27))
	h_p27.ticket.layout = layout_p27
	testing.expect(t, auth_p27.current(auth_p27.user, auth_p27.panel, auth_p27.host, layout_p27, damage_p27))
	// A non-current panel never reports current.
	panel2_p27: re.Panel
	h2_p27: Host
	if !directed_attach(t, &panel2_p27, &h2_p27, false) {return}
	defer {
		_ = close(&h2_p27)
		_ = re.destroy(&panel2_p27)
	}
	h2_p27.ticket.layout = re.layout_generation(&panel2_p27)
	h2_p27.ticket.damage = re.state(&panel2_p27).generation
	auth2_p27 := make_authority(&h2_p27)
	testing.expect(t, !auth2_p27.current(auth2_p27.user, auth2_p27.panel, auth2_p27.host, auth2_p27.layout, auth2_p27.damage))
	// ad_snapshot: genuine host outside the busy pass is cleared;
	// copied and nil hosts are untouched no-ops.
	h_p27.freeze_ok = true
	h_p27.frozen_count = 2
	ad_snapshot(&h_p27)
	testing.expect(t, !h_p27.freeze_ok && h_p27.frozen_count == 0)
	h_p27.freeze_ok = true
	h_p27.frozen_count = 1
	panel_p27.busy = 2
	ad_snapshot(&h_p27)
	testing.expect(t, !h_p27.freeze_ok && h_p27.frozen_count == 0)
	panel_p27.busy = 0
	copied_p27.freeze_ok = true
	copied_p27.frozen_count = 2
	ad_snapshot(&copied_p27)
	testing.expect(t, copied_p27.freeze_ok && copied_p27.frozen_count == 2)
	ad_snapshot(nil)
	// ad_paint gates: panel busy, encoder, renderer, copied, nil.
	enc_p27: gpu.Encoder
	rend_p27: gpu.Renderer
	h_p27.renderer = &rend_p27
	req_p27 := rp.Media_Request{id = 4242}
	testing.expect(t, !ad_paint(&h_p27, &enc_p27, .Poster, req_p27, {}))
	panel_p27.busy = 1
	testing.expect(t, ad_paint(&h_p27, &enc_p27, .Poster, req_p27, {}))
	testing.expect(t, !ad_paint(&h_p27, nil, .Poster, req_p27, {}))
	testing.expect(t, !ad_paint(&copied_p27, &enc_p27, .Poster, req_p27, {}))
	testing.expect(t, !ad_paint(nil, &enc_p27, .Poster, req_p27, {}))
	h_p27.renderer = nil
	testing.expect(t, !ad_paint(&h_p27, &enc_p27, .Poster, req_p27, {}))
	h_p27.renderer = &rend_p27
	panel_p27.busy = 0
	testing.expect(t, h_p27.frozen_count == 0)
}

// Replay: three authorize-veto episodes on one host seam, drained
// between episodes at the decisions level. Episode 1 vetoes on
// caller metrics_stale; episode 2 on surface mismatch (live surface
// pre-tracked to the arg so no Resize fires); episode 3 on layout
// drift (Edit moves layout/damage 1->2 before the veto). Each drain
// releases exactly once unpublished (outcome 4, submitted never
// stamped so seq stays 1), serial/creates advance per episode, and
// the final whole State is hand-derived.
@(test)
replay_authorize_veto_episodes_p27 :: proc(t: ^testing.T) {
	panel_p27: re.Panel
	h_p27: Host
	if !p27_authorize_host(t, &panel_p27, &h_p27) {return}
	defer {
		_ = close(&h_p27)
		_ = re.destroy(&panel_p27)
	}
	tk_p27 := h_p27.ticket
	testing.expect_value(t, ad_authorize_internal(&h_p27, &tk_p27, 7, true, 1, 1), re.Error.Stale)
	testing.expect_value(t, h_p27.dec, p27_recording_vetoed())
	_, _ = d.apply_event(&h_p27.dec, .Discard, 1, 0, true)
	acc_d1_p27, pub_d1_p27 := d.apply_event(&h_p27.dec, .Drained, 1, 0, true)
	testing.expect(t, acc_d1_p27 && !pub_d1_p27)
	testing.expect_value(t, h_p27.dec, d.State{phase = 7, serial = 1, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 1, creates = 1, outcome = 4})
	acc_b2_p27, _ := d.apply_event(&h_p27.dec, .Begin, 999, 5, true)
	testing.expect(t, acc_b2_p27)
	testing.expect_value(t, h_p27.dec, d.State{phase = 1, serial = 2, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 2})
	h_p27.live_surface = 8
	testing.expect_value(t, ad_authorize_internal(&h_p27, &tk_p27, 8, false, 1, 1), re.Error.Stale)
	testing.expect_value(t, h_p27.dec, d.State{phase = 1, serial = 2, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 1, creates = 2})
	_, _ = d.apply_event(&h_p27.dec, .Discard, 2, 0, true)
	acc_d2_p27, pub_d2_p27 := d.apply_event(&h_p27.dec, .Drained, 2, 0, true)
	testing.expect(t, acc_d2_p27 && !pub_d2_p27)
	acc_b3_p27, _ := d.apply_event(&h_p27.dec, .Begin, 999, 5, true)
	testing.expect(t, acc_b3_p27)
	h_p27.live_surface = 7
	testing.expect_value(t, ad_authorize_internal(&h_p27, &tk_p27, 7, false, 2, 1), re.Error.Stale)
	testing.expect_value(t, h_p27.dec, d.State{phase = 1, serial = 3, seq = 1, layout = 2, damage = 2, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 2, creates = 3})
	testing.expect_value(t, h_p27.live_layout, u64(2))
	_, _ = d.apply_event(&h_p27.dec, .Discard, 3, 0, true)
	acc_d3_p27, pub_d3_p27 := d.apply_event(&h_p27.dec, .Drained, 3, 0, true)
	testing.expect(t, acc_d3_p27 && !pub_d3_p27)
	testing.expect_value(t, h_p27.dec, d.State{phase = 7, serial = 3, seq = 1, layout = 2, damage = 2, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 3, creates = 3, outcome = 4})
}
