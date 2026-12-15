// oracle_test.odin: seeded randomized comparisons against independently structured oracles.
//
// The oracles deliberately avoid the implementation's formulations:
//   * camera/port: sign-magnitude u128 division and an explicit quadrant sine, not i128 `/`;
//   * spatial: exhaustive scans of a plain model list, sorted with core:strings;
//   * routing: separately enumerated candidate offsets and parametric (Liang-Barsky) closed
//     segment clipping, not the interval comparisons of route_collision;
//   * hit tests: transformed polygon corners and world-space distances.
// The 300 camera and 300 port rows use the Rust generators (seeds 1234567 and 7654321) of
// tests/lean_oracle_math.rs. Each failing seed/index is reported in the message.
#+test
package diagram

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"

Model_Row :: struct {
	id, z: string,
	rect:  World_Rect,
}

// Exhaustive scan: all rows intersecting q, ascending by (z, id) bytes.
brute_force_ids :: proc(rows: []Model_Row, q: World_Rect) -> []string {
	hits := make([dynamic]Model_Row, 0, len(rows))
	defer delete(hits)
	if rect_valid(q) {
		for r in rows {
			if r.rect.min_x <= q.max_x && r.rect.max_x >= q.min_x && r.rect.min_y <= q.max_y && r.rect.max_y >= q.min_y {
				append(&hits, r)
			}
		}
	}
	for i in 1 ..< len(hits) {
		j := i
		for j > 0 && model_less(hits[j], hits[j - 1]) {
			hits[j], hits[j - 1] = hits[j - 1], hits[j]
			j -= 1
		}
	}
	out := make([]string, len(hits))
	for h, i in hits {
		out[i] = h.id
	}
	return out
}

model_less :: proc(a, b: Model_Row) -> bool {
	c := strings.compare(a.z, b.z)
	if c != 0 {return c < 0}
	return strings.compare(a.id, b.id) < 0
}

// ---------------------------------------------------------------------------------------
// Camera and port oracle (sign-magnitude).
// ---------------------------------------------------------------------------------------

o_tdiv :: proc(n, d: i128) -> i128 {
	neg := (n < 0) != (d < 0)
	an := u128(n) if n >= 0 else u128(-n)
	ad := u128(d) if d >= 0 else u128(-d)
	q := i128(an / ad)
	return -q if neg else q
}

o_wrap :: proc(x: i128) -> i64 {
	return i64(u64(u128(x) & 0xFFFF_FFFF_FFFF_FFFF))
}

o_w2s :: proc(v, pan: i64, zoom: u32) -> i64 {
	return o_wrap(o_tdiv((i128(v) - i128(pan)) * i128(zoom), 10000))
}

o_s2w :: proc(v, pan: i64, zoom: u32) -> i64 {
	return o_wrap(o_tdiv(i128(v) * 10000, i128(zoom)) + i128(pan))
}

o_clamp_zoom :: proc(z: u32) -> u32 {
	if z < 500 {return 500}
	if z > 160000 {return 160000}
	return z
}

o_zoom_at :: proc(pan_x, pan_y: i64, zoom: u32, p: Fp_Pt, nz: u32) -> (i64, i64, u32) {
	z := o_clamp_zoom(nz)
	wx := o_s2w(p.x, pan_x, zoom)
	wy := o_s2w(p.y, pan_y, zoom)
	return o_wrap(i128(wx) - o_tdiv(i128(p.x) * 10000, i128(z))), o_wrap(i128(wy) - o_tdiv(i128(p.y) * 10000, i128(z))), z
}

