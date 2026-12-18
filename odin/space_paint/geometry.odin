#+build darwin
package space_paint

// Checked raster arithmetic, body-crop projection, connector
// premultiplication and the synchronous encode join. Pure helpers are
// exported for differential tests; encode drives the live host.

import "core:math"
import space "../space"
import se "../space_editor"
import re "../rich_editor"
import gpu "../../vendor/gekko/gpu"
import proj "../../vendor/gekko/projected"
import dec "decisions"

raster_bytes :: proc(w, h: int) -> u64 {
	return dec.raster_bytes(w, h)
}

is_subnormal32 :: proc "contextless" (v: f32) -> bool {
	bits := transmute(u32)v
	exp := (bits >> 23) & 0xff
	return exp == 0 && (bits & 0x7fffff) != 0
}

// flush_f32 maps zero and every subnormal to positive zero.
flush_f32 :: proc "contextless" (v: f32) -> f32 {
	if v == 0 || is_subnormal32(v) {
		return 0
	}
	return v
}

finite32 :: proc "contextless" (v: f32) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

// premultiply_rgba converts straight color to premultiplied form in
// f64, narrows to f32 and flushes subnormal or zero to positive zero.
premultiply_rgba :: proc(rgba: [4]f64) -> ([4]f32, bool) {
	for c in rgba {
		if !finite(c) || c < 0 || c > 1 {
			return {}, false
		}
	}
	a := rgba[3]
	raw := [4]f64{rgba[0] * a, rgba[1] * a, rgba[2] * a, a}
	out: [4]f32
	for i in 0 ..< 4 {
		out[i] = flush_f32(f32(raw[i]))
		if !finite32(out[i]) {
			return {}, false
		}
	}
	for i in 0 ..< 3 {
		if out[i] < 0 || out[i] > out[3] {
			return {}, false
		}
	}
	return out, true
}

// desired_axis computes ceil(L * units * scale * dpi) left to right.
// Finite over-budget sizes are Capacity; malformed values Invalid.
desired_axis :: proc(logical: f64, units: f64, scale: f64, dpi: f64) -> (int, Status) {
	if !finite(logical) || !finite(units) || !finite(scale) || !finite(dpi) {
		return 0, .Invalid
	}
	if logical <= 0 || units <= 0 || scale <= 0 || dpi <= 0 {
		return 0, .Invalid
	}
	prod := logical * units * scale * dpi
	if !finite(prod) || prod <= 0 {
		return 0, .Invalid
	}
	if prod > 4096 {
		return 0, .Capacity
	}
	px := int(math.ceil(prod))
	if px < 1 {
		return 0, .Invalid
	}
	if px > 4096 {
		return 0, .Capacity
	}
	if f64(px) / logical > 64 {
		return 0, .Capacity
	}
	return px, .Ok
}

clip_intersect :: proc(box: gpu.Pixel_Box, pixels: [2]int) -> (gpu.Pixel_Box, bool) {
	left := max(i64(box.left), 0)
	top := max(i64(box.top), 0)
	right := min(i64(box.right), i64(pixels.x))
	bottom := min(i64(box.bottom), i64(pixels.y))
	if right <= left || bottom <= top {
		return {}, false
	}
	return gpu.Pixel_Box{left = int(left), top = int(top), right = int(right), bottom = int(bottom)}, true
}

clip_shape_ok :: proc(box: gpu.Pixel_Box) -> bool {
	lo := i64(min(i32))
	hi := i64(max(i32))
	for e in ([4]int{box.left, box.top, box.right, box.bottom}) {
		if i64(e) < lo || i64(e) > hi {
			return false
		}
	}
	return box.right >= box.left && box.bottom >= box.top
}

divide_ok_f32 :: proc(v: f64) -> (f32, bool) {
	if !finite(v) {
		return 0, false
	}
	f := f32(v)
	if !finite32(f) {
		return 0, false
	}
	if v != 0 && f == 0 {
		return 0, false
	}
	if is_subnormal32(f) {
		return 0, false
	}
	if f == 0 {
		return 0, true
	}
	return f, true
}

// divide_prim normalizes one primitive by its common max w, enforcing
// the 1/256 ratio floor and the narrowed component bounds.
divide_prim :: proc(h: [4][4]f64) -> ([4][4]f32, bool) {
	maxw := h[0][3]
	minw := h[0][3]
	for v in h {
		for c in v {
			if !finite(c) {
				return {}, false
			}
		}
		maxw = max(maxw, v[3])
		minw = min(minw, v[3])
	}
	if !finite(maxw) || maxw <= 0 {
		return {}, false
	}
	if minw / maxw < 1.0 / 256.0 {
		return {}, false
	}
	out: [4][4]f32
	for i in 0 ..< 4 {
		for j in 0 ..< 4 {
			n := h[i][j] / maxw
			if !finite(n) {
				return {}, false
			}
			if j < 3 && abs(n) > 65536 {
				return {}, false
			}
			if j == 3 && (n < 1.0 / 256.0 || n > 256) {
				return {}, false
			}
			f, ok := divide_ok_f32(n)
			if !ok {
				return {}, false
			}
			if j < 3 && abs(f64(f)) > 65536 {
				return {}, false
			}
			out[i][j] = f
		}
	}
	return out, true
}

