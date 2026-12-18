#+build darwin
#+test
package video_host

// Independent tests for the review-repair branches (review.md groups
// 1, 3 and 4): the finish_retired publication conjunction over every
// gate combination, primary-error preservation, non-release refusals,
// report verification, update_live counter coupling, last_frame
// authority axes, close interleavings, zero-budget allocation, and a
// two-episode retirement replay. Expected values are hand-derived
// from proofs/VideoHost.lean (publish/release/admitDrain), host.qnt
// (applyEvent published pulse), and design.md; failures here indict
// production, not this file.

import "base:runtime"
import "core:testing"
import d "decisions"
import re "../rich_editor"
import vp "../video_pass"
import pb "../../vendor/gekko/pixel_buffer"

@(private)
rv_key :: proc() -> d.Key {
	return {lifetime = 11, surface = 22, frame = 33, batch = 44, layout = 55, damage = 66, placements = 77}
}

// Fabricate an occupied host whose decisions machine sits in the
// terminal Succeeded phase with the token held, on the exact key.
@(private)
rv_succeeded_host :: proc(h: ^Host) {
	h.self = h
	h.has_ticket = true
	h.ticket = {run = 1, slot = 0, inc = 1, seq = 1, layout = 55, damage = 66}
	h.key = rv_key()
	h.has_key = true
	h.live_layout = 55
	h.live_damage = 66
	h.live_surface = 22
	h.dec = d.initial_state()
	_, _ = d.apply_event(&h.dec, .Begin, 1, 0, true)
	h.dec.layout = 55
	h.dec.damage = 66
	h.dec.surface = 22
	h.dec.saved_layout = 55
	h.dec.saved_damage = 66
	h.dec.saved_surface = 22
	_, _ = d.apply_event(&h.dec, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&h.dec, .Submit, 1, 0, true)
	_, _ = d.apply_event(&h.dec, .Success, 1, 0, true)
	h.transfer_ok = true
	h.terminal_ok = true
}

@(private)
rv_report :: proc(h: ^Host, status: pb.Status, publish: bool) -> vp.Report {
	return {
		key = h.rec_key,
		command = h.rec_command,
		accepted = true,
		retired = true,
		publish = publish,
		status = status,
	}
}

// Counterexample: finish_retired on a verified, retired, Succeeded
// report publishes iff every gate holds at once (pass_ok, fresh_now,
// report publish, token held, exact live key on layout/damage/
// surface, and neither closing flag). It releases exactly once in
// every combination and never preserves a spurious error.
@(test)
counterexample_finish_retired_publish_iff_rv :: proc(t: ^testing.T) {
	for flags in 0 ..< 256 {
		pass_ok := flags % 2 == 1
		fresh_now := (flags / 2) % 2 == 1
		rpub := (flags / 4) % 2 == 1
		token_bad := (flags / 8) % 2 == 1
		live_kind := (flags / 16) % 4 // 0 exact, 1 layout, 2 damage, 3 surface
		closing_kind := (flags / 64) % 4 // 0 none, 1 dec, 2 media, 3 both
		h: Host
		rv_succeeded_host(&h)
		if token_bad {
			h.dec.token = false
		}
		if closing_kind == 1 || closing_kind == 3 {
			h.dec.closing = true
		}
		if closing_kind == 2 || closing_kind == 3 {
			h.media.closing = true
		}
		switch live_kind {
		case 1:
			h.live_layout += 1
		case 2:
			h.live_damage += 1
		case 3:
			h.live_surface += 1
		}
		r := rv_report(&h, .Ok, rpub)
		res := finish_retired(&h, r, pass_ok, fresh_now)
		want_pub := pass_ok && fresh_now && rpub && !token_bad && live_kind == 0 && closing_kind == 0
		testing.expect(t, res.retired)
		testing.expect(t, res.publish == want_pub)
		testing.expect_value(t, res.err, re.Error.None)
		testing.expect_value(t, h.dec.releases, 1)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
		testing.expect_value(t, h.sticky, re.Error.None)
		testing.expect(t, h.last.publish == want_pub)
		testing.expect(t, !h.has_ticket)
	}
}