o_fit :: proc(b: Fp_Rect, vw, vh, m: i64) -> (i64, i64, u32) {
	ext_w := i128(b.max_x) - i128(b.min_x)
	ext_h := i128(b.max_y) - i128(b.min_y)
	if ext_w < 1 {ext_w = 1}
	if ext_h < 1 {ext_h = 1}
	uw := i128(vw) - 2 * i128(m)
	uh := i128(vh) - 2 * i128(m)
	if uw < 0 {uw = 0}
	if uh < 0 {uh = 0}
	a := o_tdiv(uw * 10000, ext_w)
	c := o_tdiv(uh * 10000, ext_h)
	zz := a if a < c else c
	if zz < 500 {zz = 500}
	if zz > 160000 {zz = 160000}
	z := u32(zz)
	px := o_wrap(o_tdiv(i128(b.min_x) + i128(b.max_x), 2) - o_tdiv(i128(vw) * 10000, 2 * i128(z)))
	py := o_wrap(o_tdiv(i128(b.min_y) + i128(b.max_y), 2) - o_tdiv(i128(vh) * 10000, 2 * i128(z)))
	return px, py, z
}

@(test)
oracle_camera_rows :: proc(t: ^testing.T) {
	seed: u64 = 1234567
	zs := [3]u32{500, 10000, 160000}
	nzs := [5]u32{0, 500, 10000, 160000, 200000}
	for i in i64(0) ..< 300 {
		seed = seed * 6364136223846793005 + 1
		z := zs[i % 3]
		nz := nzs[i % 5]
		c := camera_make(i - 150, 150 - i, z)
		s := Fp_Pt{i - 100, 80 - i}
		w := Fp_Pt{i64(seed % 2001) - 1000, 200 - i}
		b := Fp_Rect{-i, -100, i + 1, 200}
		vw, vh, m := i64(800), i64(600), i % 30
		a := camera_world_to_screen(c, w)
		q := camera_screen_to_world(c, s)
		tz := camera_zoom_at(c, s, nz)
		f := camera_fit_to_bounds(b, vw, vh, m)
		testing.expectf(t, a.x == o_w2s(w.x, c.pan_x, z) && a.y == o_w2s(w.y, c.pan_y, z), "w2s row %d", i)
		testing.expectf(t, q.x == o_s2w(s.x, c.pan_x, z) && q.y == o_s2w(s.y, c.pan_y, z), "s2w row %d", i)
		px, py, pz := o_zoom_at(c.pan_x, c.pan_y, z, s, nz)
		testing.expectf(t, tz.pan_x == px && tz.pan_y == py && tz.zoom == pz, "zoom_at row %d", i)
		fx, fy, fz := o_fit(b, vw, vh, m)
		testing.expectf(t, f.pan_x == fx && f.pan_y == fy && f.zoom == fz, "fit row %d", i)
		// Anchor cancellation on every row.
		testing.expectf(t, camera_screen_to_world(tz, s) == q, "anchor row %d", i)
	}
}

@(test)
oracle_camera_extremes :: proc(t: ^testing.T) {
	// Values near the i64 limits exercise i128 widening and the low-64-bit narrowing.
	big := [?]i64{min(i64), min(i64) + 1, -1, 0, 1, max(i64) - 1, max(i64), 1 << 62, -(1 << 62)}
	zs := [?]u32{500, 9999, 10000, 160000}
	for pan in big {
		for v in big {
			for z in zs {
				c := Diagram_Camera{pan, -pan, z}
				a := camera_world_to_screen(c, Fp_Pt{v, v})
				testing.expectf(t, a.x == o_w2s(v, pan, z) && a.y == o_w2s(v, -pan, z), "w2s %d %d %d", pan, v, z)
				q := camera_screen_to_world(c, Fp_Pt{v, v})
				testing.expectf(t, q.x == o_s2w(v, pan, z) && q.y == o_s2w(v, -pan, z), "s2w %d %d %d", pan, v, z)
			}
		}
	}
	for lo in big {
		for hi in big {
			b := Fp_Rect{lo, lo, hi, hi}
			f := camera_fit_to_bounds(b, 800, 600, 20)
			px, py, pz := o_fit(b, 800, 600, 20)
			testing.expectf(t, f.pan_x == px && f.pan_y == py && f.zoom == pz, "fit %d %d", lo, hi)
		}
	}
}

