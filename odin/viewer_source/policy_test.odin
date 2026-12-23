#+test
package viewer_source

import "core:math"
import "core:testing"

// Independent fixture in points. Starts 0,20,70,90, total 150, viewport 40.
old_starts := []f32{0, 20, 70, 90}
new_starts := []f32{0, 50, 110, 130}
short_starts := []f32{0, 30}

geo :: proc(starts: ^[]f32, viewport, total: f32) -> Geometry {
	return {lines = slice_lines(starts), viewport = viewport, total = total}
}

@(test)
anchor_retains_line_and_offset :: proc(t: ^testing.T) {
	o, n, sh := old_starts, new_starts, short_starts
	a, err := capture(geo(&o, 40, 150), 77)
	testing.expect_value(t, err, Geometry_Error.None)
	testing.expect_value(t, a, Anchor{line = 2, offset = 7})
	target, idx, kind, rerr := resolve(geo(&n, 40, 190), a)
	testing.expect_value(t, rerr, Geometry_Error.None)
	testing.expect_value(t, target, f32(117))
	testing.expect_value(t, idx, uint(2))
	testing.expect_value(t, kind, Target_Kind.Line)
	// A two-line replacement removes the line and clamps to the new maximum.
	target, idx, kind, rerr = resolve(geo(&sh, 40, 60), a)
	testing.expect_value(t, rerr, Geometry_Error.None)
	testing.expect_value(t, target, f32(20))
	testing.expect_value(t, idx, uint(1))
	testing.expect_value(t, kind, Target_Kind.Clamped_Line)
}

@(test)
bottom_threshold :: proc(t: ^testing.T) {
	o, n := old_starts, new_starts
	a, _ := capture(geo(&o, 40, 150), 109.5)
	testing.expect(t, a.bottom)
	target, _, kind, _ := resolve(geo(&n, 40, 190), a)
	testing.expect_value(t, kind, Target_Kind.Bottom)
	testing.expect_value(t, target, f32(150))
	b, _ := capture(geo(&o, 40, 150), 109.25)
	testing.expect_value(t, b, Anchor{line = 3, offset = 19.25})
}

@(test)
empty_and_short_documents :: proc(t: ^testing.T) {
	none := []f32{}
	n := new_starts
	a, err := capture(geo(&none, 40, 0), 0)
	testing.expect_value(t, err, Geometry_Error.None)
	testing.expect(t, a.bottom) // a document shorter than the viewport is at its bottom
	target, _, kind, _ := resolve(geo(&n, 40, 190), a)
	testing.expect_value(t, kind, Target_Kind.Bottom)
	testing.expect_value(t, target, f32(150))
	o := old_starts
	line_anchor, _ := capture(geo(&o, 40, 150), 30)
	target, _, kind, _ = resolve(geo(&none, 40, 0), line_anchor)
	testing.expect_value(t, kind, Target_Kind.No_Lines)
	testing.expect_value(t, target, f32(0))
}

@(test)
bad_geometry_is_rejected :: proc(t: ^testing.T) {
	o := old_starts
	nan := f32(math.nan_f64())
	inf := math.inf_f32(1)
	_, err := capture(geo(&o, 0, 150), 10)
	testing.expect_value(t, err, Geometry_Error.Bad_Viewport)
	_, err = capture(geo(&o, 40, nan), 10)
	testing.expect_value(t, err, Geometry_Error.Bad_Total)
	_, err = capture(geo(&o, 40, 150), nan)
	testing.expect_value(t, err, Geometry_Error.Bad_Top)
	unordered := []f32{0, 50, 20}
	_, err = capture(geo(&unordered, 40, 150), 10)
	testing.expect_value(t, err, Geometry_Error.Unordered)
	infinite := []f32{0, inf}
	_, err = capture(geo(&infinite, 40, 150), 10)
	testing.expect_value(t, err, Geometry_Error.Bad_Lines)
	n := new_starts
	_, _, _, rerr := resolve(geo(&n, 40, 190), Anchor{line = 1, offset = -1})
	testing.expect_value(t, rerr, Geometry_Error.Bad_Top)
	huge := []f32{max(f32)}
	_, _, _, rerr = resolve(geo(&huge, 40, max(f32)), Anchor{line = 0, offset = max(f32)})
	testing.expect_value(t, rerr, Geometry_Error.Overflow)
}

// One entry over measured lines. The rule below is an independent statement of
// the placement a model owes the policy, so these cases check what resolve passes on.
Entry_Lines :: struct {
	starts:       []f32,
	id:           u64,
	first, count: uint,
}

