#+build darwin
package editor_video

import mp "../media_playback"
import r "../rich"
import re "../rich_editor"

// Retain values only. Playback_View contains borrowed strings that expire
// on the next command, and a Frame would pin a decoder lease.
@(private)
Visual :: struct {
	state, resume: r.Playback_State,
	position, duration: u64,
	rate: u32,
	diagnostic: mp.Error,
	stamp: mp.Display_Stamp,
}

@(private)
refresh :: proc(s: ^Resident, result: mp.Status) -> bool {
	before := s.visual
	snap := mp.snapshot(&s.session)
	v, found := r.playback(&s.store, s.key.id)
	next := Visual{state = v.state, resume = v.resume_state, position = v.position_slot,
	               duration = v.duration_ms, rate = v.rate, diagnostic = snap.diagnostic}
	if !found || snap.phase == .Unavailable || v.state == .Unavailable {
		s.failure = snap.diagnostic
		if s.failure == .None {s.failure = result.err}
		if s.failure == .None {s.failure = .Protocol}
		next.state, next.diagnostic = .Unavailable, s.failure
		move(s, .Unavailable)
		stop(s)
	} else if result.display_changed {
		frame, status := mp.acquire_frame(&s.session)
		if status.kind == .OK {
			next.stamp = frame.stamp
			mp.release_frame(&frame)
		}
	}
	// A delivery may report display activity without making a new frame
	// available. Preserve the old value only while playback still authorizes
	// it; a seek, replacement, or failure invalidates that authority.
	if s.key.state == .Live && next.stamp.session_id == 0 &&
	   before.stamp.session_id != 0 && mp.display_current(&s.session, before.stamp) {
		next.stamp = before.stamp
	}
	if next != before {s.token = {}}
	s.visual = next
	return next != before
}

@(private)
needs_turn :: proc(user: rawptr) -> bool {
	h := (^Host)(user)
	if !available(h) || h.closing {return false}
	if h.retry_damage || h.reconcile_pending {return true}
	for &s in h.residents {
		if poster_loading(&s) {return true}
		if s.key.state != .Live && s.region.phase != .Vacant {continue}
		if s.key.state == .Draining || (s.key.state == .Failed && (s.initialized || s.projected || s.bridge.self != nil)) {return true}
		if s.key.state == .Live {
			phase := mp.snapshot(&s.session).phase
			if phase == .Probing || phase == .Decoding {return true}
		}
	}
	return false
}

// One delivery per slot. Cleanup is legal even after generation exhaustion.
@(private)
turn :: proc(user: rawptr, can_publish: bool) -> (changed, reconcile: bool, err: re.Error) {
	h := (^Host)(user)
	if !available(h) || h.closing {return false, false, .Busy}
	h.busy = true
	defer h.busy = false
	if can_publish && h.retry_damage {
		changed = true
		h.retry_damage = false
	}
	if can_publish && h.reconcile_pending {
		reconcile = true
		h.reconcile_pending = false
	}
	for &s in h.residents {
		if can_publish && poster_loading(&s) && poster_poll(h, &s) {changed = true}
		if can_publish && s.key.state == .Live {
			phase := mp.snapshot(&s.session).phase
			if phase == .Probing || phase == .Decoding {
				if refresh(&s, mp.pump(&s.session)) && s.layout != 0 {changed = true}
			}
		}
		if s.key.state == .Draining || s.key.state == .Failed {
			drain(h, &s)
			if s.key.state == .Free && h.blocked {
				if can_publish {reconcile = true} else {h.reconcile_pending = true}
			}
		}
	}
	if h.invalid {err = .Invalid}
	return
}
