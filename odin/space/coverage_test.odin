#+test
package space

import "core:math"
import "core:mem"
import "core:testing"

// Additional coverage beyond space/geometry/connector tests: independent
// ray and scaled-mapping references, boundary and threshold neighbours,
// winding reversal, restore allocation failure, ownership copies, a
// seeded replay against an independent state model, and connector
// bias/multi-occluder cases. Helpers (must_add, Fault, Rng, ref_*,
// record_for, paint_eq, world_conn, any_span_covers) come from the
// sibling test files in this package.

cov_set_yaw :: proc(t: ^testing.T, s: ^Scene, yaw: f64) -> f64 {
	c := persp_cam(1000)
	c.yaw_deg = yaw
	must_ok(t, set_camera(s, c))
	return camera_of(s).yaw_deg
}

cov_set_pitch :: proc(t: ^testing.T, s: ^Scene, pitch: f64) -> f64 {
	c := persp_cam(1000)
	c.pitch_deg = pitch
	must_ok(t, set_camera(s, c))
	return camera_of(s).pitch_deg
}

@(test)
test_ray_independent_vectors :: proc(t: ^testing.T) {
	inv_sqrt2 := 1 / math.sqrt(f64(2))
	// Perspective: E=(0,0,1000), B=+Z, R=+X, U=+Y, F=1000 (fp rounding).
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 1, 0, 0, persp_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		r0, st0 := ray(&s, Vec2{1000, 1000})
		must_ok(t, st0)
		expect_vec3_close(t, r0.origin, Vec3{0, 0, 1000}, 1e-9, "persp ray centre origin")
		expect_vec3_close(t, r0.dir, Vec3{0, 0, -1}, 1e-9, "persp ray centre dir")
		r1, st1 := ray(&s, Vec2{2000, 1000})
		must_ok(t, st1)
		expect_vec3_close(t, r1.dir, Vec3{inv_sqrt2, 0, -inv_sqrt2}, 1e-9, "persp ray right dir")
		r2, st2 := ray(&s, Vec2{1000, 0})
		must_ok(t, st2)
		expect_vec3_close(t, r2.dir, Vec3{0, inv_sqrt2, -inv_sqrt2}, 1e-9, "persp ray top dir")
		// Inverse consistency: the point at depth 1000 on r1 projects back.
		p := vadd(r1.origin, vscale(r1.dir, 1000 * math.sqrt(f64(2))))
		back, bst := project(&s, p)
		must_ok(t, bst)
		expect_vec2_close(t, back, Vec2{2000, 1000}, 1e-6, "persp ray/project inverse")
	}
	// Orthographic: origin = E - near*B + distance*q, dir = -B.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 1, 0, 0, ortho_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		r0, st0 := ray(&s, Vec2{1000, 1000})
		must_ok(t, st0)
		expect_vec3_close(t, r0.origin, Vec3{0, 0, 990}, 1e-9, "ortho ray centre origin")
		expect_vec3_close(t, r0.dir, Vec3{0, 0, -1}, 1e-12, "ortho ray dir")
		r1, st1 := ray(&s, Vec2{2000, 500})
		must_ok(t, st1)
		expect_vec3_close(t, r1.origin, Vec3{1000, 500, 990}, 1e-6, "ortho ray offset origin")
		p := vadd(r1.origin, vscale(r1.dir, 990))
		back, bst := project(&s, p)
		must_ok(t, bst)
		expect_vec2_close(t, back, Vec2{2000, 500}, 1e-6, "ortho ray/project inverse")
	}
	// Offset viewport: the midpoint moves with the origin.
	{
		s: Scene
		scr: Scratch
		vp := Viewport{origin = {100, 50}, width = 2000, height = 2000}
		init_scene(t, &s, &scr, 1, 0, 0, ortho_cam(1000), vp)
		defer destroy(&s)
		defer scratch_destroy(&scr)
		r0, st0 := ray(&s, Vec2{1100, 1050})
		must_ok(t, st0)
		expect_vec3_close(t, r0.origin, Vec3{0, 0, 990}, 1e-9, "offset ortho ray origin")
		r1, st1 := ray(&s, Vec2{2100, 1050})
		must_ok(t, st1)
		expect_vec3_close(t, r1.origin, Vec3{1000, 0, 990}, 1e-6, "offset ortho ray right origin")
	}
}

@(test)
test_camera_boundaries_and_wrap :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 1, 0, 0, persp_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	// Yaw wrap to (-180, 180]: both half-turn spellings land on +180.
	yaw_cases := [11][2]f64{
		{180, 180}, {-180, 180}, {540, 180}, {-540, 180}, {181, -179},
		{-181, 179}, {360, 0}, {-360, 0}, {0, 0}, {179.5, 179.5}, {-179.5, -179.5},
	}
	for cs in yaw_cases {
		expect_close(t, cov_set_yaw(t, &s, cs[0]), cs[1], 1e-12, "yaw wrap")
	}
	pitch_cases := [6][2]f64{{89, 89}, {-89, -89}, {90, 89}, {-90, -89}, {500, 89}, {-500, -89}}
	for cs in pitch_cases {
		expect_close(t, cov_set_pitch(t, &s, cs[0]), cs[1], 1e-12, "pitch clamp")
	}
	// Invalid cameras are rejected atomically (sentinel distance 777 stays).
	must_ok(t, set_camera(&s, persp_cam(777)))
	bad := [11]Camera{}
	bad[0] = persp_cam(1000); bad[0].fov_deg = 0.999
	bad[1] = persp_cam(1000); bad[1].fov_deg = 170.001
	bad[2] = persp_cam(1000); bad[2].fov_deg = nan_f()
	bad[3] = persp_cam(1000); bad[3].near = 9e-7
	bad[4] = persp_cam(1000); bad[4].far = 1000000001
	bad[5] = persp_cam(1000); bad[5].far = 5 // far <= near
	bad[6] = persp_cam(1000); bad[6].distance = 9e-7
	bad[7] = persp_cam(1000); bad[7].distance = 1000000001
	bad[8] = persp_cam(1000); bad[8].target.x = 1000000001
	bad[9] = persp_cam(1000); bad[9].yaw_deg = 1000000001
	bad[10] = persp_cam(1000); bad[10].pitch_deg = inf_f()
	for bc in bad {
		testing.expect_value(t, set_camera(&s, bc), Status.Invalid)
		testing.expect_value(t, camera_of(&s).distance, 777.0)
	}
	// Boundary values themselves are valid.
	good := [6]Camera{}
	good[0] = persp_cam(1000); good[0].fov_deg = 1
	good[1] = persp_cam(1000); good[1].fov_deg = 170
	good[2] = persp_cam(1000); good[2].near = 1e-6
	good[3] = persp_cam(1000); good[3].far = 1e9
	good[4] = persp_cam(1000); good[4].distance = 1e-6
	good[5] = persp_cam(1000); good[5].distance = 1e9
	for gc in good {
		must_ok(t, set_camera(&s, gc))
	}
	// Zoom factor validation and clamping.
	must_ok(t, set_camera(&s, persp_cam(1000)))
	testing.expect_value(t, zoom(&s, 0), Status.Invalid)
	testing.expect_value(t, zoom(&s, nan_f()), Status.Invalid)
	testing.expect_value(t, zoom(&s, inf_f()), Status.Invalid)
	testing.expect_value(t, zoom(&s, 1000000001), Status.Invalid)
	testing.expect_value(t, camera_of(&s).distance, 1000.0)
	must_ok(t, zoom(&s, 1e-6))
	expect_close(t, camera_of(&s).distance, 1e-3, 1e-12, "zoom tiny factor")
	must_ok(t, set_camera(&s, persp_cam(1000)))
	must_ok(t, zoom(&s, 1e9))
	testing.expect_value(t, camera_of(&s).distance, 1e9)
	// Orbit delta bound / nonfinite rejection is atomic; pan likewise.
	c2 := persp_cam(1000)
	c2.yaw_deg = 10
	c2.pitch_deg = 10
	must_ok(t, set_camera(&s, c2))
	testing.expect_value(t, orbit(&s, 1000000001, 0), Status.Invalid)
	testing.expect_value(t, camera_of(&s).yaw_deg, 10.0)
	testing.expect_value(t, orbit(&s, 0, inf_f()), Status.Invalid)
	testing.expect_value(t, camera_of(&s).pitch_deg, 10.0)
	must_ok(t, orbit(&s, 179, 0))
	testing.expect_value(t, camera_of(&s).yaw_deg, -171.0)
	testing.expect_value(t, pan(&s, nan_f(), 0), Status.Invalid)
	testing.expect_value(t, pan(&s, 0, inf_f()), Status.Invalid)
	expect_vec3_close(t, camera_of(&s).target, Vec3{}, 0, "pan rejection preserves target")
}

@(test)
test_plane_dimension_and_quaternion_boundaries :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 8, 0, 0, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	// Boundary-valid planes.
	must_add(t, &s, billboard_plane({}, 1e-6, 20))
	must_add(t, &s, billboard_plane({}, 1e9, 20))
	must_add(t, &s, billboard_plane({1e9, 0, 0}, 20, 20))
	must_add(t, &s, billboard_plane({-1e9, 0, 0}, 20, 20))
	scaled_ok := billboard_plane({300, 0, 0}, 5e8, 20)
	scaled_ok.scale = 2 // scaled side exactly 1e9
	must_add(t, &s, scaled_ok)
	tiny_q := must_add(t, &s, fixed_plane({400, 0, 0}, Quat{0, 0, 0, 2e-12}, 20, 20))
	gp, gst := get(&s, tiny_q)
	must_ok(t, gst)
	expect_close(t, gp.orientation.w, 1, 1e-9, "tiny quaternion normalised")
	big_q := must_add(t, &s, fixed_plane({500, 0, 0}, Quat{2, 0, 0, 0}, 20, 20))
	gp2, _ := get(&s, big_q)
	expect_close(t, gp2.orientation.x, 1, 1e-12, "quaternion scaled to unit")
	bb := billboard_plane({600, 0, 0}, 20, 20)
	bb.orientation = Quat{9, 9, 9, 9} // billboards store identity
	bb_h := must_add(t, &s, bb)
	gp3, _ := get(&s, bb_h)
	testing.expect_value(t, gp3.orientation.x, 0.0)
	testing.expect_value(t, gp3.orientation.y, 0.0)
	testing.expect_value(t, gp3.orientation.z, 0.0)
	testing.expect_value(t, gp3.orientation.w, 1.0)
	testing.expect_value(t, issued_of(&s), u64(8))
	// Just past each bound is invalid and issues no serial.
	bad_scaled := billboard_plane({}, 6e8, 20)
	bad_scaled.scale = 2 // scaled side 1.2e9
	bad := [8]Plane{
		billboard_plane({}, 9e-7, 20),
		billboard_plane({}, 1000000001, 20),
		billboard_plane({1000000001, 0, 0}, 20, 20),
		billboard_plane({}, 20, inf_f()),
		bad_scaled,
		fixed_plane({}, Quat{0, 0, 0, 5e-13}, 20, 20),
		fixed_plane({}, Quat{inf_f(), 0, 0, 1}, 20, 20),
		{centre = {}, orientation = Quat{0, 0, 0, 1}, width = 20, height = 20, scale = 9e-7, visible = true},
	}
	for bp in bad {
		_, st := add(&s, bp)
		testing.expect_value(t, st, Status.Invalid)
		testing.expect_value(t, issued_of(&s), u64(8))
	}
}

@(test)
test_independent_scaled_mapping_and_resolve :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 3, 0, 0, persp_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	ang := 30 * PI / 180
	q := Quat{0, math.sin(ang / 2), 0, math.cos(ang / 2)}
	pl := fixed_plane({10, 20, 30}, q, 80, 40)
	pl.scale = 2.5
	h := must_add(t, &s, pl)
	a := ref_quat_rotate(q, {1, 0, 0})
	c := ref_quat_rotate(q, {0, 1, 0})
	sref_world := proc(lp: Vec2, a, c: Vec3) -> Vec3 {
		return Vec3 {
			10 + 2.5 * ((lp.x - 40) * a.x + (20 - lp.y) * c.x),
			20 + 2.5 * ((lp.x - 40) * a.y + (20 - lp.y) * c.y),
			30 + 2.5 * ((lp.x - 40) * a.z + (20 - lp.y) * c.z),
		}
	}
	for lp in ([5]Vec2{{0, 0}, {80, 40}, {40, 20}, {-20, 90}, {100, -10}}) {
		want := ref_project(persp_cam(1000), vp2000(), sref_world(lp, a, c))
		got, st := to_client(&s, h, lp)
		must_ok(t, st)
		expect_vec2_close(t, got, want, 1e-6, "independent scaled fixed mapping")
		back, st2 := to_local(&s, h, got)
		must_ok(t, st2)
		expect_vec2_close(t, back, lp, 1e-6, "scaled fixed round trip")
	}
	// Extrapolated element anchor resolves through the same reference.
	rw, rst := resolve(&s, element_anchor(h, 1.5, -0.5))
	must_ok(t, rst)
	expect_vec3_close(t, rw, sref_world(Vec2{120, -20}, a, c), 1e-6, "extrapolated anchor resolve")
	// Scaled billboard anchors: scale multiplies the centred offset.
	bb := billboard_plane({100, 50, -20}, 40, 20)
	bb.scale = 3
	bh := must_add(t, &s, bb)
	rw2, rst2 := resolve(&s, element_anchor(bh, 1, 0))
	must_ok(t, rst2)
	expect_vec3_close(t, rw2, Vec3{160, 80, -20}, 1e-9, "scaled billboard anchor corner")
	rw3, rst3 := resolve(&s, element_anchor(bh, 0.5, 0.5))
	must_ok(t, rst3)
	expect_vec3_close(t, rw3, Vec3{100, 50, -20}, 1e-9, "scaled billboard anchor centre")
	// World anchors pass through at the coordinate bound.
	rw4, rst4 := resolve(&s, world_anchor({1e9, -1e9, 0}))
	must_ok(t, rst4)
	expect_vec3_close(t, rw4, Vec3{1e9, -1e9, 0}, 0, "world anchor passthrough")
}

