#+build darwin
#+test
package space_editor

import "base:runtime"
import "core:math"
import "core:strings"
import "core:testing"
import space "../space"
import re "../rich_editor"
import rc "../rich_commands"
import rl "../rich_layout"
import typography "../typography"

t_style :: proc(t: ^testing.T) -> (re.Style, bool) {
	font, status := typography.named_font("Helvetica")
	if !testing.expect_value(t, status, typography.Status.Ok) {
		return {}, false
	}
	return re.Style {
		font = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1,
		wrap = true,
		cursor = .Bar,
		foreground = {0, 0, 0, 1},
		caret = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}, true
}

t_cam :: proc() -> space.Camera {
	return space.Camera{projection = .Orthographic, target = {}, distance = 300, fov_deg = 90, near = 10, far = 100000}
}

t_close :: proc(got, want, eps: f64) -> bool {
	return abs(got - want) <= eps
}

@(test)
test_coordinate_witness :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	vp := space.Viewport{origin = {50, 20}, width = 800, height = 600}
	h: Host
	if !testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok) {
		return
	}
	defer close(&h)
	plane := space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 200, height = 120, scale = 2, visible = true, billboard = true}
	body := Body{left = 10, top = 6, right = 10, bottom = 6, units = 1.5}
	key, ast := add(&h, plane, body, "hello", false)
	if !testing.expect_value(t, ast, Status.Ok) {
		return
	}
	p, pst := panel_point(&h, key, space.Vec2{330, 260})
	testing.expect_value(t, pst, Status.Ok)
	testing.expect(t, t_close(p.x, 20, 1e-9) && t_close(p.y, 16, 1e-9), "panel witness must be (20,16)")
	c, cst := client_point(&h, key, space.Vec2{20, 16})
	testing.expect_value(t, cst, Status.Ok)
	testing.expect(t, t_close(c.x, 330, 1e-9) && t_close(c.y, 260, 1e-9), "left inset witness client must be 330")
	out_p, ost := panel_point(&h, key, space.Vec2{190, 260})
	testing.expect_value(t, ost, Status.Ok)
	testing.expect(t, t_close(out_p.x, -80.0 / 3, 1e-9) && t_close(out_p.y, 16, 1e-9), "outside witness must be (-80/3,16)")
	testing.expect_value(t, resize(&h, space.Viewport{origin = {50, 20}, width = 800, height = 1200}), Status.Ok)
	c2, c2st := client_point(&h, key, space.Vec2{20, 16})
	testing.expect_value(t, c2st, Status.Ok)
	testing.expect(t, t_close(c2.x, 210, 1e-9) && t_close(c2.y, 500, 1e-9), "resized witness must be (210,500)")
	testing.expect_value(t, resize(&h, vp), Status.Ok)

	// Fixed +90 degree Z rotation: every rectangle corner maps separately.
	s2 := math.sqrt(0.5)
	rot_plane := plane
	rot_plane.billboard = false
	rot_plane.orientation = {0, 0, s2, s2}
	key2, ast2 := add(&h, rot_plane, body, "rot", false)
	testing.expect_value(t, ast2, Status.Ok)
	want_corners := [4]space.Vec2{{390, 440}, {390, 410}, {402, 410}, {402, 440}}
	panel_corners := [4]space.Vec2{{20, 16}, {30, 16}, {30, 20}, {20, 20}}
	for i in 0 ..< 4 {
		got, gst := client_point(&h, key2, panel_corners[i])
		testing.expect_value(t, gst, Status.Ok)
		testing.expect(t, t_close(got.x, want_corners[i].x, 1e-7) && t_close(got.y, want_corners[i].y, 1e-7), "rotated corner witness mismatch")
	}

	// Perspective identity plane centred at z=100, depth 200.
	pcam := t_cam()
	pcam.projection = .Perspective
	testing.expect_value(t, set_camera(&h, pcam), Status.Ok)
	persp_plane := plane
	persp_plane.centre = {0, 0, 100}
	key3, ast3 := add(&h, persp_plane, body, "per", false)
	testing.expect_value(t, ast3, Status.Ok)
	pc, pcst := client_point(&h, key3, space.Vec2{20, 16})
	testing.expect_value(t, pcst, Status.Ok)
	testing.expect(t, t_close(pc.x, 270, 1e-7) && t_close(pc.y, 230, 1e-7), "perspective witness must be (270,230)")

	// Rejected geometry: NaN client, tiny body, zero pointer.
	_, nst := panel_point(&h, key, space.Vec2{math.nan_f64(), 0})
	testing.expect(t, nst == .Invalid || nst == .Miss, "NaN client rejected")
	_, tst := add(&h, plane, Body{left = 0, top = 0, right = 0, bottom = 0, units = 0}, "x", false)
	testing.expect_value(t, tst, Status.Invalid)
	testing.expect_value(t, down(&h, space.Vec2{330, 260}, 0), Status.Invalid)
}

t_plane_at :: proc(x: f64) -> space.Plane {
	return space.Plane{centre = {x, 0, 0}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
}

t_two_panels :: proc(t: ^testing.T, h: ^Host) -> (Key, Key, bool) {
	style, sok := t_style(t)
	if !sok {
		return {}, {}, false
	}
	vp := space.Viewport{width = 800, height = 600}
	if !testing.expect_value(t, init(h, context.allocator, Capacities{planes = 4, links = 4, spans = 16}, t_cam(), vp, style), Status.Ok) {
		return {}, {}, false
	}
	body := Body{units = 1}
	k1, s1 := add(h, t_plane_at(-150), body, "a", false)
	k2, s2 := add(h, t_plane_at(150), body, "a", false)
	ok := testing.expect_value(t, s1, Status.Ok) && testing.expect_value(t, s2, Status.Ok)
	return k1, k2, ok
}

@(test)
test_focus_mark_commit_reuse :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	pt := client_of_t(t, &h, k2, 2, 10)
	testing.expect_value(t, down(&h, pt, 1), Status.Ok)
	inter, _ := interaction(&h)
	testing.expect_value(t, inter.owner.serial, k2.serial)
	testing.expect_value(t, inter.focus.serial, k2.serial)
	target := rc.Optional_Range{true, rc.UTF16_Range{0, 1}}
	testing.expect_value(t, input(&h, k2, re.Event{kind = .Mark, text = "m", target = target}), Status.Ok)
	doc2, _ := document(&h, k2)
	testing.expect(t, doc2.marked.present, "marked present on right")
	testing.expect_value(t, doc2.committed, "a")
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	doc2b, _ := document(&h, k2)
	testing.expect(t, !doc2b.marked.present, "mark discarded on focus switch")
	testing.expect_value(t, doc2b.committed, "a")
	testing.expect_value(t, input(&h, k2, re.Event{kind = .Insert, text = "z"}), Status.Unfocused)
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Commit, text = "x", target = target}), Status.Ok)
	txt1, _ := committed_text(&h, k1)
	testing.expect_value(t, txt1, "x")
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Key, key = "z", mods = {.Command}}), Status.Ok)
	txt1b, _ := committed_text(&h, k1)
	testing.expect_value(t, txt1b, "a")
	// Up with the wrong pointer leaves capture untouched; cancel keeps focus.
	testing.expect_value(t, focus(&h, k2), Status.Ok)
	testing.expect_value(t, down(&h, pt, 1), Status.Ok)
	testing.expect_value(t, up(&h, 2), Status.Wrong_Pointer)
	inter2, _ := interaction(&h)
	testing.expect_value(t, inter2.owner.serial, k2.serial)
	testing.expect_value(t, cancel(&h), Status.Ok)
	inter3, _ := interaction(&h)
	testing.expect_value(t, inter3.owner.serial, u64(0))
	testing.expect_value(t, inter3.focus.serial, k2.serial)
	// Removal of the focused panel clears focus; its old point misses and
	// the serial is never reused.
	old_pt := pt
	testing.expect_value(t, remove(&h, k2), Status.Ok)
	inter4, _ := interaction(&h)
	testing.expect_value(t, inter4.focus.serial, u64(0))
	testing.expect_value(t, down(&h, old_pt, 1), Status.Miss)
	_, gst := get_plane(&h, k2)
	testing.expect_value(t, gst, Status.Stale)
	k3, ast := add(&h, space.Plane{centre = {150, 0, 0}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}, Body{units = 1}, "a", false)
	testing.expect_value(t, ast, Status.Ok)
	testing.expect(t, k3.serial != k2.serial && k3.serial == 3, "removed serial never reused")
	_, gst2 := get_plane(&h, k2)
	testing.expect_value(t, gst2, Status.Stale)
}

client_of_t :: proc(t: ^testing.T, h: ^Host, key: Key, x, y: f64) -> space.Vec2 {
	p, st := client_point(h, key, space.Vec2{x, y})
	testing.expect_value(t, st, Status.Ok)
	return p
}

@(test)
test_geometry_stale_frame_and_ime :: proc(t: ^testing.T) {
	h: Host
	style, sok := t_style(t)
	if !sok {
		return
	}
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	key, ast := add(&h, space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}, Body{units = 1}, "hello world", false)
	testing.expect_value(t, ast, Status.Ok)
	recs := make([]space.Plane_Record, 2, context.temp_allocator)
	paints := make([]space.Handle, 2, context.temp_allocator)
	spans := make([]space.Connector_Span, 4, context.temp_allocator)
	works := make([]Work_Item, 2, context.temp_allocator)
	fr, fst := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst, Status.Ok)
	geo, gst := geometry(&h, key, fr.token, nil, nil)
	testing.expect_value(t, gst, Status.Ok)
	testing.expect(t, geo.caret_valid, "caret quad valid")
	testing.expect(t, geo.caret.min.x <= geo.caret.max.x && geo.caret.min.y <= geo.caret.max.y, "caret extrema ordered")
	q, qst := ime_bounds(&h, key, fr.token, rc.UTF16_Range{0, 5})
	testing.expect_value(t, qst, Status.Ok)
	testing.expect(t, q.max.x > q.min.x, "ime quad has width")
	testing.expect_value(t, focus(&h, key), Status.Ok)
	_, sst := geometry(&h, key, fr.token, nil, nil)
	testing.expect_value(t, sst, Status.Stale_Frame)
	_, ist := ime_bounds(&h, key, fr.token, rc.UTF16_Range{0, 1})
	testing.expect_value(t, ist, Status.Stale_Frame)
}

@(test)
test_busy_teardown :: proc(t: ^testing.T) {
	h: Host
	style, sok := t_style(t)
	if !sok {
		return
	}
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	_, ast := add(&h, space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}, Body{units = 1}, "busy", false)
	testing.expect_value(t, ast, Status.Ok)
	h.st.bindings[0].panel.busy = 1
	testing.expect_value(t, close(&h), Status.Busy)
	testing.expect(t, h.st != nil, "busy close leaves storage owned for retry")
	h.st.bindings[0].panel.busy = 0
	testing.expect_value(t, close(&h), Status.Ok)
	testing.expect_value(t, close(&h), Status.Ok)
}

Fail_State :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int,
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	state := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.count += 1
		if state.fail_at != 0 && state.count == state.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(s: ^Fail_State) -> runtime.Allocator {
	return runtime.Allocator{fail_proc, s}
}

attempt_sweep :: proc(fail_at: int, style: re.Style) -> bool {
	state := Fail_State{backing = context.allocator, fail_at = fail_at}
	alloc := fail_allocator(&state)
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	if init(&h, alloc, Capacities{planes = 2, links = 1, spans = 4}, t_cam(), vp, style) != .Ok {
		close(&h)
		return false
	}
	body := Body{units = 1}
	plane := space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
	if _, ast := add(&h, plane, body, "sweep", false); ast != .Ok {
		close(&h)
		return false
	}
	plane2 := plane
	plane2.centre = {300, 0, 0}
	if _, ast := add(&h, plane2, body, "second", false); ast != .Ok {
		close(&h)
		return false
	}
	snap, sst := save(&h, alloc)
	if sst != .Ok {
		close(&h)
		return false
	}
	ok := load(&h, &snap) == .Ok
	snapshot_destroy(&snap)
	close(&h)
	return ok
}

@(test)
test_allocation_sweep :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	succeeded := false
	for fail_at in 1 ..< 800 {
		if attempt_sweep(fail_at, style) {
			succeeded = true
			break
		}
	}
	// Every injected failure returns false after unwinding; the first
	// success past the final allocation proves the cleanup paths are clean
	// (the test runner's bad-memory tracking would fail the test on leaks).
	testing.expect(t, succeeded, "allocation sweep eventually succeeds")
	testing.expect(t, attempt_sweep(0, style), "clean retry after allocation sweep")
}

@(test)
test_map_and_snapshot_reject :: proc(t: ^testing.T) {
	h: Host
	style, sok := t_style(t)
	if !sok {
		return
	}
	vp := space.Viewport{width = 1600, height = 1000}
	cam := t_cam()
	cam.distance = 1000
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 8, links = 8, spans = 16}, cam, vp, style), Status.Ok)
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	root, s1 := map_add(&m, {}, "root", false)
	child, s2 := map_add(&m, root, "child", false)
	ro, s3 := map_add(&m, root, "rotext", true)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	testing.expect_value(t, map_collapse(&m, root, true), Status.Ok)
	cp, _ := get_plane(&h, child)
	testing.expect(t, !cp.visible, "child hidden while root collapsed")
	testing.expect_value(t, map_collapse(&m, root, false), Status.Ok)
	snap, snap_st := map_save(&m, context.allocator)
	testing.expect_value(t, snap_st, Status.Ok)
	defer map_snapshot_destroy(&snap)
	epoch_before, _ := current_epoch(&h)
	ci := -1
	for nd, i in snap.nodes {
		if nd.serial == child.serial {
			ci = i
		}
	}
	testing.expect(t, ci >= 0, "child node in snapshot")
	saved_parent := snap.nodes[ci].parent
	snap.nodes[ci].parent = child.serial
	testing.expect_value(t, map_load(&m, &snap), Status.Invalid)
	epoch_after, _ := current_epoch(&h)
	testing.expect_value(t, epoch_after, epoch_before)
	snap.nodes[ci].parent = saved_parent
	testing.expect_value(t, map_load(&m, &snap), Status.Ok)
	_, gst := get_plane(&h, root)
	testing.expect_value(t, gst, Status.Stale)
	new_ro, _ := map_key(&m, ro.serial)
	testing.expect_value(t, focus(&h, new_ro), Status.Ok)
	testing.expect_value(t, input(&h, new_ro, re.Event{kind = .Insert, text = "Z"}), Status.Read_Only)
}

// Independent witnesses below are derived from the design's stated mapping
// (space focal = viewport height / (2 tan(fov/2)); orthographic divides by
// camera distance, perspective by view depth; body transform is
// local = panel * units + (left, top)) rather than from production helpers.

@(test)
test_independent_coordinate_roundtrip :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	cam := t_cam()
	cam.distance = 400
	vp := space.Viewport{origin = {17, 9}, width = 1000, height = 700}
	h: Host
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, cam, vp, style), Status.Ok)
	defer close(&h)
	body := Body{left = 12, top = 8, right = 20, bottom = 16, units = 0.5}
	// Billboard witness, hand-derived: fov 90 -> focal 350, midpoint
	// (517, 359). Panel (100, 60) -> body-local (62, 38); plane-local
	// (bottom-origin y) offset from centre at scale 3 is
	// (-174, 126) -> world (30 - 174, -20 + 126, 0) = (-144, 106, 0).
	// Orthographic: client = (517 - 126, 359 - 92.75) = (391, 266.25).
	bb := space.Plane{centre = {30, -20, 0}, orientation = {0, 0, 0, 1}, width = 240, height = 160, scale = 3, visible = true, billboard = true}
	kbb, sbb := add(&h, bb, body, "bb", false)
	testing.expect_value(t, sbb, Status.Ok)
	cx, cst := client_point(&h, kbb, space.Vec2{100, 60})
	testing.expect_value(t, cst, Status.Ok)
	testing.expect(t, t_close(cx.x, 391, 1e-7) && t_close(cx.y, 266.25, 1e-7), "independent billboard witness must be (391,266.25)")
	back, bst := panel_point(&h, kbb, space.Vec2{391, 266.25})
	testing.expect_value(t, bst, Status.Ok)
	testing.expect(t, t_close(back.x, 100, 1e-9) && t_close(back.y, 60, 1e-9), "billboard inverse witness must be (100,60)")
	// Identity (non-billboard) plane for the perspective witness below.
	idp := space.Plane{centre = {30, -20, 100}, orientation = {0, 0, 0, 1}, width = 240, height = 160, scale = 3, visible = true, billboard = false}
	kid, sid := add(&h, idp, body, "id", false)
	testing.expect_value(t, sid, Status.Ok)
	// Tilted plane: normalized quaternion from a fixed axis.
	q := space.Quat{0.1, 0.2, 0.3, 0.9}
	ql := math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)
	q = space.Quat{q.x / ql, q.y / ql, q.z / ql, q.w / ql}
	tilt := space.Plane{centre = {20, -10, 50}, orientation = q, width = 240, height = 160, scale = 2, visible = true, billboard = false}
	ktilt, stilt := add(&h, tilt, body, "tilt", false)
	testing.expect_value(t, stilt, Status.Ok)
	// Round trip panel -> client -> panel on every plane (orthographic).
	// Omitting either inset in one direction breaks this by left/units
	// or top/units panel points, far above the tolerance.
	pts := [5]space.Vec2{{0, 0}, {10, 20}, {100, 60}, {-24, -16}, {300, 200}}
	keys := [3]Key{kbb, kid, ktilt}
	for key in keys {
		for p in pts {
			c, cst2 := client_point(&h, key, p)
			testing.expect_value(t, cst2, Status.Ok)
			rp, rst := panel_point(&h, key, c)
			testing.expect_value(t, rst, Status.Ok)
			testing.expect(t, t_close(rp.x, p.x, 1e-6) && t_close(rp.y, p.y, 1e-6), "orthographic round trip must recover the panel point")
		}
	}
	// Perspective witness, hand-derived for the identity plane: depth
	// D = distance - centre.z = 400 - 100 = 300, world (-144, 106, 100).
	// client = (517 - 350*144/300, 359 - 350*106/300) = (349, 235.333...).
	pcam := t_cam()
	pcam.projection = .Perspective
	pcam.distance = 400
	testing.expect_value(t, set_camera(&h, pcam), Status.Ok)
	pc, pst := client_point(&h, kid, space.Vec2{100, 60})
	testing.expect_value(t, pst, Status.Ok)
	testing.expect(t, t_close(pc.x, 349, 1e-7) && t_close(pc.y, 359 - 350.0 * 106.0 / 300.0, 1e-7), "independent perspective witness mismatch")
	for key in keys {
		for p in pts {
			c, cst3 := client_point(&h, key, p)
			testing.expect_value(t, cst3, Status.Ok)
			rp, rst3 := panel_point(&h, key, c)
			testing.expect_value(t, rst3, Status.Ok)
			testing.expect(t, t_close(rp.x, p.x, 1e-5) && t_close(rp.y, p.y, 1e-5), "perspective round trip must recover the panel point")
		}
	}
	// Non-finite panel coordinates are Invalid, never wrapped or clamped.
	_, nst := client_point(&h, kbb, space.Vec2{math.inf_f64(1), 0})
	testing.expect_value(t, nst, Status.Invalid)
	_, nst2 := client_point(&h, kbb, space.Vec2{0, math.nan_f64()})
	testing.expect_value(t, nst2, Status.Invalid)
}

@(test)
test_independent_body_rejections :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	plane := space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 200, height = 120, scale = 1, visible = true, billboard = true}
	bads := [8]Body{
		{left = -1, units = 1},
		{top = -0.5, units = 1},
		{units = 0},
		{units = 1e7},
		{units = math.nan_f64()},
		{left = 100, right = 100, units = 1},
		{units = 300},
		{left = math.inf_f64(1), units = 1},
	}
	for b in bads {
		_, bst := add(&h, plane, b, "x", false)
		testing.expect_value(t, bst, Status.Invalid)
	}
	big := plane
	big.width = 2000000
	_, bst2 := add(&h, big, Body{units = 1}, "x", false)
	testing.expect_value(t, bst2, Status.Invalid)
	_, ust := add(&h, plane, Body{units = 1}, "\xff", false)
	testing.expect_value(t, ust, Status.Invalid)
	live_n, cap_n, cst := counts(&h)
	testing.expect_value(t, cst, Status.Ok)
	testing.expect(t, live_n == 0 && cap_n == 2, "rejected adds publish no plane")
	issued_n, _ := issued(&h)
	testing.expect_value(t, issued_n, u64(0))
}

@(test)
test_independent_capacity_enumerate_ownership :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 3, links = 2, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	body := Body{left = 4, top = 2, right = 6, bottom = 2, units = 2}
	k1, s1 := add(&h, t_plane_at(-150), body, "one", false)
	k2, s2 := add(&h, t_plane_at(0), body, "two", false)
	k3, s3 := add(&h, t_plane_at(150), body, "three", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	_, sfull := add(&h, t_plane_at(300), body, "four", false)
	testing.expect_value(t, sfull, Status.Full)
	live_n, _, _ := counts(&h)
	testing.expect_value(t, live_n, 3)
	got_body, gbst := body_of(&h, k2)
	testing.expect_value(t, gbst, Status.Ok)
	testing.expect(t, got_body == body, "stored body returned exactly")
	// Enumerate is ascending by serial; a short buffer reports Full with
	// the buffer length (no silent truncation).
	buf3: [3]Key
	n3, nst3 := enumerate(&h, buf3[:])
	testing.expect_value(t, nst3, Status.Ok)
	testing.expect(t, n3 == 3 && buf3[0].serial == k1.serial && buf3[1].serial == k2.serial && buf3[2].serial == k3.serial, "enumerate ascending by serial")
	buf2: [2]Key
	n2, nst2 := enumerate(&h, buf2[:])
	testing.expect_value(t, n2, 2)
	testing.expect_value(t, nst2, Status.Full)
	// Remove the middle serial, then add: the new serial is fresh and
	// enumeration still sorts by serial even though the freed binding
	// slot is physically reused.
	testing.expect_value(t, remove(&h, k2), Status.Ok)
	k4, s4 := add(&h, t_plane_at(0), body, "four", false)
	testing.expect_value(t, s4, Status.Ok)
	testing.expect(t, k4.serial != k2.serial && k4.serial == 4, "serial never reused after removal")
	n4, _ := enumerate(&h, buf3[:])
	testing.expect(t, n4 == 3 && buf3[0].serial == k1.serial && buf3[1].serial == k3.serial && buf3[2].serial == k4.serial, "enumerate sorts by serial, not slot")
	issued_n, _ := issued(&h)
	testing.expect_value(t, issued_n, u64(4))
	// Stale shapes: zero key, wrong epoch, unknown serial.
	_, zst := get_plane(&h, {})
	testing.expect_value(t, zst, Status.Stale)
	_, wst := get_plane(&h, Key{epoch = k1.epoch + 9, serial = k1.serial})
	testing.expect_value(t, wst, Status.Stale)
	_, ust := get_plane(&h, Key{epoch = k1.epoch, serial = 999})
	testing.expect_value(t, ust, Status.Stale)
	// Update: dimension change is Invalid and leaves the plane intact;
	// a pure pose change is reflected by get_plane.
	cur, _ := get_plane(&h, k1)
	bad := cur
	bad.width += 1
	testing.expect_value(t, update(&h, k1, bad), Status.Invalid)
	after_bad, _ := get_plane(&h, k1)
	testing.expect(t, after_bad == cur, "failed update leaves plane unchanged")
	moved := cur
	moved.centre = {42, 7, 0}
	testing.expect_value(t, update(&h, k1, moved), Status.Ok)
	after_move, _ := get_plane(&h, k1)
	testing.expect(t, after_move.centre == space.Vec3{42, 7, 0}, "pose update visible")
	// A busy panel refuses removal and stays live for a later retry.
	bi := -1
	for b, i in h.st.bindings {
		if b.occupied && b.serial == k3.serial {
			bi = i
		}
	}
	testing.expect(t, bi >= 0, "binding located for busy case")
	h.st.bindings[bi].panel.busy = 1
	testing.expect_value(t, remove(&h, k3), Status.Busy)
	_, rst := get_plane(&h, k3)
	testing.expect_value(t, rst, Status.Ok)
	h.st.bindings[bi].panel.busy = 0
	testing.expect_value(t, remove(&h, k3), Status.Ok)
}

@(test)
test_independent_input_precedence :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	// Forged pointer/scroll kinds and malformed values are Invalid before
	// any focus check (input_inner validates kind, UTF-8 and ranges first).
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Down, x = 1, y = 1}), Status.Invalid)
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Scroll, dy = 1}), Status.Invalid)
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Insert, text = "\xff"}), Status.Invalid)
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Insert, text = "b", target = rc.Optional_Range{true, rc.UTF16_Range{1, 0}}}), Status.Invalid)
	// Valid but unfocused.
	testing.expect_value(t, input(&h, k2, re.Event{kind = .Insert, text = "b"}), Status.Unfocused)
	testing.expect_value(t, input(&h, {}, re.Event{kind = .Insert, text = "b"}), Status.Stale)
	testing.expect_value(t, input(&h, Key{epoch = k1.epoch + 1, serial = k1.serial}, re.Event{kind = .Insert, text = "b"}), Status.Stale)
	// Tagged input: a wrong focus revision is dropped as Unfocused with
	// the text untouched; the current revision lands.
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	tag, tst := focus_revision(&h, k1)
	testing.expect_value(t, tst, Status.Ok)
	testing.expect(t, tag > 0, "focus revision issued")
	before, _ := committed_text(&h, k1)
	testing.expect_value(t, input_tagged(&h, k1, tag + 1, re.Event{kind = .Insert, text = "b"}), Status.Unfocused)
	mid, _ := committed_text(&h, k1)
	testing.expect_value(t, mid, before)
	testing.expect_value(t, input_tagged(&h, k1, tag, re.Event{kind = .Insert, text = "b"}), Status.Ok)
	after, _ := committed_text(&h, k1)
	testing.expect(t, len(after) == len(before) + 1 && strings.contains(after, "b"), "tagged insert with current revision lands")
	// After a focus switch the old tag belongs to the previous focus.
	testing.expect_value(t, focus(&h, k2), Status.Ok)
	testing.expect_value(t, input_tagged(&h, k1, tag, re.Event{kind = .Insert, text = "c"}), Status.Unfocused)
}

@(test)
test_independent_readonly_hidden_reconcile :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	body := Body{units = 1}
	kro, sro := add(&h, t_plane_at(-150), body, "rotext", true)
	krw, srw := add(&h, t_plane_at(150), body, "rwtext", false)
	testing.expect_value(t, sro, Status.Ok)
	testing.expect_value(t, srw, Status.Ok)
	target := rc.Optional_Range{true, rc.UTF16_Range{0, 2}}
	// Read-only: Select and Cancel remain allowed; every key and text
	// transaction is denied and the committed text is untouched.
	testing.expect_value(t, focus(&h, kro), Status.Ok)
	testing.expect_value(t, input(&h, kro, re.Event{kind = .Insert, text = "Z"}), Status.Read_Only)
	testing.expect_value(t, input(&h, kro, re.Event{kind = .Key, key = "a"}), Status.Read_Only)
	testing.expect_value(t, input(&h, kro, re.Event{kind = .Mark, text = "m", target = target}), Status.Read_Only)
	testing.expect_value(t, input(&h, kro, re.Event{kind = .Commit, text = "m", target = target}), Status.Read_Only)
	testing.expect_value(t, input(&h, kro, re.Event{kind = .Unmark}), Status.Read_Only)
	testing.expect_value(t, input(&h, kro, re.Event{kind = .Select, target = target}), Status.Ok)
	testing.expect_value(t, input(&h, kro, re.Event{kind = .Cancel}), Status.Ok)
	ro_now, _ := committed_text(&h, kro)
	testing.expect_value(t, ro_now, "rotext")
	// Hiding the focused panel discards its marked preview (committed
	// text intact) and clears focus; input then reports Hidden, which
	// outranks both Unfocused and Read_Only.
	testing.expect_value(t, focus(&h, krw), Status.Ok)
	testing.expect_value(t, input(&h, krw, re.Event{kind = .Mark, text = "m", target = target}), Status.Ok)
	docm, _ := document(&h, krw)
	testing.expect(t, docm.marked.present, "marked before hide")
	testing.expect_value(t, set_visible(&h, krw, false), Status.Ok)
	doch, _ := document(&h, krw)
	testing.expect(t, !doch.marked.present && !doch.focused, "hide discards preview and focus")
	testing.expect_value(t, doch.committed, "rwtext")
	inter, _ := interaction(&h)
	testing.expect_value(t, inter.focus.serial, u64(0))
	testing.expect_value(t, input(&h, krw, re.Event{kind = .Insert, text = "Z"}), Status.Hidden)
	testing.expect_value(t, input_tagged(&h, krw, 999999, re.Event{kind = .Insert, text = "Z"}), Status.Hidden)
	testing.expect_value(t, set_visible(&h, kro, false), Status.Ok)
	testing.expect_value(t, input(&h, kro, re.Event{kind = .Insert, text = "Z"}), Status.Hidden)
	testing.expect_value(t, focus(&h, kro), Status.Hidden)
	// Showing again preserves history: focus and editing resume.
	testing.expect_value(t, set_visible(&h, krw, true), Status.Ok)
	testing.expect_value(t, focus(&h, krw), Status.Ok)
	testing.expect_value(t, input(&h, krw, re.Event{kind = .Insert, text = "!"}), Status.Ok)
	rw_now, _ := committed_text(&h, krw)
	testing.expect(t, strings.contains(rw_now, "!"), "editing resumes after show")
	// Invalidate reconciles the same way: preview discarded, focus gone.
	testing.expect_value(t, input(&h, krw, re.Event{kind = .Mark, text = "m", target = target}), Status.Ok)
	testing.expect_value(t, invalidate(&h, krw), Status.Ok)
	doci, _ := document(&h, krw)
	testing.expect(t, !doci.marked.present && !doci.focused, "invalidate discards preview and focus")
	testing.expect_value(t, doci.committed, rw_now)
	inter2, _ := interaction(&h)
	testing.expect_value(t, inter2.focus.serial, u64(0))
}

@(test)
test_independent_wheel_background_touch :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	cam_of := proc(hh: ^Host) -> space.Camera {
		c, _ := camera(hh)
		return c
	}
	// Plain wheel with no focused body zooms by exp(0.002 * 100); it must
	// not scroll any panel.
	pt1 := client_of_t(t, &h, k1, 10, 10)
	testing.expect_value(t, wheel(&h, pt1, -100, true, {}), Status.Ok)
	want_d := 300 * math.exp(0.2)
	testing.expect(t, t_close(cam_of(&h).distance, want_d, 1e-7), "unfocused wheel zooms by exp(0.002d)")
	doc1, _ := document(&h, k1)
	testing.expect_value(t, doc1.scroll_y, 0.0)
	// Exponents outside [-13, 13] and NaN deltas are Invalid, camera intact.
	d_before := cam_of(&h).distance
	testing.expect_value(t, wheel(&h, pt1, -100000, true, {}), Status.Invalid)
	testing.expect_value(t, wheel(&h, pt1, math.nan_f64(), true, {}), Status.Invalid)
	testing.expect_value(t, cam_of(&h).distance, d_before)
	// Plain wheel over the focused body scrolls only; a modified wheel
	// over the same body zooms only. Grow a tall document first so the
	// panel has scroll range, then blur back to no focus.
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	for _ in 0 ..< 40 {
		testing.expect_value(t, input(&h, k1, re.Event{kind = .Insert, text = "line\n"}), Status.Ok)
	}
	testing.expect_value(t, blur(&h), Status.Ok)
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	pt1 = client_of_t(t, &h, k1, 10, 10)
	testing.expect_value(t, wheel(&h, pt1, -30, true, {}), Status.Ok)
	doc2, _ := document(&h, k1)
	testing.expect(t, doc2.scroll_y > doc1.scroll_y, "focused wheel scrolls panel")
	testing.expect_value(t, cam_of(&h).distance, d_before)
	testing.expect_value(t, wheel(&h, pt1, -100, true, {.Command}), Status.Ok)
	testing.expect(t, t_close(cam_of(&h).distance, d_before * math.exp(0.2), 1e-7), "modified wheel zooms camera")
	doc3, _ := document(&h, k1)
	testing.expect_value(t, doc3.scroll_y, doc2.scroll_y)
	// Background orbit: a pick on a plane is a Miss for Orbit, wrong
	// pointers change nothing, and 40px at 0.25 deg/px is exactly +10 yaw.
	pt1 = client_of_t(t, &h, k1, 10, 10)
	testing.expect_value(t, background_begin(&h, pt1, 7, .Orbit), Status.Miss)
	testing.expect_value(t, background_begin(&h, space.Vec2{30, 30}, 7, .Orbit), Status.Ok)
	yaw_before := cam_of(&h).yaw_deg
	testing.expect_value(t, background_move(&h, space.Vec2{70, 30}, 8), Status.Wrong_Pointer)
	testing.expect_value(t, cam_of(&h).yaw_deg, yaw_before)
	testing.expect_value(t, background_move(&h, space.Vec2{70, 30}, 7), Status.Ok)
	testing.expect(t, t_close(cam_of(&h).yaw_deg, yaw_before + 10, 1e-9), "background orbit is 0.25 deg per pixel")
	testing.expect_value(t, background_end(&h, space.Vec2{70, 30}, 8), Status.Wrong_Pointer)
	testing.expect_value(t, background_end(&h, space.Vec2{70, 30}, 7), Status.Ok)
	inter_b, _ := interaction(&h)
	testing.expect_value(t, inter_b.focus.serial, k1.serial)
	// A tap (within 8 points) blurs; Pan_Anywhere may start over a body
	// and blocks primary down while active.
	testing.expect_value(t, background_begin(&h, space.Vec2{30, 30}, 7, .Orbit), Status.Ok)
	testing.expect_value(t, background_end(&h, space.Vec2{34, 32}, 7), Status.Ok)
	inter_t, _ := interaction(&h)
	testing.expect_value(t, inter_t.focus.serial, u64(0))
	testing.expect_value(t, background_begin(&h, pt1, 9, .Pan_Anywhere), Status.Ok)
	testing.expect_value(t, down(&h, pt1, 3), Status.Busy)
	testing.expect_value(t, background_end(&h, space.Vec2{500, 500}, 9), Status.Ok)
	// Touch: first touch captures on the editor, a duplicate ID is
	// Invalid, the second touch cancels capture (focus kept) and pinch
	// zooms by old/new separation; a third finger is fully ignored and
	// the survivor after a lift is consumed until it lifts.
	tp1 := client_of_t(t, &h, k2, 10, 10)
	testing.expect_value(t, touch_begin(&h, 21, tp1), Status.Ok)
	inter1, _ := interaction(&h)
	testing.expect(t, inter1.owner.serial == k2.serial && inter1.pointer == 21, "first touch captures editor")
	testing.expect_value(t, touch_begin(&h, 21, tp1), Status.Invalid)
	second := space.Vec2{400, 300}
	testing.expect_value(t, touch_begin(&h, 22, second), Status.Ok)
	inter2, _ := interaction(&h)
	testing.expect_value(t, inter2.owner.serial, u64(0))
	testing.expect_value(t, inter2.focus.serial, k2.serial)
	testing.expect_value(t, touch_begin(&h, 23, space.Vec2{500, 500}), Status.Ok)
	cam_p0 := cam_of(&h)
	testing.expect_value(t, touch_move(&h, 23, space.Vec2{650, 620}), Status.Ok)
	cam_p1 := cam_of(&h)
	testing.expect(t, cam_p1.distance == cam_p0.distance && cam_p1.yaw_deg == cam_p0.yaw_deg, "third finger move changes nothing")
	moved1 := space.Vec2{tp1.x + 80, tp1.y}
	sep_old := math.sqrt((tp1.x - second.x) * (tp1.x - second.x) + (tp1.y - second.y) * (tp1.y - second.y))
	sep_new := math.sqrt((moved1.x - second.x) * (moved1.x - second.x) + (moved1.y - second.y) * (moved1.y - second.y))
	testing.expect_value(t, touch_move(&h, 21, moved1), Status.Ok)
	testing.expect(t, t_close(cam_of(&h).distance, cam_p1.distance * sep_old / sep_new, 1e-6), "pinch zooms by old/new separation")
	testing.expect_value(t, touch_end(&h, 21, moved1), Status.Ok)
	cam_s0 := cam_of(&h)
	testing.expect_value(t, touch_move(&h, 22, space.Vec2{700, 300}), Status.Ok)
	testing.expect_value(t, cam_of(&h).distance, cam_s0.distance)
	testing.expect_value(t, touch_end(&h, 23, space.Vec2{650, 620}), Status.Ok)
	testing.expect_value(t, touch_move(&h, 22, space.Vec2{710, 300}), Status.Ok)
	testing.expect_value(t, cam_of(&h).distance, cam_s0.distance)
	testing.expect_value(t, touch_end(&h, 22, space.Vec2{710, 300}), Status.Ok)
	// After the survivor lifts, a fresh background touch orbits again;
	// unmatched touch move/end with no active touch are Wrong_Pointer.
	yaw_t0 := cam_of(&h).yaw_deg
	testing.expect_value(t, touch_begin(&h, 25, space.Vec2{30, 30}), Status.Ok)
	testing.expect_value(t, touch_move(&h, 25, space.Vec2{70, 30}), Status.Ok)
	testing.expect(t, t_close(cam_of(&h).yaw_deg, yaw_t0 + 10, 1e-9), "background touch orbits after pinch ends")
	testing.expect_value(t, touch_end(&h, 25, space.Vec2{70, 30}), Status.Ok)
	testing.expect_value(t, touch_move(&h, 99, space.Vec2{0, 0}), Status.Wrong_Pointer)
	testing.expect_value(t, touch_end(&h, 99, space.Vec2{0, 0}), Status.Wrong_Pointer)
}

