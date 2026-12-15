#+test
package emaki_strip_gesture

import "core:math"
import "core:testing"

// Port of gesture/placement/tests.rs plus identity, clipping and overflow tests.
// The strip geometry that the Rust tests used is modelled directly: the overview
// geometry at integer camera c is the static basis minus c * zoom factor, which
// is the property the transforms must preserve across integer boundaries.

rect_at :: proc(x, w: f32) -> Rect {
	return Rect{x, 10, w, 100}
}

base_snapshot :: proc() -> Placement_Snapshot {
	return Placement_Snapshot {
		mode = mode_normal(),
		camera = 104,
		viewport = {1200, 800},
		origin = {0, 0},
		layout_epoch = 1,
		target = Pane_Id(1),
		animating = false,
	}
}

expect_close :: proc(t: ^testing.T, a, b: f32, loc := #caller_location) {
	testing.expectf(t, abs(a - b) < 1e-4, "%v != %v", a, b, loc = loc)
}

ndx :: proc(t: ^testing.T, basis, cam: f32, loc := #caller_location) -> f32 {
	x, ok := normal_display_x(basis, cam)
	testing.expect(t, ok, loc = loc)
	return x
}

obx :: proc(t: ^testing.T, geom: f32, cam: u64, zoom: u32, loc := #caller_location) -> f32 {
	x, ok := overview_basis_x(geom, cam, zoom)
	testing.expect(t, ok, loc = loc)
	return x
}

odx :: proc(t: ^testing.T, basis, pos: f32, zoom: u32, loc := #caller_location) -> f32 {
	x, ok := overview_display_x(basis, pos, zoom)
	testing.expect(t, ok, loc = loc)
	return x
}

// Static overview display of a column whose geometry at integer camera c is
// base - c * 0.45 (the camera is folded into the geometry).
static_display :: proc(t: ^testing.T, base, pos: f32) -> f32 {
	cam := u64(math.floor(pos))
	geom := base - f32(cam) * 0.45
	return odx(t, obx(t, geom, cam, 45), pos, 45)
}

@(test)
test_normal_fractional_moves :: proc(t: ^testing.T) {
	last := ndx(t, 600, 104)
	for i in 1 ..= 4 {
		next := ndx(t, 600, 104 + f32(i) * 0.25)
		testing.expect_value(t, last - next, f32(0.25))
		last = next
	}
}

@(test)
test_overview_static_fractional_moves :: proc(t: ^testing.T) {
	for i in 0 ..< 3 {
		base := f32(i) * 270
		last := static_display(t, base, 104)
		for step in 1 ..= 4 {
			next := static_display(t, base, 104 + f32(step) * 0.25 / 0.45)
			expect_close(t, last - next, 0.25)
			last = next
		}
	}
}

@(test)
test_overview_interpolated_fractional_moves :: proc(t: ^testing.T) {
	cam: u64 = 104
	basis := (obx(t, 400, cam, 45) + obx(t, 500, cam, 45)) / 2
	d0 := odx(t, basis, 104, 45)
	d1 := odx(t, basis, 105, 45)
	expect_close(t, d0 - d1, 0.45)
	last := d0
	for step in 1 ..= 4 {
		next := odx(t, basis, 104 + f32(step) * 0.25 / 0.45, 45)
		expect_close(t, last - next, 0.25)
		last = next
	}
}

@(test)
test_basis_conversions :: proc(t: ^testing.T) {
	normal := rect_at(1100, 600)
	ov := mode_overview(45)
	scaled, ok := convert_basis(normal, mode_normal(), ov)
	testing.expect(t, ok)
	expect_close(t, scaled.x, 495)
	expect_close(t, scaled.w, 270)
	expect_close(t, odx(t, scaled.x, 267, 45), 374.85)
	testing.expect_value(t, scaled.y, normal.y)
	testing.expect_value(t, scaled.h, normal.h)
	back: Rect
	back, ok = convert_basis(scaled, ov, mode_normal())
	testing.expect(t, ok)
	expect_close(t, back.x, 1100)
	expect_close(t, ndx(t, back.x, 1000), 100)
	same, same_ok := convert_basis(normal, mode_normal(), mode_normal())
	testing.expect(t, same_ok)
	testing.expect_value(t, same, normal)
	other, other_ok := convert_basis(scaled, ov, mode_overview(50))
	testing.expect(t, other_ok)
	expect_close(t, other.x, 550)
	// Overview full width regression: 1200 at 45% is 540.
	full, full_ok := convert_basis(rect_at(0, 1200), mode_normal(), ov)
	testing.expect(t, full_ok)
	expect_close(t, full.w, 540)
	// Identical overview modes return the rectangle untouched.
	id, id_ok := convert_basis(normal, ov, ov)
	testing.expect(t, id_ok)
	testing.expect_value(t, id, normal)
}