divide_endpoint :: proc(h: [2][4]f64) -> ([2][4]f32, bool) {
	quad: [4][4]f64
	quad[0] = h[0]
	quad[1] = h[1]
	quad[2] = h[1]
	quad[3] = h[0]
	d, ok := divide_prim(quad)
	if !ok {
		return {}, false
	}
	return [2][4]f32{d[0], d[1]}, true
}

pos2 :: proc(v: [4]f32) -> (f64, f64) {
	return f64(v[0]) / f64(v[3]), f64(v[1]) / f64(v[3])
}

// vertices_coincide reports identical narrowed 2D positions.
vertices_coincide :: proc(a: [4]f32, b: [4]f32) -> bool {
	ax, ay := pos2(a)
	bx, by := pos2(b)
	return ax == bx && ay == by
}

segment_sliver_skip :: proc(a: [4]f32, b: [4]f32) -> bool {
	return vertices_coincide(a, b)
}

// triangle_ok requires nonzero absolute 2D area; either winding passes.
triangle_ok :: proc(a: [4]f32, b: [4]f32, c: [4]f32) -> bool {
	ax, ay := pos2(a)
	bx, by := pos2(b)
	cx, cy := pos2(c)
	area2 := (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
	return finite(area2) && area2 != 0
}

hom_clip :: proc(cam: space.Camera, vp: space.Viewport, client: space.Vec2, depth: f64) -> ([4]f64, bool) {
	if !finite(client.x) || !finite(client.y) || !finite(depth) {
		return {}, false
	}
	if !finite(vp.width) || !finite(vp.height) || vp.width <= 0 || vp.height <= 0 {
		return {}, false
	}
	x := client.x - vp.origin.x
	y := client.y - vp.origin.y
	nx := 2 * x / vp.width - 1
	ny := 1 - 2 * y / vp.height
	if !finite(nx) || !finite(ny) {
		return {}, false
	}
	span := cam.far - cam.near
	if !finite(span) || span <= 0 {
		return {}, false
	}
	if cam.projection == .Orthographic {
		z := (depth - cam.near) / span
		v := [4]f64{nx, ny, z, 1}
		for c in v {
			if !finite(c) {
				return {}, false
			}
		}
		return v, true
	}
	if cam.projection == .Perspective {
		v := [4]f64{nx * depth, ny * depth, cam.far * (depth - cam.near) / span, depth}
		for c in v {
			if !finite(c) {
				return {}, false
			}
		}
		return v, true
	}
	return {}, false
}

lerp4 :: proc(a: [4]f64, b: [4]f64, t: f64) -> ([4]f64, bool) {
	out: [4]f64
	for i in 0 ..< 4 {
		out[i] = a[i] + (b[i] - a[i]) * t
		if !finite(out[i]) {
			return {}, false
		}
	}
	return out, true
}

// plane_body_corners interpolates homogeneous corner vectors to the
// body rectangle fractions, then vertically. Exported for controls.
plane_body_corners :: proc(cam: space.Camera, vp: space.Viewport, plane: space.Plane, body: se.Body, clients: [4]space.Vec2, depths: [4]f64) -> ([4][4]f64, bool) {
	if !finite(plane.width) || !finite(plane.height) || plane.width <= 0 || plane.height <= 0 {
		return {}, false
	}
	if !finite(body.left) || !finite(body.top) || !finite(body.right) || !finite(body.bottom) {
		return {}, false
	}
	u0 := body.left / plane.width
	u1 := 1 - body.right / plane.width
	v0 := body.top / plane.height
	v1 := 1 - body.bottom / plane.height
	for f in ([4]f64{u0, u1, v0, v1}) {
		if !finite(f) || f < 0 || f > 1 {
			return {}, false
		}
	}
	if !(u0 < u1) || !(v0 < v1) {
		return {}, false
	}
	hc: [4][4]f64
	for i in 0 ..< 4 {
		v, ok := hom_clip(cam, vp, clients[i], depths[i])
		if !ok {
			return {}, false
		}
		hc[i] = v
	}
	top_l, ok1 := lerp4(hc[0], hc[1], u0)
	top_r, ok2 := lerp4(hc[0], hc[1], u1)
	bot_l, ok3 := lerp4(hc[3], hc[2], u0)
	bot_r, ok4 := lerp4(hc[3], hc[2], u1)
	if !ok1 || !ok2 || !ok3 || !ok4 {
		return {}, false
	}
	tl, a1 := lerp4(top_l, bot_l, v0)
	tr, a2 := lerp4(top_r, bot_r, v0)
	br, a3 := lerp4(top_r, bot_r, v1)
	bl, a4 := lerp4(top_l, bot_l, v1)
	if !a1 || !a2 || !a3 || !a4 {
		return {}, false
	}
	return [4][4]f64{tl, tr, br, bl}, true
}

// bindings_of is the only adapter that reads host binding storage.
bindings_of :: proc(host: ^se.Host) -> []se.Binding {
	if host == nil || host.st == nil {
		return nil
	}
	return host.st.bindings
}

panel_quiet :: proc(p: ^re.Panel) -> bool {
	return p.busy == 0 && p.adapters == 0 && !p.media_attached
}

find_serial :: proc(bindings: []se.Binding, serial: u64) -> (int, int) {
	idx := -1
	count := 0
	for b, i in bindings {
		if b.occupied && b.serial == serial {
			idx = i
			count += 1
		}
	}
	return idx, count
}

discard_encode :: proc(st: ^Storage, t: Ticket, res: Result) -> Result {
	_ = dec.apply(&st.dec, dec.Event{op = 1, idx = t.slot, token = t.gen, obs = 0})
	note_fail(st)
	r := res
	r.discard_required = true
	return r
}

map_panel_error :: proc(e: re.Error, key: se.Key = {}, index := 0, has_index := false) -> Result {
	r := Result{domain = .Panel, panel_error = e, key = key, index = index, has_index = has_index}
	#partial switch e {
	case .Allocation:
		r.status = .Allocation
	case .Overflow:
		r.status = .Capacity
	case .Busy:
		r.status = .Busy
	case .Closed:
		r.status = .Closed
	case .GPU:
		r.status = .GPU_Error
	case .Stale:
		r.status = .Stale
	case .Invalid:
		r.status = .Invalid
	case:
		r.status = .Panel_Error
	}
	return r
}

