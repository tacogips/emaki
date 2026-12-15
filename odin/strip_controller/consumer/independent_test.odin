package strip_controller_consumer

// Independent tests. Each one checks the controller against an oracle that does
// not share the controller's code path: a raw strip reducer driven in lockstep,
// a brute-force nearest-column search, gesture's own glide_step, hit rectangles
// re-derived from layout rows, or counting allocators. Everything goes through
// the public API. Expected values that were derived by hand are listed in
// tests.md.

import "base:runtime"
import "core:math"
import "core:mem"
import "core:testing"
import ctl ".."
import strip "../../strip"
import layout "../../strip_layout"
import gest "../../strip_gesture"

// ---------------------------------------------------------------------------
// Oracles and invariant checks

Ids :: struct {
	v: [64]u64,
	n: int,
}

ids_of :: proc(h: ^Host) -> Ids {
	out: Ids
	n, st := ctl.pane_ids(&h.c, out.v[:])
	if st == .Ok {
		out.n = n
	}
	return out
}

// strip_ids lists pane IDs in strip order straight from the reducer.
strip_ids :: proc(s: ^strip.Strip, out: []u64) -> int {
	snap, _ := strip.snapshot(s)
	n := 0
	for ci in 0 ..< snap.columns {
		info, _ := strip.column_at(s, ci)
		for pi in 0 ..< info.panes {
			id, _ := strip.pane_at(s, ci, pi)
			if n < len(out) {
				out[n] = id
			}
			n += 1
		}
	}
	return n
}

// walk_ids lists pane IDs in strip order through the per-column observers
// (snapshot, column_panes, column_pane), not through pane_ids.
walk_ids :: proc(c: ^ctl.Controller, out: []u64) -> int {
	snap, _ := ctl.snapshot(c)
	n := 0
	for ci in 0 ..< snap.columns {
		count, _ := ctl.column_panes(c, ci)
		for pi in 0 ..< count {
			id, _ := ctl.column_pane(c, ci, pi)
			if n < len(out) {
				out[n] = id
			}
			n += 1
		}
	}
	return n
}

// check_registry: the registry is a bijection with the reducer's panes, in
// order, with positive finite weights. Every pane is checked.
check_registry :: proc(t: ^testing.T, h: ^Host) {
	got := ids_of(h)
	raw: [64]u64
	n := walk_ids(&h.c, raw[:])
	testing.expect_value(t, got.n, n)
	testing.expect_value(t, ctl.pane_count(&h.c), n)
	for i in 0 ..< min(n, len(raw)) {
		testing.expect_value(t, got.v[i], raw[i])
		info, ok := ctl.entry_info(&h.c, raw[i])
		testing.expect(t, ok)
		testing.expect(t, info.weight > 0 && layout.is_finite(info.weight))
		for j in 0 ..< i {
			testing.expect(t, raw[j] != raw[i])
		}
	}
}

// check_frame re-derives screen hits from the layout rows and compares them to
// the published hits, and checks mounted chrome counts.
check_frame :: proc(t: ^testing.T, h: ^Host, f: ctl.Frame) {
	if f.status != .Ok {
		testing.expect_value(t, f.status, ctl.Status.Ok)
		return
	}
	raw: [64]u64
	n := walk_ids(&h.c, raw[:])
	testing.expect_value(t, len(f.layout.panes), n)
	for row, i in f.layout.panes {
		if i < n {
			testing.expect_value(t, row.id, raw[i])
		}
	}
	nh := 0
	for row in f.layout.panes {
		if row.tier == .Offscreen {
			continue
		}
		if nh >= len(f.hits) {
			testing.expect(t, false, "missing hit for a mounted pane")
			return
		}
		hit := f.hits[nh]
		testing.expect_value(t, hit.id, row.id)
		d := row.display
		want := gest.Rect{f.origin.x + f32(d.x), f.origin.y + f32(d.y), f32(d.w), f32(d.h)}
		testing.expect_value(t, hit.rect, want)
		_, registered := ctl.entry_info(&h.c, hit.id)
		testing.expect(t, registered)
		nh += 1
	}
	testing.expect_value(t, nh, len(f.hits))
	mounted, dividers := 0, 0
	for col in f.layout.columns {
		if col.tier != .Offscreen {
			mounted += 1
			if col.panes > 0 {
				dividers += col.panes - 1
			}
		}
	}
	testing.expect_value(t, len(f.layout.headers), mounted)
	testing.expect_value(t, len(f.layout.dividers), dividers)
	testing.expect(t, layout.is_finite(f.scale) && f.scale > 0)
}

// verify paints one frame and checks the frame and the registry.
verify :: proc(t: ^testing.T, h: ^Host) -> ctl.Frame {
	f := tick(h, 16)
	check_frame(t, h, f)
	check_registry(t, h)
	return f
}

// nearest_column is a brute-force oracle for snap_target: the column whose
// center is nearest to pos + viewport / 2, the first index winning ties.
nearest_column :: proc(c: ^ctl.Controller, vp: u64, pos: f64) -> u64 {
	snap, _ := ctl.snapshot(c)
	target := 2 * pos + f64(vp)
	best := u64(0)
	best_d := math.inf_f64(1)
	for i in 0 ..< snap.columns {
		left, right, ok := ctl.column_bounds(c, i)
		if !ok {
			continue
		}
		d := abs(f64(left) + f64(right) - target)
		if d < best_d {
			best_d = d
			best = i
		}
	}
	return best
}

header_center :: proc(h: ^Host, column: u64) -> (pos: gest.Pos, ok: bool) {
	f := h.frame
	for hd in f.layout.headers {
		if hd.column != column {
			continue
		}
		cx := f.origin.x + f32(hd.rect.x + hd.rect.w / 2)
		cy := f.origin.y + f32(hd.rect.y + hd.rect.h / 2)
		if cx >= f.origin.x && cx < f.origin.x + f32(f.viewport) {
			return gest.Pos{cx, cy}, true
		}
	}
	return {}, false
}

Lcg :: struct {
	s: u64,
}

lcg_next :: proc(r: ^Lcg) -> u64 {
	r.s = r.s * 6364136223846793005 + 1442695040888963407
	return r.s >> 33
}

HALF :: strip.Width_Spec{kind = .Proportion, num = 1, den = 2}

// ---------------------------------------------------------------------------
// Differential: commands against a raw reducer

