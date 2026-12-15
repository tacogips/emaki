#+test
package pdf_viewport

// Independent differential, boundary, allocation and integration tests.
//
// Every oracle here is written differently from the implementation: f64
// arithmetic for rounding helpers, a covered-set model for keep_window, i64
// arithmetic for pruning and navigation, and grid properties for scrolling.
// The Rust differential itself belongs to the coordinator (see tests.md).

import "../heightmap"
import "core:math"
import "core:mem"
import "core:testing"

Rng :: struct {
	s: u64,
}

rng_next :: proc(r: ^Rng) -> u32 {
	r.s ~= r.s << 13
	r.s ~= r.s >> 7
	r.s ~= r.s << 17
	return u32(r.s >> 20)
}

EDGE_U32 := [?]u32 {
	0,
	1,
	2,
	3,
	4,
	5,
	9,
	10,
	100,
	2147483647,
	4294967291,
	4294967292,
	4294967293,
	4294967294,
	4294967295,
}

signed_zero_like :: proc(x: f32) -> f32 {
	return transmute(f32)(transmute(u32)x & 0x80000000)
}

// f64 holds every f32 exactly, so floor/ceil in f64 are exact oracles.
rounding_matches_oracle :: proc(x: f32) -> (ceil_ok, round_ok: bool) {
	c := fceil(x)
	r := fround(x)
	if x != x {
		return c != c, r != r
	}
	xd := f64(x)
	wc := f32(math.ceil(xd))
	wr_d: f64
	if xd >= 0 {
		wr_d = math.floor(xd + 0.5)
	} else {
		wr_d = -math.floor(-xd + 0.5)
	}
	wr := f32(wr_d)
	// Rust keeps the sign of a zero result: ceil(-0.3) and round(-0.3) are -0.
	if wc == 0 {
		wc = signed_zero_like(x)
	}
	if wr == 0 {
		wr = signed_zero_like(x)
	}
	return bits(c) == bits(wc), bits(r) == bits(wr)
}

@(test)
rounding_helpers_match_f64_oracle :: proc(t: ^testing.T) {
	bad_ceil, bad_round: int
	first_ceil, first_round: u32
	for b: u64 = 0; b <= 0xffffffff; b += 4099 {
		x := transmute(f32)u32(b)
		c_ok, r_ok := rounding_matches_oracle(x)
		if !c_ok {
			if bad_ceil == 0 {
				first_ceil = u32(b)
			}
			bad_ceil += 1
		}
		if !r_ok {
			if bad_round == 0 {
				first_round = u32(b)
			}
			bad_round += 1
		}
	}
	// Halfway neighbourhoods, both signs, plus the 2^23 integral boundary.
	for k in 0 ..< 4096 {
		base := transmute(u32)(f32(k) + 0.5)
		for d in -2 ..= 2 {
			pos := transmute(f32)u32(i64(base) + i64(d))
			neg := -pos
			for x in ([2]f32{pos, neg}) {
				c_ok, r_ok := rounding_matches_oracle(x)
				if !c_ok {
					bad_ceil += 1
				}
				if !r_ok {
					bad_round += 1
				}
			}
		}
	}
	edge := transmute(u32)f32(8388607.5)
	for d in -3 ..= 3 {
		x := transmute(f32)u32(i64(edge) + i64(d))
		c_ok, r_ok := rounding_matches_oracle(x)
		if !c_ok {
			bad_ceil += 1
		}
		if !r_ok {
			bad_round += 1
		}
	}
	testing.expectf(t, bad_ceil == 0, "fceil mismatches=%v first bits=%#x", bad_ceil, first_ceil)
	testing.expectf(t, bad_round == 0, "fround mismatches=%v first bits=%#x", bad_round, first_round)
}

