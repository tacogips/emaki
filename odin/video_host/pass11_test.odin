#+build darwin
#+test
package video_host

// Independent tests, eleventh pass (after the retry-10 repairs):
// the finish_retired surface-freshness gate as an exact numerical
// axis (live_key preserves the captured surface, so the explicit
// live_surface == key.surface gate is the only surface veto), a
// close-timing counterexample search against a restated oracle
// (a publication strictly before the first Close is permitted; at
// or after Close it is not), the ad_on_service zero-action refusal
// regression (every refused offer returns the zero Service_Action,
// never the caller's raw Down), the same seams under a zero-budget
// allocator, and a whole-State replay pinning publish-before-close
// against close-before-drain. Expected values are hand-derived
// from proofs/VideoHost.lean, host.qnt and design.md; failures
// here indict production, not this file.

import "base:runtime"
import "core:math"
import "core:testing"
import d "decisions"
import re "../rich_editor"

// Numerical: with every other gate held exact, finish_retired
// publishes iff live_surface == key.surface (22). The Lean publish
// predicate over live_key is true for every surface offset because
// live_key preserves the captured surface, so the veto comes only
// from the explicit retirement gate. Layout/damage offsets veto
// through live_key itself (publish predicate false). Every case
// releases exactly once with no preserved error.
@(test)
numerical_finish_retired_surface_gate_p11 :: proc(t: ^testing.T) {
	offsets := [6]u64{22, 23, 21, 0, max(u64), 44}
	for oi in 0 ..< 6 {
		h: Host
		rv_succeeded_host(&h)
		h.live_surface = offsets[oi]
		lk := live_key(&h)
		testing.expect_value(t, lk.surface, u64(22))
		testing.expect_value(t, lk.layout, u64(55))
		testing.expect_value(t, lk.damage, u64(66))
		testing.expect(t, d.publish(h.key, h.key, lk, .Succeeded, .Drained, true, true, true))
		res := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
		want_pub := offsets[oi] == 22
		testing.expect(t, res.retired)
		testing.expect(t, res.publish == want_pub)
		testing.expect_value(t, res.err, re.Error.None)
		testing.expect_value(t, h.dec.releases, 1)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
		testing.expect(t, h.last.publish == want_pub)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		h.live_layout = 56
		testing.expect(t, !d.publish(h.key, h.key, live_key(&h), .Succeeded, .Drained, true, true, true))
		res := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
		testing.expect(t, res.retired && !res.publish)
		testing.expect_value(t, h.dec.releases, 1)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		h.live_damage = 67
		testing.expect(t, !d.publish(h.key, h.key, live_key(&h), .Succeeded, .Drained, true, true, true))
		res := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
		testing.expect(t, res.retired && !res.publish)
		testing.expect_value(t, h.dec.releases, 1)
	}
}

// Counterexample: every length-5 sequence over {Close, Success,
// Drained} from Uncertain and Succeeded starts, compared per step
// against the host.qnt published characterization restated here
// (a drained step publishes iff the pre-step was a terminal
// succeeded attempt holding the token, with no veto and fresh
// counters; good=true keeps the veto unchanged). A pulse is
// permitted only strictly before the first Close; closing never
// clears; releases and publications stay bounded at one.
@(test)
counterexample_close_timing_oracle_p11 :: proc(t: ^testing.T) {
	ops := [3]d.Op{.Close, .Success, .Drained}
	pub_before_close := 0
	release_unpublished := 0
	for start_kind in 1 ..< 4 {
		if start_kind == 2 {continue} // Uncertain (1) and Succeeded (3)
		for code in 0 ..< 243 {
			digits: [5]int
			tmp := code
			for pos in 0 ..< 5 {
				digits[pos] = tmp % 3
				tmp /= 3
			}
			s := rv_start_state(start_kind)
			pubs := 0
			pub_step := -1
			close_step := -1
			for step_i in 0 ..< 5 {
				op := ops[digits[step_i]]
				pre := s
				want_pub := op == .Drained && pre.phase >= 4 && pre.phase < 7 && !pre.pinned &&
					pre.outcome == 5 && pre.token && !pre.veto && !pre.closing &&
					pre.layout == pre.saved_layout && pre.damage == pre.saved_damage &&
					pre.surface == pre.saved_surface
				if op == .Close && close_step < 0 {
					close_step = step_i
				}
				_, published := d.apply_event(&s, op, 1, 0, true)
				testing.expect(t, published == want_pub)
				if pre.closing {
					testing.expect(t, s.closing)
				}
				if published {
					pubs += 1
					if pub_step < 0 {
						pub_step = step_i
					}
				}
				testing.expect(t, pubs <= 1)
				testing.expect(t, s.releases <= 1)
			}
			if pubs == 1 {
				testing.expect(t, close_step < 0 || pub_step < close_step)
				if close_step >= 0 {
					pub_before_close += 1
				}
			}
			if pubs == 0 && s.releases == 1 && close_step >= 0 {
				release_unpublished += 1
			}
		}
	}
	testing.expect(t, pub_before_close > 0)
	testing.expect(t, release_unpublished > 0)
}