@(test)
test_independent_flight_numerics :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 1, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	cam_of := proc(hh: ^Host) -> space.Camera {
		c, _ := camera(hh)
		return c
	}
	// Cubic ease in/out sampled at t = 0.25 / 0.5 / 0.75 gives e =
	// 0.0625 / 0.5 / 0.9375 (4t^3, then 1 - 4(1-t)^3); target, yaw,
	// pitch, near, far and FOV interpolate linearly in e, distance
	// log-linearly. Expectations use those design formulas directly.
	target := space.Camera{projection = .Orthographic, target = {100, -40, 20}, yaw_deg = 30, pitch_deg = 20, distance = 600, fov_deg = 60, near = 20, far = 200000}
	testing.expect_value(t, fly_to(&h, target, 1000), Status.Ok)
	testing.expect_value(t, tick(&h, 250), Status.Ok)
	c := cam_of(&h)
	testing.expect(t, t_close(c.target.x, 6.25, 1e-9) && t_close(c.target.y, -2.5, 1e-9) && t_close(c.target.z, 1.25, 1e-9), "flight t=.25 target")
	testing.expect(t, t_close(c.yaw_deg, 1.875, 1e-9) && t_close(c.pitch_deg, 1.25, 1e-9), "flight t=.25 angles")
	testing.expect(t, t_close(c.fov_deg, 88.125, 1e-9) && t_close(c.near, 10.625, 1e-9) && t_close(c.far, 100000 + 6250, 1e-6), "flight t=.25 lens")
	want_d := 300.0 * math.pow(2.0, 0.0625)
	testing.expect(t, t_close(c.distance, want_d, 1e-7), "flight t=.25 log distance")
	// Elapsed time is monotone: going backwards is Invalid and inert.
	testing.expect_value(t, tick(&h, 200), Status.Invalid)
	testing.expect(t, cam_of(&h) == c, "backwards tick leaves camera unchanged")
	testing.expect_value(t, tick(&h, 500), Status.Ok)
	c = cam_of(&h)
	testing.expect(t, t_close(c.target.x, 50, 1e-9) && t_close(c.yaw_deg, 15, 1e-9), "flight t=.5 midpoint")
	testing.expect(t, t_close(c.distance, math.sqrt(300.0 * 600.0), 1e-7), "flight t=.5 geometric distance")
	testing.expect_value(t, tick(&h, 750), Status.Ok)
	c = cam_of(&h)
	testing.expect(t, t_close(c.target.x, 93.75, 1e-9) && t_close(c.yaw_deg, 28.125, 1e-9), "flight t=.75 ease")
	// Past the end the exact target is installed and the flight is over.
	testing.expect_value(t, tick(&h, 1500), Status.Ok)
	c = cam_of(&h)
	testing.expect(t, c.target == target.target && c.yaw_deg == target.yaw_deg && c.distance == target.distance && c.fov_deg == target.fov_deg, "flight lands exactly on target")
	testing.expect_value(t, tick(&h, 1700), Status.Ok)
	testing.expect(t, cam_of(&h) == c, "idle tick after completion is inert")
	// Zero duration completes immediately.
	target2 := target
	target2.yaw_deg = -45
	target2.distance = 150
	testing.expect_value(t, fly_to(&h, target2, 0), Status.Ok)
	testing.expect(t, cam_of(&h).yaw_deg == -45 && cam_of(&h).distance == 150, "zero-duration flight is immediate")
	// Shortest wrapped yaw: 170 -> -170 passes through 180, never back
	// through 0.
	base := cam_of(&h)
	base.yaw_deg = 170
	testing.expect_value(t, set_camera(&h, base), Status.Ok)
	wrap_target := base
	wrap_target.yaw_deg = -170
	testing.expect_value(t, fly_to(&h, wrap_target, 1000), Status.Ok)
	testing.expect_value(t, tick(&h, 500), Status.Ok)
	testing.expect(t, t_close(abs(cam_of(&h).yaw_deg), 180, 1e-9), "wrapped yaw midpoint is 180")
	testing.expect_value(t, tick(&h, 1000), Status.Ok)
	testing.expect(t, t_close(abs(cam_of(&h).yaw_deg), 170, 1e-9), "wrapped yaw lands on the target side")
	// Projection switches at flight start, before any tick.
	proj_target := cam_of(&h)
	proj_target.projection = .Perspective
	dist_before := proj_target.distance
	testing.expect_value(t, fly_to(&h, proj_target, 1000), Status.Ok)
	testing.expect(t, cam_of(&h).projection == .Perspective && cam_of(&h).distance == dist_before, "projection switches at flight start")
	testing.expect_value(t, tick(&h, 1000), Status.Ok)
	// Invalid flights and ticks are rejected with the camera intact.
	stable := cam_of(&h)
	bad_fly := stable
	bad_fly.distance = math.nan_f64()
	testing.expect_value(t, fly_to(&h, bad_fly, 100), Status.Invalid)
	bad_fly = stable
	bad_fly.far = bad_fly.near
	testing.expect_value(t, fly_to(&h, bad_fly, 100), Status.Invalid)
	testing.expect_value(t, fly_to(&h, stable, -1), Status.Invalid)
	testing.expect_value(t, tick(&h, -5), Status.Invalid)
	testing.expect_value(t, tick(&h, math.nan_f64()), Status.Invalid)
	testing.expect(t, cam_of(&h) == stable, "invalid flight inputs leave camera unchanged")
	// Direct manipulation interrupts: a late tick cannot overwrite it.
	interrupt_target := stable
	interrupt_target.yaw_deg += 40
	testing.expect_value(t, fly_to(&h, interrupt_target, 1000), Status.Ok)
	testing.expect_value(t, tick(&h, 400), Status.Ok)
	testing.expect_value(t, pan(&h, 10, 0), Status.Ok)
	after_pan := cam_of(&h)
	testing.expect_value(t, tick(&h, 1000), Status.Ok)
	testing.expect(t, cam_of(&h) == after_pan, "late tick does not overwrite a pan interruption")
}

@(test)
test_independent_frame_geometry_counterexamples :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	recs := make([]space.Plane_Record, 4, context.temp_allocator)
	paints := make([]space.Handle, 4, context.temp_allocator)
	spans := make([]space.Connector_Span, 16, context.temp_allocator)
	works := make([]Work_Item, 4, context.temp_allocator)
	// A failed frame publishes nothing and does not advance the token:
	// the previously issued token still answers geometry afterwards.
	tok0, _ := current_token(&h)
	small := make([]space.Plane_Record, 1, context.temp_allocator)
	failed, fst := frame(&h, small, paints, spans, works)
	testing.expect_value(t, fst, Status.Invalid)
	testing.expect(t, len(failed.records) == 0 && len(failed.work) == 0, "failed frame publishes no counts")
	tok_now, _ := current_token(&h)
	testing.expect(t, tok_now == tok0, "failed frame leaves revision unchanged")
	_, gst := geometry(&h, k1, tok0, nil, nil)
	testing.expect_value(t, gst, Status.Ok)
	// Each successful frame issues a fresh token exactly one revision on.
	fr1, fst1 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst1, Status.Ok)
	fr2, fst2 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst2, Status.Ok)
	testing.expect_value(t, fr2.token.revision, fr1.token.revision + 1)
	testing.expect_value(t, fr2.token.epoch, fr1.token.epoch)
	_, sst := geometry(&h, k1, fr1.token, nil, nil)
	testing.expect_value(t, sst, Status.Stale_Frame)
	// Token validation precedes key lookup: a stale token with a stale
	// key is Stale_Frame, while a fresh token reaches the key check.
	_, pst := geometry(&h, Key{epoch = k1.epoch + 1, serial = k1.serial}, fr1.token, nil, nil)
	testing.expect_value(t, pst, Status.Stale_Frame)
	_, pst2 := geometry(&h, Key{epoch = k1.epoch + 1, serial = k1.serial}, fr2.token, nil, nil)
	testing.expect_value(t, pst2, Status.Stale)
	// Work priorities: the focused panel is first, carries its current
	// generation and a positive raster scale; hidden panels leave the
	// displayed work list entirely.
	testing.expect_value(t, focus(&h, k2), Status.Ok)
	fr3, _ := frame(&h, recs, paints, spans, works)
	testing.expect(t, len(fr3.work) == 2, "both displayed panels in work list")
	doc2, _ := document(&h, k2)
	testing.expect(t, fr3.work[0].key == k2 && fr3.work[0].focused, "focused panel first in work list")
	testing.expect_value(t, fr3.work[0].generation, doc2.generation)
	testing.expect(t, fr3.work[0].raster_scale > 0, "work item carries raster scale")
	testing.expect(t, u64(fr3.work[0].handle) == k2.serial, "work handle matches key serial")
	testing.expect_value(t, set_visible(&h, k1, false), Status.Ok)
	fr4, _ := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, len(fr4.work), 1)
	testing.expect_value(t, fr4.work[0].key, k2)
	testing.expect_value(t, set_visible(&h, k1, true), Status.Ok)
	// A drag selection produces a real selection quad whose extrema are
	// exactly the extrema of its four mapped corners.
	p_from := client_of_t(t, &h, k1, 2, 10)
	p_to := client_of_t(t, &h, k1, 60, 10)
	testing.expect_value(t, down(&h, p_from, 1), Status.Ok)
	testing.expect_value(t, drag(&h, p_to, 1), Status.Ok)
	testing.expect_value(t, up(&h, 1), Status.Ok)
	fr5, _ := frame(&h, recs, paints, spans, works)
	sel_buf := make([]Quad, 4, context.temp_allocator)
	geo, gst3 := geometry(&h, k1, fr5.token, sel_buf, nil)
	testing.expect_value(t, gst3, Status.Ok)
	testing.expect(t, geo.selection_count >= 1, "selection quad published after drag")
	q := sel_buf[0]
	testing.expect(t, q.min.x < q.max.x && q.min.y < q.max.y, "selection quad has positive extents")
	cminx := min(min(q.tl.x, q.tr.x), min(q.br.x, q.bl.x))
	cmaxx := max(max(q.tl.x, q.tr.x), max(q.br.x, q.bl.x))
	cminy := min(min(q.tl.y, q.tr.y), min(q.br.y, q.bl.y))
	cmaxy := max(max(q.tl.y, q.tr.y), max(q.br.y, q.bl.y))
	testing.expect(t, q.min.x == cminx && q.max.x == cmaxx && q.min.y == cminy && q.max.y == cmaxy, "quad extrema equal corner extrema")
	// A marked range publishes a marked quad under a fresh token.
	target := rc.Optional_Range{true, rc.UTF16_Range{0, 1}}
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Mark, text = "m", target = target}), Status.Ok)
	fr6, _ := frame(&h, recs, paints, spans, works)
	mark_buf := make([]Quad, 2, context.temp_allocator)
	geo6, gst6 := geometry(&h, k1, fr6.token, nil, mark_buf)
	testing.expect_value(t, gst6, Status.Ok)
	testing.expect(t, geo6.marked_count >= 1, "marked quad published while composing")
	mq := mark_buf[0]
	testing.expect(t, mq.min.x <= mq.max.x && mq.min.y <= mq.max.y, "marked quad extrema ordered")
	// IME bounds: reversed ranges are Invalid; a collapsed range at
	// the first scalar bounds as the caret stop there.
	_, ist := ime_bounds(&h, k1, fr6.token, rc.UTF16_Range{3, 1})
	testing.expect_value(t, ist, Status.Invalid)
	_, ist2 := ime_bounds(&h, k1, fr6.token, rc.UTF16_Range{0, 0})
	testing.expect_value(t, ist2, Status.Ok)
}

@(test)
test_independent_closed_and_reinit :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	// A zero host is Closed for queries and safe to close.
	_, _, cst := counts(&h)
	testing.expect_value(t, cst, Status.Closed)
	_, est := current_epoch(&h)
	testing.expect_value(t, est, Status.Closed)
	testing.expect_value(t, close(&h), Status.Ok)
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	// Re-init of a live host is Busy and changes nothing.
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Busy)
	key, ast := add(&h, t_plane_at(0), Body{units = 1}, "x", false)
	testing.expect_value(t, ast, Status.Ok)
	testing.expect_value(t, close(&h), Status.Ok)
	// After close every operation reports Closed (not Stale), repeated
	// close stays Ok, and the same shell can start a fresh lifetime.
	_, _, cst2 := counts(&h)
	testing.expect_value(t, cst2, Status.Closed)
	testing.expect_value(t, focus(&h, key), Status.Closed)
	_, ast2 := add(&h, t_plane_at(0), Body{units = 1}, "y", false)
	testing.expect_value(t, ast2, Status.Closed)
	_, pst := panel_point(&h, key, space.Vec2{0, 0})
	testing.expect_value(t, pst, Status.Closed)
	testing.expect_value(t, close(&h), Status.Ok)
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	ep, _ := current_epoch(&h)
	testing.expect_value(t, ep, u64(1))
	key2, ast3 := add(&h, t_plane_at(0), Body{units = 1}, "z", false)
	testing.expect_value(t, ast3, Status.Ok)
	testing.expect_value(t, key2.serial, u64(1))
	testing.expect_value(t, close(&h), Status.Ok)
}

@(test)
test_independent_snapshot_counterexamples :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 4, spans = 8}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	body1 := Body{left = 4, top = 2, right = 4, bottom = 2, units = 2}
	body2 := Body{units = 1}
	k1, s1 := add(&h, t_plane_at(-150), body1, "alpha", false)
	k2, s2 := add(&h, t_plane_at(150), body2, "beta!", true)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	snap, sst := save(&h, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer snapshot_destroy(&snap)
	testing.expect_value(t, snap.version, u32(1))
	testing.expect(t, len(snap.docs) == 2 && snap.docs[0].serial == k1.serial && snap.docs[1].serial == k2.serial, "snapshot docs ascending by serial")
	testing.expect_value(t, snap.docs[0].text, "alpha")
	testing.expect_value(t, snap.docs[1].text, "beta!")
	testing.expect(t, snap.docs[0].body == body1 && snap.docs[1].body == body2, "snapshot bodies preserved")
	testing.expect(t, !snap.docs[0].read_only && snap.docs[1].read_only, "snapshot read-only flags preserved")
	// The snapshot owns its strings: editing the live panel afterwards
	// does not reach into the saved rows.
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Insert, text = "Z"}), Status.Ok)
	testing.expect_value(t, snap.docs[0].text, "alpha")
	// Shuffled doc rows still join by serial in both directions (the
	// Lean unique_join witness): load publishes by serial, not position.
	snap.docs[0], snap.docs[1] = snap.docs[1], snap.docs[0]
	epoch_before, _ := current_epoch(&h)
	testing.expect_value(t, load(&h, &snap), Status.Ok)
	epoch_after, _ := current_epoch(&h)
	testing.expect_value(t, epoch_after, epoch_before + 1)
	_, old_st := get_plane(&h, k1)
	testing.expect_value(t, old_st, Status.Stale)
	nk1 := Key{epoch = epoch_after, serial = k1.serial}
	nk2 := Key{epoch = epoch_after, serial = k2.serial}
	t1, _ := committed_text(&h, nk1)
	testing.expect_value(t, t1, "alpha")
	t2, _ := committed_text(&h, nk2)
	testing.expect_value(t, t2, "beta!")
	gb1, _ := body_of(&h, nk1)
	testing.expect(t, gb1 == body1, "reloaded body matches by serial")
	issued_n, _ := issued(&h)
	testing.expect_value(t, issued_n, u64(2))
	k3, s3 := add(&h, t_plane_at(300), Body{units = 1}, "next", false)
	testing.expect_value(t, s3, Status.Ok)
	testing.expect_value(t, k3.serial, u64(3))
	testing.expect_value(t, remove(&h, k3), Status.Ok)
	live_epoch := epoch_after
	// Every corruption below is rejected with the live epoch, keys and
	// texts untouched; each mutation is restored before the next case.
	snap.version = 2
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.version = 1
	ep, _ := current_epoch(&h)
	testing.expect_value(t, ep, live_epoch)
	snap.docs[1].serial = snap.docs[0].serial
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.docs[1].serial = k1.serial
	ep, _ = current_epoch(&h)
	testing.expect_value(t, ep, live_epoch)
	snap.docs[0].serial = 9999
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.docs[0].serial = k2.serial
	snap.docs[0].serial = 0
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.docs[0].serial = k2.serial
	saved_plane_serial := snap.space_snap.planes[0].serial
	snap.space_snap.planes[0].serial = 9999
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.space_snap.planes[0].serial = saved_plane_serial
	snap.docs[0].body.units = 0
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.docs[0].body = body2
	ep, _ = current_epoch(&h)
	testing.expect_value(t, ep, live_epoch)
	// Invalid UTF-8 in a doc row (owned clone, restored afterwards).
	saved_text := snap.docs[0].text
	cloned, cerr := strings.clone("\xff", context.allocator)
	testing.expect(t, cerr == nil && len(cloned) == 1, "invalid utf8 fixture cloned")
	snap.docs[0].text = cloned
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.docs[0].text = saved_text
	delete(cloned, context.allocator)
	ep, _ = current_epoch(&h)
	testing.expect_value(t, ep, live_epoch)
	lt, _ := committed_text(&h, nk1)
	testing.expect_value(t, lt, "alpha")
	// Over-capacity candidate into a smaller host is Full and publishes
	// nothing there.
	small_h: Host
	testing.expect_value(t, init(&small_h, context.allocator, Capacities{planes = 1, links = 4, spans = 8}, t_cam(), vp, style), Status.Ok)
	testing.expect_value(t, load(&small_h, &snap), Status.Full)
	small_live, _, _ := counts(&small_h)
	testing.expect_value(t, small_live, 0)
	testing.expect_value(t, close(&small_h), Status.Ok)
	ep, _ = current_epoch(&h)
	testing.expect_value(t, ep, live_epoch)
	// Destroying a snapshot twice is safe (second call sees a zeroed shell).
	snap2, sst2 := save(&h, context.allocator)
	testing.expect_value(t, sst2, Status.Ok)
	snapshot_destroy(&snap2)
	snapshot_destroy(&snap2)
}

t_map_host :: proc(t: ^testing.T, h: ^Host) -> bool {
	style, sok := t_style(t)
	if !sok {
		return false
	}
	vp := space.Viewport{width = 1600, height = 1000}
	cam := t_cam()
	cam.distance = 1000
	return testing.expect_value(t, init(h, context.allocator, Capacities{planes = 8, links = 8, spans = 16}, cam, vp, style), Status.Ok)
}

@(test)
test_independent_map_derived_and_history :: proc(t: ^testing.T) {
	h: Host
	if !t_map_host(t, &h) {
		return
	}
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	root, s1 := map_add(&m, {}, "root", false)
	child, s2 := map_add(&m, root, "child", false)
	grand, s3 := map_add(&m, child, "grand", false)
	sib, s4 := map_add(&m, root, "sib", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	testing.expect_value(t, s4, Status.Ok)
	// A second root and a stale parent are rejected with no orphan plane.
	_, rs := map_add(&m, {}, "second root", false)
	testing.expect_value(t, rs, Status.Invalid)
	_, ss := map_add(&m, Key{epoch = root.epoch + 1, serial = child.serial}, "x", false)
	testing.expect_value(t, ss, Status.Stale)
	mc, _ := map_count(&m)
	testing.expect_value(t, mc, 4)
	live_n, _, _ := counts(&h)
	testing.expect_value(t, live_n, 4)
	// Deterministic placement from the design: root at the origin, each
	// level +320 in X, siblings on a radius-140 circle in YZ at the
	// golden angle 2.39996322972865332 per sibling index.
	rn, _ := map_node(&m, root)
	testing.expect(t, rn.centre == space.Vec3{0, 0, 0} && rn.parent == 0, "root seeded at origin")
	cn, _ := map_node(&m, child)
	testing.expect(t, cn.centre == space.Vec3{320, 140, 0}, "first child placement exact")
	gn, _ := map_node(&m, grand)
	testing.expect(t, gn.centre == space.Vec3{640, 280, 0}, "grandchild placement exact")
	sn, _ := map_node(&m, sib)
	ga := 2.39996322972865332
	testing.expect(t, t_close(sn.centre.x, 320, 1e-9) && t_close(sn.centre.y, 140 * math.cos(ga), 1e-9) && t_close(sn.centre.z, 140 * math.sin(ga), 1e-9), "second sibling golden-angle placement")
	// Derived connector for a visible child: ID = child serial, anchors
	// parent (1, .5) -> child (0, .5), tangents (dx/2, 0, 0), one style.
	conn_of := proc(hh: ^Host, id: u64) -> (space.Connector, bool) {
		n, _ := connector_count(hh)
		for i in 0 ..< n {
			c, cok := connector_at(hh, i)
			if cok && c.id == id {
				return c, true
			}
		}
		return {}, false
	}
	cc, _ := connector_count(&h)
	testing.expect_value(t, cc, 3)
	conn, cok := conn_of(&h, child.serial)
	testing.expect(t, cok, "child connector present")
	testing.expect(t, u64(conn.from.handle) == root.serial && u64(conn.to.handle) == child.serial, "connector endpoints are parent and child")
	testing.expect(t, conn.from.u == 1 && conn.from.v == 0.5 && conn.to.u == 0 && conn.to.v == 0.5, "connector anchors")
	testing.expect(t, conn.kind == .Cubic && conn.stroke_width == 1 && conn.color == [4]f64{1, 1, 1, 1}, "connector style")
	testing.expect(t, conn.tangent0 == space.Vec3{160, 0, 0} && conn.tangent1 == space.Vec3{160, 0, 0}, "connector tangents are dx/2")
	// Moving a node re-derives its connector tangent from the new centre.
	testing.expect_value(t, map_move(&m, child, space.Vec3{500, 40, -10}), Status.Ok)
	conn2, _ := conn_of(&h, child.serial)
	testing.expect(t, conn2.tangent0 == space.Vec3{250, 0, 0}, "tangent follows moved centre")
	cp, _ := get_plane(&h, child)
	testing.expect(t, cp.centre == space.Vec3{500, 40, -10}, "moved plane centre")
	// Collapse hides strict descendants in place (root stays), and the
	// derived connector list empties; expand restores both.
	testing.expect_value(t, map_collapse(&m, root, true), Status.Ok)
	descendants := [3]Key{child, grand, sib}
	for key in descendants {
		pl, _ := get_plane(&h, key)
		testing.expect(t, !pl.visible, "descendant hidden by root collapse")
	}
	rp, _ := get_plane(&h, root)
	testing.expect(t, rp.visible, "collapsed node itself stays visible")
	cc0, _ := connector_count(&h)
	testing.expect_value(t, cc0, 0)
	testing.expect_value(t, map_collapse(&m, root, false), Status.Ok)
	cc3, _ := connector_count(&h)
	testing.expect_value(t, cc3, 3)
	// Collapsing an interior node hides only its own subtree.
	testing.expect_value(t, map_collapse(&m, child, true), Status.Ok)
	gp, _ := get_plane(&h, grand)
	testing.expect(t, !gp.visible, "grandchild hidden by child collapse")
	sp2, _ := get_plane(&h, sib)
	testing.expect(t, sp2.visible, "sibling unaffected by child collapse")
	cc2, _ := connector_count(&h)
	testing.expect_value(t, cc2, 2)
	testing.expect_value(t, map_collapse(&m, child, false), Status.Ok)
	// Relink rejections leave parent, centres and connectors untouched:
	// self-parent, descendant-as-parent cycle, relinking the root, and
	// a stale new parent.
	cc_before, _ := connector_count(&h)
	testing.expect_value(t, map_relink(&m, grand, grand), Status.Invalid)
	testing.expect_value(t, map_relink(&m, child, grand), Status.Invalid)
	testing.expect_value(t, map_relink(&m, root, sib), Status.Invalid)
	testing.expect_value(t, map_relink(&m, grand, Key{epoch = grand.epoch + 1, serial = sib.serial}), Status.Stale)
	gn2, _ := map_node(&m, grand)
	testing.expect_value(t, gn2.parent, child.serial)
	testing.expect(t, gn2.centre == gn.centre, "failed relinks leave centres untouched")
	cc_after, _ := connector_count(&h)
	testing.expect_value(t, cc_after, cc_before)
	gplane, _ := get_plane(&h, grand)
	testing.expect(t, gplane.centre == gn.centre, "failed relinks leave planes untouched")
	// A legal relink re-derives the connector from the new parent.
	testing.expect_value(t, map_relink(&m, grand, sib), Status.Ok)
	gn3, _ := map_node(&m, grand)
	testing.expect_value(t, gn3.parent, sib.serial)
	gconn, gok := conn_of(&h, grand.serial)
	testing.expect(t, gok && u64(gconn.from.handle) == sib.serial, "relinked connector starts at new parent")
	// Graph undo/redo never touches panel text: edit first, then walk
	// the relink backwards and forwards with the edit intact throughout.
	testing.expect_value(t, focus(&h, grand), Status.Ok)
	testing.expect_value(t, input(&h, grand, re.Event{kind = .Insert, text = "!"}), Status.Ok)
	gtext, _ := committed_text(&h, grand)
	testing.expect(t, strings.contains(gtext, "!"), "text edit landed before graph undo")
	testing.expect_value(t, map_undo(&m), Status.Ok)
	gn4, _ := map_node(&m, grand)
	testing.expect_value(t, gn4.parent, child.serial)
	gtext2, _ := committed_text(&h, grand)
	testing.expect_value(t, gtext2, gtext)
	testing.expect_value(t, map_redo(&m), Status.Ok)
	gn5, _ := map_node(&m, grand)
	testing.expect_value(t, gn5.parent, sib.serial)
	// A new graph edit clears the redo stack.
	testing.expect_value(t, map_undo(&m), Status.Ok)
	testing.expect_value(t, map_move(&m, sib, space.Vec3{900, 0, 0}), Status.Ok)
	testing.expect_value(t, map_redo(&m), Status.Invalid)
	sn2, _ := map_node(&m, sib)
	testing.expect(t, sn2.centre == space.Vec3{900, 0, 0}, "move after undo applied")
	// Undoing that move restores both the node record and the plane.
	testing.expect_value(t, map_undo(&m), Status.Ok)
	sn3, _ := map_node(&m, sib)
	testing.expect(t, sn3.centre == sn.centre, "graph undo restores centre")
	splane, _ := get_plane(&h, sib)
	testing.expect(t, splane.centre == sn.centre, "graph undo restores plane centre")
}

@(test)
test_independent_map_snapshot_counterexamples :: proc(t: ^testing.T) {
	h: Host
	if !t_map_host(t, &h) {
		return
	}
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	root, s1 := map_add(&m, {}, "root", false)
	child, s2 := map_add(&m, root, "child", false)
	grand, s3 := map_add(&m, child, "grand", false)
	sib, s4 := map_add(&m, root, "sib", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	testing.expect_value(t, s4, Status.Ok)
	testing.expect_value(t, map_move(&m, sib, space.Vec3{700, 50, 0}), Status.Ok)
	snap, sst := map_save(&m, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer map_snapshot_destroy(&snap)
	epoch0, _ := current_epoch(&h)
	cc0, _ := connector_count(&h)
	testing.expect(t, len(snap.nodes) == 4 && len(snap.host_snap.space_snap.connectors) == 3, "map snapshot shape")
	find_node := proc(snap: ^Map_Snapshot, serial: u64) -> int {
		for nd, i in snap.nodes {
			if nd.serial == serial {
				return i
			}
		}
		return -1
	}
	live_ok := proc(t: ^testing.T, h: ^Host, m: ^Map, root: Key, epoch: u64, cc: int) {
		ep, _ := current_epoch(h)
		testing.expect(t, ep == epoch, "live epoch unchanged after rejection")
		_, gst := get_plane(h, root)
		testing.expect(t, gst == .Ok, "live key still valid after rejection")
		txt, _ := committed_text(h, root)
		testing.expect(t, txt == "root", "live text unchanged after rejection")
		got_cc, _ := connector_count(h)
		testing.expect(t, got_cc == cc, "live connectors unchanged after rejection")
		mc, _ := map_count(m)
		testing.expect(t, mc == 4, "live graph unchanged after rejection")
	}
	gi := find_node(&snap, grand.serial)
	testing.expect(t, gi >= 0, "grandchild node in snapshot")
	// Duplicate node serials report Duplicate (not generic Invalid).
	saved_serial := snap.nodes[gi].serial
	snap.nodes[gi].serial = snap.nodes[0].serial
	testing.expect_value(t, map_load(&m, &snap), Status.Duplicate)
	snap.nodes[gi].serial = saved_serial
	live_ok(t, &h, &m, root, epoch0, cc0)
	// Two roots.
	saved_parent := snap.nodes[gi].parent
	snap.nodes[gi].parent = 0
	testing.expect_value(t, map_load(&m, &snap), Status.Invalid)
	snap.nodes[gi].parent = saved_parent
	live_ok(t, &h, &m, root, epoch0, cc0)
	// Dangling parent.
	snap.nodes[gi].parent = 9999
	testing.expect_value(t, map_load(&m, &snap), Status.Invalid)
	snap.nodes[gi].parent = saved_parent
	live_ok(t, &h, &m, root, epoch0, cc0)
	// Centre mismatch against the saved plane.
	snap.nodes[gi].centre.x += 1
	testing.expect_value(t, map_load(&m, &snap), Status.Invalid)
	snap.nodes[gi].centre.x -= 1
	live_ok(t, &h, &m, root, epoch0, cc0)
	// Connector id and tangent tampering break the exact derived list.
	saved_cid := snap.host_snap.space_snap.connectors[0].id
	snap.host_snap.space_snap.connectors[0].id = 424242
	testing.expect_value(t, map_load(&m, &snap), Status.Invalid)
	snap.host_snap.space_snap.connectors[0].id = saved_cid
	snap.host_snap.space_snap.connectors[0].tangent0.x += 1
	testing.expect_value(t, map_load(&m, &snap), Status.Invalid)
	snap.host_snap.space_snap.connectors[0].tangent0.x -= 1
	live_ok(t, &h, &m, root, epoch0, cc0)
	// Visibility mismatch against the derived visibility.
	pi := -1
	for sp, i in snap.host_snap.space_snap.planes {
		if sp.serial == child.serial {
			pi = i
		}
	}
	testing.expect(t, pi >= 0, "child plane in snapshot")
	snap.host_snap.space_snap.planes[pi].plane.visible = false
	testing.expect_value(t, map_load(&m, &snap), Status.Invalid)
	snap.host_snap.space_snap.planes[pi].plane.visible = true
	live_ok(t, &h, &m, root, epoch0, cc0)
	// Unknown node serial breaks the bijection with the host docs.
	saved_node0 := snap.nodes[0].serial
	snap.nodes[0].serial = 9999
	testing.expect_value(t, map_load(&m, &snap), Status.Invalid)
	snap.nodes[0].serial = saved_node0
	snap.version = 99
	testing.expect_value(t, map_load(&m, &snap), Status.Invalid)
	snap.version = 1
	snap.host_snap.version = 99
	testing.expect_value(t, map_load(&m, &snap), Status.Invalid)
	snap.host_snap.version = 1
	live_ok(t, &h, &m, root, epoch0, cc0)
	// The pristine snapshot loads: epoch advances once, old keys are
	// stale, graph records survive by serial, and history is cleared.
	testing.expect_value(t, map_load(&m, &snap), Status.Ok)
	ep2, _ := current_epoch(&h)
	testing.expect_value(t, ep2, epoch0 + 1)
	_, old_st := get_plane(&h, root)
	testing.expect_value(t, old_st, Status.Stale)
	new_root, nst := map_key(&m, root.serial)
	testing.expect_value(t, nst, Status.Ok)
	rt, _ := committed_text(&h, new_root)
	testing.expect_value(t, rt, "root")
	new_grand, _ := map_key(&m, grand.serial)
	gnd, _ := map_node(&m, new_grand)
	testing.expect_value(t, gnd.parent, child.serial)
	new_sib, _ := map_key(&m, sib.serial)
	snd, _ := map_node(&m, new_sib)
	testing.expect(t, snd.centre == space.Vec3{700, 50, 0}, "moved centre survives reopen")
	testing.expect_value(t, map_undo(&m), Status.Invalid)
	testing.expect_value(t, map_redo(&m), Status.Invalid)
	// Destroying a map snapshot twice is safe.
	snap2, sst2 := map_save(&m, context.allocator)
	testing.expect_value(t, sst2, Status.Ok)
	map_snapshot_destroy(&snap2)
	map_snapshot_destroy(&snap2)
}

@(test)
test_independent_map_capacity_bounded_history :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 1600, height = 1000}
	cam := t_cam()
	cam.distance = 1000
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 3, links = 8, spans = 8}, cam, vp, style), Status.Ok)
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 1), Status.Ok)
	defer map_destroy(&m)
	testing.expect_value(t, map_undo(&m), Status.Invalid)
	testing.expect_value(t, map_redo(&m), Status.Invalid)
	root, s1 := map_add(&m, {}, "root", false)
	child, s2 := map_add(&m, root, "child", false)
	sib, s3 := map_add(&m, root, "sib", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	// The host plane capacity binds first: the fourth add is Full and
	// publishes neither a plane nor a graph node.
	_, s4 := map_add(&m, root, "overflow", false)
	testing.expect_value(t, s4, Status.Full)
	mc, _ := map_count(&m)
	testing.expect_value(t, mc, 3)
	live_n, _, _ := counts(&h)
	testing.expect_value(t, live_n, 3)
	// History capacity 1: the first edit fills it; the next edit is
	// rejected Full before any mutation (centre and visibility intact).
	testing.expect_value(t, map_collapse(&m, root, true), Status.Ok)
	testing.expect_value(t, map_collapse(&m, root, false), Status.Full)
	rn, _ := map_node(&m, root)
	testing.expect(t, rn.collapsed, "rejected collapse leaves flag untouched")
	cn_before, _ := map_node(&m, child)
	testing.expect_value(t, map_move(&m, child, space.Vec3{999, 0, 0}), Status.Full)
	cn_after, _ := map_node(&m, child)
	testing.expect(t, cn_after.centre == cn_before.centre, "rejected move leaves centre untouched")
	testing.expect_value(t, map_relink(&m, child, sib), Status.Full)
	cn_after2, _ := map_node(&m, child)
	testing.expect_value(t, cn_after2.parent, root.serial)
	// The single history entry still undoes and redoes cleanly.
	testing.expect_value(t, map_undo(&m), Status.Ok)
	rn2, _ := map_node(&m, root)
	testing.expect(t, !rn2.collapsed, "undo expand state restored")
	cp, _ := get_plane(&h, child)
	testing.expect(t, cp.visible, "undo makes child visible again")
	testing.expect_value(t, map_redo(&m), Status.Ok)
	rn3, _ := map_node(&m, root)
	testing.expect(t, rn3.collapsed, "redo re-collapses")
	_ = sib
}

attempt_map_sweep :: proc(fail_at: int, style: re.Style) -> bool {
	state := Fail_State{backing = context.allocator, fail_at = fail_at}
	alloc := fail_allocator(&state)
	h: Host
	vp := space.Viewport{width = 1600, height = 1000}
	cam := t_cam()
	cam.distance = 1000
	if init(&h, alloc, Capacities{planes = 4, links = 4, spans = 16}, cam, vp, style) != .Ok {
		close(&h)
		return false
	}
	m: Map
	if map_init(&m, &h, alloc, 4, 4) != .Ok {
		close(&h)
		return false
	}
	root, r_st := map_add(&m, {}, "root text", false)
	if r_st != .Ok {
		map_destroy(&m)
		close(&h)
		return false
	}
	if _, c_st := map_add(&m, root, "child text", false); c_st != .Ok {
		map_destroy(&m)
		close(&h)
		return false
	}
	snap, sst := map_save(&m, alloc)
	if sst != .Ok {
		map_destroy(&m)
		close(&h)
		return false
	}
	ok := map_load(&m, &snap) == .Ok
	map_snapshot_destroy(&snap)
	map_destroy(&m)
	close(&h)
	return ok
}

@(test)
test_independent_allocation_map_sweep :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	succeeded := false
	for fail_at in 1 ..< 1200 {
		if attempt_map_sweep(fail_at, style) {
			succeeded = true
			break
		}
	}
	// Injected failures unwind through init, map_init, map_add, save and
	// staged load with no leak (bad-memory tracking fails the run on a
	// leak or double free), and a clean retry succeeds afterwards.
	testing.expect(t, succeeded, "map allocation sweep eventually succeeds")
	testing.expect(t, attempt_map_sweep(0, style), "clean retry after map allocation sweep")
}

@(test)
test_independent_overlap_padding_and_outside_drag :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	long_front, rerr := strings.repeat("frontline\n", 12, context.temp_allocator)
	testing.expect(t, rerr == nil, "front text fixture")
	back_plane := space.Plane{centre = {0, 0, 0}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
	front_plane := space.Plane{centre = {40, 0, 10}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
	long_back, berr := strings.repeat("backline\n", 12, context.temp_allocator)
	testing.expect(t, berr == nil, "back text fixture")
	kback, sback := add(&h, back_plane, Body{units = 1}, long_back, false)
	kfront, sfront := add(&h, front_plane, Body{left = 20, top = 20, right = 20, bottom = 20, units = 1}, long_front, false)
	testing.expect_value(t, sback, Status.Ok)
	testing.expect_value(t, sfront, Status.Ok)
	// Derive the foremost plane from displayed paint (back-to-front, so
	// the later of the pair wins), as space.pick scans paint in reverse.
	recs := make([]space.Plane_Record, 4, context.temp_allocator)
	paints := make([]space.Handle, 4, context.temp_allocator)
	spans := make([]space.Connector_Span, 4, context.temp_allocator)
	works := make([]Work_Item, 4, context.temp_allocator)
	fr, fst := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst, Status.Ok)
	front_key := kback
	back_key := kfront
	for hd in fr.paint {
		if u64(hd) == kfront.serial {
			front_key = kfront
			back_key = kback
		} else if u64(hd) == kback.serial {
			front_key = kback
			back_key = kfront
		}
	}
	// Padding: the point is inside the front plane and inside the back
	// body, but in the front body's left inset. It must Miss without
	// clicking through to the back plane.
	pad_pt := client_of_t(t, &h, front_key, -10, 10)
	_, bst := panel_point(&h, back_key, pad_pt)
	testing.expect_value(t, bst, Status.Ok)
	testing.expect_value(t, down(&h, pad_pt, 1), Status.Miss)
	inter0, _ := interaction(&h)
	testing.expect_value(t, inter0.focus.serial, u64(0))
	// A body hit in the overlap focuses and captures the foremost plane.
	hit_pt := client_of_t(t, &h, front_key, 30, 10)
	testing.expect_value(t, down(&h, hit_pt, 1), Status.Ok)
	inter1, _ := interaction(&h)
	testing.expect(t, inter1.focus.serial == front_key.serial && inter1.owner.serial == front_key.serial && inter1.pointer == 1, "foremost plane focused and captured")
	// A second primary down while captured is Busy and changes nothing.
	testing.expect_value(t, down(&h, hit_pt, 2), Status.Busy)
	inter2, _ := interaction(&h)
	testing.expect(t, inter2.owner.serial == front_key.serial && inter2.pointer == 1, "busy second down leaves capture untouched")
	// Drag inside, then outside the viewport and plane: the captured
	// drag uses the unrestricted inverse map and never repicks.
	inside_pt := client_of_t(t, &h, front_key, 90, 10)
	testing.expect_value(t, drag(&h, inside_pt, 1), Status.Ok)
	doc_in, _ := document(&h, front_key)
	sel_in := doc_in.selection
	testing.expect(t, sel_in.from != sel_in.to, "inside drag produced a selection")
	testing.expect_value(t, drag(&h, space.Vec2{1200, 900}, 2), Status.Wrong_Pointer)
	doc_wrong, _ := document(&h, front_key)
	testing.expect(t, doc_wrong.selection == sel_in, "wrong-pointer drag leaves selection untouched")
	testing.expect_value(t, drag(&h, space.Vec2{1200, 900}, 1), Status.Ok)
	doc_out, _ := document(&h, front_key)
	sel_hi_in := max(sel_in.from, sel_in.to)
	sel_hi_out := max(doc_out.selection.from, doc_out.selection.to)
	testing.expect(t, sel_hi_out == sel_hi_in, "outside drag forwards unrestricted coordinates and the panel retains the out-of-clip selection")
	inter3, _ := interaction(&h)
	testing.expect(t, inter3.owner.serial == front_key.serial && inter3.focus.serial == front_key.serial, "outside drag keeps capture and focus on the foremost plane")
	testing.expect_value(t, up(&h, 2), Status.Wrong_Pointer)
	inter4, _ := interaction(&h)
	testing.expect_value(t, inter4.owner.serial, front_key.serial)
	testing.expect_value(t, up(&h, 1), Status.Ok)
	testing.expect_value(t, drag(&h, inside_pt, 1), Status.Wrong_Pointer)
	testing.expect_value(t, up(&h, 1), Status.Wrong_Pointer)
	// A point covered only by the back plane still routes to the back.
	testing.expect_value(t, blur(&h), Status.Ok)
	back_only_pt := client_of_t(t, &h, back_key, 10, 10)
	testing.expect_value(t, down(&h, back_only_pt, 5), Status.Ok)
	inter5, _ := interaction(&h)
	testing.expect_value(t, inter5.focus.serial, back_key.serial)
	testing.expect_value(t, up(&h, 5), Status.Ok)
}