@(test)
sat_u32_matches_f64_oracle :: proc(t: ^testing.T) {
	bad := 0
	first: u32
	for b: u64 = 0; b <= 0xffffffff; b += 4099 {
		x := transmute(f32)u32(b)
		want: u32
		if x != x || !(x > 0) {
			want = 0
		} else if f64(x) >= 4294967296.0 {
			want = max(u32)
		} else {
			want = u32(u64(f64(x)))
		}
		if sat_u32(x) != want {
			if bad == 0 {
				first = u32(b)
			}
			bad += 1
		}
	}
	testing.expectf(t, bad == 0, "sat_u32 mismatches=%v first bits=%#x", bad, first)
	// Exact boundaries around 2^32.
	testing.expect_value(t, sat_u32(f32(4294967296.0)), max(u32))
	testing.expect_value(t, sat_u32(MAX_F32), max(u32))
	testing.expect_value(t, sat_u32(INF_F32), max(u32))
	testing.expect_value(t, sat_u32(NINF_F32), u32(0))
	testing.expect_value(t, sat_u32(NEG_ZERO), u32(0))
	testing.expect_value(t, sat_u32(MIN_SUBNORMAL), u32(0))
	testing.expect_value(t, sat_u32(0.99999994), u32(0))
	testing.expect_value(t, sat_u32(f32(4294967040.0)), u32(4294967040))
}

@(test)
min_max_follow_rust_nan_and_zero_rules :: proc(t: ^testing.T) {
	testing.expect_value(t, fmax(NAN_F32, 3), f32(3))
	testing.expect_value(t, fmax(3, NAN_F32), f32(3))
	testing.expect_value(t, fmin(NAN_F32, 3), f32(3))
	testing.expect_value(t, fmin(3, NAN_F32), f32(3))
	testing.expect(t, fmax(NAN_F32, NAN_F32) != fmax(NAN_F32, NAN_F32))
	testing.expect(t, fmin(NAN_F32, NAN_F32) != fmin(NAN_F32, NAN_F32))
	testing.expect_value(t, fmax(INF_F32, 1), INF_F32)
	testing.expect_value(t, fmin(NINF_F32, 1), NINF_F32)
	// Documented tie policy (aarch64): max prefers +0, min prefers -0.
	testing.expect_value(t, bits(fmax(NEG_ZERO, 0)), u32(0))
	testing.expect_value(t, bits(fmax(0, NEG_ZERO)), u32(0))
	testing.expect_value(t, bits(fmin(NEG_ZERO, 0)), bits(NEG_ZERO))
	testing.expect_value(t, bits(fmin(0, NEG_ZERO)), bits(NEG_ZERO))
	// clamp preserves an unordered input and does not reorder bounds.
	testing.expect(t, fclamp(NAN_F32, 0, 1) != fclamp(NAN_F32, 0, 1))
	testing.expect_value(t, fclamp(-1, 0, 1), f32(0))
	testing.expect_value(t, fclamp(2, 0, 1), f32(1))
}

@(test)
keep_window_matches_set_model :: proc(t: ^testing.T) {
	r := Rng{0x9E3779B97F4A7C15}
	mismatches := 0
	for _ in 0 ..< 20000 {
		n := rng_next(&r) % 13
		cnt := int(rng_next(&r) % 5)
		vis: [4]u32
		for i in 0 ..< cnt {
			vis[i] = rng_next(&r) % 16
		}
		got, ok := keep_window(vis[:cnt], n)

		want_ok := cnt > 0 && n > 0
		if ok != want_ok {
			mismatches += 1
			continue
		}
		if !want_ok {
			if got != (PageWindow{}) {
				mismatches += 1
			}
			continue
		}
		covered: [16]bool
		for i in 0 ..< cnt {
			p := min(vis[i], n - 1)
			for q in max(i64(p) - 1, 0) ..= min(i64(p) + 1, i64(n) - 1) {
				covered[q] = true
			}
		}
		f, l := -1, -1
		for q in 0 ..< int(n) {
			if covered[q] {
				if f < 0 {
					f = q
				}
				l = q
			}
		}
		if got != (PageWindow{u32(f), u32(l)}) {
			mismatches += 1
		}
		// Every capped visible page lies inside the window.
		for i in 0 ..< cnt {
			p := min(vis[i], n - 1)
			if p < got.first || p > got.last || got.last >= n {
				mismatches += 1
			}
		}
	}
	testing.expectf(t, mismatches == 0, "keep_window model mismatches=%v", mismatches)
}

