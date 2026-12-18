#+test
package space

import "core:mem"
import "core:testing"

// Helpers shared by every test file in this package.

nan_f :: proc() -> f64 {
	z := 0.0
	return z / z
}

inf_f :: proc() -> f64 {
	z := 0.0
	o := 1.0
	return o / z
}

expect_close :: proc(t: ^testing.T, got, want, eps: f64, msg: string, loc := #caller_location) {
	testing.expectf(t, abs(got - want) <= eps, "%s: got %v want %v eps %v", msg, got, want, eps, loc = loc)
}

expect_vec2_close :: proc(t: ^testing.T, got, want: Vec2, eps: f64, msg: string, loc := #caller_location) {
	expect_close(t, got.x, want.x, eps, msg, loc)
	expect_close(t, got.y, want.y, eps, msg, loc)
}

expect_vec3_close :: proc(t: ^testing.T, got, want: Vec3, eps: f64, msg: string, loc := #caller_location) {
	expect_close(t, got.x, want.x, eps, msg, loc)
	expect_close(t, got.y, want.y, eps, msg, loc)
	expect_close(t, got.z, want.z, eps, msg, loc)
}

billboard_plane :: proc(centre: Vec3, w, h: f64) -> Plane {
	return Plane {
		centre = centre,
		orientation = Quat{0, 0, 0, 1},
		width = w,
		height = h,
		scale = 1,
		visible = true,
		billboard = true,
	}
}

fixed_plane :: proc(centre: Vec3, q: Quat, w, h: f64) -> Plane {
	return Plane {
		centre = centre,
		orientation = q,
		width = w,
		height = h,
		scale = 1,
		visible = true,
		billboard = false,
	}
}

ortho_cam :: proc(distance := 1000.0) -> Camera {
	return Camera {
		projection = .Orthographic,
		target = {},
		distance = distance,
		fov_deg = 90,
		near = 10,
		far = 100000,
	}
}

persp_cam :: proc(distance := 1000.0) -> Camera {
	c := ortho_cam(distance)
	c.projection = .Perspective
	return c
}

vp2000 :: proc() -> Viewport {
	return Viewport{origin = {}, width = 2000, height = 2000}
}

must_add :: proc(t: ^testing.T, s: ^Scene, p: Plane, loc := #caller_location) -> Handle {
	h, st := add(s, p)
	testing.expect_value(t, st, Status.Ok, loc = loc)
	return h
}

must_ok :: proc(t: ^testing.T, st: Status, loc := #caller_location) {
	testing.expectf(t, st == .Ok, "expected Ok got %v", st, loc = loc)
}

init_scene :: proc(t: ^testing.T, s: ^Scene, scr: ^Scratch, plane_cap, link_cap, span_cap: int, cam: Camera, vp: Viewport, loc := #caller_location) {
	must_ok(t, init(s, context.allocator, plane_cap, link_cap, cam, vp), loc)
	must_ok(t, scratch_init(scr, context.allocator, plane_cap, span_cap), loc)
}

// Fault-injecting counting allocator (mirrors the strip test pattern).
Fault :: struct {
	backing: mem.Allocator,
	fail_at: int,
	calls:   int,
	allocs:  int,
	frees:   int,
	live:    int,
}

fault_make :: proc(f: ^Fault) -> mem.Allocator {
	f^ = Fault{backing = context.allocator, fail_at = -1}
	return mem.Allocator{procedure = fault_proc, data = f}
}

fault_reset :: proc(f: ^Fault, fail_at: int) {
	f.fail_at = fail_at
	f.calls = 0
	f.allocs = 0
	f.frees = 0
}

fault_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	f := (^Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		n := f.calls
		f.calls += 1
		if n == f.fail_at {
			return nil, .Out_Of_Memory
		}
		out, err := f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil {
			f.allocs += 1
			f.live += 1
		}
		return out, err
	case .Free:
		if old_memory != nil {
			f.live -= 1
			f.frees += 1
		}
		return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Resize, .Resize_Non_Zeroed:
		return nil, .Mode_Not_Implemented
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Deterministic PRNG for seeded round trips (independent of runner seed).
Rng :: struct {
	state: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	r.state ~= r.state << 13
	r.state ~= r.state >> 7
	r.state ~= r.state << 17
	return r.state
}

rng_range :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	u := f64(rng_next(r) >> 11) / f64(u64(1) << 53)
	return lo + u * (hi - lo)
}

