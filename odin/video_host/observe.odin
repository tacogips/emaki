#+build darwin
package video_host

// Disposition consumption: each Observe_Kind maps disposition evidence to
// exactly one composer report plus one decisions fact. Publication pulses
// only from the drained fact with fresh live authority, held transfer
// token, no sticky veto and a publishable composer report.

import "core:math"
import d "decisions"
import re "../rich_editor"
import ev "../editor_video"
import window "../../vendor/gekko/window"
import vp "../video_pass"

@(private)
pass_ok_for :: proc(h: ^Host, r: vp.Report) -> bool {
	return h.transfer_ok && h.sticky == .None && r.stage == .None
}

@(private)
report_verified :: proc(h: ^Host, r: vp.Report) -> bool {
	return r.accepted && r.key == h.rec_key && r.command == h.rec_command
}

// frozen_fresh revalidates every frozen resident (decoded and
// fallback/poster alike) against live authority. Composer.matches
// covers only selected decoded placements, so unselected residents
// need this explicit check on terminal/drain publication.
@(private)
frozen_fresh :: proc(h: ^Host, layout_now: u64) -> bool {
	for place in h.frozen[:h.frozen_count] {
		if !ev.ordered_matches(&h.media, place, layout_now) {
			return false
		}
	}
	return true
}

// retry_quarantines says whether a non-retired drain report leaves no
// independent ticket retry: tickets drained (all .Vacant) and the
// composer not merely .Pending. A .Phase cleanup failure in that
// state (e.g. failed release_terminal after drain) is permanent.
@(private)
retry_quarantines :: proc(r: vp.Report) -> bool {
	if r.results[0].phase != .Vacant || r.results[1].phase != .Vacant {
		return false
	}
	return r.status != .Pending
}

@(private)
live_key :: proc(h: ^Host) -> d.Key {
	// Live layout/damage substitute into the captured key; surface is
	// preserved from the capture here and enforced as an explicit
	// equality (live_surface == key.surface) at retirement, alongside
	// the decisions machine's own surface freshness counter.
	k := h.key
	k.layout = h.live_layout
	k.damage = h.live_damage
	return k
}

@(private)
retire_record :: proc(h: ^Host) {
	ev.ordered_unpin_all(&h.media, h.loan_serial)
	h.has_ticket = false
	h.has_key = false
	h.ticket = {}
	h.key = {}
	h.rec_cmd = nil
	h.rec_target = nil
	h.frozen_count = 0
	h.published_count = 0
}

@(private)
copy_published :: proc(h: ^Host) {
	h.published_count = 0
	if h.frozen_count == 0 {
		return
	}
	h.published = {}
	// Composer results are compacted to selected placements. A placeholder
	// before a decoded video must not steal the latter's receipt.
	for f in h.frozen[:h.frozen_count] {
		if !f.decoded || f.stamp.session_id == 0 {continue}
		for issued, i in h.issued {
			if !issued || h.issued_stamp[i] != f.stamp {continue}
			h.published[h.published_count] = {
				id = f.id, slot = f.slot, incarnation = f.incarnation, stamp = f.stamp,
			}
			h.published_count += 1
			break
		}
	}
}

// finish_retired feeds the drained fact iff the composer report retired
// and admitDrain admits it; otherwise the attempt stays occupied (pending
// or permanently quarantined) with pins intact.
@(private)
finish_retired :: proc(h: ^Host, r: vp.Report, pass_ok: bool, fresh_now: bool) -> re.Observe_Result {
	if !report_verified(h, r) {
		if h.sticky == .None {
			h.sticky = .Paint
		}
		save_last(h, h.sticky, false)
		return {retired = false, publish = false, err = h.sticky}
	}
	if !r.retired {
		save_last(h, h.sticky, false)
		return {retired = false, publish = false, err = h.sticky}
	}
	if !d.admit_drain(h.dec.pinned, r.retired) {
		_, _ = d.apply_event(&h.dec, .Fault, h.dec.serial, 0, false)
		_, _ = d.apply_event(&h.dec, .Quarantine, h.dec.serial, 0, true)
		if h.sticky == .None {
			h.sticky = .Paint
		}
		save_last(h, h.sticky, false)
		return {retired = false, publish = false, err = h.sticky}
	}
	// Drive the verified Lean gates on the exact production key: the
	// drained fact must be the unique release, and publication requires
	// the publish predicate over owner/supplied/live keys with token,
	// pass eligibility and an open owner.
	pre_phase := d.Phase(h.dec.phase)
	open_now := !h.dec.closing && !h.media.closing
	will_release := d.releases(h.key, h.key, pre_phase, .Drained)
	expected_pub := d.publish(h.key, h.key, live_key(h), pre_phase, .Drained, h.dec.token, pass_ok, open_now)
	if !will_release {
		_, _ = d.apply_event(&h.dec, .Fault, h.dec.serial, 0, false)
		_, _ = d.apply_event(&h.dec, .Quarantine, h.dec.serial, 0, true)
		if h.sticky == .None {
			h.sticky = .Paint
		}
		save_last(h, h.sticky, false)
		return {retired = false, publish = false, err = h.sticky}
	}
	_, published := d.apply_event(&h.dec, .Drained, h.dec.serial, 0, pass_ok && fresh_now)
	// Preserve the primary failure across retirement: a sticky error, a
	// GPU terminal status, or a failed transfer fails the host even
	// though the attempt itself retired exactly once.
	err := h.sticky
	if err == .None && r.status == .GPU_Error {
		err = .GPU
	}
	if err == .None && !h.transfer_ok && h.dec.outcome == int(d.Phase.Succeeded) {
		err = .Paint
	}
	// Surface freshness is an explicit retirement gate in addition to
	// the live-key comparison (live_key preserves the captured surface):
	// any surface movement since capture vetoes publication.
	surface_fresh := h.live_surface == h.key.surface
	final_publish := published && expected_pub && r.publish && err == .None && fresh_now && open_now && surface_fresh
	places: [2]Published_Place
	count := 0
	if final_publish {
		copy_published(h)
		places, count = h.published, h.published_count
		h.pub_layout = h.live_layout
		h.pub_damage = h.live_damage
		h.pub_surface = h.live_surface
	}
	retire_record(h)
	save_last(h, err, final_publish)
	h.last.places, h.last.place_count = places, count
	h.sticky = err
	return {retired = true, publish = final_publish, err = err}
}