@(test)
test_transform_failures_are_explicit :: proc(t: ^testing.T) {
	nan := nan32()
	inf := inf32()
	big := f32(math.F32_MAX)
	_, ok := overview_basis_x(0, 0, 0)
	testing.expect(t, !ok)
	_, ok = overview_display_x(0, 0, 0)
	testing.expect(t, !ok)
	_, ok = overview_basis_x(nan, 1, 45)
	testing.expect(t, !ok)
	_, ok = overview_display_x(0, big, 1000) // pos * 10 overflows f32
	testing.expect(t, !ok)
	_, ok = overview_display_x(inf, 1, 45)
	testing.expect(t, !ok)
	_, ok = overview_display_x(0, nan, 45)
	testing.expect(t, !ok)
	_, ok = normal_display_x(big, -big) // difference overflows
	testing.expect(t, !ok)
	_, ok = normal_display_x(nan, 0)
	testing.expect(t, !ok)
	_, ok = normal_display_x(0, inf)
	testing.expect(t, !ok)
	// The maximum camera is representable and finite for a sane zoom.
	x, x_ok := overview_basis_x(0, max(u64), 100)
	testing.expect(t, x_ok && finite(x) && x > 1e19)
	// Zero zoom and nonfinite rectangles are rejected for conversion.
	_, ok = convert_basis(rect_at(0, 1), mode_normal(), mode_overview(0))
	testing.expect(t, !ok)
	_, ok = convert_basis(rect_at(0, 1), mode_overview(0), mode_normal())
	testing.expect(t, !ok)
	_, ok = convert_basis(Rect{nan, 0, 1, 1}, mode_normal(), mode_overview(45))
	testing.expect(t, !ok)
	_, ok = convert_basis(Rect{big, 0, big, 1}, mode_normal(), mode_overview(1000)) // x*10 overflows
	testing.expect(t, !ok)
	_, ok = convert_basis(rect_at(0, 1), mode_overview(1), mode_overview(4294967295)) // huge factor stays finite
	testing.expect(t, ok)
	// A noncanonical Normal (zoom set) is not a valid mode.
	testing.expect(t, !mode_valid(Basis_Mode{kind = .Normal, zoom_pct = 5}))
	testing.expect(t, mode_valid(mode_normal()) && mode_valid(mode_overview(1)))
}

@(test)
test_hit_tests_are_half_open_and_first_match :: proc(t: ^testing.T) {
	r := rect_at(0, 100)
	panes := [2]Pane_Rect{{1, r}, {2, r}}
	id, ok := pane_at({0, 10}, panes[:])
	testing.expect(t, ok && id == 1)
	one := [1]Rect{r}
	testing.expect(t, hits_chrome({99, 109}, one[:]))
	for p in ([3]Pos{{100, 10}, {0, 110}, {-1, 10}}) {
		_, hit := pane_at(p, panes[:])
		testing.expect(t, !hit)
		testing.expect(t, !hits_chrome(p, one[:]))
	}
	_, ok = pane_at({0, 10}, nil)
	testing.expect(t, !ok)
	testing.expect(t, !hits_chrome({0, 10}, nil))
	// All four edges: left/top inclusive, right/bottom exclusive.
	testing.expect(t, rect_contains({0, 10}, r))
	testing.expect(t, rect_contains({99.99, 10}, r))
	testing.expect(t, !rect_contains({100, 10}, r))
	testing.expect(t, rect_contains({0, 109.99}, r))
	testing.expect(t, !rect_contains({0, 110}, r))
	testing.expect(t, !rect_contains({0, 9.99}, r))
	// Empty, reversed, nonfinite and zero-sized rectangles never hit.
	testing.expect(t, !rect_contains({5, 15}, Rect{0, 10, 0, 100}))
	testing.expect(t, !rect_contains({5, 15}, Rect{0, 10, 100, 0}))
	testing.expect(t, !rect_contains({5, 15}, Rect{0, 10, -100, 100}))
	testing.expect(t, !rect_contains({5, 15}, Rect{nan32(), 10, 100, 100}))
	testing.expect(t, !rect_contains({5, 15}, Rect{0, 10, inf32(), 100}))
	testing.expect(t, !rect_contains({nan32(), 15}, r))
	testing.expect(t, !rect_contains({inf32(), 15}, Rect{0, 10, math.F32_MAX, 100}))
	// An overflowing far edge is compared in f64: a huge rectangle still contains.
	huge := Rect{1e38, 0, math.F32_MAX, 10}
	testing.expect(t, rect_contains({3e38, 5}, huge))
	testing.expect(t, !rect_contains({0, 5}, huge))
	// Nonzero origins: rectangles are screen coordinates.
	moved := Rect{-50, -20, 100, 40}
	testing.expect(t, rect_contains({-50, -20}, moved))
	testing.expect(t, rect_contains({49.5, 19.5}, moved))
	testing.expect(t, !rect_contains({50, 0}, moved))
}

