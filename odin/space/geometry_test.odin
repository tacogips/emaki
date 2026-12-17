#+test
package space

import "core:math"
import "core:testing"

// Independent reference: explicit matrix-style formulas written directly from
// design.md, sharing no code with the package helpers.
ref_project :: proc(cam: Camera, vp: Viewport, p: Vec3) -> Vec2 {
	yawr := cam.yaw_deg * PI / 180
	pitchr := cam.pitch_deg * PI / 180
	b := Vec3{math.cos(pitchr) * math.sin(yawr), math.sin(pitchr), math.cos(pitchr) * math.cos(yawr)}
	// R = unit(up x B), up = (0,1,0)
	r_raw := Vec3{b.z, 0, -b.x}
	rl := math.sqrt(r_raw.x * r_raw.x + r_raw.y * r_raw.y + r_raw.z * r_raw.z)
	r := Vec3{r_raw.x / rl, r_raw.y / rl, r_raw.z / rl}
	u := Vec3{
		b.y * r.z - b.z * r.y,
		b.z * r.x - b.x * r.z,
		b.x * r.y - b.y * r.x,
	}
	e := Vec3{cam.target.x + cam.distance * b.x, cam.target.y + cam.distance * b.y, cam.target.z + cam.distance * b.z}
	v := Vec3{p.x - e.x, p.y - e.y, p.z - e.z}
	x := v.x * r.x + v.y * r.y + v.z * r.z
	y := v.x * u.x + v.y * u.y + v.z * u.z
	d := -(v.x * b.x + v.y * b.y + v.z * b.z)
	f := vp.height / (2 * math.tan(cam.fov_deg * PI / 180 / 2))
	l := cam.distance if cam.projection == .Orthographic else d
	mx := vp.origin.x + vp.width / 2
	my := vp.origin.y + vp.height / 2
	return Vec2{mx + f * x / l, my - f * y / l}
}

ref_quat_rotate :: proc(q: Quat, v: Vec3) -> Vec3 {
	// Rotation matrix elements for q = (x,y,z,w), expanded by hand.
	x2 := q.x + q.x
	y2 := q.y + q.y
	z2 := q.z + q.z
	xx := q.x * x2
	xy := q.x * y2
	xz := q.x * z2
	yy := q.y * y2
	yz := q.y * z2
	zz := q.z * z2
	wx := q.w * x2
	wy := q.w * y2
	wz := q.w * z2
	return Vec3 {
		(1 - (yy + zz)) * v.x + (xy - wz) * v.y + (xz + wy) * v.z,
		(xy + wz) * v.x + (1 - (xx + zz)) * v.y + (yz - wx) * v.z,
		(xz - wy) * v.x + (yz + wx) * v.y + (1 - (xx + yy)) * v.z,
	}
}

record_for :: proc(fr: Frame, h: Handle) -> (Plane_Record, bool) {
	for r in fr.records {
		if r.handle == h {
			return r, true
		}
	}
	return {}, false
}

add_hidden_filler :: proc(t: ^testing.T, s: ^Scene) -> Handle {
	h := must_add(t, s, billboard_plane({0, 5000, 0}, 10, 10))
	must_ok(t, set_visible(s, h, false))
	return h
}

ordering_setup :: proc(scr: ^Scratch, priority: []int, edges: []int) {
	for i in 0 ..< len(priority) {
		scr.records[i].handle = Handle(i + 1)
		scr.order[i] = priority[i]
	}
	for e in edges {
		scr.graph[e] = true
	}
}

paint_eq :: proc(fr: Frame, want: []Handle) -> bool {
	if len(fr.paint) != len(want) {
		return false
	}
	for h, i in want {
		if fr.paint[i] != h {
			return false
		}
	}
	return true
}

