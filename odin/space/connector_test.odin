#+test
package space

import "core:testing"

span_covers :: proc(sp: Connector_Span, p: Vec3, tol := 1e-6) -> bool {
	ab := vsub(sp.to_world, sp.from_world)
	ap := vsub(p, sp.from_world)
	len2 := vdot(ab, ab)
	t := 0.0 if len2 == 0 else clamp_f(vdot(ap, ab) / len2, 0, 1)
	q := vadd(sp.from_world, vscale(ab, t))
	return vlen(vsub(p, q)) <= tol
}

any_span_covers :: proc(fr: Frame, p: Vec3) -> bool {
	for sp in fr.spans {
		if span_covers(sp, p) {
			return true
		}
	}
	return false
}

world_conn :: proc(id: u64, p, q: Vec3, kind := Connector_Kind.Straight) -> Connector {
	return Connector {
		id = id,
		from = world_anchor(p),
		to = world_anchor(q),
		kind = kind,
		stroke_width = 1,
		color = {1, 1, 1, 1},
	}
}

@(test)
test_connector_validation_and_lifecycle :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 3, 2, 16, ortho_cam(), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	a := must_add(t, &s, billboard_plane({-200, 0, 0}, 40, 40))
	b := must_add(t, &s, billboard_plane({200, 0, 0}, 40, 40))
	good := Connector {
		id = 5,
		from = element_anchor(a, 1, 0.5),
		to = element_anchor(b, 0, 0.5),
		kind = .Straight,
		stroke_width = 2,
		color = {1, 0, 0, 1},
	}
	must_ok(t, set_connectors(&s, []Connector{good}))
	// Duplicate ID preserves the previous list.
	testing.expect_value(t, set_connectors(&s, []Connector{good, good}), Status.Duplicate)
	testing.expect_value(t, connector_count(&s), 1)
	// Zero ID and bad colour are Invalid.
	bad := good
	bad.id = 0
	testing.expect_value(t, set_connectors(&s, []Connector{bad}), Status.Invalid)
	bad = good
	bad.color = {2, 0, 0, 1}
	testing.expect_value(t, set_connectors(&s, []Connector{bad}), Status.Invalid)
	// Dead element reference is Stale and preserves state.
	bad = good
	bad.to.handle = Handle(999)
	testing.expect_value(t, set_connectors(&s, []Connector{bad}), Status.Stale)
	testing.expect_value(t, connector_count(&s), 1)
	// Resolve: element anchor at u=1 is the right edge centre.
	rw, rst := resolve(&s, element_anchor(a, 1, 0.5))
	must_ok(t, rst)
	expect_vec3_close(t, rw, Vec3{-180, 0, 0}, 1e-9, "element anchor resolve")
	_, zst := resolve(&s, element_anchor(0))
	testing.expect_value(t, zst, Status.Stale)
	// Hiding an endpoint retains the link but suppresses output.
	must_ok(t, set_visible(&s, b, false))
	testing.expect_value(t, connector_count(&s), 1)
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	testing.expect_value(t, len(fr.spans), 0)
	_, hst := resolve(&s, element_anchor(b))
	testing.expect_value(t, hst, Status.Hidden)
	must_ok(t, set_visible(&s, b, true))
	fr2, _ := frame(&s, &scr)
	testing.expect(t, len(fr2.spans) > 0, "shown endpoint restores spans")
	// Removing a plane atomically drops incident links.
	c := must_add(t, &s, billboard_plane({0, 300, 0}, 20, 20))
	must_ok(t, set_connectors(&s, []Connector{good, {id = 6, from = world_anchor({}), to = element_anchor(c), kind = .Straight, stroke_width = 1, color = {1, 1, 1, 1}}}))
	testing.expect_value(t, connector_count(&s), 2)
	must_ok(t, remove(&s, c))
	testing.expect_value(t, connector_count(&s), 1)
	only, _ := connector_at(&s, 0)
	testing.expect_value(t, only.id, u64(5))
	must_ok(t, set_connectors(&s, nil))
	testing.expect_value(t, connector_count(&s), 0)
}

@(test)
test_connector_straight_behind_billboard_ranges :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 2, 1, 16, ortho_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	must_add(t, &s, billboard_plane({0, 0, 0}, 20, 20))
	// Horizontal stroke behind the centred width-20 billboard at unit
	// projection: visible x ranges are [-40,-10] and [10,40].
	must_ok(t, set_connectors(&s, []Connector{world_conn(1, {-40, 0, -100}, {40, 0, -100})}))
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	testing.expectf(t, len(fr.spans) == 2, "behind stroke has exactly 2 spans, got %d", len(fr.spans))
	if len(fr.spans) == 2 {
		expect_close(t, fr.spans[0].from_world.x, -40, 1e-6, "first span start")
		expect_close(t, fr.spans[0].to_world.x, -10, 1e-6, "first span end")
		expect_close(t, fr.spans[1].from_world.x, 10, 1e-6, "second span start")
		expect_close(t, fr.spans[1].to_world.x, 40, 1e-6, "second span end")
		for sp in fr.spans {
			expect_close(t, sp.from_world.z, -100, 1e-9, "span stays on the chord")
			testing.expect_value(t, sp.connector_id, u64(1))
		}
	}
	testing.expect(t, any_span_covers(fr, Vec3{-25, 0, -100}), "left part visible")
	testing.expect(t, !any_span_covers(fr, Vec3{0, 0, -100}), "covered middle suppressed")
	// The same stroke in front is fully visible (union covers [-40,40]).
	must_ok(t, set_connectors(&s, []Connector{world_conn(1, {-40, 0, 100}, {40, 0, 100})}))
	fr2, _ := frame(&s, &scr)
	testing.expect(t, any_span_covers(fr2, Vec3{-40, 0, 100}), "front left endpoint visible")
	testing.expect(t, any_span_covers(fr2, Vec3{0, 0, 100}), "front middle visible")
	testing.expect(t, any_span_covers(fr2, Vec3{40, 0, 100}), "front right endpoint visible")
	// Coplanar stroke (on the plane) is treated as visible.
	must_ok(t, set_connectors(&s, []Connector{world_conn(1, {-40, 0, 0}, {40, 0, 0})}))
	fr3, _ := frame(&s, &scr)
	testing.expect(t, any_span_covers(fr3, Vec3{0, 0, 0}), "coplanar stroke visible")
}

