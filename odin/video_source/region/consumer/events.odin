#+build darwin
package main

import av "../../../media_playback/avfoundation"
import mp "../../../media_playback"
import vs "../.."
import pb "../../../../vendor/gekko/pixel_buffer"

// A single display may be imported repeatedly. Match every observation to
// the actual provider emission and ticket, including reverse-order releases.
Trace_Audit :: struct {
	index, retained, released, owner: u64,
	generation: [2]u64,
}

audit_frame_events :: proc(a: ^Trace_Audit, s: ^mp.Session, route: vs.Route, slot, serial, emission: u64) {
	live: [2]vs.Event
	before: vs.Event
	acquiring := false
	path := pb.Path.Direct if route == .Native_Direct else pb.Path.Copy
	matches := 0
	for j in 0..<av.counters().event_count {
		item, ok := av.event_at(j)
		check(ok, "provider event gap")
		if item.kind == .Emit && item.emission_id == emission {
			check(item.backing_serial == serial, "provider backing mismatch")
			matches += 1
		}
	}
	check(matches == 1, "missing or duplicate emission")
	end := vs.counters().event_count
	check(end > a.index, "missing display events")
	for a.index < end {
		e, ok := vs.event_at(a.index)
		check(ok && mp.display_current(s, e.stamp) && e.stamp.slot == slot &&
		      e.info.slot == slot && e.info.backing_serial == serial && e.info.emission_id == emission,
		      "event does not match current display")
		a.index += 1
		if e.kind == .BeforeAcquire {
			check(!acquiring && e.phase == .Vacant && e.image != 0 && e.ticket == {} &&
			      e.input_retained == a.retained && e.input_released == a.released, "unexpected acquire start")
			before, acquiring = e, true
			continue
		}
		t := e.ticket
		check(t.owner != 0 && t.slot < len(live) && e.path == path, "invalid event ticket or path")
		if a.owner == 0 { a.owner = t.owner }
		check(t.owner == a.owner, "changed pool owner")
		last := &live[t.slot]
		if e.kind == .AfterAcquire {
			check(acquiring && e.phase == .Ready && e.status == .Ok && last.ticket == {} &&
			      t.generation > a.generation[t.slot] && e.info == before.info && e.image == before.image &&
			      e.stamp == before.stamp, "unmatched or reused acquisition")
			a.generation[t.slot] = t.generation
			acquiring = false
			a.retained += 1
		} else {
			check(!acquiring && last.ticket == t && last.info == e.info && last.stamp == e.stamp &&
			      last.image == e.image, "ticket changed during its lifetime")
			switch e.kind {
			case .AfterAcquire, .BeforeAcquire:
				check(false, "unexpected acquisition")
			case .ConsumerDrop:
				check(last.kind == .AfterAcquire && e.phase == .Ready && e.status == .Ok, "consumer drop order")
			case .Draw:
				check(last.kind == .ConsumerDrop && (e.phase == .Bound || e.phase == .Ready), "draw before release")
			case .Poll:
				check(last.phase == .Bound && ((e.status == .Pending && e.phase == .Bound) ||
				      (e.status == .Ok && e.phase == .Vacant)), "poll transition")
			case .Cancel:
				check(last.kind == .Draw && e.phase == .Vacant && e.status == .Ok, "cancel transition")
			}
			if e.phase == .Vacant { a.released += 1 }
		}
		check(e.input_retained == a.retained && e.input_released == a.released, "input ownership order")
		if e.phase == .Vacant { last^ = {} } else { last^ = e }
	}
	check(!acquiring && live == {} && a.retained == a.released &&
	      a.retained == vs.counters().consumer_acquires, "undrained display tickets")
}

// Check the provider independently of the bridge event ring. Two displays
// share each backing, but each display has a distinct emission.
audit_provider :: proc(route: vs.Route, size: [2]int) {
	a, v, p := av.counters(), vs.counters(), pb.counters()
	n := v.consumer_acquires
	check(n > 0 && n == v.acquire_calls && n == p.input_retained && n == p.input_released, "import totals")
	check(p.draw_requests == p.draw_calls && p.draw_calls == p.command_retained &&
	      p.encoder_begins == p.draw_calls && p.encoder_ends == p.draw_calls, "one encoder per visible layer")
	check(p.state_made > 0 && p.state_made == p.state_released && p.device_retained > 0 &&
	      p.device_retained == p.device_released && p.cache_made == p.cache_released &&
	      p.pipelines_made > 0 && p.pipelines_made == p.pipelines_released, "pool resources")
	check(p.wrapper_made == p.wrapper_released && p.upload_made == p.upload_released &&
	      p.mapping_rollbacks == 0 && p.locks == p.unlocks, "texture resources")
	check(v.scratch_live == 0 && v.scratch_live_bytes == 0 && v.upload_live_bytes == 0 &&
	      v.controls_made == v.controls_freed && v.scratch_allocs == v.scratch_frees, "bridge resources")
	if route == .Native_Direct {
		check(a.retained == 4 && a.locks == 0 && a.unlocks == 0 && a.base_reads == 0 &&
		      a.conversions == 0 && a.swizzles == 0 && a.row_copies == 0 && a.rgba_allocs == 0, "direct provider")
		check(v.scratch_allocs == 0 && v.controls_made == 0 && v.row_copies == 0 && v.swizzles == 0 &&
		      p.wrapper_made == n && p.mapping_attempts == n && p.cache_made > 0 && p.upload_calls == 0 &&
		      p.upload_made == 0 && p.upload_bytes == 0 && p.locks == 0 && p.base_reads == 0, "direct imports")
	} else {
		check(a.conversions == 4 && a.locks == a.unlocks && a.rgba_allocs == a.rgba_frees &&
		      a.rgba_peak_bytes > 0, "copy provider")
		check(v.controls_made == n && v.scratch_allocs == n && v.swizzles == n &&
		      v.row_copies == n*u64(size.y) && p.upload_calls == n &&
		      p.upload_bytes == n*4*u64(size.x)*u64(size.y) && p.locks == n && p.base_reads == n &&
		      p.wrapper_made == 0, "copy imports")
	}
}