entry_geo :: proc(e: ^Entry_Lines, total: f32) -> Geometry {
	lines := Lines{
		user = e,
		count = uint(len(e.starts)),
		start = proc(user: rawptr, i: uint) -> (f32, bool) {
			e := (^Entry_Lines)(user)
			if i >= uint(len(e.starts)) {return 0, false}
			return e.starts[i], true
		},
		entry_at = proc(user: rawptr, i: uint) -> (u64, uint, bool) {
			e := (^Entry_Lines)(user)
			if i < e.first || i >= e.first + e.count {return 0, 0, false}
			return e.id, i - e.first, true
		},
		extent = proc(user: rawptr, id: u64) -> (uint, uint, bool) {
			e := (^Entry_Lines)(user)
			if id != e.id {return 0, 0, false}
			return e.first, e.count, true
		},
	}
	return {lines = lines, viewport = 40, total = total}
}

follow_entry :: proc(found: bool, first, count, rel, abs_line, doc_lines: uint) -> (uint, bool) {
	if found {return min(first + min(rel, count - 1), doc_lines - 1), true}
	return min(abs_line, doc_lines - 1), true
}

@(test)
entry_identity_is_followed_and_retained :: proc(t: ^testing.T) {
	old := Entry_Lines{starts = {0, 20, 70, 90}, id = 9, first = 2, count = 2}
	a, err := capture(entry_geo(&old, 150), 77)
	testing.expect_value(t, err, Geometry_Error.None)
	testing.expect_value(t, a, Anchor{line = 2, offset = 7, has_entry = true, id = 9})
	saved := a
	moved := Entry_Lines{starts = {0, 10, 20, 110, 130}, id = 9, first = 3, count = 2}
	target, index, _, rerr := resolve(entry_geo(&moved, 190), a, follow_entry)
	testing.expect(t, rerr == .None && index == 3 && target == 117)
	// Another id at the same lines is not the saved entry.
	moved.id = 4
	target, index, _, rerr = resolve(entry_geo(&moved, 190), a, follow_entry)
	testing.expect(t, rerr == .None && index == 2 && target == 27)
	testing.expect_value(t, a, saved)
}

@(test)
fractional_and_short_extents_are_not_padded :: proc(t: ^testing.T) {
	starts := []f32{0}
	a, err := capture(geo(&starts, 40, 24), 0)
	testing.expect(t, err == .None && a.bottom)
	target, _, kind, _ := resolve(geo(&starts, 40, 24), a)
	testing.expect(t, kind == .Bottom && target == 0)
	trailing := []f32{0, 20.25, 70.5}
	a, err = capture(geo(&trailing, 40, 120.75), 80.0)
	testing.expect(t, err == .None && !a.bottom && a.line == 2 && a.offset == 9.5)
	a, err = capture(geo(&trailing, 40, 120.75), 80.25)
	testing.expect(t, err == .None && a.bottom)
}

live :: proc() -> State {
	s, _, _ := step({}, .Attach)
	return s
}

commit :: proc(s: State, v: u64, a: Anchor) -> (State, Effect, Denial) {
	n, fx, d := step(s, .Begin, {version = v, metrics_ok = true})
	if fx != .Proceed {return n, fx, d}
	return step(n, .Commit, {version = v, anchor = a})
}

@(test)
versions_are_strictly_ordered :: proc(t: ^testing.T) {
	s := live()
	for v in ([]u64{1, 3}) {
		fx: Effect
		s, fx, _ = commit(s, v, {})
		testing.expect_value(t, fx, Effect.Request_Display)
	}
	// 2 is stale, duplicate 3 refused, neither consumes a version.
	n, fx, d := step(s, .Begin, {version = 2, metrics_ok = true})
	testing.expect_value(t, d, Denial.Stale)
	testing.expect_value(t, fx, Effect.Refused)
	testing.expect_value(t, n.version, u64(3))
	n, _, d = step(s, .Begin, {version = 3, metrics_ok = true})
	testing.expect_value(t, d, Denial.Duplicate)
	// A refused call leaves committed identity and pending origin.
	testing.expect_value(t, n.version, s.version)
	testing.expect_value(t, n.anchor, s.anchor)
	testing.expect_value(t, n.pending, s.pending)
	// Corrected 4 then the maximum, after which nothing is newer.
	s, _, _ = commit(s, 4, {})
	s, _, _ = commit(s, max(u64), {})
	testing.expect_value(t, s.version, max(u64))
	_, _, d = step(s, .Begin, {version = max(u64), metrics_ok = true})
	testing.expect_value(t, d, Denial.Duplicate)
	_, _, d = step(s, .Begin, {version = 5, metrics_ok = true})
	testing.expect_value(t, d, Denial.Stale)
}

@(test)
zero_is_a_valid_first_version :: proc(t: ^testing.T) {
	s, fx, _ := commit(live(), 0, {})
	testing.expect_value(t, fx, Effect.Request_Display)
	testing.expect(t, s.has_version && s.version == 0)
	_, _, d := step(s, .Begin, {version = 0, metrics_ok = true})
	testing.expect_value(t, d, Denial.Duplicate)
}

