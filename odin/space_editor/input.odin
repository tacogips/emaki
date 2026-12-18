#+build darwin
package space_editor

// Focus, pointer capture, keyboard/IME input, wheel, background gestures,
// two-touch pinch and camera flight. Every route goes through the
// foremost displayed plane (space.pick) or the captured owner; the panel
// itself owns selection, composition and undo.

import "core:math"
import "core:unicode/utf8"
import space "../space"
import re "../rich_editor"
import window "../../vendor/gekko/window"

stop_flight :: proc(st: ^Storage) {
	st.flight.active = false
}

set_focus_panel :: proc(host: ^Host, st: ^Storage, idx: int) -> Status {
	if st.focus_rev == max(u64) {
		return .Exhausted
	}
	b := &st.bindings[idx]
	plane, gst := space.get(&st.scene, b.handle)
	if gst != .Ok {
		return map_space(gst)
	}
	if !plane.visible {
		return .Hidden
	}
	pw, ph := panel_size(b.body, plane)
	r := re.configure(&b.panel, panel_viewport(pw, ph, true), plain_style(st.style))
	if r.err != .None {
		return map_panel(host, r.err)
	}
	if sst := space.focus(&st.scene, b.handle); sst != .Ok {
		return map_space(sst)
	}
	st.focus_rev += 1
	b.focus_rev = st.focus_rev
	return .Ok
}

focus_idx :: proc(host: ^Host, st: ^Storage, idx: int) -> Status {
	b := &st.bindings[idx]
	inter := space.interaction_of(&st.scene)
	if inter.focus == b.handle && b.panel.focused {
		return .Ok
	}
	// Reject focus-revision exhaustion before releasing the old
	// panel: set_focus_panel checks st.focus_rev == max(u64), and
	// releasing first would leave the old panel blurred with no
	// new focus taken and no revision bump to retire frame tokens.
	if st.focus_rev == max(u64) {
		return .Exhausted
	}
	if !gen_ok(&b.panel) {
		return .Exhausted
	}
	// Release the previously focused panel first (capture, preview, focus).
	// Preflight its generation headroom too: releasing it dispatches
	// and reconfigures it, so starting without headroom would mutate
	// the new panel's predecessors and then fail part-way.
	released_old := false
	if inter.focus != 0 && inter.focus != b.handle {
		old := find_binding(st, u64(inter.focus))
		if old >= 0 {
			if !gen_ok(&st.bindings[old].panel) {
				return .Exhausted
			}
			released_old = true
			if sts := release_binding(host, st, old); sts != .Ok {
				bump_rev(st)
				return sts
			}
		}
	}
	if inter.owner != 0 && inter.owner != b.handle {
		space.cancel(&st.scene)
	}
	sf := set_focus_panel(host, st, idx)
	if sf != .Ok && released_old {
		// The old panel already lost focus/capture/preview: that is
		// an effective change, so pre-change frame tokens retire.
		bump_rev(st)
	}
	return sf
}

focus :: proc(host: ^Host, key: Key) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return .Exhausted
	}
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return lst
	}
	b := &st.bindings[idx]
	plane, gst := space.get(&st.scene, b.handle)
	if gst != .Ok {
		return map_space(gst)
	}
	if !plane.visible {
		return .Hidden
	}
	if sts := focus_idx(host, st, idx); sts != .Ok {
		return sts
	}
	bump_rev(st)
	return .Ok
}

blur :: proc(host: ^Host) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	inter := space.interaction_of(&st.scene)
	if inter.focus == 0 && inter.owner == 0 {
		return .Ok
	}
	if !rev_ok(st) {
		return .Exhausted
	}
	first: Status = .Ok
	if inter.focus != 0 {
		idx := find_binding(st, u64(inter.focus))
		if idx >= 0 {
			// Multi-step release ahead: preflight generation
			// headroom so exhaustion leaves focus untouched.
			if !gen_ok(&st.bindings[idx].panel) {
				return .Exhausted
			}
			first = release_binding(host, st, idx)
		}
	}
	space.blur(&st.scene)
	space.cancel(&st.scene)
	bump_rev(st)
	return first
}