o_quarter :: proc(a: i64) -> i64 {
	deg := int(a / 60000)
	rem := a - i64(deg) * 60000
	lo := SIN_QUARTER[deg]
	hi := SIN_QUARTER[min(deg + 1, 90)]
	return (lo * (60000 - rem) + hi * rem) / 60000
}

o_sin :: proc(angle: i128) -> i64 {
	p := i64(((angle % 21600000) + 21600000) % 21600000)
	if p <= 5400000 {return o_quarter(p)}
	if p <= 10800000 {return o_quarter(10800000 - p)}
	if p <= 16200000 {return -o_quarter(p - 10800000)}
	return -o_quarter(21600000 - p)
}

o_transform_port :: proc(ex, ey, w, h, rot: i64, fx, fy: bool, lx, ly: i64) -> (i64, i64) {
	px := lx
	py := ly
	if fx {px = (w / 2) * 2 - lx}
	if fy {py = (h / 2) * 2 - ly}
	cx := w / 2
	cy := h / 2
	dx := i128(px) - i128(cx)
	dy := i128(py) - i128(cy)
	s := i128(o_sin(i128(rot)))
	c := i128(o_sin(i128(rot) + 5400000))
	return o_wrap(i128(ex) + i128(cx) + o_tdiv(dx * c - dy * s, 1000000)), o_wrap(i128(ey) + i128(cy) + o_tdiv(dx * s + dy * c, 1000000))
}

o_dir :: proc(dir, rot: i64, fx, fy: bool) -> i64 {
	d := i128(dir)
	if fx {d = 10800000 - d}
	if fy {d = -d}
	d += i128(rot)
	return i64(((d % 21600000) + 21600000) % 21600000)
}

o_lerp :: proc(a, b: i64, pos: u32) -> i64 {
	return o_wrap(i128(a) + o_tdiv((i128(b) - i128(a)) * i128(pos), 10000))
}

@(test)
oracle_port_rows :: proc(t: ^testing.T) {
	seed: u64 = 7654321
	for i in i64(0) ..< 300 {
		seed = seed * 6364136223846793005 + 1
		ex := i64(seed % 2001) - 1000
		ey := 100 - i
		w, h := i64(101), i64(79)
		rot := (i - 150) * 60_000
		fx := i % 2 != 0
		fy := i % 3 == 0
		span := i % 2
		positions := [3]u32{0, 5000, 10000}
		pos := positions[i % 3]
		p: Fp_Pt
		if span == 0 {
			p = Fp_Pt{-5, 37}
		} else {
			p = lerp_span(70, -10, -30, 50, pos)
			testing.expectf(t, p.x == o_lerp(70, -30, pos) && p.y == o_lerp(-10, 50, pos), "lerp row %d", i)
		}
		q := transform_port(ex, ey, w, h, rot, fx, fy, p.x, p.y)
		ox, oy := o_transform_port(ex, ey, w, h, rot, fx, fy, p.x, p.y)
		testing.expectf(t, q.x == ox && q.y == oy, "transform_port row %d", i)
		testing.expectf(t, transform_dir(-300000, rot, fx, fy) == o_dir(-300000, rot, fx, fy), "dir row %d", i)
	}
}

rng_next :: proc(seed: ^u64) -> u64 {
	seed^ = seed^ * 6364136223846793005 + 1442695040888963407
	return seed^ >> 33
}

rng_range :: proc(seed: ^u64, lo, hi: i64) -> i64 {
	return lo + i64(rng_next(seed) % u64(hi - lo + 1))
}

