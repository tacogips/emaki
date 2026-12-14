#+build darwin
package drawing_view

// Pure finite-domain arithmetic: input classification by bit tests, the half-open
// effective rectangle, projection, the grid index interval and checked integer sums and
// products. Nothing here touches Metal, Gekko or an allocator. Paint.lean proves the
// mathematical statements these routines implement over unbounded integers; rounding,
// guard correspondence and everything native are checked by tests.

import "core:math"
import d "../drawing"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"

// ---------------------------------------------------------------------------------------
// Bit classification. Never uses a float comparison to decide finiteness.
// ---------------------------------------------------------------------------------------

@(private)
Class :: enum u8 {
	Ok, // zero (either sign) or a normal finite value
	Nonfinite,
	Subnormal,
}

@(private)
class_f32 :: proc "contextless" (x: f32) -> Class {
	bits := transmute(u32)x
	exp := (bits >> 23) & 0xFF
	mant := bits & 0x7F_FFFF
	if exp == 0xFF {return .Nonfinite}
	if exp == 0 && mant != 0 {return .Subnormal}
	return .Ok
}

@(private)
class_f64 :: proc "contextless" (x: f64) -> Class {
	bits := transmute(u64)x
	exp := (bits >> 52) & 0x7FF
	mant := bits & 0xF_FFFF_FFFF_FFFF
	if exp == 0x7FF {return .Nonfinite}
	if exp == 0 && mant != 0 {return .Subnormal}
	return .Ok
}

// A consumed scalar: Bad_Input unless a normal finite value or a zero.
@(private)
check_f32 :: proc "contextless" (x: f32) -> Error {
	return .None if class_f32(x) == .Ok else .Bad_Input
}

@(private)
check_f64 :: proc "contextless" (x: f64) -> Error {
	return .None if class_f64(x) == .Ok else .Bad_Input
}

// A derived f64 intermediate: nonfinite or nonzero subnormal is Limit.
@(private)
derived_ok :: proc "contextless" (x: f64) -> bool {
	return class_f64(x) == .Ok
}

// A world or absolute coordinate: valid scalar within the 2^24 application bound.
@(private)
check_coord_f32 :: proc "contextless" (x: f32) -> Error {
	if e := check_f32(x); e != .None {return e}
	if f64(abs(x)) > MAX_ABS_COORD {return .Limit}
	return .None
}

@(private)
check_coord_f64 :: proc "contextless" (x: f64) -> Error {
	if e := check_f64(x); e != .None {return e}
	if abs(x) > MAX_ABS_COORD {return .Limit}
	return .None
}

// Straight channel in [0, 1]; NaN, infinity, subnormal and out of range are Bad_Input.
@(private)
check_color :: proc "contextless" (c: d.Rgba) -> Error {
	for v in c {
		if class_f32(v) != .Ok {return .Bad_Input}
		if !(v >= 0 && v <= 1) {return .Bad_Input}
	}
	return .None
}

// ---------------------------------------------------------------------------------------
// Checked integer arithmetic (the guards of `addOk` and `mulOk` in Paint.lean).
// ---------------------------------------------------------------------------------------

@(private)
add_ok :: proc "contextless" (a, b, cap: u64) -> (sum: u64, ok: bool) {
	if a > cap || b > cap - a {return 0, false}
	return a + b, true
}

@(private)
mul_ok :: proc "contextless" (a, b, cap: u64) -> (prod: u64, ok: bool) {
	if b != 0 && a > cap / b {return 0, false}
	return a * b, true
}

// ---------------------------------------------------------------------------------------
// Half-open rectangles in absolute logical points.
// ---------------------------------------------------------------------------------------

// [x0, x1) x [y0, y1) with x0 <= x1 and y0 <= y1 (zero area allowed).
@(private)
Box :: struct {
	x0, y0, x1, y1: f64,
}

@(private)
box_of :: proc "contextless" (r: metal.Rect) -> Box {
	return Box{r.x, r.y, r.x + r.width, r.y + r.height}
}

@(private)
box_intersect :: proc "contextless" (a, b: Box) -> Box {
	x0 := max(a.x0, b.x0)
	y0 := max(a.y0, b.y0)
	x1 := min(a.x1, b.x1)
	y1 := min(a.y1, b.y1)
	return Box{x0, y0, max(x0, x1), max(y0, y1)}
}