@(test)
test_lifecycle_nil_zero_and_double_init :: proc(t: ^testing.T) {
	destroy(nil)
	scratch_destroy(nil)
	snapshot_destroy(nil)
	s3: Scene
	destroy(&s3)
	testing.expect_value(t, init(nil, context.allocator, 1, 1, default_camera(), vp2000()), Status.Invalid)
	testing.expect_value(t, init(&s3, mem.Allocator{}, 1, 1, default_camera(), vp2000()), Status.Invalid)
	testing.expect_value(t, scratch_init(nil, context.allocator, 1, 1), Status.Invalid)
	scr: Scratch
	testing.expect_value(t, scratch_init(&scr, mem.Allocator{}, 1, 1), Status.Invalid)
	must_ok(t, init(&s3, context.allocator, 2, 1, default_camera(), vp2000()))
	testing.expect_value(t, init(&s3, context.allocator, 2, 1, default_camera(), vp2000()), Status.Invalid)
	h := must_add(t, &s3, billboard_plane({}, 20, 20))
	testing.expect_value(t, u64(h), u64(1))
	destroy(&s3)
	testing.expect_value(t, issued_of(&s3), u64(0))
	_, gst := get(&s3, h)
	testing.expect_value(t, gst, Status.Invalid)
	destroy(&s3) // idempotent
	must_ok(t, init(&s3, context.allocator, 1, 0, default_camera(), vp2000()))
	destroy(&s3)
}

@(test)
test_add_get_update_visibility_and_slot_reuse :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 2, 1, 4, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	a := must_add(t, &s, billboard_plane({-100, 0, 0}, 20, 20))
	b := must_add(t, &s, billboard_plane({100, 0, 0}, 20, 20))
	testing.expect_value(t, u64(a), u64(1))
	testing.expect_value(t, u64(b), u64(2))
	_, fst := add(&s, billboard_plane({}, 20, 20))
	testing.expect_value(t, fst, Status.Full)
	testing.expect_value(t, issued_of(&s), u64(2)) // Full happens before issuing
	pa, _ := get(&s, a)
	testing.expect_value(t, pa.centre.x, -100.0)
	must_ok(t, set_visible(&s, a, false))
	must_ok(t, set_visible(&s, a, false)) // idempotent
	upd := billboard_plane({-50, 5, 0}, 30, 10)
	upd.visible = true // update preserves stored visibility (hidden)
	must_ok(t, update(&s, a, upd))
	pa2, _ := get(&s, a)
	testing.expect(t, !pa2.visible, "update preserves visibility")
	testing.expect_value(t, pa2.centre.x, -50.0)
	testing.expect_value(t, pa2.width, 30.0)
	must_ok(t, remove(&s, a))
	_, gst := get(&s, a)
	testing.expect_value(t, gst, Status.Stale)
	c := must_add(t, &s, billboard_plane({}, 20, 20))
	testing.expect_value(t, u64(c), u64(3))
	h0, p0, ok0 := slot_at(&s, 0)
	testing.expect(t, ok0 && h0 == c, "lowest free slot is reused")
	_ = p0
	live, cap_ := counts(&s)
	testing.expect_value(t, live, 2)
	testing.expect_value(t, cap_, 2)
}

@(test)
test_validation_precedence_and_atomicity :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 4, 2, 4, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	good := must_add(t, &s, billboard_plane({}, 20, 20))
	before := issued_of(&s)
	bad_planes := [6]Plane {
		billboard_plane({}, nan_f(), 20),
		billboard_plane({}, 0, 20),
		billboard_plane({inf_f(), 0, 0}, 20, 20),
		fixed_plane({}, Quat{0, 0, 0, 0}, 20, 20),
		billboard_plane({}, 2e9, 20),
		{centre = {}, orientation = {}, width = 20, height = 20, scale = 1e10, visible = true},
	}
	for bp in bad_planes {
		_, st := add(&s, bp)
		testing.expect_value(t, st, Status.Invalid)
		testing.expect_value(t, issued_of(&s), before)
	}
	// Scaled side beyond the bound is invalid even when each factor is legal.
	big := billboard_plane({}, 1e6, 20)
	big.scale = 1e6
	_, bst := add(&s, big)
	testing.expect_value(t, bst, Status.Invalid)
	// Stale handle beats invalid geometry on update.
	testing.expect_value(t, update(&s, Handle(999), bad_planes[0]), Status.Stale)
	// Invalid update preserves the stored plane.
	testing.expect_value(t, update(&s, good, bad_planes[1]), Status.Invalid)
	gp, _ := get(&s, good)
	testing.expect_value(t, gp.width, 20.0)
	// Zero handle is stale everywhere.
	_, zst := get(&s, 0)
	testing.expect_value(t, zst, Status.Stale)
	testing.expect_value(t, remove(&s, 0), Status.Stale)
	testing.expect_value(t, set_visible(&s, 0, true), Status.Stale)
	testing.expect_value(t, focus(&s, 0), Status.Stale)
	// Hidden focus target.
	hid := must_add(t, &s, billboard_plane({200, 0, 0}, 20, 20))
	must_ok(t, set_visible(&s, hid, false))
	testing.expect_value(t, focus(&s, hid), Status.Hidden)
}

