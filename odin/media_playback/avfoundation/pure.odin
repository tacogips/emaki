package avfoundation

// Plain-Odin policy for the AVFoundation provider: rational timestamps, grid
// sample selection, transform classification, rate rounding, path validation and
// BGRA to RGBA conversion. Nothing here touches the OS, so it is unit-tested
// without AVFoundation.

import mp ".."
import "core:math"
import "core:unicode/utf8"

// Rat is an exact rational num/den with den > 0.
Rat :: struct {
	num, den: i128,
}

CM_FLAG_VALID :: u32(1)
CM_FLAG_BAD :: u32(0x1C) // positive infinity | negative infinity | indefinite

@(private)
RAT_LIMIT :: i128(1) << 62

// cmtime_to_rat converts raw CMTime fields. Invalid, infinite, indefinite times
// and non-positive scales are rejected.
cmtime_to_rat :: proc(value: i64, scale: i32, flags: u32) -> (Rat, mp.Error) {
	if (flags & CM_FLAG_VALID) == 0 || (flags & CM_FLAG_BAD) != 0 || scale <= 0 {
		return {}, .Metadata
	}
	return Rat{i128(value), i128(scale)}, .None
}

@(private)
abs128 :: proc(x: i128) -> i128 {
	return -x if x < 0 else x
}

@(private)
gcd128 :: proc(a, b: i128) -> i128 {
	x, y := abs128(a), abs128(b)
	for y != 0 {
		x, y = y, x % y
	}
	return x
}

@(private)
reduce :: proc(r: Rat) -> Rat {
	g := gcd128(r.num, r.den)
	if g > 1 {
		return Rat{r.num / g, r.den / g}
	}
	return r
}

@(private)
rat_small :: proc(r: Rat) -> bool {
	return r.den > 0 && abs128(r.num) < RAT_LIMIT && r.den < RAT_LIMIT
}

// rat_cmp compares exactly by cross multiplication: -1, 0 or +1.
rat_cmp :: proc(a, b: Rat) -> int {
	l := a.num * b.den
	r := b.num * a.den
	if l < r {
		return -1
	}
	if l > r {
		return 1
	}
	return 0
}

rat_sub :: proc(a, b: Rat) -> (Rat, mp.Error) {
	if !rat_small(a) || !rat_small(b) {
		return {}, .Overflow
	}
	out := reduce(Rat{a.num * b.den - b.num * a.den, a.den * b.den})
	if !rat_small(out) {
		return {}, .Overflow
	}
	return out, .None
}

rat_add :: proc(a, b: Rat) -> (Rat, mp.Error) {
	if !rat_small(a) || !rat_small(b) {
		return {}, .Overflow
	}
	out := reduce(Rat{a.num * b.den + b.num * a.den, a.den * b.den})
	if !rat_small(out) {
		return {}, .Overflow
	}
	return out, .None
}

// rat_to_ms truncates a nonnegative rational to milliseconds.
rat_to_ms :: proc(r: Rat) -> (u64, mp.Error) {
	if r.num < 0 || r.den <= 0 {
		return 0, .Metadata
	}
	if !rat_small(r) {
		return 0, .Overflow
	}
	v := r.num * 1000 / r.den
	if v > i128(max(u64)) {
		return 0, .Overflow
	}
	return u64(v), .None
}

// ceil_slots is ceil(p * rate): the first slot whose time is at or after p.
ceil_slots :: proc(p: Rat, rate: u32) -> (u64, mp.Error) {
	if p.num < 0 || p.den <= 0 {
		return 0, .Discontinuity
	}
	if !rat_small(p) {
		return 0, .Overflow
	}
	v := (p.num * i128(rate) + p.den - 1) / p.den
	if v > i128(max(u64)) {
		return 0, .Overflow
	}
	return u64(v), .None
}

