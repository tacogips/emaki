#+test
package avfoundation

import mp ".."
import "core:testing"

@(test)
test_rotation_tolerance :: proc(t: ^testing.T) {
	r, e := classify_transform(1, 0, 0, 1, 0, 0)
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, r, Rotation.R0)
	r, e = classify_transform(0, 1, -1, 0, 60, 0)
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, r, Rotation.R90)
	r, e = classify_transform(-1, 0, 0, -1, 100, 60)
	testing.expect_value(t, r, Rotation.R180)
	r, e = classify_transform(0, -1, 1, 0, 0, 100)
	testing.expect_value(t, r, Rotation.R270)
	// Noise inside the 1e-5 tolerance snaps; noise outside is rejected.
	r, e = classify_transform(1 + 5e-6, -5e-6, 5e-6, 1 - 5e-6, 0, 0)
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, r, Rotation.R0)
	r, e = classify_transform(0 + 4e-6, 1 - 4e-6, -1 + 4e-6, 4e-6, 0, 0)
	testing.expect_value(t, r, Rotation.R90)
	_, e = classify_transform(1 + 3e-5, 0, 0, 1, 0, 0)
	testing.expect_value(t, e, mp.Error.Unsupported)
	_, e = classify_transform(0, 1 + 2e-5, -1, 0, 0, 0)
	testing.expect_value(t, e, mp.Error.Unsupported)
	// Nonfinite coefficients and translation fail as metadata.
	zero := f64(0)
	nan := zero / zero
	_, e = classify_transform(nan, 0, 0, 1, 0, 0)
	testing.expect_value(t, e, mp.Error.Metadata)
	_, e = classify_transform(1, 0, 0, 1, 1 / zero, 0)
	testing.expect_value(t, e, mp.Error.Metadata)
}

@(test)
test_transform_mirror_rejected :: proc(t: ^testing.T) {
	mirrors := [?][4]f64{{-1, 0, 0, 1}, {1, 0, 0, -1}, {0, 1, 1, 0}, {0, -1, -1, 0}, {1, 1, 0, 1}, {2, 0, 0, 2}}
	for m in mirrors {
		_, e := classify_transform(m[0], m[1], m[2], m[3], 0, 0)
		testing.expect_value(t, e, mp.Error.Unsupported)
	}
}

@(test)
test_first_pts_nonzero_rejected :: proc(t: ^testing.T) {
	// +1 and -1 tick at 90 kHz are both below one millisecond and still rejected.
	for v in ([?]i128{1, -1, 90, 3000}) {
		s := sel_init(10, 0)
		_, _, e := sel_push(&s, Rat{v, 90000})
		testing.expect_value(t, e, mp.Error.Discontinuity)
	}
	s := sel_init(10, 0)
	_, _, e := sel_push(&s, Rat{0, 90000})
	testing.expect_value(t, e, mp.Error.None)
	// Backward timestamps are rejected.
	_, _, e = sel_push(&s, Rat{9000, 90000})
	testing.expect_value(t, e, mp.Error.None)
	_, _, e = sel_push(&s, Rat{8999, 90000})
	testing.expect_value(t, e, mp.Error.Discontinuity)
	// An empty stream has no first-sample constraint.
	s2 := sel_init(10, 0)
	f, c, e2 := sel_finish(&s2, Rat{1, 10})
	testing.expect_value(t, e2, mp.Error.None)
	testing.expect_value(t, c, u64(0))
	_ = f
}

@(test)
test_vfr_selection_a_a_b :: proc(t: ^testing.T) {
	s := sel_init(10, 0)
	f, c, e := sel_push(&s, Rat{0, 1000})
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, c, u64(0))
	// Sample B arrives at 140 ms: A covers slots 0 and 1.
	f, c, e = sel_push(&s, Rat{140, 1000})
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, f, u64(0))
	testing.expect_value(t, c, u64(2))
	// Sample C at 900 ms: B covers slots 2 through 8.
	f, c, e = sel_push(&s, Rat{900, 1000})
	testing.expect_value(t, f, u64(2))
	testing.expect_value(t, c, u64(7))
	// Final duration 100 ms: C covers slot 9 only.
	f, c, e = sel_finish(&s, Rat{1000, 1000})
	testing.expect_value(t, f, u64(9))
	testing.expect_value(t, c, u64(1))
}