@(test)
test_camera_validation_orbit_pan_zoom_resize :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 2, 0, 0, persp_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	bad := persp_cam(1000)
	bad.fov_deg = 0
	testing.expect_value(t, set_camera(&s, bad), Status.Invalid)
	bad = persp_cam(1000)
	bad.far = bad.near
	testing.expect_value(t, set_camera(&s, bad), Status.Invalid)
	bad = persp_cam(1000)
	bad.target.x = nan_f()
	testing.expect_value(t, set_camera(&s, bad), Status.Invalid)
	testing.expect_value(t, camera_of(&s).distance, 1000.0)
	nc := persp_cam(1000)
	nc.yaw_deg = 270
	nc.pitch_deg = 120
	must_ok(t, set_camera(&s, nc))
	testing.expect_value(t, camera_of(&s).yaw_deg, -90.0)
	testing.expect_value(t, camera_of(&s).pitch_deg, 89.0)
	must_ok(t, orbit(&s, 200, -200))
	testing.expect_value(t, camera_of(&s).yaw_deg, 110.0)
	testing.expect_value(t, camera_of(&s).pitch_deg, -89.0)
	testing.expect_value(t, orbit(&s, nan_f(), 0), Status.Invalid)
	testing.expect_value(t, zoom(&s, 0), Status.Invalid)
	testing.expect_value(t, zoom(&s, 1e-9), Status.Invalid)
	must_ok(t, zoom(&s, 1e9))
	testing.expect_value(t, camera_of(&s).distance, 1e9) // clamped, still Ok
	must_ok(t, set_camera(&s, persp_cam(1000)))
	// Pan: yaw/pitch zero -> R=+X, U=+Y, F = 2000/(2 tan45) = 1000,
	// k = distance/F = 1, so pan(10,-5) moves target by (-10,-5,0).
	must_ok(t, pan(&s, 10, -5))
	expect_vec3_close(t, camera_of(&s).target, Vec3{-10, -5, 0}, 1e-9, "pan target")
	// Derived target beyond the coordinate bound is rejected atomically.
	far_cam := persp_cam(1000)
	far_cam.target = {1e9 - 1, 0, 0}
	must_ok(t, set_camera(&s, far_cam))
	testing.expect_value(t, pan(&s, -100, 0), Status.Invalid)
	testing.expect_value(t, camera_of(&s).target.x, 1e9 - 1)
	testing.expect_value(t, resize(&s, Viewport{width = 0, height = 10}), Status.Invalid)
	testing.expect_value(t, viewport_of(&s).width, 2000.0)
	must_ok(t, resize(&s, Viewport{origin = {10, 20}, width = 800, height = 600}))
	testing.expect_value(t, viewport_of(&s).width, 800.0)
}