@(test)
test_pick_fringe_tolerance_and_clamp :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 1, 0, 0, ortho_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	h := must_add(t, &s, billboard_plane({}, 100, 100))
	// Centre hit: local centre, world origin, ortho ray distance 990.
	pk, pst := pick(&s, &scr, Vec2{1000, 1000})
	must_ok(t, pst)
	testing.expect_value(t, pk.handle, h)
	expect_vec2_close(t, pk.local, Vec2{50, 50}, 1e-9, "centre pick local")
	expect_vec3_close(t, pk.world, Vec3{}, 1e-9, "centre pick world")
	expect_close(t, pk.distance, 990, 1e-6, "centre pick ray distance")
	// Within the 1e-8 local tolerance outside each edge: hit, clamped.
	px, pxs := pick(&s, &scr, Vec2{949.999999995, 1000}) // local x = -5e-9
	must_ok(t, pxs)
	testing.expect_value(t, px.handle, h)
	expect_close(t, px.local.x, 0, 0, "fringe x clamped to 0")
	px2, px2s := pick(&s, &scr, Vec2{1050.000000005, 1000}) // local x = 100+5e-9
	must_ok(t, px2s)
	expect_close(t, px2.local.x, 100, 0, "fringe x clamped to width")
	py, pys := pick(&s, &scr, Vec2{1000, 949.999999995}) // local y = -5e-9
	must_ok(t, pys)
	expect_close(t, py.local.y, 0, 0, "fringe y clamped to 0")
	// Beyond the tolerance: miss (single plane, scan continues to nothing).
	_, ms1 := pick(&s, &scr, Vec2{949.999999, 1000}) // local x = -1e-6
	testing.expect_value(t, ms1, Status.Miss)
	_, ms2 := pick(&s, &scr, Vec2{1050.000001, 1000})
	testing.expect_value(t, ms2, Status.Miss)
	_, ms3 := pick(&s, &scr, Vec2{1000, 1050.000001})
	testing.expect_value(t, ms3, Status.Miss)
}

@(test)
test_pick_three_stack_and_edge_on_fallthrough :: proc(t: ^testing.T) {
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 4, 0, 0, ortho_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		back := must_add(t, &s, billboard_plane({0, 0, -100}, 200, 200))
		mid := must_add(t, &s, billboard_plane({0, 0, 0}, 100, 100))
		front := must_add(t, &s, billboard_plane({0, 0, 100}, 100, 100))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expect(t, paint_eq(fr, []Handle{back, mid, front}), "three-stack paint far to near")
		// A point only the wide back plane covers falls through the stack.
		pk0, pst0 := pick(&s, &scr, Vec2{1075, 1000})
		must_ok(t, pst0)
		testing.expect_value(t, pk0.handle, back)
		pk, pst := pick(&s, &scr, Vec2{1000, 1000})
		must_ok(t, pst)
		testing.expect_value(t, pk.handle, front)
		expect_vec3_close(t, pk.world, Vec3{0, 0, 100}, 1e-9, "front world")
		must_ok(t, set_visible(&s, front, false))
		pk2, _ := pick(&s, &scr, Vec2{1000, 1000})
		testing.expect_value(t, pk2.handle, mid)
		must_ok(t, set_visible(&s, mid, false))
		pk3, _ := pick(&s, &scr, Vec2{1000, 1000})
		testing.expect_value(t, pk3.handle, back)
	}
	// An edge-on plane in front is not displayed and never blocks the pick.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 2, 0, 0, ortho_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		bk := must_add(t, &s, billboard_plane({0, 0, -100}, 200, 200))
		ang := 90 * PI / 180
		edge_q := Quat{0, math.sin(ang / 2), 0, math.cos(ang / 2)}
		must_add(t, &s, fixed_plane({0, 0, 100}, edge_q, 100, 100))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expect(t, paint_eq(fr, []Handle{bk}), "edge-on plane leaves the stack")
		pk, pst := pick(&s, &scr, Vec2{1000, 1000})
		must_ok(t, pst)
		testing.expect_value(t, pk.handle, bk)
	}
}

@(test)
test_emit_paint_cycles_dag_and_degenerate :: proc(t: ^testing.T) {
	// n = 0 and n = 1 (including a self-edge) terminate with a permutation.
	{
		scr: Scratch
		must_ok(t, scratch_init(&scr, context.allocator, 2, 0))
		defer scratch_destroy(&scr)
		testing.expect_value(t, emit_paint(&scr, 0, 0), 0)
		ordering_setup(&scr, []int{0}, []int{0})
		testing.expect_value(t, emit_paint(&scr, 1, 1), 1)
		testing.expect_value(t, scr.paint[0], Handle(1))
	}
	// Four-cycle 0->1->2->3->0, priority [1,2,3,0]: the fallback takes the
	// priority head (1), after which the ring unrolls 2, 3, 0.
	{
		scr: Scratch
		must_ok(t, scratch_init(&scr, context.allocator, 4, 0))
		defer scratch_destroy(&scr)
		ordering_setup(&scr, []int{1, 2, 3, 0}, []int{0 * 4 + 1, 1 * 4 + 2, 2 * 4 + 3, 3 * 4 + 0})
		testing.expect_value(t, emit_paint(&scr, 4, 4), 4)
		testing.expect_value(t, scr.paint[0], Handle(2))
		testing.expect_value(t, scr.paint[1], Handle(3))
		testing.expect_value(t, scr.paint[2], Handle(4))
		testing.expect_value(t, scr.paint[3], Handle(1))
	}
	// Four-cycle plus chord 0->2, priority [0,1,2,3]: fallback takes 0,
	// then the remaining chain is unblocked in priority order.
	{
		scr: Scratch
		must_ok(t, scratch_init(&scr, context.allocator, 4, 0))
		defer scratch_destroy(&scr)
		ordering_setup(&scr, []int{0, 1, 2, 3}, []int{0 * 4 + 1, 1 * 4 + 2, 2 * 4 + 3, 3 * 4 + 0, 0 * 4 + 2})
		testing.expect_value(t, emit_paint(&scr, 4, 4), 4)
		for i in 0 ..< 4 {
			testing.expect_value(t, scr.paint[i], Handle(i + 1))
		}
	}
	// Diamond DAG 3->1, 3->2, 1->0, 2->0 with reversed priority [0,1,2,3]:
	// topological emission is [3,1,2,0] (handles 4,2,3,1), no fallback.
	{
		scr: Scratch
		must_ok(t, scratch_init(&scr, context.allocator, 4, 0))
		defer scratch_destroy(&scr)
		ordering_setup(&scr, []int{0, 1, 2, 3}, []int{3 * 4 + 1, 3 * 4 + 2, 1 * 4 + 0, 2 * 4 + 0})
		testing.expect_value(t, emit_paint(&scr, 4, 4), 4)
		testing.expect_value(t, scr.paint[0], Handle(4))
		testing.expect_value(t, scr.paint[1], Handle(2))
		testing.expect_value(t, scr.paint[2], Handle(3))
		testing.expect_value(t, scr.paint[3], Handle(1))
	}
}

@(test)
test_overlap_depth_tie_threshold :: proc(t: ^testing.T) {
	// Witness geometry with the overlap sample depths moved to just inside
	// the tie threshold (diff 5e-7 <= 1e-9*960): no edge is contributed, so
	// centre-depth priority [12,3] survives and the pick follows it. An
	// implementation without the threshold would emit [3,12] and pick 12.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 2, 0, 0, ortho_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		h3 := must_add(t, &s, fixed_plane({80, 0, 40 - 5e-7}, Quat{0, 0, 0, 1}, 20, 20))
		ang := -math.atan2(f64(1), f64(2))
		q12 := Quat{0, math.sin(ang / 2), 0, math.cos(ang / 2)}
		h12 := must_add(t, &s, fixed_plane({0, 0, 0}, q12, 100 * math.sqrt(f64(5)), 20))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expectf(t, paint_eq(fr, []Handle{h12, h3}), "sub-threshold sample diff keeps priority, got %v", fr.paint)
		pk, pst := pick(&s, &scr, Vec2{1080, 1000})
		must_ok(t, pst)
		testing.expect_value(t, pk.handle, h3)
	}
	// Just outside the threshold (diff 2 > 1e-9*960) the edge applies and
	// reverses centre priority, as in the witness.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 2, 0, 0, ortho_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		h3 := must_add(t, &s, fixed_plane({80, 0, 38}, Quat{0, 0, 0, 1}, 20, 20))
		ang := -math.atan2(f64(1), f64(2))
		q12 := Quat{0, math.sin(ang / 2), 0, math.cos(ang / 2)}
		h12 := must_add(t, &s, fixed_plane({0, 0, 0}, q12, 100 * math.sqrt(f64(5)), 20))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expectf(t, paint_eq(fr, []Handle{h3, h12}), "above-threshold sample diff emits edge, got %v", fr.paint)
		pk, pst := pick(&s, &scr, Vec2{1080, 1000})
		must_ok(t, pst)
		testing.expect_value(t, pk.handle, h12)
	}
}

@(test)
test_winding_reversed_witness :: proc(t: ^testing.T) {
	// The witness tilted plane with its C axis negated (height direction
	// flipped): the same physical rectangle with reversed projected
	// winding. Overlap clipping must accept either winding and still
	// paint [3,12] and pick 12 at the overlap centroid.
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 2, 0, 0, ortho_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	sqrt5 := math.sqrt(f64(5))
	ang := -math.atan2(f64(1), f64(2))
	c0 := math.cos(ang / 2)
	s0 := math.sin(ang / 2)
	qflip := Quat{c0, 0, -s0, 0} // q12 composed with a local 180-degree X flip
	a_ref := ref_quat_rotate(qflip, {1, 0, 0})
	expect_close(t, a_ref.x, 2 / sqrt5, 1e-12, "reversed witness axis x")
	expect_close(t, a_ref.z, 1 / sqrt5, 1e-12, "reversed witness axis z")
	c_ref := ref_quat_rotate(qflip, {0, 1, 0})
	expect_vec3_close(t, c_ref, Vec3{0, -1, 0}, 1e-12, "reversed witness C axis")
	h3 := must_add(t, &s, fixed_plane({80, 0, 20}, Quat{0, 0, 0, 1}, 20, 20))
	h12 := must_add(t, &s, fixed_plane({0, 0, 0}, qflip, 100 * sqrt5, 20))
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	testing.expectf(t, paint_eq(fr, []Handle{h3, h12}), "reversed-winding paint must be [3 12], got %v", fr.paint)
	pk, pst := pick(&s, &scr, Vec2{1080, 1000})
	must_ok(t, pst)
	testing.expect_value(t, pk.handle, h12)
	expect_vec3_close(t, pk.world, Vec3{80, 0, 40}, 1e-6, "reversed witness hit world")
	expect_close(t, pk.local.y, 10, 1e-6, "reversed witness local y")
	expect_close(t, pk.local.x, 200 / sqrt5 + 50 * sqrt5, 1e-6, "reversed witness local x")
}

@(test)
test_classification_depth_and_side_boundaries :: proc(t: ^testing.T) {
	// Near/far inclusive corners and whole-plane straddle rejection.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 4, 0, 0, persp_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		far_b := must_add(t, &s, billboard_plane({0, 0, -99000}, 40, 40)) // depth == far
		hang := 22.5 * PI / 180
		qx := Quat{math.sin(hang), 0, 0, math.cos(hang)} // 45 degrees about X
		straddle := must_add(t, &s, fixed_plane({0, 0, 995}, qx, 40, 40)) // one corner nearer than near
		inside := must_add(t, &s, fixed_plane({0, 0, 975}, qx, 40, 40)) // nearest corner depth ~10.86
		near_b := must_add(t, &s, billboard_plane({0, 0, 990}, 40, 40)) // depth == near, in view
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		rec_far, ok_far := record_for(fr, far_b)
		testing.expect(t, ok_far && rec_far.classification == .Displayed, "far-inclusive plane displays")
		rec_straddle, ok_straddle := record_for(fr, straddle)
		testing.expect(t, ok_straddle && rec_straddle.classification == .Depth_Rejected, "near-straddling plane rejected entirely")
		rec_inside, ok_inside := record_for(fr, inside)
		testing.expect(t, ok_inside && rec_inside.classification == .Displayed, "plane wholly beyond near displays")
		rec_near, ok_near := record_for(fr, near_b)
		testing.expect(t, ok_near && rec_near.classification == .Displayed, "near-inclusive plane displays")
		testing.expect_value(t, len(fr.paint), 3)
		// Point depth boundaries just outside near/far are misses.
		_, ms1 := project(&s, {0, 0, 990.000001})
		testing.expect_value(t, ms1, Status.Miss)
		_, ms2 := project(&s, {0, 0, -99001})
		testing.expect_value(t, ms2, Status.Miss)
	}
	// Side culling is conservative: partially outside displays, wholly
	// outside on either side is culled.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 3, 0, 0, ortho_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		partial := must_add(t, &s, billboard_plane({990, 0, 0}, 40, 40)) // bbox [1970,2010]
		must_add(t, &s, billboard_plane({1030, 0, 0}, 40, 40)) // bbox starts 2010
		must_add(t, &s, billboard_plane({-1030, 0, 0}, 40, 40)) // bbox ends -10
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expect(t, paint_eq(fr, []Handle{partial}), "only the partially visible plane displays")
		_, ms := project(&s, {0, 0, 990.000001}) // ortho depth just below near
		testing.expect_value(t, ms, Status.Miss)
		_, ok_far := project(&s, {0, 0, -99000}) // ortho depth exactly far
		must_ok(t, ok_far)
	}
}

@(test)
test_pick_recomputes_after_camera_move :: proc(t: ^testing.T) {
	// Stale-frame counterexample: after a pan, picks and frame corners use
	// the new camera, never the pre-pan values.
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 1, 0, 0, ortho_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	h := must_add(t, &s, billboard_plane({}, 100, 100))
	pk0, pst0 := pick(&s, &scr, Vec2{1000, 1000})
	must_ok(t, pst0)
	testing.expect_value(t, pk0.handle, h)
	_, pre_miss := pick(&s, &scr, Vec2{1500, 1000})
	testing.expect_value(t, pre_miss, Status.Miss)
	fr1, fst1 := frame(&s, &scr)
	must_ok(t, fst1)
	rec1, ok1 := record_for(fr1, h)
	testing.expect(t, ok1, "pre-pan record present")
	expect_close(t, rec1.corners_client[0].x, 950, 1e-6, "pre-pan corner x")
	must_ok(t, pan(&s, 500, 0)) // target (-500,0,0): plane centre client x -> 1500
	_, post_miss := pick(&s, &scr, Vec2{1000, 1000})
	testing.expect_value(t, post_miss, Status.Miss)
	pk1, pst1 := pick(&s, &scr, Vec2{1500, 1000})
	must_ok(t, pst1)
	testing.expect_value(t, pk1.handle, h)
	fr2, fst2 := frame(&s, &scr)
	must_ok(t, fst2)
	rec2, ok2 := record_for(fr2, h)
	testing.expect(t, ok2, "post-pan record present")
	expect_close(t, rec2.corners_client[0].x, 1450, 1e-6, "post-pan corner x")
}