// cancel releases capture only: focus and composition are preserved.
cancel :: proc(host: ^Host) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	inter := space.interaction_of(&st.scene)
	if inter.owner != 0 {
		if !rev_ok(st) {
			return .Exhausted
		}
		idx := find_binding(st, u64(inter.owner))
		if idx >= 0 {
			r := re.dispatch(&st.bindings[idx].panel, re.Event{kind = .Up})
			if r.err != .None {
				space.cancel(&st.scene)
				bump_rev(st)
				return map_panel(host, r.err)
			}
		}
		space.cancel(&st.scene)
		bump_rev(st)
	}
	// A background gesture owned by an active touch is the touch
	// layer's to end, never a mouse cancel's to clear from under it.
	if st.touch.count == 0 {
		st.bg.active = false
	}
	return .Ok
}

invalidate :: proc(host: ^Host, key: Key) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return .Exhausted
	}
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return lst
	}
	b := &st.bindings[idx]
	first: Status = .Ok
	if b.panel.focused || b.panel.dragging || space.interaction_of(&st.scene).owner == b.handle {
		if !gen_ok(&b.panel) {
			return .Exhausted
		}
		first = release_binding(host, st, idx)
	}
	r := re.dispatch(&b.panel, re.Event{kind = .Invalidate})
	if r.err != .None && first == .Ok {
		first = map_panel(host, r.err)
	}
	bump_rev(st)
	return first
}

// down_internal routes a primary down. for_touch skips the background
// gesture check because the touch layer owns that state.
down_internal :: proc(host: ^Host, st: ^Storage, client: space.Vec2, pointer: u64, for_touch: bool) -> Status {
	if !rev_ok(st) {
		return .Exhausted
	}
	if pointer == 0 {
		return .Invalid
	}
	if !bounded(client.x) || !bounded(client.y) {
		return .Invalid
	}
	if space.pointer_of(&st.scene) != 0 {
		return .Busy
	}
	if !for_touch && (st.bg.active || st.touch.count > 0) {
		return .Busy
	}
	pick, pst := space.pick(&st.scene, &st.scratch, client)
	if pst != .Ok {
		return map_space(pst)
	}
	idx := find_binding(st, u64(pick.handle))
	if idx < 0 {
		return .Stale
	}
	b := &st.bindings[idx]
	plane, gst := space.get(&st.scene, b.handle)
	if gst != .Ok {
		return map_space(gst)
	}
	if !in_body(b.body, plane, pick.local) {
		return .Miss
	}
	if !gen_ok(&b.panel) {
		return .Exhausted
	}
	point := panel_from_local(b.body, pick.local)
	if !panel_point_ok(point) {
		return .Miss
	}
	inter := space.interaction_of(&st.scene)
	same := inter.focus == b.handle && b.panel.focused
	// Any focus transfer or preview cancellation from here on is an
	// effective change even if the Down dispatch itself then fails:
	// partial failures bump the revision so no frame token issued
	// before the attempt stays valid against the new state.
	mutated := false
	if !same {
		if sts := focus_idx(host, st, idx); sts != .Ok {
			return sts
		}
		mutated = true
	} else if b.panel.comp.active {
		r := re.dispatch(&b.panel, re.Event{kind = .Cancel})
		mutated = true
		if r.err != .None {
			bump_rev(st)
			return map_panel(host, r.err)
		}
	}
	r := re.dispatch(&b.panel, re.Event{kind = .Down, x = point.x, y = point.y})
	bumped := r.handled || r.changed || r.selection_changed || r.input_changed
	if r.err != .None {
		if re.state(&b.panel).dragging {
			re.dispatch(&b.panel, re.Event{kind = .Up})
			space.cancel(&st.scene)
		}
		if bumped || mutated {
			bump_rev(st)
		}
		return map_panel(host, r.err)
	}
	if re.state(&b.panel).dragging {
		if sst := space.down(&st.scene, b.handle, pointer); sst != .Ok {
			re.dispatch(&b.panel, re.Event{kind = .Up})
			bump_rev(st)
			return map_space(sst)
		}
	}
	bump_rev(st)
	return .Ok
}

down :: proc(host: ^Host, client: space.Vec2, pointer: u64) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	return down_internal(host, host.st, client, pointer, false)
}