@(test)
test_interaction_capture_focus_precedence :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 3, 0, 0, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	a := must_add(t, &s, billboard_plane({-100, 0, 0}, 20, 20))
	b := must_add(t, &s, billboard_plane({100, 0, 0}, 20, 20))
	testing.expect_value(t, up(&s, 1), Status.Wrong_Pointer) // idle
	must_ok(t, down(&s, a, 1))
	inter := interaction_of(&s)
	testing.expect(t, inter.owner == a && inter.pointer == 1 && inter.focus == a, "down captures and focuses")
	testing.expect_value(t, down(&s, b, 2), Status.Busy)
	testing.expect_value(t, down(&s, Handle(999), 0), Status.Stale)
	testing.expect_value(t, up(&s, 2), Status.Wrong_Pointer)
	testing.expect_value(t, up(&s, 0), Status.Invalid) // zero pointer is Invalid, capture preserved
	testing.expect_value(t, interaction_of(&s).pointer, u64(1))
	must_ok(t, focus(&s, b)) // refocus leaves capture alone
	testing.expect(t, interaction_of(&s).focus == b && interaction_of(&s).owner == a, "focus independent of capture")
	must_ok(t, blur(&s))
	testing.expect(t, interaction_of(&s).focus == 0 && interaction_of(&s).owner == a, "blur preserves capture")
	must_ok(t, set_visible(&s, b, false)) // b was blurred; hiding a non-owner keeps capture
	testing.expect_value(t, interaction_of(&s).owner, a)
	testing.expect_value(t, down(&s, b, 2), Status.Hidden) // hidden beats busy
	must_ok(t, cancel(&s))
	testing.expect(t, interaction_of(&s).owner == 0 && interaction_of(&s).pointer == 0, "cancel releases")
	must_ok(t, cancel(&s)) // idempotent
	testing.expect_value(t, down(&s, a, 0), Status.Invalid)
	must_ok(t, down(&s, a, 7))
	must_ok(t, set_visible(&s, a, false)) // hiding the owner clears capture and focus
	testing.expect(t, interaction_of(&s).owner == 0 && interaction_of(&s).focus == 0, "hide clears owner")
	must_ok(t, set_visible(&s, a, true))
	testing.expect(t, interaction_of(&s).owner == 0 && interaction_of(&s).focus == 0, "show restores neither")
	must_ok(t, down(&s, a, 3))
	must_ok(t, remove(&s, a))
	testing.expect(t, interaction_of(&s).owner == 0 && interaction_of(&s).pointer == 0, "remove clears capture")
	testing.expect_value(t, focus(&s, a), Status.Stale)
}

@(test)
test_snapshot_restore_independence_and_tamper :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 4, 2, 8, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	a := must_add(t, &s, billboard_plane({-100, 0, 0}, 20, 20))
	b := must_add(t, &s, billboard_plane({100, 0, 0}, 20, 20))
	c := must_add(t, &s, billboard_plane({0, 100, 0}, 20, 20))
	must_ok(t, set_visible(&s, b, false))
	must_ok(t, remove(&s, c)) // issued stays 3 with only serials 1,2 live
	conn := Connector {
		id = 7,
		from = element_anchor(a),
		to = element_anchor(b),
		kind = .Straight,
		stroke_width = 1,
		color = {1, 0, 0, 1},
	}
	must_ok(t, set_connectors(&s, []Connector{conn}))
	snap, sst := snapshot(&s, context.allocator)
	must_ok(t, sst)
	defer snapshot_destroy(&snap)
	testing.expect_value(t, snap.version, u32(1))
	testing.expect_value(t, snap.issued, u64(3))
	testing.expect_value(t, len(snap.planes), 2)
	// Mutating the snapshot copy must not affect the live scene.
	snap.planes[0].plane.width = 999
	pa, _ := get(&s, a)
	testing.expect_value(t, pa.width, 20.0)
	snap.planes[0].plane.width = 20
	snap_dup, _ := snapshot(&s, context.allocator)
	defer snapshot_destroy(&snap_dup)
	// Mutate the live scene, then restore and check independence + issuance.
	must_ok(t, remove(&s, a))
	must_ok(t, set_camera(&s, persp_cam(500)))
	r: Scene
	defer destroy(&r)
	must_ok(t, restore(&snap, &r, context.allocator, 4, 2, Viewport{width = 800, height = 600}))
	testing.expect_value(t, issued_of(&r), u64(3))
	testing.expect_value(t, viewport_of(&r).width, 800.0)
	rp, rst := get(&r, a)
	must_ok(t, rst)
	testing.expect_value(t, rp.width, 20.0)
	_, bst := get(&r, b)
	must_ok(t, bst)
	rbp, _ := get(&r, b)
	testing.expect(t, !rbp.visible, "snapshot preserves visibility")
	testing.expect_value(t, connector_count(&r), 1)
	rc, rok := connector_at(&r, 0)
	testing.expect(t, rok && rc.id == 7 && rc.from.handle == a && rc.to.handle == b, "snapshot preserves links")
	d := must_add(t, &r, billboard_plane({}, 10, 10))
	testing.expect_value(t, u64(d), u64(4)) // future issuance preserved
	// Tampered snapshots are rejected and leave the fresh owner untouched.
	snap_dup.version = 99
	r2: Scene
	testing.expect_value(t, restore(&snap_dup, &r2, context.allocator, 4, 2, vp2000()), Status.Invalid)
	_, gst := get(&r2, a)
	testing.expect_value(t, gst, Status.Invalid)
	destroy(&r2)
	snap_dup.version = 1
	testing.expect_value(t, len(snap_dup.planes), 2)
	snap_dup.planes[1].serial = snap_dup.planes[0].serial
	r3: Scene
	testing.expect_value(t, restore(&snap_dup, &r3, context.allocator, 4, 2, vp2000()), Status.Invalid)
	_, gst3 := get(&r3, a)
	testing.expect_value(t, gst3, Status.Invalid)
	destroy(&r3)
	// A connector referencing a missing serial restores as Stale.
	snap_dup.planes[1].serial = 2
	snap_dup.connectors[0].to.handle = Handle(999)
	r4: Scene
	testing.expect_value(t, restore(&snap_dup, &r4, context.allocator, 4, 2, vp2000()), Status.Stale)
	destroy(&r4)
	// Restore over a live owner is invalid and preserves it.
	testing.expect_value(t, restore(&snap, &r, context.allocator, 4, 2, vp2000()), Status.Invalid)
	_, rst2 := get(&r, a)
	must_ok(t, rst2)
}

