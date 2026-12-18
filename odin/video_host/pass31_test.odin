#+build darwin
#+test
package video_host

// Independent tests, thirty-first pass (after the retry-31
// directed2 repairs in implementation.md: idle focus dispatch,
// execl-isolated permanent refusal, gt.wait before frame
// release): regression backstops and fresh coverage in every
// required category, over pure decisions only so the oracles
// stay independent of the host/GPU paths those repairs touched.
// Oracles are hand-derived from proofs/VideoHost.lean (advance
// table; publish = release from Succeeded with exact
// owner==supplied==live and all flags) and host.qnt
// (applyEvent/act); failures here indict production.

import "base:runtime"
import "core:testing"
import d "decisions"

@(private)
p31_key :: proc() -> d.Key {
	return {lifetime = 3101, surface = 3102, frame = 3103, batch = 3104, layout = 3105, damage = 3106, placements = 3107}
}

@(private)
p31_stale :: proc(k: d.Key) -> d.Key {
	out := k
	out.frame += 1
	return out
}

@(private)
p31_oracle_next :: proc(p: d.Phase, fact: d.Fact, stale: bool) -> d.Phase {
	if stale {return p}
	switch p {
	case .Recording:
		#partial switch fact {
		case .Authorize: return .Uncertain
		case .Abandon: return .Discarded
		case: return p
		}
	case .Uncertain:
		#partial switch fact {
		case .Abandon: return .Discarded
		case: return p
		}
	case .Idle, .Submitted, .Discarded, .Succeeded, .Failed, .Gone:
		return p
	}
	return p
}

// Numerical: counts over four hand-derived streams. A (from
// Uncertain): Authorize is a no-op there, Abandon discards,
// Drained releases without publishing: 1/0. B (from Submitted,
// success then drained, all flags): 1/1. C is B with the
// Drained token lost: 1/0. D interleaves stale Success/Drained
// probes (no advance, release unconsumed) before the exact
// pair: 1/1. Totals: exactly 4 releases, 2 publications.
@(test)
numerical_four_stream_count_totals_p31 :: proc(t: ^testing.T) {
	k_p31 := p31_key()
	s_p31 := p31_stale(k_p31)
	testing.expect(t, s_p31 != k_p31)
	testing.expect_value(t, d.step(k_p31, k_p31, .Uncertain, .Authorize), d.Phase.Uncertain)
	ev_a_p31 := []d.Key_Event{
		{key = k_p31, fact = .Authorize},
		{key = k_p31, fact = .Abandon},
		{key = k_p31, fact = .Drained},
	}
	obs_a_p31 := []d.Observation{
		{key = k_p31, fact = .Authorize, live = k_p31, token = true, pass_ok = true, open_now = true},
		{key = k_p31, fact = .Abandon, live = k_p31, token = true, pass_ok = true, open_now = true},
		{key = k_p31, fact = .Drained, live = k_p31, token = true, pass_ok = true, open_now = true},
	}
	ev_b_p31 := []d.Key_Event{
		{key = k_p31, fact = .Success},
		{key = k_p31, fact = .Drained},
	}
	obs_b_p31 := []d.Observation{
		{key = k_p31, fact = .Success, live = k_p31, token = true, pass_ok = true, open_now = true},
		{key = k_p31, fact = .Drained, live = k_p31, token = true, pass_ok = true, open_now = true},
	}
	obs_c_p31 := []d.Observation{
		{key = k_p31, fact = .Success, live = k_p31, token = true, pass_ok = true, open_now = true},
		{key = k_p31, fact = .Drained, live = k_p31, token = false, pass_ok = true, open_now = true},
	}
	ev_d_p31 := []d.Key_Event{
		{key = s_p31, fact = .Success},
		{key = k_p31, fact = .Success},
		{key = s_p31, fact = .Drained},
		{key = k_p31, fact = .Drained},
	}
	obs_d_p31 := []d.Observation{
		{key = s_p31, fact = .Success, live = k_p31, token = true, pass_ok = true, open_now = true},
		{key = k_p31, fact = .Success, live = k_p31, token = true, pass_ok = true, open_now = true},
		{key = s_p31, fact = .Drained, live = k_p31, token = true, pass_ok = true, open_now = true},
		{key = k_p31, fact = .Drained, live = k_p31, token = true, pass_ok = true, open_now = true},
	}
	rel_a_p31 := d.count_releases(k_p31, .Uncertain, ev_a_p31)
	pub_a_p31 := d.count_publications(k_p31, .Uncertain, obs_a_p31)
	rel_b_p31 := d.count_releases(k_p31, .Submitted, ev_b_p31)
	pub_b_p31 := d.count_publications(k_p31, .Submitted, obs_b_p31)
	rel_c_p31 := d.count_releases(k_p31, .Submitted, ev_b_p31)
	pub_c_p31 := d.count_publications(k_p31, .Submitted, obs_c_p31)
	rel_d_p31 := d.count_releases(k_p31, .Uncertain, ev_d_p31)
	pub_d_p31 := d.count_publications(k_p31, .Uncertain, obs_d_p31)
	testing.expect_value(t, rel_a_p31, 1)
	testing.expect_value(t, pub_a_p31, 0)
	testing.expect_value(t, rel_b_p31, 1)
	testing.expect_value(t, pub_b_p31, 1)
	testing.expect_value(t, rel_c_p31, 1)
	testing.expect_value(t, pub_c_p31, 0)
	testing.expect_value(t, rel_d_p31, 1)
	testing.expect_value(t, pub_d_p31, 1)
	testing.expect_value(t, rel_a_p31 + rel_b_p31 + rel_c_p31 + rel_d_p31, 4)
	testing.expect_value(t, pub_a_p31 + pub_b_p31 + pub_c_p31 + pub_d_p31, 2)
}