@(test)
admission_gates :: proc(t: ^testing.T) {
	_, _, d := step({}, .Begin, {version = 1, metrics_ok = true})
	testing.expect_value(t, d, Denial.Not_Live) // not attached
	s := live()
	_, _, d = step(s, .Begin, {version = 1})
	testing.expect_value(t, d, Denial.No_Metrics)
	b, fx, _ := step(s, .Begin, {version = 1, metrics_ok = true})
	testing.expect_value(t, fx, Effect.Proceed)
	_, _, d = step(b, .Begin, {version = 9, metrics_ok = true})
	testing.expect_value(t, d, Denial.Nested)
	w, _, _ := step(s, .Work_Begin)
	_, _, d = step(w, .Begin, {version = 1, metrics_ok = true})
	testing.expect_value(t, d, Denial.Blocked)
	w, _, _ = step(w, .Work_End)
	_, fx, _ = step(w, .Begin, {version = 1, metrics_ok = true})
	testing.expect_value(t, fx, Effect.Proceed)
	// Abort releases the guard without consuming a version.
	a, _, _ := step(b, .Abort)
	testing.expect(t, !a.in_call && !a.has_version)
}

@(test)
pending_origin_survives_until_stable_publication :: proc(t: ^testing.T) {
	first := Anchor{line = 2, offset = 7}
	s, _, _ := commit(live(), 1, first)
	testing.expect(t, s.pending)
	// A newer delivery keeps the original anchor and advances the serial.
	serial1 := s.serial
	s, _, _ = commit(s, 3, Anchor{bottom = true})
	testing.expect_value(t, s.anchor, first)
	testing.expect(t, s.serial > serial1)
	// Resize and a stale or obsolete publication keep it.
	s, _, _ = step(s, .Resize)
	testing.expect(t, s.pending)
	s, _, _ = step(s, .Publish, {serial = serial1, current = true})
	testing.expect(t, s.pending)
	s, _, _ = step(s, .Publish, {serial = s.serial, current = false})
	testing.expect(t, s.pending)
	// A stable publication of the latest correction clears it, even at a clamp.
	s, _, _ = step(s, .Publish, {serial = s.serial, current = true})
	testing.expect(t, !s.pending)
	// An explicit scroll cancels a fresh correction.
	s, _, _ = commit(s, 4, first)
	testing.expect(t, s.pending)
	s, _, _ = step(s, .Scroll)
	testing.expect(t, !s.pending)
}

@(test)
exhaustion_busy_and_counter_limits :: proc(t: ^testing.T) {
	// An exhausted correction serial refuses the commit and keeps the old version.
	e := State{phase = .Live, in_call = true, has_version = true, version = 5, serial = max(u64)}
	n, fx, d := step(e, .Commit, {version = 6})
	testing.expect_value(t, fx, Effect.Refused)
	testing.expect_value(t, d, Denial.Exhausted)
	testing.expect(t, !n.in_call && n.version == 5 && !n.pending)
	// Externally observed busy work blocks admission without touching state.
	b, bfx, bd := step(live(), .Begin, {version = 1, metrics_ok = true, busy = true})
	testing.expect_value(t, bfx, Effect.Refused)
	testing.expect_value(t, bd, Denial.Blocked)
	testing.expect(t, !b.in_call && b.refusals == 1)
	// Ending work that never began does not underflow.
	w, _, _ := step(live(), .Work_End)
	testing.expect_value(t, w.work, u32(0))
	// Counters saturate instead of wrapping.
	sat := State{phase = .Live, refusals = max(u32)}
	r, _, _ := step(sat, .Begin, {version = 1})
	testing.expect_value(t, r.refusals, max(u32))
	// A publication with nothing pending is a no-op.
	p, _, _ := step(live(), .Publish, {serial = 0, current = true})
	testing.expect(t, !p.pending)
}

@(test)
terminal_revokes_replacement :: proc(t: ^testing.T) {
	for ev in ([]Event{.Stop, .Fail, .Quiesce, .Close}) {
		s, _, _ := step(live(), ev)
		_, fx, d := step(s, .Begin, {version = 1, metrics_ok = true})
		testing.expect_value(t, fx, Effect.Refused)
		testing.expect_value(t, d, Denial.Not_Live)
	}
	// A transaction in flight when quiesce arrives cannot commit.
	b, _, _ := step(live(), .Begin, {version = 1, metrics_ok = true})
	q, _, _ := step(b, .Quiesce)
	c, fx, d := step(q, .Commit, {version = 1})
	testing.expect_value(t, fx, Effect.Refused)
	testing.expect_value(t, d, Denial.Not_Live)
	testing.expect(t, !c.has_version && !c.in_call && !c.pending)
	// Commit without Begin is refused.
	_, _, d = step(live(), .Commit, {version = 1})
	testing.expect_value(t, d, Denial.No_Transaction)
	// Close during a correction drops it.
	p, _, _ := commit(live(), 1, {})
	cl, _, _ := step(p, .Close)
	testing.expect(t, !cl.pending)
}