@(test)
keep_window_extremes_and_prefix_invariant :: proc(t: ^testing.T) {
	// The window of a prefix is contained in the window of the longer list.
	vis := [?]u32{7, 3, 9, 3, 12, 0}
	prev := PageWindow{}
	for k in 1 ..= len(vis) {
		w, ok := keep_window(vis[:k], 10)
		testing.expect(t, ok)
		if k > 1 {
			testing.expect(t, w.first <= prev.first && w.last >= prev.last)
		}
		prev = w
	}
	// Count of one with an arbitrarily large page, and the count-M edge.
	w, ok := keep_window([]u32{max(u32)}, 1)
	expect_window(t, w, ok, 0, 0)
	w, ok = keep_window([]u32{0}, max(u32))
	expect_window(t, w, ok, 0, 1)
	w, ok = keep_window([]u32{max(u32)}, max(u32))
	expect_window(t, w, ok, max(u32) - 2, max(u32) - 1)
	// Input is not modified and a window is still produced for out-of-range-only input.
	keep := [3]u32{50, 60, 70}
	w, ok = keep_window(keep[:], 5)
	expect_window(t, w, ok, 3, 4)
	testing.expect(t, keep[0] == 50 && keep[1] == 60 && keep[2] == 70)
}

@(test)
retention_and_pruning_match_i64_model :: proc(t: ^testing.T) {
	r := Rng{0xD1B54A32D192ED03}
	mismatches := 0
	pick :: proc(rg: ^Rng) -> u32 {
		if rng_next(rg) % 3 == 0 {
			return rng_next(rg)
		}
		return EDGE_U32[rng_next(rg) % u32(len(EDGE_U32))]
	}
	for _ in 0 ..< 50000 {
		keep := PageWindow{pick(&r), pick(&r)}
		page := pick(&r)
		lo := max(i64(keep.first) - 2, 0)
		hi := min(i64(keep.last) + 2, i64(max(u32)))
		want_prune := i64(page) < lo || i64(page) > hi

		w, ok := last_rendered_retain_window(keep, true)
		if !ok || i64(w.first) != lo || i64(w.last) != hi {
			mismatches += 1
		}
		if should_prune_last_rendered(page, keep, true) != want_prune {
			mismatches += 1
		}
		// Absent keep always prunes, whatever the payload says.
		if !should_prune_last_rendered(page, keep, false) {
			mismatches += 1
		}
		if _, aok := last_rendered_retain_window(keep, false); aok {
			mismatches += 1
		}
	}
	testing.expectf(t, mismatches == 0, "retention/prune mismatches=%v", mismatches)
}

@(test)
stable_filtering_partitions_keys :: proc(t: ^testing.T) {
	keys: [20]u32
	for i in 0 ..< 20 {
		keys[i] = u32(i)
	}
	keep := PageWindow{8, 10}
	kept, pruned: [20]u32
	nk, np := 0, 0
	for k in keys {
		if should_prune_last_rendered(k, keep, true) {
			pruned[np] = k
			np += 1
		} else {
			kept[nk] = k
			nk += 1
		}
	}
	testing.expect_value(t, nk, 7)
	testing.expect_value(t, np, 13)
	for i in 0 ..< nk {
		testing.expect_value(t, kept[i], u32(6 + i))
	}
	for i in 1 ..< np {
		testing.expect(t, pruned[i - 1] < pruned[i])
	}
	testing.expect_value(t, pruned[0], u32(0))
	testing.expect_value(t, pruned[5], u32(5))
	testing.expect_value(t, pruned[6], u32(13))
}