// Counterexample: every length-6 sequence over the three-symbol
// alphabet {exact Authorize, exact Abandon, stale Authorize}
// from every start phase (3^6 x 8 = 5832 sequences) against an
// independent restatement of the Lean advance table for the
// Authorize/Abandon facts. No Drained fact exists in the
// alphabet, so Gone is unreachable and both counts are 0 for
// every sequence; Recording witnesses reach both Uncertain and
// Discarded, and Gone never appears as a final phase.
@(test)
counterexample_length6_authorize_abandon_alphabet_p31 :: proc(t: ^testing.T) {
	k_p31 := p31_key()
	s_p31 := p31_stale(k_p31)
	phases_p31 := [8]d.Phase{.Idle, .Recording, .Uncertain, .Submitted, .Discarded, .Succeeded, .Failed, .Gone}
	saw_uncertain_p31 := false
	saw_discarded_p31 := false
	for start_p31 in phases_p31 {
		for seq_p31 in 0 ..< 729 {
			syms_p31: [6]int
			evs_p31: [6]d.Key_Event
			obss_p31: [6]d.Observation
			rem_p31 := seq_p31
			for ix_p31 in 0 ..< 6 {
				sym_p31 := rem_p31 % 3
				rem_p31 /= 3
				syms_p31[ix_p31] = sym_p31
				supplied_p31 := k_p31
				fact_p31 := d.Fact.Authorize
				if sym_p31 == 1 {
					fact_p31 = .Abandon
				} else if sym_p31 == 2 {
					supplied_p31 = s_p31
				}
				evs_p31[ix_p31] = {key = supplied_p31, fact = fact_p31}
				obss_p31[ix_p31] = {key = supplied_p31, fact = fact_p31, live = k_p31, token = true, pass_ok = true, open_now = true}
			}
			oracle_p31 := start_p31
			prod_p31 := start_p31
			for ix_p31 in 0 ..< 6 {
				sym_p31 := syms_p31[ix_p31]
				fact_p31 := d.Fact.Authorize
				if sym_p31 == 1 {fact_p31 = .Abandon}
				oracle_p31 = p31_oracle_next(oracle_p31, fact_p31, sym_p31 == 2)
				prod_p31 = d.step(k_p31, evs_p31[ix_p31].key, prod_p31, evs_p31[ix_p31].fact)
				testing.expect_value(t, prod_p31, oracle_p31)
			}
			testing.expect(t, start_p31 == .Gone || oracle_p31 != .Gone)
			testing.expect_value(t, d.count_releases(k_p31, start_p31, evs_p31[:]), 0)
			testing.expect_value(t, d.count_publications(k_p31, start_p31, obss_p31[:]), 0)
			if start_p31 == .Recording && oracle_p31 == .Uncertain {saw_uncertain_p31 = true}
			if start_p31 == .Recording && oracle_p31 == .Discarded {saw_discarded_p31 = true}
		}
	}
	testing.expect(t, saw_uncertain_p31)
	testing.expect(t, saw_discarded_p31)
}