@(private)
P11_Svc :: struct {
	mode: int, // 0 NaN Continue, 1 Inf Down, 2 unknown kind, 3 Down miss,
	           // 4 Down with NaN y, 5 valid Continue, 6 valid Close
}

@(private)
p11_service_cb :: proc(user: rawptr, view: re.Service_View) -> re.Service_Action {
	ctx := (^P11_Svc)(user)
	switch ctx.mode {
	case 0:
		return {kind = .Continue, x = math.nan_f64(), y = 0}
	case 1:
		return {kind = .Down, x = math.inf_f64(1), y = 0}
	case 2:
		return {kind = re.Service_Action_Kind(99), x = 3, y = 4}
	case 3:
		return {kind = .Down, x = 1e6, y = 1e6}
	case 4:
		return {kind = .Down, x = 1, y = math.nan_f64()}
	case 5:
		return {kind = .Continue, x = 3, y = 4}
	case 6:
		return {kind = .Close, x = -1.5, y = 2.5}
	}
	return {kind = .Continue}
}

// Ownership regression (retry-10): every refused service offer —
// non-finite coordinates on any kind, an unknown kind, or a Down
// that misses validation — returns the zero Service_Action (kind
// Continue, x == y == 0) with .Invalid, never the caller's raw
// action, and both busy guards are restored. Valid Continue and
// Close offers return the caller's action verbatim with .None.
@(test)
ownership_ad_on_service_zero_action_p11 :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, true) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	for mode in 0 ..< 5 {
		ctx := P11_Svc{mode = mode}
		h.service_cb = p11_service_cb
		h.service_user = &ctx
		act, err := ad_on_service(&h, 7)
		testing.expect_value(t, err, re.Error.Invalid)
		testing.expect_value(t, act, re.Service_Action{})
		testing.expect(t, !h.busy)
		testing.expect_value(t, panel.busy, 0)
	}
	{
		ctx := P11_Svc{mode = 5}
		h.service_cb = p11_service_cb
		h.service_user = &ctx
		act, err := ad_on_service(&h, 7)
		testing.expect_value(t, err, re.Error.None)
		testing.expect_value(t, act, re.Service_Action{kind = .Continue, x = 3, y = 4})
	}
	{
		ctx := P11_Svc{mode = 6}
		h.service_cb = p11_service_cb
		h.service_user = &ctx
		act, err := ad_on_service(&h, 7)
		testing.expect_value(t, err, re.Error.None)
		testing.expect_value(t, act, re.Service_Action{kind = .Close, x = -1.5, y = 2.5})
		testing.expect(t, !h.busy)
		testing.expect_value(t, panel.busy, 0)
	}
}

