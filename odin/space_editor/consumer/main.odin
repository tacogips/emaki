package main

// Public-API consumer for odin/space_editor: two overlapping documents are
// edited through the real host (front selection by drag, marked preview
// discarded on focus switch, commit/undo/redo on the second), wheel scroll
// versus zoom, both background gestures, both touch orders with an ignored
// third finger, an interrupted camera flight, resize with fresh frame
// priorities and stale-geometry refusal, mind-map collapse/move/relink
// with graph undo/redo, rejected snapshot candidates with unchanged live
// state, and save/reopen continuing to edit. Prints
// SPACE_EDITOR_CONSUMER_OK only after every production effect checks out.
//
// This headless gate cannot certify live AppKit keyboard/IME or the Gekko
// texture pass; see space_editor implementation.md for that handoff.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import se ".."
import space "../../space"
import re "../../rich_editor"
import rc "../../rich_commands"
import typography "../../typography"

fail :: proc(msg: string) -> ! {
	fmt.eprintfln("consumer failure: %s", msg)
	os.exit(1)
}

check :: proc(cond: bool, msg: string) {
	if !cond {
		fail(msg)
	}
}

check_st :: proc(st: se.Status, msg: string) {
	if st != .Ok {
		fail(fmt.tprintf("%s (status %v)", msg, st))
	}
}

close_to :: proc(got, want, eps: f64) -> bool {
	return abs(got - want) <= eps
}

client_of :: proc(h: ^se.Host, key: se.Key, x, y: f64) -> space.Vec2 {
	p, st := se.client_point(h, key, space.Vec2{x, y})
	check_st(st, "client_point")
	return p
}

key_for_serial :: proc(h: ^se.Host, serial: u64) -> se.Key {
	buf: [32]se.Key
	n, st := se.enumerate(h, buf[:])
	check_st(st, "enumerate")
	for i in 0 ..< n {
		if buf[i].serial == serial {
			return buf[i]
		}
	}
	fail("serial not enumerated")
}

focus_serial :: proc(h: ^se.Host) -> u64 {
	inter, st := se.interaction(h)
	check_st(st, "interaction")
	return inter.focus.serial
}

owner_serial :: proc(h: ^se.Host) -> u64 {
	inter, st := se.interaction(h)
	check_st(st, "interaction")
	return inter.owner.serial
}

committed :: proc(h: ^se.Host, key: se.Key) -> string {
	t, st := se.committed_text(h, key)
	check_st(st, "committed_text")
	return t
}

// Host text is a borrow. The expected value must survive edits and reload.
snapshot_text :: proc(h: ^se.Host, key: se.Key) -> string {
	text, err := strings.clone(committed(h, key), context.allocator)
	check(err == nil, "copy committed text")
	return text
}

camera_of :: proc(h: ^se.Host) -> space.Camera {
	c, st := se.camera(h)
	check_st(st, "camera")
	return c
}

target_range :: proc(from, to: uint) -> rc.Optional_Range {
	return rc.Optional_Range{true, rc.UTF16_Range{from, to}}
}