@(test)
key_page_matches_i64_model :: proc(t: ^testing.T) {
	mismatches := 0
	for page in EDGE_U32 {
		for count in EDGE_U32 {
			up, up_ok := key_page("pageup", page, count)
			if up_ok != (page > 0) || (up_ok && i64(up) != i64(page) - 1) || (!up_ok && up != 0) {
				mismatches += 1
			}
			dn, dn_ok := key_page("pagedown", page, count)
			want_ok := i64(page) + 1 <= i64(max(u32)) && i64(page) + 1 < i64(count)
			if dn_ok != want_ok || (dn_ok && i64(dn) != i64(page) + 1) || (!dn_ok && dn != 0) {
				mismatches += 1
			}
			for other in ([?]string{"", "PageUp", "pageup ", " pagedown", "up", "down", "space", "home", "end", "\x00"}) {
				v, ok := key_page(other, page, count)
				if ok || v != 0 {
					mismatches += 1
				}
			}
		}
	}
	testing.expectf(t, mismatches == 0, "key_page mismatches=%v", mismatches)
}

@(test)
fit_width_zoom_is_monotone_and_close_to_f64_model :: proc(t: ^testing.T) {
	prev := u32(0)
	bad_range, bad_mono, bad_model := 0, 0, 0
	for i in 0 ..< 26000 {
		w := f32(i) * 0.25 - 100
		z := fit_width_zoom(w)
		if z < MIN_ZOOM || z > MAX_ZOOM {
			bad_range += 1
		}
		if i > 0 && z < prev {
			bad_mono += 1
		}
		prev = z
		usable := max(f64(w) - 32, 1)
		model := i64(math.round(usable / 600 * 100))
		model = min(max(model, i64(MIN_ZOOM)), i64(MAX_ZOOM))
		d := i64(z) - model
		if d > 1 || d < -1 {
			bad_model += 1
		}
	}
	testing.expect_value(t, bad_range, 0)
	testing.expect_value(t, bad_mono, 0)
	testing.expect_value(t, bad_model, 0)
	// Sanity at the padding boundary: 633 -> 601/600 -> 100, 632 -> exactly 100.
	testing.expect_value(t, fit_width_zoom(632), u32(100))
	testing.expect_value(t, fit_width_zoom(633), u32(100))
	testing.expect_value(t, fit_width_zoom(32), MIN_ZOOM)
	testing.expect_value(t, fit_width_zoom(33), MIN_ZOOM)
}

@(test)
retina_width_stays_in_bounds_over_grid :: proc(t: ^testing.T) {
	dims := [?]f32{0.5, 1, 7, 100, 600, 1000, 4096, 5000, 1e6, -3, NEG_ZERO, NAN_F32, INF_F32, NINF_F32}
	scales := [?]f32{0.5, 1, 1.5, 2, 3, 5, NAN_F32, INF_F32, NINF_F32, -1, 0}
	bad_range, bad_model := 0, 0
	for w in dims {
		for h in dims {
			for s in scales {
				got := retina_page_width_px(w, h, s)
				if got < 1 || got > 4096 {
					bad_range += 1
				}
				// f64 model; products of these dimensions and scales are exact.
				sw := f64(max(w, 1)) if is_finite(w) else 1.0
				sh := f64(max(h, 1)) if is_finite(h) else 1.0
				sc := f64(fclamp(s, 1, 3)) if is_finite(s) else 1.0
				lod := min(max(math.ceil(sw * sc), 1), 4096)
				cap_px := max(math.trunc(4096 * min(sw / sh, 1)), 1)
				want := i64(min(lod, cap_px))
				want = max(want, 1)
				d := i64(got) - want
				if d > 1 || d < -1 {
					bad_model += 1
				}
			}
		}
	}
	testing.expect_value(t, bad_range, 0)
	testing.expect_value(t, bad_model, 0)
}