@(test)
test_restore_allocation_failure_and_exhausted :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 4, 2, 4, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	a := must_add(t, &s, billboard_plane({-100, 0, 0}, 20, 20))
	b := must_add(t, &s, billboard_plane({100, 0, 0}, 20, 20))
	c := must_add(t, &s, billboard_plane({0, 100, 0}, 20, 20))
	must_ok(t, remove(&s, b)) // issued 3, live serials {1,3}
	must_ok(t, set_connectors(&s, []Connector{world_conn(9, {}, {10, 0, 0})}))
	snap, sst := snapshot(&s, context.allocator)
	must_ok(t, sst)
	defer snapshot_destroy(&snap)
	// Allocation failure at every restore ordinal: fresh owner untouched
	// and reusable, nothing leaked.
	{
		f: Fault
		fa := fault_make(&f)
		probe: Scene
		must_ok(t, restore(&snap, &probe, fa, 4, 2, vp2000()))
		nalloc := f.allocs
		destroy(&probe)
		testing.expect_value(t, f.live, 0)
		testing.expect(t, nalloc >= 1, "restore allocates at least once")
		for k in 0 ..< nalloc {
			fault_reset(&f, k)
			out: Scene
			st := restore(&snap, &out, fa, 4, 2, vp2000())
			testing.expectf(t, st == .Out_Of_Memory, "restore fail %d got %v", k, st)
			testing.expect_value(t, f.live, 0)
			_, gst := get(&out, a)
			testing.expect_value(t, gst, Status.Invalid)
			must_ok(t, init(&out, context.allocator, 1, 0, default_camera(), vp2000()))
			destroy(&out)
			testing.expect_value(t, f.live, 0)
		}
		// Undersized capacities fail with Full before any allocation.
		fault_reset(&f, -1)
		out2: Scene
		testing.expect_value(t, restore(&snap, &out2, fa, 1, 2, vp2000()), Status.Full)
		testing.expect_value(t, f.calls, 0)
		destroy(&out2)
		fault_reset(&f, -1)
		out3: Scene
		testing.expect_value(t, restore(&snap, &out3, fa, 4, 0, vp2000()), Status.Full)
		testing.expect_value(t, f.calls, 0)
		destroy(&out3)
		// Nil snapshot / nil owner / zero allocator are invalid.
		out4: Scene
		testing.expect_value(t, restore(nil, &out4, fa, 4, 2, vp2000()), Status.Invalid)
		testing.expect_value(t, restore(&snap, nil, fa, 4, 2, vp2000()), Status.Invalid)
		testing.expect_value(t, restore(&snap, &out4, mem.Allocator{}, 4, 2, vp2000()), Status.Invalid)
		destroy(&out4)
		_, zst := snapshot(&s, mem.Allocator{})
		testing.expect_value(t, zst, Status.Invalid)
		_ = c
	}
	// Size overflow is Exhausted before any allocation attempt.
	{
		f: Fault
		fa := fault_make(&f)
		s2: Scene
		testing.expect_value(t, init(&s2, fa, max(int), 0, default_camera(), vp2000()), Status.Exhausted)
		testing.expect_value(t, f.calls, 0)
		testing.expect_value(t, init(&s2, fa, 0, max(int), default_camera(), vp2000()), Status.Exhausted)
		testing.expect_value(t, f.calls, 0)
		testing.expect_value(t, init(&s2, fa, -1, 0, default_camera(), vp2000()), Status.Invalid)
		must_ok(t, init(&s2, fa, 1, 0, default_camera(), vp2000()))
		destroy(&s2)
		testing.expect_value(t, f.live, 0)
		fault_reset(&f, -1)
		scr2: Scratch
		testing.expect_value(t, scratch_init(&scr2, fa, max(int), 0), Status.Exhausted)
		testing.expect_value(t, f.calls, 0)
		testing.expect_value(t, scratch_init(&scr2, fa, -1, 0), Status.Invalid)
		testing.expect_value(t, f.live, 0)
		// Nonzero plane capacity with an overflowing link/span capacity is
		// rejected before any allocation (design.md: check sizes first).
		fault_reset(&f, -1)
		s3: Scene
		testing.expect_value(t, init(&s3, fa, 2, max(int), default_camera(), vp2000()), Status.Exhausted)
		testing.expect_value(t, f.calls, 0)
		destroy(&s3)
		fault_reset(&f, -1)
		scr3: Scratch
		testing.expect_value(t, scratch_init(&scr3, fa, 2, max(int)), Status.Exhausted)
		testing.expect_value(t, f.calls, 0)
		scratch_destroy(&scr3)
		fault_reset(&f, -1)
		out5: Scene
		testing.expect_value(t, restore(&snap, &out5, fa, 4, max(int), vp2000()), Status.Exhausted)
		testing.expect_value(t, f.calls, 0)
		destroy(&out5)
	}
}

@(test)
test_snapshot_empty_tamper_and_capacities :: proc(t: ^testing.T) {
	// Empty scene: snapshot/restore round trip, issuance restarts at 1.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 2, 1, 4, ortho_cam(), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		snap, sst := snapshot(&s, context.allocator)
		must_ok(t, sst)
		defer snapshot_destroy(&snap)
		testing.expect_value(t, len(snap.planes), 0)
		testing.expect_value(t, len(snap.connectors), 0)
		testing.expect_value(t, snap.issued, u64(0))
		r: Scene
		defer destroy(&r)
		must_ok(t, restore(&snap, &r, context.allocator, 2, 1, vp2000()))
		h := must_add(t, &r, billboard_plane({}, 20, 20))
		testing.expect_value(t, u64(h), u64(1))
	}
	// Issued high-water mark survives a vacancy-only snapshot.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 2, 0, 4, ortho_cam(), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		ha := must_add(t, &s, billboard_plane({}, 20, 20))
		hb := must_add(t, &s, billboard_plane({100, 0, 0}, 20, 20))
		must_ok(t, remove(&s, hb))
		snap, sst := snapshot(&s, context.allocator)
		must_ok(t, sst)
		defer snapshot_destroy(&snap)
		testing.expect_value(t, snap.issued, u64(2))
		testing.expect_value(t, len(snap.planes), 1)
		// Tamper: serial beyond the high-water mark.
		snap.planes[0].serial = 99
		r: Scene
		testing.expect_value(t, restore(&snap, &r, context.allocator, 2, 0, vp2000()), Status.Invalid)
		_, gst := get(&r, ha)
		testing.expect_value(t, gst, Status.Invalid)
		destroy(&r)
		// Tamper: zero serial.
		snap.planes[0].serial = 0
		r2: Scene
		testing.expect_value(t, restore(&snap, &r2, context.allocator, 2, 0, vp2000()), Status.Invalid)
		destroy(&r2)
		// Untouched copy still restores and preserves future issuance.
		snap.planes[0].serial = 1
		r3: Scene
		defer destroy(&r3)
		must_ok(t, restore(&snap, &r3, context.allocator, 2, 0, vp2000()))
		h3 := must_add(t, &r3, billboard_plane({}, 10, 10))
		testing.expect_value(t, u64(h3), u64(3))
		snapshot_destroy(&snap)
		snapshot_destroy(&snap) // idempotent
	}
	// Tamper: duplicate connector IDs restore as Duplicate.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 2, 2, 4, ortho_cam(), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		must_add(t, &s, billboard_plane({}, 20, 20))
		must_ok(t, set_connectors(&s, []Connector{world_conn(1, {}, {10, 0, 0}), world_conn(2, {20, 0, 0}, {30, 0, 0})}))
		snap, sst := snapshot(&s, context.allocator)
		must_ok(t, sst)
		defer snapshot_destroy(&snap)
		snap.connectors[1].id = snap.connectors[0].id
		r: Scene
		testing.expect_value(t, restore(&snap, &r, context.allocator, 2, 2, vp2000()), Status.Duplicate)
		destroy(&r)
	}
}

@(test)
test_ownership_copies_are_independent :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 3, 2, 4, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	// add copies the Plane value in.
	pl := billboard_plane({1, 2, 3}, 20, 10)
	h := must_add(t, &s, pl)
	pl.width = 999
	pl.centre.x = 555
	gp, gst := get(&s, h)
	must_ok(t, gst)
	testing.expect_value(t, gp.width, 20.0)
	testing.expect_value(t, gp.centre.x, 1.0)
	// get returns a copy: mutating it does not reach the scene.
	gp.width = 777
	gp2, _ := get(&s, h)
	testing.expect_value(t, gp2.width, 20.0)
	// slot_at and camera_of also return copies.
	_, sp, sok := slot_at(&s, 0)
	testing.expect(t, sok, "slot 0 occupied")
	sp.width = 5
	gp3, _ := get(&s, h)
	testing.expect_value(t, gp3.width, 20.0)
	cam_copy := camera_of(&s)
	cam_copy.distance = 42
	testing.expect_value(t, camera_of(&s).distance, 1000.0)
	// set_connectors copies the caller list in.
	conns: [1]Connector
	conns[0] = Connector{
		id = 7,
		from = element_anchor(h),
		to = world_anchor({100, 0, 0}),
		kind = .Straight,
		stroke_width = 2,
		color = {1, 0, 0, 1},
	}
	must_ok(t, set_connectors(&s, conns[:]))
	conns[0].id = 42
	conns[0].stroke_width = 999
	cc, cok := connector_at(&s, 0)
	testing.expect(t, cok, "connector 0 present")
	testing.expect_value(t, cc.id, u64(7))
	testing.expect_value(t, cc.stroke_width, 2.0)
	// connector_at returns a copy.
	cc.color[0] = 0.25
	cc2, _ := connector_at(&s, 0)
	testing.expect_value(t, cc2.color[0], 1.0)
	// update switches geometry kind but preserves visibility.
	must_ok(t, set_visible(&s, h, false))
	must_ok(t, update(&s, h, billboard_plane({9, 9, 9}, 30, 30)))
	gp4, _ := get(&s, h)
	testing.expect(t, !gp4.visible, "update preserves hidden state")
	testing.expect_value(t, gp4.width, 30.0)
	testing.expect_value(t, gp4.orientation.w, 1.0)
	// Snapshot independence in the live-to-snapshot direction.
	snap, sst := snapshot(&s, context.allocator)
	must_ok(t, sst)
	defer snapshot_destroy(&snap)
	must_ok(t, update(&s, h, billboard_plane({}, 55, 55)))
	testing.expect_value(t, len(snap.planes), 1)
	testing.expect_value(t, snap.planes[0].plane.width, 30.0)
	gp5, _ := get(&s, h)
	testing.expect_value(t, gp5.width, 55.0)
}

@(test)
test_restore_rebuilds_slots_in_serial_order :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 4, 0, 4, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	ha := must_add(t, &s, billboard_plane({-300, 0, 0}, 20, 20))
	hb := must_add(t, &s, billboard_plane({-100, 0, 0}, 20, 20))
	hc := must_add(t, &s, billboard_plane({100, 0, 0}, 20, 20))
	must_ok(t, remove(&s, hb))
	hd := must_add(t, &s, billboard_plane({300, 0, 0}, 20, 20)) // reuses slot 1
	testing.expect_value(t, u64(hd), u64(4))
	hs, _, hok := slot_at(&s, 1)
	testing.expect(t, hok && hs == hd, "live scene reuses the lowest free slot")
	snap, sst := snapshot(&s, context.allocator)
	must_ok(t, sst)
	defer snapshot_destroy(&snap)
	r: Scene
	defer destroy(&r)
	must_ok(t, restore(&snap, &r, context.allocator, 4, 0, vp2000()))
	// Restored slots are rebuilt in serial order, not live slot order.
	s0, _, ok0 := slot_at(&r, 0)
	s1, _, ok1 := slot_at(&r, 1)
	s2, _, ok2 := slot_at(&r, 2)
	testing.expect(t, ok0 && s0 == ha, "restored slot 0 is serial 1")
	testing.expect(t, ok1 && s1 == hc, "restored slot 1 is serial 3")
	testing.expect(t, ok2 && s2 == hd, "restored slot 2 is serial 4")
	_, _, ok3 := slot_at(&r, 3)
	testing.expect(t, !ok3, "restored slot 3 is empty")
	he := must_add(t, &r, billboard_plane({}, 10, 10))
	testing.expect_value(t, u64(he), u64(5))
	s3, _, ok4 := slot_at(&r, 3)
	testing.expect(t, ok4 && s3 == he, "next add takes the first free restored slot")
}

@(test)
test_interaction_release_and_independent_clearing :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 3, 0, 0, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	aa := must_add(t, &s, billboard_plane({-100, 0, 0}, 20, 20))
	bb := must_add(t, &s, billboard_plane({100, 0, 0}, 20, 20))
	cc := must_add(t, &s, billboard_plane({0, 100, 0}, 20, 20))
	// Matching up releases capture but preserves focus.
	must_ok(t, down(&s, aa, 1))
	must_ok(t, up(&s, 1))
	inter := interaction_of(&s)
	testing.expect(t, inter.owner == 0 && inter.pointer == 0, "up releases capture")
	testing.expect_value(t, inter.focus, aa)
	// A second down fails Busy even for the same plane and pointer.
	must_ok(t, down(&s, aa, 1))
	testing.expect_value(t, down(&s, aa, 1), Status.Busy)
	must_ok(t, up(&s, 1))
	// Hiding the owner clears capture but leaves a different focus alone.
	must_ok(t, down(&s, aa, 5))
	must_ok(t, focus(&s, cc))
	must_ok(t, set_visible(&s, aa, false))
	inter2 := interaction_of(&s)
	testing.expect(t, inter2.owner == 0 && inter2.pointer == 0, "hide owner clears capture")
	testing.expect_value(t, inter2.focus, cc)
	must_ok(t, set_visible(&s, aa, true))
	testing.expect_value(t, interaction_of(&s).focus, cc)
	// Updating the owner's geometry does not disturb capture.
	must_ok(t, down(&s, bb, 9))
	must_ok(t, update(&s, bb, billboard_plane({5, 5, 5}, 10, 10)))
	inter3 := interaction_of(&s)
	testing.expect(t, inter3.owner == bb && inter3.pointer == 9, "update keeps capture")
	must_ok(t, up(&s, 9))
	testing.expect_value(t, interaction_of(&s).focus, bb)
	// Hidden down while idle is Hidden; blur is idempotent.
	must_ok(t, set_visible(&s, bb, false))
	testing.expect_value(t, down(&s, bb, 3), Status.Hidden)
	must_ok(t, set_visible(&s, bb, true))
	must_ok(t, blur(&s))
	must_ok(t, blur(&s))
	testing.expect_value(t, interaction_of(&s).focus, Handle(0))
	// Removing the focused (non-owner) plane clears focus only.
	must_ok(t, focus(&s, cc))
	must_ok(t, remove(&s, cc))
	testing.expect_value(t, interaction_of(&s).focus, Handle(0))
}

// Independent model for the seeded replay test: two-level storage state
// (slot serials, visibility, issuance, focus/capture, stored links)
// predicted directly from the documented contract, then compared with the
// public queries after every operation.

cov_link :: struct {
	id:        u64,
	from_h:    Handle,
	to_h:      Handle,
	from_kind: Anchor_Kind,
	to_kind:   Anchor_Kind,
}

cov_model :: struct {
	slot_serial:  [4]Handle,
	slot_visible: [4]bool,
	issued:       u64,
	focus:        Handle,
	owner:        Handle,
	pointer:      u64,
	links:        [2]cov_link,
	link_count:   int,
}