@(private)
box_empty :: proc "contextless" (b: Box) -> bool {
	return !(b.x1 > b.x0) || !(b.y1 > b.y0)
}

@(private)
box_rect :: proc "contextless" (b: Box) -> metal.Rect {
	return metal.Rect{b.x0, b.y0, b.x1 - b.x0, b.y1 - b.y0}
}

@(private)
validate_rect_scalars :: proc "contextless" (r: metal.Rect) -> Error {
	if e := check_f64(r.x); e != .None {return e}
	if e := check_f64(r.y); e != .None {return e}
	if e := check_f64(r.width); e != .None {return e}
	if e := check_f64(r.height); e != .None {return e}
	if r.width < 0 || r.height < 0 {return .Bad_Input}
	return .None
}

// Application ceiling (Limit) on every component and both far edges, after the scalars.
@(private)
validate_rect_limits :: proc "contextless" (r: metal.Rect) -> Error {
	if e := check_coord_f64(r.x); e != .None {return e}
	if e := check_coord_f64(r.y); e != .None {return e}
	if e := check_coord_f64(r.width); e != .None {return e}
	if e := check_coord_f64(r.height); e != .None {return e}
	if e := check_coord_f64(r.x + r.width); e != .None {return e}
	if e := check_coord_f64(r.y + r.height); e != .None {return e}
	return .None
}

// ---------------------------------------------------------------------------------------
// The validated geometry of one preparation.
// ---------------------------------------------------------------------------------------

@(private)
Geometry :: struct {
	origin: [2]f64, // viewport origin
	size:   [2]f64, // viewport extent
	pan:    [2]f64,
	zoom:   f64,
	scale:  [2]f64, // device pixels per logical point, per axis
	eff:    Box, // viewport ∩ clip ∩ logical target
	empty:  bool, // eff has no area
}

@(private)
validate_geometry :: proc "contextless" (in_: ^Prepare_Input) -> (g: Geometry, err: Error) {
	t := in_.target
	if t.pixels.x < 1 || t.pixels.y < 1 {return {}, .Bad_Input}
	for k in 0 ..< 2 {
		if e := check_f64(t.logical[k]); e != .None {return {}, e}
		if !(t.logical[k] > 0) {return {}, .Bad_Input}
	}
	cam := in_.camera
	if e := check_f32(cam.zoom); e != .None {return {}, e}
	if !(cam.zoom > 0) {return {}, .Bad_Input}
	if e := check_f32(cam.pan_x); e != .None {return {}, e}
	if e := check_f32(cam.pan_y); e != .None {return {}, e}
	if e := validate_rect_scalars(in_.viewport); e != .None {return {}, e}
	if e := validate_rect_scalars(in_.clip); e != .None {return {}, e}
	if e := validate_rect_limits(in_.viewport); e != .None {return {}, e}
	if e := validate_rect_limits(in_.clip); e != .None {return {}, e}

	// Application ceilings after every input is known to be a valid scalar.
	if t.pixels.x > MAX_PIXEL_AXIS || t.pixels.y > MAX_PIXEL_AXIS {return {}, .Limit}
	for k in 0 ..< 2 {
		if t.logical[k] < MIN_LOGICAL_AXIS || t.logical[k] > MAX_LOGICAL_AXIS {return {}, .Limit}
	}
	g.zoom = f64(cam.zoom)
	if g.zoom < MIN_ZOOM || g.zoom > MAX_ZOOM {return {}, .Limit}
	g.pan = {f64(cam.pan_x), f64(cam.pan_y)}
	if abs(g.pan.x) > MAX_ABS_COORD || abs(g.pan.y) > MAX_ABS_COORD {return {}, .Limit}
	g.scale = {f64(t.pixels.x) / t.logical.x, f64(t.pixels.y) / t.logical.y}
	for k in 0 ..< 2 {
		if !derived_ok(g.scale[k]) || g.scale[k] < MIN_SCALE || g.scale[k] > MAX_SCALE {return {}, .Limit}
	}
	g.origin = {in_.viewport.x, in_.viewport.y}
	g.size = {in_.viewport.width, in_.viewport.height}
	target_box := Box{0, 0, t.logical.x, t.logical.y}
	g.eff = box_intersect(box_intersect(box_of(in_.viewport), box_of(in_.clip)), target_box)
	g.empty = box_empty(g.eff)
	return g, .None
}