// Allocation failure: the two-episode protocol walk (discard
// episode releases once unpublished; second episode publishes
// exactly once) and the stream-A/D count folds run under a
// zero-budget allocator with 0 allocation attempts and
// unchanged whole-State results. Assertions run after the real
// allocator is restored.
@(test)
allocation_failure_two_episode_walk_p31 :: proc(t: ^testing.T) {
	k_p31 := p31_key()
	s_p31 := p31_stale(k_p31)
	ev_d_p31 := []d.Key_Event{
		{key = s_p31, fact = .Success},
		{key = k_p31, fact = .Success},
		{key = s_p31, fact = .Drained},
		{key = k_p31, fact = .Drained},
	}
	fa_p31 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p31 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p31}
	st_p31 := d.initial_state()
	acc_b1_p31, pub_b1_p31 := d.apply_event(&st_p31, .Begin, 0, 0, true)
	acc_a1_p31, _ := d.apply_event(&st_p31, .Authorize, 1, 0, true)
	acc_d1_p31, _ := d.apply_event(&st_p31, .Discard, 1, 0, true)
	acc_dr1_p31, pub_dr1_p31 := d.apply_event(&st_p31, .Drained, 1, 0, true)
	mid_p31 := st_p31
	acc_b2_p31, _ := d.apply_event(&st_p31, .Begin, 0, 0, true)
	acc_a2_p31, _ := d.apply_event(&st_p31, .Authorize, 2, 0, true)
	acc_s2_p31, _ := d.apply_event(&st_p31, .Success, 2, 0, true)
	acc_dr2_p31, pub_dr2_p31 := d.apply_event(&st_p31, .Drained, 2, 0, true)
	rel_d_p31 := d.count_releases(k_p31, .Uncertain, ev_d_p31)
	context.allocator = old_p31
	testing.expect(t, acc_b1_p31 && acc_a1_p31 && acc_d1_p31 && acc_dr1_p31 && acc_b2_p31 && acc_a2_p31 && acc_s2_p31 && acc_dr2_p31)
	testing.expect(t, !pub_b1_p31 && !pub_dr1_p31 && pub_dr2_p31)
	testing.expect_value(t, mid_p31, d.State{phase = 7, serial = 1, seq = 1, submitted = 0, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 1, outcome = 4})
	testing.expect_value(t, st_p31, d.State{phase = 7, serial = 2, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 2, creates = 2, outcome = 5})
	testing.expect_value(t, rel_d_p31, 1)
	testing.expect_value(t, fa_p31.calls, 0)
	testing.expect_value(t, fa_p31.remaining, 0)
}