@(test)
test_vfr_hold_gap :: proc(t: ^testing.T) {
	s := sel_init(10, 0)
	_, _, _ = sel_push(&s, Rat{0, 1000})
	f, c, e := sel_push(&s, Rat{100, 1000})
	testing.expect_value(t, f, u64(0))
	testing.expect_value(t, c, u64(1))
	f, c, e = sel_push(&s, Rat{900, 1000})
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, f, u64(1))
	testing.expect_value(t, c, u64(8)) // held through 800 ms
	f, c, e = sel_finish(&s, Rat{900, 1000}) // zero-length end: nothing more
	testing.expect_value(t, c, u64(0))

	// Equal timestamps keep the last sample; the earlier one covers nothing.
	d := sel_init(10, 0)
	_, _, _ = sel_push(&d, Rat{0, 1000})
	f, c, e = sel_push(&d, Rat{0, 1000})
	testing.expect_value(t, c, u64(0))
	f, c, e = sel_push(&d, Rat{100, 1000})
	testing.expect_value(t, f, u64(0))
	testing.expect_value(t, c, u64(1))

	// A seek start hides earlier slots without storing them.
	k := sel_init(10, 5)
	_, _, _ = sel_push(&k, Rat{0, 1000})
	f, c, e = sel_push(&k, Rat{300, 1000})
	testing.expect_value(t, c, u64(0))
	f, c, e = sel_push(&k, Rat{1000, 1000})
	testing.expect_value(t, f, u64(5))
	testing.expect_value(t, c, u64(5))
}

@(test)
test_rate_rounding :: proc(t: ^testing.T) {
	cases := [?]struct {
		fps:  f64,
		want: u32,
	}{{29.97, 30}, {24, 24}, {23.976, 24}, {10, 10}, {0.4, 1}, {0.6, 1}, {1.5, 2}, {60, 30}, {1000, 30}, {0, 30}}
	for c in cases {
		r, e := nominal_rate(c.fps, 0, false)
		testing.expect_value(t, e, mp.Error.None)
		testing.expect_value(t, r, c.want)
	}
	zero := f64(0)
	nan := zero / zero
	_, e := nominal_rate(nan, 0, false)
	testing.expect_value(t, e, mp.Error.Metadata)
	_, e = nominal_rate(-1, 0, false)
	testing.expect_value(t, e, mp.Error.Metadata)
	r, e2 := nominal_rate(24, 7, true)
	testing.expect_value(t, e2, mp.Error.None)
	testing.expect_value(t, r, u32(7))
	_, e = nominal_rate(24, 0, true)
	testing.expect_value(t, e, mp.Error.Metadata)
}

@(test)
test_path_rejection :: proc(t: ^testing.T) {
	testing.expect_value(t, validate_path("/tmp/run/a.mov"), mp.Error.None)
	bad := [?]string {
		"",
		"relative.mov",
		"./a.mov",
		"http://example.com/a.mov",
		"file:///tmp/a.mov",
		"//host/share/a.mov",
		"/tmp/a://b.mov",
		"/tmp/a\x00b.mov",
		"\xff/tmp/a.mov",
	}
	for p in bad {
		testing.expect_value(t, validate_path(p), mp.Error.Path)
	}
	testing.expect_value(t, validate_path("/tmp/list.M3U8"), mp.Error.Unsupported)
	testing.expect_value(t, validate_path("/tmp/list.m3u"), mp.Error.Unsupported)
	long := make([]u8, mp.MAX_PATH_BYTES + 1)
	defer delete(long)
	for i in 0 ..< len(long) {
		long[i] = 'a'
	}
	long[0] = '/'
	testing.expect_value(t, validate_path(string(long)), mp.Error.Path)
}