// Numerical: the primary failure survives retirement unpublished in
// each form — sticky GPU, a GPU_Error report status with no sticky,
// and a failed transfer with a sticky Paint — each releasing once.
@(test)
numerical_finish_retired_error_preservation_rv :: proc(t: ^testing.T) {
	for variant in 0 ..< 3 {
		h: Host
		rv_succeeded_host(&h)
		want_err := re.Error.None
		status := pb.Status.Ok
		switch variant {
		case 0:
			h.sticky = .GPU
			want_err = .GPU
		case 1:
			status = .GPU_Error
			want_err = .GPU
		case 2:
			h.transfer_ok = false
			h.sticky = .Paint
			want_err = .Paint
		}
		r := rv_report(&h, status, true)
		res := finish_retired(&h, r, true, true)
		testing.expect(t, res.retired && !res.publish)
		testing.expect_value(t, res.err, want_err)
		testing.expect_value(t, h.dec.releases, 1)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
		testing.expect_value(t, h.sticky, want_err)
		testing.expect_value(t, h.last.err, want_err)
		testing.expect(t, !h.last.publish)
	}
}

// Numerical: the three non-release refusals leave the attempt
// occupied with zero releases — a verified report that did not
// retire, a pinned attempt refused by admitDrain, and a
// non-terminal phase whose drained fact cannot release.
@(test)
numerical_finish_retired_nonrelease_gates_rv :: proc(t: ^testing.T) {
	{
		h: Host
		rv_succeeded_host(&h)
		r := rv_report(&h, .Ok, true)
		r.retired = false
		res := finish_retired(&h, r, true, true)
		testing.expect(t, !res.retired && !res.publish)
		testing.expect_value(t, res.err, re.Error.None)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Succeeded))
		testing.expect_value(t, h.dec.releases, 0)
		testing.expect(t, h.has_ticket)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		h.dec.pinned = true
		r := rv_report(&h, .Ok, true)
		res := finish_retired(&h, r, true, true)
		testing.expect(t, !res.retired && !res.publish)
		testing.expect_value(t, res.err, re.Error.Paint)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Succeeded))
		testing.expect_value(t, h.dec.releases, 0)
		testing.expect(t, h.dec.pinned && h.dec.veto)
		testing.expect_value(t, h.sticky, re.Error.Paint)
		testing.expect(t, h.has_ticket)
	}
	{
		h: Host
		rv_succeeded_host(&h)
		h.dec.phase = int(d.Phase.Recording)
		r := rv_report(&h, .Ok, true)
		res := finish_retired(&h, r, true, true)
		testing.expect(t, !res.retired && !res.publish)
		testing.expect_value(t, res.err, re.Error.Paint)
		testing.expect_value(t, h.dec.phase, int(d.Phase.Recording))
		testing.expect_value(t, h.dec.releases, 0)
		// Fault/Quarantine cannot fire from Recording, so neither
		// veto nor pinned is latched by this refusal.
		testing.expect(t, !h.dec.veto && !h.dec.pinned)
		testing.expect(t, h.has_ticket)
	}
}