// Ownership: two protocol machines interleaved step by step
// stay fully independent. A publishes (direct success from
// Uncertain, good transfer); B faults, discards and quarantines
// (pinned), so its Drained is refused state-identical and a
// repeated Quarantine is a no-op. A's later stale-serial
// Success on the retired machine changes nothing, and B's
// quarantine never touches A's counters, token or outcome.
@(test)
ownership_interleaved_two_machines_p31 :: proc(t: ^testing.T) {
	a_p31 := d.initial_state()
	b_p31 := d.initial_state()
	_, _ = d.apply_event(&a_p31, .Begin, 0, 0, true)
	_, _ = d.apply_event(&b_p31, .Begin, 0, 0, true)
	_, _ = d.apply_event(&a_p31, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&b_p31, .Authorize, 1, 0, true)
	acc_as_p31, _ := d.apply_event(&a_p31, .Success, 1, 0, true)
	acc_bf_p31, _ := d.apply_event(&b_p31, .Fault, 1, 0, true)
	acc_ad_p31, pub_ad_p31 := d.apply_event(&a_p31, .Drained, 1, 0, true)
	_, _ = d.apply_event(&b_p31, .Discard, 1, 0, true)
	acc_bq_p31, _ := d.apply_event(&b_p31, .Quarantine, 1, 0, true)
	pre_b_p31 := b_p31
	acc_bd_p31, pub_bd_p31 := d.apply_event(&b_p31, .Drained, 1, 0, true)
	acc_bq2_p31, _ := d.apply_event(&b_p31, .Quarantine, 1, 0, true)
	pre_a_p31 := a_p31
	acc_as2_p31, pub_as2_p31 := d.apply_event(&a_p31, .Success, 99, 0, true)
	testing.expect(t, acc_as_p31 && acc_bf_p31 && acc_ad_p31 && acc_bq_p31)
	testing.expect(t, pub_ad_p31 && !pub_bd_p31 && !pub_as2_p31)
	testing.expect(t, !acc_bd_p31 && !acc_bq2_p31 && !acc_as2_p31)
	testing.expect_value(t, b_p31, pre_b_p31)
	testing.expect_value(t, a_p31, pre_a_p31)
	testing.expect_value(t, a_p31, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
	testing.expect_value(t, b_p31, d.State{phase = 4, serial = 1, seq = 1, submitted = 0, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, pinned = true, releases = 0, creates = 1, outcome = 4})
}

// Replay: a lost-transfer episode (Submit good=false, then
// Success retains the stored false token) releases exactly
// once on Drained without publishing, whole-State literal;
// the next Begin reuses seq = submitted+1 = 2 and its direct
// success publishes exactly once. Every step is accepted;
// only the final Drained pulses.
@(test)
replay_lost_transfer_then_publish_p31 :: proc(t: ^testing.T) {
	st_p31 := d.initial_state()
	acc1_p31, pub1_p31 := d.apply_event(&st_p31, .Begin, 0, 0, true)
	acc2_p31, pub2_p31 := d.apply_event(&st_p31, .Authorize, 1, 0, true)
	acc3_p31, pub3_p31 := d.apply_event(&st_p31, .Submit, 1, 0, false)
	acc4_p31, pub4_p31 := d.apply_event(&st_p31, .Success, 1, 0, true)
	acc5_p31, pub5_p31 := d.apply_event(&st_p31, .Drained, 1, 0, true)
	mid_p31 := st_p31
	acc6_p31, pub6_p31 := d.apply_event(&st_p31, .Begin, 0, 0, true)
	acc7_p31, _ := d.apply_event(&st_p31, .Authorize, 2, 0, true)
	acc8_p31, _ := d.apply_event(&st_p31, .Success, 2, 0, true)
	acc9_p31, pub9_p31 := d.apply_event(&st_p31, .Drained, 2, 0, true)
	testing.expect(t, acc1_p31 && acc2_p31 && acc3_p31 && acc4_p31 && acc5_p31 && acc6_p31 && acc7_p31 && acc8_p31 && acc9_p31)
	testing.expect(t, !pub1_p31 && !pub2_p31 && !pub3_p31 && !pub4_p31 && !pub5_p31 && !pub6_p31 && pub9_p31)
	testing.expect_value(t, mid_p31, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 1, creates = 1, outcome = 5})
	testing.expect_value(t, st_p31, d.State{phase = 7, serial = 2, seq = 2, submitted = 2, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 2, creates = 2, outcome = 5})
}