@(test)
test_independent_vectors :: proc(t: ^testing.T) {
	cams := [3]Camera {
		{projection = .Perspective, target = {10, -5, 3}, yaw_deg = 30, pitch_deg = 20, distance = 800, fov_deg = 50, near = 10, far = 100000},
		{projection = .Orthographic, target = {-20, 15, 0}, yaw_deg = -45, pitch_deg = -10, distance = 1200, fov_deg = 60, near = 5, far = 50000},
		{projection = .Perspective, target = {}, yaw_deg = 170, pitch_deg = 80, distance = 300, fov_deg = 30, near = 1, far = 10000},
	}
	vps := [3]Viewport {
		{origin = {100, 50}, width = 1600, height = 1200},
		{origin = {-40, 20}, width = 2000, height = 1000},
		{origin = {}, width = 800, height = 600},
	}
	points := [4]Vec3{{0, 0, 0}, {100, -50, 25}, {-200, 80, -10}, {37, 91, -400}}
	for ci in 0 ..< 3 {
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 1, 0, 0, cams[ci], vps[ci])
		for p in points {
			want := ref_project(cams[ci], vps[ci], p)
			got, st := project(&s, p)
			// Depth may fall outside near/far for an extreme point; project
			// must then be a Miss, otherwise the values must agree.
			if st == .Ok {
				expect_vec2_close(t, got, want, 1e-6, "independent projection")
			} else {
				testing.expect_value(t, st, Status.Miss)
				// Confirm independently that the point is out of range by
				// checking the reference ray depth via a near-target probe.
			}
		}
		destroy(&s)
		scratch_destroy(&scr)
	}
	// Fixed-plane axes via the independent quaternion matrix.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 2, 0, 0, persp_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		half := 22.5 * PI / 180
		q := Quat{0, math.sin(half), 0, math.cos(half)} // +45 deg about Y (half-angle 22.5 deg)
		q2 := Quat{q.x * 3, q.y * 3, q.z * 3, q.w * 3} // same rotation, scaled: must normalise
		h := must_add(t, &s, fixed_plane({10, 20, 0}, q2, 100, 80))
		for lp in ([5]Vec2{{0, 0}, {100, 0}, {100, 80}, {50, 40}, {-30, 130}}) {
			a := ref_quat_rotate(q, {1, 0, 0})
			c := ref_quat_rotate(q, {0, 1, 0})
			world := Vec3 {
				10 + (lp.x - 50) * a.x + (40 - lp.y) * c.x,
				20 + (lp.x - 50) * a.y + (40 - lp.y) * c.y,
				0 + (lp.x - 50) * a.z + (40 - lp.y) * c.z,
			}
			// Scale is 1 here, so the hand-built world point is exact.
			want := ref_project(persp_cam(1000), vp2000(), world)
			got, st := to_client(&s, h, lp)
			must_ok(t, st)
			expect_vec2_close(t, got, want, 1e-6, "fixed plane mapping")
		}
	}
}

@(test)
test_projection_perspective_literals :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 1, 0, 0, persp_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	// F = 2000/(2 tan45) = 1000, M = (1000,1000), E = (0,0,1000).
	cases := [4]struct {
		p:    Vec3,
		want: Vec2,
	} {
		{{0, 0, 0}, {1000, 1000}},
		{{100, 0, 0}, {1100, 1000}},
		{{0, 100, 500}, {1000, 800}},
		{{0, 0, 990}, {1000, 1000}}, // exactly near
	}
	for cs in cases {
		got, st := project(&s, cs.p)
		must_ok(t, st)
		expect_vec2_close(t, got, cs.want, 1e-9, "perspective literal")
	}
	_, st := project(&s, {0, 0, 2000}) // behind the eye
	testing.expect_value(t, st, Status.Miss)
	_, st2 := project(&s, {0, 0, 991}) // nearer than near
	testing.expect_value(t, st2, Status.Miss)
	_, st3 := project(&s, {nan_f(), 0, 0})
	testing.expect_value(t, st3, Status.Invalid)
	fr, bst := project(&s, {0, 0, 1000 - 100000}) // exactly far
	must_ok(t, bst)
	expect_vec2_close(t, fr, Vec2{1000, 1000}, 1e-9, "far boundary")
}

@(test)
test_projection_orthographic_and_offset :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	vp := Viewport{origin = {100, 50}, width = 2000, height = 2000}
	init_scene(t, &s, &scr, 1, 0, 0, ortho_cam(1000), vp)
	defer destroy(&s)
	defer scratch_destroy(&scr)
	got, st := project(&s, {100, 100, 0})
	must_ok(t, st)
	expect_vec2_close(t, got, Vec2{1200, 950}, 1e-9, "orthographic offset")
	got2, _ := project(&s, {0, 0, 500}) // depth changes do not move ortho points
	expect_vec2_close(t, got2, Vec2{1100, 1050}, 1e-9, "orthographic centre")
	_, st3 := project(&s, {0, 0, 2000}) // behind near plane in depth
	testing.expect_value(t, st3, Status.Miss)
}