// Ownership: report_verified accepts only the exact triple
// (accepted, key, command). Each single-field deviation — including
// the all-zero report against a zero record key — is rejected as
// evidence, and finish_retired preserves a pre-existing sticky
// error instead of overwriting it on such a refusal.
@(test)
ownership_report_verified_matrix_rv :: proc(t: ^testing.T) {
	h: Host
	rv_succeeded_host(&h)
	exact := rv_report(&h, .Ok, true)
	testing.expect(t, report_verified(&h, exact))
	bad_accepted := exact
	bad_accepted.accepted = false
	testing.expect(t, !report_verified(&h, bad_accepted))
	bad_key := exact
	bad_key.key.host += 1
	testing.expect(t, !report_verified(&h, bad_key))
	bad_batch := exact
	bad_batch.key.command += 1
	testing.expect(t, !report_verified(&h, bad_batch))
	bad_cmd := exact
	bad_cmd.command += 1
	testing.expect(t, !report_verified(&h, bad_cmd))
	testing.expect(t, !report_verified(&h, vp.Report{}))
	{
		h2: Host
		rv_succeeded_host(&h2)
		r2 := rv_report(&h2, .Ok, true)
		r2.accepted = false
		res2 := finish_retired(&h2, r2, true, true)
		testing.expect(t, !res2.retired && !res2.publish)
		testing.expect_value(t, res2.err, re.Error.Paint)
		testing.expect_value(t, h2.dec.phase, int(d.Phase.Succeeded))
		testing.expect_value(t, h2.dec.releases, 0)
		testing.expect(t, h2.has_ticket)
	}
	{
		h3: Host
		rv_succeeded_host(&h3)
		h3.sticky = .GPU
		r3 := rv_report(&h3, .Ok, true)
		r3.key.host += 1
		res3 := finish_retired(&h3, r3, true, true)
		testing.expect(t, !res3.retired && !res3.publish)
		testing.expect_value(t, res3.err, re.Error.GPU)
		testing.expect_value(t, h3.sticky, re.Error.GPU)
		testing.expect_value(t, h3.dec.releases, 0)
	}
}

// Ownership: update_live drives the verified counter events instead
// of overwriting — Edit moves layout+damage together (and wins over
// Seek when both moved), Seek moves damage only, Resize moves
// surface only, and once closing is synced the machine refuses all
// further movement while the live fields still track the caller.
@(test)
ownership_update_live_counter_events_rv :: proc(t: ^testing.T) {
	{
		h: Host
		h.dec = d.initial_state()
		h.live_layout = 1
		h.live_damage = 1
		h.live_surface = 1
		pre := h.dec
		update_live(&h, 1, 1, 1)
		testing.expect_value(t, h.dec, pre)
	}
	{
		h: Host
		h.dec = d.initial_state()
		h.dec.saved_layout = 1
		h.dec.saved_damage = 1
		h.dec.saved_surface = 1
		h.live_layout = 1
		h.live_damage = 1
		h.live_surface = 1
		update_live(&h, 2, 1, 1)
		testing.expect_value(t, h.dec.layout, 2)
		testing.expect_value(t, h.dec.damage, 2)
		testing.expect_value(t, h.dec.surface, 1)
		testing.expect(t, !d.fresh(h.dec))
	}
	{
		h: Host
		h.dec = d.initial_state()
		h.live_layout = 1
		h.live_damage = 1
		h.live_surface = 1
		update_live(&h, 1, 2, 1)
		testing.expect_value(t, h.dec.layout, 1)
		testing.expect_value(t, h.dec.damage, 2)
		testing.expect_value(t, h.dec.surface, 1)
	}
	{
		h: Host
		h.dec = d.initial_state()
		h.live_layout = 1
		h.live_damage = 1
		h.live_surface = 1
		update_live(&h, 2, 5, 3)
		testing.expect_value(t, h.dec.layout, 2)
		testing.expect_value(t, h.dec.damage, 2)
		testing.expect_value(t, h.dec.surface, 2)
		testing.expect_value(t, h.live_layout, u64(2))
		testing.expect_value(t, h.live_damage, u64(5))
		testing.expect_value(t, h.live_surface, u64(3))
	}
	{
		h: Host
		h.dec = d.initial_state()
		h.live_layout = 1
		h.live_damage = 1
		h.live_surface = 1
		h.media.closing = true
		update_live(&h, 9, 9, 9)
		testing.expect(t, h.dec.closing)
		testing.expect_value(t, h.dec.layout, 1)
		testing.expect_value(t, h.dec.damage, 1)
		testing.expect_value(t, h.dec.surface, 1)
		testing.expect_value(t, h.live_damage, u64(9))
		pre_c := h.dec
		update_live(&h, 3, 3, 3)
		testing.expect_value(t, h.dec, pre_c)
		testing.expect_value(t, h.live_layout, u64(3))
	}
}