@(test)
test_independent_connectors_and_init_rejection :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	vp := space.Viewport{width = 800, height = 600}
	// Negative capacities, a nil allocator and a degenerate style are
	// Invalid before any allocation, leaving each zero host safe to close.
	bad_caps := [3]Capacities{{planes = -1, links = 0, spans = 0}, {planes = 1, links = -1, spans = 0}, {planes = 1, links = 0, spans = -1}}
	for caps in bad_caps {
		hh: Host
		testing.expect_value(t, init(&hh, context.allocator, caps, t_cam(), vp, style), Status.Invalid)
		_, _, cst := counts(&hh)
		testing.expect_value(t, cst, Status.Closed)
		testing.expect_value(t, close(&hh), Status.Ok)
	}
	h_nil: Host
	testing.expect_value(t, init(&h_nil, runtime.Allocator{}, Capacities{planes = 1}, t_cam(), vp, style), Status.Invalid)
	testing.expect_value(t, close(&h_nil), Status.Ok)
	bad_style := style
	bad_style.font.size = 0
	h_style: Host
	testing.expect_value(t, init(&h_style, context.allocator, Capacities{planes = 1}, t_cam(), vp, bad_style), Status.Invalid)
	testing.expect_value(t, close(&h_style), Status.Ok)
	// A valid host reports its exact capacities, then connector lists are
	// validated as a whole: rejections publish nothing.
	h: Host
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 1, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	caps_got, capst := capacities_of(&h)
	testing.expect_value(t, capst, Status.Ok)
	testing.expect(t, caps_got == Capacities{planes = 2, links = 1, spans = 4}, "capacities reported exactly")
	k1, s1 := add(&h, t_plane_at(-150), Body{units = 1}, "one", false)
	k2, s2 := add(&h, t_plane_at(150), Body{units = 1}, "two", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	good := Connector {
		id = 7,
		from = host_element_anchor(k1, 1, 0.5),
		to = host_element_anchor(k2, 0, 0.5),
		kind = .Cubic,
		tangent0 = {160, 0, 0},
		tangent1 = {160, 0, 0},
		stroke_width = 1,
		color = {1, 1, 1, 1},
	}
	one := [1]Connector{good}
	testing.expect_value(t, set_connectors(&h, one[:]), Status.Ok)
	cn, _ := connector_count(&h)
	testing.expect_value(t, cn, 1)
	got_conn, cok := connector_at(&h, 0)
	testing.expect(t, cok && got_conn.id == 7 && got_conn.kind == .Cubic, "connector published")
	testing.expect(t, u64(got_conn.from.handle) == k1.serial && u64(got_conn.to.handle) == k2.serial, "connector endpoints preserved")
	testing.expect(t, got_conn.from.u == 1 && got_conn.to.u == 0 && got_conn.tangent0 == space.Vec3{160, 0, 0} && got_conn.stroke_width == 1, "connector shape preserved")
	// Duplicate ids are Duplicate (checked before capacity), a dangling
	// element anchor is Stale, an over-capacity list is Full, and a
	// malformed shape (zero stroke, zero id) is Invalid. Each rejection
	// leaves the published connector intact.
	two_same := [2]Connector{good, good}
	testing.expect_value(t, set_connectors(&h, two_same[:]), Status.Duplicate)
	stale_conn := good
	stale_conn.id = 8
	stale_conn.to = host_element_anchor(Key{epoch = k2.epoch, serial = 9999}, 0, 0.5)
	one_stale := [1]Connector{stale_conn}
	testing.expect_value(t, set_connectors(&h, one_stale[:]), Status.Stale)
	other := good
	other.id = 9
	two_distinct := [2]Connector{good, other}
	testing.expect_value(t, set_connectors(&h, two_distinct[:]), Status.Full)
	bad_shape := good
	bad_shape.id = 10
	bad_shape.stroke_width = 0
	one_bad := [1]Connector{bad_shape}
	testing.expect_value(t, set_connectors(&h, one_bad[:]), Status.Invalid)
	bad_shape.stroke_width = 1
	bad_shape.id = 0
	one_bad[0] = bad_shape
	testing.expect_value(t, set_connectors(&h, one_bad[:]), Status.Invalid)
	cn2, _ := connector_count(&h)
	testing.expect_value(t, cn2, 1)
	still, _ := connector_at(&h, 0)
	testing.expect_value(t, still.id, u64(7))
	// An empty list clears the connectors, and a closed host is Closed.
	testing.expect_value(t, set_connectors(&h, one[:0]), Status.Ok)
	cn3, _ := connector_count(&h)
	testing.expect_value(t, cn3, 0)
	_, cok3 := connector_at(&h, 0)
	testing.expect(t, !cok3, "no connector at index 0 after clear")
	testing.expect_value(t, close(&h), Status.Ok)
	testing.expect_value(t, set_connectors(&h, one[:]), Status.Closed)
}

@(test)
test_independent_edgeon_depth_hidden_and_camera_rejection :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	// Edge-on plane: rotated 90 degrees about Y, degenerate to the
	// camera. It can be added, but neither mapping direction answers and
	// a down at the viewport centre misses with focus untouched.
	s2 := math.sqrt(0.5)
	edge_plane := space.Plane{centre = {0, 0, 0}, orientation = {0, s2, 0, s2}, width = 200, height = 100, scale = 1, visible = true, billboard = false}
	kedge, sedge := add(&h, edge_plane, Body{units = 1}, "edge", false)
	testing.expect_value(t, sedge, Status.Ok)
	knorm, snorm := add(&h, t_plane_at(-350), Body{units = 1}, "normal", false)
	testing.expect_value(t, snorm, Status.Ok)
	_, ect := client_point(&h, kedge, space.Vec2{10, 10})
	testing.expect_value(t, ect, Status.Miss)
	_, ept := panel_point(&h, kedge, space.Vec2{400, 300})
	testing.expect_value(t, ept, Status.Miss)
	testing.expect_value(t, down(&h, space.Vec2{400, 300}, 1), Status.Miss)
	inter_e, _ := interaction(&h)
	testing.expect_value(t, inter_e.focus.serial, u64(0))
	// Depth-rejected plane behind the camera has no mapper.
	deep_plane := space.Plane{centre = {-350, 0, 500}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
	kdeep, sdeep := add(&h, deep_plane, Body{units = 1}, "deep", false)
	testing.expect_value(t, sdeep, Status.Ok)
	_, dct := client_point(&h, kdeep, space.Vec2{10, 10})
	testing.expect_value(t, dct, Status.Miss)
	// A hidden plane reports Hidden from both mapping directions.
	testing.expect_value(t, set_visible(&h, knorm, false), Status.Ok)
	_, hct := client_point(&h, knorm, space.Vec2{10, 10})
	testing.expect_value(t, hct, Status.Hidden)
	_, hpt := panel_point(&h, knorm, space.Vec2{50, 50})
	testing.expect_value(t, hpt, Status.Hidden)
	testing.expect_value(t, set_visible(&h, knorm, true), Status.Ok)
	_, oct := client_point(&h, knorm, space.Vec2{10, 10})
	testing.expect_value(t, oct, Status.Ok)
	// Camera rejections: zero/NaN zoom factors, NaN orbit and a NaN
	// set_camera are Invalid with the camera untouched; a valid zoom
	// doubles the distance exactly and pitch clamps at +89 degrees.
	cam_of := proc(hh: ^Host) -> space.Camera {
		c, _ := camera(hh)
		return c
	}
	cam0 := cam_of(&h)
	testing.expect_value(t, zoom(&h, 0), Status.Invalid)
	testing.expect_value(t, zoom(&h, math.nan_f64()), Status.Invalid)
	testing.expect(t, cam_of(&h) == cam0, "rejected zoom leaves camera unchanged")
	testing.expect_value(t, zoom(&h, 2), Status.Ok)
	testing.expect(t, cam_of(&h).distance == 600, "zoom by 2 doubles distance exactly")
	cam1 := cam_of(&h)
	testing.expect_value(t, orbit(&h, math.nan_f64(), 0), Status.Invalid)
	testing.expect(t, cam_of(&h) == cam1, "rejected orbit leaves camera unchanged")
	testing.expect_value(t, orbit(&h, 0, 500), Status.Ok)
	testing.expect(t, cam_of(&h).pitch_deg == 89, "pitch clamps at 89 degrees")
	pt_before, pstb := client_point(&h, knorm, space.Vec2{10, 10})
	testing.expect_value(t, pstb, Status.Ok)
	testing.expect_value(t, resize(&h, space.Viewport{width = 0, height = 600}), Status.Invalid)
	pt_after, psta := client_point(&h, knorm, space.Vec2{10, 10})
	testing.expect_value(t, psta, Status.Ok)
	testing.expect(t, pt_after == pt_before, "rejected resize leaves viewport mapping unchanged")
	bad_cam := cam1
	bad_cam.distance = math.nan_f64()
	cam2 := cam_of(&h)
	testing.expect_value(t, set_camera(&h, bad_cam), Status.Invalid)
	testing.expect(t, cam_of(&h) == cam2, "rejected set_camera leaves camera unchanged")
}

@(test)
test_independent_scrolled_geometry_and_panel_history :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	// Long document so the second line stays visible after a small
	// scroll. The fixture has scale 1, units 1, focal 300 at distance
	// 300, so one panel point of scroll is exactly one client point:
	// the selection quad must move up by the scroll delta, applied once.
	long_text, terr := strings.repeat("line one\nline two words here\n", 20, context.temp_allocator)
	testing.expect(t, terr == nil, "scrolled text fixture")
	plane := space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
	k1, s1 := add(&h, plane, Body{units = 1}, long_text, false)
	kro, sro := add(&h, t_plane_at(350), Body{units = 1}, "readonly", true)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, sro, Status.Ok)
	recs := make([]space.Plane_Record, 4, context.temp_allocator)
	paints := make([]space.Handle, 4, context.temp_allocator)
	spans := make([]space.Connector_Span, 4, context.temp_allocator)
	works := make([]Work_Item, 4, context.temp_allocator)
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	line2 := rc.Optional_Range{true, rc.UTF16_Range{9, 14}}
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Select, target = line2}), Status.Ok)
	fr1, fst1 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst1, Status.Ok)
	sel1 := make([]Quad, 4, context.temp_allocator)
	geo1, gst1 := geometry(&h, k1, fr1.token, sel1, nil)
	testing.expect_value(t, gst1, Status.Ok)
	testing.expect(t, geo1.selection_count >= 1, "selection quad before scroll")
	doc1, _ := document(&h, k1)
	wheel_pt := client_of_t(t, &h, k1, 10, 10)
	testing.expect_value(t, wheel(&h, wheel_pt, -8, true, {}), Status.Ok)
	doc2, _ := document(&h, k1)
	testing.expect(t, doc2.scroll_y > doc1.scroll_y, "wheel scrolled the panel")
	fr2, fst2 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst2, Status.Ok)
	sel2 := make([]Quad, 4, context.temp_allocator)
	geo2, gst2 := geometry(&h, k1, fr2.token, sel2, nil)
	testing.expect_value(t, gst2, Status.Ok)
	testing.expect(t, geo2.selection_count >= 1, "selection quad after scroll")
	shift := sel1[0].min.y - sel2[0].min.y
	delta := doc2.scroll_y - doc1.scroll_y
	testing.expect(t, shift > 0, "scrolled selection moves up in client space")
	testing.expect(t, abs(shift - delta) <= 1e-3, "selection shift equals the scroll delta applied exactly once")
	// panel_history spells command-Z / shifted command-Z through the
	// public input path: undo removes the insert, redo restores it, and
	// a read-only panel denies both.
	before_clone, cerr := strings.clone(doc2.committed, context.temp_allocator)
	testing.expect(t, cerr == nil, "clone committed before insert")
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Insert, text = "!"}), Status.Ok)
	with_bang, _ := committed_text(&h, k1)
	testing.expect(t, with_bang != before_clone && strings.contains(with_bang, "!"), "insert landed")
	testing.expect_value(t, panel_history(&h, k1, false), Status.Ok)
	undone, _ := committed_text(&h, k1)
	testing.expect_value(t, undone, before_clone)
	testing.expect_value(t, panel_history(&h, k1, true), Status.Ok)
	redone, _ := committed_text(&h, k1)
	testing.expect_value(t, redone, with_bang)
	testing.expect_value(t, focus(&h, kro), Status.Ok)
	testing.expect_value(t, panel_history(&h, kro, false), Status.Read_Only)
	testing.expect_value(t, panel_history(&h, kro, true), Status.Read_Only)
}

// Test-local quaternion rotation (v' = v + w*t + q_xyz x t with
// t = 2 * q_xyz x v) and plane-world oracle, written from the design
// mapping rather than by calling into space: a consistent-but-wrong
// rotation convention in production would pass a round trip yet fail
// these forward witnesses.
t_rot :: proc(q: space.Quat, v: space.Vec3) -> space.Vec3 {
	cx := q.y * v.z - q.z * v.y
	cy := q.z * v.x - q.x * v.z
	cz := q.x * v.y - q.y * v.x
	tx, ty, tz := 2 * cx, 2 * cy, 2 * cz
	dx := q.y * tz - q.z * ty
	dy := q.z * tx - q.x * tz
	dz := q.x * ty - q.y * tx
	return space.Vec3{v.x + q.w * tx + dx, v.y + q.w * ty + dy, v.z + q.w * tz + dz}
}

t_plane_world :: proc(plane: space.Plane, body: Body, pt: space.Vec2) -> space.Vec3 {
	local_x := pt.x * body.units + body.left
	local_y := pt.y * body.units + body.top
	// Body-local y is top-origin; plane-local y is bottom-origin
	// (y-up), so the in-plane Y offset flips before rotation. The
	// design witnesses pin this: panel (20,16) on the 200x120 plane
	// has top-origin offset (-120,-60) and plane offset (-120,60).
	off := space.Vec3{(local_x - plane.width / 2) * plane.scale, (plane.height / 2 - local_y) * plane.scale, 0}
	rot := t_rot(plane.orientation, off)
	return space.Vec3{plane.centre.x + rot.x, plane.centre.y + rot.y, plane.centre.z + rot.z}
}

@(test)
test_independent_tilted_plane_oracle :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	cam := t_cam()
	cam.distance = 400
	vp := space.Viewport{origin = {17, 9}, width = 1000, height = 700}
	h: Host
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, cam, vp, style), Status.Ok)
	defer close(&h)
	q := space.Quat{0.1, 0.2, 0.3, 0.9}
	ql := math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)
	q = space.Quat{q.x / ql, q.y / ql, q.z / ql, q.w / ql}
	plane := space.Plane{centre = {20, -10, 50}, orientation = q, width = 240, height = 160, scale = 2, visible = true, billboard = false}
	body := Body{left = 12, top = 8, right = 20, bottom = 16, units = 0.5}
	key, ast := add(&h, plane, body, "tilt", false)
	testing.expect_value(t, ast, Status.Ok)
	// Focal 350 (700 / (2 tan(45deg))), midpoint (517, 359). The oracle
	// rotates the plane offset itself, then applies the design
	// projection: orthographic divides by distance, perspective by
	// depth (distance - world.z at yaw/pitch zero).
	pts := [3]space.Vec2{{100, 60}, {10, 20}, {0, 0}}
	for pt in pts {
		world := t_plane_world(plane, body, pt)
		want := space.Vec2{517 + 350 * world.x / 400, 359 - 350 * world.y / 400}
		got, gst := client_point(&h, key, pt)
		testing.expect_value(t, gst, Status.Ok)
		testing.expect(t, t_close(got.x, want.x, 1e-6) && t_close(got.y, want.y, 1e-6), "tilted orthographic forward witness mismatch")
		back, bst := panel_point(&h, key, want)
		testing.expect_value(t, bst, Status.Ok)
		testing.expect(t, t_close(back.x, pt.x, 1e-5) && t_close(back.y, pt.y, 1e-5), "tilted orthographic inverse of oracle point mismatch")
	}
	pcam := cam
	pcam.projection = .Perspective
	testing.expect_value(t, set_camera(&h, pcam), Status.Ok)
	for pt in pts {
		world := t_plane_world(plane, body, pt)
		depth := 400 - world.z
		testing.expect(t, depth > 0, "oracle depth positive")
		want := space.Vec2{517 + 350 * world.x / depth, 359 - 350 * world.y / depth}
		got, gst := client_point(&h, key, pt)
		testing.expect_value(t, gst, Status.Ok)
		testing.expect(t, t_close(got.x, want.x, 1e-6) && t_close(got.y, want.y, 1e-6), "tilted perspective forward witness mismatch")
		back, bst := panel_point(&h, key, want)
		testing.expect_value(t, bst, Status.Ok)
		testing.expect(t, t_close(back.x, pt.x, 1e-5) && t_close(back.y, pt.y, 1e-5), "tilted perspective inverse of oracle point mismatch")
	}
}

@(test)
test_independent_flight_replacement_and_wheel_interrupt :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 1, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	cam_of := proc(hh: ^Host) -> space.Camera {
		c, _ := camera(hh)
		return c
	}
	// First flight halfway: e = 0.5 at t = 0.5, so yaw 45, pitch 10,
	// target.x 100 and distance sqrt(300*1200) = 600.
	a := t_cam()
	a.target = {200, 0, 0}
	a.yaw_deg = 90
	a.pitch_deg = 20
	a.distance = 1200
	testing.expect_value(t, fly_to(&h, a, 1000), Status.Ok)
	testing.expect_value(t, tick(&h, 500), Status.Ok)
	mid := cam_of(&h)
	testing.expect(t, t_close(mid.yaw_deg, 45, 1e-9) && t_close(mid.pitch_deg, 10, 1e-9) && t_close(mid.target.x, 100, 1e-9), "first flight midpoint before replacement")
	testing.expect(t, t_close(mid.distance, 600, 1e-7), "first flight midpoint distance")
	// A replacement flight starts from the interpolated camera with a
	// fresh monotone clock: tick(0) is inert, tick(100) after
	// tick(250) runs backwards within the new flight only.
	b := mid
	b.target = {-100, 0, 0}
	b.yaw_deg = -90
	b.pitch_deg = -10
	b.distance = 150
	testing.expect_value(t, fly_to(&h, b, 1000), Status.Ok)
	testing.expect(t, cam_of(&h) == mid, "replacement flight leaves the interpolated camera in place")
	testing.expect_value(t, tick(&h, 0), Status.Ok)
	testing.expect(t, cam_of(&h) == mid, "tick(0) at replacement start is inert")
	testing.expect_value(t, tick(&h, 250), Status.Ok)
	c := cam_of(&h)
	// e = 0.0625 at t = 0.25: yaw 45 - 135*e, pitch 10 - 20*e,
	// target.x 100 - 200*e, distance log-linear from 600 to 150.
	testing.expect(t, t_close(c.yaw_deg, 36.5625, 1e-9) && t_close(c.pitch_deg, 8.75, 1e-9), "replacement flight t=.25 angles")
	testing.expect(t, t_close(c.target.x, 87.5, 1e-9), "replacement flight t=.25 target")
	testing.expect(t, t_close(c.distance, 600 * math.pow(0.25, 0.0625), 1e-7), "replacement flight t=.25 log distance")
	testing.expect_value(t, tick(&h, 100), Status.Invalid)
	testing.expect(t, cam_of(&h) == c, "backwards tick within replacement flight is inert")
	testing.expect_value(t, tick(&h, 1000), Status.Ok)
	landed := cam_of(&h)
	testing.expect(t, landed.target.x == -100 && landed.yaw_deg == -90 && landed.pitch_deg == -10 && landed.distance == 150, "replacement flight lands on the second target exactly")
	// A plain unfocused wheel zoom is direct manipulation: it stops
	// the active flight, applies its own zoom, and a late tick cannot
	// resume the interrupted flight.
	d := landed
	d.yaw_deg = 30
	testing.expect_value(t, fly_to(&h, d, 1000), Status.Ok)
	testing.expect_value(t, tick(&h, 500), Status.Ok)
	testing.expect(t, t_close(cam_of(&h).yaw_deg, -30, 1e-9), "third flight midpoint yaw")
	dist_before := cam_of(&h).distance
	testing.expect_value(t, wheel(&h, space.Vec2{30, 30}, -100, true, {}), Status.Ok)
	testing.expect(t, t_close(cam_of(&h).distance, dist_before * math.exp(0.2), 1e-7), "wheel zoom applies over the interrupted flight")
	after_wheel := cam_of(&h)
	testing.expect_value(t, tick(&h, 1000), Status.Ok)
	testing.expect(t, cam_of(&h) == after_wheel, "late tick does not resume a wheel-interrupted flight")
}

@(test)
test_independent_pinch_floor_and_midpoint_pan :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	cam_of := proc(hh: ^Host) -> space.Camera {
		c, _ := camera(hh)
		return c
	}
	plane := space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
	key, ast := add(&h, plane, Body{units = 1}, "a", false)
	testing.expect_value(t, ast, Status.Ok)
	// Editor-first touch order (the consumer's pinch order): the first
	// touch captures the panel, the second cancels capture and starts
	// the pinch 4 points from the first finger.
	tp1 := client_of_t(t, &h, key, 90, 40)
	tp2 := space.Vec2{tp1.x + 4, tp1.y}
	testing.expect_value(t, touch_begin(&h, 31, tp1), Status.Ok)
	testing.expect_value(t, touch_begin(&h, 32, tp2), Status.Ok)
	inter, _ := interaction(&h)
	testing.expect_value(t, inter.owner.serial, u64(0))
	testing.expect_value(t, inter.focus.serial, key.serial)
	// Moving the first finger onto the second makes the new separation
	// zero, floored at 1: zoom is 4/1, taking distance 300 -> 1200.
	// The pan then runs at the NEW distance (k = 1200/300 = 4), so the
	// +2 midpoint shift moves target.x by exactly -8 at yaw/pitch 0.
	testing.expect_value(t, touch_move(&h, 31, tp2), Status.Ok)
	c := cam_of(&h)
	testing.expect(t, t_close(c.distance, 1200, 1e-9), "coincident pinch floors separation at 1 for zoom")
	testing.expect(t, t_close(c.target.x, -8, 1e-9) && c.target.y == 0 && c.target.z == 0, "pinch pans by midpoint delta at the new distance")
	// Back apart: the stored old separation is the floored-to-zero raw
	// value, again floored at 1, so zoom is 1/4 back to 300 and the -2
	// midpoint shift at k = 1 moves target.x by +2.
	testing.expect_value(t, touch_move(&h, 31, tp1), Status.Ok)
	c = cam_of(&h)
	testing.expect(t, t_close(c.distance, 300, 1e-9), "pinch back apart floors the old separation at 1")
	testing.expect(t, t_close(c.target.x, -6, 1e-9), "pinch midpoint pan accumulates exactly")
	// Survivor consumption after one finger lifts.
	testing.expect_value(t, touch_end(&h, 31, tp1), Status.Ok)
	before_surv := cam_of(&h)
	testing.expect_value(t, touch_move(&h, 32, space.Vec2{tp2.x + 200, tp2.y}), Status.Ok)
	testing.expect(t, cam_of(&h) == before_surv, "survivor move is consumed after pinch lift")
	testing.expect_value(t, touch_end(&h, 32, space.Vec2{tp2.x + 200, tp2.y}), Status.Ok)
}

@(test)
test_independent_load_clears_transients_and_hidden :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	cam_saved, camst := camera(&h)
	testing.expect_value(t, camst, Status.Ok)
	body := Body{units = 1}
	k1, s1 := add(&h, t_plane_at(-150), body, "alpha", false)
	k2, s2 := add(&h, t_plane_at(150), body, "beta!", true)
	k3, s3 := add(&h, t_plane_at(350), body, "gamma", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	testing.expect_value(t, set_visible(&h, k3, false), Status.Ok)
	// Capture the left panel and compose a marked preview on it.
	pt1 := client_of_t(t, &h, k1, 10, 10)
	testing.expect_value(t, down(&h, pt1, 11), Status.Ok)
	target := rc.Optional_Range{true, rc.UTF16_Range{0, 1}}
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Mark, text = "m", target = target}), Status.Ok)
	docm, _ := document(&h, k1)
	testing.expect(t, docm.marked.present && docm.committed == "alpha" && docm.active != docm.committed, "marked preview active and distinct from committed")
	// Saving persists committed text only: the preview never reaches
	// the snapshot, and the hidden panel is saved too.
	snap, sst := save(&h, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer snapshot_destroy(&snap)
	testing.expect(t, len(snap.docs) == 3, "snapshot includes the hidden panel")
	testing.expect_value(t, snap.docs[0].text, "alpha")
	testing.expect(t, snap.docs[2].serial == k3.serial && snap.docs[2].text == "gamma", "hidden panel row saved by serial")
	// Start a flight and move it partway; record the live token.
	fly := cam_saved
	fly.yaw_deg = 60
	fly.distance = 900
	testing.expect_value(t, fly_to(&h, fly, 1000), Status.Ok)
	testing.expect_value(t, tick(&h, 400), Status.Ok)
	testing.expect(t, camera_of_host(t, &h) != cam_saved, "flight moved the camera before load")
	tok_pre, tokst := current_token(&h)
	testing.expect_value(t, tokst, Status.Ok)
	// Load swaps in fresh storage: capture, focus, preview and the
	// flight are transient ownership of the old storage and are gone,
	// the camera is the saved one, and the pre-load token is stale.
	testing.expect_value(t, load(&h, &snap), Status.Ok)
	ep, _ := current_epoch(&h)
	testing.expect_value(t, ep, u64(2))
	inter, _ := interaction(&h)
	testing.expect(t, inter.focus.serial == 0 && inter.owner.serial == 0 && inter.pointer == 0, "load clears focus, capture and pointer")
	cam_after, _ := camera(&h)
	testing.expect(t, cam_after == cam_saved, "load restores the saved camera")
	testing.expect_value(t, tick(&h, 1000), Status.Ok)
	cam_tick, _ := camera(&h)
	testing.expect(t, cam_tick == cam_saved, "tick after load cannot resume the retired flight")
	nk1 := Key{epoch = ep, serial = k1.serial}
	_, gst := geometry(&h, nk1, tok_pre, nil, nil)
	testing.expect_value(t, gst, Status.Stale_Frame)
	_, old_st := get_plane(&h, k1)
	testing.expect_value(t, old_st, Status.Stale)
	docn, _ := document(&h, nk1)
	testing.expect(t, !docn.marked.present && docn.committed == "alpha", "reloaded panel has no preview and the committed text")
	nk2 := Key{epoch = ep, serial = k2.serial}
	t2n, _ := committed_text(&h, nk2)
	testing.expect_value(t, t2n, "beta!")
	// The hidden panel round-trips hidden, then edits normally.
	nk3 := Key{epoch = ep, serial = k3.serial}
	pl3, pst3 := get_plane(&h, nk3)
	testing.expect_value(t, pst3, Status.Ok)
	testing.expect(t, !pl3.visible, "hidden panel stays hidden after load")
	testing.expect_value(t, set_visible(&h, nk3, true), Status.Ok)
	testing.expect_value(t, focus(&h, nk3), Status.Ok)
	testing.expect_value(t, input(&h, nk3, re.Event{kind = .Insert, text = "!"}), Status.Ok)
	t3, _ := committed_text(&h, nk3)
	testing.expect(t, strings.contains(t3, "!") && strings.contains(t3, "gamma"), "editing resumes on the formerly hidden panel")
	// An empty snapshot loads into a non-empty host: every live panel
	// retires, the epoch advances once, and the host stays usable.
	eh: Host
	testing.expect_value(t, init(&eh, context.allocator, Capacities{planes = 1, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	esnap, est := save(&eh, context.allocator)
	testing.expect_value(t, est, Status.Ok)
	testing.expect_value(t, load(&h, &esnap), Status.Ok)
	snapshot_destroy(&esnap)
	testing.expect_value(t, close(&eh), Status.Ok)
	live_n, _, _ := counts(&h)
	testing.expect_value(t, live_n, 0)
	ep3, _ := current_epoch(&h)
	testing.expect_value(t, ep3, ep + 1)
	_, gst2 := get_plane(&h, nk1)
	testing.expect_value(t, gst2, Status.Stale)
	_, ast4 := add(&h, t_plane_at(0), body, "fresh", false)
	testing.expect_value(t, ast4, Status.Ok)
}

camera_of_host :: proc(t: ^testing.T, h: ^Host) -> space.Camera {
	c, st := camera(h)
	testing.expect_value(t, st, Status.Ok)
	return c
}

@(test)
test_independent_frame_buffer_capacities_and_resize_token :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	// Capacities are planes=4 and spans=16: frame requires each caller
	// buffer to hold its full capacity, not merely the live count.
	recs := make([]space.Plane_Record, 4, context.temp_allocator)
	paints := make([]space.Handle, 4, context.temp_allocator)
	spans := make([]space.Connector_Span, 16, context.temp_allocator)
	works := make([]Work_Item, 4, context.temp_allocator)
	fr0, fst0 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst0, Status.Ok)
	tok0 := fr0.token
	short_recs, s1 := frame(&h, recs[:3], paints, spans, works)
	testing.expect_value(t, s1, Status.Invalid)
	testing.expect(t, len(short_recs.records) == 0 && len(short_recs.work) == 0, "short records buffer publishes nothing")
	short_paints, s2 := frame(&h, recs, paints[:3], spans, works)
	testing.expect_value(t, s2, Status.Invalid)
	testing.expect(t, len(short_paints.paint) == 0, "short paint buffer publishes nothing")
	short_spans, s3 := frame(&h, recs, paints, spans[:15], works)
	testing.expect_value(t, s3, Status.Invalid)
	testing.expect(t, len(short_spans.spans) == 0, "short spans buffer publishes nothing")
	short_work, s4 := frame(&h, recs, paints, spans, works[:3])
	testing.expect_value(t, s4, Status.Invalid)
	testing.expect(t, len(short_work.work) == 0, "short work buffer publishes nothing")
	// None of the failures advanced the revision: the token issued by
	// the successful frame still answers geometry.
	tok_now, _ := current_token(&h)
	testing.expect(t, tok_now == tok0, "failed frames leave the revision unchanged")
	_, gst := geometry(&h, k1, tok0, nil, nil)
	testing.expect_value(t, gst, Status.Ok)
	// A resize is an effective change: it retires the pre-resize token
	// even though the epoch is unchanged.
	testing.expect_value(t, resize(&h, space.Viewport{width = 801, height = 600}), Status.Ok)
	_, rst := geometry(&h, k1, tok0, nil, nil)
	testing.expect_value(t, rst, Status.Stale_Frame)
	fr1, fst1 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst1, Status.Ok)
	testing.expect_value(t, fr1.token.revision, tok0.revision + 2)
	_, gst2 := geometry(&h, k2, fr1.token, nil, nil)
	testing.expect_value(t, gst2, Status.Ok)
}

@(test)
test_independent_save_allocation_ownership :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	// Every failing allocation inside save unwinds the partial
	// snapshot (space rows, doc rows, cloned texts) before returning
	// Out_Of_Memory with a zeroed shell that is safe to destroy, and
	// the live host is untouched. Bad-memory tracking fails the run
	// if any partial allocation leaks.
	succeeded := false
	for fail_at in 1 ..< 300 {
		state := Fail_State{backing = context.allocator, fail_at = fail_at}
		alloc := fail_allocator(&state)
		snap, sst := save(&h, alloc)
		if sst == .Ok {
			testing.expect(t, len(snap.docs) == 2 && snap.docs[0].text == "a" && snap.docs[1].text == "a", "clean save after failures publishes both docs")
			snapshot_destroy(&snap)
			succeeded = true
			break
		}
		testing.expect_value(t, sst, Status.Out_Of_Memory)
		testing.expect(t, snap.version == 0 && snap.docs == nil, "failed save returns a zeroed snapshot shell")
		snapshot_destroy(&snap)
		ep, _ := current_epoch(&h)
		testing.expect_value(t, ep, u64(1))
		txt, _ := committed_text(&h, k1)
		testing.expect_value(t, txt, "a")
	}
	testing.expect(t, succeeded, "save allocation sweep eventually succeeds")
	// The same unwinding through the map layer: a failed host save or
	// a failed node-row allocation destroys the partial map snapshot
	// (including any built host snapshot) and leaves the graph live.
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	_, ms1 := map_add(&m, {}, "root", false)
	testing.expect_value(t, ms1, Status.Ok)
	msucceeded := false
	for fail_at in 1 ..< 300 {
		state := Fail_State{backing = context.allocator, fail_at = fail_at}
		alloc := fail_allocator(&state)
		msnap, mst := map_save(&m, alloc)
		if mst == .Ok {
			testing.expect(t, len(msnap.nodes) == 1 && len(msnap.host_snap.docs) == 3, "clean map save after failures publishes graph and host rows")
			map_snapshot_destroy(&msnap)
			msucceeded = true
			break
		}
		testing.expect_value(t, mst, Status.Out_Of_Memory)
		testing.expect(t, msnap.version == 0 && msnap.nodes == nil, "failed map save returns a zeroed shell")
		map_snapshot_destroy(&msnap)
		mc, _ := map_count(&m)
		testing.expect_value(t, mc, 1)
		_, gst := get_plane(&h, k2)
		testing.expect_value(t, gst, Status.Ok)
	}
	testing.expect(t, msucceeded, "map save allocation sweep eventually succeeds")
}

