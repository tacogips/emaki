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
	_, published := d.apply_event(&h.dec, .Drained, h.dec.serial, 0, pass_ok && fresh_now)
	final_publish := published && r.publish
	places: [2]Published_Place
	count := 0
	if final_publish {
		copy_published(h)
		places, count = h.published, h.published_count
	}
	retire_record(h)
	save_last(h, .None, final_publish)
	h.last.places, h.last.place_count = places, count
	h.sticky = .None
	return {retired = true, publish = final_publish, err = .None}
}

ad_observe_internal :: proc(h: ^Host, ticket: re.Frame_Ticket, kind: re.Observe_Kind, metrics: window.Metrics, active: bool, metrics_stale: bool, surface_now: u64, layout_now: u64, damage_now: u64) -> re.Observe_Result {
	if h == nil || !h.has_ticket || ticket != h.ticket {
		return {err = .Stale}
	}
	update_live(h, layout_now, damage_now, surface_now)
	fresh_now := !metrics_stale && metrics == ticket.metrics && active == ticket.active && d.fresh(h.dec)
	auth := make_authority(h)
	switch kind {
	case .Discard:
		if h.dec.phase != int(d.Phase.Recording) && h.dec.phase != int(d.Phase.Uncertain) {
			return {err = .Invalid}
		}
		r := vp.report_discard(&h.composer, h.rec_key, h.rec_command)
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
		return finish_retired(h, r, pass_ok_for(h, r), fresh_now)
	case .Retry:
		if h.dec.phase < int(d.Phase.Discarded) || h.dec.phase > int(d.Phase.Failed) {
			return {err = .Invalid}
		}
		r := vp.drain(&h.composer, h.rec_key, h.rec_command, auth)
		if r.retired {
			return finish_retired(h, r, pass_ok_for(h, r) && h.terminal_ok || h.dec.outcome == int(d.Phase.Discarded), fresh_now)
		}
		#partial switch r.status {
		case .Ok, .Pending, .Stale, .GPU_Error:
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
	p := h.panel
	if p.busy != 0 {
		return {}, .Busy
	}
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
		return action, ev.ordered_validate_down(&h.media, view, action.x, action.y)
	case:
		return {}, .Invalid
	}
}