host_fail :: proc(host: ^se.Host, s: se.Status, key: se.Key, index: int) -> Result {
	r := Result{status = .Host_Error, domain = .Host, original = u64(s), key = key, index = index, has_index = true}
	if s == .Panel_Error {
		pe, _ := se.panel_error(host)
		r.panel_error = pe
	}
	return r
}

bounded9 :: proc(v: f64) -> bool {
	return finite(v) && abs(v) <= 1e9
}

camera_ok :: proc(cam: space.Camera) -> bool {
	if cam.projection != .Perspective && cam.projection != .Orthographic {
		return false
	}
	if !bounded9(cam.target.x) || !bounded9(cam.target.y) || !bounded9(cam.target.z) {
		return false
	}
	if !bounded9(cam.yaw_deg) || !bounded9(cam.pitch_deg) {
		return false
	}
	if !finite(cam.distance) || cam.distance < 1e-6 || cam.distance > 1e9 {
		return false
	}
	if !finite(cam.fov_deg) || cam.fov_deg < 1 || cam.fov_deg > 170 {
		return false
	}
	return finite(cam.near) && cam.near >= 1e-6 && finite(cam.far) && cam.far > cam.near && cam.far <= 1e9
}

viewport_ok :: proc(vp: space.Viewport) -> bool {
	return bounded9(vp.origin.x) && bounded9(vp.origin.y) &&
		finite(vp.width) && vp.width >= 1e-6 && vp.width <= 1e9 &&
		finite(vp.height) && vp.height >= 1e-6 && vp.height <= 1e9
}

// encode consumes one fresh host frame synchronously on a reserved
// slot. Any admitted failure moves the slot to discard-only; the
// command must never be committed after such a failure.
encode :: proc(c: ^Composer, t: Ticket, frame: proj.Frame, dpi: f64, clip: gpu.Pixel_Box, moving: bool) -> (Report, Result) {
	st, res := begin_op(c)
	if res.status != .Ok {
		return {}, res
	}
	defer end_op(c)
	if tres := check_ticket(c, st, t); tres.status != .Ok {
		note_fail(st)
		return {}, tres
	}
	if st.dec.slots[t.slot].phase != 1 {
		note_fail(st)
		return {}, fail_result(.Busy)
	}
	if st.sealed {
		note_fail(st)
		return {}, fail_result(.Busy)
	}
	b := &st.banks[t.slot]
	acquired_extent := b.extent
	if b.quarantine {
		return {}, discard_encode(st, t, fail_result(.Busy))
	}
	b.cmd = frame.command
	b.target = frame.target
	if frame.command == nil || frame.target == nil {
		return {}, discard_encode(st, t, fail_result(.Invalid))
	}
	if frame.renderer != st.renderer {
		return {}, discard_encode(st, t, fail_result(.Device))
	}
	if !gpu.owns_command(st.renderer, frame.command) || !gpu.owns_texture(st.renderer, frame.target) {
		return {}, discard_encode(st, t, fail_result(.Device))
	}
	if frame.pixels != acquired_extent {
		return {}, discard_encode(st, t, fail_result(.Invalid))
	}
	b.extent = frame.pixels
	for oi in 0 ..< 2 {
		if oi == t.slot {
			continue
		}
		if st.dec.slots[oi].phase != 0 && st.banks[oi].cmd == frame.command {
			return {}, discard_encode(st, t, fail_result(.Busy))
		}
	}
	switch gpu.check_overlay(st.renderer, frame.command, frame.target, frame.pixels) {
	case .None:
	case .Already_Submitted:
		return {}, discard_encode(st, t, fail_result(.Busy))
	case .Unavailable:
		return {}, discard_encode(st, t, fail_result(.Unavailable))
	case .Invalid_Target:
		return {}, discard_encode(st, t, fail_result(.Invalid))
	}
	if !finite(dpi) || dpi < 0.25 || dpi > 8 {
		return {}, discard_encode(st, t, fail_result(.Invalid))
	}
	host := st.host
	fr, hst := se.frame(host, st.records, st.handles, st.spans, st.work)
	if hst != .Ok {
		r := host_fail(host, hst, {}, -1)
		if hst == .Panel_Error {
			r.status = .Panel_Error
		} else if hst == .Out_Of_Memory {
			r.status = .Allocation
		} else if hst == .Full {
			r.status = .Capacity
		} else if hst == .Exhausted {
			r.status = .Exhausted
		} else {
			r.status = .Host_Error
		}
		return {}, discard_encode(st, t, r)
	}
	token := fr.token
	ct, cst := se.current_token(host)
	if cst != .Ok || ct != token {
		return {}, discard_encode(st, t, host_fail(host, .Stale_Frame, {}, -1))
	}
	caps2, cpst := se.capacities_of(host)
	if cpst != .Ok || caps2 != st.capacities {
		return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, -1))
	}
	if host.busy != 0 {
		return {}, discard_encode(st, t, fail_result(.Busy))
	}
	if gst := se.enter(host); gst != .Ok {
		return {}, discard_encode(st, t, host_fail(host, gst, {}, -1))
	}
	defer se.leave(host)
	return encode_guarded(c, st, t, b, frame, dpi, clip, moving, fr)
}

