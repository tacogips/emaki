#+test
package page

import "core:testing"

// Special values built from bit patterns at run time (no constant folding).
nan64 :: proc() -> f64 {
	bits: u64 = 0x7FF8000000000000
	return transmute(f64)bits
}

inf64 :: proc() -> f64 {
	bits: u64 = 0x7FF0000000000000
	return transmute(f64)bits
}

nan32 :: proc() -> f32 {
	bits: u32 = 0x7FC00000
	return transmute(f32)bits
}

inf32 :: proc() -> f32 {
	bits: u32 = 0x7F800000
	return transmute(f32)bits
}

@(test)
test_format_literals :: proc(t: ^testing.T) {
	buf: [6]u8
	testing.expect_value(t, norm_format(0, &buf), "0.0000")
	testing.expect_value(t, norm_format(5, &buf), "0.0005")
	testing.expect_value(t, norm_format(1234, &buf), "0.1234")
	testing.expect_value(t, norm_format(10000, &buf), "1.0000")
	testing.expect_value(t, norm_format(65535, &buf), "6.5535")
}

@(test)
test_format_roundtrip_all :: proc(t: ^testing.T) {
	for v in 0 ..= 10000 {
		buf: [6]u8
		s := norm_format(u16(v), &buf)
		f, ok := parse_decimal_f64(s)
		testing.expectf(t, ok, "parse %s", s)
		r, err := norm_rect_from_unit(f, 0, f, 1)
		testing.expect_value(t, err, Coord_Error.None)
		testing.expectf(t, int(r.x0) == v && int(r.x1) == v, "%s -> %v", s, r)
	}
}

@(test)
test_quantize_and_rejects :: proc(t: ^testing.T) {
	r, err := norm_rect_from_unit(0.00074, 0.1, 0.00074, 0.2)
	testing.expect_value(t, err, Coord_Error.None)
	testing.expect_value(t, r.x0, u16(7))
	testing.expect_value(t, r.x1, u16(8))
	testing.expect_value(t, r.y0, u16(1000))
	testing.expect_value(t, r.y1, u16(2000))

	// Equality is legal and snaps.
	r, err = norm_rect_from_unit(0.5, 0.5, 0.5, 0.5)
	testing.expect_value(t, err, Coord_Error.None)
	testing.expect_value(t, r, Norm_Rect{5000, 5000, 5000, 5000})

	_, err = norm_rect_from_unit(-0.0001, 0, 1, 1)
	testing.expect_value(t, err, Coord_Error.Out_Of_Unit)
	_, err = norm_rect_from_unit(0, 0, 1.00001, 1)
	testing.expect_value(t, err, Coord_Error.Out_Of_Unit)
	_, err = norm_rect_from_unit(nan64(), 0, 1, 1)
	testing.expect_value(t, err, Coord_Error.Non_Finite)
	_, err = norm_rect_from_unit(0, 0, inf64(), 1)
	testing.expect_value(t, err, Coord_Error.Non_Finite)
	_, err = norm_rect_from_unit(0.6, 0, 0.5, 1)
	testing.expect_value(t, err, Coord_Error.Reversed)
	_, err = norm_rect_from_unit(0, 0.6, 1, 0.5)
	testing.expect_value(t, err, Coord_Error.Reversed)
}

@(test)
test_rect_predicates_and_bbox :: proc(t: ^testing.T) {
	testing.expect(t, norm_rect_is_well_formed(Norm_Rect{0, 0, 10000, 10000}))
	testing.expect(t, norm_rect_is_well_formed(Norm_Rect{5, 5, 5, 5}))
	testing.expect(t, !norm_rect_is_well_formed(Norm_Rect{6, 0, 5, 1}))
	testing.expect(t, !norm_rect_is_well_formed(Norm_Rect{0, 0, 10001, 1}))
	testing.expect(t, !norm_rect_has_area(Norm_Rect{5, 5, 5, 9}))
	testing.expect(t, !norm_rect_has_area(Norm_Rect{5, 5, 9, 5}))
	testing.expect(t, norm_rect_has_area(Norm_Rect{0, 0, 1, 1}))
	testing.expect(t, !norm_rect_has_area(Norm_Rect{0, 0, 10001, 1}))

	_, ok := norm_bounding_box(nil)
	testing.expect(t, !ok)
	pts := [3]Norm_Pt{{5, 70}, {9, 2}, {1, 40}}
	box: Norm_Rect
	box, ok = norm_bounding_box(pts[:])
	testing.expect(t, ok)
	testing.expect_value(t, box, Norm_Rect{1, 2, 9, 70})
	// No clamping.
	big := [2]Norm_Pt{{65535, 0}, {0, 65535}}
	box, ok = norm_bounding_box(big[:])
	testing.expect(t, ok)
	testing.expect_value(t, box, Norm_Rect{0, 0, 65535, 65535})
}