@(test)
dpi_sweep_is_bounded_by_documented_formula :: proc(t: ^testing.T) {
	bad := 0
	for zoom in ([?]u32{0, 1, 24, 25, 26, 99, 100, 150, 399, 400, 401, 1000, max(u32)}) {
		for scale in ([?]f32{-5, 0, 0.25, 1, 1.5, 3, 3.5, NAN_F32, INF_F32, NINF_F32}) {
			got := effective_render_dpi(72, zoom, scale)
			lo := f32(72 * 0.25 * 1)
			hi := f32(72 * 4 * 3)
			if !(got >= lo - 0.001 && got <= hi + 0.001) {
				bad += 1
			}
		}
	}
	testing.expect_value(t, bad, 0)
	// Bit-exact evaluation order checkpoint with an inexact intermediate.
	pct := u32(110)
	base := f32(72)
	zoom_f := f32(pct) / 100
	three := f32(3)
	testing.expect_value(t, bits(effective_render_dpi(base, pct, three)), bits((base * zoom_f) * three))
}

@(test)
page_lod_width_matches_f64_model_on_exact_inputs :: proc(t: ^testing.T) {
	bad := 0
	for i in 0 ..< 20000 {
		w := f32(i) * 0.5 - 20 // multiples of 0.5, exact
		for s in ([?]f32{1, 2, 3, 0.5}) {
			want := min(max(math.ceil(f64(w) * f64(s)), 1), 4096)
			if page_lod_width(w, s) != u32(want) {
				bad += 1
			}
		}
	}
	testing.expect_value(t, bad, 0)
}

@(test)
scrolled_matches_model_over_grid :: proc(t: ^testing.T) {
	bad_model, bad_prop := 0, 0
	deltas := [?]f32{-200, -40, NEG_ZERO, 0, 40, 300, 1e9, -1e9}
	for low in ([?]f32{0, 100}) {
		for span in ([?]f32{0, 1, 250, 500}) {
			high := low + span
			for i in 0 ..< 40 {
				y := f32(i) * 37.5 - 100
				for d in deltas {
					got := scrolled(y, d, low, high)
					want: f32
					if d > 0 {
						want = max(y - d, low)
					} else {
						want = max(min(y - d, high), y)
					}
					if got != want {
						bad_model += 1
					}
					// Inside the range the result stays inside; downward never retreats.
					if y >= low && y <= high && (got < low || got > high) {
						bad_prop += 1
					}
					if d <= 0 && got < y {
						bad_prop += 1
					}
					if d > 0 && y >= low && got > y {
						bad_prop += 1
					}
				}
			}
		}
	}
	testing.expect_value(t, bad_model, 0)
	testing.expect_value(t, bad_prop, 0)
	// An infinite delta from a finite point reaches the limits, never NaN.
	testing.expect_value(t, scrolled(10, INF_F32, 0, 250), f32(0))
	testing.expect_value(t, scrolled(10, NINF_F32, 0, 250), f32(250))
}

@(test)
scrollbar_geometry_is_inside_padded_track :: proc(t: ^testing.T) {
	bad_fit, bad_mono, bad_absent := 0, 0, 0
	for high in ([?]f32{0.5, 1, 100, 1200, 1e5}) {
		for v in ([?]f32{1, 4, 8, 9, 24, 32, 100, 600, 5000}) {
			track := max(v - 8, 1)
			prev_top := f32(-1)
			for i in 0 ..< 60 {
				y := f32(i) * (high + 200) / 50 - 100
				g, ok := scrollbar_geometry(y, 0, high, v)
				if !ok {
					bad_absent += 1
					continue
				}
				eps := 0.01 + track * 1e-5
				if g.thumb_height < min(24, track) - eps || g.thumb_height > track + eps {
					bad_fit += 1
				}
				if g.thumb_top < 4 - eps || g.thumb_top + g.thumb_height > 4 + track + eps {
					bad_fit += 1
				}
				if g.thumb_top < prev_top {
					bad_mono += 1
				}
				prev_top = g.thumb_top
			}
		}
	}
	testing.expect_value(t, bad_absent, 0)
	testing.expect_value(t, bad_fit, 0)
	testing.expect_value(t, bad_mono, 0)
	// Absence boundary: span exactly 0 or -0, and tiny positive span.
	_, ok := scrollbar_geometry(0, 5, 5, 100)
	testing.expect(t, !ok)
	_, ok = scrollbar_geometry(0, 5, 4, 100)
	testing.expect(t, !ok)
	_, ok = scrollbar_geometry(0, 0, MIN_SUBNORMAL, 100)
	testing.expect(t, ok)
	_, ok = scrollbar_geometry(0, 0, 100, NEG_ZERO)
	testing.expect(t, !ok)
	_, ok = scrollbar_geometry(0, 0, INF_F32, 100)
	testing.expect(t, ok)
}