// Selector maps strictly ordered sample timestamps (normalized to the track
// start) onto output grid slots with constant storage. Slot s shows the latest
// sample whose time is <= s / rate and is held through gaps up to the next
// sample. Equal timestamps keep the later sample. The first sample must be
// exactly zero. Only slots >= start are reported.
Selector :: struct {
	rate:      u32,
	next:      u64, // next slot not yet reported
	have_held: bool,
	held:      Rat,
}

sel_init :: proc(rate: u32, start_slot: u64) -> Selector {
	return Selector{rate = rate, next = start_slot}
}

@(private)
sel_range :: proc(s: ^Selector, hi_time: Rat) -> (first, count: u64, err: mp.Error) {
	hi := ceil_slots(hi_time, s.rate) or_return
	lo := ceil_slots(s.held, s.rate) or_return
	if lo < s.next {
		lo = s.next
	}
	if hi > lo {
		count = hi - lo
		first = lo
		s.next = hi
	} else {
		first = lo
	}
	return first, count, .None
}

// sel_push feeds the next sample time and returns the slot run [first, first +
// count) shown by the previously held sample.
sel_push :: proc(s: ^Selector, pts: Rat) -> (first, count: u64, err: mp.Error) {
	if pts.den <= 0 {
		return 0, 0, .Metadata
	}
	if !rat_small(pts) {
		return 0, 0, .Overflow
	}
	if !s.have_held {
		if pts.num != 0 {
			return 0, 0, .Discontinuity
		}
		s.held = pts
		s.have_held = true
		return 0, 0, .None
	}
	if rat_cmp(pts, s.held) < 0 {
		return 0, 0, .Discontinuity
	}
	first, count, err = sel_range(s, pts)
	if err != .None {
		return 0, 0, err
	}
	s.held = pts
	return first, count, .None
}

// sel_finish closes the final held sample at its exclusive end time.
sel_finish :: proc(s: ^Selector, end: Rat) -> (first, count: u64, err: mp.Error) {
	if !s.have_held {
		return 0, 0, .None
	}
	if !rat_small(end) {
		return 0, 0, .Overflow
	}
	if rat_cmp(end, s.held) < 0 {
		return 0, 0, .Discontinuity
	}
	return sel_range(s, end)
}

Rotation :: enum u8 {
	R0,
	R90,
	R180,
	R270,
}

ROTATION_TOLERANCE :: 1e-5

@(private)
finite :: proc(x: f64) -> bool {
	return x == x && x - x == 0
}

@(private)
near :: proc(x, target: f64) -> bool {
	d := x - target
	if d < 0 {
		d = -d
	}
	return d <= ROTATION_TOLERANCE
}

// classify_transform requires finite coefficients and snaps (a, b, c, d) to one
// of the four orthogonal rotations. Shear, mirroring and other scales are
// Unsupported. Translation only has to be finite.
classify_transform :: proc(a, b, c, d, tx, ty: f64) -> (Rotation, mp.Error) {
	if !finite(a) || !finite(b) || !finite(c) || !finite(d) || !finite(tx) || !finite(ty) {
		return .R0, .Metadata
	}
	if near(a, 1) && near(b, 0) && near(c, 0) && near(d, 1) {
		return .R0, .None
	}
	if near(a, 0) && near(b, 1) && near(c, -1) && near(d, 0) {
		return .R90, .None
	}
	if near(a, -1) && near(b, 0) && near(c, 0) && near(d, -1) {
		return .R180, .None
	}
	if near(a, 0) && near(b, -1) && near(c, 1) && near(d, 0) {
		return .R270, .None
	}
	return .R0, .Unsupported
}

oriented_size :: proc(nw, nh: u32, rot: Rotation) -> (w, h: u32) {
	if rot == .R90 || rot == .R270 {
		return nh, nw
	}
	return nw, nh
}

