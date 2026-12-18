#+build darwin
#+test
package video_host

// Independent tests for the adapter mapping/gate seams used by the
// review round-2 production path (adapter.odin, observe.odin):
// the pb.Status and rich_paint.Error translations and their
// map_report precedence over every value; live_key substitution;
// report_verified / pass_ok_for / find_frozen axes; the same seams
// under a zero-budget allocator; and a whole-State replay of the
// update_live counter walk (Edit/Seek/Resize/Close through the
// production decisions events). Oracles are tables hand-derived
// from the documented groupings in adapter.odin and the Lean
// contracts in design.md / proofs/VideoHost.lean / host.qnt;
// failures here indict production, not this file.

import "base:runtime"
import "core:testing"
import d "decisions"
import re "../rich_editor"
import rp "../rich_paint"
import vp "../video_pass"
import pb "../../vendor/gekko/pixel_buffer"

// Numerical: map_pb over all 23 pb.Status values. Grouping (from
// adapter.odin): Ok->None; Busy/Pending->Busy; Owner/Input/Phase/
// Duplicate/Dimensions->Invalid; Stale->Stale; Closed->Closed;
// Exhausted->Overflow; Encoding->Paint; GPU_Error/Target/Device
// ->GPU; Layout->Layout; the remaining seven (Format, Overflow,
// Not_Shareable, Full, Allocation, Mapping, Access) fall through
// to GPU. Counts: GPU 10, Invalid 5, Busy 2, one each of
// None/Closed/Layout/Overflow/Stale/Paint.
@(test)
numerical_map_pb_matrix_p25 :: proc(t: ^testing.T) {
	cases := [23]struct{status: pb.Status, want: re.Error}{
		{.Ok, .None},
		{.Owner, .Invalid},
		{.Closed, .Closed},
		{.Busy, .Busy},
		{.Input, .Invalid},
		{.Format, .GPU},
		{.Dimensions, .Invalid},
		{.Layout, .Layout},
		{.Overflow, .GPU},
		{.Not_Shareable, .GPU},
		{.Full, .GPU},
		{.Exhausted, .Overflow},
		{.Allocation, .GPU},
		{.Mapping, .GPU},
		{.Device, .GPU},
		{.Access, .GPU},
		{.Stale, .Stale},
		{.Duplicate, .Invalid},
		{.Phase, .Invalid},
		{.Target, .GPU},
		{.Encoding, .Paint},
		{.Pending, .Busy},
		{.GPU_Error, .GPU},
	}
	gpu_n, invalid_n, busy_n := 0, 0, 0
	for c in cases {
		got := map_pb(c.status)
		testing.expect_value(t, got, c.want)
		if got == .GPU {gpu_n += 1}
		if got == .Invalid {invalid_n += 1}
		if got == .Busy {busy_n += 1}
	}
	testing.expect_value(t, gpu_n, 10)
	testing.expect_value(t, invalid_n, 5)
	testing.expect_value(t, busy_n, 2)
}