@(test)
test_independent_map_hidden_node_edit :: proc(t: ^testing.T) {
	h: Host
	if !t_map_host(t, &h) {
		return
	}
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	root, s1 := map_add(&m, {}, "root", false)
	child, s2 := map_add(&m, root, "child", false)
	grand, s3 := map_add(&m, child, "grand", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	// Collapsing the root hides the whole subtree. Editing below a
	// collapsed ancestor still lands in the graph records: collapse
	// the (hidden) child and move the (hidden) grandchild.
	testing.expect_value(t, map_collapse(&m, root, true), Status.Ok)
	gp0, _ := get_plane(&h, grand)
	testing.expect(t, !gp0.visible, "grandchild hidden by root collapse")
	testing.expect_value(t, map_collapse(&m, child, true), Status.Ok)
	testing.expect_value(t, map_move(&m, grand, space.Vec3{640, 300, 10}), Status.Ok)
	gn, _ := map_node(&m, grand)
	testing.expect(t, gn.centre == space.Vec3{640, 300, 10} && gn.collapsed == false, "hidden move recorded on the grandchild node")
	cn, _ := map_node(&m, child)
	testing.expect(t, cn.collapsed, "hidden collapse recorded on the child node")
	cc0, _ := connector_count(&h)
	testing.expect_value(t, cc0, 0)
	// Expanding the root alone reveals only the child: the child's own
	// collapse still hides the grandchild (one connector, to child).
	testing.expect_value(t, map_collapse(&m, root, false), Status.Ok)
	cp, _ := get_plane(&h, child)
	testing.expect(t, cp.visible, "child revealed by root expand")
	gp1, _ := get_plane(&h, grand)
	testing.expect(t, !gp1.visible, "grandchild stays hidden under the child collapse")
	cc1, _ := connector_count(&h)
	testing.expect_value(t, cc1, 1)
	// Expanding the child reveals the grandchild at its moved centre,
	// with the connector tangent re-derived from the new geometry
	// (child centre x=320, grandchild x=640, so dx/2 = 160).
	testing.expect_value(t, map_collapse(&m, child, false), Status.Ok)
	gp2, _ := get_plane(&h, grand)
	testing.expect(t, gp2.visible && gp2.centre == space.Vec3{640, 300, 10}, "revealed grandchild sits at the hidden-move centre")
	cc2, _ := connector_count(&h)
	testing.expect_value(t, cc2, 2)
	found := false
	for i in 0 ..< cc2 {
		conn, cok := connector_at(&h, i)
		if cok && conn.id == grand.serial {
			found = true
			testing.expect(t, conn.tangent0 == space.Vec3{160, 0, 0} && conn.tangent1 == space.Vec3{160, 0, 0}, "connector tangent re-derived from hidden move")
			testing.expect(t, u64(conn.from.handle) == child.serial && u64(conn.to.handle) == grand.serial, "connector endpoints after hidden edits")
		}
	}
	testing.expect(t, found, "grandchild connector present after reveal")
}

@(test)
test_independent_replay_determinism :: proc(t: ^testing.T) {
	// The editor.qnt replay fixture driven twice through the public
	// API on twin hosts: identical op sequences must land on identical
	// observable state (epoch, issued, focus, committed texts), and
	// absolute expectations pin the corrupt-restore rejection to the
	// epoch not advancing.
	hosts: [2]Host
	defer close(&hosts[0])
	defer close(&hosts[1])
	fin_left := [2]string{}
	fin_right := [2]string{}
	fin_epoch := [2]u64{}
	fin_issued := [2]u64{}
	fin_focus := [2]u64{}
	style, sok := t_style(t)
	if !sok {
		return
	}
	vp := space.Viewport{width = 800, height = 600}
	target := rc.Optional_Range{true, rc.UTF16_Range{0, 1}}
	for hi in 0 ..< 2 {
		h := &hosts[hi]
		testing.expect_value(t, init(h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
		k1, s1 := add(h, t_plane_at(-150), Body{units = 1}, "a", false)
		k2, s2 := add(h, t_plane_at(150), Body{units = 1}, "a", false)
		testing.expect_value(t, s1, Status.Ok)
		testing.expect_value(t, s2, Status.Ok)
		pristine, pst := save(h, context.allocator)
		testing.expect_value(t, pst, Status.Ok)
		pt := client_of_t(t, h, k1, 10, 10)
		testing.expect_value(t, down(h, pt, 1), Status.Ok)
		testing.expect_value(t, input(h, k1, re.Event{kind = .Mark, text = "m", target = target}), Status.Ok)
		testing.expect_value(t, input(h, k1, re.Event{kind = .Commit, text = "x", target = target}), Status.Ok)
		left_now, _ := committed_text(h, k1)
		testing.expect_value(t, left_now, "x")
		testing.expect_value(t, input(h, k2, re.Event{kind = .Insert, text = "z"}), Status.Unfocused)
		testing.expect_value(t, up(h, 1), Status.Ok)
		// Corrupt restore: a version-tampered copy of the pristine
		// snapshot is rejected before the epoch moves.
		bad := pristine
		bad.version = 99
		testing.expect_value(t, load(h, &bad), Status.Invalid)
		bad = {}
		ep_bad, _ := current_epoch(h)
		testing.expect_value(t, ep_bad, u64(1))
		left_still, _ := committed_text(h, k1)
		testing.expect_value(t, left_still, "x")
		// Good restore: epoch advances once, texts return to the
		// pristine words, and editing continues on the new epoch.
		testing.expect_value(t, load(h, &pristine), Status.Ok)
		snapshot_destroy(&pristine)
		ep, _ := current_epoch(h)
		testing.expect_value(t, ep, u64(2))
		nk1 := Key{epoch = ep, serial = k1.serial}
		nk2 := Key{epoch = ep, serial = k2.serial}
		left_back, _ := committed_text(h, nk1)
		testing.expect_value(t, left_back, "a")
		pt2 := client_of_t(t, h, nk2, 10, 10)
		testing.expect_value(t, down(h, pt2, 1), Status.Ok)
		testing.expect_value(t, input(h, nk2, re.Event{kind = .Insert, text = "z"}), Status.Ok)
		testing.expect_value(t, up(h, 1), Status.Ok)
		lt, _ := committed_text(h, nk1)
		rt, _ := committed_text(h, nk2)
		testing.expect_value(t, lt, "a")
		testing.expect(t, strings.contains(rt, "z"), "post-restore edit landed on the right panel")
		iss, _ := issued(h)
		inter, _ := interaction(h)
		fin_left[hi] = lt
		fin_right[hi] = rt
		fin_epoch[hi] = ep
		fin_issued[hi] = iss
		fin_focus[hi] = inter.focus.serial
	}
	// Twin-host agreement on every observable the replay compares.
	testing.expect(t, fin_left[0] == fin_left[1] && fin_right[0] == fin_right[1], "replay determinism: committed texts agree")
	testing.expect(t, fin_epoch[0] == fin_epoch[1] && fin_issued[0] == fin_issued[1], "replay determinism: epoch and issued agree")
	testing.expect(t, fin_focus[0] == fin_focus[1] && fin_focus[0] != 0, "replay determinism: focus agrees and is set")
}

@(test)
test_independent2_add_and_mapinit_allocation :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	// Allocation failures inside a single add unwind the staged panel:
	// no plane is published, the serial counter does not advance, and a
	// clean retry afterwards takes serial 1 (then 2 after a remove).
	state := Fail_State{backing = context.allocator}
	alloc := fail_allocator(&state)
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, alloc, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	succeeded := false
	for fail_at in 1 ..< 400 {
		state.count = 0
		state.fail_at = fail_at
		key, ast := add(&h, t_plane_at(0), Body{units = 1}, "sweep", false)
		if ast == .Ok {
			testing.expect_value(t, key.serial, u64(1))
			succeeded = true
			testing.expect_value(t, remove(&h, key), Status.Ok)
			break
		}
		testing.expect(t, ast == .Out_Of_Memory || ast == .Panel_Error, "failed add reports allocation failure")
		live_n, _, _ := counts(&h)
		testing.expect_value(t, live_n, 0)
		issued_n, _ := issued(&h)
		testing.expect_value(t, issued_n, u64(0))
	}
	testing.expect(t, succeeded, "add allocation sweep eventually succeeds")
	state.fail_at = 0
	key2, ast2 := add(&h, t_plane_at(0), Body{units = 1}, "clean", false)
	testing.expect_value(t, ast2, Status.Ok)
	testing.expect_value(t, key2.serial, u64(2))
	// Allocation failures inside map_init leave a zero map shell:
	// queries on it are Invalid, destroying it is safe, and the host
	// (with its live panel) is untouched.
	_, live_ast := add(&h, t_plane_at(150), Body{units = 1}, "live", false)
	testing.expect_value(t, live_ast, Status.Ok)
	msucceeded := false
	for fail_at in 1 ..< 100 {
		state.count = 0
		state.fail_at = fail_at
		m: Map
		mst := map_init(&m, &h, alloc, 4, 4)
		if mst == .Ok {
			map_destroy(&m)
			msucceeded = true
			break
		}
		testing.expect_value(t, mst, Status.Out_Of_Memory)
		_, mcst := map_count(&m)
		testing.expect_value(t, mcst, Status.Invalid)
		map_destroy(&m)
		_, gst := get_plane(&h, key2)
		testing.expect_value(t, gst, Status.Ok)
	}
	testing.expect(t, msucceeded, "map_init allocation sweep eventually succeeds")
	state.fail_at = 0
	m2: Map
	testing.expect_value(t, map_init(&m2, &h, alloc, 4, 4), Status.Ok)
	map_destroy(&m2)
	map_destroy(&m2)
	_, mcst2 := map_count(&m2)
	testing.expect_value(t, mcst2, Status.Invalid)
}

@(test)
test_independent2_load_allocation_counterexample :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	// Allocation failures while load builds its staged candidate
	// storage dispose the candidate only: the live epoch, keys and
	// texts are unchanged, and a clean load afterwards advances the
	// epoch by exactly one. Bad-memory tracking fails the run if any
	// disposed candidate leaks.
	state := Fail_State{backing = context.allocator}
	alloc := fail_allocator(&state)
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, alloc, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	k1, s1 := add(&h, t_plane_at(-150), Body{units = 1}, "alpha", false)
	k2, s2 := add(&h, t_plane_at(150), Body{units = 1}, "beta!", true)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	snap, sst := save(&h, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer snapshot_destroy(&snap)
	succeeded := false
	for fail_at in 1 ..< 800 {
		state.count = 0
		state.fail_at = fail_at
		lst := load(&h, &snap)
		if lst == .Ok {
			succeeded = true
			break
		}
		testing.expect(t, lst == .Out_Of_Memory || lst == .Panel_Error, "failed load reports allocation failure")
		ep, _ := current_epoch(&h)
		testing.expect_value(t, ep, u64(1))
		_, gst := get_plane(&h, k1)
		testing.expect_value(t, gst, Status.Ok)
		txt, _ := committed_text(&h, k1)
		testing.expect_value(t, txt, "alpha")
	}
	testing.expect(t, succeeded, "load allocation sweep eventually succeeds")
	state.fail_at = 0
	ep_before, _ := current_epoch(&h)
	testing.expect_value(t, load(&h, &snap), Status.Ok)
	ep_after, _ := current_epoch(&h)
	testing.expect_value(t, ep_after, ep_before + 1)
	nk2 := Key{epoch = ep_after, serial = k2.serial}
	t2, _ := committed_text(&h, nk2)
	testing.expect_value(t, t2, "beta!")
	testing.expect_value(t, focus(&h, nk2), Status.Ok)
	testing.expect_value(t, input(&h, nk2, re.Event{kind = .Insert, text = "Z"}), Status.Read_Only)
}

@(test)
test_independent2_camera_numerics_counterexamples :: proc(t: ^testing.T) {
	h: Host
	k1, _, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	// Pan oracle at yaw/pitch 0 with distance = focal = 300 (k = 1):
	// pan(dx, dy) moves the target by (-dx, +dy, 0), and back.
	testing.expect_value(t, pan(&h, 10, -20), Status.Ok)
	c := camera_of_host(t, &h)
	testing.expect(t, t_close(c.target.x, -10, 1e-9) && t_close(c.target.y, -20, 1e-9) && c.target.z == 0, "pan oracle at identity yaw/pitch")
	testing.expect_value(t, pan(&h, -10, 20), Status.Ok)
	c = camera_of_host(t, &h)
	testing.expect(t, c.target == space.Vec3{}, "pan back to the origin")
	// Orbit wraps yaw through +/-180 instead of growing past it.
	testing.expect_value(t, orbit(&h, 190, 0), Status.Ok)
	testing.expect(t, t_close(camera_of_host(t, &h).yaw_deg, -170, 1e-9), "orbit wraps yaw at 190 degrees")
	testing.expect_value(t, orbit(&h, -20, 0), Status.Ok)
	testing.expect(t, t_close(camera_of_host(t, &h).yaw_deg, 170, 1e-9), "orbit wraps yaw at -190 degrees")
	// Non-finite and out-of-range camera edits are Invalid and leave
	// the whole camera struct untouched.
	testing.expect_value(t, set_camera(&h, t_cam()), Status.Ok)
	stable := camera_of_host(t, &h)
	testing.expect_value(t, zoom(&h, -1), Status.Invalid)
	testing.expect_value(t, zoom(&h, math.inf_f64(1)), Status.Invalid)
	testing.expect_value(t, pan(&h, math.nan_f64(), 0), Status.Invalid)
	testing.expect_value(t, pan(&h, 0, math.inf_f64(-1)), Status.Invalid)
	testing.expect_value(t, orbit(&h, math.inf_f64(1), 0), Status.Invalid)
	testing.expect(t, camera_of_host(t, &h) == stable, "rejected camera edits leave the camera unchanged")
	// A plain wheel over the background zooms even while a panel is
	// focused; it does not scroll the focused panel.
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	doc_before, _ := document(&h, k1)
	testing.expect_value(t, doc_before.scroll_y, 0.0)
	testing.expect_value(t, wheel(&h, space.Vec2{30, 30}, -100, true, {}), Status.Ok)
	testing.expect(t, t_close(camera_of_host(t, &h).distance, 300 * math.exp(0.2), 1e-7), "focused background wheel zooms")
	doc_after, _ := document(&h, k1)
	testing.expect_value(t, doc_after.scroll_y, doc_before.scroll_y)
	// Line-unit wheel: dy = -1 becomes d = 16, so the zoom factor is
	// exp(0.032). The exponent gate admits 12.998 and rejects 13.002.
	testing.expect_value(t, set_camera(&h, t_cam()), Status.Ok)
	testing.expect_value(t, wheel(&h, space.Vec2{30, 30}, -1, false, {}), Status.Ok)
	testing.expect(t, t_close(camera_of_host(t, &h).distance, 300 * math.exp(0.032), 1e-7), "line wheel zooms by exp(0.002 * 16)")
	testing.expect_value(t, set_camera(&h, t_cam()), Status.Ok)
	testing.expect_value(t, wheel(&h, space.Vec2{30, 30}, -6499, true, {}), Status.Ok)
	want_d := 300 * math.exp(12.998)
	testing.expect(t, t_close(camera_of_host(t, &h).distance, want_d, want_d * 1e-9), "wheel exponent inside the gate")
	at_gate := camera_of_host(t, &h)
	testing.expect_value(t, wheel(&h, space.Vec2{30, 30}, -6501, true, {}), Status.Invalid)
	testing.expect(t, camera_of_host(t, &h) == at_gate, "wheel exponent outside the gate leaves the camera unchanged")
	// Flight clocks are bounded: elapsed and duration past 1e9 ms are
	// Invalid with the camera intact.
	testing.expect_value(t, tick(&h, 2e9), Status.Invalid)
	testing.expect_value(t, fly_to(&h, t_cam(), 2e9), Status.Invalid)
	testing.expect(t, camera_of_host(t, &h) == at_gate, "over-bound flight inputs leave the camera unchanged")
}

@(test)
test_independent2_pointer_background_touch_counterexamples :: proc(t: ^testing.T) {
	h: Host
	k1, _, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	// With no capture held, drag/up are Wrong_Pointer for any nonzero
	// pointer and Invalid for pointer zero; capture state is untouched.
	testing.expect_value(t, drag(&h, space.Vec2{10, 10}, 1), Status.Wrong_Pointer)
	testing.expect_value(t, up(&h, 1), Status.Wrong_Pointer)
	testing.expect_value(t, drag(&h, space.Vec2{10, 10}, 0), Status.Invalid)
	testing.expect_value(t, up(&h, 0), Status.Invalid)
	// Background move/end with no active gesture are Wrong_Pointer;
	// a zero pointer is Invalid before the activity check.
	testing.expect_value(t, background_move(&h, space.Vec2{10, 10}, 7), Status.Wrong_Pointer)
	testing.expect_value(t, background_end(&h, space.Vec2{10, 10}, 7), Status.Wrong_Pointer)
	testing.expect_value(t, background_move(&h, space.Vec2{10, 10}, 0), Status.Invalid)
	testing.expect_value(t, background_begin(&h, space.Vec2{30, 30}, 0, .Orbit), Status.Invalid)
	testing.expect_value(t, background_begin(&h, space.Vec2{30, 30}, 7, Bg_Kind(99)), Status.Invalid)
	// Touch identity zero and non-finite points are Invalid.
	testing.expect_value(t, touch_begin(&h, 0, space.Vec2{30, 30}), Status.Invalid)
	testing.expect_value(t, touch_begin(&h, 31, space.Vec2{math.nan_f64(), 0}), Status.Invalid)
	// While an orbit gesture is active, a second begin and a touch
	// begin are Busy; wrong-pointer move/end leave the gesture alive.
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	testing.expect_value(t, background_begin(&h, space.Vec2{30, 30}, 7, .Orbit), Status.Ok)
	testing.expect_value(t, background_begin(&h, space.Vec2{30, 30}, 8, .Orbit), Status.Busy)
	testing.expect_value(t, touch_begin(&h, 31, space.Vec2{30, 30}), Status.Busy)
	yaw0 := camera_of_host(t, &h).yaw_deg
	testing.expect_value(t, background_move(&h, space.Vec2{70, 30}, 8), Status.Wrong_Pointer)
	testing.expect(t, camera_of_host(t, &h).yaw_deg == yaw0, "wrong-pointer orbit move is inert")
	testing.expect_value(t, background_move(&h, space.Vec2{70, 30}, 7), Status.Ok)
	yaw1 := camera_of_host(t, &h).yaw_deg
	testing.expect(t, t_close(yaw1, yaw0 + 10, 1e-9), "orbit move after wrong pointer still applies")
	testing.expect_value(t, background_end(&h, space.Vec2{70, 30}, 8), Status.Wrong_Pointer)
	testing.expect_value(t, background_end(&h, space.Vec2{70, 30}, 7), Status.Ok)
	inter, _ := interaction(&h)
	testing.expect_value(t, inter.focus.serial, k1.serial)
	// The Pan gesture kind pans by the same client delta oracle as
	// pan(): at identity yaw/pitch and k = 1, (+10, -20) client
	// pixels move the target to (-10, -20, 0). A far end is no tap,
	// so focus survives.
	testing.expect_value(t, set_camera(&h, t_cam()), Status.Ok)
	testing.expect_value(t, background_begin(&h, space.Vec2{30, 30}, 9, .Pan), Status.Ok)
	testing.expect_value(t, background_move(&h, space.Vec2{40, 10}, 9), Status.Ok)
	tgt := camera_of_host(t, &h).target
	testing.expect(t, t_close(tgt.x, -10, 1e-9) && t_close(tgt.y, -20, 1e-9) && tgt.z == 0, "background pan move oracle")
	testing.expect_value(t, background_end(&h, space.Vec2{40, 10}, 9), Status.Ok)
	inter2, _ := interaction(&h)
	testing.expect_value(t, inter2.focus.serial, k1.serial)
}

@(test)
test_independent2_query_ownership_counterexamples :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	// A zero host answers Closed (never Stale) from every query,
	// including panel_error with a None cause.
	zh: Host
	_, zst := active_text(&zh, Key{epoch = 1, serial = 1})
	testing.expect_value(t, zst, Status.Closed)
	_, zvst := viewport(&zh)
	testing.expect_value(t, zvst, Status.Closed)
	zerr, zpst := panel_error(&zh)
	testing.expect_value(t, zpst, Status.Closed)
	testing.expect_value(t, zerr, re.Error.None)
	_, zdst := document(&zh, Key{epoch = 1, serial = 1})
	testing.expect_value(t, zdst, Status.Closed)
	_, zfst := focus_revision(&zh, Key{epoch = 1, serial = 1})
	testing.expect_value(t, zfst, Status.Closed)
	h: Host
	vp := space.Viewport{origin = {17, 9}, width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	// The viewport query returns the exact installed viewport, and an
	// empty host enumerates as (0, Ok) even into an empty buffer.
	got_vp, vst := viewport(&h)
	testing.expect_value(t, vst, Status.Ok)
	testing.expect(t, got_vp == vp, "viewport query returns the installed viewport")
	empty_buf: [0]Key
	en0, enst0 := enumerate(&h, empty_buf[:])
	testing.expect_value(t, enst0, Status.Ok)
	testing.expect_value(t, en0, 0)
	no_err, nest := panel_error(&h)
	testing.expect_value(t, nest, Status.Ok)
	testing.expect_value(t, no_err, re.Error.None)
	key, ast := add(&h, t_plane_at(0), Body{units = 1}, "alpha", false)
	testing.expect_value(t, ast, Status.Ok)
	// An empty buffer on a nonempty host is Full at length 0, and a
	// negative connector index is simply absent.
	en1, enst1 := enumerate(&h, empty_buf[:])
	testing.expect_value(t, en1, 0)
	testing.expect_value(t, enst1, Status.Full)
	_, cok_neg := connector_at(&h, -1)
	testing.expect(t, !cok_neg, "negative connector index absent")
	// Active text is the marked preview while composing and the
	// committed text otherwise; document() agrees with both queries.
	testing.expect_value(t, focus(&h, key), Status.Ok)
	target := rc.Optional_Range{true, rc.UTF16_Range{0, 1}}
	testing.expect_value(t, input(&h, key, re.Event{kind = .Mark, text = "m", target = target}), Status.Ok)
	active, act_st := active_text(&h, key)
	testing.expect_value(t, act_st, Status.Ok)
	testing.expect(t, strings.contains(active, "m") && active != "alpha", "active text shows the marked preview")
	committed, _ := committed_text(&h, key)
	testing.expect_value(t, committed, "alpha")
	doc, _ := document(&h, key)
	testing.expect_value(t, doc.active, active)
	testing.expect_value(t, doc.committed, committed)
	testing.expect_value(t, input(&h, key, re.Event{kind = .Cancel}), Status.Ok)
	active2, _ := active_text(&h, key)
	testing.expect_value(t, active2, "alpha")
	// Every keyed query rejects zero and wrong-epoch keys as Stale.
	_, s1 := document(&h, {})
	testing.expect_value(t, s1, Status.Stale)
	_, s2 := active_text(&h, Key{epoch = key.epoch + 3, serial = key.serial})
	testing.expect_value(t, s2, Status.Stale)
	_, s3 := focus_revision(&h, {})
	testing.expect_value(t, s3, Status.Stale)
	_, s4 := body_of(&h, Key{epoch = key.epoch, serial = 777})
	testing.expect_value(t, s4, Status.Stale)
	// A hidden panel still answers document queries (visible = false)
	// with its committed text readable; active falls back to committed.
	testing.expect_value(t, set_visible(&h, key, false), Status.Ok)
	doc_h, dhst := document(&h, key)
	testing.expect_value(t, dhst, Status.Ok)
	testing.expect(t, !doc_h.visible && !doc_h.focused, "hidden document reports invisible and unfocused")
	testing.expect_value(t, doc_h.committed, "alpha")
	active_h, _ := active_text(&h, key)
	testing.expect_value(t, active_h, "alpha")
}

@(test)
test_independent2_map_ownership_counterexamples :: proc(t: ^testing.T) {
	h: Host
	if !t_map_host(t, &h) {
		return
	}
	defer close(&h)
	// A zero map is Invalid for queries and safe to destroy; a nil
	// allocator, negative capacities and a closed host are each
	// rejected by map_init before anything is allocated.
	zm: Map
	_, zmst := map_count(&zm)
	testing.expect_value(t, zmst, Status.Invalid)
	_, zmkst := map_key(&zm, 1)
	testing.expect_value(t, zmkst, Status.Invalid)
	map_destroy(&zm)
	ch: Host
	cm: Map
	testing.expect_value(t, map_init(&cm, &ch, context.allocator, 4, 4), Status.Closed)
	testing.expect_value(t, map_init(&cm, &h, context.allocator, -1, 4), Status.Invalid)
	testing.expect_value(t, map_init(&cm, &h, context.allocator, 4, -1), Status.Invalid)
	testing.expect_value(t, map_init(&cm, &h, runtime.Allocator{}, 4, 4), Status.Invalid)
	// A second map_init on a live map is Invalid and leaves the
	// original map fully usable.
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Invalid)
	mc0, mcst0 := map_count(&m)
	testing.expect_value(t, mcst0, Status.Ok)
	testing.expect_value(t, mc0, 0)
	root, rst := map_add(&m, {}, "root", false)
	testing.expect_value(t, rst, Status.Ok)
	// A panel added directly to the host is not a graph node: it
	// cannot parent a node, be looked up, or be addressed as one.
	direct, dst := add(&h, t_plane_at(300), Body{units = 1}, "direct", false)
	testing.expect_value(t, dst, Status.Ok)
	_, pst := map_add(&m, direct, "orphan", false)
	testing.expect_value(t, pst, Status.Stale)
	mc1, _ := map_count(&m)
	testing.expect_value(t, mc1, 1)
	_, mkst := map_key(&m, direct.serial)
	testing.expect_value(t, mkst, Status.Stale)
	_, mkst0 := map_key(&m, 0)
	testing.expect_value(t, mkst0, Status.Stale)
	_, mkst9 := map_key(&m, 9999)
	testing.expect_value(t, mkst9, Status.Stale)
	_, mnst := map_node(&m, direct)
	testing.expect_value(t, mnst, Status.Stale)
	// Graph edits validate their inputs before recording anything:
	// a NaN centre is Invalid and a stale key is Stale, both with
	// the node record untouched.
	testing.expect_value(t, map_move(&m, root, space.Vec3{math.nan_f64(), 0, 0}), Status.Invalid)
	rn, _ := map_node(&m, root)
	testing.expect(t, rn.centre == space.Vec3{}, "rejected move leaves the centre untouched")
	testing.expect_value(t, map_collapse(&m, Key{epoch = root.epoch + 1, serial = root.serial}, true), Status.Stale)
	testing.expect_value(t, map_undo(&m), Status.Invalid)
	// Closing the host under a live map makes map queries Closed;
	// destroying the map afterwards (twice) stays safe because map
	// teardown only frees its own slices through its own allocator.
	testing.expect_value(t, close(&h), Status.Ok)
	_, mcst_closed := map_count(&m)
	testing.expect_value(t, mcst_closed, Status.Closed)
	map_destroy(&m)
	map_destroy(&m)
	_, mcst_dead := map_count(&m)
	testing.expect_value(t, mcst_dead, Status.Invalid)
}

@(test)
test_independent2_replay_foreign_and_double_load :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	vp := space.Viewport{width = 800, height = 600}
	// Host A authors a snapshot; host B (same serials, different
	// texts) restores it by serial. Loading neither mutates the
	// source host nor consumes the snapshot: a second load of the
	// same snapshot replays cleanly with the epoch advancing again,
	// and a tampered-then-restored row proves each load re-reads
	// the snapshot contents.
	a: Host
	testing.expect_value(t, init(&a, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&a)
	ka1, sa1 := add(&a, t_plane_at(-150), Body{units = 1}, "aaa", false)
	_, sa2 := add(&a, t_plane_at(150), Body{units = 1}, "bbb", false)
	testing.expect_value(t, sa1, Status.Ok)
	testing.expect_value(t, sa2, Status.Ok)
	snap, sst := save(&a, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer snapshot_destroy(&snap)
	testing.expect_value(t, focus(&a, ka1), Status.Ok)
	testing.expect_value(t, input(&a, ka1, re.Event{kind = .Insert, text = "Z"}), Status.Ok)
	b: Host
	testing.expect_value(t, init(&b, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&b)
	kb1, sb1 := add(&b, t_plane_at(-150), Body{units = 1}, "111", false)
	kb2, sb2 := add(&b, t_plane_at(150), Body{units = 1}, "222", false)
	testing.expect_value(t, sb1, Status.Ok)
	testing.expect_value(t, sb2, Status.Ok)
	testing.expect_value(t, load(&b, &snap), Status.Ok)
	epb, _ := current_epoch(&b)
	testing.expect_value(t, epb, u64(2))
	bt1, _ := committed_text(&b, Key{epoch = epb, serial = kb1.serial})
	testing.expect_value(t, bt1, "aaa")
	bt2, _ := committed_text(&b, Key{epoch = epb, serial = kb2.serial})
	testing.expect_value(t, bt2, "bbb")
	// The source host and the snapshot are untouched by B's load.
	at1, _ := committed_text(&a, ka1)
	testing.expect(t, strings.contains(at1, "Z") && at1 != "aaa", "source host text survives foreign load")
	testing.expect_value(t, snap.docs[0].text, "aaa")
	epa, _ := current_epoch(&a)
	testing.expect_value(t, epa, u64(1))
	// Loading the same snapshot a second time replays from its
	// current contents: tampered text lands, restored text returns,
	// and the epoch advances once per successful load.
	owned_text := snap.docs[0].text
	snap.docs[0].text = "ccc"
	testing.expect_value(t, load(&b, &snap), Status.Ok)
	epb2, _ := current_epoch(&b)
	testing.expect_value(t, epb2, u64(3))
	ct1, _ := committed_text(&b, Key{epoch = epb2, serial = kb1.serial})
	testing.expect_value(t, ct1, "ccc")
	snap.docs[0].text = owned_text
	testing.expect_value(t, load(&b, &snap), Status.Ok)
	epb3, _ := current_epoch(&b)
	testing.expect_value(t, epb3, u64(4))
	dt1, _ := committed_text(&b, Key{epoch = epb3, serial = kb1.serial})
	testing.expect_value(t, dt1, "aaa")
	_, old_st := committed_text(&b, kb1)
	testing.expect_value(t, old_st, Status.Stale)
}

@(test)
test_independent2_frame_geometry_counterexamples :: proc(t: ^testing.T) {
	// frame on a zero host is Closed and publishes nothing.
	zh: Host
	zfr, zfst := frame(&zh, nil, nil, nil, nil)
	testing.expect_value(t, zfst, Status.Closed)
	testing.expect(t, len(zfr.records) == 0 && len(zfr.work) == 0, "closed frame publishes nothing")
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	recs := make([]space.Plane_Record, 4, context.temp_allocator)
	paints := make([]space.Handle, 4, context.temp_allocator)
	spans := make([]space.Connector_Span, 16, context.temp_allocator)
	works := make([]Work_Item, 4, context.temp_allocator)
	fr, fst := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst, Status.Ok)
	// A token from the wrong epoch is Stale_Frame even at the live
	// revision; the live token still answers.
	bad_tok := Token{epoch = fr.token.epoch + 1, revision = fr.token.revision}
	_, bst := geometry(&h, k1, bad_tok, nil, nil)
	testing.expect_value(t, bst, Status.Stale_Frame)
	_, bst2 := ime_bounds(&h, k1, bad_tok, rc.UTF16_Range{0, 1})
	testing.expect_value(t, bst2, Status.Stale_Frame)
	// Nil selection/marked buffers decline that output: zero quads
	// are published with an Ok status. (A non-nil buffer that is
	// too small is Full instead; see test_review_geometry_hidden_and_full_buffer.)
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	sel_target := rc.Optional_Range{true, rc.UTF16_Range{0, 1}}
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Select, target = sel_target}), Status.Ok)
	fr2, fst2 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst2, Status.Ok)
	geo, gst := geometry(&h, k1, fr2.token, nil, nil)
	testing.expect_value(t, gst, Status.Ok)
	testing.expect_value(t, geo.selection_count, 0)
	testing.expect_value(t, geo.marked_count, 0)
	// An IME range entirely beyond the committed text has no
	// fragment and misses; the in-text range still bounds.
	_, ist := ime_bounds(&h, k1, fr2.token, rc.UTF16_Range{100, 200})
	testing.expect_value(t, ist, Status.Miss)
	// The caret quad, inverse-mapped corner by corner through
	// panel_point, is an axis-aligned bar rectangle: the four
	// corners were each transformed, not collapsed to a pair.
	geo2, gst2 := geometry(&h, k2, fr2.token, nil, nil)
	testing.expect_value(t, gst2, Status.Ok)
	testing.expect(t, geo2.caret_valid, "caret quad valid for the second panel")
	quad := geo2.caret
	tl_p, tl_st := panel_point(&h, k2, quad.tl)
	tr_p, tr_st := panel_point(&h, k2, quad.tr)
	br_p, br_st := panel_point(&h, k2, quad.br)
	bl_p, bl_st := panel_point(&h, k2, quad.bl)
	testing.expect_value(t, tl_st, Status.Ok)
	testing.expect_value(t, tr_st, Status.Ok)
	testing.expect_value(t, br_st, Status.Ok)
	testing.expect_value(t, bl_st, Status.Ok)
	testing.expect(t, t_close(tl_p.x, bl_p.x, 1e-5) && t_close(tr_p.x, br_p.x, 1e-5), "caret quad panel corners share x edges")
	testing.expect(t, t_close(tl_p.y, tr_p.y, 1e-5) && t_close(bl_p.y, br_p.y, 1e-5), "caret quad panel corners share y edges")
	testing.expect(t, t_close(tr_p.x - tl_p.x, 2, 1e-3), "caret quad has the bar caret panel width")
	testing.expect(t, br_p.y > tl_p.y, "caret quad has positive panel height")
	testing.expect(t, quad.min.x == min(min(quad.tl.x, quad.tr.x), min(quad.br.x, quad.bl.x)), "caret extrema equal corner extrema")
	testing.expect(t, quad.max.y == max(max(quad.tl.y, quad.tr.y), max(quad.br.y, quad.bl.y)), "caret max-y equals corner extrema")
}

@(test)
test_independent3_camera_boundaries_flight_normalization_and_control_wheel :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 1, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	stable := camera_of_host(t, &h)
	// fly_to validates the whole camera domain before starting: a forged
	// projection, out-of-domain lens values and non-finite fields are
	// each Invalid with the camera struct untouched.
	bad_proj := stable
	bad_proj.projection = space.Projection_Kind(99)
	testing.expect_value(t, fly_to(&h, bad_proj, 100), Status.Invalid)
	bad_fov0 := stable
	bad_fov0.fov_deg = 0
	testing.expect_value(t, fly_to(&h, bad_fov0, 100), Status.Invalid)
	bad_fov171 := stable
	bad_fov171.fov_deg = 171
	testing.expect_value(t, fly_to(&h, bad_fov171, 100), Status.Invalid)
	bad_fovnan := stable
	bad_fovnan.fov_deg = math.nan_f64()
	testing.expect_value(t, fly_to(&h, bad_fovnan, 100), Status.Invalid)
	bad_near := stable
	bad_near.near = 0
	testing.expect_value(t, fly_to(&h, bad_near, 100), Status.Invalid)
	bad_far := stable
	bad_far.far = 2e9
	testing.expect_value(t, fly_to(&h, bad_far, 100), Status.Invalid)
	bad_dist := stable
	bad_dist.distance = 0
	testing.expect_value(t, fly_to(&h, bad_dist, 100), Status.Invalid)
	bad_target := stable
	bad_target.target.x = math.inf_f64(1)
	testing.expect_value(t, fly_to(&h, bad_target, 100), Status.Invalid)
	testing.expect(t, camera_of_host(t, &h) == stable, "invalid fly_to cameras leave the camera unchanged")
	// The inclusive lens boundaries are admitted and land exactly.
	edge_fov := stable
	edge_fov.fov_deg = 170
	testing.expect_value(t, fly_to(&h, edge_fov, 0), Status.Ok)
	testing.expect_value(t, camera_of_host(t, &h).fov_deg, 170.0)
	edge_fov.fov_deg = 1
	testing.expect_value(t, fly_to(&h, edge_fov, 0), Status.Ok)
	testing.expect_value(t, camera_of_host(t, &h).fov_deg, 1.0)
	// normalize_cam wraps yaw into (-180, 180] and clamps pitch to
	// [-89, 89] at flight start, so a zero-duration flight lands on the
	// normalized values, never the raw inputs.
	testing.expect_value(t, set_camera(&h, t_cam()), Status.Ok)
	wrapped := t_cam()
	wrapped.yaw_deg = 540
	wrapped.pitch_deg = 500
	testing.expect_value(t, fly_to(&h, wrapped, 0), Status.Ok)
	clanded := camera_of_host(t, &h)
	testing.expect(t, abs(clanded.yaw_deg) == 180 && clanded.pitch_deg == 89, "flight normalizes wrapped yaw and clamped pitch")
	neg := t_cam()
	neg.yaw_deg = -540
	neg.pitch_deg = -500
	testing.expect_value(t, fly_to(&h, neg, 1000), Status.Ok)
	testing.expect_value(t, tick(&h, 1000), Status.Ok)
	neg_landed := camera_of_host(t, &h)
	testing.expect(t, abs(neg_landed.yaw_deg) == 180 && neg_landed.pitch_deg == -89, "negative flight lands on normalized yaw and pitch")
	// orbit clamps pitch symmetrically at -89 as well as +89.
	testing.expect_value(t, set_camera(&h, t_cam()), Status.Ok)
	testing.expect_value(t, orbit(&h, 0, -500), Status.Ok)
	testing.expect_value(t, camera_of_host(t, &h).pitch_deg, -89.0)
	testing.expect_value(t, orbit(&h, 0, 500), Status.Ok)
	testing.expect_value(t, camera_of_host(t, &h).pitch_deg, 89.0)
	// A Control-modified wheel over the focused body zooms only; a
	// Shift-modified wheel is still plain for routing and scrolls only.
	h2: Host
	k1, _, ok := t_two_panels(t, &h2)
	if !ok {
		return
	}
	defer close(&h2)
	testing.expect_value(t, focus(&h2, k1), Status.Ok)
	for _ in 0 ..< 40 {
		testing.expect_value(t, input(&h2, k1, re.Event{kind = .Insert, text = "line\n"}), Status.Ok)
	}
	testing.expect_value(t, blur(&h2), Status.Ok)
	testing.expect_value(t, focus(&h2, k1), Status.Ok)
	pt := client_of_t(t, &h2, k1, 10, 10)
	doc0, _ := document(&h2, k1)
	testing.expect_value(t, wheel(&h2, pt, -100, true, {.Control}), Status.Ok)
	testing.expect(t, t_close(camera_of_host(t, &h2).distance, 300 * math.exp(0.2), 1e-7), "control wheel over focused body zooms")
	doc1, _ := document(&h2, k1)
	testing.expect_value(t, doc1.scroll_y, doc0.scroll_y)
	testing.expect_value(t, set_camera(&h2, t_cam()), Status.Ok)
	testing.expect_value(t, wheel(&h2, pt, -30, true, {.Shift}), Status.Ok)
	doc2, _ := document(&h2, k1)
	testing.expect(t, doc2.scroll_y > doc1.scroll_y, "shift wheel over focused body still scrolls")
	testing.expect_value(t, camera_of_host(t, &h2).distance, 300.0)
}

@(test)
test_independent3_pointer_and_snapshot_nil_counterexamples :: proc(t: ^testing.T) {
	h: Host
	k1, _, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	// Non-finite and over-bound client points are Invalid for down
	// before any pick, so focus is never touched.
	testing.expect_value(t, down(&h, space.Vec2{math.nan_f64(), 10}, 1), Status.Invalid)
	testing.expect_value(t, down(&h, space.Vec2{10, math.inf_f64(-1)}, 1), Status.Invalid)
	testing.expect_value(t, down(&h, space.Vec2{2e9, 10}, 1), Status.Invalid)
	inter0, _ := interaction(&h)
	testing.expect_value(t, inter0.focus.serial, u64(0))
	// A NaN drag with the correct pointer is Invalid and preserves the
	// capture; the same pointer can still finish normally afterwards.
	pt := client_of_t(t, &h, k1, 10, 10)
	testing.expect_value(t, down(&h, pt, 1), Status.Ok)
	testing.expect_value(t, drag(&h, space.Vec2{math.nan_f64(), 0}, 1), Status.Invalid)
	inter1, _ := interaction(&h)
	testing.expect(t, inter1.owner.serial == k1.serial && inter1.pointer == 1, "invalid drag preserves capture")
	dist0 := camera_of_host(t, &h).distance
	testing.expect_value(t, wheel(&h, space.Vec2{math.nan_f64(), 0}, -100, true, {}), Status.Invalid)
	testing.expect_value(t, camera_of_host(t, &h).distance, dist0)
	testing.expect_value(t, up(&h, 1), Status.Ok)
	// Touch identity zero is Invalid (checked before activity), never
	// Wrong_Pointer.
	testing.expect_value(t, touch_move(&h, 0, space.Vec2{10, 10}), Status.Invalid)
	testing.expect_value(t, touch_end(&h, 0, space.Vec2{10, 10}), Status.Invalid)
	// A NaN background move/end is Invalid and leaves the gesture
	// active for the correct pointer; after a clean end the same
	// pointer is Wrong_Pointer.
	testing.expect_value(t, background_begin(&h, space.Vec2{30, 30}, 7, .Orbit), Status.Ok)
	yaw0 := camera_of_host(t, &h).yaw_deg
	testing.expect_value(t, background_move(&h, space.Vec2{math.nan_f64(), 30}, 7), Status.Invalid)
	testing.expect_value(t, camera_of_host(t, &h).yaw_deg, yaw0)
	testing.expect_value(t, background_move(&h, space.Vec2{70, 30}, 7), Status.Ok)
	testing.expect(t, t_close(camera_of_host(t, &h).yaw_deg, yaw0 + 10, 1e-9), "orbit survives an invalid move")
	testing.expect_value(t, background_end(&h, space.Vec2{math.inf_f64(1), 30}, 7), Status.Invalid)
	testing.expect_value(t, background_end(&h, space.Vec2{70, 30}, 7), Status.Ok)
	testing.expect_value(t, background_move(&h, space.Vec2{90, 30}, 7), Status.Wrong_Pointer)
	// save with a nil allocator is Invalid and returns a zeroed,
	// safely destroyable shell (twice).
	nsnap, nst := save(&h, runtime.Allocator{})
	testing.expect_value(t, nst, Status.Invalid)
	testing.expect(t, nsnap.version == 0 && nsnap.docs == nil, "nil-allocator save returns a zero shell")
	snapshot_destroy(&nsnap)
	snapshot_destroy(&nsnap)
	snapshot_destroy(nil)
	// load rejects nil and zero snapshots before touching the epoch.
	zero_snap: Snapshot
	testing.expect_value(t, load(&h, nil), Status.Invalid)
	testing.expect_value(t, load(&h, &zero_snap), Status.Invalid)
	snapshot_destroy(&zero_snap)
	ep, _ := current_epoch(&h)
	testing.expect_value(t, ep, u64(1))
	// A zero host answers Closed from save and load (the busy guard
	// runs before any snapshot check), with a zeroed shell.
	zh: Host
	zsnap, zst := save(&zh, context.allocator)
	testing.expect_value(t, zst, Status.Closed)
	testing.expect_value(t, zsnap.version, u32(0))
	testing.expect_value(t, load(&zh, &zero_snap), Status.Closed)
}

