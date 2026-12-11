//! Donut ring arc geometry (cubic Bezier decomposition) and monotonic
//! threshold classification.

use std::f32::consts::{FRAC_PI_2, TAU};

use super::{Point2, Rect2, sanitize_fraction, sanitize_percent};

/// Resolved circle center, stroke radius, and clamped stroke width for a donut ring.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct DonutRingGeometry {
    pub center: Point2,
    pub radius: f32,
    pub stroke_width: f32,
}

/// A cubic Bezier segment approximating a circular arc.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct CubicArcSegment {
    pub p0: Point2,
    pub c1: Point2,
    pub c2: Point2,
    pub p1: Point2,
}

/// Computes the inscribed donut ring geometry for `bounds` and `stroke_width`.
///
/// Clamps `stroke_width` into `1.0..=(side * 0.48)` (non-finite falls back to `1.0`)
/// and returns `None` if `bounds` is non-finite/non-positive or the resulting radius is `<= 0.0`.
#[must_use]
pub fn compute_donut_ring_geometry(bounds: Rect2, stroke_width: f32) -> Option<DonutRingGeometry> {
    if !bounds.x.is_finite()
        || !bounds.y.is_finite()
        || !bounds.width.is_finite()
        || !bounds.height.is_finite()
        || bounds.width <= 0.0
        || bounds.height <= 0.0
    {
        return None;
    }

    let side = bounds.width.min(bounds.height);
    let max_stroke = side * 0.48;
    let raw_stroke = if stroke_width.is_finite() {
        stroke_width
    } else {
        1.0
    };
    let effective_stroke = raw_stroke.max(1.0).min(max_stroke);
    let radius = (side - effective_stroke) * 0.5;
    if !radius.is_finite()
        || radius <= 0.0
        || !effective_stroke.is_finite()
        || effective_stroke <= 0.0
    {
        return None;
    }

    Some(DonutRingGeometry {
        center: Point2 {
            x: bounds.x + bounds.width * 0.5,
            y: bounds.y + bounds.height * 0.5,
        },
        radius,
        stroke_width: effective_stroke,
    })
}

/// Decomposes a clockwise circular arc (angle `0.0` at 12 o'clock) into `1..=4` cubic
/// Bezier segments, each spanning `<= π/2` radians.
#[must_use]
pub fn donut_arc_cubics(
    center: Point2,
    radius: f32,
    start_angle_rad: f32,
    sweep_rad: f32,
) -> Vec<CubicArcSegment> {
    if !center.x.is_finite()
        || !center.y.is_finite()
        || !radius.is_finite()
        || radius <= 0.0
        || !start_angle_rad.is_finite()
        || !sweep_rad.is_finite()
        || sweep_rad <= 0.0
    {
        return Vec::new();
    }

    let sweep = sweep_rad.min(TAU);
    let count = (sweep / FRAC_PI_2).ceil().clamp(1.0, 4.0) as usize;
    let dtheta = sweep / count as f32;
    let k = (4.0_f32 / 3.0_f32) * (dtheta * 0.25).tan();

    let mut segments = Vec::with_capacity(count);
    for i in 0..count {
        let a0 = start_angle_rad + i as f32 * dtheta;
        let a1 = a0 + dtheta;
        let (sin0, cos0) = a0.sin_cos();
        let (sin1, cos1) = a1.sin_cos();

        let p0 = Point2 {
            x: center.x + radius * sin0,
            y: center.y - radius * cos0,
        };
        let p1 = Point2 {
            x: center.x + radius * sin1,
            y: center.y - radius * cos1,
        };
        let c1 = Point2 {
            x: p0.x + radius * k * cos0,
            y: p0.y + radius * k * sin0,
        };
        let c2 = Point2 {
            x: p1.x - radius * k * cos1,
            y: p1.y - radius * k * sin1,
        };

        segments.push(CubicArcSegment { p0, c1, c2, p1 });
    }

    segments
}