// Numerical: map_painter over all 21 rp.Error values, then
// map_report precedence over painter x stage x status (126 cases):
// a non-None painter error wins in both stage branches; with no
// painter error a non-None stage is Paint, stage None with status
// Ok is Paint, and any other status goes through map_pb.
@(test)
numerical_map_painter_report_precedence_p25 :: proc(t: ^testing.T) {
	painters := [21]struct{err: rp.Error, want: re.Error}{
		{.None, .None},
		{.Bad_Input, .Invalid},
		{.Not_Ready, .Closed},
		{.Busy, .Busy},
		{.Stale, .Stale},
		{.Foreign, .Invalid},
		{.Wrong_Phase, .Invalid},
		{.Poisoned, .Paint},
		{.Limit, .Busy},
		{.Overflow, .Overflow},
		{.Out_Of_Memory, .Allocation},
		{.Native, .Native},
		{.Metal, .GPU},
		{.Bad_Face, .Paint},
		{.Face_Substituted, .Paint},
		{.Missing_Provenance, .Paint},
		{.Bad_Meta, .Paint},
		{.Mismatch, .Paint},
		{.Callback, .Paint},
		{.Pinned, .Paint},
		{.Exhausted, .Overflow},
	}
	paint_n, invalid_n, busy_n, overflow_n := 0, 0, 0, 0
	for c in painters {
		got := map_painter(c.err)
		testing.expect_value(t, got, c.want)
		if got == .Paint {paint_n += 1}
		if got == .Invalid {invalid_n += 1}
		if got == .Busy {busy_n += 1}
		if got == .Overflow {overflow_n += 1}
	}
	testing.expect_value(t, paint_n, 8)
	testing.expect_value(t, invalid_n, 3)
	testing.expect_value(t, busy_n, 2)
	testing.expect_value(t, overflow_n, 2)
	// Precedence walk: expected values stay in the tables above
	// plus the two status rows (Ok->Paint here, Stale->Stale,
	// Pending->Busy through map_pb).
	stages := [2]vp.Stage{.None, .Cleanup}
	statuses := [3]pb.Status{.Ok, .Stale, .Pending}
	for c in painters {
		for stage in stages {
			for status in statuses {
				r: vp.Report
				r.painter = c.err
				r.stage = stage
				r.status = status
				want := c.want
				if c.err == .None {
					if stage != .None || status == .Ok {
						want = .Paint
					} else if status == .Stale {
						want = .Stale
					} else {
						want = .Busy
					}
				}
				testing.expect_value(t, map_report(r), want)
			}
		}
	}
}

// Counterexample: live_key substitutes only layout/damage from the
// live counters and preserves lifetime, surface, frame, batch and
// placements exactly, including at 0 and max(u64) boundaries; the
// live surface never enters (surface freshness is the explicit
// finish_retired gate live_surface == key.surface).
@(test)
counterexample_live_key_substitution_p25 :: proc(t: ^testing.T) {
	h: Host
	h.key = {lifetime = 11, surface = 22, frame = 33, batch = 44, layout = 55, damage = 66, placements = 77}
	h.live_layout = 101
	h.live_damage = 202
	h.live_surface = 999
	testing.expect_value(t, live_key(&h), d.Key{lifetime = 11, surface = 22, frame = 33, batch = 44, layout = 101, damage = 202, placements = 77})
	// Live surface is not substituted: changing it changes nothing.
	h.live_surface = 0
	testing.expect_value(t, live_key(&h), d.Key{lifetime = 11, surface = 22, frame = 33, batch = 44, layout = 101, damage = 202, placements = 77})
	// Zero live counters substitute as zero.
	h.live_layout = 0
	h.live_damage = 0
	testing.expect_value(t, live_key(&h), d.Key{lifetime = 11, surface = 22, frame = 33, batch = 44, layout = 0, damage = 0, placements = 77})
	// Preserved fields at the u64 boundary survive verbatim.
	h.key = {lifetime = max(u64), surface = max(u64), frame = max(u64), batch = max(u64), layout = 1, damage = 2, placements = max(u64)}
	h.live_layout = 3
	h.live_damage = 4
	testing.expect_value(t, live_key(&h), d.Key{lifetime = max(u64), surface = max(u64), frame = max(u64), batch = max(u64), layout = 3, damage = 4, placements = max(u64)})
	// Zero host: zero key.
	z: Host
	testing.expect_value(t, live_key(&z), d.Key{})
}