@(test)
test_independent3_remove_reconcile_and_map_counterexamples :: proc(t: ^testing.T) {
	h: Host
	if !t_map_host(t, &h) {
		return
	}
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	root, s1 := map_add(&m, {}, "root", false)
	testing.expect_value(t, s1, Status.Ok)
	// Invalid UTF-8 graph text is rejected by the host add before any
	// node is published; the parent and counts are untouched.
	_, bad_st := map_add(&m, root, "\xff", false)
	testing.expect_value(t, bad_st, Status.Invalid)
	mc1, _ := map_count(&m)
	testing.expect_value(t, mc1, 1)
	live1, _, _ := counts(&h)
	testing.expect_value(t, live1, 1)
	child, s2 := map_add(&m, root, "child", false)
	testing.expect_value(t, s2, Status.Ok)
	// map_save with a nil allocator is Invalid with a zeroed shell;
	// destroying it (and a nil snapshot pointer) is safe.
	nsnap, nst := map_save(&m, runtime.Allocator{})
	testing.expect_value(t, nst, Status.Invalid)
	testing.expect(t, nsnap.version == 0 && nsnap.nodes == nil, "nil-allocator map_save returns a zero shell")
	map_snapshot_destroy(&nsnap)
	map_snapshot_destroy(nil)
	// Infinite centres and stale/zero relink parents are rejected
	// before history is recorded, with the node record unchanged.
	testing.expect_value(t, map_move(&m, child, space.Vec3{math.inf_f64(1), 0, 0}), Status.Invalid)
	cn0, _ := map_node(&m, child)
	testing.expect(t, cn0.centre == space.Vec3{320, 140, 0}, "rejected infinite move leaves centre untouched")
	testing.expect_value(t, map_relink(&m, child, {}), Status.Stale)
	testing.expect_value(t, map_relink(&m, child, Key{epoch = child.epoch + 1, serial = root.serial}), Status.Stale)
	cn1, _ := map_node(&m, child)
	testing.expect_value(t, cn1.parent, root.serial)
	// Collapsing an already-collapsed node succeeds and records a
	// before==after entry: the first undo keeps it collapsed, the
	// second undo expands, so no edit is silently dropped.
	testing.expect_value(t, map_collapse(&m, root, true), Status.Ok)
	testing.expect_value(t, map_collapse(&m, root, true), Status.Ok)
	cc0, _ := connector_count(&h)
	testing.expect_value(t, cc0, 0)
	testing.expect_value(t, map_undo(&m), Status.Ok)
	rn1, _ := map_node(&m, root)
	testing.expect(t, rn1.collapsed, "undo of idempotent collapse keeps the collapsed state")
	testing.expect_value(t, map_undo(&m), Status.Ok)
	rn2, _ := map_node(&m, root)
	testing.expect(t, !rn2.collapsed, "second undo expands the root")
	cp2, _ := get_plane(&h, child)
	testing.expect(t, cp2.visible, "child visible again after both undos")
	// Removing a captured, composing panel reconciles capture, focus
	// and preview in design order: interaction is fully zeroed, the
	// old key is Stale everywhere, the sibling panel is untouched,
	// and the freed serial is never reused.
	pt := client_of_t(t, &h, child, 10, 10)
	testing.expect_value(t, down(&h, pt, 1), Status.Ok)
	target := rc.Optional_Range{true, rc.UTF16_Range{0, 1}}
	testing.expect_value(t, input(&h, child, re.Event{kind = .Mark, text = "m", target = target}), Status.Ok)
	testing.expect_value(t, remove(&h, child), Status.Ok)
	inter, _ := interaction(&h)
	testing.expect(t, inter.focus.serial == 0 && inter.owner.serial == 0 && inter.pointer == 0, "remove of captured composing panel clears interaction")
	_, stale_st := committed_text(&h, child)
	testing.expect_value(t, stale_st, Status.Stale)
	live2, _, _ := counts(&h)
	testing.expect_value(t, live2, 1)
	root_text, _ := committed_text(&h, root)
	testing.expect_value(t, root_text, "root")
	fresh, fst := add(&h, t_plane_at(300), Body{units = 1}, "fresh", false)
	testing.expect_value(t, fst, Status.Ok)
	testing.expect(t, fresh.serial == 3 && fresh.serial != child.serial, "removed serial never reused after reconcile")
}

@(test)
test_independent3_foreign_map_replay_with_load_allocation_failure :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	// Host A authors a three-node map snapshot and keeps editing its
	// own graph history; host B must replay that snapshot by serial
	// into its own (different) scene without mutating A.
	a: Host
	if !t_map_host(t, &a) {
		return
	}
	defer close(&a)
	ma: Map
	testing.expect_value(t, map_init(&ma, &a, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&ma)
	aroot, sa1 := map_add(&ma, {}, "A-root", false)
	achild, sa2 := map_add(&ma, aroot, "A-child", false)
	agrand, sa3 := map_add(&ma, achild, "A-grand", false)
	testing.expect_value(t, sa1, Status.Ok)
	testing.expect_value(t, sa2, Status.Ok)
	testing.expect_value(t, sa3, Status.Ok)
	testing.expect_value(t, map_move(&ma, agrand, space.Vec3{640, 300, 10}), Status.Ok)
	snap, sst := map_save(&ma, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer map_snapshot_destroy(&snap)
	// Host B runs on a failing allocator. With the first staging
	// allocation in map_load forced to fail, the candidate node copy
	// is rejected Out_Of_Memory before the host scene is touched:
	// B epoch, texts and graph count are unchanged.
	state := Fail_State{backing = context.allocator}
	balloc := fail_allocator(&state)
	hb: Host
	bcam := t_cam()
	bcam.distance = 1000
	bvp := space.Viewport{width = 1600, height = 1000}
	testing.expect_value(t, init(&hb, balloc, Capacities{planes = 8, links = 8, spans = 64}, bcam, bvp, style), Status.Ok)
	defer close(&hb)
	mb: Map
	testing.expect_value(t, map_init(&mb, &hb, balloc, 8, 16), Status.Ok)
	defer map_destroy(&mb)
	broot, sb1 := map_add(&mb, {}, "B-root", false)
	testing.expect_value(t, sb1, Status.Ok)
	state.count = 0
	state.fail_at = 1
	testing.expect_value(t, map_load(&mb, &snap), Status.Out_Of_Memory)
	epb0, _ := current_epoch(&hb)
	testing.expect_value(t, epb0, u64(1))
	btxt0, _ := committed_text(&hb, broot)
	testing.expect_value(t, btxt0, "B-root")
	mcb0, _ := map_count(&mb)
	testing.expect_value(t, mcb0, 1)
	// The clean foreign load replays by serial: B texts and graph are
	// replaced, the epoch advances once, history is cleared, and
	// further editing lands on the replayed graph.
	state.fail_at = 0
	testing.expect_value(t, map_load(&mb, &snap), Status.Ok)
	epb, _ := current_epoch(&hb)
	testing.expect_value(t, epb, u64(2))
	mcb, _ := map_count(&mb)
	testing.expect_value(t, mcb, 3)
	nroot := Key{epoch = epb, serial = aroot.serial}
	nchild := Key{epoch = epb, serial = achild.serial}
	ngrand := Key{epoch = epb, serial = agrand.serial}
	rtxt, _ := committed_text(&hb, nroot)
	testing.expect_value(t, rtxt, "A-root")
	gnd, gst := map_node(&mb, ngrand)
	testing.expect_value(t, gst, Status.Ok)
	testing.expect(t, gnd.parent == achild.serial && gnd.centre == space.Vec3{640, 300, 10}, "replayed graph parent and centre by serial")
	testing.expect_value(t, map_undo(&mb), Status.Invalid)
	testing.expect_value(t, focus(&hb, nchild), Status.Ok)
	testing.expect_value(t, input(&hb, nchild, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{7, 7}}}), Status.Ok)
	testing.expect_value(t, input(&hb, nchild, re.Event{kind = .Insert, text = "!"}), Status.Ok)
	ctxt, _ := committed_text(&hb, nchild)
	testing.expect_value(t, ctxt, "A-child!")
	// A is untouched by B replay and editing: epoch, texts, the moved
	// centre and its own undo history all survive.
	epa, _ := current_epoch(&a)
	testing.expect_value(t, epa, u64(1))
	atxt, _ := committed_text(&a, achild)
	testing.expect_value(t, atxt, "A-child")
	agn, _ := map_node(&ma, agrand)
	testing.expect(t, agn.centre == space.Vec3{640, 300, 10}, "source graph centre survives foreign replay")
	// Nil and zero map snapshots are Invalid into the live map, with
	// the epoch unchanged, and destroying them is safe.
	zero_msnap: Map_Snapshot
	testing.expect_value(t, map_load(&mb, nil), Status.Invalid)
	testing.expect_value(t, map_load(&mb, &zero_msnap), Status.Invalid)
	map_snapshot_destroy(&zero_msnap)
	map_snapshot_destroy(nil)
	epb2, _ := current_epoch(&hb)
	testing.expect_value(t, epb2, u64(2))
	// Geometry precedence: with a fresh token, a stale key reports
	// Stale before the reversed-range check, while a live key with
	// the same reversed range reports Invalid.
	recs := make([]space.Plane_Record, 8, context.temp_allocator)
	paints := make([]space.Handle, 8, context.temp_allocator)
	spans := make([]space.Connector_Span, 64, context.temp_allocator)
	works := make([]Work_Item, 8, context.temp_allocator)
	fr, fst := frame(&hb, recs, paints, spans, works)
	testing.expect_value(t, fst, Status.Ok)
	_, ist_stale := ime_bounds(&hb, broot, fr.token, rc.UTF16_Range{3, 1})
	testing.expect_value(t, ist_stale, Status.Stale)
	_, ist_bad := ime_bounds(&hb, nroot, fr.token, rc.UTF16_Range{3, 1})
	testing.expect_value(t, ist_bad, Status.Invalid)
	_, gstale := geometry(&hb, {}, fr.token, nil, nil)
	testing.expect_value(t, gstale, Status.Stale)
}

@(test)
test_independent4_coordinate_copy_and_serial_ownership :: proc(t: ^testing.T) {
	h: Host
	k1, _, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	// client_point rejects non-finite and over-bound panel points as
	// Invalid before any transform; a stale key is Stale before the
	// geometry is even attempted.
	_, nst := client_point(&h, k1, space.Vec2{math.nan_f64(), 0})
	testing.expect_value(t, nst, Status.Invalid)
	_, ist := client_point(&h, k1, space.Vec2{math.inf_f64(1), 0})
	testing.expect_value(t, ist, Status.Invalid)
	_, ost := client_point(&h, k1, space.Vec2{2e9, 0})
	testing.expect_value(t, ost, Status.Invalid)
	_, rst := panel_point(&h, Key{epoch = k1.epoch + 1, serial = k1.serial}, space.Vec2{0, 0})
	testing.expect_value(t, rst, Status.Stale)
	// get_plane/body_of return copies: mutating the returned values
	// cannot reach into the live scene or binding.
	plane, gst := get_plane(&h, k1)
	testing.expect_value(t, gst, Status.Ok)
	plane.centre.x = 9999
	plane2, gst2 := get_plane(&h, k1)
	testing.expect_value(t, gst2, Status.Ok)
	testing.expect_value(t, plane2.centre.x, -150.0)
	body, bst := body_of(&h, k1)
	testing.expect_value(t, bst, Status.Ok)
	body.units = 99
	body.left = 42
	body2, bst2 := body_of(&h, k1)
	testing.expect_value(t, bst2, Status.Ok)
	testing.expect(t, body2.units == 1 && body2.left == 0, "mutating a body copy leaves the binding unchanged")
	// Invalid UTF-8 text is rejected before a serial is issued, so the
	// next valid add takes the next serial with no gap.
	_, bad_st := add(&h, t_plane_at(300), Body{units = 1}, "\xff", false)
	testing.expect_value(t, bad_st, Status.Invalid)
	issued_n, _ := issued(&h)
	testing.expect_value(t, issued_n, u64(2))
	live_n, _, _ := counts(&h)
	testing.expect_value(t, live_n, 2)
	k3, s3 := add(&h, t_plane_at(300), Body{units = 1}, "fresh", false)
	testing.expect_value(t, s3, Status.Ok)
	testing.expect_value(t, k3.serial, u64(3))
}

@(test)
test_independent4_forged_kind_precedence :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	// Pointer kinds are forged shapes for input(): rejected Invalid
	// on the focused panel, ahead of Unfocused on an unfocused panel,
	// and behind Stale for a dead key (lookup runs first).
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Up}), Status.Invalid)
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Drag, x = 1, y = 1}), Status.Invalid)
	testing.expect_value(t, input(&h, k2, re.Event{kind = .Drag, x = 1, y = 1}), Status.Invalid)
	stale_key := Key{epoch = k1.epoch + 1, serial = k1.serial}
	testing.expect_value(t, input(&h, stale_key, re.Event{kind = .Up}), Status.Stale)
	// The forged events changed nothing: text and focus are intact.
	txt, _ := committed_text(&h, k1)
	testing.expect_value(t, txt, "a")
	inter, _ := interaction(&h)
	testing.expect_value(t, inter.focus.serial, k1.serial)
	// Forged-kind Invalid also precedes Hidden: hiding the focused
	// panel reports Invalid for .Up but Hidden for a real insert.
	testing.expect_value(t, set_visible(&h, k1, false), Status.Ok)
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Up}), Status.Invalid)
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Insert, text = "z"}), Status.Hidden)
	testing.expect_value(t, set_visible(&h, k1, true), Status.Ok)
	// On a focused read-only panel the forged kind is Invalid before
	// the Read_Only gate, while a real insert is Read_Only.
	k3, s3 := add(&h, t_plane_at(300), Body{units = 1}, "ro", true)
	testing.expect_value(t, s3, Status.Ok)
	testing.expect_value(t, focus(&h, k3), Status.Ok)
	testing.expect_value(t, input(&h, k3, re.Event{kind = .Up}), Status.Invalid)
	testing.expect_value(t, input(&h, k3, re.Event{kind = .Insert, text = "z"}), Status.Read_Only)
	rotxt, _ := committed_text(&h, k3)
	testing.expect_value(t, rotxt, "ro")
}

@(test)
test_independent4_frame_damage_priority :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	recs := make([]space.Plane_Record, 4, context.temp_allocator)
	paints := make([]space.Handle, 4, context.temp_allocator)
	spans := make([]space.Connector_Span, 16, context.temp_allocator)
	works := make([]Work_Item, 4, context.temp_allocator)
	// Flush the initial layout generations, then damage k2 in one
	// inter-frame interval and k1 in a later one. With focus blurred,
	// the next work list must order the more recently damaged panel
	// first regardless of paint order, carrying matching generations.
	_, fst0 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst0, Status.Ok)
	testing.expect_value(t, focus(&h, k2), Status.Ok)
	testing.expect_value(t, input(&h, k2, re.Event{kind = .Insert, text = "y"}), Status.Ok)
	_, fst_a := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst_a, Status.Ok)
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Insert, text = "z"}), Status.Ok)
	_, fst_b := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst_b, Status.Ok)
	testing.expect_value(t, blur(&h), Status.Ok)
	fr, fst := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst, Status.Ok)
	testing.expect_value(t, len(fr.work), 2)
	if len(fr.work) != 2 {
		return
	}
	testing.expect_value(t, fr.work[0].key.serial, k1.serial)
	testing.expect_value(t, fr.work[1].key.serial, k2.serial)
	testing.expect(t, fr.work[0].changed > fr.work[1].changed, "work order is most-recently-changed first")
	testing.expect(t, !fr.work[0].focused && !fr.work[1].focused, "no work item is focused after blur")
	testing.expect(t, fr.work[0].handle == space.Handle(k1.serial), "first work item handle matches its key")
	testing.expect(t, fr.work[1].handle == space.Handle(k2.serial), "second work item handle matches its key")
	testing.expect(t, fr.work[0].raster_scale > 0 && fr.work[1].raster_scale > 0, "work items carry positive raster scales")
	d1, dst1 := document(&h, k1)
	testing.expect_value(t, dst1, Status.Ok)
	d2, dst2 := document(&h, k2)
	testing.expect_value(t, dst2, Status.Ok)
	testing.expect_value(t, fr.work[0].generation, d1.generation)
	testing.expect_value(t, fr.work[1].generation, d2.generation)
}

@(test)
test_independent4_snapshot_count_and_magic_counterexamples :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 4, spans = 8}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	k1, s1 := add(&h, t_plane_at(-150), Body{units = 1}, "one", false)
	k2, s2 := add(&h, t_plane_at(150), Body{units = 1}, "two", true)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	snap, sst := save(&h, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer snapshot_destroy(&snap)
	// A doc row missing for a live plane breaks the count join: the
	// load is Invalid and the live epoch/texts are untouched.
	full_docs := snap.docs
	snap.docs = snap.docs[:1]
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.docs = full_docs
	ep, _ := current_epoch(&h)
	testing.expect_value(t, ep, u64(1))
	txt1, _ := committed_text(&h, k1)
	testing.expect_value(t, txt1, "one")
	// Symmetrically, a space plane missing for a doc row is Invalid.
	full_planes := snap.space_snap.planes
	snap.space_snap.planes = snap.space_snap.planes[:1]
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.space_snap.planes = full_planes
	ep, _ = current_epoch(&h)
	testing.expect_value(t, ep, u64(1))
	// A tampered magic is rejected before any validation.
	snap.magic = 0
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.magic = SNAPSHOT_MAGIC
	ep, _ = current_epoch(&h)
	testing.expect_value(t, ep, u64(1))
	// With every field restored, the same snapshot loads cleanly,
	// advancing the epoch exactly once and retiring the old keys.
	testing.expect_value(t, load(&h, &snap), Status.Ok)
	ep, _ = current_epoch(&h)
	testing.expect_value(t, ep, u64(2))
	nt1, _ := committed_text(&h, Key{epoch = ep, serial = k1.serial})
	testing.expect_value(t, nt1, "one")
	nt2, _ := committed_text(&h, Key{epoch = ep, serial = k2.serial})
	testing.expect_value(t, nt2, "two")
	_, old_st := committed_text(&h, k1)
	testing.expect_value(t, old_st, Status.Stale)
}

@(test)
test_independent4_map_idempotent_move_relink_history :: proc(t: ^testing.T) {
	h: Host
	if !t_map_host(t, &h) {
		return
	}
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	root, s1 := map_add(&m, {}, "root", false)
	child, s2 := map_add(&m, root, "child", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	cn0, cnst := map_node(&m, child)
	testing.expect_value(t, cnst, Status.Ok)
	testing.expect(t, cn0.centre == space.Vec3{320, 140, 0}, "child placement centre is the derived level position")
	// Moving a node to its current centre succeeds and records a
	// before==after history entry: undo and redo both keep the centre.
	testing.expect_value(t, map_move(&m, child, cn0.centre), Status.Ok)
	testing.expect_value(t, map_undo(&m), Status.Ok)
	cn1, _ := map_node(&m, child)
	testing.expect(t, cn1.centre == cn0.centre, "undo of idempotent move keeps centre")
	testing.expect_value(t, map_redo(&m), Status.Ok)
	cn2, _ := map_node(&m, child)
	testing.expect(t, cn2.centre == cn0.centre, "redo of idempotent move keeps centre")
	// Relinking a node to its current parent likewise succeeds with
	// a before==after entry; undo/redo preserve parent and texts.
	testing.expect_value(t, map_relink(&m, child, root), Status.Ok)
	cn3, _ := map_node(&m, child)
	testing.expect_value(t, cn3.parent, root.serial)
	testing.expect_value(t, map_undo(&m), Status.Ok)
	cn4, _ := map_node(&m, child)
	testing.expect_value(t, cn4.parent, root.serial)
	testing.expect_value(t, map_redo(&m), Status.Ok)
	cc, ccst := connector_count(&h)
	testing.expect_value(t, ccst, Status.Ok)
	testing.expect_value(t, cc, 1)
	rtxt, _ := committed_text(&h, root)
	testing.expect_value(t, rtxt, "root")
	ctxt, _ := committed_text(&h, child)
	testing.expect_value(t, ctxt, "child")
}

@(test)
test_independent4_add_allocation_mid_session :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	// Allocation failures inside add on a host that already owns two
	// panels unwind only the staged panel: both live panels, their
	// texts and the issued high-water survive every failure.
	state := Fail_State{backing = context.allocator}
	alloc := fail_allocator(&state)
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, alloc, Capacities{planes = 4, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	k1, s1 := add(&h, t_plane_at(-150), Body{units = 1}, "one", false)
	k2, s2 := add(&h, t_plane_at(150), Body{units = 1}, "two", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	succeeded := false
	for fail_at in 1 ..< 400 {
		state.count = 0
		state.fail_at = fail_at
		key, ast := add(&h, t_plane_at(300), Body{units = 1}, "three", false)
		if ast == .Ok {
			testing.expect_value(t, key.serial, u64(3))
			succeeded = true
			testing.expect_value(t, remove(&h, key), Status.Ok)
			break
		}
		testing.expect(t, ast == .Out_Of_Memory || ast == .Panel_Error, "failed mid-session add reports allocation failure")
		live_n, _, _ := counts(&h)
		testing.expect_value(t, live_n, 2)
		issued_n, _ := issued(&h)
		testing.expect_value(t, issued_n, u64(2))
		t1, _ := committed_text(&h, k1)
		testing.expect_value(t, t1, "one")
		t2, _ := committed_text(&h, k2)
		testing.expect_value(t, t2, "two")
	}
	testing.expect(t, succeeded, "mid-session add allocation sweep eventually succeeds")
	// The successful sweep add consumed serial 3 (then removed); a
	// clean retry takes the next fresh serial, never a recycled one.
	state.fail_at = 0
	k4, s4 := add(&h, t_plane_at(300), Body{units = 1}, "four", false)
	testing.expect_value(t, s4, Status.Ok)
	testing.expect_value(t, k4.serial, u64(4))
}

@(test)
test_independent5_fov60_witnesses :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	// Independent forward witnesses at FOV 60 degrees, where the focal
	// length 900 / (2 tan(30deg)) is not the fov-90 special case the
	// earlier oracles used: orthographic divides the focal-scaled world
	// offset by the camera distance, perspective by the view depth.
	cam := t_cam()
	cam.fov_deg = 60
	cam.distance = 500
	vp := space.Viewport{origin = {10, 20}, width = 800, height = 900}
	h: Host
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, cam, vp, style), Status.Ok)
	defer close(&h)
	plane := space.Plane{centre = {0, 0, 100}, orientation = {0, 0, 0, 1}, width = 240, height = 160, scale = 2, visible = true, billboard = false}
	body := Body{left = 12, top = 8, right = 20, bottom = 16, units = 0.5}
	key, ast := add(&h, plane, body, "fov60", false)
	testing.expect_value(t, ast, Status.Ok)
	focal := 900.0 / (2 * math.tan(0.52359877559829887307710723054658))
	pts := [3]space.Vec2{{0, 0}, {100, 60}, {416, 272}}
	for pt in pts {
		lx := pt.x * body.units + body.left
		ly := pt.y * body.units + body.top
		wx := (lx - plane.width / 2) * plane.scale
		wy := (plane.height / 2 - ly) * plane.scale
		want_o := space.Vec2{410 + focal * wx / 500, 470 - focal * wy / 500}
		got, gst := client_point(&h, key, pt)
		testing.expect_value(t, gst, Status.Ok)
		testing.expect(t, t_close(got.x, want_o.x, 1e-6) && t_close(got.y, want_o.y, 1e-6), "fov60 orthographic forward witness mismatch")
		back, bst := panel_point(&h, key, want_o)
		testing.expect_value(t, bst, Status.Ok)
		testing.expect(t, t_close(back.x, pt.x, 1e-5) && t_close(back.y, pt.y, 1e-5), "fov60 orthographic inverse witness mismatch")
	}
	pcam := cam
	pcam.projection = .Perspective
	testing.expect_value(t, set_camera(&h, pcam), Status.Ok)
	for pt in pts {
		lx := pt.x * body.units + body.left
		ly := pt.y * body.units + body.top
		wx := (lx - plane.width / 2) * plane.scale
		wy := (plane.height / 2 - ly) * plane.scale
		// Identity orientation, centre z=100: depth = 500 - 100 = 400.
		want_p := space.Vec2{410 + focal * wx / 400, 470 - focal * wy / 400}
		got, gst := client_point(&h, key, pt)
		testing.expect_value(t, gst, Status.Ok)
		testing.expect(t, t_close(got.x, want_p.x, 1e-6) && t_close(got.y, want_p.y, 1e-6), "fov60 perspective forward witness mismatch")
		back, bst := panel_point(&h, key, want_p)
		testing.expect_value(t, bst, Status.Ok)
		testing.expect(t, t_close(back.x, pt.x, 1e-5) && t_close(back.y, pt.y, 1e-5), "fov60 perspective inverse witness mismatch")
	}
}

@(test)
test_independent5_map_sibling_golden_circle :: proc(t: ^testing.T) {
	h: Host
	if !t_map_host(t, &h) {
		return
	}
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	root, s0 := map_add(&m, {}, "root", false)
	testing.expect_value(t, s0, Status.Ok)
	// Siblings sit on the radius-140 circle in YZ at successive golden
	// angles (2.39996322972865332 rad), one +320 level out in X. The
	// oracle recomputes every sibling, not just the first at angle 0.
	golden := 2.39996322972865332
	child2: Key
	for i in 0 ..< 4 {
		child, st := map_add(&m, root, "child", false)
		testing.expect_value(t, st, Status.Ok)
		if i == 2 {
			child2 = child
		}
		ang := f64(i) * golden
		want := space.Vec3{320, 140 * math.cos(ang), 140 * math.sin(ang)}
		nd, nst := map_node(&m, child)
		testing.expect_value(t, nst, Status.Ok)
		testing.expect(t, t_close(nd.centre.x, want.x, 1e-9) && t_close(nd.centre.y, want.y, 1e-9) && t_close(nd.centre.z, want.z, 1e-9), "sibling centre on the golden-angle circle")
		pt, pst := get_plane(&h, child)
		testing.expect_value(t, pst, Status.Ok)
		testing.expect(t, pt.centre == want, "sibling plane centre matches the derived centre")
	}
	// A grandchild under the third child starts a fresh circle at that
	// child's centre plus one level.
	grand, gs := map_add(&m, child2, "grand", false)
	testing.expect_value(t, gs, Status.Ok)
	pnd, _ := map_node(&m, child2)
	gnd, gst := map_node(&m, grand)
	testing.expect_value(t, gst, Status.Ok)
	testing.expect(t, t_close(gnd.centre.x, pnd.centre.x + 320, 1e-9) && t_close(gnd.centre.y, pnd.centre.y + 140, 1e-9) && t_close(gnd.centre.z, pnd.centre.z, 1e-9), "grandchild centre derives from its parent centre")
	cc, _ := connector_count(&h)
	testing.expect_value(t, cc, 5)
	found := false
	for i in 0 ..< cc {
		conn, cok := connector_at(&h, i)
		if cok && conn.id == grand.serial {
			found = true
			testing.expect(t, u64(conn.from.handle) == child2.serial && u64(conn.to.handle) == grand.serial, "grandchild connector endpoints")
			testing.expect(t, conn.from.u == 1 && conn.to.u == 0 && conn.from.v == 0.5 && conn.to.v == 0.5, "grandchild connector anchors")
		}
	}
	testing.expect(t, found, "grandchild connector published")
}

@(test)
test_independent5_flight_interrupted_by_orbit_zoom_setcamera :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 1, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	target := t_cam()
	target.target = {200, 0, 0}
	target.yaw_deg = 90
	target.pitch_deg = 20
	target.distance = 1200
	// orbit interrupts: the interpolated midpoint (yaw 45, distance 600)
	// moves by the orbit delta only, and a late tick cannot resume.
	testing.expect_value(t, fly_to(&h, target, 1000), Status.Ok)
	testing.expect_value(t, tick(&h, 500), Status.Ok)
	mid := camera_of_host(t, &h)
	testing.expect(t, t_close(mid.yaw_deg, 45, 1e-9) && t_close(mid.distance, 600, 1e-7), "flight midpoint before orbit interrupt")
	testing.expect_value(t, orbit(&h, 10, 0), Status.Ok)
	post_orbit := camera_of_host(t, &h)
	testing.expect(t, t_close(post_orbit.yaw_deg, 55, 1e-9) && t_close(post_orbit.distance, 600, 1e-7), "orbit applies on the interpolated camera")
	testing.expect_value(t, tick(&h, 900), Status.Ok)
	testing.expect(t, camera_of_host(t, &h) == post_orbit, "late tick after orbit interrupt is inert")
	// zoom interrupts likewise: distance doubles from the interpolated
	// value at the interruption point, then ticks stay inert.
	testing.expect_value(t, fly_to(&h, target, 1000), Status.Ok)
	testing.expect_value(t, tick(&h, 250), Status.Ok)
	dist_at := camera_of_host(t, &h).distance
	testing.expect_value(t, zoom(&h, 2), Status.Ok)
	post_zoom := camera_of_host(t, &h)
	testing.expect(t, t_close(post_zoom.distance, dist_at * 2, 1e-9), "zoom doubles the interpolated distance")
	testing.expect_value(t, tick(&h, 900), Status.Ok)
	testing.expect(t, camera_of_host(t, &h) == post_zoom, "late tick after zoom interrupt is inert")
	// set_camera interrupts and installs its camera verbatim.
	testing.expect_value(t, fly_to(&h, target, 1000), Status.Ok)
	testing.expect_value(t, tick(&h, 250), Status.Ok)
	testing.expect_value(t, set_camera(&h, t_cam()), Status.Ok)
	installed := camera_of_host(t, &h)
	testing.expect(t, installed.distance == 300 && installed.yaw_deg == 0 && installed.target == space.Vec3{}, "set_camera installs the base camera")
	testing.expect_value(t, tick(&h, 900), Status.Ok)
	testing.expect(t, camera_of_host(t, &h) == installed, "late tick after set_camera interrupt is inert")
	// resize does NOT stop a flight: the tick after a resize still
	// lands on the flight midpoint.
	testing.expect_value(t, fly_to(&h, target, 1000), Status.Ok)
	testing.expect_value(t, tick(&h, 250), Status.Ok)
	testing.expect_value(t, resize(&h, space.Viewport{width = 1024, height = 768}), Status.Ok)
	testing.expect_value(t, tick(&h, 500), Status.Ok)
	after := camera_of_host(t, &h)
	testing.expect(t, t_close(after.yaw_deg, 45, 1e-9) && t_close(after.distance, 600, 1e-7), "resize leaves the flight running to its midpoint")
	testing.expect_value(t, tick(&h, 1000), Status.Ok)
	landed := camera_of_host(t, &h)
	testing.expect(t, t_close(landed.yaw_deg, 90, 1e-9) && t_close(landed.distance, 1200, 1e-7) && t_close(landed.target.x, 200, 1e-9), "resized flight still lands on its target")
}

@(test)
test_independent5_utf16_astral_editing_and_ime :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	// "a" + U+1F600 (one scalar, two UTF-16 units) + "b": UTF-16 length 4.
	plane := space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
	key, ast := add(&h, plane, Body{units = 1}, "a😀b", false)
	testing.expect_value(t, ast, Status.Ok)
	testing.expect_value(t, focus(&h, key), Status.Ok)
	recs := make([]space.Plane_Record, 2, context.temp_allocator)
	paints := make([]space.Handle, 2, context.temp_allocator)
	spans := make([]space.Connector_Span, 4, context.temp_allocator)
	works := make([]Work_Item, 2, context.temp_allocator)
	fr, fst := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst, Status.Ok)
	// The whole text bounds as one IME quad; a range starting past its
	// UTF-16 length misses, and a reversed range is Invalid.
	q, qst := ime_bounds(&h, key, fr.token, rc.UTF16_Range{0, 4})
	testing.expect_value(t, qst, Status.Ok)
	testing.expect(t, q.max.x > q.min.x, "astral text IME quad has width")
	_, mst := ime_bounds(&h, key, fr.token, rc.UTF16_Range{5, 6})
	testing.expect_value(t, mst, Status.Miss)
	_, ist := ime_bounds(&h, key, fr.token, rc.UTF16_Range{3, 1})
	testing.expect_value(t, ist, Status.Invalid)
	// UTF-16 units [1,3) select exactly the astral scalar: replacing it
	// keeps both ASCII neighbours intact.
	testing.expect_value(t, input(&h, key, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{1, 3}}}), Status.Ok)
	testing.expect_value(t, input(&h, key, re.Event{kind = .Insert, text = "Z"}), Status.Ok)
	txt, _ := committed_text(&h, key)
	testing.expect_value(t, txt, "aZb")
	// The trailing scalar is now UTF-16 units [2,3).
	testing.expect_value(t, input(&h, key, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{2, 3}}}), Status.Ok)
	testing.expect_value(t, input(&h, key, re.Event{kind = .Insert, text = "!"}), Status.Ok)
	txt2, _ := committed_text(&h, key)
	testing.expect_value(t, txt2, "aZ!")
	// Panel history undoes the second replacement exactly.
	testing.expect_value(t, panel_history(&h, key, false), Status.Ok)
	txt3, _ := committed_text(&h, key)
	testing.expect_value(t, txt3, "aZb")
}

