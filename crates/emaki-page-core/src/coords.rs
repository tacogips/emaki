use emaki_core::lasso::{HitBox, SurfacePt};
pub const NORM_SCALE: u32 = 10_000;
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct NormPt {
    pub x: u16,
    pub y: u16,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct NormRect {
    pub x0: u16,
    pub y0: u16,
    pub x1: u16,
    pub y1: u16,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PxRect {
    pub x0: u32,
    pub y0: u32,
    pub x1: u32,
    pub y1: u32,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CoordError;
impl NormRect {
    pub fn is_wf(self) -> bool {
        self.x0 <= self.x1
            && self.y0 <= self.y1
            && u32::from(self.x1) <= NORM_SCALE
            && u32::from(self.y1) <= NORM_SCALE
    }
    pub fn is_pos_area(self) -> bool {
        self.is_wf() && self.x0 < self.x1 && self.y0 < self.y1
    }
    pub fn to_px(self, w: u32, h: u32) -> PxRect {
        let low = |a: u16, b: u32| (u64::from(a) * u64::from(b) / 10000) as u32;
        let high = |a: u16, b: u32| {
            (u64::from(a) * u64::from(b))
                .div_ceil(10000)
                .min(u64::from(b)) as u32
        };
        PxRect {
            x0: low(self.x0, w),
            y0: low(self.y0, h),
            x1: high(self.x1, w),
            y1: high(self.y1, h),
        }
    }
    pub fn from_unit(v: [f64; 4]) -> Result<Self, CoordError> {
        if v.iter().any(|x| !x.is_finite() || !(0.0..=1.0).contains(x))
            || v[0] > v[2]
            || v[1] > v[3]
        {
            return Err(CoordError);
        }
        let q = |x: f64, high: bool| {
            let s = x * 10000.0;
            let r = s.round();
            if (s - r).abs() <= 1e-6 {
                r as u16
            } else if high {
                s.ceil() as u16
            } else {
                s.floor() as u16
            }
        };
        Ok(Self {
            x0: q(v[0], false),
            y0: q(v[1], false),
            x1: q(v[2], true),
            y1: q(v[3], true),
        })
    }
    pub fn to_unit_string(n: u16) -> String {
        format!("{}.{:04}", n / 10000, n % 10000)
    }
    pub fn bbox(p: &[NormPt]) -> Option<Self> {
        let first = *p.first()?;
        Some(p.iter().fold(
            Self {
                x0: first.x,
                y0: first.y,
                x1: first.x,
                y1: first.y,
            },
            |r, p| Self {
                x0: r.x0.min(p.x),
                y0: r.y0.min(p.y),
                x1: r.x1.max(p.x),
                y1: r.y1.max(p.y),
            },
        ))
    }
}
impl NormPt {
    pub fn from_local(px: f32, py: f32, w: f32, h: f32) -> Self {
        let f = |p: f32, size: f32| {
            if size.is_finite() && size > 0.0 && p.is_finite() {
                (p / size * 10000.0).floor().clamp(0.0, 10000.0) as u16
            } else {
                0
            }
        };
        Self {
            x: f(px, w),
            y: f(py, h),
        }
    }
}
impl From<NormPt> for SurfacePt {
    fn from(p: NormPt) -> Self {
        Self {
            x: i32::from(p.x),
            y: i32::from(p.y),
        }
    }
}
impl From<NormRect> for HitBox {
    fn from(r: NormRect) -> Self {
        Self {
            x0: i32::from(r.x0),
            y0: i32::from(r.y0),
            x1: i32::from(r.x1),
            y1: i32::from(r.y1),
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn quantization_and_projection() {
        for n in 0..=10000 {
            let v = NormRect::to_unit_string(n).parse::<f64>().unwrap();
            let r = NormRect::from_unit([v, v, v, v]).unwrap();
            assert_eq!((r.x0, r.x1), (n, n));
        }
        let r = NormRect::from_unit([0.00074, 0.0, 0.00074, 1.0]).unwrap();
        assert_eq!((r.x0, r.x1), (7, 8));
        for v in [-0.0001, 1.00001, f64::NAN] {
            assert!(NormRect::from_unit([v, 0.0, 1.0, 1.0]).is_err());
        }
        assert!(NormRect::from_unit([0.9, 0.0, 0.1, 1.0]).is_err());
        let r = NormRect {
            x0: 1,
            y0: 1,
            x1: 2,
            y1: 2,
        };
        for n in 120..=4000 {
            let p = r.to_px(n, n);
            assert!(p.x0 < p.x1 && p.y0 < p.y1 && p.x1 <= n && p.y1 <= n);
        }
        assert_eq!(
            NormRect {
                x0: 0,
                y0: 0,
                x1: 10000,
                y1: 10000
            }
            .to_px(120, 160),
            PxRect {
                x0: 0,
                y0: 0,
                x1: 120,
                y1: 160
            }
        );
    }
}