@(test)
test_allocator_failure_init_scratch_snapshot :: proc(t: ^testing.T) {
	// init: fail each allocation in turn; owner stays reusable, no leaks.
	{
		f: Fault
		a := fault_make(&f)
		probe: Scene
		must_ok(t, init(&probe, a, 3, 2, default_camera(), vp2000()))
		nalloc := f.allocs
		destroy(&probe)
		testing.expect_value(t, f.live, 0)
		for k in 0 ..< nalloc {
			fault_reset(&f, k)
			s2: Scene
			st := init(&s2, a, 3, 2, default_camera(), vp2000())
			testing.expectf(t, st == .Out_Of_Memory, "init fail %d got %v", k, st)
			testing.expect_value(t, f.live, 0)
			must_ok(t, init(&s2, context.allocator, 1, 0, default_camera(), vp2000()))
			destroy(&s2)
		}
	}
	// scratch_init: same discipline over every allocation.
	{
		f: Fault
		a := fault_make(&f)
		probe: Scratch
		must_ok(t, scratch_init(&probe, a, 3, 5))
		nalloc := f.allocs
		scratch_destroy(&probe)
		testing.expect_value(t, f.live, 0)
		for k in 0 ..< nalloc {
			fault_reset(&f, k)
			s2: Scratch
			st := scratch_init(&s2, a, 3, 5)
			testing.expectf(t, st == .Out_Of_Memory, "scratch fail %d got %v", k, st)
			testing.expect_value(t, f.live, 0)
		}
	}
	// snapshot: partial copies roll back.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 3, 1, 4, ortho_cam(), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		x := must_add(t, &s, billboard_plane({}, 20, 20))
		y := must_add(t, &s, billboard_plane({100, 0, 0}, 20, 20))
	 must_ok(t, set_connectors(&s, []Connector{{id = 1, from = element_anchor(x), to = element_anchor(y), kind = .Straight, stroke_width = 1, color = {1, 1, 1, 1}}}))
		f: Fault
		a := fault_make(&f)
		probe, pst := snapshot(&s, a)
		must_ok(t, pst)
		nalloc := f.allocs
		snapshot_destroy(&probe)
		testing.expect_value(t, f.live, 0)
		for k in 0 ..< nalloc {
			fault_reset(&f, k)
			snap, st := snapshot(&s, a)
			testing.expectf(t, st == .Out_Of_Memory, "snapshot fail %d got %v", k, st)
			testing.expect_value(t, f.live, 0)
			snapshot_destroy(&snap)
		}
	}
	// Zero capacities allocate nothing and succeed even with a dead allocator.
	{
		f: Fault
		a := fault_make(&f)
		fault_reset(&f, 0)
		s2: Scene
		must_ok(t, init(&s2, a, 0, 0, default_camera(), vp2000()))
		testing.expect_value(t, f.calls, 0)
		destroy(&s2)
		fault_reset(&f, -1)
		scr2: Scratch
		must_ok(t, scratch_init(&scr2, a, 0, 0))
		scratch_destroy(&scr2)
		testing.expect_value(t, f.live, 0)
	}
}