cov_model_find :: proc(m: ^cov_model, h: Handle) -> int {
	if h == 0 {
		return -1
	}
	for i in 0 ..< 4 {
		if m.slot_serial[i] == h {
			return i
		}
	}
	return -1
}

cov_model_clear_matches :: proc(m: ^cov_model, h: Handle) {
	if m.focus == h {
		m.focus = 0
	}
	if m.owner == h {
		m.owner = 0
		m.pointer = 0
	}
}

cov_model_drop_incident :: proc(m: ^cov_model, h: Handle) {
	kept := 0
	for i in 0 ..< m.link_count {
		c := m.links[i]
		incident := (c.from_kind == .Element && c.from_h == h) || (c.to_kind == .Element && c.to_h == h)
		if !incident {
			m.links[kept] = c
			kept += 1
		}
	}
	m.link_count = kept
}

cov_expect_state :: proc(t: ^testing.T, s: ^Scene, m: ^cov_model, step: int) {
	testing.expectf(t, issued_of(s) == m.issued, "step %d issued %v want %v", step, issued_of(s), m.issued)
	live_expected := 0
	for i in 0 ..< 4 {
		h, p, ok := slot_at(s, i)
		if m.slot_serial[i] == 0 {
			testing.expectf(t, !ok, "step %d slot %d should be empty", step, i)
		} else {
			live_expected += 1
			testing.expectf(t, ok && h == m.slot_serial[i], "step %d slot %d handle mismatch", step, i)
			if ok {
				testing.expectf(t, p.visible == m.slot_visible[i], "step %d slot %d visibility mismatch", step, i)
			}
		}
	}
	live, cap := counts(s)
	testing.expectf(t, live == live_expected && cap == 4, "step %d counts %v/%v want %v/4", step, live, cap, live_expected)
	inter := interaction_of(s)
	testing.expectf(t, inter.focus == m.focus && inter.owner == m.owner && inter.pointer == m.pointer, "step %d interaction (%v,%v,%v) want (%v,%v,%v)", step, inter.focus, inter.owner, inter.pointer, m.focus, m.owner, m.pointer)
	testing.expectf(t, connector_count(s) == m.link_count, "step %d link count mismatch", step)
	for i in 0 ..< m.link_count {
		c, ok := connector_at(s, i)
		testing.expectf(t, ok && c.id == m.links[i].id && c.from.handle == m.links[i].from_h && c.to.handle == m.links[i].to_h && c.from.kind == m.links[i].from_kind && c.to.kind == m.links[i].to_kind, "step %d link %d mismatch", step, i)
	}
}

cov_expect_status_step :: proc(t: ^testing.T, got, want: Status, step: int, op: int) {
	testing.expectf(t, got == want, "step %d op %d status got %v want %v", step, op, got, want)
}

@(test)
test_seeded_replay_against_model :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 4, 2, 4, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	m: cov_model
	cov_expect_state(t, &s, &m, -1)
	rng := Rng{state = 0x51ab3f9c77d21e}
	for step in 0 ..< 300 {
		op := int(rng_next(&rng) % 10)
		// Target: a slot's serial (0 when the slot is empty, the Quint
		// empty-slot case), or occasionally a never-issued serial.
		target := m.slot_serial[int(rng_next(&rng) % 4)]
		if rng_next(&rng) % 6 == 0 {
			target = Handle(m.issued + 100)
		}
		switch op {
		case 0: // add
			free_idx := -1
			for i in 0 ..< 4 {
				if m.slot_serial[i] == 0 {
					free_idx = i
					break
				}
			}
			want: Status = .Ok if free_idx >= 0 else .Full
			if want == .Ok {
				m.issued += 1
				m.slot_serial[free_idx] = Handle(m.issued)
				m.slot_visible[free_idx] = true
			}
			centre_x := f64(step % 5) * 10
			got_h, got := add(&s, billboard_plane({centre_x, 0, 0}, 20, 20))
			cov_expect_status_step(t, got, want, step, op)
			if want == .Ok {
				testing.expectf(t, got_h == Handle(m.issued), "step %d add handle mismatch", step)
			}
		case 1: // remove
			idx := cov_model_find(&m, target)
			want: Status = .Ok if idx >= 0 else .Stale
			if want == .Ok {
				m.slot_serial[idx] = 0
				m.slot_visible[idx] = false
				cov_model_clear_matches(&m, target)
				cov_model_drop_incident(&m, target)
			}
			cov_expect_status_step(t, remove(&s, target), want, step, op)
		case 2: // set_visible
			v := rng_next(&rng) % 2 == 0
			idx := cov_model_find(&m, target)
			want: Status = .Ok if idx >= 0 else .Stale
			if want == .Ok {
				if m.slot_visible[idx] && !v {
					cov_model_clear_matches(&m, target)
				}
				m.slot_visible[idx] = v
			}
			cov_expect_status_step(t, set_visible(&s, target, v), want, step, op)
		case 3: // update (geometry always valid; visibility preserved)
			want: Status = .Ok if cov_model_find(&m, target) >= 0 else .Stale
			cov_expect_status_step(t, update(&s, target, billboard_plane({7, 7, 7}, 30, 30)), want, step, op)
		case 4: // focus
			idx := cov_model_find(&m, target)
			want := Status.Stale
			if idx >= 0 {
				want = .Ok if m.slot_visible[idx] else .Hidden
			}
			if want == .Ok {
				m.focus = target
			}
			cov_expect_status_step(t, focus(&s, target), want, step, op)
		case 5: // blur
			m.focus = 0
			cov_expect_status_step(t, blur(&s), .Ok, step, op)
		case 6: // down
			p := u64(rng_next(&rng) % 3)
			idx := cov_model_find(&m, target)
			want := Status.Stale
			if idx >= 0 && !m.slot_visible[idx] {
				want = .Hidden
			} else if idx >= 0 && m.pointer != 0 {
				want = .Busy
			} else if idx >= 0 && p == 0 {
				want = .Invalid
			} else if idx >= 0 {
				want = .Ok
			}
			if want == .Ok {
				m.owner = target
				m.pointer = p
				m.focus = target
			}
			cov_expect_status_step(t, down(&s, target, p), want, step, op)
		case 7: // up
			p := u64(rng_next(&rng) % 3)
			want := Status.Wrong_Pointer
			if p == 0 {
				want = .Invalid
			} else if m.pointer != 0 && p == m.pointer {
				want = .Ok
				m.owner = 0
				m.pointer = 0
			}
			cov_expect_status_step(t, up(&s, p), want, step, op)
		case 8: // cancel
			m.owner = 0
			m.pointer = 0
			cov_expect_status_step(t, cancel(&s), .Ok, step, op)
		case: // set_connectors modes
			mode := int(rng_next(&rng) % 4)
			switch mode {
			case 0:
				m.link_count = 0
				cov_expect_status_step(t, set_connectors(&s, nil), .Ok, step, op)
			case 1:
				m.links[0] = cov_link{id = 1, from_kind = .World, to_kind = .World}
				m.link_count = 1
				cov_expect_status_step(t, set_connectors(&s, []Connector{world_conn(1, {}, {10, 0, 0})}), .Ok, step, op)
			case 2:
				ha := m.slot_serial[int(rng_next(&rng) % 4)]
				hb := m.slot_serial[int(rng_next(&rng) % 4)]
				conn := Connector{id = 2, from = element_anchor(ha), to = element_anchor(hb), kind = .Straight, stroke_width = 1, color = {1, 1, 1, 1}}
				want := Status.Ok
				if cov_model_find(&m, ha) < 0 || cov_model_find(&m, hb) < 0 {
					want = .Stale
				}
				if want == .Ok {
					m.links[0] = cov_link{id = 2, from_h = ha, to_h = hb, from_kind = .Element, to_kind = .Element}
					m.link_count = 1
				}
				cov_expect_status_step(t, set_connectors(&s, []Connector{conn}), want, step, op)
			case:
				dup := []Connector{world_conn(1, {}, {10, 0, 0}), world_conn(1, {20, 0, 0}, {30, 0, 0})}
				cov_expect_status_step(t, set_connectors(&s, dup), .Duplicate, step, op)
			}
		}
		cov_expect_state(t, &s, &m, step)
	}
	// Final frame: paint is exactly the visible live set in this scene.
	visible_expected := 0
	for i in 0 ..< 4 {
		if m.slot_serial[i] != 0 && m.slot_visible[i] {
			visible_expected += 1
		}
	}
	must_ok(t, set_connectors(&s, nil)) // keep the final frame span-free
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	testing.expect_value(t, len(fr.paint), visible_expected)
}

@(test)
test_paint_permutation_with_reuse_and_hidden :: proc(t: ^testing.T) {
	rng := Rng{state = 0xabcdef1234567}
	for trial in 0 ..< 6 {
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 12, 0, 0, persp_cam(1000), vp2000())
		handles: [10]Handle
		for i in 0 ..< 10 {
			centre := Vec3{rng_range(&rng, -600, 600), rng_range(&rng, -400, 400), rng_range(&rng, -300, 300)}
			handles[i] = must_add(t, &s, billboard_plane(centre, rng_range(&rng, 20, 160), rng_range(&rng, 20, 160)))
		}
		must_ok(t, set_visible(&s, handles[1], false)) // serial 2
		must_ok(t, set_visible(&s, handles[4], false)) // serial 5
		must_ok(t, remove(&s, handles[2])) // serial 3
		must_ok(t, remove(&s, handles[5])) // serial 6
		must_add(t, &s, billboard_plane({0, 0, 0}, 50, 50)) // serial 11, reuses a slot
		must_add(t, &s, billboard_plane({100, 0, 0}, 50, 50)) // serial 12
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		seen: [16]bool
		for h in fr.paint {
			idx := int(u64(h))
			testing.expectf(t, idx >= 1 && idx <= 12 && !seen[idx], "trial %d paint duplicate or stranger %v", trial, h)
			seen[idx] = true
		}
		// Records cover every live plane; paint is exactly the Displayed subset.
		testing.expect_value(t, len(fr.records), 10)
		for r in fr.records {
			if seen[int(u64(r.handle))] {
				testing.expectf(t, r.classification == .Displayed, "trial %d painted record %v not displayed", trial, r.handle)
			} else {
				testing.expectf(t, r.classification != .Displayed, "trial %d displayed record %v missing from paint", trial, r.handle)
			}
		}
		rec2, ok2 := record_for(fr, handles[1])
		testing.expectf(t, ok2 && rec2.classification == .Hidden, "trial %d hidden record classified", trial)
		// Hidden and removed serials never appear.
		testing.expectf(t, !seen[2] && !seen[3] && !seen[5] && !seen[6], "trial %d hidden/removed serial in paint", trial)
		destroy(&s)
		scratch_destroy(&scr)
	}
}

@(test)
test_connector_two_occluders_and_hidden_occluder :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 2, 1, 16, ortho_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	must_add(t, &s, billboard_plane({-20, 0, 0}, 20, 20)) // covers x [-30,-10]
	occ2 := must_add(t, &s, billboard_plane({20, 0, 0}, 20, 20)) // covers x [10,30]
	must_ok(t, set_connectors(&s, []Connector{world_conn(1, {-40, 0, -100}, {40, 0, -100})}))
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	testing.expectf(t, len(fr.spans) == 3, "two occluders leave exactly 3 spans, got %d", len(fr.spans))
	if len(fr.spans) == 3 {
		expect_close(t, fr.spans[0].from_world.x, -40, 1e-6, "span0 start")
		expect_close(t, fr.spans[0].to_world.x, -30, 1e-6, "span0 end")
		expect_close(t, fr.spans[1].from_world.x, -10, 1e-6, "span1 start")
		expect_close(t, fr.spans[1].to_world.x, 10, 1e-6, "span1 end")
		expect_close(t, fr.spans[2].from_world.x, 30, 1e-6, "span2 start")
		expect_close(t, fr.spans[2].to_world.x, 40, 1e-6, "span2 end")
		for sp in fr.spans {
			expect_close(t, sp.from_world.z, -100, 1e-9, "span stays on chord")
		}
	}
	// Hiding one occluder stops it occluding: its range becomes visible
	// while the other still occludes.
	must_ok(t, set_visible(&s, occ2, false))
	fr2, fst2 := frame(&s, &scr)
	must_ok(t, fst2)
	testing.expect(t, any_span_covers(fr2, Vec3{20, 0, -100}), "hidden occluder no longer occludes")
	testing.expect(t, !any_span_covers(fr2, Vec3{-20, 0, -100}), "visible occluder still occludes")
	testing.expect(t, any_span_covers(fr2, Vec3{0, 0, -100}), "gap between occluders visible")
}