@(test)
oracle_port_random_wide :: proc(t: ^testing.T) {
	seed: u64 = 99
	for i in 0 ..< 2000 {
		ex := rng_range(&seed, -1_000_000, 1_000_000)
		ey := rng_range(&seed, -1_000_000, 1_000_000)
		w := rng_range(&seed, -5001, 5001) // odd and negative sizes truncate toward zero
		h := rng_range(&seed, -5001, 5001)
		rot := rng_range(&seed, -2_000_000_000, 2_000_000_000)
		fx := rng_next(&seed) % 2 == 0
		fy := rng_next(&seed) % 2 == 0
		lx := rng_range(&seed, -10_000_000, 10_000_000)
		ly := rng_range(&seed, -10_000_000, 10_000_000)
		q := transform_port(ex, ey, w, h, rot, fx, fy, lx, ly)
		ox, oy := o_transform_port(ex, ey, w, h, rot, fx, fy, lx, ly)
		testing.expectf(t, q.x == ox && q.y == oy, "case %d", i)
		testing.expectf(t, transform_dir(lx, rot, fx, fy) == o_dir(lx, rot, fx, fy), "dir %d", i)
		// Direction range: always in [0, FULL_CIRCLE).
		d := transform_dir(lx, rot, fx, fy)
		testing.expect(t, d >= 0 && d < FULL_CIRCLE, "direction range")
		// Flip involution for every size parity.
		p := flip_local(w, h, fx, fy, lx, ly)
		testing.expectf(t, flip_local(w, h, fx, fy, p.x, p.y) == Fp_Pt{lx, ly}, "involution %d", i)
	}
}

// ---------------------------------------------------------------------------------------
// Spatial: random mutations against the model.
// ---------------------------------------------------------------------------------------

random_rect :: proc(seed: ^u64) -> World_Rect {
	switch rng_next(seed) % 7 {
	case 0:
		return rect_from_xywh(f64(rng_range(seed, -3000, 3000)), f64(rng_range(seed, -3000, 3000)), f64(rng_range(seed, 0, 50)), f64(rng_range(seed, 0, 50)))
	case 1:
		return rect_from_xywh(f64(rng_range(seed, -3000, 3000)), f64(rng_range(seed, -3000, 3000)), f64(rng_range(seed, 0, 1500)), f64(rng_range(seed, 0, 1500)))
	case 2:
		// Near the 4096-cell width limit (one row of cells).
		w := f64(4096 * 256 - 1 + rng_range(seed, -1, 2))
		return rect_from_xywh(f64(rng_range(seed, -3000, 3000)) * 256, f64(rng_range(seed, -3, 3)) * 256, w, 0)
	case 3:
		return rect_from_xywh(f64(rng_range(seed, -3, 3)) * 1e14, -1e14, 2e14, 2e14)
	case 4:
		return rect_from_xywh(f64(rng_range(seed, -40, 40)) * 256, f64(rng_range(seed, -40, 40)) * 256, 0, 0)
	case 5:
		return rect_from_xywh(f64(rng_range(seed, -3000, 3000)), f64(rng_range(seed, -3000, 3000)), -f64(rng_range(seed, 0, 600)), -f64(rng_range(seed, 0, 600)))
	case:
		// A 64 x 64 and a 65 x 64 cell box around a boundary.
		n := f64(64 + rng_range(seed, 0, 1))
		return rect_from_xywh(-128, -128, n * 256 - 1, 64 * 256 - 1)
	}
}

