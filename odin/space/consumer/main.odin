package main

// Public-API consumer: builds the overlap witness, picks through the stack,
// maps back, moves and resizes the camera, clips a connector, exercises
// capture, hide/remove/reuse, stale rejection and snapshot/restore, then
// releases everything. Prints SPACE_CONSUMER_OK only after every check.

import "core:fmt"
import "core:math"
import "core:os"
import space ".."

fail :: proc(msg: string) -> ! {
	fmt.eprintfln("consumer failure: %s", msg)
	os.exit(1)
}

check :: proc(cond: bool, msg: string) {
	if !cond {
		fail(msg)
	}
}

check_st :: proc(st: space.Status, msg: string) {
	if st != .Ok {
		fail(fmt.tprintf("%s (status %v)", msg, st))
	}
}

close_to :: proc(got, want, eps: f64) -> bool {
	return abs(got - want) <= eps
}

add_hidden :: proc(s: ^space.Scene) {
	h, st := space.add(s, space.Plane {
		centre = {0, 5000, 0},
		orientation = {0, 0, 0, 1},
		width = 10,
		height = 10,
		scale = 1,
		visible = true,
		billboard = true,
	})
	check_st(st, "add filler")
	check_st(space.set_visible(s, h, false), "hide filler")
}

main :: proc() {
	cam := space.Camera {
		projection = .Orthographic,
		target = {},
		distance = 1000,
		fov_deg = 90,
		near = 10,
		far = 100000,
	}
	vp := space.Viewport{width = 2000, height = 2000}
	s: space.Scene
	scr: space.Scratch
	check_st(space.init(&s, context.allocator, 16, 4, cam, vp), "init scene")
	check_st(space.scratch_init(&scr, context.allocator, 16, 32), "init scratch")
	defer space.destroy(&s)
	defer space.scratch_destroy(&scr)

	// Witness planes at serials 3 and 12 (hidden fillers keep the stack clean).
	add_hidden(&s)
	add_hidden(&s)
	h3, st3 := space.add(&s, space.Plane {
		centre = {80, 0, 20},
		orientation = {0, 0, 0, 1},
		width = 20,
		height = 20,
		scale = 1,
		visible = true,
	})
	check_st(st3, "add plane 3")
	for _ in 0 ..< 8 {
		add_hidden(&s)
	}
	sqrt5 := math.sqrt(f64(5))
	ang := -math.atan2(f64(1), f64(2))
	q12 := space.Quat{0, math.sin(ang / 2), 0, math.cos(ang / 2)}
	h12, st12 := space.add(&s, space.Plane {
		centre = {},
		orientation = q12,
		width = 100 * sqrt5,
		height = 20,
		scale = 1,
		visible = true,
	})
	check_st(st12, "add plane 12")
	check(u64(h3) == 3 && u64(h12) == 12, "witness serials")

	fr, fst := space.frame(&s, &scr)
	check_st(fst, "frame witness")
	check(len(fr.paint) == 2 && fr.paint[0] == h3 && fr.paint[1] == h12, "witness paint order [3 12]")

	pk, pst := space.pick(&s, &scr, space.Vec2{1080, 1000})
	check_st(pst, "pick witness")
	check(pk.handle == h12, "witness pick is 12")
	check(close_to(pk.world.x, 80, 1e-6) && close_to(pk.world.z, 40, 1e-6), "witness hit world")

	// Map back through the picked plane.
	local, lst := space.to_local(&s, h12, space.Vec2{1080, 1000})
	check_st(lst, "to_local witness")
	check(close_to(local.x, pk.local.x, 1e-9) && close_to(local.y, pk.local.y, 1e-9), "map back agrees with pick")
	client, cst := space.to_client(&s, h12, local)
	check_st(cst, "to_client witness")
	check(close_to(client.x, 1080, 1e-6) && close_to(client.y, 1000, 1e-6), "round trip client")

	// Move the camera and resize; projection follows immediately.
	check_st(space.orbit(&s, 20, 0), "orbit")
	check_st(space.pan(&s, 5, -5), "pan")
	check_st(space.zoom(&s, 1.25), "zoom")
	check_st(space.resize(&s, space.Viewport{origin = {100, 50}, width = 1000, height = 1000}), "resize")
	proj, prst := space.project(&s, space.Vec3{80, 0, 40})
	check_st(prst, "project after camera move")
	check(proj.x != 1080, "camera move changed projection")
	check_st(space.set_camera(&s, cam), "restore camera")
	check_st(space.resize(&s, vp), "restore viewport")

	// Capture, wrong pointer, focus.
	check_st(space.down(&s, h12, 1), "down captures")
	check(space.down(&s, h3, 2) == .Busy, "second down is busy")
	check(space.up(&s, 2) == .Wrong_Pointer, "wrong pointer rejected")
	check_st(space.up(&s, 1), "up releases")
	check(space.focus_of(&s) == h12, "focus preserved after up")

	// Hide plane 12: picking falls through to plane 3 at the centroid.
	check_st(space.set_visible(&s, h12, false), "hide 12")
	pk2, pst2 := space.pick(&s, &scr, space.Vec2{1080, 1000})
	check_st(pst2, "pick after hide")
	check(pk2.handle == h3, "hidden plane is skipped by pick")

	// Remove and reuse: the old handle stays stale.
	check_st(space.remove(&s, h12), "remove 12")
	_, gst := space.get(&s, h12)
	check(gst == .Stale, "removed handle is stale")
	new_h, nst := space.add(&s, space.Plane {
		centre = {500, 500, 0},
		orientation = {0, 0, 0, 1},
		width = 10,
		height = 10,
		scale = 1,
		visible = true,
		billboard = true,
	})
	check_st(nst, "add after remove")
	_, gst2 := space.get(&s, h12)
	check(gst2 == .Stale && new_h != h12, "reused slot does not revive handle")

	// Snapshot and independent restore.
	snap, sst := space.snapshot(&s, context.allocator)
	check_st(sst, "snapshot")
	defer space.snapshot_destroy(&snap)
	r: space.Scene
	defer space.destroy(&r)
	check_st(space.restore(&snap, &r, context.allocator, 16, 4, vp), "restore")
	rp, rst := space.get(&r, h3)
	check_st(rst, "restored plane 3")
	check(close_to(rp.centre.x, 80, 1e-12), "restored centre")
	_, rstale := space.get(&r, h12)
	check(rstale == .Stale, "removed plane absent after restore")
	check(space.issued_of(&r) == space.issued_of(&s), "issued preserved")

	// Connector clipped behind a centred billboard in the restored scene
	// (unit ortho projection; plane 3 is far from the stroke's screen band).
	_, bst := space.add(&r, space.Plane {
		centre = {},
		orientation = {0, 0, 0, 1},
		width = 20,
		height = 20,
		scale = 1,
		visible = true,
		billboard = true,
	})
	check_st(bst, "add blocker")
	check_st(space.set_connectors(&r, []space.Connector{{
		id = 1,
		from = space.world_anchor({-40, 0, -100}),
		to = space.world_anchor({40, 0, -100}),
		kind = .Straight,
		stroke_width = 1,
		color = {1, 1, 1, 1},
	}}), "set connector")
	fr2, fst2 := space.frame(&r, &scr)
	check_st(fst2, "frame with connector")
	covered := false
	for sp in fr2.spans {
		if sp.from_world.x < 0 && sp.to_world.x > 0 {
			covered = true
		}
	}
	check(!covered, "connector centre is occluded by the blocker")
	check(len(fr2.spans) == 2, "connector has two visible spans")
	check_st(space.set_connectors(&r, nil), "clear connector")

	fmt.println("SPACE_CONSUMER_OK")
}