/// Converts a `[0.0, 1.0]` progress fraction into a clockwise sweep angle in radians.
#[must_use]
pub fn progress_to_sweep_rad(fraction: f32) -> f32 {
    sanitize_fraction(fraction) * TAU
}

/// Returns `true` when `fraction` represents a full circle (`>= 1.0 - 1e-4`).
#[must_use]
pub fn is_full_circle(fraction: f32) -> bool {
    sanitize_fraction(fraction) >= 1.0 - 1e-4
}

/// Ordered health/severity level produced by [`classify_threshold`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum ThresholdLevel {
    Critical,
    Warning,
    Caution,
    Healthy,
}

/// Upper percentage boundaries for threshold classification.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ThresholdStops {
    pub critical_max: f32,
    pub warning_max: f32,
    pub caution_max: f32,
}

impl Default for ThresholdStops {
    fn default() -> Self {
        Self {
            critical_max: 15.0,
            warning_max: 35.0,
            caution_max: 65.0,
        }
    }
}

fn sanitize_stop(value: f32, default: f32) -> f32 {
    if value.is_finite() {
        value.clamp(0.0, 100.0)
    } else {
        default
    }
}

/// Classifies `percent` against monotonically normalized `stops`.
///
/// Aligned with the discrete specification in `proofs/Emaki/Charts.lean:classifyThreshold`.
#[must_use]
pub fn classify_threshold(percent: f32, stops: ThresholdStops) -> ThresholdLevel {
    let defaults = ThresholdStops::default();
    let p = sanitize_percent(percent);
    let c = sanitize_stop(stops.critical_max, defaults.critical_max);
    let w = sanitize_stop(stops.warning_max, defaults.warning_max).max(c);
    let m = sanitize_stop(stops.caution_max, defaults.caution_max).max(w);

    if p <= c {
        ThresholdLevel::Critical
    } else if p <= w {
        ThresholdLevel::Warning
    } else if p <= m {
        ThresholdLevel::Caution
    } else {
        ThresholdLevel::Healthy
    }
}