@(test)
oracle_spatial_mutations :: proc(t: ^testing.T) {
	idx: Spatial_Index
	index_init(&idx, context.allocator)
	defer index_destroy(&idx)
	qs: Query_Scratch
	scratch_init(&qs, context.allocator)
	defer scratch_destroy(&qs)
	rows := make([dynamic]Model_Row)
	defer {
		for r in rows {
			delete(r.id)
			delete(r.z)
		}
		delete(rows)
	}
	zs := [?]string{"", "0", "1", "1", "a", "é"}
	seed: u64 = 20260101
	out := make([]string, 128)
	defer delete(out)
	for step in 0 ..< 3000 {
		id_no := rng_range(&seed, 0, 39)
		id := fmt.tprintf("id%d", id_no)
		op := rng_next(&seed) % 10
		if op < 7 {
			r := random_rect(&seed)
			z := zs[rng_next(&seed) % u64(len(zs))]
			stored, st := index_upsert(&idx, id, z, r)
			testing.expect_value(t, st, Status.Ok)
			testing.expect_value(t, stored, rect_valid(r))
			if stored {
				found := false
				for &row in rows {
					if row.id == id {
						delete(row.z)
						row.z = strings.clone(z)
						row.rect = r
						found = true
					}
				}
				if !found {append(&rows, Model_Row{strings.clone(id), strings.clone(z), r})}
			}
		} else {
			removed := index_remove(&idx, id)
			model_had := false
			for row, i in rows {
				if row.id == id {
					delete(row.id)
					delete(row.z)
					unordered_remove(&rows, i)
					model_had = true
					break
				}
			}
			testing.expectf(t, removed == model_had, "remove presence step %d", step)
		}
		testing.expectf(t, index_len(&idx) == len(rows), "len step %d", step)
		if step % 5 == 0 {
			testing.expect_value(t, scratch_ensure(&qs, &idx), Status.Ok)
			for _ in 0 ..< 4 {
				q := random_rect(&seed)
				want := brute_force_ids(rows[:], q)
				defer delete(want)
				n, st := index_query_rect(&idx, q, &qs, out)
				ok := st == .Ok && n == len(want)
				if ok {
					for i in 0 ..< n {
						if out[i] != want[i] {ok = false}
					}
				}
				testing.expectf(t, ok, "query step %d got %d want %d", step, n, len(want))
			}
			// Point queries with padding.
			px := f64(rng_range(&seed, -3000, 3000))
			py := f64(rng_range(&seed, -3000, 3000))
			pad := f64(rng_range(&seed, 0, 300))
			want := brute_force_ids(rows[:], rect_expand(rect_from_xywh(px, py, 0, 0), pad))
			defer delete(want)
			n, _ := index_query_point(&idx, px, py, pad, &qs, out)
			testing.expectf(t, n == len(want), "point query step %d", step)
			// Content bounds equal the union of the model.
			b, has := index_content_bounds(&idx)
			testing.expect_value(t, has, len(rows) > 0)
			if has {
				m := rows[0].rect
				for row in rows {
					m = World_Rect{min(m.min_x, row.rect.min_x), min(m.min_y, row.rect.min_y), max(m.max_x, row.rect.max_x), max(m.max_y, row.rect.max_y)}
				}
				testing.expect_value(t, b, m)
			}
		}
	}
}

@(test)
oracle_spatial_generation_wrap :: proc(t: ^testing.T) {
	idx: Spatial_Index
	index_init(&idx, context.allocator)
	defer index_destroy(&idx)
	for i in 0 ..< 20 {
		index_upsert(&idx, fmt.tprintf("k%02d", i), "0", rect_from_xywh(f64(i) * 40, 0, 50, 50))
	}
	qs: Query_Scratch
	scratch_init(&qs, context.allocator)
	defer scratch_destroy(&qs)
	scratch_ensure(&qs, &idx)
	out: [32]string
	q := rect_from_xywh(0, 0, 400, 10)
	base, _ := index_query_rect(&idx, q, &qs, out[:])
	// Force the generation counter across its wrap point; results must not change.
	qs.generation = max(u32) - 2
	for _ in 0 ..< 6 {
		n, st := index_query_rect(&idx, q, &qs, out[:])
		testing.expect(t, st == .Ok && n == base, "generation wrap")
	}
}

// ---------------------------------------------------------------------------------------
// Routing oracle: separately enumerated candidates and parametric clipping.
// ---------------------------------------------------------------------------------------