// Ownership: every last_frame authority axis invalidates the copied
// publication (layout generation, surface, media closing — damage
// and decisions closing are covered by the directed test), and
// restoring the axis restores the verbatim copy. A non-published
// record is returned unchanged regardless of authority movement.
@(test)
ownership_last_frame_authority_axes_rv :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, true) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	h.last = {phase = .Gone, err = .None, publish = true}
	h.last.places[0] = {id = 9, slot = 1, incarnation = 3}
	h.last.place_count = 1
	h.pub_layout = re.layout_generation(&panel)
	h.pub_damage = re.state(&panel).generation
	h.pub_surface = h.live_surface
	got0 := last_frame(&h)
	testing.expect(t, got0.publish && got0.place_count == 1 && got0.places[0].id == 9)
	h.pub_layout += 1
	got1 := last_frame(&h)
	testing.expect(t, !got1.publish && got1.place_count == 0 && got1.places[0].id == 0)
	h.pub_layout = re.layout_generation(&panel)
	testing.expect(t, last_frame(&h).publish)
	h.pub_surface += 1
	got2 := last_frame(&h)
	testing.expect(t, !got2.publish && got2.place_count == 0)
	h.pub_surface = h.live_surface
	testing.expect(t, last_frame(&h).publish)
	h.media.closing = true
	got3 := last_frame(&h)
	testing.expect(t, !got3.publish && got3.place_count == 0)
	h.media.closing = false
	testing.expect(t, last_frame(&h).publish)
	h.last.publish = false
	h.pub_damage += 1
	got4 := last_frame(&h)
	testing.expect(t, !got4.publish && got4.place_count == 1 && got4.places[0].id == 9)
}

// Counterexample search: from every start phase (Recording,
// Uncertain, Submitted, Succeeded), every length-4 sequence over
// {Close, Drained, Success} with the exact serial. No step at or
// after a Close publishes, and closing never clears; a publication
// strictly before the first Close is the only permitted pulse (the
// host.qnt `safe` published equivalence requires only that the
// pre-step was not closing). Releases and publications each stay
// bounded at one, and both a publishing witness (no close) and a
// release-without-publication witness (close before drain) exist.
@(private)
rv_start_state :: proc(kind: int) -> d.State {
	s := d.initial_state()
	_, _ = d.apply_event(&s, .Begin, 1, 0, true)
	if kind >= 1 {
		_, _ = d.apply_event(&s, .Authorize, 1, 0, true)
	}
	if kind >= 2 {
		_, _ = d.apply_event(&s, .Submit, 1, 0, true)
	}
	if kind >= 3 {
		_, _ = d.apply_event(&s, .Success, 1, 0, true)
	}
	return s
}