@(test)
test_diff_actions_match_a_raw_reducer_event_for_event :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	lim := ctl.Limits{columns = 8, panes = 8, stack = 8, title_bytes = 64, triggers = 2}
	testing.expect_value(t, host_open(&h, lim, ctl.default_config()), ctl.Status.Ok)
	absorb(&h, ctl.measure(&h.c, gest.Pos{10, 20}, 1200, 524, nil))

	reference: strip.Strip
	testing.expect_value(t, strip.init(&reference, strip.Config{min_width = 1, gap = 8, center = .Never}), strip.Status.Ok)
	defer strip.release(&reference)

	titles := [5]string{"a", "b", "c", "d", "e"}
	for title in titles {
		added := add(&h, title, HALF)
		testing.expect_value(t, added.status, ctl.Status.Ok)
		ref := strip.apply(&reference, strip.cmd_insert_column_after(added.id, HALF), 1200)
		testing.expect_value(t, ref.status, strip.Status.Ok)
	}
	rng := Lcg{s = 12345}
	for step in 0 ..< 400 {
		act := ctl.Command_Action(u8(lcg_next(&rng) % 11))
		got := ctl.action(&h.c, act)
		want := strip.apply(&reference, ctl.action_command(act), 1200)
		testing.expectf(t, (got.status == .Ok) == (want.status == .Ok), "step %d %v: controller %v reducer %v", step, act, got.status, want.status)
		if want.status == .Ok && got.status == .Ok {
			testing.expectf(t, got.count == want.count, "step %d %v: %d events, reducer %d", step, act, got.count, want.count)
			for i in 0 ..< min(got.count, want.count) {
				testing.expectf(t, got.events[i] == want.events[i], "step %d %v event %d differs", step, act, i)
			}
		}
		a, _ := ctl.snapshot(&h.c)
		b, _ := strip.snapshot(&reference)
		testing.expectf(t, a == b, "step %d %v: snapshots differ: %v vs %v", step, act, a, b)
		check_registry(t, &h)
		mine: [16]u64
		theirs: [16]u64
		testing.expect_value(t, walk_ids(&h.c, mine[:]), strip_ids(&reference, theirs[:]))
		testing.expect(t, mine == theirs)
		f := tick(&h, 16)
		check_frame(t, &h, f)
	}
}

// ---------------------------------------------------------------------------
// Differential: wheel commit against a brute-force oracle

@(test)
test_diff_wheel_column_commit_matches_nearest_center :: proc(t: ^testing.T) {
	deltas := [?]f64{-30, -200, -450, -900, 300, 700, -3000, 3000}
	for dx in deltas {
		h: Host
		defer host_close(&h)
		testing.expect(t, standard_setup(&h, 4))
		h.now += 1000
		started := wheel(&h, dx, 0)
		testing.expect(t, started.consumed && started.has_deadline)
		shown := tick(&h, 0) // the visual position the commit must use
		pos := layout.pos_to_f64(shown.position)
		want := nearest_column(&h.c, 1200, pos)
		h.now = started.deadline_ms // the host clock reaches the wake before it fires
		fired := absorb(&h, ctl.timer(&h.c, started.token, h.now))
		testing.expect_value(t, fired.status, ctl.Status.Ok)
		snap, _ := ctl.snapshot(&h.c)
		testing.expectf(t, snap.focus_column == want, "dx %v at %v: focus %d want %d", dx, pos, snap.focus_column, want)
		testing.expect(t, settle(&h))
	}
}

@(test)
test_diff_wheel_free_commit_rounds_half_up :: proc(t: ^testing.T) {
	deltas := [?]f64{-100.5, -37.25, 41.5, -0.5, 250.75}
	for dx in deltas {
		cfg := ctl.default_config()
		cfg.wheel_snap = .Free
		h: Host
		defer host_close(&h)
		testing.expect(t, standard_setup(&h, 4, cfg))
		h.now += 1000
		started := wheel(&h, dx, 0)
		testing.expect(t, started.consumed)
		shown := tick(&h, 0)
		pos := layout.pos_to_f64(shown.position)
		want := u64(math.floor(pos + 0.5))
		h.now = started.deadline_ms
		absorb(&h, ctl.timer(&h.c, started.token, h.now))
		snap, _ := ctl.snapshot(&h.c)
		testing.expectf(t, snap.camera_x == want, "dx %v: camera %d want %d (position %v)", dx, snap.camera_x, want, pos)
		testing.expect(t, settle(&h))
	}
}

// ---------------------------------------------------------------------------
// Differential: glide clock starts at release

@(test)
test_diff_first_glide_step_uses_time_since_release :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	down(&h, .Right, pos)
	x := pos.x
	for _ in 0 ..< 6 {
		h.now += 5
		x += 20
		move(&h, gest.Pos{x, pos.y})
	}
	h.now += 1
	released := up(&h, .Right, gest.Pos{x, pos.y})
	testing.expect(t, released.consumed && released.redraw_next_frame)
	glide, live := ctl.glide_state(&h.c)
	testing.expect(t, live)
	ref := glide
	_ = gest.glide_step(&ref, f32(f64(16) / 1000.0))
	shown := tick(&h, 16)
	testing.expect_value(t, shown.status, ctl.Status.Ok)
	got := layout.pos_to_f64(shown.position)
	testing.expectf(t, abs(got - f64(ref.pos)) < 0.05, "first glide frame at %v, 16 ms of glide gives %v", got, ref.pos)
	testing.expect(t, settle(&h))
}

// ---------------------------------------------------------------------------
// Boundary: wheel timer arithmetic

@(test)
test_boundary_wheel_replacement_and_deadline_edges :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	h.now += 1000
	t0 := h.now
	first := wheel(&h, -50, 0)
	h.now = t0 + 100
	second := wheel(&h, -50, 0)
	testing.expect_value(t, first.deadline_ms, t0 + 150)
	testing.expect_value(t, second.deadline_ms, t0 + 250)
	testing.expect(t, first.token != second.token)
	// The first wake, at its own deadline, is stale and must not commit.
	stale := ctl.timer(&h.c, first.token, t0 + 150)
	testing.expect_value(t, stale.status, ctl.Status.Stale)
	testing.expect(t, !stale.consumed)
	testing.expect_value(t, stale.count, 0)
	testing.expect(t, stale.has_deadline, "the replacement timer stays armed")
	testing.expect_value(t, stale.deadline_ms, t0 + 250)
	// One millisecond early: no commit, deadline kept.
	early := ctl.timer(&h.c, second.token, t0 + 249)
	testing.expect_value(t, early.status, ctl.Status.Ok)
	testing.expect(t, !early.consumed && early.count == 0)
	testing.expect_value(t, early.deadline_ms, t0 + 250)
	// Exactly at the deadline: one commit, then every later wake is stale.
	fired := ctl.timer(&h.c, second.token, t0 + 250)
	testing.expect_value(t, fired.status, ctl.Status.Ok)
	testing.expect(t, fired.consumed && !fired.has_deadline)
	testing.expect_value(t, ctl.timer(&h.c, second.token, t0 + 250).status, ctl.Status.Stale)
	testing.expect_value(t, ctl.timer(&h.c, second.token, t0 + 9999).status, ctl.Status.Stale)
	check_registry(t, &h)
}