@(test)
test_replay_validity :: proc(t: ^testing.T) {
	press := base_snapshot()
	panes := [2]Pane_Rect{{1, rect_at(0, 600)}, {2, rect_at(600, 600)}}
	valid :: proc(p, r: Placement_Snapshot, moved: bool, a, b: Pos, rs: []Pane_Rect) -> bool {
		return click_still_valid(p, r, moved, a, b, rs)
	}
	point := Pos{500, 50}
	testing.expect(t, valid(press, press, false, point, point, panes[:]))
	// Vary each snapshot field independently.
	rel := press
	rel.mode = mode_overview(45)
	testing.expect(t, !valid(press, rel, false, point, point, panes[:]))
	rel = press
	rel.layout_epoch += 1
	testing.expect(t, !valid(press, rel, false, point, point, panes[:]))
	rel = press
	rel.camera += 0.25
	testing.expect(t, !valid(press, rel, false, point, point, panes[:]))
	rel = press
	rel.viewport.w += 1
	testing.expect(t, !valid(press, rel, false, point, point, panes[:]))
	rel = press
	rel.viewport.h += 1
	testing.expect(t, !valid(press, rel, false, point, point, panes[:]))
	rel = press
	rel.origin.x += 20
	testing.expect(t, !valid(press, rel, false, point, point, panes[:]))
	rel = press
	rel.origin.y += 20
	testing.expect(t, !valid(press, rel, false, point, point, panes[:]))
	animated := press
	animated.animating = true
	testing.expect(t, !valid(animated, press, false, point, point, panes[:]))
	// The release-side animation bit and cached target are not independent tests.
	rel = press
	rel.animating = true
	rel.target = Pane_Id(99)
	testing.expect(t, valid(press, rel, false, point, point, panes[:]))
	testing.expect(t, !valid(press, press, true, point, point, panes[:]))
	// A changed hit at either point.
	testing.expect(t, !valid(press, press, false, {700, 50}, point, panes[:]))
	testing.expect(t, !valid(press, press, false, point, {700, 50}, panes[:]))
	testing.expect(t, !valid(press, press, false, {-5, 50}, point, panes[:]))
	// Transition rectangles at 412.8 replace 600 at x=500.
	transition := [2]Pane_Rect{{1, rect_at(0, 412.8)}, {2, rect_at(412.8, 787.2)}}
	testing.expect(t, !valid(press, press, false, point, point, transition[:]))
	// No target and an empty rectangle list.
	no_target := press
	no_target.target = nil
	testing.expect(t, !valid(no_target, no_target, false, point, point, nil))
	testing.expect(t, !valid(press, press, false, point, point, nil))
	// Pane IDs zero and max are valid targets.
	for id in ([2]Pane_Id{0, max(u64)}) {
		s := press
		s.target = id
		rs := [2]Pane_Rect{{id, rect_at(0, 600)}, {7, rect_at(0, 600)}}
		testing.expect(t, valid(s, s, false, point, point, rs[:]))
		other := [1]Pane_Rect{{id ~ 1, rect_at(0, 600)}}
		testing.expect(t, !valid(s, s, false, point, point, other[:]))
	}
	// Nonfinite or malformed snapshots fail closed.
	bad := press
	bad.camera = nan32()
	testing.expect(t, !valid(bad, bad, false, point, point, panes[:]))
	bad = press
	bad.viewport.w = inf32()
	testing.expect(t, !valid(bad, bad, false, point, point, panes[:]))
	bad = press
	bad.origin.y = nan32()
	testing.expect(t, !valid(bad, bad, false, point, point, panes[:]))
	bad = press
	bad.mode = Basis_Mode{kind = .Overview, zoom_pct = 0}
	testing.expect(t, !valid(bad, bad, false, point, point, panes[:]))
	bad = press
	bad.viewport.h = -1
	testing.expect(t, !valid(bad, bad, false, point, point, panes[:]))
	testing.expect(t, !valid(press, press, false, {nan32(), 50}, point, panes[:]))
	// Epochs are plain values, including the maximum.
	e := press
	e.layout_epoch = max(u64)
	testing.expect(t, valid(e, e, false, point, point, panes[:]))
	r2 := e
	r2.layout_epoch = 0
	testing.expect(t, !valid(e, r2, false, point, point, panes[:]))
}