// Ownership: report_verified is exactly accepted && key == rec_key
// && command == rec_command (each axis vetoes, including the key's
// own command field vs the report command field); pass_ok_for is
// exactly transfer_ok && sticky == None && stage == None (1 of 8);
// find_frozen searches only frozen[:frozen_count].
@(test)
ownership_verified_pass_ok_find_frozen_p25 :: proc(t: ^testing.T) {
	h: Host
	h.rec_key = {host = 7, command = 111, target = 222}
	h.rec_command = 333
	r := vp.Report{accepted = true, key = h.rec_key, command = 333}
	testing.expect(t, report_verified(&h, r))
	r.accepted = false
	testing.expect(t, !report_verified(&h, r))
	r.accepted = true
	r.key.host = 8
	testing.expect(t, !report_verified(&h, r))
	r.key.host = 7
	r.key.command = 112
	testing.expect(t, !report_verified(&h, r))
	r.key.command = 111
	r.key.target = 223
	testing.expect(t, !report_verified(&h, r))
	r.key.target = 222
	r.key.pass.serial = 1
	testing.expect(t, !report_verified(&h, r))
	r.key.pass.serial = 0
	r.command = 334
	testing.expect(t, !report_verified(&h, r))
	r.command = 333
	testing.expect(t, report_verified(&h, r))
	// Zero record verifies only against a zero host record.
	zh: Host
	zr := vp.Report{accepted = true}
	testing.expect(t, report_verified(&zh, zr))
	testing.expect(t, !report_verified(&zh, r))
	// pass_ok_for: exactly one of the eight combinations passes.
	ok_n := 0
	for transfer in ([2]bool{false, true}) {
		for sticky in ([2]re.Error{.None, .Paint}) {
			for stage in ([2]vp.Stage{.None, .Cleanup}) {
				h.transfer_ok = transfer
				h.sticky = sticky
				rep: vp.Report
				rep.stage = stage
				want := transfer && sticky == .None && stage == .None
				testing.expect_value(t, pass_ok_for(&h, rep), want)
				if pass_ok_for(&h, rep) {ok_n += 1}
			}
		}
	}
	testing.expect_value(t, ok_n, 1)
	// find_frozen: count gates the search window.
	h.frozen_count = 0
	h.frozen[0] = {slot = 5, id = 42}
	h.frozen[1] = {slot = 3, id = 43}
	_, found0 := find_frozen(&h, 42)
	testing.expect(t, !found0)
	h.frozen_count = 1
	p0, found1 := find_frozen(&h, 42)
	testing.expect(t, found1 && p0.slot == 5)
	_, found2 := find_frozen(&h, 43)
	testing.expect(t, !found2)
	h.frozen_count = 2
	p1, found3 := find_frozen(&h, 43)
	testing.expect(t, found3 && p1.slot == 3)
	_, found4 := find_frozen(&h, 44)
	testing.expect(t, !found4)
}