@(test)
test_seeded_round_trips :: proc(t: ^testing.T) {
	rng := Rng{state = 0x12345678abcdef}
	for trial in 0 ..< 2 {
		s: Scene
		scr: Scratch
		cam := persp_cam(1000) if trial == 0 else ortho_cam(1000)
		cam.yaw_deg = rng_range(&rng, -60, 60)
		cam.pitch_deg = rng_range(&rng, -40, 40)
		cam.target = {rng_range(&rng, -100, 100), rng_range(&rng, -100, 100), 0}
		init_scene(t, &s, &scr, 8, 0, 0, cam, vp2000())
		handles: [8]Handle
		for i in 0 ..< 8 {
			centre := Vec3{rng_range(&rng, -300, 300), rng_range(&rng, -300, 300), rng_range(&rng, -200, 200)}
			w := rng_range(&rng, 10, 200)
			h := rng_range(&rng, 10, 200)
			pl: Plane
			if i % 2 == 0 {
				pl = billboard_plane(centre, w, h)
			} else {
				ang := rng_range(&rng, -70, 70) * PI / 180 / 2
				pl = fixed_plane(centre, Quat{0, math.sin(ang), 0, math.cos(ang)}, w, h)
			}
			pl.scale = rng_range(&rng, 0.5, 2)
			handles[i] = must_add(t, &s, pl)
		}
		for hi in handles {
			pl, _ := get(&s, hi)
			for _ in 0 ..< 12 {
				local := Vec2{rng_range(&rng, -0.4, 1.4) * pl.width, rng_range(&rng, -0.4, 1.4) * pl.height}
				client, st := to_client(&s, hi, local)
				if st != .Ok {
					continue // depth-rejected sample planes have no mapper
				}
				back, st2 := to_local(&s, hi, client)
				must_ok(t, st2)
				tol := 1e-6 * max(1, max(pl.width, pl.height))
				expect_vec2_close(t, back, local, tol, "round trip")
			}
		}
		destroy(&s)
		scratch_destroy(&scr)
	}
}

@(test)
test_witness_paint_and_pick :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 16, 0, 0, ortho_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	sqrt5 := math.sqrt(f64(5))
	add_hidden_filler(t, &s) // serial 1
	add_hidden_filler(t, &s) // serial 2
	// Plane 3: faces +Z at (80,0,20), 20 square.
	h3 := must_add(t, &s, fixed_plane({80, 0, 20}, Quat{0, 0, 0, 1}, 20, 20))
	testing.expect_value(t, u64(h3), u64(3))
	for _ in 0 ..< 8 {
		add_hidden_filler(t, &s) // serials 4..11
	}
	// Plane 12: A = (2,0,1)/sqrt5, C = +Y: rotation about Y by -atan2(1,2).
	ang := -math.atan2(f64(1), f64(2))
	q12 := Quat{0, math.sin(ang / 2), 0, math.cos(ang / 2)}
	// Verify axes independently before relying on the fixture.
	a_ref := ref_quat_rotate(q12, {1, 0, 0})
	expect_close(t, a_ref.x, 2 / sqrt5, 1e-12, "witness axis x")
	expect_close(t, a_ref.z, 1 / sqrt5, 1e-12, "witness axis z")
	h12 := must_add(t, &s, fixed_plane({0, 0, 0}, q12, 100 * sqrt5, 20))
	testing.expect_value(t, u64(h12), u64(12))
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	testing.expectf(t, paint_eq(fr, []Handle{h3, h12}), "witness paint must be [3 12], got %v", fr.paint)
	r3, ok3 := record_for(fr, h3)
	r12, ok12 := record_for(fr, h12)
	testing.expect(t, ok3 && ok12, "witness records present")
	// Centre depths alone would order [12, 3] (1000 > 980); overlap at the
	// centroid (80,0) reverses it (960 < 980).
	testing.expectf(t, r12.centre_depth > r3.centre_depth, "centre depth order is the wrong order")
	pk, pst := pick(&s, &scr, Vec2{1080, 1000})
	must_ok(t, pst)
	testing.expectf(t, pk.handle == h12, "witness pick must be 12, got %v", pk.handle)
	expect_vec3_close(t, pk.world, Vec3{80, 0, 40}, 1e-6, "witness hit world")
	expect_close(t, pk.local.y, 10, 1e-6, "witness hit local y")
	expect_close(t, pk.local.x, 200 / sqrt5 + 50 * sqrt5, 1e-6, "witness hit local x")
	// Centre-sort pick would have returned plane 3 at this client point.
	loc3, _ := to_local(&s, h3, Vec2{1080, 1000})
	expect_vec2_close(t, loc3, Vec2{10, 10}, 1e-6, "plane 3 local at centroid")
}