// Allocation failure: the surface-gate retirement matrix (exact,
// surface-moved, layout-moved) and the ad_on_service refusal and
// valid-Continue paths run under a zero-budget allocator with
// zero allocation attempts and exact results. Assertions run
// after the real allocator is restored.
@(test)
allocation_failure_surface_and_service_p11 :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, true) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	exact_h: Host
	rv_succeeded_host(&exact_h)
	surf_h: Host
	rv_succeeded_host(&surf_h)
	surf_h.live_surface = 23
	lay_h: Host
	rv_succeeded_host(&lay_h)
	lay_h.live_layout = 56
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	res_exact := finish_retired(&exact_h, rv_report(&exact_h, .Ok, true), true, true)
	res_surf := finish_retired(&surf_h, rv_report(&surf_h, .Ok, true), true, true)
	res_lay := finish_retired(&lay_h, rv_report(&lay_h, .Ok, true), true, true)
	ctx_nan := P11_Svc{mode = 0}
	h.service_cb = p11_service_cb
	h.service_user = &ctx_nan
	act_nan, err_nan := ad_on_service(&h, 7)
	ctx_ok := P11_Svc{mode = 5}
	h.service_user = &ctx_ok
	act_ok, err_ok := ad_on_service(&h, 7)
	context.allocator = old
	testing.expect(t, res_exact.retired && res_exact.publish)
	testing.expect(t, res_surf.retired && !res_surf.publish)
	testing.expect(t, res_lay.retired && !res_lay.publish)
	testing.expect_value(t, res_exact.err, re.Error.None)
	testing.expect_value(t, exact_h.dec.releases, 1)
	testing.expect_value(t, surf_h.dec.releases, 1)
	testing.expect_value(t, lay_h.dec.releases, 1)
	testing.expect_value(t, err_nan, re.Error.Invalid)
	testing.expect_value(t, act_nan, re.Service_Action{})
	testing.expect_value(t, err_ok, re.Error.None)
	testing.expect_value(t, act_ok, re.Service_Action{kind = .Continue, x = 3, y = 4})
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

@(private)
p11_succeeded_state :: proc() -> d.State {
	s := d.initial_state()
	_, _ = d.apply_event(&s, .Begin, 0, 0, true)
	_, _ = d.apply_event(&s, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s, .Submit, 1, 0, true)
	_, _ = d.apply_event(&s, .Success, 1, 0, true)
	return s
}

// Replay: publish-before-close and close-before-drain reach the
// identical whole State; only the drained step's published pulse
// differs. After the pre-close drain publishes, Close latches and
// a further Begin is refused state-identical. At the production
// seam the same timing holds through finish_retired: closing
// before retirement releases unpublished with no error, while a
// publication already recorded stays in the stored last frame.
@(test)
replay_close_timing_whole_state_p11 :: proc(t: ^testing.T) {
	want_final := d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, token = true, releases = 1, creates = 1, outcome = 5}
	sa := p11_succeeded_state()
	testing.expect_value(t, sa.phase, int(d.Phase.Succeeded))
	acc_a, pub_a := d.apply_event(&sa, .Drained, 1, 0, true)
	testing.expect(t, acc_a && pub_a)
	acc_ca, _ := d.apply_event(&sa, .Close, 0, 0, true)
	testing.expect(t, acc_ca && sa.closing)
	pre_a := sa
	acc_ba, _ := d.apply_event(&sa, .Begin, 0, 0, true)
	testing.expect(t, !acc_ba)
	testing.expect_value(t, sa, pre_a)
	testing.expect_value(t, sa, want_final)
	sb := p11_succeeded_state()
	acc_cb, _ := d.apply_event(&sb, .Close, 0, 0, true)
	testing.expect(t, acc_cb && sb.closing)
	acc_b, pub_b := d.apply_event(&sb, .Drained, 1, 0, true)
	testing.expect(t, acc_b && !pub_b)
	testing.expect_value(t, sb, want_final)
	testing.expect_value(t, sb, sa)
	{
		h: Host
		rv_succeeded_host(&h)
		_, _ = d.apply_event(&h.dec, .Close, 0, 0, true)
		res := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
		testing.expect(t, res.retired && !res.publish)
		testing.expect_value(t, res.err, re.Error.None)
		testing.expect_value(t, h.dec.releases, 1)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
		testing.expect(t, h.dec.closing && !h.last.publish)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		res := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
		testing.expect(t, res.retired && res.publish)
		_, _ = d.apply_event(&h.dec, .Close, 0, 0, true)
		testing.expect(t, h.dec.closing)
		testing.expect(t, h.last.publish)
		testing.expect_value(t, h.dec.releases, 1)
	}
}