@(test)
test_connector_validation_more_order_and_clipping :: proc(t: ^testing.T) {
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 4, 4, 24, ortho_cam(), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		aa := must_add(t, &s, billboard_plane({-200, 0, 0}, 40, 40))
		must_add(t, &s, billboard_plane({200, 0, 0}, 40, 40))
		base := world_conn(1, {-100, 50, 0}, {100, 50, 0})
		bads: [11]Connector
		bads[0] = base; bads[0].stroke_width = 0
		bads[1] = base; bads[1].stroke_width = -1
		bads[2] = base; bads[2].stroke_width = nan_f()
		bads[3] = base; bads[3].kind = .Cubic; bads[3].tangent0 = {nan_f(), 0, 0}
		bads[4] = base; bads[4].color[0] = nan_f()
		bads[5] = base; bads[5].color[1] = -0.1
		bads[6] = base; bads[6].color[3] = 1.0000001
		bads[7] = base
		bads[7].from.kind = transmute(Anchor_Kind)u8(99)
		bads[8] = base
		bads[8].kind = transmute(Connector_Kind)u8(99)
		bads[9] = base
		bads[9].from = world_anchor({nan_f(), 0, 0})
		bads[10] = base
		bads[10].from = Anchor{kind = .Element, handle = aa, u = nan_f(), v = 0.5}
		for bc in bads {
			testing.expect_value(t, set_connectors(&s, []Connector{bc}), Status.Invalid)
			testing.expect_value(t, connector_count(&s), 0)
		}
		// Non-adjacent duplicate IDs are still duplicates.
		dups := []Connector{world_conn(1, {}, {10, 0, 0}), world_conn(2, {20, 0, 0}, {30, 0, 0}), world_conn(1, {40, 0, 0}, {50, 0, 0})}
		testing.expect_value(t, set_connectors(&s, dups), Status.Duplicate)
		// Span order follows list order, not connector ID order.
		must_ok(t, set_connectors(&s, []Connector{
			world_conn(5, {-100, 80, 0}, {100, 80, 0}),
			world_conn(3, {-100, -80, 0}, {100, -80, 0}),
		}))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expect_value(t, len(fr.spans), 2)
		if len(fr.spans) == 2 {
			testing.expect_value(t, fr.spans[0].connector_id, u64(5))
			testing.expect_value(t, fr.spans[1].connector_id, u64(3))
		}
		// A zero-length connector emits nothing but the frame succeeds.
		must_ok(t, set_connectors(&s, []Connector{world_conn(9, {}, {})}))
		fr2, fst2 := frame(&s, &scr)
		must_ok(t, fst2)
		testing.expect_value(t, len(fr2.spans), 0)
		// Zero-tangent cubic lies on its chord with exact endpoints.
		must_ok(t, set_connectors(&s, []Connector{{
			id = 10,
			from = world_anchor({-80, 0, 0}),
			to = world_anchor({80, 0, 0}),
			kind = .Cubic,
			stroke_width = 1,
			color = {1, 1, 1, 1},
		}}))
		fr3, fst3 := frame(&s, &scr)
		must_ok(t, fst3)
		testing.expect(t, len(fr3.spans) > 0, "zero-tangent cubic emits spans")
		expect_vec3_close(t, fr3.spans[0].from_world, Vec3{-80, 0, 0}, 1e-9, "zero-tangent cubic start")
		expect_vec3_close(t, fr3.spans[len(fr3.spans) - 1].to_world, Vec3{80, 0, 0}, 1e-9, "zero-tangent cubic end")
		testing.expect(t, any_span_covers(fr3, Vec3{0, 0, 0}), "zero-tangent cubic covers chord midpoint")
		// Viewport clipping: the part beyond the left edge is cut at x=-1000.
		must_ok(t, set_connectors(&s, []Connector{world_conn(11, {-1500, 0, 0}, {0, 0, 0})}))
		fr4, fst4 := frame(&s, &scr)
		must_ok(t, fst4)
		testing.expect(t, len(fr4.spans) > 0, "viewport-clipped connector emits spans")
		expect_close(t, fr4.spans[0].from_world.x, -1000, 1e-6, "viewport clip world x")
		expect_close(t, fr4.spans[0].from_client.x, 0, 1e-6, "viewport clip client x")
		testing.expect(t, any_span_covers(fr4, Vec3{-500, 0, 0}), "inside part visible after clip")
	}
	// Far clipping in perspective: beyond-far is empty, straddling cuts at far.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 1, 1, 16, persp_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		must_ok(t, set_connectors(&s, []Connector{world_conn(1, {-40, 0, -200000}, {40, 0, -200000})}))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expect_value(t, len(fr.spans), 0)
		must_ok(t, set_connectors(&s, []Connector{world_conn(1, {0, 0, 0}, {0, 0, -200000})}))
		// A view-axis chord projects to one pixel position even after clipping.
		collapsed, st := frame(&s, &scr)
		must_ok(t, st)
		testing.expect_value(t, len(collapsed.spans), 0)
		must_ok(t, set_connectors(&s, []Connector{world_conn(1, {0, 0, 0}, {400, 0, -200000})}))
		fr2, fst2 := frame(&s, &scr)
		must_ok(t, fst2)
		if !testing.expect(t, len(fr2.spans) > 0, "far-straddling connector emits spans") {return}
		expect_close(t, fr2.spans[0].from_world.z, 0, 1e-9, "far clip keeps near endpoint")
		expect_close(t, fr2.spans[len(fr2.spans) - 1].to_world.z, -99000, 1e-6, "far clip cuts at far depth")
		for sp in fr2.spans {
			testing.expect(t, sp.from_world.z >= -99000 - 1e-6 && sp.to_world.z >= -99000 - 1e-6, "no span beyond far")
		}
	}
}

@(test)
test_connector_bias_threshold_neighbours :: proc(t: ^testing.T) {
	// Bias for this plane/chord is 1e-9 * 1000 = 1e-6 (corner depths 1000).
	// Behind by less than the bias stays visible; behind by more does not.
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 1, 1, 16, ortho_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	must_add(t, &s, billboard_plane({}, 20, 20))
	must_ok(t, set_connectors(&s, []Connector{world_conn(1, {-40, 0, -5e-7}, {40, 0, -5e-7})}))
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	testing.expect(t, any_span_covers(fr, Vec3{0, 0, -5e-7}), "within-bias behind stroke visible")
	must_ok(t, set_connectors(&s, []Connector{world_conn(1, {-40, 0, -2e-6}, {40, 0, -2e-6})}))
	fr2, fst2 := frame(&s, &scr)
	must_ok(t, fst2)
	testing.expect(t, !any_span_covers(fr2, Vec3{0, 0, -2e-6}), "beyond-bias covered middle suppressed")
	testing.expect(t, any_span_covers(fr2, Vec3{-30, 0, -2e-6}), "beyond-bias left part visible")
	testing.expect(t, any_span_covers(fr2, Vec3{30, 0, -2e-6}), "beyond-bias right part visible")
}

@(test)
test_frame_empty_and_zero_capacity :: proc(t: ^testing.T) {
	// Empty scene: a successful empty frame; pick misses.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 2, 1, 4, ortho_cam(), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expect_value(t, len(fr.records), 0)
		testing.expect_value(t, len(fr.paint), 0)
		testing.expect_value(t, len(fr.spans), 0)
		_, pst := pick(&s, &scr, Vec2{1000, 1000})
		testing.expect_value(t, pst, Status.Miss)
	}
	// Zero-capacity scene and scratch: adds are Full with no serial issued,
	// frames succeed empty.
	{
		s: Scene
		scr: Scratch
		must_ok(t, init(&s, context.allocator, 0, 0, ortho_cam(), vp2000()))
		defer destroy(&s)
		must_ok(t, scratch_init(&scr, context.allocator, 0, 0))
		defer scratch_destroy(&scr)
		_, ast := add(&s, billboard_plane({}, 20, 20))
		testing.expect_value(t, ast, Status.Full)
		testing.expect_value(t, issued_of(&s), u64(0))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expect_value(t, len(fr.paint), 0)
	}
	// Zero-capacity scratch cannot hold a displayed plane: whole frame Full.
	{
		s: Scene
		scr: Scratch
		must_ok(t, init(&s, context.allocator, 1, 0, ortho_cam(), vp2000()))
		must_ok(t, scratch_init(&scr, context.allocator, 0, 0))
		defer destroy(&s)
		defer scratch_destroy(&scr)
		must_add(t, &s, billboard_plane({}, 20, 20))
		fr, fst := frame(&s, &scr)
		testing.expect_value(t, fst, Status.Full)
		testing.expect_value(t, len(fr.records), 0)
		testing.expect_value(t, len(fr.paint), 0)
		_, pst := pick(&s, &scr, Vec2{1000, 1000})
		testing.expect_value(t, pst, Status.Full)
	}
}
@(test)
test_tilted_camera_ray_reference :: proc(t: ^testing.T) {
	// Independent basis/ray reference from design.md, hand-expanded here
	// (no package helpers): B from yaw/pitch, R = unit(up x B), U = B x R,
	// E = target + distance*B, F from height/FOV.
	cams := [2]Camera {
		{projection = .Perspective, target = {10, 20, -5}, yaw_deg = 35, pitch_deg = -20, distance = 700, fov_deg = 55, near = 10, far = 100000},
		{projection = .Orthographic, target = {-3, 7, 11}, yaw_deg = -50, pitch_deg = 25, distance = 900, fov_deg = 70, near = 10, far = 100000},
	}
	vp := Viewport{origin = {30, 40}, width = 1200, height = 900}
	clients := [3]Vec2{{30, 40}, {630, 490}, {1200, 900}}
	for cam in cams {
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 1, 0, 0, cam, vp)
		yawr := cam.yaw_deg * PI / 180
		pitchr := cam.pitch_deg * PI / 180
		bx := math.cos(pitchr) * math.sin(yawr)
		by := math.sin(pitchr)
		bz := math.cos(pitchr) * math.cos(yawr)
		rl := math.sqrt(bz * bz + bx * bx)
		rx, ry, rz := bz / rl, 0.0, -bx / rl
		ux, uy, uz := by * rz - bz * ry, bz * rx - bx * rz, bx * ry - by * rx
		ex := cam.target.x + cam.distance * bx
		ey := cam.target.y + cam.distance * by
		ez := cam.target.z + cam.distance * bz
		focal := vp.height / (2 * math.tan(cam.fov_deg * PI / 180 / 2))
		mx := vp.origin.x + vp.width / 2
		my := vp.origin.y + vp.height / 2
		for cl in clients {
			dx := cl.x - mx
			dy := cl.y - my
			qx := (dx * rx - dy * ux) / focal
			qy := (dx * ry - dy * uy) / focal
			qz := (dx * rz - dy * uz) / focal
			want_origin, want_dir: Vec3
			if cam.projection == .Orthographic {
				want_dir = {-bx, -by, -bz}
				want_origin = Vec3 {
					ex - cam.near * bx + cam.distance * qx,
					ey - cam.near * by + cam.distance * qy,
					ez - cam.near * bz + cam.distance * qz,
				}
			} else {
				want_origin = Vec3{ex, ey, ez}
				dvx, dvy, dvz := qx - bx, qy - by, qz - bz
				dl := math.sqrt(dvx * dvx + dvy * dvy + dvz * dvz)
				want_dir = Vec3{dvx / dl, dvy / dl, dvz / dl}
			}
			got, st := ray(&s, cl)
			must_ok(t, st)
			expect_vec3_close(t, got.origin, want_origin, 1e-6, "tilted ray origin")
			expect_vec3_close(t, got.dir, want_dir, 1e-9, "tilted ray direction")
			p := Vec3 {
				got.origin.x + cam.distance * got.dir.x,
				got.origin.y + cam.distance * got.dir.y,
				got.origin.z + cam.distance * got.dir.z,
			}
			back, bst := project(&s, p)
			must_ok(t, bst)
			expect_vec2_close(t, back, cl, 1e-6, "tilted ray/project inverse")
		}
		destroy(&s)
		scratch_destroy(&scr)
	}
}

@(test)
test_grazing_ray_plane_denominator_threshold :: proc(t: ^testing.T) {
	// Ortho centre ray dir is -Z. A fixed plane rotated about Y by theta
	// has normal (sin theta, 0, cos theta), so |dot(dir, N)| = cos(theta):
	// 1e-9 (above the 1e-12 reject) hits, 1e-13 (below) misses.
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 1, 0, 0, ortho_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	h := must_add(t, &s, fixed_plane({}, Quat{0, 0, 0, 1}, 100, 100))
	grazing_q := proc(theta: f64) -> Quat {
		return Quat{0, math.sin(theta / 2), 0, math.cos(theta / 2)}
	}
	must_ok(t, update(&s, h, fixed_plane({}, grazing_q(PI / 2 - 1e-9), 100, 100)))
	loc, lst := to_local(&s, h, Vec2{1000, 1000})
	must_ok(t, lst)
	expect_vec2_close(t, loc, Vec2{50, 50}, 1e-6, "grazing above threshold hits centre")
	must_ok(t, update(&s, h, fixed_plane({}, grazing_q(PI / 2 - 1e-13), 100, 100)))
	_, mst := to_local(&s, h, Vec2{1000, 1000})
	testing.expect_value(t, mst, Status.Miss)
	must_ok(t, update(&s, h, fixed_plane({}, grazing_q(PI / 2), 100, 100)))
	_, mst2 := to_local(&s, h, Vec2{1000, 1000})
	testing.expect_value(t, mst2, Status.Miss)
}

@(test)
test_viewport_resize_boundaries :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 1, 0, 0, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	must_ok(t, resize(&s, Viewport{width = 1e-6, height = 1e9}))
	testing.expect_value(t, resize(&s, Viewport{width = 9e-7, height = 10}), Status.Invalid)
	testing.expect_value(t, viewport_of(&s).width, 1e-6)
	testing.expect_value(t, resize(&s, Viewport{width = 10, height = 1000000001}), Status.Invalid)
	testing.expect_value(t, viewport_of(&s).height, 1e9)
	must_ok(t, resize(&s, Viewport{origin = {1e9, -1e9}, width = 10, height = 10}))
	testing.expect_value(t, resize(&s, Viewport{origin = {1000000001, 0}, width = 10, height = 10}), Status.Invalid)
	testing.expect_value(t, viewport_of(&s).origin.x, 1e9)
	testing.expect_value(t, resize(&s, Viewport{origin = {nan_f(), 0}, width = 10, height = 10}), Status.Invalid)
	testing.expect_value(t, viewport_of(&s).origin.x, 1e9)
}

@(test)
test_serial_exhaustion_precedence :: proc(t: ^testing.T) {
	// A snapshot at the serial high-water mark restores, but issuance is
	// Exhausted; capacity is checked before exhaustion and validation
	// before capacity. Removing planes never resets the counter.
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 2, 0, 4, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	h := must_add(t, &s, billboard_plane({}, 20, 20))
	snap, sst := snapshot(&s, context.allocator)
	must_ok(t, sst)
	defer snapshot_destroy(&snap)
	snap.issued = max(u64)
	r: Scene
	defer destroy(&r)
	must_ok(t, restore(&snap, &r, context.allocator, 2, 0, vp2000()))
	testing.expect_value(t, issued_of(&r), max(u64))
	nh, nst := add(&r, billboard_plane({}, 20, 20))
	testing.expect_value(t, nst, Status.Exhausted)
	testing.expect_value(t, u64(nh), u64(0))
	testing.expect_value(t, issued_of(&r), max(u64))
	must_ok(t, remove(&r, h))
	_, est := add(&r, billboard_plane({}, 20, 20))
	testing.expect_value(t, est, Status.Exhausted)
	// Full scene at the same counter: valid plane is Full, invalid wins.
	r1: Scene
	defer destroy(&r1)
	must_ok(t, restore(&snap, &r1, context.allocator, 1, 0, vp2000()))
	_, fst := add(&r1, billboard_plane({}, 20, 20))
	testing.expect_value(t, fst, Status.Full)
	_, ist := add(&r1, billboard_plane({}, nan_f(), 20))
	testing.expect_value(t, ist, Status.Invalid)
}

@(test)
test_restore_invalid_viewport_camera_and_capacities :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 2, 0, 4, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	h := must_add(t, &s, billboard_plane({}, 20, 20))
	snap, sst := snapshot(&s, context.allocator)
	must_ok(t, sst)
	defer snapshot_destroy(&snap)
	out: Scene
	testing.expect_value(t, restore(&snap, &out, context.allocator, 2, 0, Viewport{width = 0, height = 600}), Status.Invalid)
	testing.expect_value(t, restore(&snap, &out, context.allocator, 2, 0, Viewport{origin = {1000000001, 0}, width = 800, height = 600}), Status.Invalid)
	testing.expect_value(t, restore(&snap, &out, context.allocator, -1, 0, vp2000()), Status.Invalid)
	testing.expect_value(t, restore(&snap, &out, context.allocator, 2, -1, vp2000()), Status.Invalid)
	testing.expect_value(t, issued_of(&out), u64(0))
	snap.camera.fov_deg = 0
	testing.expect_value(t, restore(&snap, &out, context.allocator, 2, 0, vp2000()), Status.Invalid)
	snap.camera.fov_deg = 90
	must_ok(t, restore(&snap, &out, context.allocator, 2, 0, vp2000()))
	defer destroy(&out)
	_, gst := get(&out, h)
	must_ok(t, gst)
}