// viewport.origin + (p - pan) * zoom, promoted to f64 before any arithmetic.
@(private)
project :: proc "contextless" (g: ^Geometry, x, y: f64) -> [2]f64 {
	return {g.origin.x + (x - g.pan.x) * g.zoom, g.origin.y + (y - g.pan.y) * g.zoom}
}

// ---------------------------------------------------------------------------------------
// Grid.
// ---------------------------------------------------------------------------------------

// One axis of padded candidate indices [first, first + count). Candidate k is at local
// position phase + k * step. `lo`/`hi` bound the clipped local interval [lo, hi).
@(private)
Axis_Range :: struct {
	first, count: u64,
	phase, step:  f64,
}

// Euclidean remainder in [0, s) for finite a and positive finite s.
@(private)
euclid_mod :: proc "contextless" (a, s: f64) -> f64 {
	r := math.mod(a, s)
	if r < 0 {r += s}
	// -tiny + s can round up to s itself; the true remainder is then within one ulp of s.
	if !(r < s) {r = 0}
	return r
}

@(private)
grid_step :: proc "contextless" (zoom: f64) -> f64 {
	return max(24.0 * zoom, 8.0)
}

// Candidate interval for one axis. `extent` is the viewport size on the axis and
// [lo, hi) the clipped local interval, 0 <= lo < hi <= extent. The interval holds every
// k >= 0 with lo - dot < phase + k*step < hi, padded by one index on each side (bounded
// below by zero). Results are guarded before any conversion to an integer.
@(private)
grid_axis :: proc "contextless" (pan, zoom, lo, hi: f64) -> (r: Axis_Range, err: Error) {
	step := grid_step(zoom)
	r.step = step
	r.phase = euclid_mod(-pan * zoom, step)
	if !(hi > lo) {return r, .None}
	if !derived_ok(r.phase) || !derived_ok(step) {return r, .Limit}
	kmin_f := math.floor((lo - GRID_DOT - r.phase) / step) + 1
	kmax_f := math.ceil((hi - r.phase) / step)
	if !derived_ok(kmin_f) || !derived_ok(kmax_f) || abs(kmin_f) > 1e15 || abs(kmax_f) > 1e15 {
		return r, .Limit
	}
	kmin := max(kmin_f, 0)
	kmax := max(kmax_f, 0) // exclusive
	// Pad: one index below (not under zero) and one above.
	first := max(kmin - 1, 0)
	last := kmax + 1
	if last < first {last = first}
	r.first = u64(first)
	r.count = u64(last - first)
	return r, .None
}

// Strict overlap and extent recheck of one candidate (the padded interval is only a
// superset). `p` is the local position phase + k * step.
@(private)
grid_hit :: proc "contextless" (p, lo, hi, extent: f64) -> bool {
	return p > lo - GRID_DOT && p < hi && p < extent
}

// ---------------------------------------------------------------------------------------
// Effective stroke width.
// ---------------------------------------------------------------------------------------

// max(1, width * zoom) in logical points. Restored finite negative widths take the floor.
@(private)
stroke_width_of :: proc "contextless" (width: f32, zoom: f64) -> f64 {
	return max(1.0, f64(width) * zoom)
}

// True when the physical extent of `w` logical points stays within the path ceiling.
@(private)
width_ok :: proc "contextless" (g: ^Geometry, w: f64) -> bool {
	return derived_ok(w) && w * g.scale.x <= MAX_PHYSICAL_COORD && w * g.scale.y <= MAX_PHYSICAL_COORD
}

// True when the projected absolute logical point stays within the physical ceiling.
@(private)
phys_ok :: proc "contextless" (g: ^Geometry, p: [2]f64) -> bool {
	if !derived_ok(p.x) || !derived_ok(p.y) {return false}
	return abs(p.x * g.scale.x) <= MAX_PHYSICAL_COORD && abs(p.y * g.scale.y) <= MAX_PHYSICAL_COORD
}

// ---------------------------------------------------------------------------------------
// Error mapping.
// ---------------------------------------------------------------------------------------

@(private)
paths_error :: proc "contextless" (e: paths.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Not_Ready:
		return .Not_Ready
	case .Limit:
		return .Limit
	case .Allocation:
		return .Allocation
	case .Metal:
		return .Metal
	case .Bad_Input, .Unsupported_Target, .Already_Initialized:
		return .Paths
	}
	return .Paths
}