@(test)
test_no_heap_during_frame_pick_and_edits :: proc(t: ^testing.T) {
	f: Fault
	a := fault_make(&f)
	s: Scene
	scr: Scratch
	must_ok(t, init(&s, a, 4, 2, ortho_cam(), vp2000()))
	// Endpoint planes may split the 24 cubic chords at their boundaries.
	must_ok(t, scratch_init(&scr, a, 4, 24 * (1 + 3 * 2)))
	defer destroy(&s)
	defer scratch_destroy(&scr)
	x := must_add(t, &s, billboard_plane({-100, 0, 0}, 40, 40))
	y := must_add(t, &s, billboard_plane({100, 0, 0}, 40, 40))
	must_ok(t, set_connectors(&s, []Connector{{id = 1, from = element_anchor(x), to = element_anchor(y), kind = .Cubic, stroke_width = 2, color = {0, 1, 0, 1}}}))
	f1, fst := frame(&s, &scr)
	must_ok(t, fst)
	paint1 := make([]Handle, len(f1.paint), context.temp_allocator)
	copy(paint1, f1.paint)
	fault_reset(&f, -1)
	for iter in 0 ..< 25 {
		fr, st := frame(&s, &scr)
		must_ok(t, st)
		testing.expect_value(t, len(fr.paint), len(paint1))
		for h, i in paint1 {
			testing.expect_value(t, fr.paint[i], h)
		}
		_, pst := pick(&s, &scr, Vec2{900, 1000})
		must_ok(t, pst)
		must_ok(t, orbit(&s, 0.5, 0))
		must_ok(t, orbit(&s, -0.5, 0))
		must_ok(t, pan(&s, 1, 1))
		must_ok(t, pan(&s, -1, -1))
		must_ok(t, zoom(&s, 1.5))
		must_ok(t, zoom(&s, 1 / 1.5))
		must_ok(t, update(&s, y, billboard_plane({100, 0, 0}, 40, 40)))
		testing.expectf(t, f.calls == 0 && f.frees == 0, "heap traffic on iteration %d", iter)
	}
}

@(test)
test_capacity_and_scratch_full_cases :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 3, 1, 0, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	a := must_add(t, &s, billboard_plane({-500, 0, 0}, 40, 40))
	b := must_add(t, &s, billboard_plane({500, 0, 0}, 40, 40))
	// A visible connector with zero span capacity fails the whole frame.
	must_ok(t, set_connectors(&s, []Connector{{id = 1, from = element_anchor(a), to = element_anchor(b), kind = .Straight, stroke_width = 1, color = {1, 1, 1, 1}}}))
	fr, fst := frame(&s, &scr)
	testing.expect_value(t, fst, Status.Full)
	testing.expect_value(t, len(fr.records), 0)
	testing.expect_value(t, len(fr.paint), 0)
	must_ok(t, set_connectors(&s, nil))
	fr2, fst2 := frame(&s, &scr)
	must_ok(t, fst2)
	testing.expect_value(t, len(fr2.paint), 2)
	// Link capacity exceeded preserves the previous list.
	one := []Connector{{id = 1, from = element_anchor(a), to = element_anchor(b), kind = .Straight, stroke_width = 1, color = {1, 1, 1, 1}}}
	must_ok(t, set_connectors(&s, one))
	two := []Connector{one[0], {id = 2, from = world_anchor({}), to = world_anchor({10, 0, 0}), kind = .Straight, stroke_width = 1, color = {1, 1, 1, 1}}}
	testing.expect_value(t, set_connectors(&s, two), Status.Full)
	testing.expect_value(t, connector_count(&s), 1)
	// Small scratch cannot hold all displayed planes.
	small: Scratch
	must_ok(t, scratch_init(&small, context.allocator, 1, 8))
	defer scratch_destroy(&small)
	_, pst := pick(&s, &small, Vec2{500, 1000})
	testing.expect_value(t, pst, Status.Full)
	_, fst3 := frame(&s, &small)
	testing.expect_value(t, fst3, Status.Full)
}