encode_guarded :: proc(c: ^Composer, st: ^Storage, t: Ticket, b: ^Bank, frame: proj.Frame, dpi: f64, clip: gpu.Pixel_Box, moving: bool, fr: se.Frame_Out) -> (Report, Result) {
	host := st.host
	token := fr.token
	ct, cst := se.current_token(host)
	if cst != .Ok || ct != token {
		return {}, discard_encode(st, t, host_fail(host, .Stale_Frame, {}, -1))
	}
	cam, camst := se.camera(host)
	if camst != .Ok || !camera_ok(cam) {
		return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, -1))
	}
	vp, vpst := se.viewport(host)
	if vpst != .Ok || !viewport_ok(vp) {
		return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, -1))
	}
	prod_w := vp.width * dpi
	prod_h := vp.height * dpi
	if !finite(prod_w) || !finite(prod_h) || prod_w <= 0 || prod_h <= 0 {
		return {}, discard_encode(st, t, fail_result(.Invalid))
	}
	ceil_w := math.ceil(prod_w)
	ceil_h := math.ceil(prod_h)
	if ceil_w > 8192 || ceil_h > 8192 {
		return {}, discard_encode(st, t, fail_result(.Capacity))
	}
	if int(ceil_w) != frame.pixels.x || int(ceil_h) != frame.pixels.y {
		return {}, discard_encode(st, t, fail_result(.Invalid))
	}
	if !clip_shape_ok(clip) {
		return {}, discard_encode(st, t, fail_result(.Invalid))
	}
	scissor, sok := clip_intersect(clip, frame.pixels)
	if !sok {
		return {}, discard_encode(st, t, fail_result(.Empty))
	}
	bindings := bindings_of(host)
	if bindings == nil {
		return {}, discard_encode(st, t, host_fail(host, .Closed, {}, -1))
	}
	displayed := 0
	for rec in fr.records {
		if rec.classification == .Displayed {
			displayed += 1
		}
	}
	if displayed != len(fr.paint) || len(fr.work) != len(fr.paint) {
		return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, -1))
	}
	inter, ist := se.interaction(host)
	if ist != .Ok {
		return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, -1))
	}
	for pi in 0 ..< len(fr.paint) {
		h := fr.paint[pi]
		serial := u64(h)
		key := se.Key{epoch = token.epoch, serial = serial}
		for pj in 0 ..< pi {
			if fr.paint[pj] == h {
				return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
			}
		}
		bi, bn := find_serial(bindings, serial)
		if bn != 1 {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		bnd := &bindings[bi]
		if bnd.handle != h {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		rec_idx := -1
		rec_n := 0
		for ri in 0 ..< len(fr.records) {
			if fr.records[ri].handle == h {
				rec_idx = ri
				rec_n += 1
			}
		}
		if rec_n != 1 || fr.records[rec_idx].classification != .Displayed {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		rec := fr.records[rec_idx]
		wi := -1
		wn := 0
		for i in 0 ..< len(fr.work) {
			if fr.work[i].handle == h {
				wi = i
				wn += 1
			}
		}
		if wn != 1 {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		wi_item := fr.work[wi]
		if wi_item.key != key || wi_item.generation != re.state(&bnd.panel).generation ||
		   wi_item.raster_scale != rec.raster_scale || !finite(wi_item.raster_scale) ||
		   wi_item.raster_scale < 0.25 || wi_item.raster_scale > 4 {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		plane, gpst := se.get_plane(host, key)
		if gpst != .Ok || !plane.visible {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		body, bst := se.body_of(host, key)
		if bst != .Ok || body != bnd.body {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		doc, dstt := se.document(host, key)
		pst := re.state(&bnd.panel)
		if dstt != .Ok || doc.generation != pst.generation || doc.focused != pst.focused ||
		   doc.current != pst.current || doc.visible != plane.visible ||
		   pst.focused != (inter.focus == key) {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		scaled_w := plane.width * plane.scale
		scaled_h := plane.height * plane.scale
		if !bounded9(plane.centre.x) || !bounded9(plane.centre.y) || !bounded9(plane.centre.z) ||
		   !finite(plane.width) || plane.width < 1e-6 || plane.width > 1e9 ||
		   !finite(plane.height) || plane.height < 1e-6 || plane.height > 1e9 ||
		   !finite(plane.scale) || plane.scale < 1e-6 || plane.scale > 1e9 ||
		   !finite(scaled_w) || scaled_w < 1e-6 || scaled_w > 1e9 ||
		   !finite(scaled_h) || scaled_h < 1e-6 || scaled_h > 1e9 {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		if !panel_quiet(&bnd.panel) {
			return {}, discard_encode(st, t, Result{status = .Busy, domain = .Host, key = key, index = pi, has_index = true})
		}
		if !re.state(&bnd.panel).current {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		lx, ly := se.panel_size(body, plane)
		if !finite(lx) || !finite(ly) || lx < 1 || lx > 1e6 || ly < 1 || ly > 1e6 ||
		   !finite(body.units) || body.units < 1e-6 || body.units > 1e6 ||
		   body.left < 0 || body.top < 0 || body.right < 0 || body.bottom < 0 {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		for d in rec.depths {
			if !finite(d) || d < cam.near || d > cam.far {
				return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
			}
		}
		hom, hok := plane_body_corners(cam, vp, plane, body, rec.corners_client, rec.depths)
		if !hok {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		divided, dok := divide_prim(hom)
		if !dok {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		if !triangle_ok(divided[0], divided[1], divided[2]) || !triangle_ok(divided[0], divided[2], divided[3]) {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, pi))
		}
		st.geom_planes[pi] = divided
	}
	seg_n := 0
	{
		yaw := cam.yaw_deg * space.PI / 180
		pitch := cam.pitch_deg * space.PI / 180
		dir_b := space.Vec3{math.cos(pitch) * math.sin(yaw), math.sin(pitch), math.cos(pitch) * math.cos(yaw)}
		eye := space.Vec3{cam.target.x + cam.distance * dir_b.x, cam.target.y + cam.distance * dir_b.y, cam.target.z + cam.distance * dir_b.z}
		conn_n, cnst := se.connector_count(host)
		if cnst != .Ok {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, -1))
		}
		for si in 0 ..< len(fr.spans) {
			span := fr.spans[si]
			if span.from_client == span.to_client {
				return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, si))
			}
			conn: space.Connector
			found := 0
			for ci in 0 ..< conn_n {
				cc, cok := se.connector_at(host, ci)
				if cok && cc.id == span.connector_id {
					conn = cc
					found += 1
				}
			}
			if found != 1 {
				return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, si))
			}
			if !finite(conn.stroke_width) || conn.stroke_width <= 0 {
				return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, si))
			}
			prem, pok := premultiply_rgba(conn.color)
			if !pok {
				return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, si))
			}
			if prem[3] > 0 && conn.stroke_width != 1 {
				return {}, discard_encode(st, t, Result{status = .Unsupported, domain = .Host, original = u64(si), index = si, has_index = true})
			}
			if !bounded9(span.from_world.x) || !bounded9(span.from_world.y) || !bounded9(span.from_world.z) ||
			   !bounded9(span.to_world.x) || !bounded9(span.to_world.y) || !bounded9(span.to_world.z) ||
			   !bounded9(span.from_client.x) || !bounded9(span.from_client.y) ||
			   !bounded9(span.to_client.x) || !bounded9(span.to_client.y) {
				return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, si))
			}
			depths2: [2]f64
			for ei in 0 ..< 2 {
				w := span.from_world if ei == 0 else span.to_world
				d := (eye.x - w.x) * dir_b.x + (eye.y - w.y) * dir_b.y + (eye.z - w.z) * dir_b.z
				if !finite(d) {
					return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, si))
				}
				tol_lo := 1e-9 * max(1.0, abs(cam.near))
				tol_hi := 1e-9 * max(1.0, abs(cam.far))
				if d < cam.near {
					if cam.near - d > tol_lo {
						return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, si))
					}
					d = cam.near
				}
				if d > cam.far {
					if d - cam.far > tol_hi {
						return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, si))
					}
					d = cam.far
				}
				depths2[ei] = d
			}
			hom2: [2][4]f64
			h0, ok_a := hom_clip(cam, vp, span.from_client, depths2[0])
			h1, ok_b := hom_clip(cam, vp, span.to_client, depths2[1])
			if !ok_a || !ok_b {
				return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, si))
			}
			hom2[0] = h0
			hom2[1] = h1
			div2, dok := divide_endpoint(hom2)
			if !dok {
				return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, si))
			}
			if segment_sliver_skip(div2[0], div2[1]) {
				continue
			}
			if seg_n >= len(st.proj_segs) {
				return {}, discard_encode(st, t, fail_result(.Capacity))
			}
			st.proj_segs[seg_n] = proj.Segment{endpoints = div2, rgba = prem, clip = scissor}
			seg_n += 1
		}
	}
	if len(fr.paint) == 0 && seg_n == 0 {
		return {}, discard_encode(st, t, fail_result(.Empty))
	}
	return encode_raster(c, st, t, b, frame, dpi, moving, fr, scissor, seg_n)
}