// Closed segment / rectangle intersection by parametric (Liang-Barsky) clipping.
o_clip :: proc(p0, p1: [2]f64, r: World_Rect) -> bool {
	lo := [2]f64{r.min_x, r.min_y}
	hi := [2]f64{r.max_x, r.max_y}
	t0 := 0.0
	t1 := 1.0
	for k in 0 ..< 2 {
		d := p1[k] - p0[k]
		if d == 0 {
			if p0[k] < lo[k] || p0[k] > hi[k] {return false}
		} else {
			a := (lo[k] - p0[k]) / d
			b := (hi[k] - p0[k]) / d
			if a > b {a, b = b, a}
			if a > t0 {t0 = a}
			if b < t1 {t1 = b}
			if t0 > t1 {return false}
		}
	}
	return true
}

o_blocked :: proc(pts: [6][2]f64, obs: []World_Rect) -> bool {
	for i in 1 ..< 4 {
		for r in obs {
			if o_clip(pts[i], pts[i + 1], r) {return true}
		}
	}
	return false
}

o_candidate_offsets :: proc() -> [33]f64 {
	offs: [33]f64
	for k in 1 ..= 32 {
		mag := f64((k + 1) / 2) * 12.0
		offs[k] = mag if k % 2 == 1 else -mag
	}
	return offs
}

o_route :: proc(s, e: [2]f64, axis: Routing_Axis, bend, lane: Maybe(f64), avoid: bool, obs: []World_Rect) -> [dynamic][2]f64 {
	horizontal: bool
	switch axis {
	case .Horizontal:
		horizontal = true
	case .Vertical:
		horizontal = false
	case .Auto:
		horizontal = abs(e.x - s.x) >= abs(e.y - s.y)
	}
	bd := 0.5
	if v, ok := bend.?; ok {bd = max(0.0, min(1.0, v))}
	ln := 0.0
	if v, ok := lane.?; ok {ln = max(0.0, min(8.0, v))}
	ln *= 12.0
	primary_base := (s.x + (e.x - s.x) * bd if horizontal else s.y + (e.y - s.y) * bd) + ln
	alt_base := (s.y + (e.y - s.y) * bd if horizontal else s.x + (e.x - s.x) * bd) + ln
	build :: proc(s, e: [2]f64, horizontal: bool, mid: f64) -> [6][2]f64 {
		if horizontal {return {s, s, {mid, s.y}, {mid, e.y}, e, e}}
		return {s, s, {s.x, mid}, {e.x, mid}, e, e}
	}
	offs := o_candidate_offsets()
	chosen := build(s, e, horizontal, primary_base + offs[32])
	if avoid {
		found := false
		for k in 0 ..< 33 {
			c := build(s, e, horizontal, primary_base + offs[k])
			if !o_blocked(c, obs) {
				chosen = c
				found = true
				break
			}
		}
		if !found {
			for k in 0 ..< 33 {
				c := build(s, e, !horizontal, alt_base + offs[k])
				if !o_blocked(c, obs) {
					chosen = c
					break
				}
			}
		}
	} else {
		chosen = build(s, e, horizontal, primary_base)
	}
	out := make([dynamic][2]f64)
	append(&out, chosen[0])
	for i in 1 ..< 6 {
		last := out[len(out) - 1]
		if abs(chosen[i].x - last.x) < 1e-9 && abs(chosen[i].y - last.y) < 1e-9 {continue}
		append(&out, chosen[i])
	}
	return out
}

