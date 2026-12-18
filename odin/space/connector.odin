package space

// CPU connector centre lines: cubic chords, near/far/viewport clipping in
// camera coordinates, and occlusion by displayed opaque planes. The biased
// plane split uses a constant bias in signed perpendicular world distance,
// orienting each plane normal toward the eye; splitting and midpoint testing
// use the same bias, so they agree exactly.

@(private = "package")
lerp3 :: proc "contextless" (a, b: Vec3, t: f64) -> Vec3 {
	return Vec3{a.x + t * (b.x - a.x), a.y + t * (b.y - a.y), a.z + t * (b.z - a.z)}
}

@(private = "package")
clip_interval_affine :: proc(a, b: f64, u0, u1: ^f64) -> bool {
	if a == 0 {
		return b >= 0
	}
	t := -b / a
	if a > 0 {
		if t > u0^ {
			u0^ = t
		}
	} else {
		if t < u1^ {
			u1^ = t
		}
	}
	return u0^ <= u1^
}

@(private = "package")
screen_to_world_frac :: proc(cam: Camera, s, d0, d1: f64) -> f64 {
	if cam.projection == .Orthographic {
		return s
	}
	denom := (1 - s) * d1 + s * d0
	if denom == 0 {
		return s
	}
	return s * d0 / denom
}

@(private = "package")
oriented_normal :: proc(basis: Basis, cam: Camera, plane: Plane, a, c: Vec3) -> Vec3 {
	n := vcross(a, c)
	if cam.projection == .Orthographic {
		if vdot(n, basis.b) < 0 {
			n = vscale(n, -1)
		}
	} else {
		to_eye := vsub(basis.eye, plane.centre)
		d := vdot(n, to_eye)
		if d < 0 || (d == 0 && vdot(n, basis.b) < 0) {
			n = vscale(n, -1)
		}
	}
	return n
}