cell_selected :: proc(b: ^Bank, cell_idx: int) -> bool {
	// Hit and miss-assigned cells alike are selected: a miss cell
	// already rasterized onto the current command is in flight and
	// must never be evicted or released under later bank pressure.
	for i in 0 ..< b.plan_count {
		e := b.plan[i]
		if e.hit_cell == cell_idx {
			return true
		}
	}
	return false
}

// alloc_cell claims storage for one miss, returning the cell index,
// whether its existing lease was reused in place (no pool.make), and
// success. Order: an unselected invalid exact-size cell is reused in
// place; else a fresh empty slot while count and bytes fit (valid
// cached cells are preserved, e.g. hidden panels); only under
// pressure are unselected invalid cells released, then an unselected
// valid exact-size cell invalidated and reused in place, then
// unselected valid cells released, until count and bytes fit. A
// selected cell (hit or miss-assigned this frame) is never touched.
alloc_cell :: proc(st: ^Storage, bank_idx: int, desired: [2]int) -> (int, bool, bool) {
	b := &st.banks[bank_idx]
	cost := raster_bytes(desired.x, desired.y)
	if cost == 0 {
		return -1, false, false
	}
	fits := proc(u: dec.Usage, c: u64) -> bool {
		return u.count < 32 && u.bytes <= dec.BANK_MAX_BYTES - c
	}
	claim_empty := proc(b: ^Bank, desired: [2]int, cost: u64) -> (int, bool) {
		for ci in 0 ..< 32 {
			if !b.cells[ci].occupied {
				b.cells[ci] = Cell{occupied = true, pixels = desired, bytes = cost}
				return ci, true
			}
		}
		return -1, false
	}
	// 1. Exact-size unused (invalid) storage, reused in place.
	for ci in 0 ..< 32 {
		c := &b.cells[ci]
		if c.occupied && !c.valid && c.pixels == desired && c.lease.cookie != 0 && !cell_selected(b, ci) {
			c.valid = false
			c.epoch = 0
			c.serial = 0
			c.generation = 0
			c.logical = {}
			c.dpi = 0
			return ci, true, true
		}
	}
	// 2. A fresh empty slot while capacity remains.
	if fits(bank_usage(b), cost) {
		ci, cok := claim_empty(b, desired, cost)
		return ci, false, cok
	}
	// 3a. Under pressure, release unselected invalid cells in
	// ascending index until count and bytes fit.
	for !fits(bank_usage(b), cost) {
		victim := -1
		for ci in 0 ..< 32 {
			c := &b.cells[ci]
			if c.occupied && !c.valid && !cell_selected(b, ci) {
				victim = ci
				break
			}
		}
		if victim < 0 {
			break
		}
		release_cell(st, bank_idx, victim)
		sat_add(st, &st.evictions, 1)
	}
	if fits(bank_usage(b), cost) {
		ci, cok := claim_empty(b, desired, cost)
		return ci, false, cok
	}
	// 3b. An unselected valid exact-size cell is invalidated and
	// its lease reused in place.
	for ci in 0 ..< 32 {
		c := &b.cells[ci]
		if c.occupied && c.valid && c.pixels == desired && c.lease.cookie != 0 && !cell_selected(b, ci) {
			c.valid = false
			c.epoch = 0
			c.serial = 0
			c.generation = 0
			c.logical = {}
			c.dpi = 0
			sat_add(st, &st.evictions, 1)
			return ci, true, true
		}
	}
	// 3c. Otherwise release unselected valid cells in ascending
	// index until count and bytes fit.
	for !fits(bank_usage(b), cost) {
		victim := -1
		for ci in 0 ..< 32 {
			c := &b.cells[ci]
			if c.occupied && c.valid && !cell_selected(b, ci) {
				victim = ci
				break
			}
		}
		if victim < 0 {
			return -1, false, false
		}
		release_cell(st, bank_idx, victim)
		sat_add(st, &st.evictions, 1)
	}
	ci, cok := claim_empty(b, desired, cost)
	return ci, false, cok
}