@(test)
oracle_routing_orthogonal :: proc(t: ^testing.T) {
	doc := Diagram_Doc{}
	cat := Shape_Catalog{}
	es: Eval_Scratch
	eval_scratch_init(&es, context.allocator)
	defer eval_scratch_destroy(&es)
	buf: [8][2]f64
	seed: u64 = 424242
	bends := [?]Maybe(f64){nil, 0.0, 0.25, 0.5, 0.75, 1.0, 3.0, -1.0}
	lanes := [?]Maybe(f64){nil, 0.0, 1.0, 2.5, 9.0, -2.0}
	axes := [?]Routing_Axis{.Auto, .Horizontal, .Vertical}
	blocked_cases := 0
	for i in 0 ..< 4000 {
		s := [2]f64{f64(rng_range(&seed, -200, 200)), f64(rng_range(&seed, -200, 200))}
		e := [2]f64{f64(rng_range(&seed, -200, 200)), f64(rng_range(&seed, -200, 200))}
		if i % 11 == 0 {e.x = s.x} // coincident coordinates
		if i % 13 == 0 {e.y = s.y}
		nobs := int(rng_range(&seed, 0, 4))
		obs: [4]World_Rect
		for k in 0 ..< nobs {
			obs[k] = rect_from_xywh(f64(rng_range(&seed, -250, 250)), f64(rng_range(&seed, -250, 250)), f64(rng_range(&seed, 0, 120)), f64(rng_range(&seed, 0, 120)))
		}
		if i % 97 == 0 {
			// A wall that blocks every candidate: the last primary candidate must remain.
			nobs = 1
			obs[0] = rect_from_xywh(-5000, -5000, 10000, 10000)
		}
		c := Connector {
			from    = Free_Endpoint{s},
			to      = Free_Endpoint{e},
			routing = .Orthogonal,
			axis    = axes[rng_next(&seed) % u64(len(axes))],
			bend    = bends[rng_next(&seed) % u64(len(bends))],
			lane    = lanes[rng_next(&seed) % u64(len(lanes))],
			avoid   = rng_next(&seed) % 4 != 0,
		}
		r, st := route_connector(&doc, &cat, &c, obs[:nobs], &es, buf[:])
		testing.expect_value(t, st, Status.Ok)
		want := o_route(s, e, c.axis, c.bend, c.lane, c.avoid.?, obs[:nobs])
		defer delete(want)
		ok := r.count == len(want)
		if ok {
			for k in 0 ..< r.count {
				if buf[k] != want[k] {ok = false}
			}
		}
		if i % 97 == 0 && c.avoid.? {blocked_cases += 1}
		testing.expectf(t, ok, "route case %d: got %v want %v", i, buf[:r.count], want[:])
		// Axis alignment of the three interior segments before cleanup holds after it too: every
		// consecutive pair of the free-endpoint route shares an axis coordinate.
		for k in 0 ..< r.count - 1 {
			testing.expectf(t, buf[k].x == buf[k + 1].x || buf[k].y == buf[k + 1].y, "axis aligned case %d", i)
		}
		// Bounds contain every point.
		for k in 0 ..< r.count {
			testing.expect(t, rect_contains_point(r.aabb, buf[k].x, buf[k].y), "aabb contains route")
		}
	}
	testing.expect(t, blocked_cases > 0, "fully blocked cases were generated")
}

// ---------------------------------------------------------------------------------------
// Hit-test oracle: transformed polygon and world-space distances.
// ---------------------------------------------------------------------------------------

cross :: proc(a, b, p: [2]f64) -> f64 {
	return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
}