// 2x2 BGRA image with one padding pixel per row (stride 12).
// native (x,y): (0,0) B=1 G=2 R=3; (1,0) B=4 G=5 R=6; (0,1) B=7 G=8 R=9; (1,1) B=10 G=11 R=12
@(private = "file")
padded_src :: proc() -> [20]u8 {
	return [20]u8 {
		1, 2, 3, 200, 4, 5, 6, 201, 99, 99, 99, 99,
		7, 8, 9, 202, 10, 11, 12, 203,
	}
}

@(test)
test_convert_padded_rows :: proc(t: ^testing.T) {
	src := padded_src()
	dst: [16]u8
	e := convert_frame(src[:], 2, 2, 12, .R0, 2, 2, dst[:])
	testing.expect_value(t, e, mp.Error.None)
	want := [16]u8{3, 2, 1, 255, 6, 5, 4, 255, 9, 8, 7, 255, 12, 11, 10, 255}
	testing.expect_value(t, dst, want)

	// Rotating 90 degrees clockwise puts native bottom-left at the oriented top-left.
	e = convert_frame(src[:], 2, 2, 12, .R90, 2, 2, dst[:])
	testing.expect_value(t, e, mp.Error.None)
	want90 := [16]u8{9, 8, 7, 255, 3, 2, 1, 255, 12, 11, 10, 255, 6, 5, 4, 255}
	testing.expect_value(t, dst, want90)

	e = convert_frame(src[:], 2, 2, 12, .R180, 2, 2, dst[:])
	want180 := [16]u8{12, 11, 10, 255, 9, 8, 7, 255, 6, 5, 4, 255, 3, 2, 1, 255}
	testing.expect_value(t, dst, want180)

	e = convert_frame(src[:], 2, 2, 12, .R270, 2, 2, dst[:])
	want270 := [16]u8{6, 5, 4, 255, 12, 11, 10, 255, 3, 2, 1, 255, 9, 8, 7, 255}
	testing.expect_value(t, dst, want270)

	// The padding bytes are never read as pixels, and alpha is forced opaque.
	for i := 3; i < len(dst); i += 4 {
		testing.expect_value(t, dst[i], u8(255))
	}
}

@(test)
test_scale_nearest :: proc(t: ^testing.T) {
	// 4x2 native, one pixel marker per column: B = column index + 1.
	src: [32]u8
	for y in 0 ..< 2 {
		for x in 0 ..< 4 {
			p := y * 16 + x * 4
			src[p] = u8(x + 1)
			src[p + 1] = u8(10 * y)
			src[p + 2] = 50
			src[p + 3] = 7
		}
	}
	dst: [8]u8 // 2x1
	e := convert_frame(src[:], 4, 2, 16, .R0, 2, 1, dst[:])
	testing.expect_value(t, e, mp.Error.None)
	// x -> floor(x * 4 / 2) = 0, 2; y -> 0.
	testing.expect_value(t, dst, [8]u8{50, 0, 1, 255, 50, 0, 3, 255})

	big: [32]u8 // 8x1
	e = convert_frame(src[:], 4, 2, 16, .R0, 8, 1, big[:])
	testing.expect_value(t, e, mp.Error.None)
	// Upscaling repeats each source column twice: floor(x * 4 / 8).
	for x in 0 ..< 8 {
		testing.expect_value(t, big[x * 4 + 2], u8(x / 2 + 1))
	}
	// Wrong destination length is rejected before writing.
	e = convert_frame(src[:], 4, 2, 16, .R0, 8, 1, big[:8])
	testing.expect_value(t, e, mp.Error.Overflow)
}