ad_observe_internal :: proc(h: ^Host, ticket: re.Frame_Ticket, kind: re.Observe_Kind, metrics: window.Metrics, active: bool, metrics_stale: bool, surface_now: u64, layout_now: u64, damage_now: u64) -> re.Observe_Result {
	if h == nil || !h.has_ticket || ticket != h.ticket {
		return {err = .Stale}
	}
	// Phase gate first: an observation kind that is impossible for the
	// current phase is refused with no mutation at all. Refused
	// operations produce no disposition fact (design.md executable
	// correspondence), so update_live -- which emits Edit/Seek/Resize
	// facts and rewrites the live counters -- must not run before this
	// gate. The per-kind checks in the switch below are retained as
	// defense in depth.
	#partial switch kind {
	case .Discard:
		if h.dec.phase != int(d.Phase.Recording) && h.dec.phase != int(d.Phase.Uncertain) {
			return {err = .Invalid}
		}
	case .Submitted:
		if h.dec.phase != int(d.Phase.Uncertain) {
			return {err = .Invalid}
		}
	case .Terminal_Ok, .Terminal_Error:
		if h.dec.phase != int(d.Phase.Uncertain) && h.dec.phase != int(d.Phase.Submitted) {
			return {err = .Invalid}
		}
	case .Retry:
		if h.dec.phase < int(d.Phase.Discarded) || h.dec.phase > int(d.Phase.Failed) {
			return {err = .Invalid}
		}
	case:
		return {err = .Invalid}
	}
	update_live(h, layout_now, damage_now, surface_now)
	if h.media.closing && !h.dec.closing {
		_, _ = d.apply_event(&h.dec, .Close, 0, 0, true)
	}
	fresh_now := !metrics_stale && metrics == ticket.metrics && active == ticket.active && d.fresh(h.dec) && !h.dec.closing && !h.media.closing && frozen_fresh(h, layout_now)
	auth := make_authority(h)
	switch kind {
	case .Discard:
		if h.dec.phase != int(d.Phase.Recording) && h.dec.phase != int(d.Phase.Uncertain) {
			return {err = .Invalid}
		}
		r := vp.report_discard(&h.composer, h.rec_key, h.rec_command)
		if !report_verified(h, r) {
			if h.sticky == .None {
				h.sticky = .Paint
			}
			save_last(h, h.sticky, false)
			return {err = h.sticky}
		}
		_, _ = d.apply_event(&h.dec, .Discard, h.dec.serial, 0, true)
		return finish_retired(h, r, false, fresh_now)
	case .Submitted:
		if h.dec.phase != int(d.Phase.Uncertain) {
			return {err = .Invalid}
		}
		st := vp.report_submission(&h.composer, h.rec_key, h.rec_command)
		h.transfer_ok = st == .Ok
		_, _ = d.apply_event(&h.dec, .Submit, h.dec.serial, 0, h.transfer_ok)
		err: re.Error = .None
		if !h.transfer_ok {
			err = .Paint
			h.sticky = .Paint
		}
		save_last(h, err, false)
		return {retired = false, publish = false, err = err}
	case .Terminal_Ok, .Terminal_Error:
		succ := kind == .Terminal_Ok
		if h.dec.phase == int(d.Phase.Recording) {
			return {err = .Invalid}
		}
		if h.dec.phase != int(d.Phase.Uncertain) && h.dec.phase != int(d.Phase.Submitted) {
			return {err = .Invalid}
		}
		from_uncertain := h.dec.phase == int(d.Phase.Uncertain)
		r := vp.report_terminal(&h.composer, h.rec_key, h.rec_command, succ, auth)
		h.terminal_ok = succ
		if !report_verified(h, r) {
			// Never infer transfer from terminal success alone: a
			// missing/mismatched report is rejected as evidence.
			h.transfer_ok = false
			if h.sticky == .None {
				h.sticky = .Paint
			}
			save_last(h, h.sticky, false)
			return {err = h.sticky}
		}
		if from_uncertain {
			// A Transfer-stage report means the internal transfer failed
			// even when the aggregate status reads Pending/GPU_Error.
			h.transfer_ok = r.stage != .Transfer
			_, _ = d.apply_event(&h.dec, .Success if succ else .Failure, h.dec.serial, 0, h.transfer_ok)
		} else {
			_, _ = d.apply_event(&h.dec, .Success if succ else .Failure, h.dec.serial, 0, true)
		}
		if !h.transfer_ok {
			h.sticky = .Paint
		}
		if !succ && h.sticky == .None {
			h.sticky = .GPU
		}
		return finish_retired(h, r, pass_ok_for(h, r), fresh_now)
	case .Retry:
		if h.dec.phase < int(d.Phase.Discarded) || h.dec.phase > int(d.Phase.Failed) {
			return {err = .Invalid}
		}
		if h.dec.pinned {
			// Permanent quarantine refuses even Retry; pins stay intact.
			err := h.sticky
			if err == .None {
				err = .Paint
			}
			save_last(h, err, false)
			return {retired = false, publish = false, err = err}
		}
		r := vp.drain(&h.composer, h.rec_key, h.rec_command, auth)
		if !report_verified(h, r) {
			if h.sticky == .None {
				h.sticky = .Paint
			}
			save_last(h, h.sticky, false)
			return {retired = false, publish = false, err = h.sticky}
		}
		if r.retired {
			return finish_retired(h, r, pass_ok_for(h, r) && h.terminal_ok || h.dec.outcome == int(d.Phase.Discarded), fresh_now)
		}
		// Independent ticket drain continues while tickets still
		// need polling or the composer is merely .Pending. Latch any
		// cleanup failure, and enter permanent quarantine as soon as
		// no independent ticket retry remains (including a .Phase
		// cleanup failure with all tickets .Vacant).
		if (r.status == .Phase || r.stage == .Cleanup) && h.sticky == .None {
			h.sticky = map_report(r)
			if h.sticky == .None {
				h.sticky = .Paint
			}
		}
		if !retry_quarantines(r) {
			_, _ = d.apply_event(&h.dec, .Pending, h.dec.serial, 0, true)
			save_last(h, h.sticky, false)
			return {retired = false, publish = false, err = h.sticky}
		}
		_, _ = d.apply_event(&h.dec, .Fault, h.dec.serial, 0, false)
		_, _ = d.apply_event(&h.dec, .Quarantine, h.dec.serial, 0, true)
		if h.sticky == .None {
			h.sticky = map_report(r)
			if h.sticky == .None {
				h.sticky = .Paint
			}
		}
		save_last(h, h.sticky, false)
		return {retired = false, publish = false, err = h.sticky}
	}
	return {err = .Invalid}
}