drag :: proc(host: ^Host, client: space.Vec2, pointer: u64) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if pointer == 0 {
		return .Invalid
	}
	inter := space.interaction_of(&st.scene)
	if inter.owner == 0 || inter.pointer != pointer {
		return .Wrong_Pointer
	}
	idx := find_binding(st, u64(inter.owner))
	if idx < 0 {
		space.cancel(&st.scene)
		return .Stale
	}
	if !rev_ok(st) {
		return .Exhausted
	}
	b := &st.bindings[idx]
	if !bounded(client.x) || !bounded(client.y) {
		return .Invalid
	}
	local, sst := space.to_local(&st.scene, b.handle, client)
	if sst != .Ok {
		_ = invalidate_idx(host, st, idx)
		return map_space(sst)
	}
	point := panel_from_local(b.body, local)
	if !panel_point_ok(point) {
		// Outside the f32 narrowing domain: same reconciliation as
		// a failed captured inverse, never a narrowed dispatch.
		_ = invalidate_idx(host, st, idx)
		return .Invalid
	}
	r2 := re.dispatch(&b.panel, re.Event{kind = .Drag, x = point.x, y = point.y})
	if r2.err != .None {
		if !re.state(&b.panel).dragging {
			space.cancel(&st.scene)
		}
		if r2.handled || r2.changed || r2.selection_changed || r2.input_changed || r2.redraw {
			bump_rev(st)
		}
		return map_panel(host, r2.err)
	}
	bump_rev(st)
	return .Ok
}

up :: proc(host: ^Host, pointer: u64) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if pointer == 0 {
		return .Invalid
	}
	inter := space.interaction_of(&st.scene)
	if inter.owner == 0 || inter.pointer != pointer {
		return .Wrong_Pointer
	}
	if !rev_ok(st) {
		return .Exhausted
	}
	idx := find_binding(st, u64(inter.owner))
	first: Status = .Ok
	if idx >= 0 {
		r := re.dispatch(&st.bindings[idx].panel, re.Event{kind = .Up})
		if r.err != .None {
			first = map_panel(host, r.err)
		}
	}
	space.up(&st.scene, pointer)
	bump_rev(st)
	return first
}

invalidate_idx :: proc(host: ^Host, st: ^Storage, idx: int) -> Status {
	b := &st.bindings[idx]
	first: Status = .Ok
	if b.panel.focused || b.panel.dragging || space.interaction_of(&st.scene).owner == b.handle {
		first = release_binding(host, st, idx)
	}
	r := re.dispatch(&b.panel, re.Event{kind = .Invalidate})
	if r.err != .None && first == .Ok {
		first = map_panel(host, r.err)
	}
	// Capture was cancelled and the editor invalidated: that is an
	// effective change, so previously issued frame tokens retire.
	bump_rev(st)
	return first
}

input_allowed_kind :: proc(k: re.Kind) -> bool {
	#partial switch k {
	case .Insert, .Select, .Key, .Mark, .Commit, .Cancel, .Unmark:
		return true
	}
	return false
}

// input delegates one validated event to the focused panel. Precedence is
// Stale, Hidden, Unfocused, then Read_Only for text transactions. Pointer
// and scroll kinds are forged-event shapes this entry point rejects: they
// belong to down/drag/up/wheel.
input :: proc(host: ^Host, key: Key, event: re.Event) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	return input_inner(host, host.st, key, event, true, 0)
}

// input_tagged additionally drops queued input whose focus revision is no
// longer current, so a late delivery after a focus change cannot land.
input_tagged :: proc(host: ^Host, key: Key, tag: u64, event: re.Event) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	return input_inner(host, host.st, key, event, false, tag)
}