@(test)
clamp_scroll_x_properties :: proc(t: ^testing.T) {
	bad := 0
	for page_w in ([?]f32{0, 300, 600, 800, 801, 1000, 2400, 1e6}) {
		for view_w in ([?]f32{0, 100, 500, 800, 1000}) {
			limit := max((page_w - view_w) / 2, 0)
			for x in ([?]f32{-1e7, -500, -50, -0.5, NEG_ZERO, 0, 0.5, 50, 500, 1e7}) {
				got := clamp_scroll_x(x, page_w, view_w)
				if limit == 0 {
					if bits(got) != 0 {
						bad += 1
					}
					continue
				}
				if got < -limit || got > limit {
					bad += 1
				}
				if x >= -limit && x <= limit && got != x {
					bad += 1
				}
				if clamp_scroll_x(got, page_w, view_w) != got {
					bad += 1
				}
			}
		}
	}
	testing.expect_value(t, bad, 0)
	// Infinities clamp to the limit; infinite page width gives an infinite limit.
	testing.expect_value(t, clamp_scroll_x(INF_F32, 1000, 800), f32(100))
	testing.expect_value(t, clamp_scroll_x(NINF_F32, 1000, 800), f32(-100))
	testing.expect_value(t, clamp_scroll_x(5, INF_F32, 800), f32(5))
}

@(test)
key_scroll_delta_step_is_at_least_floor :: proc(t: ^testing.T) {
	bad := 0
	for b: u64 = 0; b <= 0xffffffff; b += 8209 {
		v := transmute(f32)u32(b)
		step := fmax(v * 0.85, 80)
		for shift in ([?]bool{false, true}) {
			pd, pd_ok := key_scroll_delta("pagedown", shift, v)
			pu, pu_ok := key_scroll_delta("pageup", shift, v)
			sp, sp_ok := key_scroll_delta("space", shift, v)
			if !(pd_ok && pu_ok && sp_ok) {
				bad += 1
				continue
			}
			if !(step >= 80) || bits(pd) != bits(-step) || bits(pu) != bits(step) {
				bad += 1
			}
			want_sp := step if shift else -step
			if bits(sp) != bits(want_sp) {
				bad += 1
			}
			dn, dn_ok := key_scroll_delta("down", shift, v)
			up, up_ok := key_scroll_delta("up", shift, v)
			if !dn_ok || !up_ok || dn != -80 || up != 80 {
				bad += 1
			}
		}
	}
	testing.expect_value(t, bad, 0)
	for other in ([?]string{"", "Space", "PageDown", "left", "right", "home", " "}) {
		d, ok := key_scroll_delta(other, true, 600)
		testing.expect(t, !ok && d == 0)
	}
}

