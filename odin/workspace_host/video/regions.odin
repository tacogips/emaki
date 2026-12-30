#+build darwin
package workspace_video

import "core:slice"
import d "./decisions"
import ev "../../editor_video"
import vs "../../video_source"
import gpu "../../../vendor/gekko/gpu"

Area :: struct {
	id:  u64,
	box: Box,
}

@(private)
Region_Stage :: enum u8 {None, Appended, Submitted, Reported}

@(private)
Region :: struct {
	handle: ev.Region_Handle,
	stage:  Region_Stage,
}

// Movie areas with current placements. The result borrows the caller's out.
areas :: proc(m: ^Mount, out: ^[ev.MAX_MOVIES]Area) -> []Area {
	if !live(m) || out == nil {return nil}
	bindings: [ev.MAX_MOVIES]ev.Binding
	count := 0
	for binding in ev.visible(&m.host, &bindings) {
		token, placed := ev.placement(&m.host, binding.id)
		if !placed {continue}
		region, coverage := ev.content_region(token.request)
		if coverage != .Visible {continue}
		c := region.clip
		out[count] = {binding.id, {i64(c.x), i64(c.y), i64(c.x + c.width), i64(c.y + c.height)}}
		count += 1
	}
	return out[:count]
}

// Append one batch to the caller's command after its encoder has ended.
// True requires the caller to discard the command and retire this slot.
append_regions :: proc(m: ^Mount, renderer: ^gpu.Renderer, cmd: ^gpu.Command, target: ^gpu.Target,
                       show: []u64, slot: int, incarnation: u64) -> bool {
	if !live(m) || m.terminal != .None {return false}
	observe(m)
	current: [ev.MAX_MOVIES]Area
	shown := areas(m, &current)
	// With no placement the gate owns capture and redraw demand.
	if len(shown) == 0 {return false}
	if d.step(&m.decisions, {op = .Append, current = true, clear = len(show) > 0}) != .Encode {return false}
	count := 0
	eligible := true
	for area in shown {
		if !slice.contains(show, area.id) {continue}
		token, placed := ev.placement(&m.host, area.id)
		if !placed {continue}
		handle, result, encoded := ev.encode_region(&m.host, token, renderer, cmd, target)
		if result.phase == vs.Phase.Vacant && result.receipt == {} {continue}
		m.regions[count] = {handle, .Appended}
		count += 1
		m.counts.regions += 1
		eligible = eligible && encoded
	}
	for region, i in m.regions[:count] {
		eligible = ev.can_submit(&m.host, region.handle) && eligible
		if i == 0 && m.refuse_receipt {
			m.refuse_receipt, eligible = false, false
			// Refuse the first receipt independently of the rest of the batch.
		}
	}
	effect := d.step(&m.decisions, {op = .Encoded, receipt = count > 0, eligible = eligible})
	if count > 0 {
		m.slot, m.incarnation = slot, incarnation
		m.publishable = true
	}
	if effect == .Abandon {
		m.counts.abandoned += 1
		return true
	}
	return false
}

// The command owner retired the slot that may carry this batch.
retire :: proc(m: ^Mount, slot: int, incarnation: u64, submitted, success: bool) {
	if !live(m) || m.decisions.region != .Appended || m.terminal != .None ||
	   slot != m.slot || incarnation != m.incarnation {return}
	m.terminal = .Discarded if !submitted else .Success if success else .Failure
	settle(m)
}

// Keep every unfinished receipt across retries, including after invalidation.
@(private)
settle :: proc(m: ^Mount) {
	if !live(m) || m.panel.busy != 0 {return}
	observe(m)
	if m.terminal != .None {
		submitted := m.terminal != .Discarded
		success := m.terminal == .Success
		disposition := ev.Disposition.Completed if success else ev.Disposition.Failed if submitted else ev.Disposition.Discarded
		for &region in m.regions {
			if region.stage == .None || region.stage == .Reported {continue}
			if submitted && region.stage == .Appended {
				if ev.report_region(&m.host, region.handle, .Submitted) != .Ok {return}
				region.stage = .Submitted
			}
			if ev.report_region(&m.host, region.handle, disposition) != .Ok {return}
			region.stage = .Reported
			if !submitted {
				region = {}
				m.counts.discarded += 1
			}
		}
		d.step(&m.decisions, {op = .Retire, submitted = submitted, success = success})
		m.terminal = .None
	}
	if m.decisions.region != .Completed && m.decisions.region != .Failed {return}
	done := true
	for &region in m.regions {
		if region.stage != .Reported {continue}
		status, publish := ev.poll_region(&m.host, region.handle)
		if status != .Ok && status != .GPU_Error {
			done = false
			continue
		}
		region = {}
		if publish {m.counts.published += 1}
		m.publishable = m.publishable && publish
	}
	if done {d.step(&m.decisions, {op = .Poll, ok = true, eligible = m.publishable})}
}