input_inner :: proc(host: ^Host, st: ^Storage, key: Key, event: re.Event, untagged: bool, tag: u64) -> Status {
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return lst
	}
	b := &st.bindings[idx]
	if !input_allowed_kind(event.kind) {
		return .Invalid
	}
	if !utf8.valid_string(event.text) || !utf8.valid_string(event.key) {
		return .Invalid
	}
	if event.target.present && event.target.value.from > event.target.value.to {
		return .Invalid
	}
	if event.relative.present && event.relative.value.from > event.relative.value.to {
		return .Invalid
	}
	plane, gst := space.get(&st.scene, b.handle)
	if gst != .Ok {
		return map_space(gst)
	}
	if !plane.visible {
		return .Hidden
	}
	if !untagged && tag != st.focus_rev {
		return .Unfocused
	}
	inter := space.interaction_of(&st.scene)
	if inter.focus != b.handle || !b.panel.focused {
		return .Unfocused
	}
	if b.read_only {
		#partial switch event.kind {
		case .Select, .Cancel:
		case:
			return .Read_Only
		}
	}
	if !gen_ok(&b.panel) {
		return .Exhausted
	}
	if !rev_ok(st) {
		return .Exhausted
	}
	r := re.dispatch(&b.panel, event)
	if r.err != .None {
		if r.changed || r.selection_changed || r.input_changed || r.redraw {
			bump_rev(st)
		}
		return map_panel(host, r.err)
	}
	if r.changed || r.selection_changed || r.input_changed || r.redraw || r.handled {
		bump_rev(st)
	}
	return .Ok
}

// undo/redo are panel-history conveniences spelled as the design's
// command-Z keys through the public input path.
panel_history :: proc(host: ^Host, key: Key, redo: bool) -> Status {
	mods := window.Modifiers{.Command}
	if redo {
		mods = {.Command, .Shift}
	}
	return input(host, key, re.Event{kind = .Key, key = "z", mods = mods})
}

wheel :: proc(host: ^Host, client: space.Vec2, dy: f64, precise: bool, modified: window.Modifiers) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return .Exhausted
	}
	if !bounded(client.x) || !bounded(client.y) || !finite(dy) {
		return .Invalid
	}
	plain := .Control not_in modified && .Command not_in modified
	if plain {
		inter := space.interaction_of(&st.scene)
		if inter.focus != 0 {
			idx := find_binding(st, u64(inter.focus))
			if idx >= 0 {
				b := &st.bindings[idx]
				pick, pst := space.pick(&st.scene, &st.scratch, client)
				if pst == .Ok && pick.handle == b.handle {
					plane, gst := space.get(&st.scene, b.handle)
					if gst == .Ok && in_body(b.body, plane, pick.local) {
						point := panel_from_local(b.body, pick.local)
						if !gen_ok(&b.panel) {
							return .Exhausted
						}
						r := re.dispatch(&b.panel, re.Event{kind = .Scroll, x = point.x, y = point.y, dy = dy, precise = precise})
						if r.err != .None {
							return map_panel(host, r.err)
						}
						bump_rev(st)
						return .Ok
					}
				}
			}
		}
	}
	d: f64 = -dy if precise else -dy * 16
	exp_arg := 0.002 * d
	if !finite(exp_arg) || exp_arg < -13 || exp_arg > 13 {
		return .Invalid
	}
	factor := math.exp(exp_arg)
	if !finite(factor) || factor < 1e-6 || factor > 1e9 {
		return .Invalid
	}
	stop_flight(st)
	if sst := space.zoom(&st.scene, factor); sst != .Ok {
		return map_space(sst)
	}
	bump_rev(st)
	return .Ok
}

set_camera :: proc(host: ^Host, cam: space.Camera) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return .Exhausted
	}
	if sst := space.set_camera(&st.scene, cam); sst != .Ok {
		return map_space(sst)
	}
	stop_flight(st)
	bump_rev(st)
	return .Ok
}

resize :: proc(host: ^Host, vp: space.Viewport) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return .Exhausted
	}
	if sst := space.resize(&st.scene, vp); sst != .Ok {
		return map_space(sst)
	}
	bump_rev(st)
	return .Ok
}

orbit :: proc(host: ^Host, dyaw_deg, dpitch_deg: f64) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return .Exhausted
	}
	if sst := space.orbit(&st.scene, dyaw_deg, dpitch_deg); sst != .Ok {
		return map_space(sst)
	}
	stop_flight(st)
	bump_rev(st)
	return .Ok
}

pan :: proc(host: ^Host, dx, dy: f64) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return .Exhausted
	}
	if sst := space.pan(&st.scene, dx, dy); sst != .Ok {
		return map_space(sst)
	}
	stop_flight(st)
	bump_rev(st)
	return .Ok
}

zoom :: proc(host: ^Host, factor: f64) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return .Exhausted
	}
	if sst := space.zoom(&st.scene, factor); sst != .Ok {
		return map_space(sst)
	}
	stop_flight(st)
	bump_rev(st)
	return .Ok
}