@(test)
counterexample_close_never_publishes_rv :: proc(t: ^testing.T) {
	ops := [3]d.Op{.Close, .Drained, .Success}
	pub_witnesses := 0
	release_unpublished_witnesses := 0
	close_sequences := 0
	for start_kind in 0 ..< 4 {
		for code in 0 ..< 81 {
			digits: [4]int
			tmp := code
			for pos in 0 ..< 4 {
				digits[pos] = tmp % 3
				tmp /= 3
			}
			s := rv_start_state(start_kind)
			closed_seen := false
			was_closing := false
			pubs := 0
			close_step := -1
			pub_step := -1
			for step_i in 0 ..< 4 {
				op := ops[digits[step_i]]
				if op == .Close {
					if close_step < 0 {
						close_step = step_i
					}
					closed_seen = true
				}
				_, published := d.apply_event(&s, op, 1, 0, true)
				if closed_seen {
					testing.expect(t, !published)
				}
				if was_closing {
					testing.expect(t, s.closing)
				}
				was_closing = s.closing
				if published {
					pubs += 1
					if pub_step < 0 {
						pub_step = step_i
					}
				}
				testing.expect(t, pubs <= 1)
				testing.expect(t, s.releases <= 1)
			}
			if closed_seen {
				close_sequences += 1
				// The sole permitted pulse precedes the first Close;
				// a release with no pulse at all witnesses close
				// revoking publication before drain.
				if pubs == 1 {
					testing.expect(t, pub_step >= 0 && pub_step < close_step)
				}
				if pubs == 0 && s.releases == 1 {
					release_unpublished_witnesses += 1
				}
			} else if pubs == 1 {
				pub_witnesses += 1
			}
		}
	}
	testing.expect(t, pub_witnesses > 0)
	testing.expect(t, release_unpublished_witnesses > 0)
	testing.expect(t, close_sequences > 0)
}

// Allocation failure: report verification, a publishing
// finish_retired, and update_live counter movement all run under a
// zero-budget allocator with zero allocation attempts and exact
// results (assertions run after the real allocator is restored).
@(test)
allocation_failure_finish_and_update_live_rv :: proc(t: ^testing.T) {
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	h: Host
	rv_succeeded_host(&h)
	verified := report_verified(&h, rv_report(&h, .Ok, true))
	res := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
	h2: Host
	h2.dec = d.initial_state()
	update_live(&h2, 4, 7, 2)
	context.allocator = old
	testing.expect(t, verified)
	testing.expect(t, res.retired && res.publish)
	testing.expect_value(t, res.err, re.Error.None)
	testing.expect_value(t, h.dec.releases, 1)
	testing.expect_value(t, h2.dec.layout, 2)
	testing.expect_value(t, h2.dec.damage, 2)
	testing.expect_value(t, h2.dec.surface, 2)
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

// Replay: two episodes on one machine through finish_retired. The
// first publishes with one release; a fresh Begin re-occupies the
// record at serial 2, and a GPU_Error terminal then retires
// unpublished with the .GPU failure preserved and a second release.
@(test)
replay_finish_retired_second_episode_rv :: proc(t: ^testing.T) {
	h: Host
	rv_succeeded_host(&h)
	res1 := finish_retired(&h, rv_report(&h, .Ok, true), true, true)
	testing.expect(t, res1.retired && res1.publish)
	testing.expect_value(t, h.dec.releases, 1)
	testing.expect_value(t, h.dec.serial, 1)
	testing.expect(t, !h.has_ticket && !h.has_key)
	acc_b, _ := d.apply_event(&h.dec, .Begin, 0, 0, true)
	testing.expect(t, acc_b)
	testing.expect_value(t, h.dec.phase, int(d.Phase.Recording))
	testing.expect_value(t, h.dec.serial, 2)
	h.has_ticket = true
	h.ticket = {run = 1, slot = 0, inc = 1, seq = 2, layout = 55, damage = 66}
	h.key = rv_key()
	h.has_key = true
	h.live_layout = 55
	h.live_damage = 66
	h.live_surface = 22
	_, _ = d.apply_event(&h.dec, .Authorize, 2, 0, true)
	_, _ = d.apply_event(&h.dec, .Submit, 2, 0, true)
	_, _ = d.apply_event(&h.dec, .Success, 2, 0, true)
	h.transfer_ok = true
	h.terminal_ok = true
	h.sticky = .None
	res2 := finish_retired(&h, rv_report(&h, .GPU_Error, true), true, true)
	testing.expect(t, res2.retired && !res2.publish)
	testing.expect_value(t, res2.err, re.Error.GPU)
	testing.expect_value(t, h.dec.releases, 2)
	testing.expect_value(t, h.dec.serial, 2)
	testing.expect_value(t, h.last.err, re.Error.GPU)
	testing.expect(t, !h.last.publish)
}