fold_plan :: proc(b: ^Bank) -> bool {
	u := dec.Usage{}
	for i in 0 ..< b.plan_count {
		e := b.plan[i]
		sz := e.desired
		if !e.is_miss {
			if e.hit_cell < 0 || e.hit_cell >= 32 {
				return false
			}
			sz = b.cells[e.hit_cell].pixels
		} else if (sz.x == 0 || sz.y == 0) && e.hit_cell >= 0 && e.hit_cell < 32 {
			// A miss whose cell was already allocated (hit_cell set,
			// desired left zero) folds at that cell's size; an
			// unallocated zero-size miss stays zero and fails reserve.
			sz = b.cells[e.hit_cell].pixels
		}
		v, ok := dec.reserve(u, sz.x, sz.y)
		if !ok {
			return false
		}
		u = v
	}
	return true
}

live_cookie_dup :: proc(st: ^Storage, cookie: u64, except_bank: int, except_cell: int) -> bool {
	if cookie == 0 {
		return false
	}
	for bi in 0 ..< 2 {
		for ci in 0 ..< 32 {
			if bi == except_bank && ci == except_cell {
				continue
			}
			cell := &st.banks[bi].cells[ci]
			if cell.occupied && cell.lease.cookie == cookie {
				return true
			}
		}
	}
	return false
}

texture_alias :: proc(st: ^Storage, tex: ^gpu.Texture, target: ^gpu.Target, except_bank: int, except_cell: int) -> bool {
	if tex == target {
		return true
	}
	for bi in 0 ..< 2 {
		for ci in 0 ..< 32 {
			if bi == except_bank && ci == except_cell {
				continue
			}
			cell := &st.banks[bi].cells[ci]
			if cell.occupied && cell.lease.texture == tex {
				return true
			}
		}
	}
	return false
}