@(test)
test_independent5_snapshot_issued_gap_connector_and_serial_tamper :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 4, spans = 8}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	k1, s1 := add(&h, t_plane_at(-300), Body{units = 1}, "one", false)
	k2, s2 := add(&h, t_plane_at(0), Body{units = 1}, "two", false)
	k3, s3 := add(&h, t_plane_at(300), Body{units = 1}, "three", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	// Removing the middle panel leaves an issued gap: serial 2 is gone
	// but the high-water stays 3 across save/load.
	testing.expect_value(t, remove(&h, k2), Status.Ok)
	conn := Connector {
		id = 7,
		from = host_element_anchor(k1, 1, 0.5),
		to = host_element_anchor(k3, 0, 0.5),
		kind = .Cubic,
		tangent0 = {160, 0, 0},
		tangent1 = {160, 0, 0},
		stroke_width = 1,
		color = {1, 1, 1, 1},
	}
	one := [1]Connector{conn}
	testing.expect_value(t, set_connectors(&h, one[:]), Status.Ok)
	snap, sst := save(&h, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer snapshot_destroy(&snap)
	testing.expect(t, len(snap.docs) == 2 && snap.space_snap.issued == 3, "snapshot carries the issued gap")
	// A doc serial above the issued high-water is Invalid before any
	// staging; the live epoch and texts are untouched.
	saved_serial := snap.docs[0].serial
	snap.docs[0].serial = 99
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.docs[0].serial = saved_serial
	// A dangling connector endpoint in the space snapshot is Stale
	// from the space restore validation, with the live scene intact.
	testing.expect(t, len(snap.space_snap.connectors) == 1, "snapshot carries one connector")
	saved_handle := snap.space_snap.connectors[0].to.handle
	snap.space_snap.connectors[0].to.handle = space.Handle(9999)
	testing.expect_value(t, load(&h, &snap), Status.Stale)
	snap.space_snap.connectors[0].to.handle = saved_handle
	ep0, _ := current_epoch(&h)
	testing.expect_value(t, ep0, u64(1))
	// The pristine snapshot loads: connector and gap survive, texts
	// rejoin by serial, and the next add takes serial 4, never 2.
	testing.expect_value(t, load(&h, &snap), Status.Ok)
	ep, _ := current_epoch(&h)
	testing.expect_value(t, ep, u64(2))
	cc, _ := connector_count(&h)
	testing.expect_value(t, cc, 1)
	got_conn, cok := connector_at(&h, 0)
	testing.expect(t, cok && got_conn.id == 7, "connector survives save/load")
	testing.expect(t, u64(got_conn.from.handle) == k1.serial && u64(got_conn.to.handle) == k3.serial, "connector endpoints survive by serial")
	issued_n, _ := issued(&h)
	testing.expect_value(t, issued_n, u64(3))
	nt1, _ := committed_text(&h, Key{epoch = ep, serial = k1.serial})
	testing.expect_value(t, nt1, "one")
	nt3, _ := committed_text(&h, Key{epoch = ep, serial = k3.serial})
	testing.expect_value(t, nt3, "three")
	_, gap_st := committed_text(&h, Key{epoch = ep, serial = k2.serial})
	testing.expect_value(t, gap_st, Status.Stale)
	k4, s4 := add(&h, t_plane_at(600), Body{units = 1}, "four", false)
	testing.expect_value(t, s4, Status.Ok)
	testing.expect_value(t, k4.serial, u64(4))
}

@(test)
test_independent5_map_snapshot_connector_order_tamper :: proc(t: ^testing.T) {
	h: Host
	if !t_map_host(t, &h) {
		return
	}
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	root, s1 := map_add(&m, {}, "root", false)
	child_a, s2 := map_add(&m, root, "child-a", false)
	child_b, s3 := map_add(&m, root, "child-b", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	snap, sst := map_save(&m, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer map_snapshot_destroy(&snap)
	conns := snap.host_snap.space_snap.connectors
	testing.expect(t, len(conns) == 2 && conns[0].id != conns[1].id, "map snapshot carries two distinct connectors")
	// The derived connector list is validated in order: swapping the
	// two rows is Invalid even though the set is unchanged.
	tmp := conns[0]
	conns[0] = conns[1]
	conns[1] = tmp
	testing.expect_value(t, map_load(&m, &snap), Status.Invalid)
	ep0, _ := current_epoch(&h)
	testing.expect_value(t, ep0, u64(1))
	mc, _ := map_count(&m)
	testing.expect_value(t, mc, 3)
	rtxt, _ := committed_text(&h, root)
	testing.expect_value(t, rtxt, "root")
	cc0, _ := connector_count(&h)
	testing.expect_value(t, cc0, 2)
	// Restoring the order lets the same snapshot load cleanly.
	tmp = conns[0]
	conns[0] = conns[1]
	conns[1] = tmp
	testing.expect_value(t, map_load(&m, &snap), Status.Ok)
	ep, _ := current_epoch(&h)
	testing.expect_value(t, ep, u64(2))
	child_serials := [2]u64{child_a.serial, child_b.serial}
	for serial in child_serials {
		nd, nst := map_node(&m, Key{epoch = ep, serial = serial})
		testing.expect_value(t, nst, Status.Ok)
		testing.expect_value(t, nd.parent, root.serial)
	}
}

@(test)
test_independent5_load_allocation_sweep_populated :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	// Failing-allocator sweep through staged candidate construction in
	// load on a populated host (three docs plus a connector): every
	// injected failure leaves the live epoch, keys and texts intact,
	// and the candidate unwinds leak-free under bad-memory tracking.
	state := Fail_State{backing = context.allocator}
	alloc := fail_allocator(&state)
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, alloc, Capacities{planes = 4, links = 4, spans = 8}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	k1, s1 := add(&h, t_plane_at(-300), Body{units = 1}, "one", false)
	k2, s2 := add(&h, t_plane_at(0), Body{units = 1}, "two", true)
	k3, s3 := add(&h, t_plane_at(300), Body{units = 1}, "three", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	conn := Connector {
		id = 9,
		from = host_element_anchor(k1, 1, 0.5),
		to = host_element_anchor(k3, 0, 0.5),
		kind = .Cubic,
		tangent0 = {160, 0, 0},
		tangent1 = {160, 0, 0},
		stroke_width = 1,
		color = {1, 1, 1, 1},
	}
	one := [1]Connector{conn}
	testing.expect_value(t, set_connectors(&h, one[:]), Status.Ok)
	snap, sst := save(&h, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer snapshot_destroy(&snap)
	succeeded := false
	for fail_at in 1 ..< 1200 {
		state.count = 0
		state.fail_at = fail_at
		lst := load(&h, &snap)
		if lst == .Ok {
			succeeded = true
			break
		}
		testing.expect(t, lst == .Out_Of_Memory || lst == .Panel_Error, "failed load reports allocation failure")
		ep, _ := current_epoch(&h)
		testing.expect_value(t, ep, u64(1))
		keys3 := [3]Key{k1, k2, k3}
		for key in keys3 {
			txt, tst := committed_text(&h, key)
			testing.expect_value(t, tst, Status.Ok)
			testing.expect(t, len(txt) > 0, "live texts intact after failed load")
		}
	}
	testing.expect(t, succeeded, "load allocation sweep eventually succeeds")
	ep, _ := current_epoch(&h)
	testing.expect_value(t, ep, u64(2))
	nt2, nt2st := committed_text(&h, Key{epoch = ep, serial = k2.serial})
	testing.expect_value(t, nt2st, Status.Ok)
	testing.expect_value(t, nt2, "two")
	_, old_st := committed_text(&h, k1)
	testing.expect_value(t, old_st, Status.Stale)
	cc, _ := connector_count(&h)
	testing.expect_value(t, cc, 1)
}

@(test)
test_review_overlap_misleading_centre_depth :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	// The odin/space paint/pick witness (geometry_test.odin
	// test_witness_paint_and_pick) scaled by 10: distance 10000,
	// 20000x20000 viewport, midpoint (10000, 10000). The small
	// plane's centre depth is 9800, the tilted plane's is 10000,
	// so centre depth alone orders [tilted, small]; at the overlap
	// centroid (client 10800, 10000) the tilted surface depth is
	// 9600, so space paints [small, tilted] and pick returns the
	// deeper-centre tilted plane. A centre-depth sort would pick
	// the small plane instead, so this down routing distinguishes
	// the two orderings for real.
	cam := t_cam()
	cam.distance = 10000
	vp := space.Viewport{width = 20000, height = 20000}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, cam, vp, style), Status.Ok)
	defer close(&h)
	small := space.Plane{centre = {800, 0, 200}, orientation = {0, 0, 0, 1}, width = 200, height = 200, scale = 1, visible = true, billboard = true}
	ang := -math.atan2(f64(1), f64(2))
	tq := space.Quat{0, math.sin(ang / 2), 0, math.cos(ang / 2)}
	tilted := space.Plane{centre = {0, 0, 0}, orientation = tq, width = 1000 * math.sqrt(f64(5)), height = 200, scale = 1, visible = true, billboard = false}
	small_text, ferr := strings.repeat("small line\n", 10, context.temp_allocator)
	testing.expect(t, ferr == nil, "small text fixture")
	tilted_text, terr := strings.repeat("tilted line with several more words here\n", 10, context.temp_allocator)
	testing.expect(t, terr == nil, "tilted text fixture")
	ks, ss := add(&h, small, Body{units = 1}, small_text, false)
	// Units 10 keeps the tilted panel 223 points wide so the
	// overlap point's panel coordinates stay inside the first
	// text row instead of far past the end of a line.
	tilt_body := Body{units = 10}
	kb, sb := add(&h, tilted, tilt_body, tilted_text, false)
	testing.expect_value(t, ss, Status.Ok)
	testing.expect_value(t, sb, Status.Ok)
	// Panel point on the tilted plane whose world point is the
	// overlap centroid (800, 0, 400): plane-local x is the
	// half-width (500*sqrt(5)) plus 2000/sqrt(5) along the plane
	// axis from its centre; panel x divides that by units.
	pan_pt := space.Vec2{(500 * math.sqrt(f64(5)) + 2000 / math.sqrt(f64(5))) / 10, 10}
	world_b := t_plane_world(tilted, tilt_body, pan_pt)
	testing.expect(t, t_close(world_b.x, 800, 1e-6) && t_close(world_b.z, 400, 1e-6), "oracle: tilted panel point is the overlap centroid")
	testing.expect(t, world_b.z > small.centre.z, "oracle: tilted surface is closer than the small plane at the centroid")
	pt := client_of_t(t, &h, kb, pan_pt.x, pan_pt.y)
	testing.expect(t, t_close(pt.x, 10800, 1e-4) && t_close(pt.y, 10000, 1e-4), "centroid client point")
	_, pst := panel_point(&h, ks, pt)
	testing.expect_value(t, pst, Status.Ok)
	// Paint must place the deeper-centre tilted plane foremost,
	// reversing centre-depth order, and down must route to it.
	recs := make([]space.Plane_Record, 4, context.temp_allocator)
	paints := make([]space.Handle, 4, context.temp_allocator)
	spans := make([]space.Connector_Span, 4, context.temp_allocator)
	works := make([]Work_Item, 4, context.temp_allocator)
	fr, fst := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst, Status.Ok)
	testing.expect_value(t, len(fr.paint), 2)
	r_small: space.Plane_Record
	r_tilted: space.Plane_Record
	for rec in fr.records {
		if rec.handle == space.Handle(ks.serial) {
			r_small = rec
		}
		if rec.handle == space.Handle(kb.serial) {
			r_tilted = rec
		}
	}
	testing.expect(t, r_tilted.centre_depth > r_small.centre_depth, "tilted centre depth is deeper: centre order alone would pick small")
	if len(fr.paint) == 2 {
		testing.expect(t, fr.paint[1] == space.Handle(kb.serial) && fr.paint[0] == space.Handle(ks.serial), "paint places tilted foremost despite deeper centre")
	}
	testing.expect_value(t, down(&h, pt, 1), Status.Ok)
	inter, _ := interaction(&h)
	testing.expect(t, inter.focus.serial == kb.serial && inter.owner.serial == kb.serial, "down routes to the deeper-centre tilted plane at the overlap")
	testing.expect_value(t, up(&h, 1), Status.Ok)
}

@(test)
test_review_panel_point_narrowing_bound :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	// units 1e-6 on a 1x1 plane at scale 1e6: the panel extent is
	// exactly 1e6 points (admitted), but a far client point maps
	// to 2e7 panel points, at or beyond the 1e7 f32 narrowing
	// boundary, and must be rejected rather than narrowed.
	plane := space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 1, height = 1, scale = 1e6, visible = true, billboard = true}
	key, ast := add(&h, plane, Body{units = 1e-6}, "tiny", false)
	testing.expect_value(t, ast, Status.Ok)
	_, pst := panel_point(&h, key, space.Vec2{400 + 20000000, 300})
	testing.expect(t, pst == .Miss, "panel point at 2e7 is rejected before f32 narrowing")
	_, cst := client_point(&h, key, space.Vec2{1e7, 0})
	testing.expect_value(t, cst, Status.Invalid)
	_, cst2 := client_point(&h, key, space.Vec2{-1e7, 0})
	testing.expect_value(t, cst2, Status.Invalid)
	ok_pt, ost := client_point(&h, key, space.Vec2{100, 0})
	testing.expect_value(t, ost, Status.Ok)
	_ = ok_pt
}

@(test)
test_review_scrolled_fragments_scroll12_and_clipping :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	long_text, lerr := strings.repeat("line one\nline two words here\n", 20, context.temp_allocator)
	testing.expect(t, lerr == nil, "scrolled fragment fixture")
	plane := space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
	key, ast := add(&h, plane, Body{units = 1}, long_text, false)
	testing.expect_value(t, ast, Status.Ok)
	recs := make([]space.Plane_Record, 2, context.temp_allocator)
	paints := make([]space.Handle, 2, context.temp_allocator)
	spans := make([]space.Connector_Span, 4, context.temp_allocator)
	works := make([]Work_Item, 2, context.temp_allocator)
	testing.expect_value(t, focus(&h, key), Status.Ok)
	line2 := rc.Optional_Range{true, rc.UTF16_Range{9, 14}}
	testing.expect_value(t, input(&h, key, re.Event{kind = .Select, target = line2}), Status.Ok)
	fr1, fst1 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst1, Status.Ok)
	sel_buf := make([]Quad, 4, context.temp_allocator)
	geo1, gst1 := geometry(&h, key, fr1.token, sel_buf, nil)
	testing.expect_value(t, gst1, Status.Ok)
	// A non-empty selection has no caret fragment in the layout
	// view (the selection replaces the caret), so the caret
	// witness uses a collapsed selection on the same row.
	testing.expect(t, geo1.selection_count >= 1, "selection before scroll")
	ime1, ist1 := ime_bounds(&h, key, fr1.token, rc.UTF16_Range{9, 14})
	testing.expect_value(t, ist1, Status.Ok)
	testing.expect_value(t, input(&h, key, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{9, 9}}}), Status.Ok)
	frc1, _ := frame(&h, recs, paints, spans, works)
	geo_c1, gcst1 := geometry(&h, key, frc1.token, sel_buf, nil)
	testing.expect_value(t, gcst1, Status.Ok)
	testing.expect(t, geo_c1.caret_valid, "collapsed caret on line two before scroll")
	testing.expect_value(t, input(&h, key, re.Event{kind = .Select, target = line2}), Status.Ok)
	// Scroll exactly 12: a document y of 28 (line two, row y 20..40)
	// appears at panel y 16, and every fragment shifts by 12 once.
	testing.expect_value(t, wheel(&h, client_of_t(t, &h, key, 10, 10), -12, true, {}), Status.Ok)
	doc_s, _ := document(&h, key)
	testing.expect(t, abs(doc_s.scroll_y - 12) <= 1e-3, "scroll is exactly 12")
	fr2, fst2 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst2, Status.Ok)
	geo2, gst2 := geometry(&h, key, fr2.token, sel_buf, nil)
	testing.expect_value(t, gst2, Status.Ok)
	testing.expect(t, geo2.selection_count >= 1, "selection after scroll 12")
	ime2, ist2 := ime_bounds(&h, key, fr2.token, rc.UTF16_Range{9, 14})
	testing.expect_value(t, ist2, Status.Ok)
	sel2_first := sel_buf[0]
	testing.expect_value(t, input(&h, key, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{9, 9}}}), Status.Ok)
	frc2, _ := frame(&h, recs, paints, spans, works)
	geo_c2, gcst2 := geometry(&h, key, frc2.token, sel_buf, nil)
	testing.expect_value(t, gcst2, Status.Ok)
	testing.expect(t, geo_c2.caret_valid, "collapsed caret on line two after scroll 12")
	testing.expect(t, abs((geo_c1.caret.min.y - geo_c2.caret.min.y) - 12) <= 1e-3, "scrolled caret shift within 1e-3")
	testing.expect(t, geo2.selection_count >= 1 && abs(sel2_first.min.y - ime2.min.y) <= 1e-3, "scrolled selection aligns with IME fragment")
	testing.expect(t, abs((ime1.min.y - ime2.min.y) - 12) <= 1e-3, "scrolled IME shift within 1e-3")
	ime_tl_panel, ipt_st := panel_point(&h, key, ime2.tl)
	testing.expect_value(t, ipt_st, Status.Ok)
	testing.expect(t, abs((ime_tl_panel.y + 8) - 16) <= 1e-3, "document y 28 appears at panel y 16 after scroll 12")
	// Partial clipping: select the first line, scrolled by 12 its
	// rect is y -12..8, clipped to panel y 0..8.
	testing.expect_value(t, input(&h, key, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{0, 4}}}), Status.Ok)
	fr3, _ := frame(&h, recs, paints, spans, works)
	geo3, gst3 := geometry(&h, key, fr3.token, sel_buf, nil)
	testing.expect_value(t, gst3, Status.Ok)
	testing.expect(t, geo3.selection_count >= 1, "partially scrolled-off selection is clipped, not dropped")
	if geo3.selection_count >= 1 {
		top_panel, tp_st := panel_point(&h, key, sel_buf[0].tl)
		testing.expect_value(t, tp_st, Status.Ok)
		testing.expect(t, abs(top_panel.y) <= 1e-3, "clipped selection top sits at panel y 0")
	}
	// Wholly scrolled off: scroll far past the first line.
	for _ in 0 ..< 10 {
		testing.expect_value(t, wheel(&h, client_of_t(t, &h, key, 10, 10), -100, true, {}), Status.Ok)
	}
	fr4, _ := frame(&h, recs, paints, spans, works)
	geo4, gst4 := geometry(&h, key, fr4.token, sel_buf, nil)
	testing.expect_value(t, gst4, Status.Ok)
	testing.expect_value(t, geo4.selection_count, 0)
	// The clipping helper itself: zero-width rects inside the panel
	// are retained, partial rects clip, wholly-outside rects omit.
	zr, zok := clip_panel_rect(rl.Rect{10, 5, 0, 20}, 200, 100)
	testing.expect(t, zok && zr.w == 0 && zr.y == 5 && zr.h == 20, "zero-width visible rect retained by clipping")
	pr, pok := clip_panel_rect(rl.Rect{-5, -5, 20, 20}, 200, 100)
	testing.expect(t, pok && pr.x == 0 && pr.y == 0 && pr.w == 15 && pr.h == 15, "partial rect clipped to panel bounds")
	_, ook := clip_panel_rect(rl.Rect{0, -50, 10, 20}, 200, 100)
	testing.expect(t, !ook, "wholly scrolled-off rect omitted by clipping")
}

@(test)
test_review_failed_captured_drag_inverse :: proc(t: ^testing.T) {
	h: Host
	k1, _, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	pt := client_of_t(t, &h, k1, 10, 10)
	testing.expect_value(t, down(&h, pt, 1), Status.Ok)
	inter0, _ := interaction(&h)
	testing.expect(t, inter0.owner.serial == k1.serial && inter0.pointer == 1, "capture held before the failed inverse")
	tok_before, _ := current_token(&h)
	// Rotate the captured plane edge-on to the camera: the
	// unrestricted inverse no longer exists, so the drag must
	// cancel capture, invalidate the editor and bump revision.
	plane, _ := get_plane(&h, k1)
	s2 := math.sqrt(0.5)
	plane.orientation = {0, s2, 0, s2}
	plane.billboard = false
	testing.expect_value(t, update(&h, k1, plane), Status.Ok)
	dst := drag(&h, pt, 1)
	testing.expect(t, dst != .Ok, "failed captured inverse is not Ok")
	inter1, _ := interaction(&h)
	testing.expect(t, inter1.owner.serial == 0 && inter1.pointer == 0, "failed inverse cancels capture")
	testing.expect_value(t, inter1.focus.serial, u64(0))
	tok_after, _ := current_token(&h)
	testing.expect(t, tok_after.revision > tok_before.revision, "failed inverse bumps revision so old tokens retire")
	doc, _ := document(&h, k1)
	testing.expect(t, !doc.focused && !doc.dragging, "failed inverse invalidates the editor")
	testing.expect_value(t, drag(&h, pt, 1), Status.Wrong_Pointer)
}

@(test)
test_review_pinch_pan_failure_rollback :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	// Park the camera target near the +x bound. The pinch zoom
	// factor is old/new separation = 4e8/6e8 != 1 (distance 300
	// would become 200), then the midpoint pan (-5e8) would push
	// the target past 1e9 and fail in space.pan. The whole pinch
	// move must roll back: distance proves the zoom was undone
	// (a factor-1 zoom would pass even with the rollback deleted),
	// and the staged finger positions stay uncorrupted.
	cam0 := t_cam()
	cam0.target = {9e8, 0, 0}
	testing.expect_value(t, set_camera(&h, cam0), Status.Ok)
	testing.expect_value(t, touch_begin(&h, 41, space.Vec2{0, 0}), Status.Ok)
	testing.expect_value(t, touch_begin(&h, 42, space.Vec2{4e8, 0}), Status.Ok)
	before := camera_of_host(t, &h)
	testing.expect(t, t_close(before.distance, 300, 1e-9), "pinch starts at distance 300")
	pst := touch_move(&h, 42, space.Vec2{-6e8, 0})
	testing.expect_value(t, pst, Status.Invalid)
	after_fail := camera_of_host(t, &h)
	testing.expect(t, after_fail == before, "pan-failed pinch rolls zoom and pan back exactly")
	testing.expect(t, t_close(after_fail.distance, 300, 1e-9), "zoom factor 4/6 was rolled back, not left at 200")
	// Finger 41 now moves: with rolled-back positions (finger 42
	// still at 4e8) the midpoint delta is +50 (target.x drops by
	// ~50 at k=1); with a corrupted stored position for finger 42
	// the pan would overflow again.
	testing.expect_value(t, touch_move(&h, 41, space.Vec2{100, 0}), Status.Ok)
	after_ok := camera_of_host(t, &h)
	testing.expect(t, abs(after_ok.target.x - (9e8 - 50)) <= 0.01, "pinch after rollback pans from the uncorrupted midpoint")
	testing.expect_value(t, touch_end(&h, 41, space.Vec2{100, 0}), Status.Ok)
	testing.expect_value(t, touch_end(&h, 42, space.Vec2{4e8, 0}), Status.Ok)
}

@(test)
test_review_touch_tap_blur_and_mouse_guard :: proc(t: ^testing.T) {
	h: Host
	k1, _, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	// A background touch owns its orbit gesture: mouse
	// background_move/end and cancel must not steer or clear it.
	testing.expect_value(t, touch_begin(&h, 51, space.Vec2{30, 30}), Status.Ok)
	testing.expect_value(t, background_move(&h, space.Vec2{70, 30}, 51), Status.Busy)
	testing.expect_value(t, background_end(&h, space.Vec2{30, 30}, 51), Status.Busy)
	testing.expect_value(t, cancel(&h), Status.Ok)
	yaw0 := camera_of_host(t, &h).yaw_deg
	testing.expect_value(t, touch_move(&h, 51, space.Vec2{70, 30}), Status.Ok)
	testing.expect(t, t_close(camera_of_host(t, &h).yaw_deg, yaw0 + 10, 1e-9), "touch orbit survives mouse guard and cancel")
	testing.expect_value(t, touch_end(&h, 51, space.Vec2{70, 30}), Status.Ok)
	inter1, _ := interaction(&h)
	testing.expect_value(t, inter1.focus.serial, k1.serial)
	// A single-finger background touch ending within 8 points is a
	// tap and blurs, like the mouse background tap.
	testing.expect_value(t, touch_begin(&h, 52, space.Vec2{30, 30}), Status.Ok)
	testing.expect_value(t, touch_end(&h, 52, space.Vec2{34, 32}), Status.Ok)
	inter2, _ := interaction(&h)
	testing.expect_value(t, inter2.focus.serial, u64(0))
}

@(test)
test_review_geometry_hidden_and_full_buffer :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	plane := space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
	key, ast := add(&h, plane, Body{units = 1}, "aaa bbb\nccc ddd\neee fff", false)
	testing.expect_value(t, ast, Status.Ok)
	recs := make([]space.Plane_Record, 2, context.temp_allocator)
	paints := make([]space.Handle, 2, context.temp_allocator)
	spans := make([]space.Connector_Span, 4, context.temp_allocator)
	works := make([]Work_Item, 2, context.temp_allocator)
	testing.expect_value(t, focus(&h, key), Status.Ok)
	// A selection spanning two lines yields two visible rects: a
	// one-slot non-nil buffer is Full, never a silent truncation.
	testing.expect_value(t, input(&h, key, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{0, 11}}}), Status.Ok)
	fr, fst := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst, Status.Ok)
	one_buf := make([]Quad, 1, context.temp_allocator)
	_, full_st := geometry(&h, key, fr.token, one_buf, nil)
	testing.expect_value(t, full_st, Status.Full)
	four_buf := make([]Quad, 4, context.temp_allocator)
	geo, gst := geometry(&h, key, fr.token, four_buf, nil)
	testing.expect_value(t, gst, Status.Ok)
	testing.expect(t, geo.selection_count >= 2, "two-line selection publishes two quads into a fitting buffer")
	// Hidden panels propagate Hidden from both geometry queries.
	testing.expect_value(t, set_visible(&h, key, false), Status.Ok)
	fr2, fst2 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst2, Status.Ok)
	_, hst := geometry(&h, key, fr2.token, four_buf, four_buf)
	testing.expect_value(t, hst, Status.Hidden)
	_, hist := ime_bounds(&h, key, fr2.token, rc.UTF16_Range{0, 2})
	testing.expect_value(t, hist, Status.Hidden)
	// Hidden outranks absent fragments: with the only selection
	// scrolled wholly off-panel, geometry must still be Hidden
	// (not an empty Ok) and an out-of-range IME query must still
	// be Hidden (not Miss).
	long_text, lerr := strings.repeat("long line here\n", 20, context.temp_allocator)
	testing.expect(t, lerr == nil, "long text fixture")
	key2, ast2 := add(&h, plane, Body{units = 1}, long_text, false)
	testing.expect_value(t, ast2, Status.Ok)
	testing.expect_value(t, focus(&h, key2), Status.Ok)
	testing.expect_value(t, input(&h, key2, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{0, 4}}}), Status.Ok)
	for _ in 0 ..< 10 {
		testing.expect_value(t, wheel(&h, client_of_t(t, &h, key2, 10, 10), -100, true, {}), Status.Ok)
	}
	fr3, _ := frame(&h, recs, paints, spans, works)
	geo3, gst3 := geometry(&h, key2, fr3.token, four_buf, nil)
	testing.expect_value(t, gst3, Status.Ok)
	testing.expect_value(t, geo3.selection_count, 0)
	testing.expect_value(t, set_visible(&h, key2, false), Status.Ok)
	fr4, _ := frame(&h, recs, paints, spans, works)
	_, hst2 := geometry(&h, key2, fr4.token, four_buf, nil)
	testing.expect_value(t, hst2, Status.Hidden)
	_, hist2 := ime_bounds(&h, key2, fr4.token, rc.UTF16_Range{500, 501})
	testing.expect_value(t, hist2, Status.Hidden)
	_, hist3 := ime_bounds(&h, key2, fr4.token, rc.UTF16_Range{0, 4})
	testing.expect_value(t, hist3, Status.Hidden)
}

@(test)
test_review_set_connectors_epoch_stale :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 2, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	k1, s1 := add(&h, t_plane_at(-150), Body{units = 1}, "one", false)
	k2, s2 := add(&h, t_plane_at(150), Body{units = 1}, "two", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, k1.epoch, u64(1))
	snap, sst := save(&h, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer snapshot_destroy(&snap)
	testing.expect_value(t, load(&h, &snap), Status.Ok)
	ep, _ := current_epoch(&h)
	testing.expect_value(t, ep, u64(2))
	// The pre-load keys name serials that are live again in epoch
	// 2, but their epoch field is stale: set_connectors must reject
	// them as Stale and publish nothing, where a raw-handle check
	// would have accepted serial 1.
	old_conn := Connector {
		id = 7,
		from = host_element_anchor(k1, 1, 0.5),
		to = host_element_anchor(k2, 0, 0.5),
		kind = .Cubic,
		tangent0 = {160, 0, 0},
		tangent1 = {160, 0, 0},
		stroke_width = 1,
		color = {1, 1, 1, 1},
	}
	one_old := [1]Connector{old_conn}
	testing.expect_value(t, set_connectors(&h, one_old[:]), Status.Stale)
	cn, _ := connector_count(&h)
	testing.expect_value(t, cn, 0)
	// The same serials under current-epoch keys publish, and the
	// scene stores them back as those serials' handles.
	nk1 := Key{epoch = ep, serial = k1.serial}
	nk2 := Key{epoch = ep, serial = k2.serial}
	new_conn := old_conn
	new_conn.from = host_element_anchor(nk1, 1, 0.5)
	new_conn.to = host_element_anchor(nk2, 0, 0.5)
	one_new := [1]Connector{new_conn}
	testing.expect_value(t, set_connectors(&h, one_new[:]), Status.Ok)
	cn2, _ := connector_count(&h)
	testing.expect_value(t, cn2, 1)
	got_conn, cok := connector_at(&h, 0)
	testing.expect(t, cok && u64(got_conn.from.handle) == k1.serial && u64(got_conn.to.handle) == k2.serial, "current-epoch connector converts to live handles")
	// A world anchor converts verbatim alongside an element key.
	world_conn := Connector {
		id = 8,
		from = host_world_anchor({-40, 0, -100}),
		to = host_element_anchor(nk2, 0, 0.5),
		kind = .Straight,
		stroke_width = 1,
		color = {1, 1, 1, 1},
	}
	one_world := [1]Connector{world_conn}
	testing.expect_value(t, set_connectors(&h, one_world[:]), Status.Ok)
	got_world, wok := connector_at(&h, 0)
	testing.expect(t, wok && got_world.from.kind == .World && got_world.from.world == space.Vec3{-40, 0, -100}, "world anchor preserved through conversion")
}

@(test)
test_review_map_revision_batch_preflight :: proc(t: ^testing.T) {
	h: Host
	if !t_map_host(t, &h) {
		return
	}
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	root, s1 := map_add(&m, {}, "root", false)
	child, s2 := map_add(&m, root, "child", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	node_before, _ := map_node(&m, child)
	plane_before, _ := get_plane(&h, child)
	issued_before, _ := issued(&h)
	cn_before, _ := connector_count(&h)
	// Two revisions of headroom: rev_ok (1) would pass, but the
	// move batch needs len(nodes)+2 = 4. The batch must reject
	// Exhausted with node, plane, issued and connectors intact --
	// no half-applied move stranded at exhaustion.
	h.st.revision = max(u64) - 2
	testing.expect_value(t, map_move(&m, child, space.Vec3{999, 9, 9}), Status.Exhausted)
	node_after, _ := map_node(&m, child)
	testing.expect(t, node_after.centre == node_before.centre && node_after.parent == node_before.parent, "rejected move leaves the graph node intact")
	plane_after, _ := get_plane(&h, child)
	testing.expect(t, plane_after.centre == plane_before.centre, "rejected move leaves the live plane intact")
	issued_after, _ := issued(&h)
	testing.expect_value(t, issued_after, issued_before)
	cn_after, _ := connector_count(&h)
	testing.expect_value(t, cn_after, cn_before)
	// map_add needs 3 revisions of headroom: 2 must reject before
	// anything is published, leaving count and issued unchanged.
	_, add_st := map_add(&m, root, "nope", false)
	testing.expect_value(t, add_st, Status.Exhausted)
	mc, _ := map_count(&m)
	testing.expect_value(t, mc, 2)
	issued_after2, _ := issued(&h)
	testing.expect_value(t, issued_after2, issued_before)
	// At the preflight boundary (revision == max - (len+2)) the
	// same move succeeds.
	h.st.revision = max(u64) - 4
	testing.expect_value(t, map_move(&m, child, space.Vec3{999, 9, 9}), Status.Ok)
	node_moved, _ := map_node(&m, child)
	testing.expect(t, node_moved.centre == space.Vec3{999, 9, 9}, "move at exact revision budget applies")
}

@(test)
test_review_tilted_perspective_ime_quad :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	// Same tilted plane, body and camera as
	// test_independent_tilted_plane_oracle, driven through
	// ime_bounds: every quad corner must equal the independent
	// oracle projection of the corresponding panel rectangle
	// corner (recovered by panel_point), and min/max must be the
	// extrema over all four corners -- a TL/BR two-corner shortcut
	// in quad_of cannot reproduce tr/bl here.
	cam := t_cam()
	cam.distance = 400
	cam.projection = .Perspective
	vp := space.Viewport{origin = {17, 9}, width = 1000, height = 700}
	h: Host
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, cam, vp, style), Status.Ok)
	defer close(&h)
	q := space.Quat{0.1, 0.2, 0.3, 0.9}
	ql := math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)
	q = space.Quat{q.x / ql, q.y / ql, q.z / ql, q.w / ql}
	plane := space.Plane{centre = {20, -10, 50}, orientation = q, width = 240, height = 160, scale = 2, visible = true, billboard = false}
	body := Body{left = 12, top = 8, right = 20, bottom = 16, units = 0.5}
	key, ast := add(&h, plane, body, "tilt", false)
	testing.expect_value(t, ast, Status.Ok)
	recs := make([]space.Plane_Record, 2, context.temp_allocator)
	paints := make([]space.Handle, 2, context.temp_allocator)
	spans := make([]space.Connector_Span, 4, context.temp_allocator)
	works := make([]Work_Item, 2, context.temp_allocator)
	fr, fst := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst, Status.Ok)
	quad, qst := ime_bounds(&h, key, fr.token, rc.UTF16_Range{0, 4})
	testing.expect_value(t, qst, Status.Ok)
	corners := [4]space.Vec2{quad.tl, quad.tr, quad.br, quad.bl}
	want_min := corners[0]
	want_max := corners[0]
	for c in corners {
		want_min.x = min(want_min.x, c.x)
		want_min.y = min(want_min.y, c.y)
		want_max.x = max(want_max.x, c.x)
		want_max.y = max(want_max.y, c.y)
	}
	testing.expect(t, t_close(quad.min.x, want_min.x, 1e-9) && t_close(quad.min.y, want_min.y, 1e-9), "quad min is the four-corner minimum")
	testing.expect(t, t_close(quad.max.x, want_max.x, 1e-9) && t_close(quad.max.y, want_max.y, 1e-9), "quad max is the four-corner maximum")
	panel_corners: [4]space.Vec2
	for c, i in corners {
		panel_pt, pst := panel_point(&h, key, c)
		testing.expect_value(t, pst, Status.Ok)
		panel_corners[i] = panel_pt
		world := t_plane_world(plane, body, panel_pt)
		depth := 400 - world.z
		testing.expect(t, depth > 0, "oracle depth positive")
		want := space.Vec2{517 + 350 * world.x / depth, 359 - 350 * world.y / depth}
		testing.expect(t, t_close(c.x, want.x, 1e-4) && t_close(c.y, want.y, 1e-4), "ime quad corner matches independent tilted perspective oracle")
	}
	// The recovered panel corners must be the axis-aligned IME
	// rectangle's corners: a shortcut tr/bl would break edge
	// alignment even though it round-trips through the maps.
	testing.expect(t, t_close(panel_corners[0].x, panel_corners[3].x, 1e-6) && t_close(panel_corners[1].x, panel_corners[2].x, 1e-6), "ime panel rect vertical edges aligned")
	testing.expect(t, t_close(panel_corners[0].y, panel_corners[1].y, 1e-6) && t_close(panel_corners[2].y, panel_corners[3].y, 1e-6), "ime panel rect horizontal edges aligned")
	testing.expect(t, panel_corners[1].x > panel_corners[0].x && panel_corners[3].y > panel_corners[0].y, "ime panel rect has positive width and height")
	testing.expect(t, quad.max.x > quad.min.x && quad.max.y > quad.min.y, "tilted ime quad has positive extent")
}

@(test)
test_review_map_add_link_capacity_rollback :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 1600, height = 1000}
	cam := t_cam()
	cam.distance = 1000
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 8, links = 1, spans = 16}, cam, vp, style), Status.Ok)
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	root, s1 := map_add(&m, {}, "root", false)
	child, s2 := map_add(&m, root, "child", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	// Build a redo entry, then step back so redo is live.
	testing.expect_value(t, map_move(&m, child, space.Vec3{500, 40, -10}), Status.Ok)
	testing.expect_value(t, map_undo(&m), Status.Ok)
	issued_before, _ := issued(&h)
	// A second child would need a second connector over the
	// 1-link capacity: Full before anything is published, with
	// issued, graph count and the redo stack all unchanged.
	_, full_st := map_add(&m, root, "overflow", false)
	testing.expect_value(t, full_st, Status.Full)
	mc, _ := map_count(&m)
	testing.expect_value(t, mc, 2)
	issued_after, _ := issued(&h)
	testing.expect_value(t, issued_after, issued_before)
	live_n, _, _ := counts(&h)
	testing.expect_value(t, live_n, 2)
	testing.expect_value(t, map_redo(&m), Status.Ok)
	cn, _ := map_node(&m, child)
	testing.expect(t, cn.centre == space.Vec3{500, 40, -10}, "redo reapplies the move after the rejected map_add")
}

@(test)
test_review_frame_damage_between_frames :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	recs := make([]space.Plane_Record, 4, context.temp_allocator)
	paints := make([]space.Handle, 4, context.temp_allocator)
	spans := make([]space.Connector_Span, 16, context.temp_allocator)
	works := make([]Work_Item, 4, context.temp_allocator)
	_, fst0 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst0, Status.Ok)
	// Damage k2 and then k1 in the same inter-frame interval, with
	// no frame in between: last-damage revisions must differ and
	// order k1 (damaged later) first.
	testing.expect_value(t, focus(&h, k2), Status.Ok)
	testing.expect_value(t, input(&h, k2, re.Event{kind = .Insert, text = "y"}), Status.Ok)
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Insert, text = "z"}), Status.Ok)
	testing.expect_value(t, blur(&h), Status.Ok)
	fr, fst := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst, Status.Ok)
	testing.expect_value(t, len(fr.work), 2)
	if len(fr.work) != 2 {
		return
	}
	testing.expect_value(t, fr.work[0].key.serial, k1.serial)
	testing.expect_value(t, fr.work[1].key.serial, k2.serial)
	testing.expect(t, fr.work[0].changed > fr.work[1].changed, "inter-frame damage keeps distinct descending revisions")
}

// Independent witnesses below use only design formulas stated in
// implementation.md / the existing suite comments (focal = height /
// (2 tan(fov/2)); orthographic divides by distance, perspective by
// depth; body local = panel * units + (left, top); plane-local y is
// bottom-origin), never production mapping helpers.

@(test)
test_independent6_fov45_forward_witnesses :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	cam := t_cam()
	cam.distance = 500
	cam.fov_deg = 45
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, cam, vp, style), Status.Ok)
	defer close(&h)
	body := Body{left = 10, top = 10, right = 10, bottom = 10, units = 0.5}
	plane := space.Plane{centre = {10, 20, 100}, orientation = {0, 0, 0, 1}, width = 240, height = 160, scale = 2, visible = true, billboard = false}
	key, ast := add(&h, plane, body, "f45", false)
	testing.expect_value(t, ast, Status.Ok)
	// Hand-derived oracle: focal = 600 / (2 tan(22.5deg)); for panel
	// (80,40) the body-local point is (50,30), the scaled plane-local
	// offset from the centre is (-140,+100), so the world point is
	// (-130,120,100). Orthographic divides by distance 500,
	// perspective by depth 500-100 = 400.
	focal := 600.0 / (2 * math.tan(0.39269908169872415480783))
	pts := [2]space.Vec2{{80, 40}, {0, 0}}
	for p in pts {
		wx := 10 + ((p.x * 0.5 + 10) - 120) * 2
		wy := 20 - ((p.y * 0.5 + 10) - 80) * 2
		want_o := space.Vec2{400 + focal * wx / 500, 300 - focal * wy / 500}
		got_o, ost := client_point(&h, key, p)
		testing.expect_value(t, ost, Status.Ok)
		testing.expect(t, t_close(got_o.x, want_o.x, 1e-6) && t_close(got_o.y, want_o.y, 1e-6), "FOV45 orthographic forward witness mismatch")
		back_o, bst := panel_point(&h, key, want_o)
		testing.expect_value(t, bst, Status.Ok)
		testing.expect(t, t_close(back_o.x, p.x, 1e-6) && t_close(back_o.y, p.y, 1e-6), "FOV45 orthographic inverse must recover the panel point")
	}
	pcam := cam
	pcam.projection = .Perspective
	testing.expect_value(t, set_camera(&h, pcam), Status.Ok)
	for p in pts {
		wx := 10 + ((p.x * 0.5 + 10) - 120) * 2
		wy := 20 - ((p.y * 0.5 + 10) - 80) * 2
		want_p := space.Vec2{400 + focal * wx / 400, 300 - focal * wy / 400}
		got_p, pst := client_point(&h, key, p)
		testing.expect_value(t, pst, Status.Ok)
		testing.expect(t, t_close(got_p.x, want_p.x, 1e-6) && t_close(got_p.y, want_p.y, 1e-6), "FOV45 perspective forward witness mismatch")
		back_p, bst2 := panel_point(&h, key, want_p)
		testing.expect_value(t, bst2, Status.Ok)
		testing.expect(t, t_close(back_p.x, p.x, 1e-6) && t_close(back_p.y, p.y, 1e-6), "FOV45 perspective inverse must recover the panel point")
	}
}