// Allocation failure: the mapping tables, live_key,
// report_verified, pass_ok_for and find_frozen run under a
// zero-budget allocator with zero allocation attempts and
// unchanged results. Assertions run after the restore.
@(test)
allocation_failure_mapping_gates_p25 :: proc(t: ^testing.T) {
	h: Host
	h.rec_key = {host = 7, command = 111, target = 222}
	h.rec_command = 333
	h.key = {lifetime = 11, surface = 22, frame = 33, batch = 44, layout = 55, damage = 66, placements = 77}
	h.live_layout = 101
	h.live_damage = 202
	h.transfer_ok = true
	h.frozen[0] = {slot = 5, id = 42}
	h.frozen_count = 1
	rep_ok := vp.Report{accepted = true, key = h.rec_key, command = 333}
	rep_stage: vp.Report
	rep_stage.stage = .Cleanup
	rep_stage.status = .Stale
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	m_pb_gpu := map_pb(.Format)
	m_pb_paint := map_pb(.Encoding)
	m_pt_alloc := map_painter(.Out_Of_Memory)
	m_pt_paint := map_painter(.Pinned)
	m_rep_stage := map_report(rep_stage)
	m_rep_ok := map_report(rep_ok)
	lk := live_key(&h)
	verified := report_verified(&h, rep_ok)
	pass_ok := pass_ok_for(&h, rep_ok)
	found_place, found := find_frozen(&h, 42)
	context.allocator = old
	testing.expect_value(t, m_pb_gpu, re.Error.GPU)
	testing.expect_value(t, m_pb_paint, re.Error.Paint)
	testing.expect_value(t, m_pt_alloc, re.Error.Allocation)
	testing.expect_value(t, m_pt_paint, re.Error.Paint)
	// Stage Cleanup with no painter error is Paint (status masked).
	testing.expect_value(t, m_rep_stage, re.Error.Paint)
	// Accepted report with stage None and status Ok is Paint.
	testing.expect_value(t, m_rep_ok, re.Error.Paint)
	testing.expect_value(t, lk, d.Key{lifetime = 11, surface = 22, frame = 33, batch = 44, layout = 101, damage = 202, placements = 77})
	testing.expect(t, verified && pass_ok)
	testing.expect(t, found && found_place.slot == 5)
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

// Replay: update_live drives the decisions counters through the
// production global events, one step per call, and always rewrites
// the live counters. Hand-derived walk from initial_state
// (layout/damage/surface = 1/1/1): no movement is identical; a
// layout jump fires Edit once (layout+1 AND damage+1) however far
// it jumps; damage-only fires Seek; layout+damage fires Edit only
// (else-if); surface fires Resize; once closing, Close latches and
// Edit/Seek/Resize are refused while live counters still rewrite.
// Whole-State literals throughout.
@(test)
replay_update_live_counter_walk_p25 :: proc(t: ^testing.T) {
	h: Host
	h.dec = d.initial_state()
	h.live_layout = 1
	h.live_damage = 1
	h.live_surface = 1
	testing.expect_value(t, h.dec, d.State{layout = 1, damage = 1, surface = 1})
	update_live(&h, 1, 1, 1)
	testing.expect_value(t, h.dec, d.State{layout = 1, damage = 1, surface = 1})
	testing.expect(t, h.live_layout == 1 && h.live_damage == 1 && h.live_surface == 1)
	// Layout jump 1->4: Edit fires once (layout 2, damage 2).
	update_live(&h, 4, 1, 1)
	testing.expect_value(t, h.dec, d.State{layout = 2, damage = 2, surface = 1})
	testing.expect(t, h.live_layout == 4 && h.live_damage == 1 && h.live_surface == 1)
	// Same live values again: no event, counters stay drifted.
	update_live(&h, 4, 1, 1)
	testing.expect_value(t, h.dec, d.State{layout = 2, damage = 2, surface = 1})
	// Damage-only move: Seek (damage 3).
	update_live(&h, 4, 3, 1)
	testing.expect_value(t, h.dec, d.State{layout = 2, damage = 3, surface = 1})
	testing.expect(t, h.live_layout == 4 && h.live_damage == 3 && h.live_surface == 1)
	// Layout+damage move: Edit only (layout 3, damage 4).
	update_live(&h, 6, 9, 1)
	testing.expect_value(t, h.dec, d.State{layout = 3, damage = 4, surface = 1})
	testing.expect(t, h.live_layout == 6 && h.live_damage == 9 && h.live_surface == 1)
	// Surface move: Resize (surface 2).
	update_live(&h, 6, 9, 8)
	testing.expect_value(t, h.dec, d.State{layout = 3, damage = 4, surface = 2})
	testing.expect(t, h.live_layout == 6 && h.live_damage == 9 && h.live_surface == 8)
	// Closing media: Close latches; the layout Edit is refused.
	h.media.closing = true
	update_live(&h, 7, 9, 8)
	testing.expect_value(t, h.dec, d.State{layout = 3, damage = 4, surface = 2, closing = true})
	testing.expect(t, h.live_layout == 7 && h.live_damage == 9 && h.live_surface == 8)
	// While closing every movement is refused; live counters rewrite.
	update_live(&h, 7, 10, 9)
	testing.expect_value(t, h.dec, d.State{layout = 3, damage = 4, surface = 2, closing = true})
	testing.expect(t, h.live_layout == 7 && h.live_damage == 10 && h.live_surface == 9)
}