encode_raster :: proc(c: ^Composer, st: ^Storage, t: Ticket, b: ^Bank, frame: proj.Frame, dpi: f64, moving: bool, fr: se.Frame_Out, scissor: gpu.Pixel_Box, seg_n: int) -> (Report, Result) {
	host := st.host
	token := fr.token
	bindings := bindings_of(host)
	b.plan_count = 0
	need_more := false
	positive_upgrades := 0
	hits := 0
	for wi in 0 ..< len(fr.work) {
		witem := fr.work[wi]
		key := witem.key
		bi, bn := find_serial(bindings, key.serial)
		if bn != 1 {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, wi))
		}
		bnd := &bindings[bi]
		plane, gpst := se.get_plane(host, key)
		body, bst := se.body_of(host, key)
		if gpst != .Ok || bst != .Ok {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, wi))
		}
		lx, ly := se.panel_size(body, plane)
		gen := re.state(&bnd.panel).generation
		if gen != witem.generation {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, key, wi))
		}
		dx, dxst := desired_axis(lx, body.units, witem.raster_scale, dpi)
		dy, dyst := desired_axis(ly, body.units, witem.raster_scale, dpi)
		if dxst != .Ok {
			return {}, discard_encode(st, t, Result{status = dxst, domain = .Host, key = key, index = wi, has_index = true})
		}
		if dyst != .Ok {
			return {}, discard_encode(st, t, Result{status = dyst, domain = .Host, key = key, index = wi, has_index = true})
		}
		desired := [2]int{dx, dy}
		paint_idx := -1
		for pi in 0 ..< len(fr.paint) {
			if u64(fr.paint[pi]) == key.serial {
				paint_idx = pi
			}
		}
		e := Plan_Entry{key = key, paint_idx = paint_idx, work_idx = wi, generation = gen, logical = {lx, ly}, dpi = dpi, desired = desired, hit_cell = -1, old_cell = -1}
		exact := -1
		old := -1
		for ci in 0 ..< 32 {
			cell := &b.cells[ci]
			if !cell.occupied || !cell.valid {
				continue
			}
			if cell.epoch == key.epoch && cell.serial == key.serial && cell.generation == gen &&
			   cell.logical == e.logical && cell.dpi == dpi {
				if cell.pixels == desired {
					exact = ci
				} else if old < 0 {
					old = ci
				}
			}
		}
		e.old_cell = old
		if exact >= 0 {
			e.hit_cell = exact
			hits += 1
		} else if old >= 0 && moving {
			e.hit_cell = old
			e.deferred = true
			hits += 1
		} else if old >= 0 && !moving && positive_upgrades >= 6 {
			e.hit_cell = old
			e.deferred = true
			need_more = true
			hits += 1
		} else {
			e.is_miss = true
			if old >= 0 {
				positive_upgrades += 1
			}
		}
		if b.plan_count >= len(b.plan) {
			return {}, discard_encode(st, t, fail_result(.Capacity))
		}
		b.plan[b.plan_count] = e
		b.plan_count += 1
	}
	if !fold_plan(b) {
		any_deferred := false
		for i in 0 ..< b.plan_count {
			if b.plan[i].deferred {
				any_deferred = true
				b.plan[i].is_miss = true
				b.plan[i].deferred = false
				b.plan[i].hit_cell = -1
				hits -= 1
			}
		}
		if !any_deferred || !fold_plan(b) {
			return {}, discard_encode(st, t, fail_result(.Capacity))
		}
		need_more = false
	}
	if hits > 0 {
		sat_add(st, &st.cache_hits, u64(hits))
	}
	rasterized_n := 0
	for i in 0 ..< b.plan_count {
		// Copy the entry: allocation may release cells, never plan slots.
		e := b.plan[i]
		if !e.is_miss {
			continue
		}
		ct, cst := se.current_token(host)
		if cst != .Ok || ct != token {
			return {}, discard_encode(st, t, host_fail(host, .Stale_Frame, e.key, i))
		}
		bi, bn := find_serial(bindings, e.key.serial)
		if bn != 1 {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, e.key, i))
		}
		panel := &bindings[bi].panel
		if re.state(panel).generation != e.generation {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, e.key, i))
		}
		cell_idx, reused_cell, aok := alloc_cell(st, t.slot, e.desired)
		if !aok {
			return {}, discard_encode(st, t, Result{status = .Capacity, key = e.key, index = i, has_index = true})
		}
		b.plan[i].hit_cell = cell_idx
		cell := &b.cells[cell_idx]
		// drop_fresh undoes a just-made lease on validation
		// failure; a reused lease stays owned by its cell.
		drop_fresh := proc(st: ^Storage, cell: ^Cell, lease: Lease, reused: bool, release_it: bool) {
			if reused {
				return
			}
			if release_it {
				st.pool.release(st.pool.user, lease)
			}
			cell^ = {}
		}
		lease: Lease
		if reused_cell {
			lease = cell.lease
		} else {
			made, mok := st.pool.make(st.pool.user, t.slot, cell_idx, e.desired)
			if !mok {
				// Failure owns nothing: clear the provisional cell so
				// no phantom lease is counted.
				cell^ = {}
				return {}, discard_encode(st, t, Result{status = .Allocation, domain = .Provider, key = e.key, index = i, has_index = true})
			}
			lease = made
		}
		if lease.cookie != 0 && live_cookie_dup(st, lease.cookie, t.slot, cell_idx) {
			// Never release a colliding cookie: it may free the
			// existing owner. Clear the provisional cell only.
			drop_fresh(st, cell, lease, reused_cell, false)
			return {}, discard_encode(st, t, Result{status = .Alias, domain = .Provider, key = e.key, index = i, has_index = true})
		}
		if lease.cookie == 0 {
			drop_fresh(st, cell, lease, reused_cell, false)
			return {}, discard_encode(st, t, Result{status = .Alias, domain = .Provider, key = e.key, index = i, has_index = true})
		}
		if lease.texture == nil {
			drop_fresh(st, cell, lease, reused_cell, true)
			return {}, discard_encode(st, t, Result{status = .Device, domain = .Provider, key = e.key, index = i, has_index = true})
		}
		if texture_alias(st, lease.texture, frame.target, t.slot, cell_idx) {
			drop_fresh(st, cell, lease, reused_cell, true)
			return {}, discard_encode(st, t, Result{status = .Alias, domain = .Provider, key = e.key, index = i, has_index = true})
		}
		if !gpu.owns_texture(st.renderer, lease.texture) || gpu.target_size(lease.texture) != e.desired {
			drop_fresh(st, cell, lease, reused_cell, true)
			return {}, discard_encode(st, t, Result{status = .Device, domain = .Provider, key = e.key, index = i, has_index = true})
		}
		if gpu.check_overlay(st.renderer, frame.command, lease.texture, e.desired) != .None {
			drop_fresh(st, cell, lease, reused_cell, true)
			return {}, discard_encode(st, t, Result{status = .Device, domain = .Provider, key = e.key, index = i, has_index = true})
		}
		cell.lease = lease
		descriptor := gpu.overlay_pass(lease.texture)
		if descriptor == nil {
			drop_fresh(st, cell, lease, reused_cell, true)
			return {}, discard_encode(st, t, Result{status = .Allocation, domain = .GPU, key = e.key, index = i, has_index = true})
		}
		b.raster_entered = true
		handle, gen, perr := re.encode_frame(panel, &b.painter, frame.command, descriptor, e.logical, {}, re.BACKGROUND)
		if perr != .None {
			return {}, discard_encode(st, t, map_panel_error(perr, e.key, i, true))
		}
		if b.frame_count >= 32 {
			return {}, discard_encode(st, t, Result{status = .Capacity, domain = .Rich_Paint, key = e.key, index = i, has_index = true})
		}
		b.frames[b.frame_count] = Rich_Rec{present = true, handle = handle}
		b.frame_count += 1
		sat_add(st, &st.raster_encodes, 1)
		if rasterized_n < len(st.rasterized) {
			st.rasterized[rasterized_n] = e.key
			rasterized_n += 1
		}
		if gen != re.state(panel).generation {
			return {}, discard_encode(st, t, Result{status = .Panel_Error, domain = .Panel, panel_error = .Stale, key = e.key, index = i, has_index = true})
		}
		b.plan[i].generation = gen
	}
	for pi in 0 ..< len(fr.paint) {
		found := false
		for i in 0 ..< b.plan_count {
			e := b.plan[i]
			if e.paint_idx == pi && e.hit_cell >= 0 {
				tex := b.cells[e.hit_cell].lease.texture
				st.proj_planes[pi] = proj.Plane{
					corners = st.geom_planes[pi],
					uv = {{0, 0}, {1, 0}, {1, 1}, {0, 1}},
					opacity = 1,
					clip = scissor,
					texture = tex,
				}
				found = true
			}
		}
		if !found {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, {}, pi))
		}
	}
	ct2, cst2 := se.current_token(host)
	if cst2 != .Ok || ct2 != token {
		return {}, discard_encode(st, t, host_fail(host, .Stale_Frame, {}, -1))
	}
	for i in 0 ..< b.plan_count {
		e := b.plan[i]
		bi, bn := find_serial(bindings, e.key.serial)
		if bn != 1 || re.state(&bindings[bi].panel).generation != e.generation {
			return {}, discard_encode(st, t, host_fail(host, .Invalid, e.key, i))
		}
	}
	perr := proj.encode(&st.pass, b.proj_token, frame, st.proj_planes[:len(fr.paint)], st.proj_segs[:seg_n])
	if perr == .None {
		b.proj_retained = true
		ct3, cst3 := se.current_token(host)
		if cst3 != .Ok || ct3 != token {
			return {}, discard_encode(st, t, Result{status = .Host_Error, domain = .Host, original = u64(se.Status.Stale_Frame)})
		}
		_ = dec.apply(&st.dec, dec.Event{op = 1, idx = t.slot, token = t.gen, obs = 1})
		rep := Report{token = token, rasterized = st.rasterized[:rasterized_n], hits = hits, plane_count = len(fr.paint), segment_count = seg_n, need_more = need_more}
		return rep, ok_result()
	}
	if perr == .Discard_Required {
		b.proj_retained = true
	}
	r := Result{status = map_projected(perr), domain = .Projected, original = u64(perr)}
	return {}, discard_encode(st, t, r)
}
