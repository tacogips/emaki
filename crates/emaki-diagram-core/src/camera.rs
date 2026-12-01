//! Fixed-point camera transforms.
pub const ZOOM_SCALE: u32 = 10_000;
pub const MIN_ZOOM: u32 = 500;
pub const MAX_ZOOM: u32 = 160_000;
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct FpPt {
    pub x: i64,
    pub y: i64,
}
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct FpRect {
    pub min_x: i64,
    pub min_y: i64,
    pub max_x: i64,
    pub max_y: i64,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct DiagramCamera {
    pub pan_x: i64,
    pub pan_y: i64,
    pub zoom: u32,
}
impl Default for DiagramCamera {
    fn default() -> Self {
        Self::new(0, 0, ZOOM_SCALE)
    }
}
impl DiagramCamera {
    pub fn clamp_zoom(z: u32) -> u32 {
        z.clamp(MIN_ZOOM, MAX_ZOOM)
    }
    pub fn new(pan_x: i64, pan_y: i64, zoom: u32) -> Self {
        Self {
            pan_x,
            pan_y,
            zoom: Self::clamp_zoom(zoom),
        }
    }
    pub fn world_to_screen(&self, p: FpPt) -> FpPt {
        let axis = |v: i64, pan: i64| {
            ((i128::from(v) - i128::from(pan)) * i128::from(self.zoom) / i128::from(ZOOM_SCALE))
                as i64
        };
        FpPt {
            x: axis(p.x, self.pan_x),
            y: axis(p.y, self.pan_y),
        }
    }
    pub fn screen_to_world(&self, p: FpPt) -> FpPt {
        let axis = |v: i64, pan: i64| {
            (i128::from(v) * i128::from(ZOOM_SCALE) / i128::from(self.zoom) + i128::from(pan))
                as i64
        };
        FpPt {
            x: axis(p.x, self.pan_x),
            y: axis(p.y, self.pan_y),
        }
    }
    pub fn zoom_at(&self, p: FpPt, zoom: u32) -> Self {
        let zoom = Self::clamp_zoom(zoom);
        let world = self.screen_to_world(p);
        let axis = |v: i64, w: i64| {
            (i128::from(w) - i128::from(v) * i128::from(ZOOM_SCALE) / i128::from(zoom)) as i64
        };
        Self {
            pan_x: axis(p.x, world.x),
            pan_y: axis(p.y, world.y),
            zoom,
        }
    }
    pub fn fit_to_bounds(b: FpRect, vw: i64, vh: i64, margin: i64) -> Self {
        let width = (i128::from(b.max_x) - i128::from(b.min_x)).max(1);
        let height = (i128::from(b.max_y) - i128::from(b.min_y)).max(1);
        let usable_w = (i128::from(vw) - 2 * i128::from(margin)).max(0);
        let usable_h = (i128::from(vh) - 2 * i128::from(margin)).max(0);
        let z = (usable_w * i128::from(ZOOM_SCALE) / width)
            .min(usable_h * i128::from(ZOOM_SCALE) / height)
            .clamp(i128::from(MIN_ZOOM), i128::from(MAX_ZOOM)) as u32;
        let axis = |lo: i64, hi: i64, viewport: i64| {
            ((i128::from(lo) + i128::from(hi)) / 2
                - i128::from(viewport) * i128::from(ZOOM_SCALE) / (2 * i128::from(z)))
                as i64
        };
        Self {
            pan_x: axis(b.min_x, b.max_x, vw),
            pan_y: axis(b.min_y, b.max_y, vh),
            zoom: z,
        }
    }
    pub fn zoom_f64(&self) -> f64 {
        f64::from(self.zoom) / f64::from(ZOOM_SCALE)
    }
    pub fn from_f64(x: f64, y: f64, zoom: f64) -> Self {
        Self::new(
            (x * 100.0).round() as i64,
            (y * 100.0).round() as i64,
            (zoom * f64::from(ZOOM_SCALE)).round() as u32,
        )
    }
    pub fn world_to_screen_f64(&self, x: f64, y: f64) -> (f64, f64) {
        (
            (x - self.pan_x as f64 / 100.0) * self.zoom_f64(),
            (y - self.pan_y as f64 / 100.0) * self.zoom_f64(),
        )
    }
    pub fn screen_to_world_f64(&self, x: f64, y: f64) -> (f64, f64) {
        (
            x / self.zoom_f64() + self.pan_x as f64 / 100.0,
            y / self.zoom_f64() + self.pan_y as f64 / 100.0,
        )
    }
    pub fn visible_world_rect(&self, vw: f64, vh: f64) -> (f64, f64, f64, f64) {
        let (x, y) = self.screen_to_world_f64(0.0, 0.0);
        let (r, b) = self.screen_to_world_f64(vw, vh);
        (x, y, r, b)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn camera_zoom_anchor() {
        let c = DiagramCamera::new(-123, 234, 10000);
        let p = FpPt { x: -87, y: 134 };
        for z in [500, 10000, 160000] {
            assert_eq!(c.screen_to_world(p), c.zoom_at(p, z).screen_to_world(p));
        }
    }
}