@(test)
test_copied_owner_handles_rejected :: proc(t: ^testing.T) {
	// Scene/Scratch are single-address owners: a shallow copy is rejected
	// by every operation, and destroying the copy frees nothing.
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 2, 0, 4, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	h := must_add(t, &s, billboard_plane({}, 20, 20))
	dup := s
	_, ast := add(&dup, billboard_plane({}, 20, 20))
	testing.expect_value(t, ast, Status.Invalid)
	_, gst := get(&dup, h)
	testing.expect_value(t, gst, Status.Invalid)
	testing.expect_value(t, issued_of(&dup), u64(0))
	destroy(&dup)
	gp, gst2 := get(&s, h)
	must_ok(t, gst2)
	testing.expect_value(t, gp.width, 20.0)
	dup_scr := scr
	_, fst := frame(&s, &dup_scr)
	testing.expect_value(t, fst, Status.Invalid)
	scratch_destroy(&dup_scr)
	fr, fst2 := frame(&s, &scr)
	must_ok(t, fst2)
	testing.expect(t, paint_eq(fr, []Handle{h}), "original scratch unaffected by copy destroy")
}

@(test)
test_update_switches_billboard_to_fixed_axes :: proc(t: ^testing.T) {
	// With yaw 90 the billboard right axis is -Z while a fixed identity
	// plane's right axis is +X: updating kind changes mapping, not identity.
	cam := ortho_cam(1000)
	cam.yaw_deg = 90
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 1, 0, 0, cam, vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	h := must_add(t, &s, billboard_plane({}, 100, 20))
	rw, rst := resolve(&s, element_anchor(h, 1, 0.5))
	must_ok(t, rst)
	expect_vec3_close(t, rw, Vec3{0, 0, -50}, 1e-6, "billboard right edge at yaw 90")
	must_ok(t, update(&s, h, fixed_plane({}, Quat{0, 0, 0, 1}, 100, 20)))
	testing.expect_value(t, issued_of(&s), u64(1))
	gp, gst := get(&s, h)
	must_ok(t, gst)
	testing.expect_value(t, gp.billboard, false)
	testing.expect_value(t, gp.width, 100.0)
	// The fixed identity plane at yaw 90 is edge-on to the view (its axes
	// span X/Y while the view runs along X): degenerate planes have no
	// mapper and do not resolve, unlike the billboard before the update.
	_, rst2 := resolve(&s, element_anchor(h, 1, 0.5))
	testing.expect_value(t, rst2, Status.Miss)
	_, cst := to_client(&s, h, Vec2{50, 10})
	testing.expect_value(t, cst, Status.Miss)
}

@(test)
test_connector_cubic_occluded_midspan :: proc(t: ^testing.T) {
	// Zero-tangent cubic lies on its chord behind a centred 20x20
	// billboard (unit ortho projection): the occluded middle of every
	// chord segment is suppressed, the ends stay visible.
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 1, 1, 64, ortho_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	must_add(t, &s, billboard_plane({}, 20, 20))
	must_ok(t, set_connectors(&s, []Connector{{
		id = 4,
		from = world_anchor({-40, 0, -100}),
		to = world_anchor({40, 0, -100}),
		kind = .Cubic,
		stroke_width = 1,
		color = {1, 1, 1, 1},
	}}))
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	testing.expect(t, len(fr.spans) > 0, "cubic outside the occluder emits spans")
	testing.expect(t, any_span_covers(fr, Vec3{-40, 0, -100}), "cubic left endpoint visible")
	testing.expect(t, any_span_covers(fr, Vec3{-11, 0, -100}), "cubic left of occluder visible")
	testing.expect(t, any_span_covers(fr, Vec3{11, 0, -100}), "cubic right of occluder visible")
	testing.expect(t, any_span_covers(fr, Vec3{40, 0, -100}), "cubic right endpoint visible")
	testing.expect(t, !any_span_covers(fr, Vec3{0, 0, -100}), "cubic middle occluded on every chord")
	for sp in fr.spans {
		testing.expect_value(t, sp.connector_id, u64(4))
		testing.expect(t, sp.from_world.x <= -10 + 1e-6 || sp.from_world.x >= 10 - 1e-6, "no span starts inside the occluder")
	}
}

@(test)
test_scratch_reuse_after_full_failure :: proc(t: ^testing.T) {
	// A Full frame/pick publishes nothing, and the same scratch succeeds
	// once the scene fits again.
	s: Scene
	scr: Scratch
	must_ok(t, init(&s, context.allocator, 3, 0, ortho_cam(), vp2000()))
	defer destroy(&s)
	must_ok(t, scratch_init(&scr, context.allocator, 1, 4))
	defer scratch_destroy(&scr)
	a := must_add(t, &s, billboard_plane({-100, 0, 0}, 40, 40))
	b := must_add(t, &s, billboard_plane({100, 0, 0}, 40, 40))
	fr, fst := frame(&s, &scr)
	testing.expect_value(t, fst, Status.Full)
	testing.expect_value(t, len(fr.records), 0)
	testing.expect_value(t, len(fr.paint), 0)
	_, pst := pick(&s, &scr, Vec2{900, 1000})
	testing.expect_value(t, pst, Status.Full)
	// Records cover every live plane (hidden included), so hiding does not
	// shrink the fit; removing the plane does.
	must_ok(t, set_visible(&s, b, false))
	_, hfst := frame(&s, &scr)
	testing.expect_value(t, hfst, Status.Full)
	must_ok(t, remove(&s, b))
	fr2, fst2 := frame(&s, &scr)
	must_ok(t, fst2)
	testing.expect(t, paint_eq(fr2, []Handle{a}), "same scratch frames after Full")
	pk, pkst := pick(&s, &scr, Vec2{900, 1000})
	must_ok(t, pkst)
	testing.expect_value(t, pk.handle, a)
	c := must_add(t, &s, billboard_plane({100, 0, 0}, 40, 40))
	_, fst3 := frame(&s, &scr)
	testing.expect_value(t, fst3, Status.Full)
	must_ok(t, remove(&s, c))
	fr3, fst3b := frame(&s, &scr)
	must_ok(t, fst3b)
	testing.expect(t, paint_eq(fr3, []Handle{a}), "scratch reused again after second Full-sized scene")
}

cov_quat_mul :: proc(a, b: Quat) -> Quat {
	// Hamilton product a*b (applies b first, then a).
	return Quat {
		a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
		a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
		a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
		a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
	}
}

cov_quat_axis_angle :: proc(axis: Vec3, ang: f64) -> Quat {
	half := ang / 2
	sn := math.sin(half)
	return Quat{axis.x * sn, axis.y * sn, axis.z * sn, math.cos(half)}
}

@(test)
test_true_3d_geometric_cycle :: proc(t: ^testing.T) {
	// Three tilted strips whose pairwise overlap-centroid depths form the
	// cycle A->C->B->A through the public frame/pick (ortho, eye z=1000,
	// depth = 1000-z; larger depth paints first, edge larger->smaller):
	//   A horizontal strip, z_A = x/2.          Overlap with B near (80,0):
	//   B vertical strip,   z_B = -y/2.         depths A=960 < B=1000: B->A.
	//   C diagonal strip along (2,-1), z_C=0    Overlap with A near (-80,0):
	//   on its centreline.                      depths A=1040 > C=1000: A->C.
	//                                           Overlap with B near (80,-80):
	//                                           depths C=1000 > B=960: C->B.
	// All centre depths are 1000, so priority is serial [A,B,C]; the cycle
	// fallback paints A, then C (B still blocked by C), then B: [A,C,B].
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 3, 0, 0, ortho_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	ang_y := -math.atan2(f64(1), f64(2))
	qa := cov_quat_axis_angle(Vec3{0, 1, 0}, ang_y)
	ha := must_add(t, &s, fixed_plane({0, 0, 0}, qa, 240, 20))
	qb := cov_quat_axis_angle(Vec3{1, 0, 0}, ang_y)
	hb := must_add(t, &s, fixed_plane({80, 0, 0}, qb, 20, 240))
	// C: tilt 45 degrees about X, then in-plane yaw by -atan2(1,2), so its
	// long axis is (2,-1,0)/sqrt(5) and depths vary across the strip.
	qc := cov_quat_mul(
		cov_quat_axis_angle(Vec3{0, 0, 1}, -math.atan2(f64(1), f64(2))),
		cov_quat_axis_angle(Vec3{1, 0, 0}, PI / 4),
	)
	a_ref := ref_quat_rotate(qc, {1, 0, 0})
	expect_vec3_close(t, a_ref, Vec3{2 / math.sqrt(f64(5)), -1 / math.sqrt(f64(5)), 0}, 1e-12, "cycle strip C long axis")
	c_ref := ref_quat_rotate(qc, {0, 1, 0})
	expect_vec3_close(t, c_ref, Vec3{1 / math.sqrt(f64(10)), 2 / math.sqrt(f64(10)), 1 / math.sqrt(f64(2))}, 1e-12, "cycle strip C short axis")
	hc := must_add(t, &s, fixed_plane({0, -40, 0}, qc, 240, 40))

	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	testing.expectf(t, paint_eq(fr, []Handle{ha, hc, hb}), "3D cycle paint must be [A C B], got %v", fr.paint)
	for r in fr.records {
		testing.expect(t, r.classification == .Displayed, "cycle planes all display")
	}
	// Deterministic across repeated frames.
	fr2, fst2 := frame(&s, &scr)
	must_ok(t, fst2)
	testing.expect(t, paint_eq(fr2, []Handle{ha, hc, hb}), "3D cycle paint is deterministic")
	// Pick agrees with the paint stack (reverse scan) at each pairwise
	// overlap: A/B overlap picks B (last painted eligible), A/C picks C,
	// B/C picks B.
	pk_ab, pst_ab := pick(&s, &scr, Vec2{1080, 1000})
	must_ok(t, pst_ab)
	testing.expect_value(t, pk_ab.handle, hb)
	pk_ac, pst_ac := pick(&s, &scr, Vec2{920, 1000})
	must_ok(t, pst_ac)
	testing.expect_value(t, pk_ac.handle, hc)
	pk_bc, pst_bc := pick(&s, &scr, Vec2{1080, 1080})
	must_ok(t, pst_bc)
	testing.expect_value(t, pk_bc.handle, hb)
}

@(test)
test_records_serial_order_and_values_after_reuse :: proc(t: ^testing.T) {
	// frame().records are in ascending serial order even when slot reuse
	// makes slot order differ, and each record carries independently
	// computed corners/depths/raster for its plane.
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 4, 0, 0, ortho_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	ha := must_add(t, &s, billboard_plane({-300, 0, 0}, 20, 20)) // serial 1, slot 0
	hb := must_add(t, &s, billboard_plane({-100, 0, 0}, 20, 20)) // serial 2, slot 1
	hc := must_add(t, &s, billboard_plane({100, 0, 0}, 20, 20)) // serial 3, slot 2
	must_ok(t, remove(&s, hb))
	hd := must_add(t, &s, billboard_plane({100, 50, -20}, 40, 20)) // serial 4, reuses slot 1
	hs, _, hok := slot_at(&s, 1)
	testing.expect(t, hok && hs == hd, "serial 4 reuses slot 1")
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	testing.expect_value(t, len(fr.records), 3)
	// Serial order [1,3,4], not slot order [1,4,3].
	testing.expect_value(t, fr.records[0].handle, ha)
	testing.expect_value(t, fr.records[1].handle, hc)
	testing.expect_value(t, fr.records[2].handle, hd)
	// Independent record values for hd: ortho F=1000 over distance 1000,
	// corner locals (0,0),(40,0),(40,20),(0,20) map around centre
	// (100,50,-20) with A=+X, C=+Y, so world corners are (80,60),(120,60),
	// (120,40),(80,40) at depth 1020 and client x=1000+wx, y=1000-wy.
	rec, ok := record_for(fr, hd)
	testing.expect(t, ok, "serial 4 record present")
	testing.expect_value(t, rec.classification, Plane_Classification.Displayed)
	testing.expect_value(t, rec.plane.width, 40.0)
	expect_vec3_close(t, rec.corners_world[0], Vec3{80, 60, -20}, 1e-9, "corner 0 world")
	expect_vec3_close(t, rec.corners_world[2], Vec3{120, 40, -20}, 1e-9, "corner 2 world")
	expect_vec2_close(t, rec.corners_client[0], Vec2{1080, 940}, 1e-6, "corner 0 client")
	expect_vec2_close(t, rec.corners_client[2], Vec2{1120, 960}, 1e-6, "corner 2 client")
	for d in rec.depths {
		expect_close(t, d, 1020, 1e-9, "corner depth")
	}
	expect_close(t, rec.centre_depth, 1020, 1e-9, "centre depth")
	expect_close(t, rec.raster_scale, 1, 1e-12, "ortho raster ratio 1000/1000")
}

@(test)
test_overlap_tie_threshold_tight_neighbours :: proc(t: ^testing.T) {
	// Witness geometry with the overlap sample depth difference moved to
	// just inside (9e-7) and just outside (1.2e-6) of the tie threshold
	// 1e-9 * 960 = 9.6e-7. A threshold wrong by a factor of two either way
	// flips one of these outcomes.
	cases := [2]struct {
		delta: f64,
		inside: bool,
	} {
		{9e-7, true},
		{1.2e-6, false},
	}
	for cs in cases {
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 2, 0, 0, ortho_cam(1000), vp2000())
		h3 := must_add(t, &s, fixed_plane({80, 0, 40 - cs.delta}, Quat{0, 0, 0, 1}, 20, 20))
		ang := -math.atan2(f64(1), f64(2))
		q12 := Quat{0, math.sin(ang / 2), 0, math.cos(ang / 2)}
		h12 := must_add(t, &s, fixed_plane({0, 0, 0}, q12, 100 * math.sqrt(f64(5)), 20))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		pk, pst := pick(&s, &scr, Vec2{1080, 1000})
		must_ok(t, pst)
		if cs.inside {
			testing.expectf(t, paint_eq(fr, []Handle{h12, h3}), "delta %v inside threshold keeps priority paint, got %v", cs.delta, fr.paint)
			testing.expect_value(t, pk.handle, h3)
		} else {
			testing.expectf(t, paint_eq(fr, []Handle{h3, h12}), "delta %v outside threshold emits edge paint, got %v", cs.delta, fr.paint)
			testing.expect_value(t, pk.handle, h12)
		}
		destroy(&s)
		scratch_destroy(&scr)
	}
}