@(test)
integration_viewport_pipeline_over_real_heightmap :: proc(t: ^testing.T) {
	hm: heightmap.Heightmap
	heightmap.init(&hm, 100)
	defer heightmap.destroy(&hm)
	heightmap.set_line_count(&hm, 10)

	view := Bounds{0, 0, 500, 250}
	scroll_y := f32(130)
	zoom := u32(100)

	// Visible pages from page_bounds_for: tops -30, 70, 170 are on screen.
	visible: [10]u32
	nv := 0
	for p in u32(0) ..< 10 {
		b := page_bounds_for(&hm, zoom, 0, scroll_y, p, view)
		if b.y + b.height > view.y && b.y < view.y + view.height {
			visible[nv] = p
			nv += 1
		}
	}
	testing.expect_value(t, nv, 3)
	testing.expect(t, visible[0] == 1 && visible[1] == 2 && visible[2] == 3)

	keep, kok := keep_window(visible[:nv], 10)
	expect_window(t, keep, kok, 0, 4)
	ret, rok := last_rendered_retain_window(keep, kok)
	expect_window(t, ret, rok, 0, 6)
	for p in u32(0) ..< 10 {
		testing.expect_value(t, should_prune_last_rendered(p, keep, kok), p > 6)
	}

	// Scroll limits and scrollbar agree at both ends.
	low, high := scroll_limits(&hm, 0, 10, view.height)
	testing.expect(t, low == 0 && high == 750)
	g_lo, ok_lo := scrollbar_geometry(low, low, high, view.height)
	g_hi, ok_hi := scrollbar_geometry(high, low, high, view.height)
	testing.expect(t, ok_lo && ok_hi)
	testing.expect(t, g_lo.thumb_top == 4)
	track := view.height - 8
	testing.expect(t, near(g_hi.thumb_top + g_hi.thumb_height, 4 + track, 0.01))

	// Keyboard: one page step down from 130 and back, bounded by limits.
	step, sok := key_scroll_delta("pagedown", false, view.height)
	testing.expect(t, sok && near(step, -212.5, 0.01))
	down := scrolled(scroll_y, step, low, high)
	testing.expect(t, near(down, 342.5, 0.01))
	up := scrolled(down, -step, low, high)
	testing.expect(t, near(up, 130, 0.01))
	testing.expect_value(t, scrolled(high, step, low, high), high)

	// Page keys stay inside the document from valid pages.
	for p in u32(0) ..< 10 {
		if tgt, ok := key_page("pagedown", p, 10); ok {
			testing.expect(t, tgt < 10 && tgt == p + 1)
		} else {
			testing.expect_value(t, p, u32(9))
		}
	}

	// Slot spacing between consecutive pages equals the heightmap line pitch.
	for p in u32(0) ..< 9 {
		a := page_bounds_for(&hm, zoom, 0, scroll_y, p, view)
		b := page_bounds_for(&hm, zoom, 0, scroll_y, p + 1, view)
		testing.expect(t, near(b.y - a.y, 100, 0.01))
		testing.expect(t, a.height == 84)
	}
	// The map is only read.
	testing.expect_value(t, heightmap.line_start(&hm, 10), f32(1000))
}

@(test)
page_bounds_for_zoom_and_horizontal_sweep :: proc(t: ^testing.T) {
	hm: heightmap.Heightmap
	make_map(&hm, true)
	defer heightmap.destroy(&hm)
	view := Bounds{10, 20, 500, 600}
	bad := 0
	for zoom in ([?]u32{0, 25, 50, 100, 150, 400, 1000}) {
		for sx in ([?]f32{-1e6, -100, NEG_ZERO, 0, 100, 1e6}) {
			b := page_bounds_for(&hm, zoom, sx, 0, 2, view)
			w := f32(600) * f32(zoom) / 100
			if b.width != w {
				bad += 1
			}
			limit := max((w - 500) / 2, 0)
			centred := 10 + (500 - w) / 2
			lo := centred - limit
			hi := centred + limit
			if b.x < lo - 0.01 || b.x > hi + 0.01 {
				bad += 1
			}
		}
	}
	testing.expect_value(t, bad, 0)
	// Pages inside a sparse override keep slot start, not text start.
	b := page_bounds_for(&hm, 100, 0, 0, 1, view)
	testing.expect_value(t, b.y, f32(20 + 216))
	// Extrapolated pages use the default height beyond the count.
	b = page_bounds_for(&hm, 100, 0, 0, 10, view)
	// S(10) = 10*100 + 116 (page 0 override) + 5 (above spacing on page 1).
	testing.expect_value(t, b.y, f32(20 + 1121))
	testing.expect_value(t, b.height, f32(84))
}

