//! Display camera spring.
pub const OMEGA: f32 = 28.0;
#[derive(Clone, Copy, Debug)]
pub struct SpringCamera {
    pub position: f32,
    pub velocity: f32,
    pub target: f32,
}
impl SpringCamera {
    pub fn step(&mut self, dt: f32) {
        let dt = dt.clamp(0.0, 1.0 / 30.0);
        // Exact critically damped integration is stable even for a long frame.
        let d = self.position - self.target;
        let b = self.velocity + OMEGA * d;
        let decay = (-OMEGA * dt).exp();
        self.position = self.target + (d + b * dt) * decay;
        self.velocity = (self.velocity - OMEGA * b * dt) * decay;
        if self.is_settled() {
            self.position = self.target;
            self.velocity = 0.0;
        }
    }
    pub fn is_settled(&self) -> bool {
        (self.target - self.position).abs() < 0.5 && self.velocity.abs() < 5.0
    }
    pub fn retarget(&mut self, target: f32) {
        self.target = target;
    }
    pub fn set_position(&mut self, position: f32) {
        self.position = position;
        self.target = position;
        self.velocity = 0.0;
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn settles_without_overshoot_and_handles_mixed_frames() {
        let mut s = SpringCamera {
            position: 0.0,
            velocity: 0.0,
            target: 2000.0,
        };
        for _ in 0..30 {
            let old = s.position;
            s.step(1.0 / 60.0);
            assert!(s.position >= old && s.position <= 2000.5);
        }
        assert!(s.is_settled());
        s.retarget(0.0);
        for dt in [0.008, 0.033, 0.1].into_iter().cycle().take(60) {
            s.step(dt);
            assert!(s.position.is_finite());
        }
        assert!(s.is_settled());
        s.set_position(25.0);
        assert_eq!(s.velocity, 0.0);
    }
}
