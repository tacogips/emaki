//! Zero-dependency pure chart math, layout, hit-testing, tooltip placement,
//! width-aware X-axis label selection, donut arc decomposition, and threshold
//! classification for `emaki-core`.
//!
//! Discrete/fixed-point invariants for threshold classification, bounds-fitting
//! tooltip placement, and width-aware X-axis label selection are proved in
//! `proofs/Emaki/Charts.lean`.

mod arc;
mod scale;
mod tooltip;

pub use arc::*;
pub use scale::*;
pub use tooltip::*;

/// A 2D point in screen-space pixel coordinates (`+x` right, `+y` down).
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct Point2 {
    pub x: f32,
    pub y: f32,
}

/// A 2D size in screen-space pixel dimensions.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct Size2 {
    pub width: f32,
    pub height: f32,
}

/// An axis-aligned rectangle in screen-space pixel coordinates (`+x` right, `+y` down).
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct Rect2 {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
}

impl Rect2 {
    /// Returns a zero-sized rectangle at the origin.
    #[must_use]
    pub const fn zero() -> Self {
        Self {
            x: 0.0,
            y: 0.0,
            width: 0.0,
            height: 0.0,
        }
    }

    /// Returns a rectangle at the origin with the given size.
    #[must_use]
    pub const fn from_size(size: Size2) -> Self {
        Self {
            x: 0.0,
            y: 0.0,
            width: size.width,
            height: size.height,
        }
    }

    /// Left edge (`x`).
    #[must_use]
    pub const fn left(self) -> f32 {
        self.x
    }

    /// Right edge (`x + width`).
    #[must_use]
    pub fn right(self) -> f32 {
        self.x + self.width
    }

    /// Top edge (`y`).
    #[must_use]
    pub const fn top(self) -> f32 {
        self.y
    }

    /// Bottom edge (`y + height`).
    #[must_use]
    pub fn bottom(self) -> f32 {
        self.y + self.height
    }

    /// Returns `true` if `point` lies within this rectangle (inclusive of edges).
    ///
    /// Returns `false` if any coordinate or dimension is non-finite, or if
    /// `width <= 0.0` or `height <= 0.0`.
    #[must_use]
    pub fn contains(self, point: Point2) -> bool {
        if !self.x.is_finite()
            || !self.y.is_finite()
            || !self.width.is_finite()
            || !self.height.is_finite()
            || self.width <= 0.0
            || self.height <= 0.0
            || !point.x.is_finite()
            || !point.y.is_finite()
        {
            return false;
        }
        point.x >= self.left()
            && point.x <= self.right()
            && point.y >= self.top()
            && point.y <= self.bottom()
    }
}

/// Sanitizes an `f64` value to be finite and non-negative (`0.0` for non-finite or `<= 0.0`).
#[must_use]
pub fn sanitize_non_negative(v: f64) -> f64 {
    if v.is_finite() && v > 0.0 { v } else { 0.0 }
}

/// Sanitizes an `f32` value to be finite and non-negative (`0.0` for non-finite or `<= 0.0`).
#[must_use]
pub fn sanitize_non_negative_f32(v: f32) -> f32 {
    if v.is_finite() && v > 0.0 { v } else { 0.0 }
}

/// Sanitizes a percentage value into `[0.0, 100.0]` (`0.0` for non-finite).
#[must_use]
pub fn sanitize_percent(v: f32) -> f32 {
    if !v.is_finite() || v <= 0.0 {
        0.0
    } else {
        v.min(100.0)
    }
}

/// Sanitizes a normalized fraction into `[0.0, 1.0]` (`0.0` for non-finite).
#[must_use]
pub fn sanitize_fraction(v: f32) -> f32 {
    if !v.is_finite() || v <= 0.0 {
        0.0
    } else {
        v.min(1.0)
    }
}