@(test)
test_independent6_pinch345_separation_and_postzoom_pan :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 1, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	// 3-4-5 fingers: (400,300)-(430,340) is separation 50; moving the
	// second finger to (460,380) makes it (60,80) = 100, so the pinch
	// zooms by 50/100 to distance 150. The midpoint moves (415,320)
	// -> (430,340), and the pan runs at the post-zoom distance with
	// focal 300 (fov 90, height 600), k = 150/300 = 0.5: target.x
	// shifts by -15*0.5 and target.y by +20*0.5.
	testing.expect_value(t, touch_begin(&h, 61, space.Vec2{400, 300}), Status.Ok)
	testing.expect_value(t, touch_begin(&h, 62, space.Vec2{430, 340}), Status.Ok)
	testing.expect_value(t, touch_move(&h, 62, space.Vec2{460, 380}), Status.Ok)
	c1 := camera_of_host(t, &h)
	testing.expect(t, t_close(c1.distance, 150, 1e-9), "3-4-5 pinch zooms by the separation ratio 50/100")
	testing.expect(t, t_close(c1.target.x, -7.5, 1e-9) && t_close(c1.target.y, 10, 1e-9) && c1.target.z == 0, "pinch pans by midpoint delta at the post-zoom distance")
	// Back apart: separation 100 -> 50 zooms by 2 to distance 300,
	// midpoint delta (-15,-20) at k = 1 returns the target partway.
	testing.expect_value(t, touch_move(&h, 62, space.Vec2{430, 340}), Status.Ok)
	c2 := camera_of_host(t, &h)
	testing.expect(t, t_close(c2.distance, 300, 1e-9), "reverse 3-4-5 pinch zooms back by 2")
	testing.expect(t, t_close(c2.target.x, 7.5, 1e-9) && t_close(c2.target.y, -10, 1e-9), "reverse pinch pan accumulates at the restored distance")
	testing.expect_value(t, touch_end(&h, 62, space.Vec2{430, 340}), Status.Ok)
	testing.expect_value(t, touch_end(&h, 61, space.Vec2{400, 300}), Status.Ok)
}

@(test)
test_independent6_snapshot_body_and_version_counterexamples :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	snap, sst := save(&h, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer snapshot_destroy(&snap)
	testing.expect(t, len(snap.docs) == 2, "snapshot holds both doc rows")
	saved_units := snap.docs[0].body.units
	saved_left := snap.docs[1].body.left
	saved_version := snap.version
	// Body tamper: units 300 on a 200-wide plane leaves a panel
	// extent below 1 point, so the candidate is Invalid.
	snap.docs[0].body.units = 300
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.docs[0].body.units = saved_units
	// Body tamper: a negative inset is Invalid.
	snap.docs[1].body.left = -1
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.docs[1].body.left = saved_left
	// Version tamper: version 0 is not version 1.
	snap.version = 0
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	snap.version = saved_version
	// Every rejection left the live scene untouched.
	ep, _ := current_epoch(&h)
	testing.expect_value(t, ep, 1)
	t1, tst1 := committed_text(&h, k1)
	testing.expect_value(t, tst1, Status.Ok)
	testing.expect_value(t, t1, "a")
	t2, tst2 := committed_text(&h, k2)
	testing.expect_value(t, tst2, Status.Ok)
	testing.expect_value(t, t2, "a")
	// The pristine snapshot still loads exactly once.
	testing.expect_value(t, load(&h, &snap), Status.Ok)
	ep2, _ := current_epoch(&h)
	testing.expect_value(t, ep2, 2)
	_, gst := get_plane(&h, k1)
	testing.expect_value(t, gst, Status.Stale)
}

@(test)
test_independent6_save_load_save_fixpoint_and_ownership :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	body_a := Body{left = 4, top = 2, right = 6, bottom = 2, units = 2}
	plane_a := space.Plane{centre = {-150, 0, 0}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
	ka, sa := add(&h, plane_a, body_a, "alpha", false)
	testing.expect_value(t, sa, Status.Ok)
	plane_b := plane_a
	plane_b.centre = {150, 0, 0}
	kb, sb := add(&h, plane_b, Body{units = 1}, "beta", true)
	testing.expect_value(t, sb, Status.Ok)
	plane_c := plane_a
	plane_c.centre = {300, 0, 0}
	kc, sc := add(&h, plane_c, Body{left = 1, units = 0.5}, "gamma", false)
	testing.expect_value(t, sc, Status.Ok)
	testing.expect_value(t, remove(&h, kc), Status.Ok)
	testing.expect_value(t, set_visible(&h, kb, false), Status.Ok)
	snap1, s1st := save(&h, context.allocator)
	testing.expect_value(t, s1st, Status.Ok)
	defer snapshot_destroy(&snap1)
	// Capture expectations in temp storage so they survive the
	// snapshot's own destruction below.
	exp_docs := make([]Snapshot_Doc, len(snap1.docs), context.temp_allocator)
	exp_planes := make([]space.Snapshot_Plane, len(snap1.space_snap.planes), context.temp_allocator)
	for d, i in snap1.docs {
		cloned, cerr := strings.clone(d.text, context.temp_allocator)
		testing.expect(t, cerr == nil, "expected doc text clones")
		exp_docs[i] = Snapshot_Doc{serial = d.serial, body = d.body, text = cloned, read_only = d.read_only}
	}
	for sp, i in snap1.space_snap.planes {
		exp_planes[i] = sp
	}
	// Foreign host B loads the snapshot; destroying the snapshot
	// afterwards must not disturb B (loaded rows are owned copies).
	hb: Host
	testing.expect_value(t, init(&hb, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&hb)
	testing.expect_value(t, load(&hb, &snap1), Status.Ok)
	snapshot_destroy(&snap1)
	epb, _ := current_epoch(&hb)
	testing.expect_value(t, epb, 2)
	iss_b, _ := issued(&hb)
	testing.expect_value(t, iss_b, u64(3))
	buf: [4]Key
	nb, nbst := enumerate(&hb, buf[:])
	testing.expect_value(t, nbst, Status.Ok)
	testing.expect_value(t, nb, 2)
	ta, _ := committed_text(&hb, buf[0])
	testing.expect_value(t, ta, "alpha")
	tb, _ := committed_text(&hb, buf[1])
	testing.expect_value(t, tb, "beta")
	pb, _ := get_plane(&hb, buf[1])
	testing.expect(t, !pb.visible, "hidden panel round-trips hidden into the foreign host")
	// Fixpoint: saving B reproduces the original snapshot rows and
	// planes field for field, issued gap included.
	snap2, s2st := save(&hb, context.allocator)
	testing.expect_value(t, s2st, Status.Ok)
	defer snapshot_destroy(&snap2)
	testing.expect_value(t, len(snap2.docs), len(exp_docs))
	for d, i in snap2.docs {
		testing.expect(t, d.serial == exp_docs[i].serial && d.body == exp_docs[i].body && d.text == exp_docs[i].text && d.read_only == exp_docs[i].read_only, "save-load-save doc rows are a fixpoint")
	}
	testing.expect_value(t, len(snap2.space_snap.planes), len(exp_planes))
	for sp, i in snap2.space_snap.planes {
		testing.expect(t, sp.serial == exp_planes[i].serial && sp.plane == exp_planes[i].plane, "save-load-save planes are a fixpoint")
	}
	testing.expect_value(t, snap2.version, u32(1))
	// A remains untouched by B's load and saves.
	_, gst := get_plane(&h, ka)
	testing.expect_value(t, gst, Status.Ok)
}

@(test)
test_independent6_stale_key_precedence_matrix :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	k3, s3 := add(&h, t_plane_at(300), Body{units = 1}, "gone", false)
	testing.expect_value(t, s3, Status.Ok)
	testing.expect_value(t, remove(&h, k3), Status.Ok)
	live_plane, _ := get_plane(&h, k1)
	bads := [4]Key{{}, {epoch = k1.epoch + 1, serial = k1.serial}, {epoch = k1.epoch, serial = 9999}, k3}
	for bad in bads {
		_, st1 := get_plane(&h, bad)
		testing.expect_value(t, st1, Status.Stale)
		_, st2 := body_of(&h, bad)
		testing.expect_value(t, st2, Status.Stale)
		_, st3 := document(&h, bad)
		testing.expect_value(t, st3, Status.Stale)
		_, st4 := committed_text(&h, bad)
		testing.expect_value(t, st4, Status.Stale)
		_, st5 := active_text(&h, bad)
		testing.expect_value(t, st5, Status.Stale)
		_, st6 := panel_point(&h, bad, space.Vec2{0, 0})
		testing.expect_value(t, st6, Status.Stale)
		_, st7 := client_point(&h, bad, space.Vec2{0, 0})
		testing.expect_value(t, st7, Status.Stale)
		testing.expect_value(t, focus(&h, bad), Status.Stale)
		testing.expect_value(t, set_visible(&h, bad, false), Status.Stale)
		testing.expect_value(t, update(&h, bad, live_plane), Status.Stale)
		testing.expect_value(t, remove(&h, bad), Status.Stale)
		testing.expect_value(t, input(&h, bad, re.Event{kind = .Insert, text = "q"}), Status.Stale)
	}
	// No stale-key operation touched the live panels.
	txt, _ := committed_text(&h, k1)
	testing.expect_value(t, txt, "a")
	lp, _ := get_plane(&h, k1)
	testing.expect(t, lp.visible && lp == live_plane, "stale matrix leaves the live plane unchanged")
	inter, _ := interaction(&h)
	testing.expect_value(t, inter.focus.serial, u64(0))
	live_n, _, _ := counts(&h)
	testing.expect_value(t, live_n, 2)
	_ = k2
}

indep6_map_setup :: proc(t: ^testing.T, h: ^Host, m: ^Map) -> (Key, Key, bool) {
	style, sok := t_style(t)
	if !sok {
		return {}, {}, false
	}
	vp := space.Viewport{width = 1600, height = 1000}
	cam := t_cam()
	cam.distance = 1000
	if !testing.expect_value(t, init(h, context.allocator, Capacities{planes = 8, links = 8, spans = 16}, cam, vp, style), Status.Ok) {
		return {}, {}, false
	}
	if !testing.expect_value(t, map_init(m, h, context.allocator, 8, 16), Status.Ok) {
		return {}, {}, false
	}
	root, s1 := map_add(m, {}, "root", false)
	child, s2 := map_add(m, root, "child", false)
	ok := testing.expect_value(t, s1, Status.Ok) && testing.expect_value(t, s2, Status.Ok)
	return root, child, ok
}

@(test)
test_independent6_map_move_allocation_sweep :: proc(t: ^testing.T) {
	target := space.Vec3{900, 9, 9}
	saw_failure := false
	succeeded := false
	for fail_at in 1 ..< 120 {
		h: Host
		m: Map
		_, child, ok := indep6_map_setup(t, &h, &m)
		if !ok {
			return
		}
		nd0, _ := map_node(&m, child)
		orig_centre := nd0.centre
		// Inject failures only into the map allocator, which backs
		// the staged candidate validation (disposable scene and
		// remapped connector list) inside map_move.
		state := Fail_State{backing = context.allocator, fail_at = fail_at}
		m.allocator = fail_allocator(&state)
		st := map_move(&m, child, target)
		m.allocator = context.allocator
		if st == .Ok {
			nd1, _ := map_node(&m, child)
			testing.expect(t, nd1.centre == target, "clean map_move lands on the target centre")
			succeeded = true
			map_destroy(&m)
			close(&h)
			break
		}
		saw_failure = true
		testing.expect(t, st == .Out_Of_Memory || st == .Panel_Error, "failed staged map_move reports allocation failure")
		nd2, _ := map_node(&m, child)
		testing.expect(t, nd2.centre == orig_centre, "failed map_move leaves the node centre unchanged")
		pl2, _ := get_plane(&h, child)
		testing.expect(t, pl2.centre == orig_centre, "failed map_move leaves the plane centre unchanged")
		testing.expect_value(t, map_undo(&m), Status.Invalid)
		map_destroy(&m)
		close(&h)
	}
	testing.expect(t, saw_failure, "map_move allocation sweep injects at least one failure")
	testing.expect(t, succeeded, "map_move allocation sweep eventually succeeds")
	// A clean retry after the sweep moves and undoes normally.
	h: Host
	m: Map
	_, child, ok := indep6_map_setup(t, &h, &m)
	if !ok {
		return
	}
	defer close(&h)
	defer map_destroy(&m)
	nd0, _ := map_node(&m, child)
	testing.expect_value(t, map_move(&m, child, target), Status.Ok)
	nd1, _ := map_node(&m, child)
	testing.expect(t, nd1.centre == target, "clean retry move lands")
	testing.expect_value(t, map_undo(&m), Status.Ok)
	nd2, _ := map_node(&m, child)
	testing.expect(t, nd2.centre == nd0.centre, "undo restores the pre-move centre")
}

@(test)
test_independent7_fov30_forward_witnesses :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	cam := t_cam()
	cam.distance = 400
	cam.fov_deg = 30
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, cam, vp, style), Status.Ok)
	defer close(&h)
	body := Body{left = 20, top = 10, right = 20, bottom = 10, units = 4}
	plane := space.Plane{centre = {-20, 10, 50}, orientation = {0, 0, 0, 1}, width = 240, height = 160, scale = 0.5, visible = true, billboard = false}
	key, ast := add(&h, plane, body, "f30", false)
	testing.expect_value(t, ast, Status.Ok)
	// Hand-derived oracle: focal = 600 / (2 tan(15deg)); for panel
	// (40,20) the body-local point is (180,90), the scaled plane-local
	// offset from the centre is (30,5), so the world point is
	// (10,5,50). Orthographic divides by distance 400, perspective
	// by depth 400-50 = 350. Scale 0.5 and units 4 are neither of the
	// earlier fixtures' values.
	focal := 600.0 / (2 * math.tan(0.26179938779914943677))
	pts := [2]space.Vec2{{40, 20}, {0, 0}}
	for p in pts {
		wx := -20 + ((p.x * 4 + 20) - 120) * 0.5
		wy := 10 - ((p.y * 4 + 10) - 80) * 0.5
		want_o := space.Vec2{400 + focal * wx / 400, 300 - focal * wy / 400}
		got_o, ost := client_point(&h, key, p)
		testing.expect_value(t, ost, Status.Ok)
		testing.expect(t, t_close(got_o.x, want_o.x, 1e-6) && t_close(got_o.y, want_o.y, 1e-6), "FOV30 orthographic forward witness mismatch")
		back_o, bst := panel_point(&h, key, want_o)
		testing.expect_value(t, bst, Status.Ok)
		testing.expect(t, t_close(back_o.x, p.x, 1e-6) && t_close(back_o.y, p.y, 1e-6), "FOV30 orthographic inverse must recover the panel point")
	}
	pcam := cam
	pcam.projection = .Perspective
	testing.expect_value(t, set_camera(&h, pcam), Status.Ok)
	for p in pts {
		wx := -20 + ((p.x * 4 + 20) - 120) * 0.5
		wy := 10 - ((p.y * 4 + 10) - 80) * 0.5
		want_p := space.Vec2{400 + focal * wx / 350, 300 - focal * wy / 350}
		got_p, pst := client_point(&h, key, p)
		testing.expect_value(t, pst, Status.Ok)
		testing.expect(t, t_close(got_p.x, want_p.x, 1e-6) && t_close(got_p.y, want_p.y, 1e-6), "FOV30 perspective forward witness mismatch")
		back_p, bst2 := panel_point(&h, key, want_p)
		testing.expect_value(t, bst2, Status.Ok)
		testing.expect(t, t_close(back_p.x, p.x, 1e-6) && t_close(back_p.y, p.y, 1e-6), "FOV30 perspective inverse must recover the panel point")
	}
}

@(test)
test_independent7_map_collapse_allocation_sweep :: proc(t: ^testing.T) {
	saw_failure := false
	succeeded := false
	for fail_at in 1 ..< 120 {
		h: Host
		m: Map
		_, child, ok := indep6_map_setup(t, &h, &m)
		if !ok {
			return
		}
		grand, gst := map_add(&m, child, "grand", false)
		testing.expect_value(t, gst, Status.Ok)
		cc0, _ := connector_count(&h)
		testing.expect_value(t, cc0, 2)
		// Inject failures only into the map allocator, which backs
		// the staged candidate validation inside map_collapse.
		state := Fail_State{backing = context.allocator, fail_at = fail_at}
		m.allocator = fail_allocator(&state)
		st := map_collapse(&m, child, true)
		m.allocator = context.allocator
		if st == .Ok {
			nd1, _ := map_node(&m, child)
			testing.expect(t, nd1.collapsed, "clean map_collapse marks the node collapsed")
			gp1, _ := get_plane(&h, grand)
			testing.expect(t, !gp1.visible, "clean map_collapse hides the grandchild")
			cc1, _ := connector_count(&h)
			testing.expect_value(t, cc1, 1)
			succeeded = true
			map_destroy(&m)
			close(&h)
			break
		}
		saw_failure = true
		testing.expect(t, st == .Out_Of_Memory || st == .Panel_Error, "failed staged map_collapse reports allocation failure")
		nd2, _ := map_node(&m, child)
		testing.expect(t, !nd2.collapsed, "failed map_collapse leaves the node expanded")
		gp2, _ := get_plane(&h, grand)
		testing.expect(t, gp2.visible, "failed map_collapse leaves the grandchild visible")
		cc2, _ := connector_count(&h)
		testing.expect_value(t, cc2, 2)
		testing.expect_value(t, map_undo(&m), Status.Invalid)
		map_destroy(&m)
		close(&h)
	}
	testing.expect(t, saw_failure, "map_collapse allocation sweep injects at least one failure")
	testing.expect(t, succeeded, "map_collapse allocation sweep eventually succeeds")
	// A clean retry after the sweep collapses and undoes normally.
	h: Host
	m: Map
	_, child, ok := indep6_map_setup(t, &h, &m)
	if !ok {
		return
	}
	defer close(&h)
	defer map_destroy(&m)
	grand, gst := map_add(&m, child, "grand", false)
	testing.expect_value(t, gst, Status.Ok)
	testing.expect_value(t, map_collapse(&m, child, true), Status.Ok)
	gp1, _ := get_plane(&h, grand)
	testing.expect(t, !gp1.visible, "clean retry collapse hides the grandchild")
	testing.expect_value(t, map_undo(&m), Status.Ok)
	gp2, _ := get_plane(&h, grand)
	testing.expect(t, gp2.visible, "undo of the collapse reshows the grandchild")
}

@(test)
test_independent7_map_relink_allocation_sweep :: proc(t: ^testing.T) {
	saw_failure := false
	succeeded := false
	for fail_at in 1 ..< 120 {
		h: Host
		m: Map
		root, child, ok := indep6_map_setup(t, &h, &m)
		if !ok {
			return
		}
		grand, gst := map_add(&m, child, "grand", false)
		testing.expect_value(t, gst, Status.Ok)
		nd0, _ := map_node(&m, grand)
		// Inject failures only into the map allocator, which backs
		// the staged candidate validation inside map_relink.
		state := Fail_State{backing = context.allocator, fail_at = fail_at}
		m.allocator = fail_allocator(&state)
		st := map_relink(&m, grand, root)
		m.allocator = context.allocator
		if st == .Ok {
			nd1, _ := map_node(&m, grand)
			testing.expect_value(t, nd1.parent, root.serial)
			testing.expect(t, nd1.centre == nd0.centre, "clean map_relink keeps the centre")
			succeeded = true
			map_destroy(&m)
			close(&h)
			break
		}
		saw_failure = true
		testing.expect(t, st == .Out_Of_Memory || st == .Panel_Error, "failed staged map_relink reports allocation failure")
		nd2, _ := map_node(&m, grand)
		testing.expect_value(t, nd2.parent, child.serial)
		testing.expect(t, nd2.centre == nd0.centre, "failed map_relink leaves the centre unchanged")
		gp2, _ := get_plane(&h, grand)
		testing.expect(t, gp2.centre == nd0.centre, "failed map_relink leaves the plane unchanged")
		testing.expect_value(t, map_undo(&m), Status.Invalid)
		map_destroy(&m)
		close(&h)
	}
	testing.expect(t, saw_failure, "map_relink allocation sweep injects at least one failure")
	testing.expect(t, succeeded, "map_relink allocation sweep eventually succeeds")
	// A clean retry after the sweep relinks and undoes normally.
	h: Host
	m: Map
	root, child, ok := indep6_map_setup(t, &h, &m)
	if !ok {
		return
	}
	defer close(&h)
	defer map_destroy(&m)
	grand, gst := map_add(&m, child, "grand", false)
	testing.expect_value(t, gst, Status.Ok)
	testing.expect_value(t, map_relink(&m, grand, root), Status.Ok)
	nd1, _ := map_node(&m, grand)
	testing.expect_value(t, nd1.parent, root.serial)
	testing.expect_value(t, map_undo(&m), Status.Ok)
	nd2, _ := map_node(&m, grand)
	testing.expect_value(t, nd2.parent, child.serial)
}

@(test)
test_independent7_twin_snapshot_divergent_replay :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	ka, _, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	snap, sst := save(&h, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer snapshot_destroy(&snap)
	vp := space.Viewport{width = 800, height = 600}
	hb: Host
	testing.expect_value(t, init(&hb, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&hb)
	testing.expect_value(t, load(&hb, &snap), Status.Ok)
	hc: Host
	testing.expect_value(t, init(&hc, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&hc)
	testing.expect_value(t, load(&hc, &snap), Status.Ok)
	buf_b: [4]Key
	buf_c: [4]Key
	nb, _ := enumerate(&hb, buf_b[:])
	nc, _ := enumerate(&hc, buf_c[:])
	testing.expect_value(t, nb, 2)
	testing.expect_value(t, nc, 2)
	// Diverge twin B only: append "!" to its first document. The
	// same snapshot replayed into C, and the authoring host A, must
	// keep the original text.
	testing.expect_value(t, focus(&hb, buf_b[0]), Status.Ok)
	testing.expect_value(t, input(&hb, buf_b[0], re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{1, 1}}}), Status.Ok)
	testing.expect_value(t, input(&hb, buf_b[0], re.Event{kind = .Insert, text = "!"}), Status.Ok)
	tb, _ := committed_text(&hb, buf_b[0])
	testing.expect_value(t, tb, "a!")
	tc, _ := committed_text(&hc, buf_c[0])
	testing.expect_value(t, tc, "a")
	ta, _ := committed_text(&h, ka)
	testing.expect_value(t, ta, "a")
	epb, _ := current_epoch(&hb)
	testing.expect_value(t, epb, 2)
	epc, _ := current_epoch(&hc)
	testing.expect_value(t, epc, 2)
	epa, _ := current_epoch(&h)
	testing.expect_value(t, epa, 1)
	// B's divergent save differs from the shared snapshot only in
	// the edited row.
	snap_b, sbst := save(&hb, context.allocator)
	testing.expect_value(t, sbst, Status.Ok)
	defer snapshot_destroy(&snap_b)
	testing.expect_value(t, len(snap_b.docs), 2)
	if len(snap_b.docs) == 2 {
		testing.expect_value(t, snap_b.docs[0].text, "a!")
		testing.expect_value(t, snap_b.docs[1].text, "a")
	}
	// Replaying the shared snapshot into C again re-reads its
	// contents and advances C's epoch exactly once more.
	testing.expect_value(t, load(&hc, &snap), Status.Ok)
	epc2, _ := current_epoch(&hc)
	testing.expect_value(t, epc2, 3)
	buf_c2: [4]Key
	nc2, _ := enumerate(&hc, buf_c2[:])
	testing.expect_value(t, nc2, 2)
	tc2, _ := committed_text(&hc, buf_c2[0])
	testing.expect_value(t, tc2, "a")
}

@(test)
test_independent7_flight_equal_camera_and_tick_zero :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 1, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	start := camera_of_host(t, &h)
	// A flight to the current camera interpolates every field onto
	// itself: the log-distance ratio is exactly 1 and the wrapped
	// yaw delta is 0, so mid-flight and landing equal the start.
	testing.expect_value(t, fly_to(&h, start, 1000), Status.Ok)
	testing.expect_value(t, tick(&h, 500), Status.Ok)
	testing.expect(t, camera_of_host(t, &h) == start, "equal-camera flight midpoint is the start camera")
	testing.expect_value(t, tick(&h, 1000), Status.Ok)
	testing.expect(t, camera_of_host(t, &h) == start, "equal-camera flight lands on the start camera")
	// tick(0) at the start of a real flight is inert.
	target := start
	target.yaw_deg = 90
	target.distance = 600
	testing.expect_value(t, fly_to(&h, target, 1000), Status.Ok)
	testing.expect_value(t, tick(&h, 0), Status.Ok)
	now := camera_of_host(t, &h)
	testing.expect(t, now.yaw_deg == start.yaw_deg && now.distance == start.distance && now.target == start.target, "tick(0) leaves the flight-start camera in place")
	testing.expect_value(t, tick(&h, 1000), Status.Ok)
	landed := camera_of_host(t, &h)
	testing.expect(t, landed.yaw_deg == 90 && landed.distance == 600, "flight after tick(0) still lands on the target")
}

@(test)
test_independent7_wheel_negative_fractional_and_line_direction :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 1, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	// Zoom direction follows the sign of the delta: a positive pixel
	// delta zooms out by exp(-0.002 * 100), the inverse of the
	// negative-delta oracle used by the earlier wheel tests.
	testing.expect_value(t, wheel(&h, space.Vec2{30, 30}, 100, true, {}), Status.Ok)
	d1 := camera_of_host(t, &h).distance
	testing.expect(t, t_close(d1, 300 * math.exp(-0.2), 1e-6), "positive wheel delta zooms out by exp(-0.2)")
	// A fractional delta scales the exponent linearly: 37.5 more
	// contributes exp(-0.075).
	testing.expect_value(t, wheel(&h, space.Vec2{30, 30}, 37.5, true, {}), Status.Ok)
	d2 := camera_of_host(t, &h).distance
	testing.expect(t, t_close(d2, 300 * math.exp(-0.275), 1e-6), "fractional wheel delta contributes exp(-0.075)")
	// Line units carry the same sign convention: dy = +1 is a
	// -16 pixel-equivalent delta, contributing exp(-0.032).
	testing.expect_value(t, wheel(&h, space.Vec2{30, 30}, 1, false, {}), Status.Ok)
	d3 := camera_of_host(t, &h).distance
	testing.expect(t, t_close(d3, 300 * math.exp(-0.307), 1e-6), "positive line wheel zooms out by exp(-0.032)")
	d3_want := d2 * math.exp(-0.032)
	testing.expect(t, t_close(d3, d3_want, 1e-6), "line wheel multiplies the previous distance exactly")
}

@(test)
test_independent7_geometry_nil_buffer_decline :: proc(t: ^testing.T) {
	h: Host
	k1, _, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	target := rc.Optional_Range{true, rc.UTF16_Range{0, 1}}
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Mark, text = "m", target = target}), Status.Ok)
	recs := make([]space.Plane_Record, 4, context.temp_allocator)
	paints := make([]space.Handle, 4, context.temp_allocator)
	spans := make([]space.Connector_Span, 16, context.temp_allocator)
	works := make([]Work_Item, 4, context.temp_allocator)
	fr, fst := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst, Status.Ok)
	// A nil buffer declines that output: counts report 0 with Ok
	// (never Full), while the caret quad is still published.
	out_nil, nst := geometry(&h, k1, fr.token, nil, nil)
	testing.expect_value(t, nst, Status.Ok)
	testing.expect(t, out_nil.caret_valid, "nil geometry buffers still publish the caret")
	testing.expect_value(t, out_nil.selection_count, 0)
	testing.expect_value(t, out_nil.marked_count, 0)
	// Declining only the selection still publishes the marked quad.
	marked := make([]Quad, 4, context.temp_allocator)
	out_m, mst := geometry(&h, k1, fr.token, nil, marked[:])
	testing.expect_value(t, mst, Status.Ok)
	testing.expect_value(t, out_m.selection_count, 0)
	testing.expect(t, out_m.marked_count >= 1, "marked buffer publishes the marked quad the nil selection declined")
	// The same token still serves a fitting selection buffer.
	sel := make([]Quad, 4, context.temp_allocator)
	out_s, sst2 := geometry(&h, k1, fr.token, sel[:], nil)
	testing.expect_value(t, sst2, Status.Ok)
	testing.expect_value(t, out_s.marked_count, 0)
}

t8_binding_index :: proc(h: ^Host, key: Key) -> int {
	for b, i in h.st.bindings {
		if b.occupied && b.serial == key.serial {
			return i
		}
	}
	return -1
}

t8_connector_intact :: proc(t: ^testing.T, h: ^Host) {
	cn, cst := connector_count(h)
	testing.expect_value(t, cst, Status.Ok)
	testing.expect_value(t, cn, 1)
	got, cok := connector_at(h, 0)
	testing.expect(t, cok && got.id == 7, "published connector survives every rejection")
}

@(test)
test_independent8_host_connector_precedence_and_conversion :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 1, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	body := Body{units = 1}
	k1, s1 := add(&h, t_plane_at(-300), body, "one", false)
	k2, s2 := add(&h, t_plane_at(0), body, "two", false)
	k3, s3 := add(&h, t_plane_at(300), body, "three", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	testing.expect_value(t, remove(&h, k3), Status.Ok)
	valid := Connector {
		id = 7,
		from = host_element_anchor(k1, 1, 0.5),
		to = host_element_anchor(k2, 0, 0.5),
		kind = .Cubic,
		tangent0 = {160, 0, 0},
		tangent1 = {160, 0, 0},
		stroke_width = 1,
		color = {1, 1, 1, 1},
	}
	one := [1]Connector{valid}
	testing.expect_value(t, set_connectors(&h, one[:]), Status.Ok)
	got, cok := connector_at(&h, 0)
	testing.expect(t, cok, "connector_at publishes the converted connector")
	testing.expect(t, got.from.kind == .Element && got.to.kind == .Element, "element anchors stay element anchors")
	testing.expect(t, u64(got.from.handle) == k1.serial && u64(got.to.handle) == k2.serial, "keys convert to their live handles")
	testing.expect(t, t_close(got.from.u, 1, 1e-12) && t_close(got.from.v, 0.5, 1e-12), "from anchor uv preserved")
	testing.expect(t, t_close(got.to.u, 0, 1e-12) && t_close(got.to.v, 0.5, 1e-12), "to anchor uv preserved")
	testing.expect(t, got.kind == .Cubic && got.tangent0 == space.Vec3{160, 0, 0} && got.tangent1 == space.Vec3{160, 0, 0}, "kind and tangents preserved")
	testing.expect(t, t_close(got.stroke_width, 1, 1e-12) && t_close(got.color[0], 1, 1e-12) && t_close(got.color[3], 1, 1e-12), "stroke and color preserved")
	// Shape (Invalid) is checked per item before any key lookup.
	bad := valid
	bad.stroke_width = 0
	bad.from = host_element_anchor(Key{epoch = 1, serial = 9999})
	bad_one := [1]Connector{bad}
	testing.expect_value(t, set_connectors(&h, bad_one[:]), Status.Invalid)
	t8_connector_intact(t, &h)
	bad = valid
	bad.from = host_world_anchor(space.Vec3{math.nan_f64(), 0, 0})
	bad_one[0] = bad
	testing.expect_value(t, set_connectors(&h, bad_one[:]), Status.Invalid)
	t8_connector_intact(t, &h)
	bad = valid
	bad.from = Anchor{kind = space.Anchor_Kind(99), u = 0.5, v = 0.5}
	bad_one[0] = bad
	testing.expect_value(t, set_connectors(&h, bad_one[:]), Status.Invalid)
	t8_connector_intact(t, &h)
	bad = valid
	bad.color = {1.5, 1, 1, 1}
	bad_one[0] = bad
	testing.expect_value(t, set_connectors(&h, bad_one[:]), Status.Invalid)
	t8_connector_intact(t, &h)
	bad = valid
	bad.stroke_width = 2e9
	bad_one[0] = bad
	testing.expect_value(t, set_connectors(&h, bad_one[:]), Status.Invalid)
	t8_connector_intact(t, &h)
	// Valid-shaped anchors with unknown or removed serials are Stale.
	bad = valid
	bad.from = host_element_anchor(Key{epoch = 1, serial = 9999})
	bad_one[0] = bad
	testing.expect_value(t, set_connectors(&h, bad_one[:]), Status.Stale)
	t8_connector_intact(t, &h)
	bad = valid
	bad.to = host_element_anchor(k3, 0, 0.5)
	bad_one[0] = bad
	testing.expect_value(t, set_connectors(&h, bad_one[:]), Status.Stale)
	t8_connector_intact(t, &h)
	// Per item, Stale precedes Duplicate; Duplicate precedes Full.
	stale_second := valid
	stale_second.to = host_element_anchor(Key{epoch = 1, serial = 9999})
	pair := [2]Connector{valid, stale_second}
	testing.expect_value(t, set_connectors(&h, pair[:]), Status.Stale)
	t8_connector_intact(t, &h)
	pair[1] = valid
	testing.expect_value(t, set_connectors(&h, pair[:]), Status.Duplicate)
	t8_connector_intact(t, &h)
	pair[1] = valid
	pair[1].id = 8
	testing.expect_value(t, set_connectors(&h, pair[:]), Status.Full)
	t8_connector_intact(t, &h)
	// An empty list clears the published connector.
	testing.expect_value(t, set_connectors(&h, nil), Status.Ok)
	cn, _ := connector_count(&h)
	testing.expect_value(t, cn, 0)
}

@(test)
test_independent8_counter_preflight_focus_switch :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	target := rc.Optional_Range{true, rc.UTF16_Range{0, 1}}
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Mark, text = "m", target = target}), Status.Ok)
	recs := make([]space.Plane_Record, 4, context.temp_allocator)
	paints := make([]space.Handle, 4, context.temp_allocator)
	spans := make([]space.Connector_Span, 16, context.temp_allocator)
	works := make([]Work_Item, 4, context.temp_allocator)
	fr, fst := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst, Status.Ok)
	// Focus-revision exhaustion is preflighted before the old panel
	// is released: the switch rejects with the marked preview and
	// the pre-change frame token still live.
	saved_focus_rev := h.st.focus_rev
	h.st.focus_rev = max(u64)
	testing.expect_value(t, focus(&h, k2), Status.Exhausted)
	h.st.focus_rev = saved_focus_rev
	inter, ist := interaction(&h)
	testing.expect_value(t, ist, Status.Ok)
	testing.expect(t, inter.focus == k1, "exhausted focus switch keeps the old focus")
	act, _ := active_text(&h, k1)
	testing.expect_value(t, act, "m")
	_, gst := geometry(&h, k1, fr.token, nil, nil)
	testing.expect_value(t, gst, Status.Ok)
	// Generation exhaustion on the panel being released is likewise
	// preflighted before release_binding touches it.
	doc1, dst := document(&h, k1)
	testing.expect_value(t, dst, Status.Ok)
	idx1 := t8_binding_index(&h, k1)
	testing.expect(t, idx1 >= 0, "k1 binding found")
	h.st.bindings[idx1].panel.generation = max(u64) - 10
	testing.expect_value(t, focus(&h, k2), Status.Exhausted)
	h.st.bindings[idx1].panel.generation = doc1.generation
	inter2, _ := interaction(&h)
	testing.expect(t, inter2.focus == k1, "generation-exhausted release keeps the old focus")
	act2, _ := active_text(&h, k1)
	testing.expect_value(t, act2, "m")
	// With headroom restored the same switch succeeds and discards
	// the preview as the release order requires.
	testing.expect_value(t, focus(&h, k2), Status.Ok)
	inter3, _ := interaction(&h)
	testing.expect(t, inter3.focus == k2, "restored focus switch lands on k2")
	act3, _ := active_text(&h, k1)
	testing.expect_value(t, act3, "a")
}

@(test)
test_independent8_counter_preflight_blur_invalidate_hide :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	target := rc.Optional_Range{true, rc.UTF16_Range{0, 1}}
	testing.expect_value(t, input(&h, k1, re.Event{kind = .Mark, text = "m", target = target}), Status.Ok)
	doc1, _ := document(&h, k1)
	doc2, _ := document(&h, k2)
	idx1 := t8_binding_index(&h, k1)
	idx2 := t8_binding_index(&h, k2)
	testing.expect(t, idx1 >= 0 && idx2 >= 0, "both bindings found")
	// Generation exhaustion on the focus target rejects before the
	// previously focused panel is released.
	h.st.bindings[idx2].panel.generation = max(u64) - 10
	testing.expect_value(t, focus(&h, k2), Status.Exhausted)
	h.st.bindings[idx2].panel.generation = doc2.generation
	inter, _ := interaction(&h)
	testing.expect(t, inter.focus == k1, "target generation exhaustion keeps the old focus")
	act, _ := active_text(&h, k1)
	testing.expect_value(t, act, "m")
	// The same exhaustion on the focused panel preflights blur,
	// invalidate and hide: none of them mutates focus, preview or
	// visibility.
	h.st.bindings[idx1].panel.generation = max(u64) - 10
	testing.expect_value(t, blur(&h), Status.Exhausted)
	testing.expect_value(t, invalidate(&h, k1), Status.Exhausted)
	testing.expect_value(t, set_visible(&h, k1, false), Status.Exhausted)
	h.st.bindings[idx1].panel.generation = doc1.generation
	inter2, _ := interaction(&h)
	testing.expect(t, inter2.focus == k1, "exhausted blur/invalidate/hide keep focus")
	act2, _ := active_text(&h, k1)
	testing.expect_value(t, act2, "m")
	plane1, pst := get_plane(&h, k1)
	testing.expect_value(t, pst, Status.Ok)
	testing.expect(t, plane1.visible, "exhausted hide leaves the plane visible")
	comm, _ := committed_text(&h, k1)
	testing.expect_value(t, comm, "a")
	// With headroom restored, invalidate releases and discards the
	// preview, and hide/show run cleanly again.
	testing.expect_value(t, invalidate(&h, k1), Status.Ok)
	inter3, _ := interaction(&h)
	testing.expect(t, inter3.focus == Key{}, "invalidate releases focus after recovery")
	act3, _ := active_text(&h, k1)
	testing.expect_value(t, act3, "a")
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	testing.expect_value(t, set_visible(&h, k1, false), Status.Ok)
	testing.expect_value(t, set_visible(&h, k1, true), Status.Ok)
}