@(test)
test_boundary_wheel_deadline_overflow_is_rejected_before_any_change :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	before, _ := ctl.snapshot(&h.c)
	late := h.now + 1000
	// One past the last representable deadline.
	bad := ctl.wheel(&h.c, ctl.Wheel_Event{dx = -50, time_ms = max(u64) - ctl.WHEEL_SETTLE_MS + 1})
	testing.expect_value(t, bad.status, ctl.Status.Unrepresentable)
	testing.expect(t, !bad.consumed && !bad.has_deadline)
	// The rejection did not advance the clock or leave a pending burst.
	good := ctl.wheel(&h.c, ctl.Wheel_Event{dx = -50, time_ms = late})
	testing.expect_value(t, good.status, ctl.Status.Ok)
	testing.expect(t, good.has_deadline)
	testing.expect_value(t, good.deadline_ms, late + ctl.WHEEL_SETTLE_MS)
	after, _ := ctl.snapshot(&h.c)
	testing.expect(t, before == after, "a pending burst never touches the logical camera")
	// The last representable deadline is accepted on a fresh controller.
	h2: Host
	defer host_close(&h2)
	testing.expect(t, standard_setup(&h2, 4))
	edge := ctl.wheel(&h2.c, ctl.Wheel_Event{dx = -50, time_ms = max(u64) - ctl.WHEEL_SETTLE_MS})
	testing.expect_value(t, edge.status, ctl.Status.Ok)
	testing.expect_value(t, edge.deadline_ms, max(u64))
	fired := ctl.timer(&h2.c, edge.token, max(u64))
	testing.expect_value(t, fired.status, ctl.Status.Ok)
	testing.expect(t, fired.consumed)
}

@(test)
test_boundary_reversed_clock_is_rejected_everywhere_without_effect :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	now := h.now
	before, _ := ctl.snapshot(&h.c)
	ids := ids_of(&h)
	p := ctl.Pointer{button = .Right, pos = pos, time_ms = now - 1, generation = h.gen, over_strip = true, any_button = true}
	testing.expect_value(t, ctl.pointer_down(&h.c, p).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.pointer_move(&h.c, p).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.pointer_up(&h.c, p).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.wheel(&h.c, ctl.Wheel_Event{dx = -50, time_ms = now - 1}).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.pinch(&h.c, .Started, -0.5, now - 1).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.deactivate(&h.c, now - 1).status, ctl.Status.Invalid_Input)
	_, late := ctl.frame(&h.c, now - 1)
	testing.expect_value(t, late.status, ctl.Status.Invalid_Input)
	after, _ := ctl.snapshot(&h.c)
	testing.expect(t, before == after)
	testing.expect(t, ids == ids_of(&h))
	// Equal times are accepted by every entry point and press nothing.
	p.time_ms = now
	testing.expect_value(t, ctl.pointer_move(&h.c, p).status, ctl.Status.Ok)
	testing.expect_value(t, ctl.wheel(&h.c, ctl.Wheel_Event{dy = 5, time_ms = now}).status, ctl.Status.Ok)
	testing.expect_value(t, ctl.deactivate(&h.c, now).status, ctl.Status.Ok)
	_, same := ctl.frame(&h.c, now)
	testing.expect_value(t, same.status, ctl.Status.Ok)
}

// ---------------------------------------------------------------------------
// Boundary: pinch

@(test)
test_boundary_pinch_thresholds_are_strict_and_reset :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	now := h.now
	enter := f64(0.85)
	leave := f64(1.15)
	// Exactly 0.85 does not enter; a hair below does.
	testing.expect_value(t, ctl.pinch(&h.c, .Started, enter - 1, now).status, ctl.Status.Ok)
	snap, _ := ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Normal)
	testing.expect_value(t, ctl.pinch(&h.c, .Changed, -1e-6, now).status, ctl.Status.Ok)
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Overview)
	testing.expect_value(t, snap.mode.zoom_pct, 45)
	// Exactly 1.15 does not leave; a hair above does, onto the focused column.
	focus := snap.focus_column
	testing.expect_value(t, ctl.pinch(&h.c, .Started, leave - 1, now).status, ctl.Status.Ok)
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Overview)
	testing.expect_value(t, ctl.pinch(&h.c, .Changed, 1e-6, now).status, ctl.Status.Ok)
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Normal)
	testing.expect_value(t, snap.focus_column, focus)
	testing.expect(t, settle(&h))
	check_registry(t, &h)

	// A second Started resets the accumulated factor to 1.
	h.now += 10
	now = h.now
	ctl.pinch(&h.c, .Started, -0.1, now)
	ctl.pinch(&h.c, .Started, -0.1, now) // 0.9, not 0.81
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Normal)
	ctl.pinch(&h.c, .Changed, -0.1, now) // 0.81
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Overview)
}

@(test)
test_boundary_pinch_rejects_malformed_values_and_resets :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	now := h.now
	nan := math.nan_f64()
	inf := math.inf_f64(1)
	testing.expect_value(t, ctl.pinch(&h.c, .Started, nan, now).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.pinch(&h.c, .Started, inf, now).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.pinch(&h.c, ctl.Pinch_Phase(9), 0.1, now).status, ctl.Status.Invalid_Input)
	// Zero and negative factors are rejected and reset the sequence to 1.
	ctl.pinch(&h.c, .Started, -0.1, now) // 0.9
	testing.expect_value(t, ctl.pinch(&h.c, .Changed, -1, now).status, ctl.Status.Invalid_Input) // 0
	testing.expect_value(t, ctl.pinch(&h.c, .Changed, -2, now).status, ctl.Status.Invalid_Input) // negative
	ctl.pinch(&h.c, .Changed, -0.1, now) // 1 * 0.9: the 0.9 before the failure is gone
	snap, _ := ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Normal)
}

// ---------------------------------------------------------------------------
// Boundary: pan threshold and click replay