wrap180 :: proc(yaw: f64) -> f64 {
	r := math.mod(yaw, 360)
	if r <= -180 {
		r += 360
	}
	if r > 180 {
		r -= 360
	}
	return r
}

valid_camera :: proc(cam: space.Camera) -> bool {
	if cam.projection != .Perspective && cam.projection != .Orthographic {
		return false
	}
	if !bounded(cam.target.x) || !bounded(cam.target.y) || !bounded(cam.target.z) {
		return false
	}
	if !bounded(cam.yaw_deg) || !bounded(cam.pitch_deg) {
		return false
	}
	if !finite(cam.distance) || cam.distance < 1e-6 || cam.distance > 1e9 {
		return false
	}
	if !finite(cam.fov_deg) || cam.fov_deg < 1 || cam.fov_deg > 170 {
		return false
	}
	if !finite(cam.near) || cam.near < 1e-6 {
		return false
	}
	if !finite(cam.far) || !(cam.far > cam.near) || cam.far > 1e9 {
		return false
	}
	return true
}

normalize_cam :: proc(cam: space.Camera) -> space.Camera {
	out := cam
	out.yaw_deg = wrap180(cam.yaw_deg)
	out.pitch_deg = min(max(cam.pitch_deg, -89), 89)
	return out
}

ease_cubic :: proc(t: f64) -> f64 {
	if t < 0.5 {
		return 4 * t * t * t
	}
	u := 1 - t
	return 1 - 4 * u * u * u
}

flight_camera :: proc(from, to: space.Camera, t: f64) -> space.Camera {
	e := ease_cubic(t)
	out := to
	out.target = space.Vec3{
		from.target.x + (to.target.x - from.target.x) * e,
		from.target.y + (to.target.y - from.target.y) * e,
		from.target.z + (to.target.z - from.target.z) * e,
	}
	dyaw := wrap180(to.yaw_deg - from.yaw_deg)
	out.yaw_deg = from.yaw_deg + dyaw * e
	out.pitch_deg = from.pitch_deg + (to.pitch_deg - from.pitch_deg) * e
	out.near = from.near + (to.near - from.near) * e
	out.far = from.far + (to.far - from.far) * e
	out.fov_deg = from.fov_deg + (to.fov_deg - from.fov_deg) * e
	out.distance = from.distance * math.pow(to.distance / from.distance, e)
	return out
}

// fly_to starts a camera flight; projection switches at once, duration
// zero completes immediately. Direct manipulation stops the flight.
fly_to :: proc(host: ^Host, cam: space.Camera, duration_ms: f64) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return .Exhausted
	}
	if !valid_camera(cam) || !finite(duration_ms) || duration_ms < 0 || duration_ms > 1e9 {
		return .Invalid
	}
	target := normalize_cam(cam)
	from := space.camera_of(&st.scene)
	st.flight = Flight{active = true, from = from, to = target, duration_ms = duration_ms, elapsed_ms = 0}
	if duration_ms == 0 {
		if sst := space.set_camera(&st.scene, target); sst != .Ok {
			st.flight.active = false
			return map_space(sst)
		}
		st.flight.active = false
		bump_rev(st)
		return .Ok
	}
	start := from
	start.projection = target.projection
	if sst := space.set_camera(&st.scene, start); sst != .Ok {
		st.flight.active = false
		return map_space(sst)
	}
	bump_rev(st)
	return .Ok
}

// tick advances the flight to a monotone elapsed time since fly_to.
tick :: proc(host: ^Host, elapsed_ms: f64) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !finite(elapsed_ms) || elapsed_ms < 0 || elapsed_ms > 1e9 {
		return .Invalid
	}
	if !st.flight.active {
		return .Ok
	}
	if !rev_ok(st) {
		return .Exhausted
	}
	if elapsed_ms < st.flight.elapsed_ms {
		return .Invalid
	}
	st.flight.elapsed_ms = elapsed_ms
	t: f64 = 1
	if st.flight.duration_ms > 0 {
		t = min(elapsed_ms / st.flight.duration_ms, 1)
	}
	cam := flight_camera(st.flight.from, st.flight.to, t) if t < 1 else st.flight.to
	if sst := space.set_camera(&st.scene, cam); sst != .Ok {
		st.flight.active = false
		return map_space(sst)
	}
	if t >= 1 {
		st.flight.active = false
	}
	bump_rev(st)
	return .Ok
}