@(test)
test_projection_boundaries :: proc(t: ^testing.T) {
	for d in u32(120) ..= 4000 {
		px := norm_rect_to_px(Norm_Rect{1, 1, 2, 2}, d, d)
		testing.expectf(t, px.x0 == 0 && px.x1 == 1 && px.y0 == 0 && px.y1 == 1, "d=%d %v", d, px)
		testing.expect(t, px.x0 < px.x1 && px.y0 < px.y1)
	}
	full := norm_rect_to_px(Norm_Rect{0, 0, 10000, 10000}, 120, 160)
	testing.expect_value(t, full, Px_Rect{0, 0, 120, 160})
	// Zero extent maps to zero.
	z := norm_rect_to_px(Norm_Rect{0, 0, 10000, 10000}, 0, 0)
	testing.expect_value(t, z, Px_Rect{})
}

oracle_low :: proc(a: u16, d: u32) -> u32 {
	n := u128(a) * u128(d)
	return u32((n / 10000) & 0xFFFF_FFFF)
}

oracle_high :: proc(b: u16, d: u32) -> u32 {
	n := u128(b) * u128(d)
	q := n / 10000
	if n % 10000 != 0 {
		q += 1
	}
	if q > u128(d) {
		q = u128(d)
	}
	return u32(q)
}

expect_px_matches_oracle :: proc(t: ^testing.T, r: Norm_Rect, w, h: u32, label: string) {
	got := norm_rect_to_px(r, w, h)
	want := Px_Rect{oracle_low(r.x0, w), oracle_low(r.y0, h), oracle_high(r.x1, w), oracle_high(r.y1, h)}
	testing.expectf(t, got == want, "%s: %v at %dx%d got %v want %v", label, r, w, h, got, want)
}

// 260 cases from the recorded seed: three full, three degenerate at (a,b), each trio at
// square sizes 1, 120, 4000; then ordered (a,c) x (b,d) with independent widths and heights.
@(test)
test_projection_differential_260 :: proc(t: ^testing.T) {
	seed: u64 = 0x0123456789abcdef
	sizes := [3]u32{1, 120, 4000}
	checked := 0
	for i in 0 ..< 260 {
		a := u16(xorshift(&seed) % 10001)
		b := u16(xorshift(&seed) % 10001)
		c := u16(xorshift(&seed) % 10001)
		d := u16(xorshift(&seed) % 10001)
		r: Norm_Rect
		w, h: u32
		switch {
		case i < 3:
			r = Norm_Rect{0, 0, 10000, 10000}
			w = sizes[i]
			h = sizes[i]
		case i < 6:
			r = Norm_Rect{a, b, a, b}
			w = sizes[i - 3]
			h = sizes[i - 3]
		case:
			r = Norm_Rect{min(a, c), min(b, d), max(a, c), max(b, d)}
			w = u32(xorshift(&seed) % 4000) + 1
			h = u32(xorshift(&seed) % 4000) + 1
		}
		expect_px_matches_oracle(t, r, w, h, "seed")
		if norm_rect_is_well_formed(r) {
			px := norm_rect_to_px(r, w, h)
			testing.expect(t, px.x0 <= px.x1 && px.y0 <= px.y1 && px.x1 <= w && px.y1 <= h)
			if norm_rect_has_area(r) {
				testing.expect(t, px.x0 < px.x1 && px.y0 < px.y1)
			}
		}
		checked += 1
	}
	testing.expect_value(t, checked, 260)
}