@(test)
test_boundary_release_only_displacement_3_9_versus_4 :: proc(t: ^testing.T) {
	distances := [?]f32{3.9, 4.0}
	for dist in distances {
		h: Host
		defer host_close(&h)
		testing.expect(t, standard_setup(&h, 4))
		pos, id, visible := visible_center(&h)
		testing.expect(t, visible)
		before, _ := ctl.snapshot(&h.c)
		down(&h, .Right, pos)
		h.now += 10
		release_at := gest.Pos{pos.x + dist, pos.y}
		released := up(&h, .Right, release_at)
		testing.expect(t, released.consumed)
		testing.expect_value(t, released.capture, ctl.Capture.Release)
		after, _ := ctl.snapshot(&h.c)
		if dist < 4 {
			testing.expect(t, released.has_replay, "below the threshold the click is replayed")
			testing.expect_value(t, released.replay.target, id)
			testing.expect(t, released.replay.down.synthetic && released.replay.up.synthetic)
			testing.expect_value(t, released.replay.down.button, ctl.Button.Right)
			testing.expect_value(t, released.replay.down.pos, pos)
			testing.expect_value(t, released.replay.up.pos, release_at)
			testing.expect(t, ctl.replay_valid(&h.c, released.replay))
			testing.expect(t, before == after)
		} else {
			testing.expect(t, !released.has_replay, "at the threshold it is a drag")
			testing.expect_value(t, after.camera_x + 4, before.camera_x)
		}
		testing.expect(t, settle(&h))
	}
}

@(test)
test_boundary_release_across_the_pane_edge_drops_the_click :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	f := h.frame
	found := false
	press, release: gest.Pos
	for hit in f.hits {
		r := hit.rect
		right := r.x + r.w
		cy := r.y + r.h / 2
		candidate_press := gest.Pos{right - 1, cy}
		candidate_release := gest.Pos{right + 2, cy} // 3 px away, expected in the gap
		_, lands_in_pane := gest.pane_at(candidate_release, f.hits)
		if candidate_press.x >= f.origin.x && candidate_release.x < f.origin.x + f32(f.viewport) && !lands_in_pane {
			press = candidate_press
			release = candidate_release
			found = true
			break
		}
	}
	testing.expect(t, found)
	r1 := down(&h, .Right, press)
	testing.expect(t, r1.consumed)
	h.now += 5
	r2 := up(&h, .Right, release)
	testing.expect(t, r2.consumed)
	testing.expect(t, !r2.has_replay)
	testing.expect_value(t, r2.count, 0)
	testing.expect(t, !h.captured)
}

@(test)
test_boundary_measure_changes_invalidate_deferred_clicks :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	down(&h, .Right, pos)
	released := up(&h, .Right, pos)
	testing.expect(t, released.has_replay && ctl.replay_valid(&h.c, released.replay))
	// Repeating the same measurement is a no-op.
	same := ctl.measure(&h.c, gest.Pos{10, 20}, 1200, 524, nil)
	testing.expect_value(t, same.status, ctl.Status.Ok)
	testing.expect_value(t, same.count, 0)
	testing.expect(t, !same.redraw_now)
	testing.expect(t, ctl.replay_valid(&h.c, released.replay))
	// Origin, height and clip changes each invalidate placement.
	testing.expect_value(t, ctl.measure(&h.c, gest.Pos{11, 20}, 1200, 524, nil).status, ctl.Status.Ok)
	testing.expect(t, !ctl.replay_valid(&h.c, released.replay))
	settle(&h)
	pos, _, _ = visible_center(&h)
	down(&h, .Right, pos)
	released = up(&h, .Right, pos)
	testing.expect(t, released.has_replay)
	testing.expect_value(t, ctl.measure(&h.c, gest.Pos{11, 20}, 1200, 500, nil).status, ctl.Status.Ok)
	testing.expect(t, !ctl.replay_valid(&h.c, released.replay))
	settle(&h)
	pos, _, _ = visible_center(&h)
	down(&h, .Right, pos)
	released = up(&h, .Right, pos)
	testing.expect(t, released.has_replay)
	clip := gest.Rect{0, 0, 5000, 5000}
	testing.expect_value(t, ctl.measure(&h.c, gest.Pos{11, 20}, 1200, 500, clip).status, ctl.Status.Ok)
	testing.expect(t, !ctl.replay_valid(&h.c, released.replay))
	testing.expect(t, settle(&h))
}

@(test)
test_boundary_occluded_unsupported_and_unmatched_buttons_pass :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	// Occluded: the host says the pointer is not over the strip.
	hidden := pointer(&h, .Right, pos)
	hidden.over_strip = false
	r := ctl.pointer_down(&h.c, hidden)
	testing.expect(t, !r.consumed && r.capture == .None)
	testing.expect(t, !ctl.pointer_up(&h.c, hidden).consumed)
	// An occluded left press does not hold wheel input back.
	hidden.button = .Left
	ctl.pointer_down(&h.c, hidden)
	h.now += 1000
	testing.expect(t, wheel(&h, -50, 0).consumed)
	hidden.time_ms = h.now
	ctl.pointer_up(&h.c, hidden)
	// Unsupported and unmatched buttons are tracked but never claim a pan.
	h.now += 1000
	for button in ([?]ctl.Button{.Other, .Middle}) {
		pressed := down(&h, button, pos)
		testing.expect(t, !pressed.consumed && pressed.capture == .None)
		testing.expect(t, !up(&h, button, pos).consumed)
	}
	// An extra modifier on Right does not match the bare trigger.
	extra := down(&h, .Right, pos, gest.Pan_Modifiers{shift = true})
	testing.expect(t, !extra.consumed)
	up(&h, .Right, pos)
	testing.expect(t, !h.captured)
}

// ---------------------------------------------------------------------------
// Boundary: capacity table