@(test)
test_pan_zoom_derived_bounds_and_clamps :: proc(t: ^testing.T) {
	// Zoom clamps the derived distance at the 1e-6 floor (not just the
	// 1e9 ceiling), and pan rejects a derived target past the coordinate
	// bound atomically while a just-inside pan succeeds.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 1, 0, 0, persp_cam(2), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		must_ok(t, zoom(&s, 1e-6))
		expect_close(t, camera_of(&s).distance, 2e-6, 1e-15, "zoom tiny factor unclamped")
		must_ok(t, zoom(&s, 1e-6)) // derived 2e-12 clamps to the floor
		testing.expect_value(t, camera_of(&s).distance, 1e-6)
	}
	{
		s: Scene
		scr: Scratch
		// Ortho distance 1e9, F ~= 1000: pan k = distance/F ~= 1e6, so a
		// 999-pixel pan moves the target ~9.99e8 (inside the bound) and a
		// further 2 pixels would pass 1e9 (rejected, target preserved).
		init_scene(t, &s, &scr, 1, 0, 0, ortho_cam(1e9), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		must_ok(t, pan(&s, 999, 0))
		expect_close(t, camera_of(&s).target.x, -9.99e8, 1.0, "pan just inside bound")
		before := camera_of(&s).target
		testing.expect_value(t, pan(&s, 2, 0), Status.Invalid)
		testing.expect_value(t, camera_of(&s).target.x, before.x)
		testing.expect_value(t, camera_of(&s).target.y, before.y)
		testing.expect_value(t, pan(&s, 0, 2000), Status.Invalid)
		testing.expect_value(t, camera_of(&s).target.y, 0.0)
	}
}

@(test)
test_ray_outside_viewport_is_valid :: proc(t: ^testing.T) {
	// Rays are valid outside the half-open viewport; only pick requires
	// the viewport. Literal origins/directions for both projections.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 1, 0, 0, ortho_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		r, st := ray(&s, Vec2{-500, 3000})
		must_ok(t, st)
		expect_vec3_close(t, r.origin, Vec3{-1500, -2000, 990}, 1e-6, "outside ortho ray origin")
		expect_vec3_close(t, r.dir, Vec3{0, 0, -1}, 1e-12, "outside ortho ray dir")
	}
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 1, 0, 0, persp_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		must_add(t, &s, billboard_plane({}, 5000, 5000))
		inv_sqrt5 := 1 / math.sqrt(f64(5))
		r, st := ray(&s, Vec2{3000, 1000})
		must_ok(t, st)
		expect_vec3_close(t, r.origin, Vec3{0, 0, 1000}, 1e-9, "outside persp ray origin")
		expect_vec3_close(t, r.dir, Vec3{2 * inv_sqrt5, 0, -inv_sqrt5}, 1e-9, "outside persp ray dir")
		_, pst := pick(&s, &scr, Vec2{3000, 1000})
		testing.expect_value(t, pst, Status.Miss)
	}
}

@(test)
test_restore_tampered_geometry_dead_link_and_destroyed :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 2, 1, 4, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	a := must_add(t, &s, billboard_plane({-100, 0, 0}, 20, 20))
	b := must_add(t, &s, billboard_plane({100, 0, 0}, 20, 20))
	must_ok(t, set_connectors(&s, []Connector{{
		id = 1,
		from = element_anchor(a),
		to = element_anchor(b),
		kind = .Straight,
		stroke_width = 1,
		color = {1, 1, 1, 1},
	}}))
	snap, sst := snapshot(&s, context.allocator)
	must_ok(t, sst)
	defer snapshot_destroy(&snap)
	out: Scene
	defer destroy(&out)
	// Tamper: connector endpoint serial absent from the snapshot planes.
	snap.connectors[0].to.handle = Handle(999)
	testing.expect_value(t, restore(&snap, &out, context.allocator, 2, 1, vp2000()), Status.Stale)
	testing.expect_value(t, issued_of(&out), u64(0))
	// Tamper: non-finite plane geometry.
	snap.connectors[0].to.handle = b
	snap.planes[0].plane.width = nan_f()
	testing.expect_value(t, restore(&snap, &out, context.allocator, 2, 1, vp2000()), Status.Invalid)
	testing.expect_value(t, issued_of(&out), u64(0))
	// Untouched snapshot restores at exact-fit capacities, endpoints intact.
	snap.planes[0].plane.width = 20
	must_ok(t, restore(&snap, &out, context.allocator, 2, 1, vp2000()))
	cc, cok := connector_at(&out, 0)
	testing.expect(t, cok && cc.from.handle == a && cc.to.handle == b, "restored connector endpoints")
	testing.expect_value(t, issued_of(&out), u64(2))
	// A zero snapshot and a destroyed snapshot are both rejected.
	zero_snap: Snapshot
	out2: Scene
	defer destroy(&out2)
	testing.expect_value(t, restore(&zero_snap, &out2, context.allocator, 2, 1, vp2000()), Status.Invalid)
	snap2, sst2 := snapshot(&s, context.allocator)
	must_ok(t, sst2)
	snapshot_destroy(&snap2)
	testing.expect_value(t, restore(&snap2, &out2, context.allocator, 2, 1, vp2000()), Status.Invalid)
	testing.expect_value(t, issued_of(&out2), u64(0))
}

@(test)
test_fault_full_lifecycle_no_leak :: proc(t: ^testing.T) {
	// One tracking allocator owns every block across init, scratch,
	// snapshot, restore and frame; destroying everything (twice, plus
	// zero owners) frees each block exactly once and leaks nothing.
	f: Fault
	a := fault_make(&f)
	s: Scene
	scr: Scratch
	must_ok(t, init(&s, a, 3, 2, ortho_cam(), vp2000()))
	must_ok(t, scratch_init(&scr, a, 3, 16))
	x := must_add(t, &s, billboard_plane({-100, 0, 0}, 40, 40))
	y := must_add(t, &s, billboard_plane({100, 0, 0}, 40, 40))
	must_ok(t, set_connectors(&s, []Connector{{
		id = 1,
		from = element_anchor(x),
		to = element_anchor(y),
		kind = .Straight,
		stroke_width = 1,
		color = {1, 1, 1, 1},
	}}))
	snap, sst := snapshot(&s, a)
	must_ok(t, sst)
	r: Scene
	must_ok(t, restore(&snap, &r, a, 3, 2, vp2000()))
	fr, fst := frame(&r, &scr)
	must_ok(t, fst)
	testing.expect_value(t, len(fr.paint), 2)
	destroy(&r)
	snapshot_destroy(&snap)
	scratch_destroy(&scr)
	destroy(&s)
	testing.expect(t, f.allocs > 0, "lifecycle allocated through the fault allocator")
	testing.expect_value(t, f.live, 0)
	testing.expect_value(t, f.allocs, f.frees)
	// Idempotent destroys and zero owners free nothing further.
	frees_before := f.frees
	destroy(&r)
	destroy(&s)
	snapshot_destroy(&snap)
	scratch_destroy(&scr)
	zero_s: Scene
	zero_scr: Scratch
	destroy(&zero_s)
	scratch_destroy(&zero_scr)
	testing.expect_value(t, f.frees, frees_before)
	testing.expect_value(t, f.live, 0)
	// The zeroed scene owner is reusable through the same allocator.
	must_ok(t, init(&s, a, 1, 0, default_camera(), vp2000()))
	destroy(&s)
	testing.expect_value(t, f.live, 0)
	testing.expect_value(t, f.allocs, f.frees)
}

@(test)
test_connector_perspective_world_fraction_endpoints :: proc(t: ^testing.T) {
	// Perspective occlusion with varying chord depth: the visible span
	// ends where the chord crosses the occluder's screen edges (client
	// x=990 and 1010 for the 20-wide billboard at depth 1000, F=1000).
	// Screen fractions convert back to world fractions by
	// t = s*D0 / ((1-s)*D1 + s*D0) with D0=1100, D1=1300; treating the
	// screen fraction as the world fraction would put the left end near
	// x=-8.6 instead of the correct x~-11.7.
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 1, 1, 16, persp_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	must_add(t, &s, billboard_plane({}, 20, 20))
	must_ok(t, set_connectors(&s, []Connector{world_conn(1, {-40, 0, -100}, {40, 0, -300})}))
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	testing.expectf(t, len(fr.spans) == 2, "varying-depth chord has exactly 2 spans, got %d", len(fr.spans))
	if len(fr.spans) != 2 {
		return
	}
	d0, d1 := 1100.0, 1300.0
	scr0 := 1000 + 1000 * (-40) / d0
	scr1 := 1000 + 1000 * 40 / d1
	want_at := proc(edge: f64, s0, s1, da, db: f64) -> (f64, f64) {
		s := (edge - s0) / (s1 - s0)
		tt := s * da / ((1 - s) * db + s * da)
		return tt, s
	}
	tl, _ := want_at(990, scr0, scr1, d0, d1)
	tr, _ := want_at(1010, scr0, scr1, d0, d1)
	expect_vec3_close(t, fr.spans[0].from_world, Vec3{-40, 0, -100}, 1e-9, "left span start")
	expect_close(t, fr.spans[0].to_world.x, -40 + 80 * tl, 1e-4, "left span end x (world fraction)")
	expect_close(t, fr.spans[0].to_world.z, -100 - 200 * tl, 1e-4, "left span end z (world fraction)")
	expect_close(t, fr.spans[0].to_client.x, 990, 1e-4, "left span end at screen edge")
	expect_close(t, fr.spans[1].from_world.x, -40 + 80 * tr, 1e-4, "right span start x (world fraction)")
	expect_close(t, fr.spans[1].from_world.z, -100 - 200 * tr, 1e-4, "right span start z (world fraction)")
	expect_close(t, fr.spans[1].from_client.x, 1010, 1e-4, "right span start at screen edge")
	expect_vec3_close(t, fr.spans[1].to_world, Vec3{40, 0, -300}, 1e-9, "right span end")
	testing.expect(t, !any_span_covers(fr, Vec3{0, 0, -200}), "covered varying-depth middle suppressed")
}

@(test)
test_default_camera_and_init_rejection_atomicity :: proc(t: ^testing.T) {
	// Design defaults: perspective, origin target, distance 1200, zero
	// angles, FOV 45, near 10, far 100000.
	dc := default_camera()
	testing.expect(t, dc.projection == .Perspective, "default camera is perspective")
	expect_vec3_close(t, dc.target, Vec3{}, 0, "default target is the origin")
	testing.expect_value(t, dc.yaw_deg, 0.0)
	testing.expect_value(t, dc.pitch_deg, 0.0)
	testing.expect_value(t, dc.distance, 1200.0)
	testing.expect_value(t, dc.fov_deg, 45.0)
	testing.expect_value(t, dc.near, 10.0)
	testing.expect_value(t, dc.far, 100000.0)
	// init rejects a bad camera, a bad viewport and negative capacities
	// before any allocation, and the owner stays reusable.
	{
		f: Fault
		fa := fault_make(&f)
		s: Scene
		bad := default_camera()
		bad.fov_deg = 0
		testing.expect_value(t, init(&s, fa, 2, 1, bad, vp2000()), Status.Invalid)
		testing.expect_value(t, init(&s, fa, 2, 1, default_camera(), Viewport{width = 0, height = 600}), Status.Invalid)
		testing.expect_value(t, init(&s, fa, 2, -1, default_camera(), vp2000()), Status.Invalid)
		testing.expect_value(t, scratch_init(nil, fa, 1, 1), Status.Invalid)
		testing.expect_value(t, f.calls, 0)
		must_ok(t, init(&s, fa, 2, 1, default_camera(), vp2000()))
		testing.expect(t, f.allocs > 0, "valid init allocates through the fault allocator")
		destroy(&s)
		testing.expect_value(t, f.live, 0)
	}
	// scratch_init on a live scratch is Invalid and leaves it usable;
	// after destroy the same scratch owner reinitialises.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 2, 0, 0, ortho_cam(), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		h := must_add(t, &s, billboard_plane({}, 20, 20))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expect(t, paint_eq(fr, []Handle{h}), "scratch frames before double init")
		testing.expect_value(t, scratch_init(&scr, context.allocator, 2, 0), Status.Invalid)
		fr2, fst2 := frame(&s, &scr)
		must_ok(t, fst2)
		testing.expect(t, paint_eq(fr2, []Handle{h}), "scratch still usable after rejected double init")
		scratch_destroy(&scr)
		must_ok(t, scratch_init(&scr, context.allocator, 2, 0))
		fr3, fst3 := frame(&s, &scr)
		must_ok(t, fst3)
		testing.expect(t, paint_eq(fr3, []Handle{h}), "scratch reusable after destroy and reinit")
	}
}

@(test)
test_nil_and_zero_owner_query_rejection :: proc(t: ^testing.T) {
	// Every status-returning operation on a never-initialised Scene is
	// Invalid (never Stale/Miss/Ok), every by-value query returns zero,
	// and the owner remains initialisable afterwards.
	zero: Scene
	h := Handle(7)
	plane := billboard_plane({}, 20, 20)
	_, ast := add(&zero, plane)
	testing.expect_value(t, ast, Status.Invalid)
	_, gst := get(&zero, h)
	testing.expect_value(t, gst, Status.Invalid)
	testing.expect_value(t, update(&zero, h, plane), Status.Invalid)
	testing.expect_value(t, set_visible(&zero, h, true), Status.Invalid)
	testing.expect_value(t, remove(&zero, h), Status.Invalid)
	_, pst := project(&zero, {})
	testing.expect_value(t, pst, Status.Invalid)
	_, rst := ray(&zero, Vec2{1000, 1000})
	testing.expect_value(t, rst, Status.Invalid)
	_, cst := to_client(&zero, h, Vec2{10, 10})
	testing.expect_value(t, cst, Status.Invalid)
	_, lst := to_local(&zero, h, Vec2{1000, 1000})
	testing.expect_value(t, lst, Status.Invalid)
	_, rst2 := resolve(&zero, world_anchor({}))
	testing.expect_value(t, rst2, Status.Invalid)
	testing.expect_value(t, set_camera(&zero, persp_cam(1000)), Status.Invalid)
	testing.expect_value(t, orbit(&zero, 1, 1), Status.Invalid)
	testing.expect_value(t, pan(&zero, 1, 1), Status.Invalid)
	testing.expect_value(t, zoom(&zero, 2), Status.Invalid)
	testing.expect_value(t, resize(&zero, vp2000()), Status.Invalid)
	testing.expect_value(t, set_connectors(&zero, nil), Status.Invalid)
	testing.expect_value(t, focus(&zero, h), Status.Invalid)
	testing.expect_value(t, blur(&zero), Status.Invalid)
	testing.expect_value(t, down(&zero, h, 1), Status.Invalid)
	testing.expect_value(t, up(&zero, 1), Status.Invalid)
	testing.expect_value(t, cancel(&zero), Status.Invalid)
	_, sst := snapshot(&zero, context.allocator)
	testing.expect_value(t, sst, Status.Invalid)
	testing.expect_value(t, issued_of(&zero), u64(0))
	live_z, cap_z := counts(&zero)
	testing.expect_value(t, live_z, 0)
	testing.expect_value(t, cap_z, 0)
	testing.expect_value(t, camera_of(&zero).distance, 0.0)
	testing.expect_value(t, viewport_of(&zero).width, 0.0)
	_, _, sok := slot_at(&zero, 0)
	testing.expect(t, !sok, "zero scene has no slot 0")
	testing.expect_value(t, connector_count(&zero), 0)
	_, cok := connector_at(&zero, 0)
	testing.expect(t, !cok, "zero scene has no connector 0")
	zi := interaction_of(&zero)
	testing.expect(t, zi.focus == 0 && zi.owner == 0 && zi.pointer == 0, "zero scene interaction is empty")
	// Nil owners are rejected the same way by queries and frame paths.
	_, nst1 := project(nil, {})
	testing.expect_value(t, nst1, Status.Invalid)
	_, nst2 := ray(nil, Vec2{1000, 1000})
	testing.expect_value(t, nst2, Status.Invalid)
	_, nst3 := get(nil, h)
	testing.expect_value(t, nst3, Status.Invalid)
	nh, nst4 := add(nil, plane)
	testing.expect_value(t, nst4, Status.Invalid)
	testing.expect_value(t, u64(nh), u64(0))
	_, nst5 := snapshot(nil, context.allocator)
	testing.expect_value(t, nst5, Status.Invalid)
	// A valid scene with nil/zero scratch: frame and pick are Invalid.
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 1, 0, 0, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	must_add(t, &s, plane)
	_, nst6 := frame(nil, &scr)
	testing.expect_value(t, nst6, Status.Invalid)
	_, nst7 := frame(&s, nil)
	testing.expect_value(t, nst7, Status.Invalid)
	_, nst8 := pick(nil, &scr, Vec2{1000, 1000})
	testing.expect_value(t, nst8, Status.Invalid)
	_, nst9 := pick(&s, nil, Vec2{1000, 1000})
	testing.expect_value(t, nst9, Status.Invalid)
	zero_scr: Scratch
	_, nst10 := frame(&s, &zero_scr)
	testing.expect_value(t, nst10, Status.Invalid)
	_, nst11 := pick(&s, &zero_scr, Vec2{1000, 1000})
	testing.expect_value(t, nst11, Status.Invalid)
	// The swept zero owner was not half-published by any rejected call.
	must_ok(t, init(&zero, context.allocator, 1, 0, ortho_cam(), vp2000()))
	destroy(&zero)
}