@(test)
all_queries_are_allocation_free :: proc(t: ^testing.T) {
	hm: heightmap.Heightmap
	make_map(&hm, true)
	defer heightmap.destroy(&hm)

	big: heightmap.Heightmap
	heightmap.init(&big, 100)
	defer heightmap.destroy(&big)
	heightmap.set_line_count(&big, 4_000_000_000)
	heightmap.set_text_heights(&big, []heightmap.Text_Update{{17, 33}, {3_999_999_999, 50}})
	heightmap.set_blocks(&big, []heightmap.Block_Entry{{line = 5, below = 2}, {line = 3_999_999_990, above = 7}})

	rev_small := heightmap.revision(&hm)
	rev_big := heightmap.revision(&big)
	start_small := heightmap.line_start(&hm, 3)
	start_big := heightmap.line_start(&big, 3_999_999_999)
	visible := [4]u32{3_999_999_999, 17, 5, 3_999_999_990}
	snapshot := visible
	view := Bounds{10, 20, 500, 600}

	guard: mem.Tracking_Allocator
	mem.tracking_allocator_init(&guard, context.allocator)
	defer mem.tracking_allocator_destroy(&guard)
	sink: f32
	{
		context.allocator = mem.tracking_allocator(&guard)
		for _ in 0 ..< 200 {
			w, wok := keep_window(visible[:], 4_000_000_000)
			_ = should_prune_last_rendered(17, w, wok)
			_, _ = last_rendered_retain_window(w, wok)
			lo, hi := scroll_limits(&big, 17, 3_999_999_999, 600)
			sink += scrolled(lo, -3, lo, hi)
			g, _ := scrollbar_geometry(lo, lo, hi, 600)
			sink += g.thumb_top
			sink += page_bounds_for(&big, 150, 5, 5, 3_999_999_999, view).height
			sink += page_bounds_for(&hm, 100, 1, 1, 2, view).y
			_ = retina_page_width_px(600, 800, 2)
			_ = fit_width_zoom(900)
			_ = effective_render_dpi(72, 150, 2)
			_ = page_lod_width(300, 2)
			sink += clamp_scroll_x(10, 900, 500)
			d, _ := key_scroll_delta("space", true, 600)
			sink += d
			_, _ = key_page("pagedown", 3, 10)
			_ = clamp_zoom(77)
		}
	}
	testing.expect_value(t, guard.total_allocation_count, i64(0))
	testing.expect_value(t, len(guard.bad_free_array), 0)
	testing.expect(t, sink == sink)
	testing.expect(t, visible == snapshot)
	testing.expect_value(t, heightmap.revision(&hm), rev_small)
	testing.expect_value(t, heightmap.revision(&big), rev_big)
	testing.expect_value(t, heightmap.line_start(&hm, 3), start_small)
	testing.expect_value(t, heightmap.line_start(&big, 3_999_999_999), start_big)
}

@(test)
sparse_large_map_queries_use_overrides :: proc(t: ^testing.T) {
	big: heightmap.Heightmap
	heightmap.init(&big, 100)
	defer heightmap.destroy(&big)
	heightmap.set_line_count(&big, 4_000_000_000)
	heightmap.set_text_heights(&big, []heightmap.Text_Update{{17, 33}, {3_999_999_999, 50}})
	view := Bounds{0, 0, 500, 600}

	testing.expect_value(t, page_bounds_for(&big, 100, 0, 0, 17, view).height, f32(17))
	testing.expect_value(t, page_bounds_for(&big, 100, 0, 0, 3_999_999_999, view).height, f32(34))
	testing.expect_value(t, page_bounds_for(&big, 100, 0, 0, 18, view).height, f32(84))
	// A text height at or below the gap floors at 1.
	heightmap.set_text_heights(&big, []heightmap.Text_Update{{17, 10}})
	testing.expect_value(t, page_bounds_for(&big, 100, 0, 0, 17, view).height, f32(1))

	// Pages far below the first override are offset by exactly the override delta.
	low, high := scroll_limits(&big, 17, 19, 0)
	testing.expect(t, low > 0 && high >= low)
	testing.expect_value(t, high - low, f32(10 + 100))
}