@(test)
test_boundary_capacity_exact_and_one_short :: proc(t: ^testing.T) {
	// K: a stack of two fits exactly with stack = 2 and not with stack = 1.
	for stack in 1 ..= 2 {
		h: Host
		defer host_close(&h)
		lim := ctl.Limits{columns = 4, panes = 4, stack = stack, title_bytes = 8, triggers = 2}
		testing.expect_value(t, host_open(&h, lim, ctl.default_config()), ctl.Status.Ok)
		absorb(&h, ctl.measure(&h.c, gest.Pos{}, 1200, 524, nil))
		add(&h, "a")
		add(&h, "b")
		absorb(&h, ctl.command(&h.c, strip.cmd_focus_column(0)))
		before, _ := ctl.snapshot(&h.c)
		r := ctl.action(&h.c, .Consume_Into_Column)
		after, _ := ctl.snapshot(&h.c)
		if stack == 2 {
			testing.expect_value(t, r.status, ctl.Status.Ok)
			testing.expect_value(t, after.columns, 1)
		} else {
			testing.expect_value(t, r.status, ctl.Status.Insufficient_Capacity)
			testing.expect_value(t, r.count, 0)
			testing.expect(t, before == after, "a refused consume changes nothing")
		}
		check_registry(t, &h)
	}
	// C: expel needs one extra column.
	{
		h: Host
		defer host_close(&h)
		lim := ctl.Limits{columns = 2, panes = 4, stack = 4, title_bytes = 8, triggers = 2}
		testing.expect_value(t, host_open(&h, lim, ctl.default_config()), ctl.Status.Ok)
		absorb(&h, ctl.measure(&h.c, gest.Pos{}, 1200, 524, nil))
		add(&h, "a")
		add(&h, "b")
		absorb(&h, ctl.command(&h.c, strip.cmd_focus_column(0)))
		testing.expect_value(t, ctl.action(&h.c, .Consume_Into_Column).status, ctl.Status.Ok) // 1 column, 2 panes
		testing.expect_value(t, add(&h, "c").status, ctl.Status.Ok) // 2 columns: at the limit
		testing.expect_value(t, add(&h, "d").status, ctl.Status.Insufficient_Capacity)
		absorb(&h, ctl.command(&h.c, strip.cmd_focus_column(0)))
		before, _ := ctl.snapshot(&h.c)
		expel := ctl.action(&h.c, .Expel_From_Column)
		testing.expect_value(t, expel.status, ctl.Status.Insufficient_Capacity)
		after, _ := ctl.snapshot(&h.c)
		testing.expect(t, before == after)
		check_registry(t, &h)
	}
	// B: exact bytes fit, one more does not, and removal reclaims.
	{
		h: Host
		defer host_close(&h)
		lim := ctl.Limits{columns = 4, panes = 4, stack = 2, title_bytes = 4, triggers = 2}
		testing.expect_value(t, host_open(&h, lim, ctl.default_config()), ctl.Status.Ok)
		testing.expect_value(t, add(&h, "abcd").status, ctl.Status.Ok)
		testing.expect_value(t, add(&h, "e").status, ctl.Status.Insufficient_Capacity)
		testing.expect_value(t, add(&h, "").status, ctl.Status.Ok) // empty titles cost nothing
		absorb(&h, ctl.close_pane(&h.c, 0))
		testing.expect_value(t, add(&h, "wxyz").status, ctl.Status.Ok)
		info, ok := ctl.entry_info(&h.c, 2)
		testing.expect(t, ok)
		testing.expect_value(t, info.title, "wxyz")
		check_registry(t, &h)
	}
	// T: trigger list lengths against the limit.
	for want in 0 ..= 3 {
		h: Host
		defer host_close(&h)
		lim := ctl.Limits{columns = 1, panes = 1, stack = 1, title_bytes = 0, triggers = 2}
		list: [3]gest.Pan_Trigger
		list[0] = {button = .Middle}
		list[1] = {button = .Right}
		list[2] = {button = .Left, modifiers = {alt = true}}
		cfg := ctl.default_config()
		cfg.default_triggers = false
		cfg.triggers = list[:want]
		st := host_open(&h, lim, cfg)
		testing.expect_value(t, st, ctl.Status.Ok if want <= 2 else ctl.Status.Insufficient_Capacity)
	}
}

// ---------------------------------------------------------------------------
// Boundary: malformed input never changes state

@(test)
test_boundary_malformed_values_leave_state_untouched :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 3))
	nan32 := f32(math.nan_f64())
	inf32 := f32(math.inf_f64(1))
	nan := math.nan_f64()
	inf := math.inf_f64(1)
	// Registration and command tags.
	bad_kind := add(&h, "x")
	testing.expect_value(t, bad_kind.status, ctl.Status.Ok)
	absorb(&h, ctl.close_pane(&h.c, bad_kind.id))
	before, _ := ctl.snapshot(&h.c)
	ids := ids_of(&h)
	testing.expect_value(t, ctl.add_pane(&h.c, ctl.Pane_Kind(99), "y", HALF).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.command(&h.c, strip.Command{kind = strip.Command_Kind(200)}).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.open_pane(&h.c, 9999).status, ctl.Status.Invalid_Input)
	// Unknown keys pass; an out-of-range key tag passes as well.
	passed := ctl.key(&h.c, ctl.Chord{ctl.Key(99), {platform = true}}, true)
	testing.expect(t, passed.status == .Ok && !passed.consumed)
	// Pointer values.
	pos, _, _ := visible_center(&h)
	p := pointer(&h, .Right, pos)
	p.pos.y = nan32
	testing.expect_value(t, ctl.pointer_down(&h.c, p).status, ctl.Status.Invalid_Input)
	p.pos.y = inf32
	testing.expect_value(t, ctl.pointer_move(&h.c, p).status, ctl.Status.Invalid_Input)
	p.pos.y = -inf32
	testing.expect_value(t, ctl.pointer_up(&h.c, p).status, ctl.Status.Invalid_Input)
	// Wheel values.
	testing.expect_value(t, ctl.wheel(&h.c, ctl.Wheel_Event{dx = nan, time_ms = h.now}).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.wheel(&h.c, ctl.Wheel_Event{dy = inf, time_ms = h.now}).status, ctl.Status.Invalid_Input)
	// Measurements.
	bad_measure := [?]struct {
		w:      u64,
		height: f64,
		origin: gest.Pos,
	}{{0, 524, {}}, {100, nan, {}}, {100, inf, {}}, {100, -1, {}}, {100, 524, {nan32, 0}}, {100, 524, {0, inf32}}}
	for m in bad_measure {
		testing.expect_value(t, ctl.measure(&h.c, m.origin, m.w, m.height, nil).status, ctl.Status.Invalid_Input)
	}
	bad_clip := gest.Rect{0, 0, nan32, 10}
	testing.expect_value(t, ctl.measure(&h.c, gest.Pos{}, 100, 524, bad_clip).status, ctl.Status.Invalid_Input)
	// Nothing above changed anything.
	after, _ := ctl.snapshot(&h.c)
	testing.expect(t, before == after)
	testing.expect(t, ids == ids_of(&h))
	// The failed adds consumed no ID: the next fresh pane follows the one closed above.
	next := add(&h, "z")
	testing.expect_value(t, next.id, bad_kind.id + 1)
	absorb(&h, ctl.close_pane(&h.c, next.id))
	testing.expect(t, settle(&h))
	check_registry(t, &h)
	// Tiny but legal measurements still produce frames.
	testing.expect_value(t, absorb(&h, ctl.measure(&h.c, gest.Pos{}, 1, 0, nil)).status, ctl.Status.Ok)
	testing.expect(t, settle(&h))
	testing.expect_value(t, absorb(&h, ctl.measure(&h.c, gest.Pos{10, 20}, 1200, 524, nil)).status, ctl.Status.Ok)
	testing.expect(t, settle(&h))
	check_frame(t, &h, h.frame)
}

// ---------------------------------------------------------------------------
// Boundary: dividers

