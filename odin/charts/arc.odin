package charts

import "core:math"

DonutRingGeometry :: struct {
	center:       Point2,
	radius:       f32,
	stroke_width: f32,
}

CubicArcSegment :: struct {
	p0, c1, c2, p1: Point2,
}

// ArcCubics holds up to four cubic segments. Only the first count are observable.
ArcCubics :: struct {
	segments: [4]CubicArcSegment,
	count:    int,
}

ThresholdLevel :: enum u8 {
	Critical,
	Warning,
	Caution,
	Healthy,
}

ThresholdStops :: struct {
	critical_max, warning_max, caution_max: f32,
}

// f32 TAU and FRAC_PI_2 as Rust std::f32::consts.
@(private)
TAU_F32 := transmute(f32)u32(0x40C90FDB)
@(private)
FRAC_PI_2_F32 := transmute(f32)u32(0x3FC90FDB)

// compute_donut_ring_geometry mirrors the inscribed ring: stroke is clamped to
// [1, side*0.48] (non-finite falls back to 1; the upper bound wins when below 1).
compute_donut_ring_geometry :: proc(bounds: Rect2, stroke_width: f32) -> (geometry: DonutRingGeometry, ok: bool) {
	if !rect_valid(bounds) {
		return {}, false
	}

	side := f32_min(bounds.width, bounds.height)
	max_stroke := side * 0.48
	raw_stroke: f32 = 1.0
	if is_finite(stroke_width) {
		raw_stroke = stroke_width
	}
	effective_stroke := f32_min(f32_max(raw_stroke, 1.0), max_stroke)
	radius := (side - effective_stroke) * 0.5
	if !is_finite(radius) || radius <= 0 || !is_finite(effective_stroke) || effective_stroke <= 0 {
		return {}, false
	}

	return DonutRingGeometry {
			center = Point2{x = bounds.x + bounds.width * 0.5, y = bounds.y + bounds.height * 0.5},
			radius = radius,
			stroke_width = effective_stroke,
		},
		true
}

// donut_arc_cubics decomposes a clockwise arc (angle 0 at 12 o'clock) into
// 1..4 cubic Beziers. Invalid input gives count 0.
donut_arc_cubics :: proc(center: Point2, radius, start_angle_rad, sweep_rad: f32) -> ArcCubics {
	out: ArcCubics
	if !is_finite(center.x) ||
	   !is_finite(center.y) ||
	   !is_finite(radius) ||
	   radius <= 0 ||
	   !is_finite(start_angle_rad) ||
	   !is_finite(sweep_rad) ||
	   sweep_rad <= 0 {
		return out
	}

	sweep := f32_min(sweep_rad, TAU_F32)
	count := int(float_to_u64_sat(clamp_f32(math.ceil(sweep / FRAC_PI_2_F32), 1.0, 4.0)))
	dtheta := sweep / f32(count)
	four_thirds: f32 = 4.0
	four_thirds = four_thirds / 3.0
	k := four_thirds * c_tanf(dtheta * 0.25)

	for i in 0 ..< count {
		a0 := start_angle_rad + f32(i) * dtheta
		a1 := a0 + dtheta
		pair0 := c_sincosf(a0)
		sin0, cos0 := pair0.sin, pair0.cos
		pair1 := c_sincosf(a1)
		sin1, cos1 := pair1.sin, pair1.cos

		p0 := Point2 {
			x = center.x + radius * sin0,
			y = center.y - radius * cos0,
		}
		p1 := Point2 {
			x = center.x + radius * sin1,
			y = center.y - radius * cos1,
		}
		rk := radius * k
		c1 := Point2 {
			x = p0.x + rk * cos0,
			y = p0.y + rk * sin0,
		}
		c2 := Point2 {
			x = p1.x - rk * cos1,
			y = p1.y - rk * sin1,
		}
		out.segments[i] = CubicArcSegment {
			p0 = p0,
			c1 = c1,
			c2 = c2,
			p1 = p1,
		}
	}
	out.count = count
	return out
}

progress_to_sweep_rad :: proc(fraction: f32) -> f32 {
	return sanitize_fraction(fraction) * TAU_F32
}

is_full_circle :: proc(fraction: f32) -> bool {
	one: f32 = 1.0
	eps: f32 = 1e-4
	return sanitize_fraction(fraction) >= one - eps
}

default_threshold_stops :: proc() -> ThresholdStops {
	return ThresholdStops{critical_max = 15.0, warning_max = 35.0, caution_max = 65.0}
}

@(private)
sanitize_stop :: proc(value, fallback: f32) -> f32 {
	if is_finite(value) {
		return clamp_f32(value, 0, 100)
	}
	return fallback
}

// classify_threshold: Lean model classifyThreshold (proofs/Charts.lean).
// c, w, m are the running-maximum normalized stops (normalizeStops).
classify_threshold :: proc(percent: f32, stops: ThresholdStops) -> ThresholdLevel {
	defaults := default_threshold_stops()
	p := sanitize_percent(percent)
	c := sanitize_stop(stops.critical_max, defaults.critical_max)
	w := f32_max(sanitize_stop(stops.warning_max, defaults.warning_max), c)
	m := f32_max(sanitize_stop(stops.caution_max, defaults.caution_max), w)

	if p <= c {
		return .Critical
	} else if p <= w {
		return .Warning
	} else if p <= m {
		return .Caution
	}
	return .Healthy
}

// effective_health_percent: Lean model effectiveHealth (proofs/Charts.lean).
effective_health_percent :: proc(percent: f32, invert_for_used: bool) -> f32 {
	p := sanitize_percent(percent)
	if invert_for_used {
		return clamp_f32(100.0 - p, 0, 100)
	}
	return p
}