@(test)
test_cmtime_checked :: proc(t: ^testing.T) {
	r, e := cmtime_to_rat(1001, 30000, CM_FLAG_VALID)
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, r, Rat{1001, 30000})
	_, e = cmtime_to_rat(1, 600, 0) // invalid flag
	testing.expect_value(t, e, mp.Error.Metadata)
	_, e = cmtime_to_rat(1, 600, CM_FLAG_VALID | 4) // positive infinity
	testing.expect_value(t, e, mp.Error.Metadata)
	_, e = cmtime_to_rat(1, 600, CM_FLAG_VALID | 8) // negative infinity
	testing.expect_value(t, e, mp.Error.Metadata)
	_, e = cmtime_to_rat(1, 600, CM_FLAG_VALID | 16) // indefinite
	testing.expect_value(t, e, mp.Error.Metadata)
	_, e = cmtime_to_rat(1, 0, CM_FLAG_VALID)
	testing.expect_value(t, e, mp.Error.Metadata)
	_, e = cmtime_to_rat(1, -600, CM_FLAG_VALID)
	testing.expect_value(t, e, mp.Error.Metadata)

	// Exact cross multiplication distinguishes values equal after truncation.
	a := Rat{1, 3}
	b := Rat{333, 1000}
	testing.expect_value(t, rat_cmp(a, b), 1)
	testing.expect_value(t, rat_cmp(Rat{2, 6}, a), 0)
	ms, me := rat_to_ms(Rat{1, 3})
	testing.expect_value(t, me, mp.Error.None)
	testing.expect_value(t, ms, u64(333))
	_, me = rat_to_ms(Rat{-1, 3})
	testing.expect_value(t, me, mp.Error.Metadata)
	// Operands beyond the checked range overflow instead of wrapping.
	huge := Rat{i128(1) << 80, 1}
	_, se := rat_sub(huge, Rat{0, 1})
	testing.expect_value(t, se, mp.Error.Overflow)
	_, ce := ceil_slots(huge, 30)
	testing.expect_value(t, ce, mp.Error.Overflow)
	d, de := rat_sub(Rat{90001, 90000}, Rat{1, 90000})
	testing.expect_value(t, de, mp.Error.None)
	testing.expect_value(t, d, Rat{1, 1})
}

@(test)
test_native_layout_bounds :: proc(t: ^testing.T) {
	// Exact fit: (h-1)*stride + 4w bytes.
	testing.expect_value(t, mp.native_layout(2, 2, 12, 20), mp.Error.None)
	// One byte short.
	testing.expect_value(t, mp.native_layout(2, 2, 12, 19), mp.Error.Truncated)
	// Stride smaller than a row.
	testing.expect_value(t, mp.native_layout(2, 2, 7, 100), mp.Error.Metadata)
	// Products beyond u64 do not wrap.
	testing.expect_value(t, mp.native_layout(1 << 31, 1 << 31, 1 << 40, max(u64)), mp.Error.Truncated)
	// convert_frame refuses a short source before any indexing.
	src := padded_src()
	dst: [16]u8
	testing.expect_value(t, convert_frame(src[:19], 2, 2, 12, .R0, 2, 2, dst[:]), mp.Error.Truncated)
	testing.expect_value(t, convert_frame(src[:], 0, 2, 12, .R0, 2, 2, dst[:]), mp.Error.Metadata)
}

@(test)
test_rational_overflow_checked :: proc(t: ^testing.T) {
	// Large coprime timescales: inputs are small, the reduced results are not.
	a := Rat{(1 << 61) - 1, 2147483647}
	b := Rat{1, 2147483629}
	_, e1 := rat_sub(a, b)
	testing.expect_value(t, e1, mp.Error.Overflow)
	_, e2 := rat_add(a, b)
	testing.expect_value(t, e2, mp.Error.Overflow)
	// Small coprime inputs with a small result still succeed exactly.
	r, e3 := rat_add(Rat{1, 3}, Rat{1, 6})
	testing.expect_value(t, e3, mp.Error.None)
	testing.expect_value(t, r, Rat{1, 2})
	// Selector refuses oversized timestamps before any cross multiplication.
	s := sel_init(10, 0)
	_, _, e4 := sel_push(&s, Rat{0, 1})
	testing.expect_value(t, e4, mp.Error.None)
	_, _, e5 := sel_push(&s, Rat{RAT_LIMIT, 1})
	testing.expect_value(t, e5, mp.Error.Overflow)
	_, _, e6 := sel_push(&s, Rat{1, RAT_LIMIT})
	testing.expect_value(t, e6, mp.Error.Overflow)
	_, _, e7 := sel_finish(&s, Rat{RAT_LIMIT, 7})
	testing.expect_value(t, e7, mp.Error.Overflow)
}