build_stack :: proc(t: ^testing.T, h: ^Host) -> (above, below: u64, mid: gest.Pos) {
	testing.expect(t, standard_setup(h, 3))
	absorb(h, ctl.key(&h.c, ctl.Chord{.H, {platform = true}}, true))
	absorb(h, ctl.key(&h.c, ctl.Chord{.H, {platform = true}}, true))
	consumed := absorb(h, ctl.key(&h.c, ctl.Chord{.Comma, {platform = true}}, true))
	testing.expect(t, consumed.consumed)
	testing.expect(t, settle(h))
	f := h.frame
	testing.expect(t, len(f.layout.dividers) >= 1)
	if len(f.layout.dividers) == 0 {
		return
	}
	d := f.layout.dividers[0]
	above = d.above
	loc, _ := ctl.pane_location(&h.c, above)
	below, _ = ctl.column_pane(&h.c, loc.column, loc.index + 1)
	mid = gest.Pos{f.origin.x + f32(d.rect.x + d.rect.w / 2), f.origin.y + f32(d.rect.y + d.rect.h / 2)}
	return
}

@(test)
test_boundary_divider_extremes_keep_the_pair_sum_and_minimum :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	above, below, mid := build_stack(t, &h)
	testing.expect(t, down(&h, .Left, mid).consumed)
	// Far below the minimum pane height: the divider stops at 80 px.
	h.now += 5
	testing.expect_value(t, move(&h, gest.Pos{mid.x, mid.y + 10000}).status, ctl.Status.Ok)
	wa, _ := ctl.entry_info(&h.c, above)
	wb, _ := ctl.entry_info(&h.c, below)
	testing.expect(t, abs(wa.weight + wb.weight - 2) < 1e-9)
	// The pair shares height - dividers; the divider stops MIN_PANE_H from either end.
	pair := 524.0 - layout.HEADER_H - layout.DIVIDER_H
	wide := 2 * (pair - layout.MIN_PANE_H) / pair
	narrow := 2 * layout.MIN_PANE_H / pair
	testing.expect(t, abs(wa.weight - wide) < 1e-6 && abs(wb.weight - narrow) < 1e-6)
	// And all the way back: incremental dy from the last y, not from the press.
	h.now += 5
	move(&h, gest.Pos{mid.x, mid.y - 10000})
	wa, _ = ctl.entry_info(&h.c, above)
	wb, _ = ctl.entry_info(&h.c, below)
	testing.expect(t, abs(wa.weight + wb.weight - 2) < 1e-9)
	testing.expect(t, abs(wa.weight - narrow) < 1e-6 && abs(wb.weight - wide) < 1e-6)
	// Left up outside the strip still ends the drag.
	h.now += 5
	up(&h, .Left, gest.Pos{-5000, -5000})
	before := wa.weight
	h.now += 5
	move(&h, gest.Pos{mid.x, mid.y + 40})
	wa, _ = ctl.entry_info(&h.c, above)
	testing.expect_value(t, wa.weight, before)
	testing.expect(t, settle(&h))
	check_registry(t, &h)
}

@(test)
test_boundary_divider_target_closed_mid_drag_ends_the_drag :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	above, below, mid := build_stack(t, &h)
	testing.expect(t, down(&h, .Left, mid).consumed)
	h.now += 5
	move(&h, gest.Pos{mid.x, mid.y + 20})
	closed := absorb(&h, ctl.close_pane(&h.c, above))
	testing.expect_value(t, closed.status, ctl.Status.Ok)
	survivor, ok := ctl.entry_info(&h.c, below)
	testing.expect(t, ok)
	h.now += 5
	moved := move(&h, gest.Pos{mid.x, mid.y + 60})
	testing.expect_value(t, moved.status, ctl.Status.Ok)
	again, _ := ctl.entry_info(&h.c, below)
	testing.expect_value(t, again.weight, survivor.weight)
	_, gone := ctl.entry_info(&h.c, above)
	testing.expect(t, !gone)
	check_registry(t, &h)
	testing.expect(t, settle(&h))
}

// ---------------------------------------------------------------------------
// Integration: overview header reorder and click suppression

@(test)
test_integration_overview_header_drag_swaps_once_and_suppresses_its_click :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	entered := absorb(&h, ctl.key(&h.c, ctl.Chord{.O, {platform = true}}, true))
	testing.expect(t, entered.consumed)
	testing.expect(t, settle(&h))
	snap, _ := ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Overview)
	start := ids_of(&h)
	testing.expect_value(t, start.n, 4)

	pos, ok := header_center(&h, 1)
	testing.expect(t, ok)
	testing.expect(t, down(&h, .Left, pos).consumed)
	// 130 px is below half the neighbour's width scaled by 45%: 600 * 45 / 200 = 135.
	h.now += 5
	move(&h, gest.Pos{pos.x + 130, pos.y})
	testing.expect(t, ids_of(&h) == start)
	h.now += 5
	moved := move(&h, gest.Pos{pos.x + 140, pos.y})
	testing.expect_value(t, moved.status, ctl.Status.Ok)
	swapped := ids_of(&h)
	testing.expect_value(t, swapped.v[1], start.v[2])
	testing.expect_value(t, swapped.v[2], start.v[1])
	testing.expect_value(t, swapped.v[0], start.v[0])
	testing.expect_value(t, swapped.v[3], start.v[3])
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.focus_column, 2) // focus followed the dragged column
	check_registry(t, &h)
	testing.expect(t, settle(&h))

	// Releasing over the dragged header is that drag's click: suppressed once.
	hc, found := header_center(&h, 2)
	testing.expect(t, found)
	released := up(&h, .Left, hc)
	testing.expect(t, released.consumed)
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Overview)
	// A fresh click on the same header leaves overview on that column.
	testing.expect(t, down(&h, .Left, hc).consumed)
	exit := up(&h, .Left, hc)
	testing.expect_value(t, exit.status, ctl.Status.Ok)
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Normal)
	testing.expect_value(t, snap.focus_column, 2)
	testing.expect(t, settle(&h))
	check_registry(t, &h)
	check_frame(t, &h, h.frame)
}

// ---------------------------------------------------------------------------
// Integration: interruption and deactivation

@(test)
test_integration_command_during_pan_settles_in_the_old_mode_and_keeps_the_up :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	testing.expect(t, down(&h, .Right, pos).consumed)
	h.now += 5
	testing.expect(t, move(&h, gest.Pos{pos.x + 60, pos.y}).consumed)
	// A key interrupts the pan: the settlement is committed, then the command.
	keyed := absorb(&h, ctl.key(&h.c, ctl.Chord{.H, {platform = true}}, true))
	testing.expect(t, keyed.consumed)
	testing.expect_value(t, keyed.capture, ctl.Capture.Release)
	testing.expect_value(t, keyed.status, ctl.Status.Ok)
	h.now += 5
	later := move(&h, gest.Pos{pos.x + 90, pos.y})
	testing.expect(t, !later.consumed, "the pan is over; further moves are not its")
	h.now += 5
	released := up(&h, .Right, gest.Pos{pos.x + 90, pos.y})
	testing.expect(t, released.consumed, "the physical up is still owned")
	testing.expect_value(t, released.capture, ctl.Capture.None)
	testing.expect(t, !released.has_replay)
	testing.expect(t, !h.captured)
	testing.expect(t, !up(&h, .Right, pos).consumed, "and consumed exactly once")
	testing.expect(t, settle(&h))
	check_registry(t, &h)
}