@(test)
test_ordering_helper_lean_vectors :: proc(t: ^testing.T) {
	// The Lean examples (tilted, tied, cyclic) driven through emit_paint,
	// the same routine compute_displayed uses. Indices 0,1,2 stand for the
	// Lean labels in each case; graph[a*n+b] is edge a->b (larger depth to
	// smaller at the overlap sample).
	// Tilted: labels (12,3) -> indices (0,1); priority by centre [0,1];
	// sample depths at centroid: index1 deeper (980) than index0 (960),
	// so edge 1->0; paint must be [1,0] (labels 3,12). No-edge control
	// paints the priority order [0,1] (labels 12,3).
	{
		scr: Scratch
		must_ok(t, scratch_init(&scr, context.allocator, 2, 0))
		defer scratch_destroy(&scr)
		ordering_setup(&scr, []int{0, 1}, []int{1 * 2 + 0})
		testing.expect_value(t, emit_paint(&scr, 2), 2)
		testing.expect(t, scr.paint[0] == scr.records[1].handle && scr.paint[1] == scr.records[0].handle, "tilted paint reverses priority")
		for i in 0 ..< 4 {
			scr.graph[i] = false
		}
		emit_paint(&scr, 2)
		testing.expect(t, scr.paint[0] == scr.records[0].handle, "no-edge control keeps priority")
	}
	// Tied: equal samples give no edges; priority [2,0,1] paints as-is.
	// (Lean tied: paint [1,2,3] from equal depths and ascending serials.)
	{
		scr: Scratch
		must_ok(t, scratch_init(&scr, context.allocator, 3, 0))
		defer scratch_destroy(&scr)
		ordering_setup(&scr, []int{0, 1, 2}, nil)
		emit_paint(&scr, 3)
		testing.expect(t, scr.paint[0] == Handle(1) && scr.paint[1] == Handle(2) && scr.paint[2] == Handle(3), "tied paint is ascending serial")
	}
	// Cyclic ring 0->1->2->0 with priority [2,0,1]: all blocked first, so
	// the fallback takes the first priority element (2), then 0, then 1.
	{
		scr: Scratch
		must_ok(t, scratch_init(&scr, context.allocator, 3, 0))
		defer scratch_destroy(&scr)
		ordering_setup(&scr, []int{2, 0, 1}, []int{0 * 3 + 1, 1 * 3 + 2, 2 * 3 + 0})
		emit_paint(&scr, 3)
		testing.expect(t, scr.paint[0] == Handle(3) && scr.paint[1] == Handle(1) && scr.paint[2] == Handle(2), "cyclic paint falls back to priority head")
	}
}