// nominal_rate rounds a positive nominal rate to nearest, clamps to 1...30 and
// uses 30 for an absent (zero) rate. A valid explicit override wins.
nominal_rate :: proc(fps: f64, override: u32, has_override: bool) -> (u32, mp.Error) {
	if has_override {
		if override == 0 {
			return 0, .Metadata
		}
		return override, .None
	}
	if !finite(fps) || fps < 0 {
		return 0, .Metadata
	}
	if fps == 0 {
		return 30, .None
	}
	if fps >= 29.5 {
		return 30, .None
	}
	r := u32(math.floor(fps + 0.5))
	if r < 1 {
		r = 1
	}
	return r, .None
}

// validate_path accepts absolute UTF-8 local file paths only.
validate_path :: proc(p: string) -> mp.Error {
	if len(p) == 0 || len(p) > mp.MAX_PATH_BYTES {
		return .Path
	}
	if !utf8.valid_string(p) {
		return .Path
	}
	for i in 0 ..< len(p) {
		if p[i] == 0 {
			return .Path
		}
	}
	if p[0] != '/' {
		return .Path // relative paths and URL schemes
	}
	if len(p) >= 2 && p[1] == '/' {
		return .Path // network style //host/share
	}
	for i in 0 ..< len(p) - 2 {
		if p[i] == ':' && p[i + 1] == '/' && p[i + 2] == '/' {
			return .Path
		}
	}
	if has_suffix_fold(p, ".m3u8") || has_suffix_fold(p, ".m3u") {
		return .Unsupported
	}
	return .None
}

@(private)
has_suffix_fold :: proc(s, suffix: string) -> bool {
	if len(s) < len(suffix) {
		return false
	}
	off := len(s) - len(suffix)
	for i in 0 ..< len(suffix) {
		c := s[off + i]
		if c >= 'A' && c <= 'Z' {
			c += 'a' - 'A'
		}
		if c != suffix[i] {
			return false
		}
	}
	return true
}

// convert_frame scales the oriented image to (out_w, out_h) with nearest
// neighbour integer mapping, inverse-maps each pixel to native rows honouring
// stride padding and swizzles BGRA to opaque RGBA. dst must be exactly the
// packed output size.
convert_frame :: proc(
	src: []u8,
	nw, nh: u32,
	stride: int,
	rot: Rotation,
	out_w, out_h: u32,
	dst: []u8,
) -> mp.Error {
	if stride < 0 {
		return .Metadata
	}
	if e := mp.native_layout(u64(nw), u64(nh), u64(stride), u64(len(src))); e != .None {
		return e
	}
	_, total, le := mp.layout(out_w, out_h)
	if le != .None {
		return le
	}
	if len(dst) != total {
		return .Overflow
	}
	ow, oh := oriented_size(nw, nh, rot)
	di := 0
	for y in 0 ..< int(out_h) {
		oy := int(u64(y) * u64(oh) / u64(out_h))
		for x in 0 ..< int(out_w) {
			ox := int(u64(x) * u64(ow) / u64(out_w))
			nx, ny: int
			switch rot {
			case .R0:
				nx, ny = ox, oy
			case .R90:
				nx, ny = oy, int(nh) - 1 - ox
			case .R180:
				nx, ny = int(nw) - 1 - ox, int(nh) - 1 - oy
			case .R270:
				nx, ny = int(nw) - 1 - oy, ox
			}
			si := ny * stride + nx * 4
			dst[di] = src[si + 2]
			dst[di + 1] = src[si + 1]
			dst[di + 2] = src[si]
			dst[di + 3] = 255
			di += 4
		}
	}
	return .None
}

sample_end :: proc(pts, duration, video_end: Rat, rate: u32) -> (Rat, mp.Error) {
	if !rat_small(pts) {return {}, .Overflow}
	if duration.num > 0 && duration.den > 0 {return rat_add(pts, duration)}
	if rat_small(video_end) && rat_cmp(video_end, pts) > 0 {return video_end, .None}
	if rate == 0 {return {}, .Metadata}
	return rat_add(pts, {1, i128(rate)})
}