@(test)
test_projection_extremes :: proc(t: ^testing.T) {
	rects := [?]Norm_Rect {
		{0, 0, 0, 0},
		{0, 0, 10000, 10000},
		{1, 1, 9999, 9999},
		{3333, 3333, 6667, 6667},
		{10000, 10000, 10000, 10000},
		{65535, 65535, 65535, 65535}, // malformed raw maxima
		{20000, 1, 65535, 2},
	}
	extents := [?]u32{0, 1, 2, 3, 9999, 10000, 10001, 4294967295, 4294967294, 2147483648}
	for r in rects {
		for w in extents {
			for h in extents {
				expect_px_matches_oracle(t, r, w, h, "extreme")
			}
		}
	}
	// Raw maxima: the low edge keeps the low 32 bits; the high edge is clamped to the extent.
	px := norm_rect_to_px(Norm_Rect{65535, 65535, 65535, 65535}, 4294967295, 4294967295)
	testing.expect_value(t, px.x1, u32(4294967295))
	testing.expect_value(t, px.x0, oracle_low(65535, 4294967295))
	// Off-grid degenerate edges: low floors, high ceils, so the span is one pixel wide.
	off := norm_rect_to_px(Norm_Rect{5, 5, 5, 5}, 3, 3)
	testing.expect_value(t, off, Px_Rect{0, 0, 1, 1})
}

@(test)
test_local_points :: proc(t: ^testing.T) {
	testing.expect_value(t, norm_pt_from_local(50, 25, 100, 100), Norm_Pt{5000, 2500})
	testing.expect_value(t, norm_pt_from_local(0, 0, 100, 100), Norm_Pt{0, 0})
	testing.expect_value(t, norm_pt_from_local(100, 100, 100, 100), Norm_Pt{10000, 10000})
	// Clamped.
	testing.expect_value(t, norm_pt_from_local(250, -5, 100, 100), Norm_Pt{10000, 0})
	// Zero, negative and nonfinite sizes or positions give zero for that axis.
	testing.expect_value(t, norm_pt_from_local(50, 50, 0, 100), Norm_Pt{0, 5000})
	testing.expect_value(t, norm_pt_from_local(50, 50, 100, -1), Norm_Pt{5000, 0})
	testing.expect_value(t, norm_pt_from_local(nan32(), 50, 100, 100), Norm_Pt{0, 5000})
	testing.expect_value(t, norm_pt_from_local(50, inf32(), 100, 100), Norm_Pt{5000, 0})
	testing.expect_value(t, norm_pt_from_local(50, 50, inf32(), nan32()), Norm_Pt{0, 0})
	// Finite division overflowing to infinity is clamped before integer conversion.
	testing.expect_value(t, norm_pt_from_local(3e38, -3e38, 1e-30, 1e-30), Norm_Pt{10000, 0})
}

@(test)
test_decimal_syntax :: proc(t: ^testing.T) {
	good := [?]string{"0", "1", "+1", "-0", ".5", "1.", "5e-1", "5E+0", "+.1e1", "00.50", "1e-400", "0.1234567890123456789"}
	for s in good {
		_, ok := parse_decimal_f64(s)
		testing.expectf(t, ok, "should accept %q", s)
	}
	bad := [?]string{"", ".", "+", "-", "e1", "1e", "1e+", "0x1p-1", "0x10", "1_0", " 1", "1 ", "inf", "nan", "infinity", "1e999", "--1", "1.5.5", "1,5", "1f"}
	for s in bad {
		_, ok := parse_decimal_f64(s)
		testing.expectf(t, !ok, "should reject %q", s)
	}
	v, ok := parse_decimal_f64("-0.0")
	testing.expect(t, ok)
	testing.expect_value(t, v, 0.0)
	v, ok = parse_decimal_f64("1e-400")
	testing.expect(t, ok)
	testing.expect_value(t, v, 0.0)
	v, ok = parse_decimal_f64(".5")
	testing.expect(t, ok)
	testing.expect_value(t, v, 0.5)
}