background_begin :: proc(host: ^Host, client: space.Vec2, pointer: u64, kind: Bg_Kind) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if pointer == 0 || !bounded(client.x) || !bounded(client.y) {
		return .Invalid
	}
	if kind != .Orbit && kind != .Pan && kind != .Pan_Anywhere {
		return .Invalid
	}
	if st.bg.active || st.touch.count > 0 || space.pointer_of(&st.scene) != 0 {
		return .Busy
	}
	if !rev_ok(st) {
		return .Exhausted
	}
	if kind != .Pan_Anywhere {
		if _, pst := space.pick(&st.scene, &st.scratch, client); pst == .Ok {
			return .Miss
		} else if pst != .Miss {
			return map_space(pst)
		}
	}
	stop_flight(st)
	st.bg = Bg_Gesture{active = true, kind = kind, pointer = pointer, start = client, last = client}
	bump_rev(st)
	return .Ok
}

background_move :: proc(host: ^Host, client: space.Vec2, pointer: u64) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if pointer == 0 || !bounded(client.x) || !bounded(client.y) {
		return .Invalid
	}
	// No mouse takeover while a touch owns the background gesture:
	// steering or clearing it here would strand the touch count.
	if st.touch.count > 0 {
		return .Busy
	}
	if !st.bg.active {
		return .Wrong_Pointer
	}
	if pointer != st.bg.pointer {
		return .Wrong_Pointer
	}
	if !rev_ok(st) {
		return .Exhausted
	}
	dx := client.x - st.bg.last.x
	dy := client.y - st.bg.last.y
	stop_flight(st)
	first: Status = .Ok
	if st.bg.kind == .Orbit {
		if sst := space.orbit(&st.scene, dx * 0.25, dy * 0.25); sst != .Ok {
			first = map_space(sst)
		}
	} else {
		if sst := space.pan(&st.scene, dx, dy); sst != .Ok {
			first = map_space(sst)
		}
	}
	if first == .Ok {
		st.bg.last = client
		bump_rev(st)
	}
	return first
}

background_end :: proc(host: ^Host, client: space.Vec2, pointer: u64) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if pointer == 0 || !bounded(client.x) || !bounded(client.y) {
		return .Invalid
	}
	// As in background_move: a touch-owned gesture ends only through
	// the touch layer.
	if st.touch.count > 0 {
		return .Busy
	}
	if !st.bg.active {
		return .Wrong_Pointer
	}
	if pointer != st.bg.pointer {
		return .Wrong_Pointer
	}
	is_tap := true
	dx := client.x - st.bg.start.x
	dy := client.y - st.bg.start.y
	if dx * dx + dy * dy > 64 {
		is_tap = false
	}
	was_orbit := st.bg.kind == .Orbit
	if is_tap && was_orbit && space.interaction_of(&st.scene).focus != 0 && !rev_ok(st) {
		return .Exhausted
	}
	st.bg = {}
	if is_tap && was_orbit {
		inter := space.interaction_of(&st.scene)
		if inter.focus != 0 {
			idx := find_binding(st, u64(inter.focus))
			if idx >= 0 {
				_ = release_binding(host, st, idx)
			} else {
				space.blur(&st.scene)
			}
			bump_rev(st)
		}
	}
	return .Ok
}

touch_sep :: proc(a, b: space.Vec2) -> f64 {
	dx := a.x - b.x
	dy := a.y - b.y
	return math.sqrt(dx * dx + dy * dy)
}

touch_mid :: proc(a, b: space.Vec2) -> space.Vec2 {
	return space.Vec2{(a.x + b.x) / 2, (a.y + b.y) / 2}
}