@(test)
test_integration_deactivate_mid_glide_settles_once_and_stays_idle :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	down(&h, .Right, pos)
	x := pos.x
	for _ in 0 ..< 6 {
		h.now += 5
		x += 20
		move(&h, gest.Pos{x, pos.y})
	}
	h.now += 1
	testing.expect(t, up(&h, .Right, gest.Pos{x, pos.y}).redraw_next_frame)
	tick(&h, 16)
	clear(&h.events)
	gone := absorb(&h, ctl.deactivate(&h.c, h.now + 1))
	testing.expect_value(t, gone.status, ctl.Status.Ok)
	testing.expect_value(t, gone.capture, ctl.Capture.None)
	h.now += 1
	testing.expect(t, settle(&h))
	events := len(h.events)
	testing.expect(t, events <= 2, "one settlement at most")
	for _ in 0 ..< 5 {
		tick(&h, 16)
	}
	testing.expect_value(t, len(h.events), events)
	testing.expect(t, !h.redraw_next)
	testing.expect(t, !h.has_timer)
	check_registry(t, &h)
}

// ---------------------------------------------------------------------------
// Integration: a whole session

@(test)
test_integration_session_keeps_registry_hits_and_idle_consistent :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 5))
	verify(t, &h)
	// Keys.
	absorb(&h, ctl.key(&h.c, ctl.Chord{.H, {platform = true}}, true))
	absorb(&h, ctl.key(&h.c, ctl.Chord{.Left, {platform = true}}, true))
	verify(t, &h)
	// A wheel burst and its timer.
	h.now += 1000
	burst := wheel(&h, -300, 0)
	testing.expect(t, burst.consumed && h.has_timer)
	verify(t, &h)
	h.now = h.timer_at
	absorb(&h, ctl.timer(&h.c, h.token, h.now))
	testing.expect(t, !h.has_timer)
	testing.expect(t, settle(&h))
	verify(t, &h)
	// A right-button drag with a glide.
	pos, _, found := visible_center(&h)
	testing.expect(t, found)
	down(&h, .Right, pos)
	x := pos.x
	for _ in 0 ..< 5 {
		h.now += 5
		x += 25
		move(&h, gest.Pos{x, pos.y})
		verify(t, &h)
	}
	h.now += 1
	up(&h, .Right, gest.Pos{x, pos.y})
	testing.expect(t, settle(&h))
	verify(t, &h)
	// Overview by key and out again by pinch.
	absorb(&h, ctl.key(&h.c, ctl.Chord{.O, {platform = true}}, true))
	testing.expect(t, settle(&h))
	verify(t, &h)
	absorb(&h, ctl.pinch(&h.c, .Started, 0.3, h.now))
	testing.expect(t, settle(&h))
	snap, _ := ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Normal)
	verify(t, &h)
	// Close the focused pane and add another.
	focused := snap.focus_pane
	closed := absorb(&h, ctl.close_pane(&h.c, focused))
	testing.expect_value(t, closed.status, ctl.Status.Ok)
	testing.expect_value(t, ctl.pane_count(&h.c), 4)
	_, still := ctl.entry_info(&h.c, focused)
	testing.expect(t, !still)
	verify(t, &h)
	fresh := add(&h, "late")
	testing.expect_value(t, fresh.status, ctl.Status.Ok)
	testing.expect(t, fresh.id > focused, "closed IDs are never reissued")
	verify(t, &h)
	testing.expect(t, settle(&h))
	// Deactivate in the middle of a pan.
	pos, _, _ = visible_center(&h)
	down(&h, .Right, pos)
	h.now += 5
	move(&h, gest.Pos{pos.x + 50, pos.y})
	absorb(&h, ctl.deactivate(&h.c, h.now + 1))
	testing.expect(t, !h.captured)
	h.now += 1
	up(&h, .Right, pos)
	testing.expect(t, settle(&h))
	verify(t, &h)
	// Resize and back.
	testing.expect_value(t, absorb(&h, ctl.measure(&h.c, gest.Pos{10, 20}, 800, 524, nil)).status, ctl.Status.Ok)
	testing.expect(t, settle(&h))
	verify(t, &h)
	testing.expect_value(t, absorb(&h, ctl.measure(&h.c, gest.Pos{10, 20}, 1200, 524, nil)).status, ctl.Status.Ok)
	testing.expect(t, settle(&h))
	// Idle: no continuous redraw, no timer, nothing dirty.
	idle := verify(t, &h)
	testing.expect(t, !idle.animating)
	testing.expect(t, !h.redraw_next && !h.redraw_now && !h.has_timer)
	testing.expect(t, len(idle.layout.changes) == 0)
}

// ---------------------------------------------------------------------------
// Allocation

Count_Alloc :: struct {
	calls: int,
}

count_alloc_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	counter := (^Count_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed, .Free, .Free_All:
		counter.calls += 1
	}
	return nil, .Out_Of_Memory
}

