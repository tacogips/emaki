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

test_independent_frame_geometry_counterexamples :: proc(t: ^testing.T) {
	h: Host
	k1, k2, ok := t_two_panels(t, &h)
	if !ok {
		return
	}
	defer close(&h)
	recs := make([]space.Plane_Record, 4, context.temp_allocator)
	paints := make([]space.Handle, 4, context.temp_allocator)
	spans := make([]space.Connector_Span, 4, context.temp_allocator)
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
	// IME bounds: reversed ranges are Invalid; a range anchored before
	// the first scalar has no fragment and misses.
	_, ist := ime_bounds(&h, k1, fr6.token, rc.UTF16_Range{3, 1})
	testing.expect_value(t, ist, Status.Invalid)
	_, ist2 := ime_bounds(&h, k1, fr6.token, rc.UTF16_Range{0, 0})
	testing.expect_value(t, ist2, Status.Miss)
}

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
	_, cst2 := counts(&h)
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
	testing.expect(t, sel_hi_out > sel_hi_in, "outside drag extends selection through the unrestricted inverse map")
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
	good := space.Connector {
		id = 7,
		from = space.Anchor{kind = .Element, handle = space.Handle(k1.serial), u = 1, v = 0.5},
		to = space.Anchor{kind = .Element, handle = space.Handle(k2.serial), u = 0, v = 0.5},
		kind = .Cubic,
		tangent0 = {160, 0, 0},
		tangent1 = {160, 0, 0},
		stroke_width = 1,
		color = {1, 1, 1, 1},
	}
	one := [1]space.Connector{good}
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
	two_same := [2]space.Connector{good, good}
	testing.expect_value(t, set_connectors(&h, two_same[:]), Status.Duplicate)
	stale_conn := good
	stale_conn.id = 8
	stale_conn.to.handle = space.Handle(9999)
	one_stale := [1]space.Connector{stale_conn}
	testing.expect_value(t, set_connectors(&h, one_stale[:]), Status.Stale)
	other := good
	other.id = 9
	two_distinct := [2]space.Connector{good, other}
	testing.expect_value(t, set_connectors(&h, two_distinct[:]), Status.Full)
	bad_shape := good
	bad_shape.id = 10
	bad_shape.stroke_width = 0
	one_bad := [1]space.Connector{bad_shape}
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
	testing.expect(t, abs(shift - delta) <= max(0.05, 0.1 * delta), "selection shift equals the scroll delta applied exactly once")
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