touch_begin :: proc(host: ^Host, id: u64, client: space.Vec2) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if id == 0 || !bounded(client.x) || !bounded(client.y) {
		return .Invalid
	}
	t := &st.touch
	if t.count > 0 && (t.ids[0] == id || (t.count > 1 && t.ids[1] == id) || t.survivor == id) {
		return .Invalid
	}
	if t.count >= 2 || t.survivor != 0 {
		return .Ok // further touches are ignored, never promoted
	}
	// The first background touch owns this orbit. Only an unrelated
	// pointer gesture should keep the second touch out of the pinch.
	if st.bg.active && (t.count != 1 || t.mode_editor || st.bg.pointer != t.ids[0]) {
		return .Busy
	}
	if t.count == 1 {
		if !rev_ok(st) {
			return .Exhausted
		}
		// Second touch anywhere cancels editor capture before pinch and
		// ends any orbit/pan; both touches are consumed by the pinch.
		inter := space.interaction_of(&st.scene)
		if inter.owner != 0 {
			oidx := find_binding(st, u64(inter.owner))
			if oidx >= 0 {
				re.dispatch(&st.bindings[oidx].panel, re.Event{kind = .Up})
			}
			space.cancel(&st.scene)
		}
		stop_flight(st)
		st.bg = {}
		t.ids[1] = id
		t.pos[1] = client
		t.count = 2
		t.pinch = true
		t.mode_editor = false
		t.sep = touch_sep(t.pos[0], t.pos[1])
		t.mid = touch_mid(t.pos[0], t.pos[1])
		bump_rev(st)
		return .Ok
	}
	// First touch follows editor routing, then a background orbit.
	if space.pointer_of(&st.scene) != 0 {
		return .Busy
	}
	if dsts := down_internal(host, st, client, id, true); dsts == .Ok {
		t.ids[0] = id
		t.pos[0] = client
		t.count = 1
		t.mode_editor = true
		return .Ok
	} else if dsts != .Miss {
		return dsts
	}
	if !rev_ok(st) {
		return .Exhausted
	}
	stop_flight(st)
	t.ids[0] = id
	t.pos[0] = client
	t.count = 1
	t.mode_editor = false
	st.bg = Bg_Gesture{active = true, kind = .Orbit, pointer = id, start = client, last = client}
	return .Ok
}

touch_move :: proc(host: ^Host, id: u64, client: space.Vec2) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if id == 0 || !bounded(client.x) || !bounded(client.y) {
		return .Invalid
	}
	t := &st.touch
	if t.survivor != 0 {
		if id == t.survivor {
			return .Ok // survivor consumed until lift: no tap or selection
		}
		return .Ok
	}
	if t.count == 0 {
		return .Wrong_Pointer
	}
	slot := -1
	for i in 0 ..< t.count {
		if t.ids[i] == id {
			slot = i
		}
	}
	if slot < 0 {
		return .Ok // third-finger moves ignored
	}
	if t.pinch && t.count == 2 {
		if !rev_ok(st) {
			return .Exhausted
		}
		old_sep := t.sep
		old_mid := t.mid
		// Stage the new position in locals: t.pos only advances
		// once zoom and pan have both succeeded, so a failure
		// leaves pos, sep and mid mutually consistent.
		staged := t.pos
		staged[slot] = client
		new_sep := touch_sep(staged[0], staged[1])
		new_mid := touch_mid(staged[0], staged[1])
		saved_cam := space.camera_of(&st.scene)
		stop_flight(st)
		a := max(old_sep, 1)
		b := max(new_sep, 1)
		if zst := space.zoom(&st.scene, a / b); zst != .Ok {
			space.set_camera(&st.scene, saved_cam)
			return map_space(zst)
		}
		if pst := space.pan(&st.scene, new_mid.x - old_mid.x, new_mid.y - old_mid.y); pst != .Ok {
			space.set_camera(&st.scene, saved_cam)
			return map_space(pst)
		}
		t.pos = staged
		t.sep = new_sep
		t.mid = new_mid
		bump_rev(st)
		return .Ok
	}
	if t.mode_editor {
		t.pos[slot] = client
		return drag_inner_touch(host, st, client, id)
	}
	if st.bg.active && st.bg.pointer == id {
		if !rev_ok(st) {
			return .Exhausted
		}
		dx := client.x - st.bg.last.x
		dy := client.y - st.bg.last.y
		stop_flight(st)
		if sst := space.orbit(&st.scene, dx * 0.25, dy * 0.25); sst != .Ok {
			return map_space(sst)
		}
		t.pos[slot] = client
		st.bg.last = client
		bump_rev(st)
	} else {
		t.pos[slot] = client
	}
	return .Ok
}