@(test)
test_movement_is_sticky :: proc(t: ^testing.T) {
	press := base_snapshot()
	testing.expect(t, !placement_moved_step(false, press, press, false, false, false))
	moved := press
	moved.origin.x += 20
	flag := placement_moved_step(false, press, moved, false, false, false)
	testing.expect(t, flag && placement_moved_step(flag, press, press, false, false, false))
	for bits in 1 ..< 8 {
		testing.expect(t, placement_moved_step(false, press, press, bits & 1 != 0, bits & 2 != 0, bits & 4 != 0))
	}
	moved = press
	moved.layout_epoch += 1
	testing.expect(t, placement_moved_step(false, press, moved, false, false, false))
	moved = press
	moved.origin.y -= 1
	testing.expect(t, placement_moved_step(false, press, moved, false, false, false))
	// A nonfinite origin counts as movement (fail safe).
	moved = press
	moved.origin.x = nan32()
	testing.expect(t, placement_moved_step(false, press, moved, false, false, false))
	// Move away and back: the flag never clears, whatever the suffix.
	state := false
	for i in 0 ..< 40 {
		now := press
		if i % 2 == 0 {
			now.layout_epoch = 2
		}
		state = placement_moved_step(state, press, now, false, false, false)
		if i > 0 {
			testing.expect(t, state)
		}
	}
}

@(test)
test_visible_strip_and_clip :: proc(t: ^testing.T) {
	origin := Pos{100, 50}
	vp := Size{400, 300}
	testing.expect(t, point_visible({100, 50}, origin, vp, nil))
	testing.expect(t, point_visible({499.5, 349.5}, origin, vp, nil))
	testing.expect(t, !point_visible({500, 100}, origin, vp, nil))
	testing.expect(t, !point_visible({200, 350}, origin, vp, nil))
	testing.expect(t, !point_visible({99.9, 100}, origin, vp, nil))
	testing.expect(t, !point_visible({200, 49.9}, origin, vp, nil))
	clip := Rect{150, 80, 100, 100}
	testing.expect(t, point_visible({200, 100}, origin, vp, clip))
	testing.expect(t, !point_visible({120, 100}, origin, vp, clip))
	testing.expect(t, !point_visible({250, 100}, origin, vp, clip))
	testing.expect(t, !point_visible({200, 100}, origin, Size{0, 300}, nil))
	testing.expect(t, !point_visible({200, 100}, {nan32(), 0}, vp, nil))

	// Composite decision: a partially clipped pane hits only where visible.
	snap := base_snapshot()
	snap.origin = origin
	snap.viewport = vp
	panes := [1]Pane_Rect{{1, Rect{0, 0, 700, 700}}} // extends far beyond the strip
	inside := Pos{200, 100}
	outside := Pos{600, 100}
	testing.expect(t, click_replay_decision(snap, snap, false, inside, inside, panes[:], nil))
	testing.expect(t, !click_replay_decision(snap, snap, false, inside, outside, panes[:], nil))
	testing.expect(t, !click_replay_decision(snap, snap, false, outside, inside, panes[:], nil))
	// The raw pane query is independent of clipping.
	id, hit := pane_at(outside, panes[:])
	testing.expect(t, hit && id == 1)
	// A fully clipped pane (host clip excludes the press) never replays.
	testing.expect(t, !click_replay_decision(snap, snap, false, inside, inside, panes[:], Rect{0, 0, 10, 10}))
	testing.expect(t, click_replay_decision(snap, snap, false, inside, inside, panes[:], Rect{190, 90, 20, 20}))
}

@(test)
test_chrome_and_gate_composition :: proc(t: ^testing.T) {
	chrome := [2]Rect{{0, 0, 100, 20}, {0, 280, 400, 20}}
	testing.expect(t, hits_chrome({50, 10}, chrome[:]))
	testing.expect(t, hits_chrome({399, 299}, chrome[:]))
	testing.expect(t, !hits_chrome({50, 20}, chrome[:]))
	// Chrome blocks eligibility and claim regardless of strip hit.
	on := hits_chrome({50, 10}, chrome[:])
	elig := press_eligible(false, on, false)
	testing.expect(t, !elig)
	testing.expect(t, !claim_gate(true, on, elig, true))
	off := hits_chrome({50, 100}, chrome[:])
	elig = press_eligible(false, off, false)
	testing.expect(t, claim_gate(true, off, elig, true))
}