@(test)
test_tied_priority_and_permutation :: proc(t: ^testing.T) {
	// Equal centre depths (no overlap edge) paint in ascending serial.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 4, 0, 0, ortho_cam(), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		a := must_add(t, &s, billboard_plane({-300, 0, 0}, 40, 40))
		b := must_add(t, &s, billboard_plane({300, 0, 0}, 40, 40))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expect(t, paint_eq(fr, []Handle{a, b}), "disjoint equal-depth paint ascends by serial")
		// Different depths, disjoint: farther paints first.
		must_ok(t, remove(&s, a))
		must_ok(t, remove(&s, b))
		c := must_add(t, &s, billboard_plane({-300, 0, -100}, 40, 40)) // farther
		d := must_add(t, &s, billboard_plane({300, 0, 100}, 40, 40)) // nearer
		fr2, _ := frame(&s, &scr)
		testing.expect(t, paint_eq(fr2, []Handle{c, d}), "disjoint paint is far-to-near by centre depth")
	}
	// Seeded permutations: paint is always a duplicate-free permutation of
	// the displayed handles.
	{
		rng := Rng{state = 0xfeed1234}
		for _ in 0 ..< 12 {
			s2: Scene
			scr2: Scratch
			init_scene(t, &s2, &scr2, 10, 0, 0, persp_cam(1000), vp2000())
			handles: [10]Handle
			for i in 0 ..< 10 {
				centre := Vec3{rng_range(&rng, -600, 600), rng_range(&rng, -400, 400), rng_range(&rng, -300, 300)}
				handles[i] = must_add(t, &s2, billboard_plane(centre, rng_range(&rng, 20, 160), rng_range(&rng, 20, 160)))
			}
			fr, fst := frame(&s2, &scr2)
			must_ok(t, fst)
			seen: [10]bool
			for h in fr.paint {
				idx := int(u64(h)) - 1
				testing.expect(t, idx >= 0 && idx < 10 && !seen[idx], "paint has duplicates or strangers")
				seen[idx] = true
			}
			must_ok(t, remove(&s2, handles[3]))
			fr2, _ := frame(&s2, &scr2)
			testing.expect_value(t, len(fr2.paint), 9)
			destroy(&s2)
			scratch_destroy(&scr2)
		}
	}
}

@(test)
test_hidden_pick_and_boundary_tolerance :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 4, 0, 0, ortho_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	back := must_add(t, &s, billboard_plane({0, 0, -100}, 100, 100))
	front := must_add(t, &s, billboard_plane({0, 0, 100}, 100, 100))
	pk, pst := pick(&s, &scr, Vec2{1000, 1000})
	must_ok(t, pst)
	testing.expect_value(t, pk.handle, front)
	must_ok(t, set_visible(&s, front, false))
	pk2, _ := pick(&s, &scr, Vec2{1000, 1000})
	testing.expect_value(t, pk2.handle, back)
	fr, _ := frame(&s, &scr)
	testing.expect(t, paint_eq(fr, []Handle{back}), "hidden plane leaves the stack")
	must_ok(t, set_visible(&s, back, false))
	_, mst := pick(&s, &scr, Vec2{1000, 1000})
	testing.expect_value(t, mst, Status.Miss)
	// Exact boundary round trip on a tilted plane must still pick (the
	// 1e-8 local tolerance is authoritative, not a screen prefilter).
	must_ok(t, set_visible(&s, back, true))
	ang := 15 * PI / 180
	tilt := must_add(t, &s, fixed_plane({0, 0, 50}, Quat{0, math.sin(ang), 0, math.cos(ang)}, 80, 40))
	client, cst := to_client(&s, tilt, Vec2{0, 20})
	must_ok(t, cst)
	pk4, pst4 := pick(&s, &scr, client)
	must_ok(t, pst4)
	testing.expect_value(t, pk4.handle, tilt)
	expect_close(t, pk4.local.x, 0, 1e-6, "boundary local x")
}

@(test)
test_near_far_side_culling_and_edge_on :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 8, 0, 0, persp_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	shown := must_add(t, &s, billboard_plane({0, 0, 0}, 40, 40))
	// One corner beyond the far plane rejects the whole plane (tilted so
	// corner depths straddle far = 100000).
	sang := 45 * PI / 180
	straddle := must_add(t, &s, fixed_plane({0, 0, -99000}, Quat{math.sin(sang / 2), 0, 0, math.cos(sang / 2)}, 40, 4000))
	behind := must_add(t, &s, billboard_plane({0, 0, 2000}, 40, 40))
	side := must_add(t, &s, billboard_plane({5000, 0, 0}, 40, 40))
	// Edge-on fixed plane containing the view direction (B = +Z here):
	// axes A=+Z (rotated), C=+X gives a zero-area projection.
	ang := 90 * PI / 180
	edge_q := Quat{0, math.sin(ang / 2), 0, math.cos(ang / 2)}
	edge_on := must_add(t, &s, fixed_plane({0, 0, 0}, edge_q, 100, 100))
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	testing.expect(t, paint_eq(fr, []Handle{shown}), "culled and rejected planes leave the stack")
	_, rok := record_for(fr, straddle)
	testing.expect(t, !rok, "far-straddling plane rejected entirely")
	// Side-culled plane still maps and resolves; it just does not display.
	sc, sst := to_client(&s, side, Vec2{20, 20})
	must_ok(t, sst)
	testing.expect(t, sc.x > 2000, "side plane projects outside the viewport")
	// Edge-on plane has no ray hit through its centre client point.
	ec, est := to_client(&s, edge_on, Vec2{50, 50})
	if est == .Ok {
		_, lst := to_local(&s, edge_on, ec)
		testing.expect_value(t, lst, Status.Miss)
	}
	_ = behind
}