main :: proc() {
	font, fst := typography.named_font("Helvetica")
	check(fst == .Ok, "named_font")
	style := re.Style {
		font = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1,
		wrap = true,
		cursor = .Bar,
		foreground = {0, 0, 0, 1},
		caret = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}
	cam := space.Camera{projection = .Orthographic, target = {}, distance = 1000, fov_deg = 90, near = 10, far = 100000}
	vp := space.Viewport{width = 1600, height = 1000}

	h: se.Host
	// Span budget: each visible cubic connector tessellates into 24
	// chords and a chord crossing up to 4 displayed planes can split
	// into up to 13 spans, so 3 connectors need up to 936 spans; a
	// 64-span scratch correctly reported Full at the first frame.
	check_st(se.init(&h, context.allocator, se.Capacities{planes = 16, links = 16, spans = 1024}, cam, vp, style), "init host")

	m: se.Map
	check_st(se.map_init(&m, &h, context.allocator, 16, 32), "map_init")

	long_text, lerr := strings.repeat("root line\n", 30, context.temp_allocator)
	check(lerr == nil, "repeat long text")

	root_key, st1 := se.map_add(&m, {}, long_text, false)
	check_st(st1, "add root")
	beta_key, st2 := se.map_add(&m, root_key, "beta", false)
	check_st(st2, "add beta")
	gamma_key, st3 := se.map_add(&m, beta_key, "gamma", false)
	check_st(st3, "add gamma")
	delta_key, st4 := se.map_add(&m, root_key, "delta text", false)
	check_st(st4, "add delta")

	// Overlap beta onto root, then edit through the foremost plane.
	nd, nst := se.map_node(&m, beta_key)
	check_st(nst, "beta node")
	overlap := nd.centre
	overlap.x = 30
	overlap.z = 10
	check_st(se.map_move(&m, beta_key, overlap), "move beta to overlap")

	recs := make([]space.Plane_Record, 16, context.temp_allocator)
	paints := make([]space.Handle, 16, context.temp_allocator)
	spans := make([]space.Connector_Span, 1024, context.temp_allocator)
	works := make([]se.Work_Item, 16, context.temp_allocator)
	fr, fst2 := se.frame(&h, recs, paints, spans, works)
	check_st(fst2, "frame")
	check(len(fr.paint) >= 2, "overlap paint has both planes")
	// Paint is back-to-front: beta (z = 10) is strictly in front of
	// root (z = 0), so beta must be the later of the pair in paint
	// and therefore the foremost plane. Anything else is a failure,
	// never a reason to edit the back document instead.
	front_key := root_key
	for hd in fr.paint {
		if u64(hd) == beta_key.serial {
			front_key = beta_key
		} else if u64(hd) == root_key.serial {
			front_key = root_key
		}
	}
	check(front_key == beta_key, "beta is the foremost plane in the overlap")
	// Cross-check with a real pick through down(): the click lands on the
	// front plane's panel point and focuses it.
	front_pt := client_of(&h, front_key, 20, 10)
	check_st(se.down(&h, front_pt, 1), "down on front plane")
	check(focus_serial(&h) == front_key.serial, "front plane focused")
	check(owner_serial(&h) == front_key.serial, "front plane captured on drag")

	drag_pt := client_of(&h, front_key, 70, 10)
	check_st(se.drag(&h, drag_pt, 1), "drag selection on front")
	doc_front, dst := se.document(&h, front_key)
	check_st(dst, "document front")
	sel_lo := min(doc_front.selection.from, doc_front.selection.to)
	sel_hi := max(doc_front.selection.from, doc_front.selection.to)
	check(sel_hi > sel_lo, "drag produced a selection")
	check_st(se.up(&h, 1), "up releases front")
	check(owner_serial(&h) == 0, "capture released after up")
	check(focus_serial(&h) == front_key.serial, "focus kept after up")
	check(se.up(&h, 1) == .Wrong_Pointer, "second up is wrong pointer")

	orig_front := snapshot_text(&h, front_key)
	defer delete(orig_front)
	check(len(orig_front) > 0, "front text present")

	// Marked preview is active-only; switching focus discards it.
	check_st(se.input(&h, front_key, re.Event{kind = .Mark, text = "m", target = target_range(0, 1)}), "mark m")
	doc_marked, _ := se.document(&h, front_key)
	check(doc_marked.marked.present, "marked range present while composing")
	active_now, _ := se.active_text(&h, front_key)
	check(len(active_now) > 0 && active_now[0] == 'm', "active preview is m")
	check(committed(&h, front_key) == orig_front, "committed unchanged while marked")

	other_key := beta_key if front_key.serial == root_key.serial else root_key
	check_st(se.focus(&h, other_key), "switch focus")
	check(committed(&h, front_key) == orig_front, "preview discarded on focus switch")
	doc_after, _ := se.document(&h, front_key)
	check(!doc_after.marked.present, "mark cleared after focus switch")

	// Commit and panel undo/redo on the second document.
	orig_other := snapshot_text(&h, other_key)
	defer delete(orig_other)
	check_st(se.input(&h, other_key, re.Event{kind = .Commit, text = "x", target = target_range(0, 1)}), "commit x")
	check(strings.has_prefix(committed(&h, other_key), "x"), "committed starts with x after commit")
	check_st(se.input(&h, other_key, re.Event{kind = .Key, key = "z", mods = {.Command}}), "undo key")
	check(committed(&h, other_key) == orig_other, "undo restored other text")
	check_st(se.input(&h, other_key, re.Event{kind = .Key, key = "z", mods = {.Command, .Shift}}), "redo key")
	check(strings.has_prefix(committed(&h, other_key), "x"), "redo reapplied x")

	// Focused wheel scrolls the panel; modified/empty wheel zooms.
	check_st(se.focus(&h, root_key), "focus root for wheel")
	doc_r1, _ := se.document(&h, root_key)
	cam_r1 := camera_of(&h)
	wheel_pt := client_of(&h, root_key, 50, 50)
	check_st(se.wheel(&h, wheel_pt, -30, true, {}), "focused wheel scroll")
	doc_r2, _ := se.document(&h, root_key)
	check(doc_r2.scroll_y > doc_r1.scroll_y, "wheel scrolled focused panel")
	check(camera_of(&h).distance == cam_r1.distance, "wheel scroll did not zoom")
	check_st(se.wheel(&h, space.Vec2{30, 30}, -100, true, {.Command}), "command wheel zoom")
	check(camera_of(&h).distance != cam_r1.distance, "command wheel zoomed camera")

	// Background orbit and pan, plus tap-to-blur.
	cam_b1 := camera_of(&h)
	check_st(se.background_begin(&h, space.Vec2{30, 30}, 7, .Orbit), "bg orbit begin")
	check_st(se.background_move(&h, space.Vec2{70, 50}, 7), "bg orbit move")
	check_st(se.background_end(&h, space.Vec2{70, 50}, 7), "bg orbit end")
	cam_b2 := camera_of(&h)
	check(cam_b2.yaw_deg != cam_b1.yaw_deg || cam_b2.pitch_deg != cam_b1.pitch_deg, "orbit moved camera")
	check_st(se.background_begin(&h, space.Vec2{30, 30}, 7, .Pan), "bg pan begin")
	check_st(se.background_move(&h, space.Vec2{50, 40}, 7), "bg pan move")
	check_st(se.background_end(&h, space.Vec2{50, 40}, 7), "bg pan end")
	cam_b3 := camera_of(&h)
	check(cam_b3.target != cam_b2.target, "pan moved target")
	check_st(se.focus(&h, beta_key), "refocus beta for tap")
	check_st(se.background_begin(&h, space.Vec2{30, 30}, 7, .Orbit), "tap begin")
	check_st(se.background_end(&h, space.Vec2{30, 30}, 7), "tap end")
	check(focus_serial(&h) == 0, "background tap blurred")

	// Touch order A: editor first, second touch cancels capture, pinch.
	// Use a beta-only point (panel x = 180 is past root's right edge)
	// so the first touch must land on beta regardless of paint order.
	tp1 := client_of(&h, beta_key, 180, 10)
	check_st(se.touch_begin(&h, 11, tp1), "touch1 on editor")
	check(focus_serial(&h) == beta_key.serial, "touch1 focused beta")
	touch_inter, _ := se.interaction(&h)
	// The editor-first witness is unconditional: the first touch
	// must capture beta under pointer 11 before the second touch
	// cancels that capture and starts the pinch. No capture means
	// the consumer fails here, never skips the pinch checks.
	check(touch_inter.pointer == 11 && touch_inter.owner.serial == beta_key.serial, "touch1 captured beta dragging")
	check_st(se.touch_begin(&h, 12, space.Vec2{400, 300}), "touch2 starts pinch")
	check(owner_serial(&h) == 0, "second touch cancelled editor capture")
	check(focus_serial(&h) == beta_key.serial, "capture cancel kept focus")
	cam_t1 := camera_of(&h)
	check_st(se.touch_move(&h, 11, space.Vec2{tp1.x + 80, tp1.y}), "pinch move")
	check(camera_of(&h).distance != cam_t1.distance, "pinch zoomed")
	check_st(se.touch_end(&h, 11, space.Vec2{tp1.x + 80, tp1.y}), "pinch first lift")
	cam_t2 := camera_of(&h)
	check_st(se.touch_move(&h, 12, space.Vec2{700, 300}), "survivor move consumed")
	check(camera_of(&h).distance == cam_t2.distance, "survivor produced no camera move")
	check_st(se.touch_end(&h, 12, space.Vec2{700, 300}), "survivor lift")

	// Touch order B: background first, third finger ignored.
	cam_u1 := camera_of(&h)
	check_st(se.touch_begin(&h, 21, space.Vec2{30, 30}), "touch bg first")
	check_st(se.touch_begin(&h, 22, space.Vec2{90, 30}), "touch bg second pinch")
	check_st(se.touch_begin(&h, 23, space.Vec2{500, 500}), "third touch ignored begin")
	cam_u2 := camera_of(&h)
	check_st(se.touch_move(&h, 23, space.Vec2{650, 620}), "third touch move ignored")
	cam_u3 := camera_of(&h)
	check(cam_u3.distance == cam_u2.distance && cam_u3.yaw_deg == cam_u2.yaw_deg, "third finger changed nothing")
	check_st(se.touch_move(&h, 22, space.Vec2{180, 30}), "pinch spread")
	check(camera_of(&h).distance != cam_u3.distance, "background pinch zoomed")
	check_st(se.touch_end(&h, 21, space.Vec2{30, 30}), "bg pinch first lift")
	check_st(se.touch_move(&h, 22, space.Vec2{320, 30}), "bg survivor consumed")
	check_st(se.touch_end(&h, 22, space.Vec2{320, 30}), "bg survivor lift")
	_ = cam_u1

	// Interrupted flight: direct manipulation wins over a later tick.
	cam_f0 := camera_of(&h)
	target_cam := cam_f0
	target_cam.yaw_deg += 40
	target_cam.distance *= 0.5
	check_st(se.fly_to(&h, target_cam, 1000), "fly begin")
	check_st(se.tick(&h, 400), "fly tick mid")
	cam_f1 := camera_of(&h)
	check(!close_to(cam_f1.yaw_deg, cam_f0.yaw_deg, 1e-9), "flight moved yaw")
	check_st(se.orbit(&h, 10, 0), "direct orbit interrupts flight")
	cam_f2 := camera_of(&h)
	check_st(se.tick(&h, 1000), "late tick after interrupt")
	cam_f3 := camera_of(&h)
	check(cam_f3.yaw_deg == cam_f2.yaw_deg, "late tick did not overwrite orbit")

	// Resize, fresh priorities, stale geometry refusal.
	fr_a, fst_a := se.frame(&h, recs, paints, spans, works)
	check_st(fst_a, "frame a")
	token_a := fr_a.token
	check_st(se.focus(&h, beta_key), "focus beta for priorities")
	geo_stale := se_status_of_geometry(&h, token_a)
	check(geo_stale == .Stale_Frame, "stale token refused")
	fr_b, fst_b := se.frame(&h, recs, paints, spans, works)
	check_st(fst_b, "frame b")
	check(len(fr_b.work) > 0 && fr_b.work[0].key.serial == beta_key.serial, "focused panel first in work list")
	before_resize_pt := client_of(&h, beta_key, 20, 16)
	check_st(se.resize(&h, space.Viewport{width = 1600, height = 1200}), "resize height")
	after_resize_pt := client_of(&h, beta_key, 20, 16)
	check(!close_to(after_resize_pt.y, before_resize_pt.y, 1e-9), "resize moved panel point")
	fr_c, fst_c := se.frame(&h, recs, paints, spans, works)
	check_st(fst_c, "frame after resize")
	geo_out, gst2 := se.geometry(&h, beta_key, fr_c.token, nil, nil)
	check_st(gst2, "geometry with fresh token")
	check(geo_out.caret_valid, "caret quad present after resize")

	// Collapse the branch containing the focused node, then expand it
	// with text history intact.
	check_st(se.focus(&h, gamma_key), "focus gamma")
	check_st(se.input(&h, gamma_key, re.Event{kind = .Insert, text = "!"}), "insert into gamma")
	check(strings.contains(committed(&h, gamma_key), "!"), "gamma insert committed")
	check_st(se.map_collapse(&m, beta_key, true), "collapse beta branch")
	g_plane, gp_st := se.get_plane(&h, gamma_key)
	check_st(gp_st, "gamma plane after collapse")
	check(!g_plane.visible, "gamma hidden by collapse")
	check(focus_serial(&h) == 0, "collapse of focused branch blurred")
	check_st(se.map_collapse(&m, beta_key, false), "expand beta branch")
	g_plane2, _ := se.get_plane(&h, gamma_key)
	check(g_plane2.visible, "gamma visible after expand")
	check(strings.contains(committed(&h, gamma_key), "!"), "gamma history intact after expand")
	check_st(se.focus(&h, gamma_key), "refocus gamma")
	check_st(se.input(&h, gamma_key, re.Event{kind = .Key, key = "z", mods = {.Command}}), "gamma undo")
	check(committed(&h, gamma_key) == "gamma", "gamma undo removed insert")
	check_st(se.input(&h, gamma_key, re.Event{kind = .Key, key = "z", mods = {.Command, .Shift}}), "gamma redo")
	check(strings.contains(committed(&h, gamma_key), "!"), "gamma redo reapplied insert")

	// Move and relink with graph undo/redo.
	check_st(se.map_move(&m, delta_key, space.Vec3{500, 100, 0}), "move delta")
	dn, _ := se.map_node(&m, delta_key)
	check(dn.centre == space.Vec3{500, 100, 0}, "delta centre moved")
	conn_count, cc_st := se.connector_count(&h)
	check_st(cc_st, "connector count")
	found_delta_conn := false
	for ci in 0 ..< conn_count {
		conn, cok := se.connector_at(&h, ci)
		check(cok, "connector_at")
		if conn.id == delta_key.serial {
			found_delta_conn = true
			check(u64(conn.from.handle) == root_key.serial, "delta connector from root")
			check(u64(conn.to.handle) == delta_key.serial, "delta connector to delta")
		}
	}
	check(found_delta_conn, "delta connector present after move")
	check_st(se.map_relink(&m, gamma_key, delta_key), "relink gamma under delta")
	gn, _ := se.map_node(&m, gamma_key)
	check(gn.parent == delta_key.serial, "gamma relinked under delta")
	check_st(se.map_undo(&m), "graph undo relink")
	gn2, _ := se.map_node(&m, gamma_key)
	check(gn2.parent == beta_key.serial, "graph undo restored beta parent")
	check_st(se.map_redo(&m), "graph redo relink")
	gn3, _ := se.map_node(&m, gamma_key)
	check(gn3.parent == delta_key.serial, "graph redo relinked gamma")

	// Read-only node, then save including it.
	ro_key, ro_st := se.map_add(&m, root_key, "readonly", true)
	check_st(ro_st, "add read-only node")
	check_st(se.focus(&h, ro_key), "focus read-only")
	ro_insert := se.input(&h, ro_key, re.Event{kind = .Insert, text = "Z"})
	check(ro_insert == .Read_Only, "read-only insert denied")
	check_st(se.input(&h, ro_key, re.Event{kind = .Select, target = target_range(0, 3)}), "read-only select allowed")

	cam_saved := camera_of(&h)
	root_text_saved := snapshot_text(&h, root_key)
	defer delete(root_text_saved)
	conn_saved, _ := se.connector_count(&h)
	epoch_saved, _ := se.current_epoch(&h)
	snap, snap_st := se.map_save(&m, context.allocator)
	check_st(snap_st, "map save")

	// Reject malformed candidates without publishing partial changes.
	gi := find_node_in_snap(&snap, gamma_key.serial)
	check(gi >= 0 && len(snap.host_snap.space_snap.connectors) >= 2, "snapshot shape for rejection cases")

	snap.host_snap.space_snap.connectors[1].id = snap.host_snap.space_snap.connectors[0].id
	dup_st := se.map_load(&m, &snap)
	check(dup_st == .Duplicate, "duplicate connector rejected as Duplicate")
	snap.host_snap.space_snap.connectors[1].id = gamma_key.serial
	check_live_state(&h, root_key, epoch_saved, root_text_saved, conn_saved)

	saved_parent := snap.nodes[gi].parent
	snap.nodes[gi].parent = gamma_key.serial
	check(se.map_load(&m, &snap) == .Invalid, "self-parent cycle rejected")
	snap.nodes[gi].parent = saved_parent
	check_live_state(&h, root_key, epoch_saved, root_text_saved, conn_saved)

	snap.nodes[gi].parent = 9999
	check(se.map_load(&m, &snap) == .Invalid, "dangling parent rejected")
	snap.nodes[gi].parent = saved_parent
	check_live_state(&h, root_key, epoch_saved, root_text_saved, conn_saved)

	snap.version = 99
	check(se.map_load(&m, &snap) == .Invalid, "bad map version rejected")
	snap.version = 1
	check_live_state(&h, root_key, epoch_saved, root_text_saved, conn_saved)

	snap.host_snap.version = 99
	check(se.map_load(&m, &snap) == .Invalid, "bad host version rejected")
	snap.host_snap.version = 1
	check_live_state(&h, root_key, epoch_saved, root_text_saved, conn_saved)

	// Over-capacity load into a smaller, populated host/map is Full
	// and changes nothing there: the small host's own panel, epoch
	// and graph survive both the host load and the map load.
	h2: se.Host
	check_st(se.init(&h2, context.allocator, se.Capacities{planes = 1, links = 1, spans = 4}, cam, vp, style), "init small host")
	m2: se.Map
	check_st(se.map_init(&m2, &h2, context.allocator, 1, 4), "map_init small map")
	small_root, small_st := se.map_add(&m2, {}, "smallroot", false)
	check_st(small_st, "populate small map")
	small_epoch, _ := se.current_epoch(&h2)
	full_st := se.load(&h2, &snap.host_snap)
	check(full_st == .Full, "over-capacity host load is Full")
	model_st := se.map_load(&m2, &snap)
	check(model_st == .Full, "over-capacity map load is Full")
	small_epoch_after, _ := se.current_epoch(&h2)
	check(small_epoch_after == small_epoch, "small host epoch unchanged after Full loads")
	check(committed(&h2, small_root) == "smallroot", "populated small host text unchanged after Full loads")
	small_n, _ := se.map_count(&m2)
	check(small_n == 1, "populated small map count unchanged after Full loads")
	se.map_destroy(&m2)
	check_st(se.close(&h2), "close small host")
	check_live_state(&h, root_key, epoch_saved, root_text_saved, conn_saved)

	// Reopen: old keys stale, camera/links/visibility/text/read-only kept.
	check_st(se.map_load(&m, &snap), "map load reopen")
	_, stale_st := se.get_plane(&h, root_key)
	check(stale_st == .Stale, "pre-load key stale after reopen")
	new_root := key_for_serial(&h, root_key.serial)
	new_ro := key_for_serial(&h, ro_key.serial)
	new_gamma := key_for_serial(&h, gamma_key.serial)
	cam_after := camera_of(&h)
	check(cam_after.yaw_deg == cam_saved.yaw_deg && cam_after.distance == cam_saved.distance, "camera restored")
	check(cam_after.target == cam_saved.target, "target restored")
	cc_after, _ := se.connector_count(&h)
	check(cc_after == conn_saved, "connector count restored")
	check(committed(&h, new_root) == root_text_saved, "root text restored")
	gp_after, _ := se.get_plane(&h, new_gamma)
	check(gp_after.visible, "gamma visibility restored")
	check_st(se.focus(&h, new_ro), "focus restored read-only")
	check(se.input(&h, new_ro, re.Event{kind = .Insert, text = "Z"}) == .Read_Only, "read-only still denied after reopen")

	// Continue editing after reopen.
	len_before := len(committed(&h, new_root))
	check_st(se.focus(&h, new_root), "focus root after reopen")
	check_st(se.input(&h, new_root, re.Event{kind = .Insert, text = ">"}), "insert after reopen")
	check(len(committed(&h, new_root)) == len_before + 1, "edit after reopen grew text")

	// Clean and failed teardown, then repeated close. The failed
	// teardown is witnessed through the public API alone: a probing
	// allocator attempts close from inside save(), while the host is
	// legitimately busy, and must be refused with Busy and state owned.
	se.map_snapshot_destroy(&snap)
	se.map_destroy(&m)
	probe: Close_Probe
	probe.backing = context.allocator
	probe.host = &h
	probe_alloc := runtime.Allocator{procedure = close_probe_proc, data = &probe}
	probe_snap, probe_st := se.save(&h, probe_alloc)
	check_st(probe_st, "probe save")
	check(probe.tried && probe.result == .Busy, "busy close refused with state owned")
	se.snapshot_destroy(&probe_snap)
	check_st(se.close(&h), "close after busy clears")
	check_st(se.close(&h), "repeated close ok")

	fmt.println("SPACE_EDITOR_CONSUMER_OK")
}