@(test)
test_alloc_hot_paths_use_neither_allocator_with_many_columns_and_deep_stacks :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	lim := ctl.Limits{columns = 64, panes = 64, stack = 8, title_bytes = 1024, triggers = 4}
	testing.expect_value(t, host_open(&h, lim, ctl.default_config()), ctl.Status.Ok)
	absorb(&h, ctl.measure(&h.c, gest.Pos{10, 20}, 1200, 524, nil))
	third := strip.Width_Spec{kind = .Proportion, num = 1, den = 3}
	for _ in 0 ..< 40 {
		testing.expect_value(t, add(&h, "p", third).status, ctl.Status.Ok)
	}
	absorb(&h, ctl.command(&h.c, strip.cmd_focus_column(0)))
	for _ in 0 ..< 5 {
		testing.expect_value(t, absorb(&h, ctl.action(&h.c, .Consume_Into_Column)).status, ctl.Status.Ok)
	}
	testing.expect(t, settle(&h))
	f := h.frame
	testing.expect(t, len(f.layout.dividers) >= 1)
	if len(f.layout.dividers) == 0 {
		return
	}
	check_frame(t, &h, f)
	check_registry(t, &h)
	pos, _, found := visible_center(&h)
	testing.expect(t, found)
	d := f.layout.dividers[0]
	div := gest.Pos{f.origin.x + f32(d.rect.x + d.rect.w / 2), f.origin.y + f32(d.rect.y + d.rect.h / 2)}

	counter: Count_Alloc
	counting := runtime.Allocator {
		procedure = count_alloc_proc,
		data      = &counter,
	}
	now := h.now
	gen := h.gen
	status_bad := 0
	{
		context.allocator = counting
		context.temp_allocator = counting
		for _ in 0 ..< 100 {
			now += 16
			fr, res := ctl.frame(&h.c, now)
			gen = fr.generation
			if fr.status != .Ok || res.status != .Ok {
				status_bad += 1
			}
		}
		// Divider drag first, while its divider is still under the pointer.
		q := ctl.Pointer{button = .Left, pos = div, time_ms = now, generation = gen, over_strip = true, any_button = true}
		ctl.pointer_down(&h.c, q)
		for step in 1 ..= 4 {
			q.time_ms += 5
			q.pos.y = div.y + f32(step * 7)
			ctl.pointer_move(&h.c, q)
		}
		ctl.pointer_up(&h.c, q)
		now = q.time_ms + 16
		fr0, _ := ctl.frame(&h.c, now)
		gen = fr0.generation
		// Wheel burst and its timer.
		now += 1000
		w1 := ctl.wheel(&h.c, ctl.Wheel_Event{dx = -120, time_ms = now})
		w2 := ctl.wheel(&h.c, ctl.Wheel_Event{dx = 40, time_ms = now + 10})
		tm := ctl.timer(&h.c, w2.token, w2.deadline_ms)
		if w1.status != .Ok || w2.status != .Ok || tm.status != .Ok {
			status_bad += 1
		}
		now = w2.deadline_ms
		// Right drag with release, then glide frames.
		now += 16
		fr, _ := ctl.frame(&h.c, now)
		gen = fr.generation
		p := ctl.Pointer{button = .Right, pos = pos, time_ms = now, generation = gen, over_strip = true, any_button = true}
		ctl.pointer_down(&h.c, p)
		for _ in 0 ..< 5 {
			p.time_ms += 5
			p.pos.x += 20
			ctl.pointer_move(&h.c, p)
		}
		p.time_ms += 1
		ctl.pointer_up(&h.c, p)
		now = p.time_ms
		for _ in 0 ..< 120 {
			now += 16
			fr2, _ := ctl.frame(&h.c, now)
			gen = fr2.generation
		}
		// Terminal wheel event and deactivation.
		ctl.wheel(&h.c, ctl.Wheel_Event{dx = 10, ended = true, time_ms = now})
		ctl.deactivate(&h.c, now)
		now += 16
		ctl.frame(&h.c, now)
	}
	testing.expect_value(t, counter.calls, 0)
	testing.expect_value(t, status_bad, 0)
	h.now = now
	testing.expect(t, settle(&h))
	check_registry(t, &h)
}

@(test)
test_alloc_structural_failure_sweep_keeps_registry_ids_and_weights :: proc(t: ^testing.T) {
	for fail_at in 0 ..< 90 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fa := Fail_Alloc {
			inner   = mem.tracking_allocator(&track),
			fail_at = -1, // arm only after init
		}
		backing := runtime.Allocator {
			procedure = fail_alloc_proc,
			data      = &fa,
		}
		h: Host
		lim := ctl.Limits{columns = 8, panes = 8, stack = 8, title_bytes = 64, triggers = 2}
		opened := host_open(&h, lim, ctl.default_config(), backing) == .Ok
		testing.expect(t, opened)
		if opened {
			absorb(&h, ctl.measure(&h.c, gest.Pos{10, 20}, 1200, 524, nil))
			fa.count = 0
			fa.fail_at = fail_at
			next := u64(0)
			failures := 0
			// retry runs an add and, after a failure, once more.
			for _ in 0 ..< 5 {
				ids_before := ids_of(&h)
				snap_before, _ := ctl.snapshot(&h.c)
				first := add(&h, "t", HALF)
				if first.status != .Ok {
					failures += 1
					testing.expect_value(t, first.status, ctl.Status.Out_Of_Memory)
					ids_after := ids_of(&h)
					snap_after, _ := ctl.snapshot(&h.c)
					testing.expect(t, ids_before == ids_after, "a failed add leaves the registry alone")
					testing.expect(t, snap_before == snap_after)
					first = add(&h, "t", HALF)
				}
				testing.expect_value(t, first.status, ctl.Status.Ok)
				testing.expect_value(t, first.id, next) // the failure consumed no ID
				next += 1
				check_registry(t, &h)
			}
			absorb(&h, ctl.command(&h.c, strip.cmd_focus_column(0)))
			structural := [?]ctl.Command_Action{.Consume_Into_Column, .Consume_Into_Column, .Expel_From_Column, .Move_Column_Right}
			for act in structural {
				ids_before := ids_of(&h)
				snap_before, _ := ctl.snapshot(&h.c)
				weights_before: [16]f64
				for i in 0 ..< ids_before.n {
					info, _ := ctl.entry_info(&h.c, ids_before.v[i])
					weights_before[i] = info.weight
				}
				res := absorb(&h, ctl.action(&h.c, act))
				if res.status != .Ok {
					failures += 1
					testing.expect_value(t, res.status, ctl.Status.Out_Of_Memory)
					testing.expect_value(t, res.count, 0)
					snap_after, _ := ctl.snapshot(&h.c)
					testing.expect(t, snap_before == snap_after)
					testing.expect(t, ids_before == ids_of(&h))
					for i in 0 ..< ids_before.n {
						info, _ := ctl.entry_info(&h.c, ids_before.v[i])
						testing.expect_value(t, info.weight, weights_before[i])
					}
					absorb(&h, ctl.action(&h.c, act)) // retry after the transient failure
				}
				check_registry(t, &h)
			}
			late := add(&h, "late", HALF)
			if late.status != .Ok {
				failures += 1
				testing.expect_value(t, late.status, ctl.Status.Out_Of_Memory)
				late = add(&h, "late", HALF)
			}
			testing.expect_value(t, late.id, next)
			absorb(&h, ctl.close_pane(&h.c, 0))
			check_registry(t, &h)
			testing.expect(t, failures <= 1, "the sweep injects exactly one failure")
			testing.expect(t, settle(&h))
		}
		host_close(&h)
		testing.expectf(t, len(track.allocation_map) == 0, "leak at fail_at %d", fail_at)
		testing.expectf(t, len(track.bad_free_array) == 0, "bad free at fail_at %d", fail_at)
		mem.tracking_allocator_destroy(&track)
	}
}