ad_observe :: proc(user: rawptr, ticket: re.Frame_Ticket, kind: re.Observe_Kind, metrics: window.Metrics, active: bool, metrics_stale: bool, surface_epoch: u64, layout_now, damage_now: u64) -> re.Observe_Result {
	h := (^Host)(user)
	if h == nil || h.self != h {
		return {err = .Invalid}
	}
	return ad_observe_internal(h, ticket, kind, metrics, active, metrics_stale, surface_epoch, layout_now, damage_now)
}

// --- service trampoline ------------------------------------------------------

ad_on_service :: proc(user: rawptr, surface_epoch: u64) -> (re.Service_Action, re.Error) {
	h := (^Host)(user)
	if h == nil || h.self != h || h.panel == nil {
		return {}, .Invalid
	}
	if h.service_cb == nil {
		return {kind = .Continue}, .None
	}
	if h.busy {
		return {}, .Busy
	}
	p := h.panel
	if p.busy != 0 {
		return {}, .Busy
	}
	h.busy = true
	defer h.busy = false
	p.busy += 1
	defer p.busy -= 1
	st := re.state(p)
	view := re.Service_View {
		focused       = st.focused,
		current       = st.current,
		layout_gen    = re.layout_generation(p),
		generation    = st.generation,
		surface_epoch = surface_epoch,
	}
	if st.current {
		if err := ev.ordered_controls(&h.media, &view); err != .None {
			return {}, err
		}
	}
	action := h.service_cb(h.service_user, view)
	if math.is_nan(action.x) || math.is_inf(action.x) || math.is_nan(action.y) || math.is_inf(action.y) {
		return {}, .Invalid
	}
	switch action.kind {
	case .Continue, .Close:
		return action, .None
	case .Down:
		// A refused Down (miss, occluded, clipped out, ambiguous)
		// returns the zero action with the error, never the raw Down.
		if verr := ev.ordered_validate_down(&h.media, view, action.x, action.y); verr != .None {
			return {}, verr
		}
		return action, .None
	case:
		return {}, .Invalid
	}
}