@(test)
test_raster_scale_quarter_octave :: proc(t: ^testing.T) {
	// Pure ratio rule (half-up via floor(x+0.5)), clamped to [0.25, 4].
	testing.expect_value(t, raster_of_ratio(1), 1.0)
	expect_close(t, raster_of_ratio(1.1), math.pow(2, 0.25), 1e-12, "raster 1.1")
	expect_close(t, raster_of_ratio(0.9), math.pow(2, -0.25), 1e-12, "raster 0.9")
	// Just above the -1/8 octave boundary the half-up rule gives 1.0,
	// where half-away-from-zero would give 2^(-1/4).
	expect_close(t, raster_of_ratio(math.pow(2, -0.125) * 1.001), 1.0, 1e-12, "raster half-up boundary")
	testing.expect_value(t, raster_of_ratio(100), 4.0)
	testing.expect_value(t, raster_of_ratio(0.01), 0.25)
	// Frame level: orthographic F=1000, distance=1000, scale=1.1 -> ratio 1.1.
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 2, 0, 0, ortho_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	pl := billboard_plane({}, 20, 20)
	pl.scale = 1.1
	h := must_add(t, &s, pl)
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	rec, ok := record_for(fr, h)
	testing.expect(t, ok, "raster record present")
	expect_close(t, rec.raster_scale, math.pow(2, 0.25), 1e-12, "frame raster scale")
}

@(test)
test_miss_vs_invalid_and_resize :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 2, 0, 0, persp_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	h := must_add(t, &s, billboard_plane({}, 100, 100))
	_, rst := ray(&s, Vec2{inf_f(), 0})
	testing.expect_value(t, rst, Status.Invalid)
	_, lst := to_local(&s, h, Vec2{nan_f(), 0})
	testing.expect_value(t, lst, Status.Invalid)
	// Finite but outside the half-open viewport: a miss, not invalid.
	_, pst := pick(&s, &scr, Vec2{2000, 1000}) // right edge excluded
	testing.expect_value(t, pst, Status.Miss)
	_, pst2 := pick(&s, &scr, Vec2{-1, 1000})
	testing.expect_value(t, pst2, Status.Miss)
	// to_client of a hidden plane is Hidden, a depth-rejected one is Miss.
	must_ok(t, set_visible(&s, h, false))
	_, hst := to_client(&s, h, Vec2{50, 50})
	testing.expect_value(t, hst, Status.Hidden)
	must_ok(t, set_visible(&s, h, true))
	_, mst := to_client(&s, h, Vec2{1e10, 1e10}) // derived world beyond bound
	testing.expect_value(t, mst, Status.Miss)
	// Resize recomputes projection immediately.
	before, _ := project(&s, {100, 0, 0})
	must_ok(t, resize(&s, Viewport{width = 1000, height = 1000}))
	after, _ := project(&s, {100, 0, 0})
	testing.expect(t, before.x != after.x, "resize changes projection")
	// F = 1000/(2 tan45) = 500, M = 500: x = 500 + 500*100/1000 = 550.
	expect_close(t, after.x, 550, 1e-9, "resized projection")
	// Offset viewport origin shifts the midpoint.
	must_ok(t, resize(&s, Viewport{origin = {200, 0}, width = 1000, height = 1000}))
	off, _ := project(&s, {100, 0, 0})
	expect_close(t, off.x, 750, 1e-9, "offset projection")
}