/// Converts a remaining or used percentage into an effective health percentage in `[0.0, 100.0]`.
#[must_use]
pub fn effective_health_percent(percent: f32, invert_for_used: bool) -> f32 {
    let p = sanitize_percent(percent);
    if invert_for_used {
        (100.0 - p).clamp(0.0, 100.0)
    } else {
        p
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn eval_cubic_midpoint(seg: CubicArcSegment) -> Point2 {
        // B(0.5) = (p0 + 3*c1 + 3*c2 + p1) / 8
        Point2 {
            x: (seg.p0.x + 3.0 * seg.c1.x + 3.0 * seg.c2.x + seg.p1.x) * 0.125,
            y: (seg.p0.y + 3.0 * seg.c1.y + 3.0 * seg.c2.y + seg.p1.y) * 0.125,
        }
    }

    #[test]
    fn charts_donut_ring_geometry_guards_and_stroke_clamp() {
        assert_eq!(compute_donut_ring_geometry(Rect2::zero(), 8.0), None);
        assert_eq!(
            compute_donut_ring_geometry(
                Rect2 {
                    x: 0.0,
                    y: 0.0,
                    width: -10.0,
                    height: 80.0
                },
                8.0
            ),
            None
        );
        assert_eq!(
            compute_donut_ring_geometry(
                Rect2 {
                    x: 0.0,
                    y: 0.0,
                    width: f32::NAN,
                    height: 80.0
                },
                8.0
            ),
            None
        );

        let clamped = compute_donut_ring_geometry(
            Rect2 {
                x: 10.0,
                y: 20.0,
                width: 100.0,
                height: 80.0,
            },
            60.0,
        );
        let geom = clamped.expect("valid bounds produce ring geometry");
        assert_eq!(geom.center, Point2 { x: 60.0, y: 60.0 });
        assert!((geom.stroke_width - 80.0 * 0.48).abs() < 1e-4);
        assert!((geom.radius - (80.0 - geom.stroke_width) * 0.5).abs() < 1e-4);
    }

    #[test]
    fn charts_donut_arc_cubics_counts_and_radial_accuracy() {
        let center = Point2 { x: 50.0, y: 50.0 };
        let radius = 40.0;

        assert!(donut_arc_cubics(center, radius, 0.0, progress_to_sweep_rad(0.0)).is_empty());
        assert_eq!(
            donut_arc_cubics(center, radius, 0.0, progress_to_sweep_rad(0.25)).len(),
            1
        );
        assert_eq!(
            donut_arc_cubics(center, radius, 0.0, progress_to_sweep_rad(0.5)).len(),
            2
        );
        assert_eq!(
            donut_arc_cubics(center, radius, 0.0, progress_to_sweep_rad(0.75)).len(),
            3
        );
        let full = donut_arc_cubics(center, radius, 0.0, progress_to_sweep_rad(1.0));
        assert_eq!(full.len(), 4);
        assert!(is_full_circle(1.0));
        assert!(!is_full_circle(0.5));

        // Over-100%, negative, and NaN clamped safely
        assert_eq!(
            donut_arc_cubics(center, radius, 0.0, progress_to_sweep_rad(1.5)).len(),
            4
        );
        assert!(donut_arc_cubics(center, radius, 0.0, progress_to_sweep_rad(-0.2)).is_empty());
        assert!(donut_arc_cubics(center, radius, 0.0, progress_to_sweep_rad(f32::NAN)).is_empty());

        // Midpoint radial error < 0.001 * radius
        for seg in full {
            let mid = eval_cubic_midpoint(seg);
            let dist = ((mid.x - center.x).powi(2) + (mid.y - center.y).powi(2)).sqrt();
            assert!((dist - radius).abs() < 0.001 * radius);
        }
    }

    #[test]
    fn charts_threshold_classification_and_health_inversion() {
        let stops = ThresholdStops::default();
        assert_eq!(classify_threshold(0.0, stops), ThresholdLevel::Critical);
        assert_eq!(classify_threshold(15.0, stops), ThresholdLevel::Critical);
        assert_eq!(classify_threshold(15.01, stops), ThresholdLevel::Warning);
        assert_eq!(classify_threshold(35.0, stops), ThresholdLevel::Warning);
        assert_eq!(classify_threshold(35.01, stops), ThresholdLevel::Caution);
        assert_eq!(classify_threshold(65.0, stops), ThresholdLevel::Caution);
        assert_eq!(classify_threshold(65.01, stops), ThresholdLevel::Healthy);
        assert_eq!(classify_threshold(100.0, stops), ThresholdLevel::Healthy);

        // Out-of-range and NaN
        assert_eq!(classify_threshold(-10.0, stops), ThresholdLevel::Critical);
        assert_eq!(
            classify_threshold(f32::NAN, stops),
            ThresholdLevel::Critical
        );
        assert_eq!(classify_threshold(150.0, stops), ThresholdLevel::Healthy);

        // Misordered custom stops normalized monotonically
        let misordered = ThresholdStops {
            critical_max: 50.0,
            warning_max: 20.0,
            caution_max: 10.0,
        };
        assert_eq!(
            classify_threshold(49.0, misordered),
            ThresholdLevel::Critical
        );
        assert_eq!(
            classify_threshold(50.0, misordered),
            ThresholdLevel::Critical
        );
        assert_eq!(
            classify_threshold(51.0, misordered),
            ThresholdLevel::Healthy
        );

        // Remaining vs Used inversion
        assert_eq!(effective_health_percent(80.0, false), 80.0);
        assert_eq!(effective_health_percent(80.0, true), 20.0);
        assert_eq!(effective_health_percent(f32::NAN, true), 100.0);
    }
}