@(test)
test_interaction_precedence_mirrors :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 3, 0, 0, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	aa := must_add(t, &s, billboard_plane({-100, 0, 0}, 20, 20))
	bb := must_add(t, &s, billboard_plane({100, 0, 0}, 20, 20))
	// Busy beats a zero pointer on a visible live plane: down precedence
	// is Stale, then Hidden, then Busy, then zero-pointer Invalid.
	must_ok(t, down(&s, aa, 5))
	testing.expect_value(t, down(&s, bb, 0), Status.Busy)
	testing.expect_value(t, interaction_of(&s).pointer, u64(5))
	testing.expect_value(t, interaction_of(&s).owner, aa)
	// Hidden beats both Busy and the zero pointer.
	must_ok(t, set_visible(&s, bb, false))
	testing.expect_value(t, down(&s, bb, 0), Status.Hidden)
	must_ok(t, set_visible(&s, bb, true))
	// Cancel releases capture but preserves focus.
	testing.expect_value(t, interaction_of(&s).focus, aa)
	must_ok(t, cancel(&s))
	inter := interaction_of(&s)
	testing.expect(t, inter.owner == 0 && inter.pointer == 0 && inter.focus == aa, "cancel releases capture, keeps focus")
	// While idle, a zero up is Invalid and a nonzero up is Wrong_Pointer.
	testing.expect_value(t, up(&s, 0), Status.Invalid)
	testing.expect_value(t, up(&s, 5), Status.Wrong_Pointer)
	// Mirror of hide-owner: hiding the focused non-owner clears focus
	// only and leaves capture untouched; showing restores neither.
	must_ok(t, down(&s, aa, 7))
	must_ok(t, focus(&s, bb))
	must_ok(t, set_visible(&s, bb, false))
	inter2 := interaction_of(&s)
	testing.expect(t, inter2.focus == 0 && inter2.owner == aa && inter2.pointer == 7, "hide focused plane clears focus only")
	must_ok(t, set_visible(&s, bb, true))
	testing.expect_value(t, interaction_of(&s).focus, Handle(0))
	must_ok(t, up(&s, 7))
}

@(test)
test_perspective_raster_uses_min_corner_depth :: proc(t: ^testing.T) {
	// Perspective raster is F*scale/minimum corner depth, not centre
	// depth. A plane tilted 45 degrees about X (height 400) centred at
	// the origin has centre depth 1000 (ratio 1, raster 1 by centre)
	// but nearest corners at depth 1000 - 200*sin(45) ~= 858.6, whose
	// ratio ~= 1.165 rounds half-up to the quarter octave 2^(1/4).
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 1, 0, 0, persp_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	half := 22.5 * PI / 180
	h := must_add(t, &s, fixed_plane({}, Quat{math.sin(half), 0, 0, math.cos(half)}, 20, 400))
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	rec, ok := record_for(fr, h)
	testing.expect(t, ok && rec.classification == .Displayed, "tilted raster plane displays")
	expect_close(t, rec.centre_depth, 1000, 1e-9, "centre depth is the camera distance")
	min_depth := max(f64)
	for d in rec.depths {
		min_depth = min(min_depth, d)
	}
	expect_close(t, min_depth, 1000 - 200 * math.sqrt(f64(2)) / 2, 1e-6, "nearest corner depth")
	expect_close(t, rec.raster_scale, math.pow(2, 0.25), 1e-12, "raster uses minimum corner depth")
}

@(test)
test_pitch_clamp_boundary_projection_reference :: proc(t: ^testing.T) {
	// Pitch input past the clamp (500) is stored at exactly 89 and yaw
	// 180 is stored at exactly 180; projection at that near-singular
	// boundary still matches the independent reference at points near
	// the target.
	cam := persp_cam(800)
	cam.target = {10, 20, -5}
	cam.yaw_deg = 180
	cam.pitch_deg = 500
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 1, 0, 0, cam, vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	stored := camera_of(&s)
	testing.expect_value(t, stored.pitch_deg, 89.0)
	testing.expect_value(t, stored.yaw_deg, 180.0)
	points := [4]Vec3{{10, 20, -5}, {20, 20, -5}, {10, 5, 15}, {-20, 45, -45}}
	for p in points {
		want := ref_project(stored, vp2000(), p)
		got, st := project(&s, p)
		must_ok(t, st)
		expect_vec2_close(t, got, want, 1e-6, "pitch-boundary independent projection")
	}
}

@(test)
test_restore_reordered_snapshot_planes :: proc(t: ^testing.T) {
	// Restore rebuilds slots in serial order even when the snapshot
	// plane list itself is reordered (tampered order is not a
	// validation failure: serials are still unique and present).
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 4, 0, 4, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	aa := must_add(t, &s, billboard_plane({-300, 0, 0}, 20, 20))
	bb := must_add(t, &s, billboard_plane({-100, 0, 0}, 20, 20))
	cc := must_add(t, &s, billboard_plane({100, 0, 0}, 20, 20))
	snap, sst := snapshot(&s, context.allocator)
	must_ok(t, sst)
	defer snapshot_destroy(&snap)
	testing.expect_value(t, len(snap.planes), 3)
	tmp := snap.planes[0]
	snap.planes[0] = snap.planes[2]
	snap.planes[2] = tmp
	testing.expect_value(t, snap.planes[0].serial, u64(3))
	r: Scene
	defer destroy(&r)
	must_ok(t, restore(&snap, &r, context.allocator, 4, 0, vp2000()))
	s0, _, ok0 := slot_at(&r, 0)
	s1, _, ok1 := slot_at(&r, 1)
	s2, _, ok2 := slot_at(&r, 2)
	testing.expect(t, ok0 && s0 == aa, "reordered restore slot 0 is serial 1")
	testing.expect(t, ok1 && s1 == bb, "reordered restore slot 1 is serial 2")
	testing.expect(t, ok2 && s2 == cc, "reordered restore slot 2 is serial 3")
	scr_r: Scratch
	must_ok(t, scratch_init(&scr_r, context.allocator, 4, 0))
	defer scratch_destroy(&scr_r)
	fr, fst := frame(&r, &scr_r)
	must_ok(t, fst)
	testing.expect(t, paint_eq(fr, []Handle{aa, bb, cc}), "reordered restore paints in serial tie order")
}

@(test)
test_resolve_and_connector_validation_boundaries :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 3, 2, 4, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	h := must_add(t, &s, billboard_plane({}, 20, 20))
	// resolve: out-of-bound world coordinates and fractions are Invalid;
	// a bounded fraction whose derived world position passes the bound
	// is Miss (distinguishing invalid input from a derived overflow).
	_, rst1 := resolve(&s, world_anchor({1000000001, 0, 0}))
	testing.expect_value(t, rst1, Status.Invalid)
	_, rst2 := resolve(&s, world_anchor({0, 0, -1000000001}))
	testing.expect_value(t, rst2, Status.Invalid)
	_, rst3 := resolve(&s, Anchor{kind = .Element, handle = h, u = 1000000001, v = 0.5})
	testing.expect_value(t, rst3, Status.Invalid)
	_, rst4 := resolve(&s, element_anchor(h, 0.5, nan_f()))
	testing.expect_value(t, rst4, Status.Invalid)
	bad_kind := world_anchor({})
	bad_kind.kind = transmute(Anchor_Kind)u8(99)
	_, rst5 := resolve(&s, bad_kind)
	testing.expect_value(t, rst5, Status.Invalid)
	_, rst6 := resolve(&s, element_anchor(h, 1e9, 0.5))
	testing.expect_value(t, rst6, Status.Miss)
	// Connector shape neighbours: tangents and stroke width are bounded
	// by 1e9 (inclusive); just past the bound preserves the old list.
	base := world_conn(1, {}, {10, 0, 0})
	bc := base
	bc.tangent0 = {1000000001, 0, 0}
	testing.expect_value(t, set_connectors(&s, []Connector{bc}), Status.Invalid)
	bc = base
	bc.tangent1 = {0, -1000000001, 0}
	testing.expect_value(t, set_connectors(&s, []Connector{bc}), Status.Invalid)
	bc = base
	bc.stroke_width = 1000000001
	testing.expect_value(t, set_connectors(&s, []Connector{bc}), Status.Invalid)
	testing.expect_value(t, connector_count(&s), 0)
	bc = base
	bc.tangent0 = {1e9, 0, 0}
	bc.tangent1 = {0, 1e9, 0}
	bc.stroke_width = 1e9
	must_ok(t, set_connectors(&s, []Connector{bc}))
	testing.expect_value(t, connector_count(&s), 1)
	// Plane neighbours on the remaining axes/dimension: centre y/z past
	// the bound and height below 1e-6 are Invalid with no serial issued;
	// height exactly 1e-6 is valid.
	before := issued_of(&s)
	_, pst1 := add(&s, billboard_plane({0, 1000000001, 0}, 20, 20))
	testing.expect_value(t, pst1, Status.Invalid)
	_, pst2 := add(&s, billboard_plane({0, 0, -1000000001}, 20, 20))
	testing.expect_value(t, pst2, Status.Invalid)
	_, pst3 := add(&s, billboard_plane({}, 20, 9e-7))
	testing.expect_value(t, pst3, Status.Invalid)
	testing.expect_value(t, issued_of(&s), before)
	must_add(t, &s, billboard_plane({500, 0, 0}, 20, 1e-6))
	testing.expect_value(t, issued_of(&s), before + 1)
}

@(test)
test_depth_rejected_occluder_and_pick_fallthrough :: proc(t: ^testing.T) {
	// A depth-rejected plane behind the eye would geometrically cover
	// the chord/point, but only Displayed planes paint, occlude or pick.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 2, 0, 0, ortho_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		back := must_add(t, &s, billboard_plane({}, 100, 100))
		behind_h := must_add(t, &s, billboard_plane({0, 0, 2000}, 5000, 5000))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expect_value(t, len(fr.records), 2)
		rec_b, ok_b := record_for(fr, behind_h)
		testing.expect(t, ok_b && rec_b.classification == .Depth_Rejected, "behind-eye plane is depth-rejected")
		testing.expect(t, paint_eq(fr, []Handle{back}), "behind-eye plane does not paint")
		pk, pst := pick(&s, &scr, Vec2{1000, 1000})
		must_ok(t, pst)
		testing.expect_value(t, pk.handle, back)
	}
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 1, 1, 16, ortho_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		behind_h := must_add(t, &s, billboard_plane({0, 0, 2000}, 5000, 5000))
		must_ok(t, set_connectors(&s, []Connector{world_conn(1, {-40, 0, -100}, {40, 0, -100})}))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		rec_b2, ok_b2 := record_for(fr, behind_h)
		testing.expect(t, ok_b2 && rec_b2.classification == .Depth_Rejected, "occluder candidate is depth-rejected")
		testing.expect_value(t, len(fr.paint), 0)
		testing.expect(t, len(fr.spans) > 0, "chord behind a depth-rejected plane still emits")
		testing.expect(t, any_span_covers(fr, Vec3{0, 0, -100}), "depth-rejected plane does not occlude the chord middle")
		testing.expect(t, any_span_covers(fr, Vec3{-40, 0, -100}), "chord start visible")
		testing.expect(t, any_span_covers(fr, Vec3{40, 0, -100}), "chord end visible")
	}
}

@(test)
test_empty_snapshot_allocation_free_and_miss_frame_no_heap :: proc(t: ^testing.T) {
	f: Fault
	fa := fault_make(&f)
	s: Scene
	scr: Scratch
	must_ok(t, init(&s, fa, 1, 0, ortho_cam(), vp2000()))
	must_ok(t, scratch_init(&scr, fa, 1, 0))
	h := must_add(t, &s, billboard_plane({}, 20, 20))
	must_ok(t, set_visible(&s, h, false))
	// Repeated frames/picks that miss (hidden-only scene) also perform
	// zero allocator calls: the no-heap rule covers failure paths too.
	fault_reset(&f, -1)
	for _ in 0 ..< 5 {
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expect_value(t, len(fr.records), 1)
		testing.expect_value(t, len(fr.paint), 0)
		_, pst := pick(&s, &scr, Vec2{1000, 1000})
		testing.expect_value(t, pst, Status.Miss)
	}
	testing.expect_value(t, f.calls, 0)
	// An empty snapshot allocates nothing, so even a fail-first
	// allocator succeeds and stays at zero calls.
	e: Scene
	must_ok(t, init(&e, context.allocator, 1, 0, ortho_cam(), vp2000()))
	defer destroy(&e)
	fault_reset(&f, 0)
	snap, sst := snapshot(&e, fa)
	must_ok(t, sst)
	testing.expect_value(t, f.calls, 0)
	snapshot_destroy(&snap)
	destroy(&s)
	scratch_destroy(&scr)
	testing.expect_value(t, f.live, 0)
}