se_status_of_geometry :: proc(h: ^se.Host, token: se.Token) -> se.Status {
	_, st := se.geometry(h, key_for_serial(h, 1), token, nil, nil)
	return st
}

check_live_state :: proc(h: ^se.Host, root_key: se.Key, epoch_saved: u64, root_text_saved: string, conn_saved: int) {
	ep, _ := se.current_epoch(h)
	check(ep == epoch_saved, "live epoch unchanged after rejection")
	check(committed(h, root_key) == root_text_saved, "live text unchanged after rejection")
	cc, _ := se.connector_count(h)
	check(cc == conn_saved, "live connectors unchanged after rejection")
}

find_node_in_snap :: proc(s: ^se.Map_Snapshot, serial: u64) -> int {
	for nd, i in s.nodes {
		if nd.serial == serial {
			return i
		}
	}
	return -1
}

// Close_Probe wraps the backing allocator and, on its first allocation,
// attempts se.close on the host from inside whichever host operation is
// running. That operation holds the host busy guard, so the close must
// return Busy and leave every owned panel in place for the retry.
Close_Probe :: struct {
	backing: runtime.Allocator,
	host:    ^se.Host,
	tried:   bool,
	result:  se.Status,
}

close_probe_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	probe := (^Close_Probe)(data)
	if !probe.tried {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed:
			probe.tried = true
			probe.result = se.close(probe.host)
		}
	}
	return probe.backing.procedure(probe.backing.data, mode, size, alignment, old_memory, old_size, loc)
}
