//! Fixed-point port geometry.
use crate::camera::FpPt;
use crate::formula::{FULL_CIRCLE, TRIG_SCALE, cos_fixed, sin_fixed};

pub const POS_SCALE: u32 = 10_000;

pub fn lerp_span(x1: i64, y1: i64, x2: i64, y2: i64, pos_fp: u32) -> FpPt {
    let axis = |a: i64, b: i64| {
        (i128::from(a)
            + (i128::from(b) - i128::from(a)) * i128::from(pos_fp) / i128::from(POS_SCALE))
            as i64
    };
    FpPt {
        x: axis(x1, x2),
        y: axis(y1, y2),
    }
}

pub fn flip_local(w: i64, h: i64, flip_x: bool, flip_y: bool, lx: i64, ly: i64) -> FpPt {
    let axis = |size: i64, value: i64, flip: bool| {
        if flip {
            (2 * i128::from(size / 2) - i128::from(value)) as i64
        } else {
            value
        }
    };
    FpPt {
        x: axis(w, lx, flip_x),
        y: axis(h, ly, flip_y),
    }
}

// The public signature mirrors the Lean oracle's geometry inputs.
#[allow(clippy::too_many_arguments)]
pub fn transform_port(
    ex: i64,
    ey: i64,
    w: i64,
    h: i64,
    rot: i64,
    flip_x: bool,
    flip_y: bool,
    lx: i64,
    ly: i64,
) -> FpPt {
    let p = flip_local(w, h, flip_x, flip_y, lx, ly);
    let (cx, cy) = (w / 2, h / 2);
    let (dx, dy) = (
        i128::from(p.x) - i128::from(cx),
        i128::from(p.y) - i128::from(cy),
    );
    let (c, s) = (i128::from(cos_fixed(rot)), i128::from(sin_fixed(rot)));
    FpPt {
        x: (i128::from(ex) + i128::from(cx) + (dx * c - dy * s) / i128::from(TRIG_SCALE)) as i64,
        y: (i128::from(ey) + i128::from(cy) + (dx * s + dy * c) / i128::from(TRIG_SCALE)) as i64,
    }
}

pub fn transform_dir(dir: i64, rot: i64, flip_x: bool, flip_y: bool) -> i64 {
    let mut d = i128::from(dir);
    if flip_x {
        d = 10_800_000 - d;
    }
    if flip_y {
        d = -d;
    }
    (d + i128::from(rot)).rem_euclid(i128::from(FULL_CIRCLE)) as i64
}

// The inverse accepts the same geometry and point inputs as the forward transform.
#[allow(clippy::too_many_arguments)]
pub fn inverse_transform_f64(
    ex: f64,
    ey: f64,
    w: f64,
    h: f64,
    rot_deg: f64,
    flip_x: bool,
    flip_y: bool,
    wx: f64,
    wy: f64,
) -> (f64, f64) {
    let (cx, cy) = (w / 2.0, h / 2.0);
    let (s, c) = rot_deg.to_radians().sin_cos();
    let (x, y) = (wx - ex - cx, wy - ey - cy);
    let (mut dx, mut dy) = (x * c + y * s, -x * s + y * c);
    if flip_x {
        dx = -dx;
    }
    if flip_y {
        dy = -dy;
    }
    (cx + dx, cy + dy)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn port_flip_involution_and_span() {
        let p = flip_local(7, 9, true, true, -5, 12);
        assert_eq!(
            flip_local(7, 9, true, true, p.x, p.y),
            FpPt { x: -5, y: 12 }
        );
        assert_eq!(lerp_span(10, -10, -10, 10, 5000), FpPt { x: 0, y: 0 });
        assert_eq!(
            transform_port(0, 0, 10, 10, 5_400_000, false, false, 10, 5),
            FpPt { x: 5, y: 10 }
        );
        assert_eq!(transform_dir(0, 5_400_000, false, false), 5_400_000);
    }
}