@(test)
test_connector_cubic_endpoints_and_depth_crossing :: proc(t: ^testing.T) {
	// Cubic endpoints are exact and the curve keeps its chord order.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 2, 1, 64, ortho_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		must_ok(t, set_connectors(&s, []Connector{{
			id = 9,
			from = world_anchor({-80, -20, 0}),
			to = world_anchor({80, 20, 0}),
			kind = .Cubic,
			tangent0 = {0, 60, 0},
			tangent1 = {0, -60, 0},
			stroke_width = 1.5,
			color = {0, 0, 1, 1},
		}}))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		testing.expect(t, len(fr.spans) > 0, "cubic emits spans")
		expect_vec3_close(t, fr.spans[0].from_world, Vec3{-80, -20, 0}, 1e-9, "cubic first endpoint")
		expect_vec3_close(t, fr.spans[len(fr.spans) - 1].to_world, Vec3{80, 20, 0}, 1e-9, "cubic last endpoint")
		// Bernstein midpoint with these tangents is (0, 45, 0): the curve
		// bulges upward; some span must cover a point near x=0,y>0.
		found_bulge := false
		for sp in fr.spans {
			if span_covers(sp, Vec3{0, 45, 0}, 6) {
				found_bulge = true
			}
		}
		testing.expect(t, found_bulge, "cubic bulges toward its tangents")
	}
	// Depth crossing inside a quad: the behind half of the covered interval
	// is suppressed, the front half is visible.
	{
		s: Scene
		scr: Scratch
		init_scene(t, &s, &scr, 2, 1, 16, ortho_cam(1000), vp2000())
		defer destroy(&s)
		defer scratch_destroy(&scr)
		must_add(t, &s, billboard_plane({0, 0, 0}, 20, 20))
		must_ok(t, set_connectors(&s, []Connector{world_conn(3, {-40, 0, -100}, {40, 0, 100})}))
		fr, fst := frame(&s, &scr)
		must_ok(t, fst)
		// Point at x=-5 on the chord has z=-12.5 (behind the plane).
		testing.expect(t, !any_span_covers(fr, Vec3{-5, 0, -12.5}), "behind half inside quad suppressed")
		// Point at x=5 has z=+12.5 (in front).
		testing.expect(t, any_span_covers(fr, Vec3{5, 0, 12.5}), "front half inside quad visible")
		testing.expect(t, any_span_covers(fr, Vec3{-40, 0, -100}), "left endpoint visible")
		testing.expect(t, any_span_covers(fr, Vec3{40, 0, 100}), "right endpoint visible")
	}
}

@(test)
test_connector_perspective_clipping :: proc(t: ^testing.T) {
	s: Scene
	scr: Scratch
	init_scene(t, &s, &scr, 2, 2, 32, persp_cam(1000), vp2000())
	defer destroy(&s)
	defer scratch_destroy(&scr)
	must_add(t, &s, billboard_plane({0, 0, 0}, 20, 20))
	// A segment crossing the near plane: only the part at depth >= near
	// (z <= 990) survives the camera clip. Endpoints: z=2000 (behind eye)
	// to z=0; the surviving world points have z <= 990.
	must_ok(t, set_connectors(&s, []Connector{world_conn(1, {-150, 0, 2500}, {100, 50, 0})}))
	fr, fst := frame(&s, &scr)
	must_ok(t, fst)
	testing.expect(t, len(fr.spans) > 0, "surviving near-clipped part emits spans")
	for sp in fr.spans {
		testing.expect(t, sp.from_world.z <= 990 + 1e-6 && sp.to_world.z <= 990 + 1e-6, "near clip removes z > 990")
	}
	// A segment wholly outside the viewport horizontally produces nothing.
	must_ok(t, set_connectors(&s, []Connector{world_conn(1, {-100000, 0, 0}, {-99000, 0, 0})}))
	fr2, _ := frame(&s, &scr)
	testing.expect_value(t, len(fr2.spans), 0)
	// Perspective occlusion still splits behind the billboard: a horizontal
	// stroke at z=-100 behind the plane is hidden across its screen quad.
	// Screen x of the plane edges is +-10 (depth 1000, F 1000); the stroke
	// at depth 1100 reaches screen +-10 at world x = +-11.
	must_ok(t, set_connectors(&s, []Connector{world_conn(1, {-40, 0, -100}, {40, 0, -100})}))
	fr3, _ := frame(&s, &scr)
	testing.expect(t, !any_span_covers(fr3, Vec3{0, 0, -100}), "perspective covered middle suppressed")
	testing.expect(t, any_span_covers(fr3, Vec3{-30, 0, -100}), "perspective left visible")
	testing.expect(t, any_span_covers(fr3, Vec3{30, 0, -100}), "perspective right visible")
}