@(private = "package")
process_chord :: proc(s: ^Scene, scr: ^Scratch, basis: Basis, n: int, conn_id: u64, p0, p1: Vec3, span_count: ^int) -> Status {
	cam := s.camera
	vp := s.viewport
	x0 := vdot(vsub(p0, basis.eye), basis.r)
	y0 := vdot(vsub(p0, basis.eye), basis.u)
	dd0 := vdot(vsub(p0, basis.eye), vscale(basis.b, -1))
	x1 := vdot(vsub(p1, basis.eye), basis.r)
	y1 := vdot(vsub(p1, basis.eye), basis.u)
	dd1 := vdot(vsub(p1, basis.eye), vscale(basis.b, -1))
	if !finite(x0) || !finite(y0) || !finite(dd0) || !finite(x1) || !finite(y1) || !finite(dd1) {
		return .Ok
	}
	ortho := cam.projection == .Orthographic
	l0 := cam.distance if ortho else dd0
	l1 := cam.distance if ortho else dd1
	u0 := 0.0
	u1 := 1.0
	// depth range
	if !clip_interval_affine(dd1 - dd0, dd0 - cam.near, &u0, &u1) {
		return .Ok
	}
	if !clip_interval_affine(dd0 - dd1, cam.far - dd0, &u0, &u1) {
		return .Ok
	}
	f := basis.focal
	hw := vp.width / 2
	hh := vp.height / 2
	if !clip_interval_affine(f * (x1 - x0) + hw * (l1 - l0), f * x0 + hw * l0, &u0, &u1) {
		return .Ok
	}
	if !clip_interval_affine(hw * (l1 - l0) - f * (x1 - x0), hw * l0 - f * x0, &u0, &u1) {
		return .Ok
	}
	if !clip_interval_affine(f * (y1 - y0) + hh * (l1 - l0), f * y0 + hh * l0, &u0, &u1) {
		return .Ok
	}
	if !clip_interval_affine(hh * (l1 - l0) - f * (y1 - y0), hh * l0 - f * y0, &u0, &u1) {
		return .Ok
	}
	if u0 > u1 {
		return .Ok
	}
	dc0 := dd0 + u0 * (dd1 - dd0)
	dc1 := dd0 + u1 * (dd1 - dd0)
	lc0 := l0 + u0 * (l1 - l0)
	lc1 := l0 + u1 * (l1 - l0)
	if lc0 == 0 || lc1 == 0 {
		return .Ok
	}
	sx0 := x0 + u0 * (x1 - x0)
	sy0 := y0 + u0 * (y1 - y0)
	sx1 := x0 + u1 * (x1 - x0)
	sy1 := y0 + u1 * (y1 - y0)
	c0 := Vec2{basis.midpoint.x + f * sx0 / lc0, basis.midpoint.y - f * sy0 / lc0}
	c1 := Vec2{basis.midpoint.x + f * sx1 / lc1, basis.midpoint.y - f * sy1 / lc1}
	if c0 == c1 {
		return .Ok
	}
	nbp := 0
	scr.breakpoints[nbp] = u0
	nbp += 1
	scr.breakpoints[nbp] = u1
	nbp += 1
	for k in 0 ..< n {
		scr.cover_ok[k] = false
		rec := scr.records[scr.order[k]]
		area_q := signed_area(rec.corners_client[:])
		if area_q == 0 {
			continue
		}
		sign := 1.0 if area_q > 0 else -1.0
		slo := 0.0
		shi := 1.0
		inside_all := true
		for ei in 0 ..< 4 {
			e0 := rec.corners_client[ei]
			e1 := rec.corners_client[(ei + 1) % 4]
			edge := Vec2{e1.x - e0.x, e1.y - e0.y}
			g0 := clip_g(edge, e0, c0, sign)
			g1 := clip_g(edge, e0, c1, sign)
			if !clip_interval_affine(g1 - g0, g0, &slo, &shi) {
				inside_all = false
				break
			}
		}
		if !inside_all || shi <= slo {
			continue
		}
		rel_lo := screen_to_world_frac(cam, slo, dc0, dc1)
		rel_hi := screen_to_world_frac(cam, shi, dc0, dc1)
		ue := u0 + rel_lo * (u1 - u0)
		ux := u0 + rel_hi * (u1 - u0)
		if ux < ue {
			tmp := ue
			ue = ux
			ux = tmp
		}
		a, c, aok := plane_axes(basis, rec.plane)
		if !aok {
			continue
		}
		nrm := oriented_normal(basis, cam, rec.plane, a, c)
		max_d := max(1, max(dc0, dc1))
		for d in rec.depths {
			max_d = max(max_d, d)
		}
		bias := 1e-9 * max_d
		scr.normals[k] = nrm
		scr.biases[k] = bias
		scr.cover_enter[k] = ue
		scr.cover_exit[k] = ux
		scr.cover_ok[k] = true
		if nbp + 2 >= len(scr.breakpoints) {
			return .Full
		}
		scr.breakpoints[nbp] = ue
		nbp += 1
		scr.breakpoints[nbp] = ux
		nbp += 1
		d0 := vdot(nrm, vsub(p0, rec.plane.centre)) + bias
		d1 := vdot(nrm, vsub(p1, rec.plane.centre)) + bias
		if (d0 < 0) != (d1 < 0) {
			us := d0 / (d0 - d1)
			if us >= ue && us <= ux && us >= u0 && us <= u1 {
				if nbp >= len(scr.breakpoints) {
					return .Full
				}
				scr.breakpoints[nbp] = us
				nbp += 1
			}
		}
	}
	// Sort breakpoints ascending (insertion sort).
	for i in 1 ..< nbp {
		key := scr.breakpoints[i]
		j := i
		for j > 0 && scr.breakpoints[j - 1] > key {
			scr.breakpoints[j] = scr.breakpoints[j - 1]
			j -= 1
		}
		scr.breakpoints[j] = key
	}
	for i in 0 ..< nbp - 1 {
		ba := scr.breakpoints[i]
		bb := scr.breakpoints[i + 1]
		if !(bb > ba) {
			continue
		}
		mid := (ba + bb) / 2
		wmid := lerp3(p0, p1, mid)
		suppressed := false
		for k in 0 ..< n {
			if scr.cover_ok[k] && mid >= scr.cover_enter[k] && mid <= scr.cover_exit[k] {
				sd := vdot(scr.normals[k], vsub(wmid, scr.records[scr.order[k]].plane.centre))
				if sd < -scr.biases[k] { suppressed = true }
			}
		}
		if suppressed {
			continue
		}
		wa := lerp3(p0, p1, ba)
		wb := lerp3(p0, p1, bb)
		ca := client_of(basis, cam, wa)
		cb := client_of(basis, cam, wb)
		if ca == cb {
			continue
		}
		if span_count^ >= len(scr.spans) {
			return .Full
		}
		scr.spans[span_count^] = Connector_Span{connector_id = conn_id, from_world = wa, to_world = wb, from_client = ca, to_client = cb}
		span_count^ += 1
	}
	return .Ok
}

@(private = "package")
process_connectors :: proc(s: ^Scene, scr: ^Scratch, basis: Basis, n: int) -> (int, Status) {
	span_count := 0
	for ci in 0 ..< s.link_count {
		conn := s.links[ci]
		p, pst := resolve_with_basis(s, basis, conn.from)
		if pst != .Ok {
			continue
		}
		q, qst := resolve_with_basis(s, basis, conn.to)
		if qst != .Ok {
			continue
		}
		pts: [25]Vec3
		npts := 0
		if conn.kind == .Cubic {
			c0 := p
			c1v := vadd(p, conn.tangent0)
			c2 := vsub(q, conn.tangent1)
			c3 := q
			for i in 0 ..< len(pts) {
				t := f64(i) / 24
				mt := 1 - t
				w0 := mt * mt * mt
				w1 := 3 * mt * mt * t
				w2 := 3 * mt * t * t
				w3 := t * t * t
				pts[i] = Vec3{
					w0 * c0.x + w1 * c1v.x + w2 * c2.x + w3 * c3.x,
					w0 * c0.y + w1 * c1v.y + w2 * c2.y + w3 * c3.y,
					w0 * c0.z + w1 * c1v.z + w2 * c2.z + w3 * c3.z,
				}
			}
			pts[0] = p
			pts[24] = q
			npts = 25
		} else {
			pts[0] = p
			pts[1] = q
			npts = 2
		}
		bad := false
		for i in 0 ..< npts {
			if !vfinite(pts[i]) {
				bad = true
				break
			}
		}
		if bad {
			continue
		}
		for i in 0 ..< npts - 1 {
			if st := process_chord(s, scr, basis, n, conn.id, pts[i], pts[i + 1], &span_count); st != .Ok {
				return span_count, st
			}
		}
	}
	return span_count, .Ok
}