drag_inner_touch :: proc(host: ^Host, st: ^Storage, client: space.Vec2, pointer: u64) -> Status {
	if !rev_ok(st) {
		return .Exhausted
	}
	inter := space.interaction_of(&st.scene)
	if inter.owner == 0 || inter.pointer != pointer {
		return .Wrong_Pointer
	}
	idx := find_binding(st, u64(inter.owner))
	if idx < 0 {
		space.cancel(&st.scene)
		return .Stale
	}
	b := &st.bindings[idx]
	local, sst := space.to_local(&st.scene, b.handle, client)
	if sst != .Ok {
		_ = invalidate_idx(host, st, idx)
		return map_space(sst)
	}
	point := panel_from_local(b.body, local)
	if !panel_point_ok(point) {
		_ = invalidate_idx(host, st, idx)
		return .Invalid
	}
	r := re.dispatch(&b.panel, re.Event{kind = .Drag, x = point.x, y = point.y})
	if r.err != .None {
		if !re.state(&b.panel).dragging {
			space.cancel(&st.scene)
		}
		if r.handled || r.changed || r.selection_changed || r.input_changed || r.redraw {
			bump_rev(st)
		}
		return map_panel(host, r.err)
	}
	bump_rev(st)
	return .Ok
}

touch_end :: proc(host: ^Host, id: u64, client: space.Vec2) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if id == 0 || !bounded(client.x) || !bounded(client.y) {
		return .Invalid
	}
	t := &st.touch
	if t.survivor != 0 {
		if id == t.survivor {
			st.touch = {}
			st.bg = {}
		}
		return .Ok
	}
	if t.count == 0 {
		return .Wrong_Pointer
	}
	slot := -1
	for i in 0 ..< t.count {
		if t.ids[i] == id {
			slot = i
		}
	}
	if slot < 0 {
		return .Ok // ignored third finger lift
	}
	if t.pinch && t.count == 2 {
		other := 1 - slot
		t.survivor = t.ids[other]
		t.count = 1
		t.ids[0] = t.survivor
		t.pos[0] = t.pos[other]
		t.ids[1] = 0
		t.pinch = false
		t.mode_editor = false
		st.bg = {}
		return .Ok
	}
	was_editor := t.mode_editor
	// A single-finger background touch is an orbit gesture; ending
	// it within 8 points of its start is a tap and blurs, exactly
	// like background_end. Decide before the touch state is zeroed.
	bg_tap := false
	bg_start := st.bg.start
	if !was_editor && st.bg.active && st.bg.pointer == id {
		tdx := client.x - bg_start.x
		tdy := client.y - bg_start.y
		bg_tap = tdx * tdx + tdy * tdy <= 64
	}
	// Preflight the revision budget before zeroing the touch or
	// background state: the editor-lift and tap-blur paths below
	// bump the revision, and discovering exhaustion only after
	// clearing would strand the caller with the gesture gone but
	// capture/focus still live.
	needs_rev := false
	if was_editor {
		if space.interaction_of(&st.scene).pointer == id {
			needs_rev = true
		}
	} else if bg_tap && space.interaction_of(&st.scene).focus != 0 {
		needs_rev = true
	}
	if needs_rev && !rev_ok(st) {
		return .Exhausted
	}
	st.touch = {}
	if was_editor {
		inter := space.interaction_of(&st.scene)
		if inter.pointer == id {
			if !rev_ok(st) {
				return .Exhausted
			}
			idx := find_binding(st, u64(inter.owner))
			if idx >= 0 {
				re.dispatch(&st.bindings[idx].panel, re.Event{kind = .Up})
			}
			space.up(&st.scene, id)
			bump_rev(st)
		}
	} else if st.bg.active && st.bg.pointer == id {
		st.bg = {}
		if bg_tap {
			inter := space.interaction_of(&st.scene)
			if inter.focus != 0 {
				if !rev_ok(st) {
					return .Exhausted
				}
				idx := find_binding(st, u64(inter.focus))
				if idx >= 0 {
					_ = release_binding(host, st, idx)
				} else {
					space.blur(&st.scene)
				}
				bump_rev(st)
			}
		}
	}
	return .Ok
}