seg_dist :: proc(p, a, b: [2]f64) -> f64 {
	ab := b - a
	l2 := ab.x * ab.x + ab.y * ab.y
	if l2 == 0 {return math.sqrt((p.x - a.x) * (p.x - a.x) + (p.y - a.y) * (p.y - a.y))}
	u := ((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / l2
	u = max(0.0, min(1.0, u))
	q := a + ab * u
	return math.sqrt((p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y))
}

@(test)
oracle_hit_rectangle_and_line :: proc(t: ^testing.T) {
	rect_cmds := []Path_Cmd{pc(.Move_To, 0, 0), pc(.Ln_To, 100, 0), pc(.Ln_To, 100, 100), pc(.Ln_To, 0, 100), Path_Cmd{kind = .Close}}
	fill_def := Shape_Def{id = "p", default_size = {100, 100}, path_lst = []Path_Def{{w = 100, h = 100, fill = .Norm, no_stroke = true, cmds = rect_cmds}}}
	line_cmds := []Path_Cmd{pc(.Move_To, 10, 20), pc(.Ln_To, 90, 70)}
	line_def := Shape_Def{id = "p", default_size = {100, 100}, path_lst = []Path_Def{{w = 100, h = 100, fill = .None, no_stroke = false, cmds = line_cmds}}}
	es: Eval_Scratch
	eval_scratch_init(&es, context.allocator)
	defer eval_scratch_destroy(&es)
	seed: u64 = 777
	checked := 0
	for i in 0 ..< 3000 {
		el := Element {
			x      = f64(rng_range(&seed, -200, 200)),
			y      = f64(rng_range(&seed, -200, 200)),
			w      = f64(rng_range(&seed, 20, 300)),
			h      = f64(rng_range(&seed, 20, 300)),
			rot    = f64(rng_range(&seed, -720, 720)) / 4.0,
			flip_x = rng_next(&seed) % 2 == 0,
			flip_y = rng_next(&seed) % 2 == 0,
		}
		px := f64(rng_range(&seed, -400, 600)) / 2.0
		py := f64(rng_range(&seed, -400, 600)) / 2.0
		zoom := f64(rng_range(&seed, 1, 8)) / 2.0
		// Filled rectangle without a stroke: inside the transformed polygon (convex).
		ev: Evaluated_Shape
		testing.expect_value(t, evaluate_shape(&fill_def, &el, &es, &ev, context.allocator, .Local_Only), Status.Ok)
		corners: [4][2]f64
		corners[0].x, corners[0].y = element_world(&el, 0, 0)
		corners[1].x, corners[1].y = element_world(&el, el.w, 0)
		corners[2].x, corners[2].y = element_world(&el, el.w, el.h)
		corners[3].x, corners[3].y = element_world(&el, 0, el.h)
		p := [2]f64{px, py}
		edge_close := false
		pos, neg := 0, 0
		for k in 0 ..< 4 {
			a := corners[k]
			b := corners[(k + 1) % 4]
			if seg_dist(p, a, b) < 1e-6 {edge_close = true}
			cr := cross(a, b, p)
			if cr > 0 {pos += 1} else if cr < 0 {neg += 1}
		}
		if !edge_close {
			want := pos == 4 || neg == 4
			got := hit_test_element(&el, &ev, 0.0, px, py, zoom)
			testing.expectf(t, got == want, "fill case %d", i)
			checked += 1
		}
		evaluated_shape_destroy(&ev)
		// Open stroked line: distance to the transformed segment against the slop.
		ev2: Evaluated_Shape
		testing.expect_value(t, evaluate_shape(&line_def, &el, &es, &ev2, context.allocator, .Local_Only), Status.Ok)
		sx := el.w / 100.0
		sy := el.h / 100.0
		a: [2]f64
		b: [2]f64
		a.x, a.y = element_world(&el, 10 * sx, 20 * sy)
		b.x, b.y = element_world(&el, 90 * sx, 70 * sy)
		sw := f64(rng_range(&seed, 0, 20))
		limit := max(sw / 2.0, 6.0 / zoom)
		dist := seg_dist(p, a, b)
		if abs(dist - limit) > 1e-6 {
			got := hit_test_element(&el, &ev2, sw, px, py, zoom)
			// Points far outside the padded local box are rejected by construction; inside it the
			// segment distance decides.
			testing.expectf(t, got == (dist <= limit), "line case %d dist %v limit %v", i, dist, limit)
			checked += 1
		}
		evaluated_shape_destroy(&ev2)
	}
	testing.expect(t, checked > 3000, "enough decisive cases")
}