/// Formats a non-negative numeric value into a compact human-readable string
/// (`0`, trimmed decimals for `0 < v < 10`, integers `< 1_000`, `K`/`M`/`B` suffixes).
///
/// Non-finite and negative inputs are sanitized to `"0"`.
#[must_use]
pub fn format_compact_value(v: f64) -> String {
    let v = sanitize_non_negative(v);
    if v == 0.0 {
        return "0".to_string();
    }
    if v >= 1_000_000_000.0 {
        return format_scaled(v / 1_000_000_000.0, 'B');
    }
    if v >= 1_000_000.0 {
        return format_scaled(v / 1_000_000.0, 'M');
    }
    if v >= 1_000.0 {
        return format_scaled(v / 1_000.0, 'K');
    }
    if v < 10.0 {
        let formatted = if v < 0.01 {
            format!("{v:.4}")
        } else {
            format!("{v:.2}")
        };
        return trim_decimal(formatted);
    }
    format!("{v:.0}")
}

fn format_scaled(scaled: f64, suffix: char) -> String {
    let num = if scaled >= 100.0 {
        format!("{scaled:.0}")
    } else if scaled >= 10.0 {
        trim_decimal(format!("{scaled:.1}"))
    } else {
        trim_decimal(format!("{scaled:.2}"))
    };
    format!("{num}{suffix}")
}

fn trim_decimal(mut s: String) -> String {
    if s.contains('.') {
        while s.ends_with('0') {
            s.pop();
        }
        if s.ends_with('.') {
            s.pop();
        }
    }
    s
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn charts_rect2_geometry_and_contains() {
        let r = Rect2 {
            x: 10.0,
            y: 20.0,
            width: 100.0,
            height: 50.0,
        };
        assert_eq!(r.left(), 10.0);
        assert_eq!(r.right(), 110.0);
        assert_eq!(r.top(), 20.0);
        assert_eq!(r.bottom(), 70.0);
        assert!(r.contains(Point2 { x: 10.0, y: 20.0 }));
        assert!(r.contains(Point2 { x: 110.0, y: 70.0 }));
        assert!(!r.contains(Point2 { x: 9.99, y: 20.0 }));
        assert!(!r.contains(Point2 {
            x: f32::NAN,
            y: 30.0
        }));
        assert!(!Rect2::zero().contains(Point2 { x: 0.0, y: 0.0 }));
    }

    #[test]
    fn charts_sanitizers_guard_non_finite_and_bounds() {
        assert_eq!(sanitize_non_negative(f64::NAN), 0.0);
        assert_eq!(sanitize_non_negative(f64::INFINITY), 0.0);
        assert_eq!(sanitize_non_negative(-5.0), 0.0);
        assert_eq!(sanitize_non_negative(-0.0), 0.0);
        assert_eq!(sanitize_non_negative(12.5), 12.5);

        assert_eq!(sanitize_non_negative_f32(f32::NAN), 0.0);
        assert_eq!(sanitize_non_negative_f32(-1.0), 0.0);
        assert_eq!(sanitize_non_negative_f32(3.5), 3.5);

        assert_eq!(sanitize_percent(f32::NAN), 0.0);
        assert_eq!(sanitize_percent(-10.0), 0.0);
        assert_eq!(sanitize_percent(150.0), 100.0);
        assert_eq!(sanitize_percent(42.5), 42.5);

        assert_eq!(sanitize_fraction(f32::INFINITY), 0.0);
        assert_eq!(sanitize_fraction(-0.2), 0.0);
        assert_eq!(sanitize_fraction(1.5), 1.0);
        assert_eq!(sanitize_fraction(0.75), 0.75);
    }

    #[test]
    fn charts_format_compact_value_cases() {
        assert_eq!(format_compact_value(0.0), "0");
        assert_eq!(format_compact_value(0.5), "0.5");
        assert_eq!(format_compact_value(42.0), "42");
        assert_eq!(format_compact_value(1_250.0), "1.25K");
        assert_eq!(format_compact_value(3_500_000.0), "3.5M");
        assert_eq!(format_compact_value(2_100_000_000.0), "2.1B");
        assert_eq!(format_compact_value(-3.0), "0");
        assert_eq!(format_compact_value(f64::NAN), "0");
        assert_eq!(format_compact_value(f64::INFINITY), "0");
    }
}