@(test)
test_independent8_map_batch_exhaustion_collapse_relink_undo :: proc(t: ^testing.T) {
	h: Host
	if !t_map_host(t, &h) {
		return
	}
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	root, s1 := map_add(&m, {}, "root", false)
	child, s2 := map_add(&m, root, "child", false)
	grand, s3 := map_add(&m, child, "grand", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	child_before, _ := map_node(&m, child)
	// Three nodes budget len(nodes)+2 = 5 revisions; 2 of headroom
	// rejects collapse and relink through validate_candidate with
	// the graph, planes and connectors untouched.
	saved_rev := h.st.revision
	h.st.revision = max(u64) - 2
	testing.expect_value(t, map_collapse(&m, child, true), Status.Exhausted)
	testing.expect_value(t, map_relink(&m, grand, root), Status.Exhausted)
	h.st.revision = saved_rev
	child_now, _ := map_node(&m, child)
	testing.expect(t, !child_now.collapsed, "exhausted collapse leaves the node expanded")
	grand_node, _ := map_node(&m, grand)
	testing.expect_value(t, grand_node.parent, child.serial)
	grand_plane, _ := get_plane(&h, grand)
	testing.expect(t, grand_plane.visible, "exhausted collapse leaves the grandchild visible")
	cn, _ := connector_count(&h)
	testing.expect_value(t, cn, 2)
	// A move creates the undo entry; exhausting the budget then
	// rejects undo and redo with both stacks preserved.
	moved := space.Vec3{500, 40, -10}
	testing.expect_value(t, map_move(&m, child, moved), Status.Ok)
	rev_after_move := h.st.revision
	h.st.revision = max(u64) - 2
	testing.expect_value(t, map_undo(&m), Status.Exhausted)
	h.st.revision = rev_after_move
	child_moved, _ := map_node(&m, child)
	testing.expect(t, child_moved.centre == moved, "exhausted undo keeps the moved centre")
	testing.expect_value(t, map_undo(&m), Status.Ok)
	child_back, _ := map_node(&m, child)
	testing.expect(t, child_back.centre == child_before.centre, "undo after recovery restores the centre")
	rev_after_undo := h.st.revision
	h.st.revision = max(u64) - 2
	testing.expect_value(t, map_redo(&m), Status.Exhausted)
	h.st.revision = rev_after_undo
	child_still, _ := map_node(&m, child)
	testing.expect(t, child_still.centre == child_before.centre, "exhausted redo keeps the undone centre")
	testing.expect_value(t, map_redo(&m), Status.Ok)
	child_redone, _ := map_node(&m, child)
	testing.expect(t, child_redone.centre == moved, "redo after recovery reapplies the move")
}

@(test)
test_independent8_geometry_hidden_precedence_matrix :: proc(t: ^testing.T) {
	h: Host
	k1, _, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	recs := make([]space.Plane_Record, 4, context.temp_allocator)
	paints := make([]space.Handle, 4, context.temp_allocator)
	spans := make([]space.Connector_Span, 16, context.temp_allocator)
	works := make([]Work_Item, 4, context.temp_allocator)
	fr0, fst0 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst0, Status.Ok)
	testing.expect_value(t, set_visible(&h, k1, false), Status.Ok)
	fr1, fst1 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst1, Status.Ok)
	// Token staleness outranks Hidden in both queries.
	_, gst0 := geometry(&h, k1, fr0.token, nil, nil)
	testing.expect_value(t, gst0, Status.Stale_Frame)
	_, ist0 := ime_bounds(&h, k1, fr0.token, rc.UTF16_Range{0, 1})
	testing.expect_value(t, ist0, Status.Stale_Frame)
	// Under a fresh token the hidden panel reports Hidden, except a
	// reversed IME range is Invalid before the visibility check.
	_, gst1 := geometry(&h, k1, fr1.token, nil, nil)
	testing.expect_value(t, gst1, Status.Hidden)
	_, ist1 := ime_bounds(&h, k1, fr1.token, rc.UTF16_Range{1, 0})
	testing.expect_value(t, ist1, Status.Invalid)
	_, ist2 := ime_bounds(&h, k1, fr1.token, rc.UTF16_Range{0, 1})
	testing.expect_value(t, ist2, Status.Hidden)
	// Reshown under a fresh token, both queries serve the panel.
	testing.expect_value(t, set_visible(&h, k1, true), Status.Ok)
	fr2, fst2 := frame(&h, recs, paints, spans, works)
	testing.expect_value(t, fst2, Status.Ok)
	_, ist3 := ime_bounds(&h, k1, fr2.token, rc.UTF16_Range{0, 1})
	testing.expect_value(t, ist3, Status.Ok)
	_, gst2 := geometry(&h, k1, fr2.token, nil, nil)
	testing.expect_value(t, gst2, Status.Ok)
}

@(test)
test_independent8_fov120_forward_witnesses :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	cam := t_cam()
	cam.distance = 800
	cam.fov_deg = 120
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, cam, vp, style), Status.Ok)
	defer close(&h)
	body := Body{left = 20, top = 10, right = 40, bottom = 30, units = 2}
	plane := space.Plane{centre = {30, -40, 200}, orientation = {0, 0, 0, 1}, width = 320, height = 200, scale = 0.5, visible = true, billboard = false}
	key, ast := add(&h, plane, body, "f120", false)
	testing.expect_value(t, ast, Status.Ok)
	// Hand-derived oracle at FOV 120 (not the 30/45/60/90 special
	// cases): focal = 600 / (2 tan(60deg)). For panel point p the
	// body-local point is (2p.x+20, 2p.y+10); the scaled plane-local
	// offset from the centre is ((local.x-160)*0.5, -(local.y-100)*0.5),
	// so world = (30+ox, -40+oy, 200). Orthographic divides by
	// distance 800, perspective by depth 800-200 = 600.
	focal := 600.0 / (2 * math.tan(1.0471975511965976))
	pts := [2]space.Vec2{{10, 5}, {130, 80}}
	for p in pts {
		wx := 30 + ((p.x * 2 + 20) - 160) * 0.5
		wy := -40 - ((p.y * 2 + 10) - 100) * 0.5
		want_o := space.Vec2{400 + focal * wx / 800, 300 - focal * wy / 800}
		got_o, ost := client_point(&h, key, p)
		testing.expect_value(t, ost, Status.Ok)
		testing.expect(t, t_close(got_o.x, want_o.x, 1e-6) && t_close(got_o.y, want_o.y, 1e-6), "FOV120 orthographic forward witness mismatch")
		back_o, bst := panel_point(&h, key, want_o)
		testing.expect_value(t, bst, Status.Ok)
		testing.expect(t, t_close(back_o.x, p.x, 1e-6) && t_close(back_o.y, p.y, 1e-6), "FOV120 orthographic inverse must recover the panel point")
	}
	pcam := cam
	pcam.projection = .Perspective
	testing.expect_value(t, set_camera(&h, pcam), Status.Ok)
	for p in pts {
		wx := 30 + ((p.x * 2 + 20) - 160) * 0.5
		wy := -40 - ((p.y * 2 + 10) - 100) * 0.5
		want_p := space.Vec2{400 + focal * wx / 600, 300 - focal * wy / 600}
		got_p, pst := client_point(&h, key, p)
		testing.expect_value(t, pst, Status.Ok)
		testing.expect(t, t_close(got_p.x, want_p.x, 1e-6) && t_close(got_p.y, want_p.y, 1e-6), "FOV120 perspective forward witness mismatch")
		back_p, bst2 := panel_point(&h, key, want_p)
		testing.expect_value(t, bst2, Status.Ok)
		testing.expect(t, t_close(back_p.x, p.x, 1e-6) && t_close(back_p.y, p.y, 1e-6), "FOV120 perspective inverse must recover the panel point")
	}
}

@(test)
test_independent8_touch_end_revision_preflight :: proc(t: ^testing.T) {
	h: Host
	k1, _, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	testing.expect_value(t, focus(&h, k1), Status.Ok)
	// The pinch-lift and consumed-survivor paths bump no revision,
	// so they complete and clear touch state even at exhaustion.
	testing.expect_value(t, touch_begin(&h, 72, space.Vec2{30, 30}), Status.Ok)
	testing.expect_value(t, touch_begin(&h, 73, space.Vec2{90, 30}), Status.Ok)
	saved_rev := h.st.revision
	h.st.revision = max(u64)
	testing.expect_value(t, touch_end(&h, 73, space.Vec2{90, 30}), Status.Ok)
	testing.expect_value(t, touch_end(&h, 72, space.Vec2{30, 30}), Status.Ok)
	h.st.revision = saved_rev
	inter, _ := interaction(&h)
	testing.expect(t, inter.focus == k1, "pinch lift at exhaustion keeps focus")
	// A single-finger background tap blur does bump the revision:
	// exhaustion rejects before the touch state is zeroed, so the
	// same id is still active (duplicate begin is Invalid) and
	// focus survives; after recovery the tap blurs.
	testing.expect_value(t, touch_begin(&h, 71, space.Vec2{30, 30}), Status.Ok)
	h.st.revision = max(u64)
	testing.expect_value(t, touch_end(&h, 71, space.Vec2{31, 31}), Status.Exhausted)
	testing.expect_value(t, touch_begin(&h, 71, space.Vec2{30, 30}), Status.Invalid)
	h.st.revision = saved_rev
	inter2, _ := interaction(&h)
	testing.expect(t, inter2.focus == k1, "exhausted tap end keeps focus")
	testing.expect_value(t, touch_end(&h, 71, space.Vec2{31, 31}), Status.Ok)
	inter3, _ := interaction(&h)
	testing.expect(t, inter3.focus == Key{}, "recovered tap end blurs")
}

@(test)
test_independent9_fov75_forward_witnesses :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	// Forward witnesses at FOV 75 degrees (focal 800 / (2 tan(37.5deg)),
	// not the 30/45/60/90/120 special cases): orthographic divides by
	// distance 700, perspective by depth 700 - 150 = 550.
	cam := t_cam()
	cam.distance = 700
	cam.fov_deg = 75
	h: Host
	vp := space.Viewport{origin = {30, 40}, width = 1000, height = 800}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, cam, vp, style), Status.Ok)
	defer close(&h)
	body := Body{left = 15, top = 5, right = 25, bottom = 35, units = 4}
	plane := space.Plane{centre = {-60, 80, 150}, orientation = {0, 0, 0, 1}, width = 400, height = 240, scale = 1.25, visible = true, billboard = false}
	key, ast := add(&h, plane, body, "f75", false)
	testing.expect_value(t, ast, Status.Ok)
	focal := 800.0 / (2 * math.tan(0.6544984694978736))
	pts := [3]space.Vec2{{0, 0}, {37.5, 12.25}, {90, 50}}
	for pt in pts {
		lx := pt.x * body.units + body.left
		ly := pt.y * body.units + body.top
		wx := -60 + (lx - plane.width / 2) * plane.scale
		wy := 80 + (plane.height / 2 - ly) * plane.scale
		want_o := space.Vec2{530 + focal * wx / 700, 440 - focal * wy / 700}
		got_o, ost := client_point(&h, key, pt)
		testing.expect_value(t, ost, Status.Ok)
		testing.expect(t, t_close(got_o.x, want_o.x, 1e-6) && t_close(got_o.y, want_o.y, 1e-6), "FOV75 orthographic forward witness mismatch")
		back_o, bst := panel_point(&h, key, want_o)
		testing.expect_value(t, bst, Status.Ok)
		testing.expect(t, t_close(back_o.x, pt.x, 1e-5) && t_close(back_o.y, pt.y, 1e-5), "FOV75 orthographic inverse must recover the panel point")
	}
	pcam := cam
	pcam.projection = .Perspective
	testing.expect_value(t, set_camera(&h, pcam), Status.Ok)
	for pt in pts {
		lx := pt.x * body.units + body.left
		ly := pt.y * body.units + body.top
		wx := -60 + (lx - plane.width / 2) * plane.scale
		wy := 80 + (plane.height / 2 - ly) * plane.scale
		want_p := space.Vec2{530 + focal * wx / 550, 440 - focal * wy / 550}
		got_p, pst := client_point(&h, key, pt)
		testing.expect_value(t, pst, Status.Ok)
		testing.expect(t, t_close(got_p.x, want_p.x, 1e-6) && t_close(got_p.y, want_p.y, 1e-6), "FOV75 perspective forward witness mismatch")
		back_p, bst2 := panel_point(&h, key, want_p)
		testing.expect_value(t, bst2, Status.Ok)
		testing.expect(t, t_close(back_p.x, pt.x, 1e-5) && t_close(back_p.y, pt.y, 1e-5), "FOV75 perspective inverse must recover the panel point")
	}
}

@(test)
test_independent9_body_boundary_neighbours :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	plane := space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
	// Units neighbours: just below the 1e-6 floor and just above the
	// 1e6 ceiling are Invalid before any serial is issued.
	_, s1 := add(&h, plane, Body{units = 9e-7}, "x", false)
	testing.expect_value(t, s1, Status.Invalid)
	_, s2 := add(&h, plane, Body{units = 1000001}, "x", false)
	testing.expect_value(t, s2, Status.Invalid)
	// Panel-extent neighbours: 0.99 points wide (pw < 1), 0.99 points
	// tall (ph < 1) and 1000001 points wide (pw > 1e6) are Invalid.
	narrow_w := plane
	narrow_w.width = 99
	_, s3 := add(&h, narrow_w, Body{units = 100}, "x", false)
	testing.expect_value(t, s3, Status.Invalid)
	narrow_h := plane
	narrow_h.height = 99
	_, s4 := add(&h, narrow_h, Body{units = 100}, "x", false)
	testing.expect_value(t, s4, Status.Invalid)
	wide := plane
	wide.width = 1000001
	_, s5 := add(&h, wide, Body{units = 1}, "x", false)
	testing.expect_value(t, s5, Status.Invalid)
	live_n, _, _ := counts(&h)
	testing.expect_value(t, live_n, 0)
	issued_n, _ := issued(&h)
	testing.expect_value(t, issued_n, u64(0))
	// Just inside the upper extent bound (pw = 999999) is admitted and
	// takes the first serial; its removal keeps the high-water.
	edge := plane
	edge.width = 999999
	edge.height = 10
	key, s6 := add(&h, edge, Body{units = 1}, "edge", false)
	testing.expect_value(t, s6, Status.Ok)
	testing.expect_value(t, key.serial, u64(1))
	testing.expect_value(t, remove(&h, key), Status.Ok)
	_, s7 := add(&h, plane, Body{units = 9e-7}, "x", false)
	testing.expect_value(t, s7, Status.Invalid)
	issued2, _ := issued(&h)
	testing.expect_value(t, issued2, u64(1))
	live2, _, _ := counts(&h)
	testing.expect_value(t, live2, 0)
}

@(test)
test_independent9_update_pose_rejections_and_shift :: proc(t: ^testing.T) {
	h: Host
	k1, _, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	before_plane, _ := get_plane(&h, k1)
	before_pt := client_of_t(t, &h, k1, 10, 10)
	// A zero quaternion and a NaN centre are Invalid pose updates and
	// leave the stored plane untouched.
	bad_q := before_plane
	bad_q.orientation = {0, 0, 0, 0}
	testing.expect_value(t, update(&h, k1, bad_q), Status.Invalid)
	after_q, _ := get_plane(&h, k1)
	testing.expect(t, after_q.centre == before_plane.centre && after_q.orientation == before_plane.orientation, "zero-quaternion update leaves the plane unchanged")
	bad_c := before_plane
	bad_c.centre = {math.nan_f64(), 0, 0}
	testing.expect_value(t, update(&h, k1, bad_c), Status.Invalid)
	after_c, _ := get_plane(&h, k1)
	testing.expect(t, after_c.centre == before_plane.centre && after_c.orientation == before_plane.orientation, "NaN-centre update leaves the plane unchanged")
	// A pose-only centre move applies and shifts the mapped client
	// point by exactly the world shift (focal = distance = 300).
	moved := before_plane
	moved.centre.x += 100
	testing.expect_value(t, update(&h, k1, moved), Status.Ok)
	after_plane, _ := get_plane(&h, k1)
	testing.expect(t, t_close(after_plane.centre.x, before_plane.centre.x + 100, 1e-9) && after_plane.centre.y == before_plane.centre.y && after_plane.centre.z == before_plane.centre.z, "pose update moves only the centre")
	after_pt := client_of_t(t, &h, k1, 10, 10)
	testing.expect(t, t_close(after_pt.x, before_pt.x + 100, 1e-9) && t_close(after_pt.y, before_pt.y, 1e-9), "pose update shifts the client point by the centre shift")
}

@(test)
test_independent9_snapshot_camera_tamper_counterexamples :: proc(t: ^testing.T) {
	h: Host
	k1, _, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	snap, sst := save(&h, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer snapshot_destroy(&snap)
	live_ok := proc(t: ^testing.T, h: ^Host, k1: Key) {
		ep, _ := current_epoch(h)
		testing.expect(t, ep == 1, "live epoch unchanged after camera tamper rejection")
		txt, tst := committed_text(h, k1)
		testing.expect(t, tst == .Ok && txt == "a", "live text unchanged after camera tamper rejection")
	}
	// Each saved-camera field is validated by the staged restore: a
	// zero FOV, a NaN distance and a zero distance are each Invalid
	// with the live epoch, key and text untouched.
	saved_fov := snap.space_snap.camera.fov_deg
	snap.space_snap.camera.fov_deg = 0
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	live_ok(t, &h, k1)
	snap.space_snap.camera.fov_deg = saved_fov
	saved_dist := snap.space_snap.camera.distance
	snap.space_snap.camera.distance = math.nan_f64()
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	live_ok(t, &h, k1)
	snap.space_snap.camera.distance = 0
	testing.expect_value(t, load(&h, &snap), Status.Invalid)
	live_ok(t, &h, k1)
	snap.space_snap.camera.distance = saved_dist
	// The pristine snapshot loads cleanly, advancing the epoch once.
	testing.expect_value(t, load(&h, &snap), Status.Ok)
	ep2, _ := current_epoch(&h)
	testing.expect_value(t, ep2, u64(2))
	_, old_st := committed_text(&h, k1)
	testing.expect_value(t, old_st, Status.Stale)
}

@(test)
test_independent9_map_snapshot_collapsed_flag_tamper :: proc(t: ^testing.T) {
	h: Host
	if !t_map_host(t, &h) {
		return
	}
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&m)
	root, s1 := map_add(&m, {}, "root", false)
	child, s2 := map_add(&m, root, "child", false)
	grand, s3 := map_add(&m, child, "grand", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	testing.expect_value(t, map_collapse(&m, child, true), Status.Ok)
	epoch0, _ := current_epoch(&h)
	cc0, _ := connector_count(&h)
	testing.expect_value(t, cc0, 1)
	gp0, _ := get_plane(&h, grand)
	testing.expect(t, !gp0.visible, "grandchild hidden under collapsed child")
	snap, sst := map_save(&m, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer map_snapshot_destroy(&snap)
	ci := -1
	ri := -1
	for nd, i in snap.nodes {
		if nd.serial == child.serial {
			ci = i
		}
		if nd.serial == root.serial {
			ri = i
		}
	}
	testing.expect(t, ci >= 0 && ri >= 0, "child and root nodes in snapshot")
	if ci >= 0 {
		testing.expect(t, snap.nodes[ci].collapsed, "snapshot records the child collapsed")
	}
	live_ok := proc(t: ^testing.T, h: ^Host, m: ^Map, child: Key, grand: Key, epoch: u64) {
		ep, _ := current_epoch(h)
		testing.expect(t, ep == epoch, "live epoch unchanged after collapsed-flag rejection")
		gcc, _ := connector_count(h)
		testing.expect(t, gcc == 1, "live connectors unchanged after collapsed-flag rejection")
		cnd, _ := map_node(m, child)
		testing.expect(t, cnd.collapsed, "live child still collapsed after rejection")
		gp, _ := get_plane(h, grand)
		testing.expect(t, !gp.visible, "live grandchild still hidden after rejection")
	}
	// Clearing the child collapsed flag contradicts the saved hidden
	// grandchild plane and the single derived connector.
	if ci >= 0 {
		snap.nodes[ci].collapsed = false
		testing.expect_value(t, map_load(&m, &snap), Status.Invalid)
		live_ok(t, &h, &m, child, grand, epoch0)
		snap.nodes[ci].collapsed = true
	}
	// Marking the root collapsed contradicts its visible child plane.
	if ri >= 0 {
		snap.nodes[ri].collapsed = true
		testing.expect_value(t, map_load(&m, &snap), Status.Invalid)
		live_ok(t, &h, &m, child, grand, epoch0)
		snap.nodes[ri].collapsed = false
	}
	// The pristine snapshot loads: epoch advances once, the collapsed
	// flag and hidden grandchild survive by serial.
	testing.expect_value(t, map_load(&m, &snap), Status.Ok)
	ep2, _ := current_epoch(&h)
	testing.expect_value(t, ep2, epoch0 + 1)
	new_child, ncst := map_key(&m, child.serial)
	testing.expect_value(t, ncst, Status.Ok)
	cnd2, _ := map_node(&m, new_child)
	testing.expect(t, cnd2.collapsed, "reloaded child still collapsed")
	new_grand, ngst := map_key(&m, grand.serial)
	testing.expect_value(t, ngst, Status.Ok)
	gp2, gpst := get_plane(&h, new_grand)
	testing.expect_value(t, gpst, Status.Ok)
	testing.expect(t, !gp2.visible, "reloaded grandchild still hidden")
}

@(test)
test_independent10_quaternion_gate_add_update_load :: proc(t: ^testing.T) {
	// Regression for the last failed verify case: a zero quaternion
	// update on a billboard was silently stored as identity by
	// space, so validate_body must reject degenerate orientation
	// components and norms at every entry point (add, update, load),
	// on billboards and fixed planes alike, without issuing a serial
	// or publishing a plane.
	style, sok := t_style(t)
	if !sok {
		return
	}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 4, links = 0, spans = 4}, t_cam(), vp, style), Status.Ok)
	defer close(&h)
	base := space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
	bads := [6]space.Quat{
		{0, 0, 0, 0},
		{1e-13, 0, 0, 0},
		{0, 0, 5e-13, 0},
		{2e9, 0, 0, 1},
		{math.nan_f64(), 0, 0, 1},
		{0, math.inf_f64(1), 0, 1},
	}
	for q in bads {
		bb := base
		bb.orientation = q
		_, bst := add(&h, bb, Body{units = 1}, "bad", false)
		testing.expect_value(t, bst, Status.Invalid)
		fx := base
		fx.billboard = false
		fx.orientation = q
		_, fst := add(&h, fx, Body{units = 1}, "bad", false)
		testing.expect_value(t, fst, Status.Invalid)
	}
	live_n, _, _ := counts(&h)
	testing.expect_value(t, live_n, 0)
	issued_n, _ := issued(&h)
	testing.expect_value(t, issued_n, u64(0))
	// Norm just above the 1e-12 floor is admitted on a billboard
	// (which stores identity), and a non-unit valid quaternion is
	// admitted on a fixed plane and normalized by space.
	tiny := base
	tiny.orientation = {2e-12, 0, 0, 0}
	tk, tst := add(&h, tiny, Body{units = 1}, "tiny", false)
	testing.expect_value(t, tst, Status.Ok)
	testing.expect_value(t, tk.serial, u64(1))
	fixed := base
	fixed.billboard = false
	fixed.orientation = {0, 0, 0, 2}
	fk, fst2 := add(&h, fixed, Body{units = 1}, "fixed", false)
	testing.expect_value(t, fst2, Status.Ok)
	testing.expect_value(t, fk.serial, u64(2))
	// q and -q are the same rotation: the negated identity on a
	// fixed plane maps exactly like identity.
	neg := base
	neg.billboard = false
	neg.orientation = {0, 0, 0, -1}
	neg.centre = {300, 0, 0}
	nk, nst := add(&h, neg, Body{units = 1}, "neg", false)
	testing.expect_value(t, nst, Status.Ok)
	neg_pt := client_of_t(t, &h, nk, 10, 10)
	testing.expect(t, t_close(neg_pt.x, 610, 1e-9) && t_close(neg_pt.y, 260, 1e-9), "negated identity quaternion maps like identity")
	// The same degenerate shapes are Invalid updates that leave the
	// stored plane and its mapping untouched.
	before, _ := get_plane(&h, tk)
	before_pt := client_of_t(t, &h, tk, 10, 10)
	for q in bads {
		bad := before
		bad.orientation = q
		testing.expect_value(t, update(&h, tk, bad), Status.Invalid)
	}
	after, _ := get_plane(&h, tk)
	testing.expect(t, after.centre == before.centre && after.orientation == before.orientation, "degenerate quaternion updates leave the plane unchanged")
	after_pt := client_of_t(t, &h, tk, 10, 10)
	testing.expect(t, t_close(after_pt.x, before_pt.x, 1e-9) && t_close(after_pt.y, before_pt.y, 1e-9), "degenerate quaternion updates leave the mapping unchanged")
	// A non-unit but valid update applies on the billboard.
	good := before
	good.orientation = {0, 0, 0, 2}
	testing.expect_value(t, update(&h, tk, good), Status.Ok)
	// Snapshot load applies the same gate to the saved plane pose:
	// each degenerate tamper is Invalid with epoch and text intact.
	snap, sst := save(&h, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer snapshot_destroy(&snap)
	testing.expect(t, len(snap.space_snap.planes) >= 1, "snapshot carries the billboard plane")
	pi := -1
	for sp, i in snap.space_snap.planes {
		if sp.serial == tk.serial {
			pi = i
		}
	}
	testing.expect(t, pi >= 0, "snapshot plane row for the billboard key")
	if pi < 0 {
		return
	}
	saved_q := snap.space_snap.planes[pi].plane.orientation
	load_bads := [3]space.Quat{{0, 0, 0, 0}, {1e-13, 0, 0, 0}, {2e9, 0, 0, 1}}
	for q in load_bads {
		snap.space_snap.planes[pi].plane.orientation = q
		testing.expect_value(t, load(&h, &snap), Status.Invalid)
		ep, _ := current_epoch(&h)
		testing.expect_value(t, ep, u64(1))
		txt, txt_st := committed_text(&h, tk)
		testing.expect(t, txt_st == .Ok && txt == "tiny", "load quaternion tamper leaves live text intact")
	}
	snap.space_snap.planes[pi].plane.orientation = saved_q
	testing.expect_value(t, load(&h, &snap), Status.Ok)
	ep2, _ := current_epoch(&h)
	testing.expect_value(t, ep2, u64(2))
}

@(test)
test_independent10_fov100_forward_witnesses :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	// Forward witnesses at FOV 100 degrees (focal 900 / (2 tan(50deg)),
	// not the 30/45/60/75/90/120 special cases): orthographic divides
	// by distance 900, perspective by depth 900 - 120 = 780.
	cam := t_cam()
	cam.distance = 900
	cam.fov_deg = 100
	h: Host
	vp := space.Viewport{origin = {10, 20}, width = 1200, height = 900}
	testing.expect_value(t, init(&h, context.allocator, Capacities{planes = 2, links = 0, spans = 4}, cam, vp, style), Status.Ok)
	defer close(&h)
	body := Body{left = 20, top = 10, right = 30, bottom = 20, units = 2.5}
	plane := space.Plane{centre = {40, -30, 120}, orientation = {0, 0, 0, 1}, width = 500, height = 300, scale = 0.8, visible = true, billboard = false}
	key, ast := add(&h, plane, body, "f100", false)
	testing.expect_value(t, ast, Status.Ok)
	focal := 900.0 / (2 * math.tan(0.8726646259971648))
	pts := [3]space.Vec2{{0, 0}, {55.5, 33.25}, {180, 108}}
	for pt in pts {
		lx := pt.x * body.units + body.left
		ly := pt.y * body.units + body.top
		wx := 40 + (lx - plane.width / 2) * plane.scale
		wy := -30 + (plane.height / 2 - ly) * plane.scale
		want_o := space.Vec2{610 + focal * wx / 900, 470 - focal * wy / 900}
		got_o, ost := client_point(&h, key, pt)
		testing.expect_value(t, ost, Status.Ok)
		testing.expect(t, t_close(got_o.x, want_o.x, 1e-6) && t_close(got_o.y, want_o.y, 1e-6), "FOV100 orthographic forward witness mismatch")
		back_o, bst := panel_point(&h, key, want_o)
		testing.expect_value(t, bst, Status.Ok)
		testing.expect(t, t_close(back_o.x, pt.x, 1e-5) && t_close(back_o.y, pt.y, 1e-5), "FOV100 orthographic inverse must recover the panel point")
	}
	pcam := cam
	pcam.projection = .Perspective
	testing.expect_value(t, set_camera(&h, pcam), Status.Ok)
	for pt in pts {
		lx := pt.x * body.units + body.left
		ly := pt.y * body.units + body.top
		wx := 40 + (lx - plane.width / 2) * plane.scale
		wy := -30 + (plane.height / 2 - ly) * plane.scale
		want_p := space.Vec2{610 + focal * wx / 780, 470 - focal * wy / 780}
		got_p, pst := client_point(&h, key, pt)
		testing.expect_value(t, pst, Status.Ok)
		testing.expect(t, t_close(got_p.x, want_p.x, 1e-6) && t_close(got_p.y, want_p.y, 1e-6), "FOV100 perspective forward witness mismatch")
		back_p, bst2 := panel_point(&h, key, want_p)
		testing.expect_value(t, bst2, Status.Ok)
		testing.expect(t, t_close(back_p.x, pt.x, 1e-5) && t_close(back_p.y, pt.y, 1e-5), "FOV100 perspective inverse must recover the panel point")
	}
}

@(test)
test_independent10_revision_exhaustion_add_update_remove :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	plane_before, _ := get_plane(&h, k1)
	issued_before, _ := issued(&h)
	saved_rev := h.st.revision
	// At revision exhaustion the plain mutating operations reject
	// Exhausted before publishing, moving or removing anything:
	// no new serial, no new plane, the pose and text survive.
	h.st.revision = max(u64)
	_, add_st := add(&h, t_plane_at(300), Body{units = 1}, "nope", false)
	testing.expect_value(t, add_st, Status.Exhausted)
	moved := plane_before
	moved.centre.x += 100
	testing.expect_value(t, update(&h, k1, moved), Status.Exhausted)
	testing.expect_value(t, remove(&h, k2), Status.Exhausted)
	live_n, _, _ := counts(&h)
	testing.expect_value(t, live_n, 2)
	issued_after, _ := issued(&h)
	testing.expect_value(t, issued_after, issued_before)
	plane_after, _ := get_plane(&h, k1)
	testing.expect(t, plane_after.centre == plane_before.centre && plane_after.orientation == plane_before.orientation, "exhausted update leaves the plane intact")
	txt, txt_st := committed_text(&h, k2)
	testing.expect(t, txt_st == .Ok && txt == "a", "exhausted remove leaves the panel live")
	// With headroom restored the same operations succeed and take
	// the next fresh serial.
	h.st.revision = saved_rev
	testing.expect_value(t, update(&h, k1, moved), Status.Ok)
	k3, s3 := add(&h, t_plane_at(300), Body{units = 1}, "third", false)
	testing.expect_value(t, s3, Status.Ok)
	testing.expect_value(t, k3.serial, issued_before + 1)
	testing.expect_value(t, remove(&h, k2), Status.Ok)
}

@(test)
test_independent10_twin_map_divergent_replay :: proc(t: ^testing.T) {
	ha: Host
	hb: Host
	hc: Host
	if !t_map_host(t, &ha) {
		return
	}
	defer close(&ha)
	if !t_map_host(t, &hb) {
		return
	}
	defer close(&hb)
	if !t_map_host(t, &hc) {
		return
	}
	defer close(&hc)
	ma: Map
	mb: Map
	mc: Map
	testing.expect_value(t, map_init(&ma, &ha, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&ma)
	testing.expect_value(t, map_init(&mb, &hb, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&mb)
	testing.expect_value(t, map_init(&mc, &hc, context.allocator, 8, 16), Status.Ok)
	defer map_destroy(&mc)
	root, s1 := map_add(&ma, {}, "root", false)
	child, s2 := map_add(&ma, root, "child", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	snap, sst := map_save(&ma, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer map_snapshot_destroy(&snap)
	// The same authored map snapshot replays into two fresh foreign
	// hosts; both land at epoch 2 while the author stays at epoch 1.
	testing.expect_value(t, map_load(&mb, &snap), Status.Ok)
	testing.expect_value(t, map_load(&mc, &snap), Status.Ok)
	ep_a, _ := current_epoch(&ha)
	ep_b, _ := current_epoch(&hb)
	ep_c, _ := current_epoch(&hc)
	testing.expect(t, ep_a == 1 && ep_b == 2 && ep_c == 2, "twin map replay epochs")
	b_child, bc_st := map_key(&mb, child.serial)
	testing.expect_value(t, bc_st, Status.Ok)
	c_child, cc_st := map_key(&mc, child.serial)
	testing.expect_value(t, cc_st, Status.Ok)
	b_node0, _ := map_node(&mb, b_child)
	c_node0, _ := map_node(&mc, c_child)
	a_node0, _ := map_node(&ma, child)
	testing.expect(t, b_node0.centre == a_node0.centre && c_node0.centre == a_node0.centre, "twin replays start from the authored centre")
	// Diverging B alone (move its child) leaves C and A untouched in
	// both the graph record and the live plane.
	testing.expect_value(t, map_move(&mb, b_child, space.Vec3{640, 300, 10}), Status.Ok)
	b_node1, _ := map_node(&mb, b_child)
	c_node1, _ := map_node(&mc, c_child)
	a_node1, _ := map_node(&ma, child)
	testing.expect(t, b_node1.centre == space.Vec3{640, 300, 10}, "moved twin node takes the new centre")
	testing.expect(t, c_node1.centre == a_node0.centre && a_node1.centre == a_node0.centre, "sibling twin and author keep the original centre")
	b_plane, _ := get_plane(&hb, b_child)
	c_plane, _ := get_plane(&hc, c_child)
	testing.expect(t, b_plane.centre == space.Vec3{640, 300, 10} && c_plane.centre == a_node0.centre, "twin divergence reaches only B's live plane")
	b_txt, _ := committed_text(&hb, b_child)
	c_txt, _ := committed_text(&hc, c_child)
	a_txt, _ := committed_text(&ha, child)
	testing.expect(t, b_txt == "child" && c_txt == "child" && a_txt == "child", "graph divergence never replaces text in any twin")
	// Reloading the shared snapshot into C restores its centre and
	// advances only C's epoch.
	testing.expect_value(t, map_move(&mc, c_child, space.Vec3{111, 222, 333}), Status.Ok)
	testing.expect_value(t, map_load(&mc, &snap), Status.Ok)
	c_child2, cc2_st := map_key(&mc, child.serial)
	testing.expect_value(t, cc2_st, Status.Ok)
	c_node2, _ := map_node(&mc, c_child2)
	testing.expect(t, c_node2.centre == a_node0.centre, "reloaded twin restores the authored centre")
	ep_c2, _ := current_epoch(&hc)
	testing.expect_value(t, ep_c2, u64(3))
}

@(test)
test_independent10_map_load_allocation_sweep_populated :: proc(t: ^testing.T) {
	style, sok := t_style(t)
	if !sok {
		return
	}
	// Failing-allocator sweep through staged map_load on a populated
	// graph: validation scratch, the staged node copy and the host
	// load candidate all allocate from the failing allocator, so
	// every injected failure must leave the live epoch, graph count,
	// moved centre, connectors and texts untouched under
	// bad-memory tracking; the first success restores the snapshot
	// centre and advances the epoch exactly once.
	state := Fail_State{backing = context.allocator}
	alloc := fail_allocator(&state)
	h: Host
	vp := space.Viewport{width = 1600, height = 1000}
	cam := t_cam()
	cam.distance = 1000
	testing.expect_value(t, init(&h, alloc, Capacities{planes = 8, links = 8, spans = 16}, cam, vp, style), Status.Ok)
	defer close(&h)
	m: Map
	testing.expect_value(t, map_init(&m, &h, alloc, 8, 16), Status.Ok)
	defer map_destroy(&m)
	root, s1 := map_add(&m, {}, "root", false)
	child, s2 := map_add(&m, root, "child", false)
	_, s3 := map_add(&m, child, "grand", false)
	testing.expect_value(t, s1, Status.Ok)
	testing.expect_value(t, s2, Status.Ok)
	testing.expect_value(t, s3, Status.Ok)
	child_node0, _ := map_node(&m, child)
	snap, sst := map_save(&m, context.allocator)
	testing.expect_value(t, sst, Status.Ok)
	defer map_snapshot_destroy(&snap)
	// Diverge the live graph from the snapshot; failed loads must
	// preserve this moved state, not the snapshot state.
	testing.expect_value(t, map_move(&m, child, space.Vec3{640, 300, 10}), Status.Ok)
	epoch0, _ := current_epoch(&h)
	count0, _ := map_count(&m)
	cc0, _ := connector_count(&h)
	testing.expect(t, count0 == 3 && cc0 == 2, "populated graph before the sweep")
	succeeded := false
	for fail_at in 1 ..< 1500 {
		state.count = 0
		state.fail_at = fail_at
		lst := map_load(&m, &snap)
		if lst == .Ok {
			succeeded = true
			break
		}
		testing.expect(t, lst == .Out_Of_Memory || lst == .Panel_Error, "failed map_load reports allocation failure")
		ep, _ := current_epoch(&h)
		testing.expect_value(t, ep, epoch0)
		mc, _ := map_count(&m)
		testing.expect_value(t, mc, count0)
		cc, _ := connector_count(&h)
		testing.expect_value(t, cc, cc0)
		nd, nd_st := map_node(&m, child)
		testing.expect(t, nd_st == .Ok && nd.centre == space.Vec3{640, 300, 10}, "failed map_load leaves the moved centre intact")
		txt, txt_st := committed_text(&h, child)
		testing.expect(t, txt_st == .Ok && txt == "child", "failed map_load leaves live text intact")
	}
	testing.expect(t, succeeded, "map_load allocation sweep eventually succeeds")
	state.fail_at = 0
	// The successful sweep load already published the snapshot once;
	// a clean retry publishes it again at exactly one more epoch.
	ep_swept, _ := current_epoch(&h)
	testing.expect_value(t, ep_swept, epoch0 + 1)
	testing.expect_value(t, map_load(&m, &snap), Status.Ok)
	ep2, _ := current_epoch(&h)
	testing.expect_value(t, ep2, epoch0 + 2)
	new_child, nc_st := map_key(&m, child.serial)
	testing.expect_value(t, nc_st, Status.Ok)
	nd2, nd2_st := map_node(&m, new_child)
	testing.expect(t, nd2_st == .Ok && nd2.centre == child_node0.centre, "clean map_load restores the snapshot centre")
	mc2, _ := map_count(&m)
	testing.expect_value(t, mc2, count0)
	cc2, _ := connector_count(&h)
	testing.expect_value(t, cc2, cc0)
}
